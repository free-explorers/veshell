//! KeePassXC, through the protocol of its browser extension
//! (`keepassxc-protocol.md` in keepassxc-browser): JSON messages over a local
//! socket, each holding a NaCl box.
//!
//! KeePassXC tells who may read a database by an association its user
//! accepts once: an id and a key, saved here.

use std::collections::HashMap;
use std::fs;
use std::io::{self, BufReader, Write};
use std::net::Shutdown;
use std::os::unix::fs::OpenOptionsExt;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Receiver, Sender};
use std::time::{Duration, Instant};

use base64::prelude::{Engine, BASE64_STANDARD};
use crypto_box::aead::Aead;
use crypto_box::{Nonce, PublicKey, SalsaBox, SecretKey};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use zeroize::Zeroizing;

use super::contract::{Account, Capabilities, Error, Field, Secret, Status, UnlockWith};
use super::provider::{Provider, Wake};

/// How long an answer may take: the user may have a dialog to read.
const TIMEOUT: Duration = Duration::from_secs(120);

/// How long the passwords that came with the last accounts are kept: reading
/// them again may make KeePassXC ask its user a second time.
const HOLD: Duration = Duration::from_secs(60);

const SOCKET: &str = "org.keepassxc.KeePassXC.BrowserServer";

pub struct KeePassXc {
    sockets: Vec<PathBuf>,
    associations_file: PathBuf,
    associations: Vec<Association>,
    connection: Option<Connection>,
    /// The accounts answered, by id, with the target they were found for.
    targets: HashMap<String, String>,
    held: HashMap<String, Entry>,
    held_until: Option<Instant>,
    wake: Sender<Wake>,
}

/// What names Veshell to a database.
#[derive(Clone, Serialize, Deserialize)]
struct Association {
    id: String,
    key: Secret,
}

#[derive(Deserialize)]
struct Associated {
    id: String,
}

#[derive(Deserialize)]
struct Logins {
    #[serde(default)]
    entries: Vec<Entry>,
}

#[derive(Deserialize)]
struct Entry {
    uuid: String,
    name: String,
    login: String,
    password: Secret,
}

#[derive(Deserialize)]
struct Totp {
    totp: Secret,
}

#[derive(Debug, PartialEq, Eq)]
enum Failure {
    /// KeePassXC refused, with its code.
    Refused(u32),
    /// The connection is of no use anymore.
    Broken,
}

const DATABASE_NOT_OPENED: u32 = 1;
const DENIED: u32 = 6;
const ASSOCIATION_FAILED: u32 = 8;
const KEY_UNRECOGNIZED: u32 = 10;
const NO_LOGINS_FOUND: u32 = 15;
const ACCESS_DENIED: u32 = 19;

impl From<Failure> for Error {
    fn from(failure: Failure) -> Self {
        match failure {
            Failure::Refused(DATABASE_NOT_OPENED) => Error::Locked,
            Failure::Refused(DENIED | ACCESS_DENIED) => Error::Denied,
            Failure::Refused(_) => Error::Failed,
            Failure::Broken => Error::Unavailable,
        }
    }
}

impl KeePassXc {
    pub fn new(wake: Sender<Wake>) -> Self {
        let runtime = PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR").unwrap_or_default());
        let data = gtk4::glib::user_data_dir().join("veshell").join("vaults");
        Self::at(
            vec![
                runtime.join("app/org.keepassxc.KeePassXC").join(SOCKET),
                runtime.join(SOCKET),
            ],
            data.join("keepassxc.json"),
            wake,
        )
    }

    fn at(sockets: Vec<PathBuf>, associations_file: PathBuf, wake: Sender<Wake>) -> Self {
        let associations = fs::read(&associations_file)
            .ok()
            .and_then(|content| serde_json::from_slice(&content).ok())
            .unwrap_or_default();
        Self {
            sockets,
            associations_file,
            associations,
            connection: None,
            targets: HashMap::new(),
            held: HashMap::new(),
            held_until: None,
            wake,
        }
    }

    /// Sends [message] on the connection, made if need be.
    fn call<T: DeserializeOwned>(
        &mut self,
        message: &Value,
        trigger_unlock: bool,
    ) -> Result<T, Failure> {
        if self.connection.is_none() {
            let stream = self
                .sockets
                .iter()
                .find_map(|socket| UnixStream::connect(socket).ok())
                .ok_or(Failure::Broken)?;
            self.connection = Some(Connection::open(stream, self.wake.clone())?);
        }
        let connection = self.connection.as_mut().ok_or(Failure::Broken)?;
        let answer = connection.call(message, trigger_unlock);
        if matches!(answer, Err(Failure::Broken)) {
            self.connection = None;
        }
        answer
    }

    /// Whether a database is open; KeePassXC shows its window to open one when
    /// [trigger_unlock].
    fn check_open(&mut self, trigger_unlock: bool) -> Result<(), Failure> {
        let request = json!({ "action": "get-databasehash" });
        match self.call::<Value>(&request, trigger_unlock) {
            Err(failure @ (Failure::Broken | Failure::Refused(DATABASE_NOT_OPENED))) => {
                Err(failure)
            }
            // Any other refusal is an open database's (one without a hash).
            _ => Ok(()),
        }
    }

    fn database_status(&mut self, trigger_unlock: bool) -> Status {
        match self.check_open(trigger_unlock) {
            Ok(()) => Status::Ready,
            Err(Failure::Broken) => Status::NotRunning,
            Err(Failure::Refused(_)) => Status::Locked,
        }
    }

    /// Makes the database know this connection, asking the user the first
    /// time.
    fn associate(&mut self) -> Result<(), Failure> {
        if self.connection.as_ref().is_some_and(|c| c.is_associated) {
            return Ok(());
        }
        // Asks nothing of a user who cannot answer, and opens the connection
        // the request below names the key of.
        self.check_open(false)?;
        for association in self.associations.clone() {
            let request = json!({
                "action": "test-associate",
                "id": association.id,
                "key": association.key,
            });
            match self.call::<Value>(&request, false) {
                Ok(_) => {
                    self.set_associated(true);
                    return Ok(());
                }
                Err(failure @ (Failure::Broken | Failure::Refused(DATABASE_NOT_OPENED))) => {
                    return Err(failure)
                }
                // Another database's.
                Err(Failure::Refused(_)) => {}
            }
        }
        let key = new_secret_key()?.public_key();
        let key = Secret::new(BASE64_STANDARD.encode(key.as_bytes()));
        let client_key = self
            .connection
            .as_ref()
            .ok_or(Failure::Broken)?
            .public_key
            .clone();
        let associated: Associated = self.call(
            &json!({ "action": "associate", "key": client_key, "idKey": key }),
            false,
        )?;
        self.associations.retain(|known| known.id != associated.id);
        self.associations.push(Association {
            id: associated.id,
            key,
        });
        if let Err(error) = save(&self.associations_file, &self.associations) {
            eprintln!("veshell: unable to save KeePassXC's association: {error}");
        }
        self.set_associated(true);
        Ok(())
    }

    fn set_associated(&mut self, is_associated: bool) {
        if let Some(connection) = &mut self.connection {
            connection.is_associated = is_associated;
        }
    }

    /// Calls what needs an association; another database may have come to
    /// the front since the last one.
    fn call_associated<T: DeserializeOwned>(
        &mut self,
        request: impl Fn(&Self) -> Value,
    ) -> Result<T, Failure> {
        self.associate()?;
        match self.call(&request(self), false) {
            Err(Failure::Refused(ASSOCIATION_FAILED | KEY_UNRECOGNIZED)) => {
                self.set_associated(false);
                self.associate()?;
                self.call(&request(self), false)
            }
            answer => answer,
        }
    }

    fn logins(&mut self, target: &str) -> Result<Vec<Entry>, Error> {
        let logins = self.call_associated::<Logins>(
            |this| json!({ "action": "get-logins", "url": target, "keys": this.associations }),
        );
        match logins {
            Ok(logins) => Ok(logins.entries),
            Err(Failure::Refused(NO_LOGINS_FOUND)) => Ok(Vec::new()),
            Err(failure) => Err(failure.into()),
        }
    }

    fn release(&mut self) {
        self.held.clear();
        self.held_until = None;
    }
}

impl Provider for KeePassXc {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            unlock: UnlockWith::Manager,
            sign_in: false,
            lock: true,
            search: false,
            totp: true,
            find_may_ask: true,
        }
    }

    fn status(&mut self) -> Status {
        self.database_status(false)
    }

    /// KeePassXC shows its window; its signal tells once it is unlocked.
    fn unlock(&mut self, _password: Option<Secret>) -> Result<Status, Error> {
        Ok(self.database_status(true))
    }

    fn lock(&mut self) -> Result<(), Error> {
        self.release();
        match self.call::<Value>(&json!({ "action": "lock-database" }), false) {
            Ok(_) | Err(Failure::Refused(DATABASE_NOT_OPENED)) => Ok(()),
            Err(failure) => Err(failure.into()),
        }
    }

    fn find(&mut self, target: &str) -> Result<Vec<Account>, Error> {
        self.release();
        let entries = self.logins(target)?;
        let accounts = entries
            .iter()
            .map(|entry| Account {
                id: entry.uuid.clone(),
                title: entry.name.clone(),
                user_name: entry.login.clone(),
            })
            .collect();
        for entry in entries {
            self.targets.insert(entry.uuid.clone(), target.to_owned());
            self.held.insert(entry.uuid.clone(), entry);
        }
        self.held_until = Some(Instant::now() + HOLD);
        Ok(accounts)
    }

    fn get(&mut self, account: &str, field: Field) -> Result<Secret, Error> {
        let target = self.targets.get(account).ok_or(Error::NotFound)?.clone();
        if field == Field::Totp {
            let totp: Totp =
                self.call_associated(|_| json!({ "action": "get-totp", "uuid": account }))?;
            return match totp.totp.expose() {
                "" => Err(Error::NotFound),
                _ => Ok(totp.totp),
            };
        }
        if !self.held.contains_key(account) {
            self.find(&target)?;
        }
        let entry = self.held.get(account).ok_or(Error::NotFound)?;
        Ok(match field {
            Field::UserName => Secret::new(entry.login.clone()),
            _ => entry.password.clone(),
        })
    }

    fn status_changed(&mut self, status: Status) {
        if status != Status::Ready {
            self.release();
        }
    }

    fn next_tick(&self) -> Option<Instant> {
        self.held_until
    }

    fn tick(&mut self) {
        self.release();
    }
}

/// Saved for this user alone: whoever has it is taken for Veshell.
fn save(file: &Path, associations: &[Association]) -> io::Result<()> {
    if let Some(directory) = file.parent() {
        fs::create_dir_all(directory)?;
    }
    let written = file.with_extension("json.new");
    let _ = fs::remove_file(&written);
    fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&written)?
        .write_all(&Zeroizing::new(serde_json::to_vec(associations)?))?;
    fs::rename(written, file)
}

fn new_secret_key() -> Result<SecretKey, Failure> {
    Ok(SecretKey::from_bytes(*Zeroizing::new(random::<32>()?)))
}

fn random<const N: usize>() -> Result<[u8; N], Failure> {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).map_err(|_| Failure::Broken)?;
    Ok(bytes)
}

/// A connection, after the exchange of the public keys.
struct Connection {
    stream: UnixStream,
    /// What KeePassXC answers; its signals go to the provider's loop.
    answers: Receiver<Value>,
    cipher: SalsaBox,
    public_key: String,
    client_id: String,
    is_associated: bool,
}

impl Connection {
    fn open(mut stream: UnixStream, wake: Sender<Wake>) -> Result<Self, Failure> {
        let key = new_secret_key()?;
        let public_key = BASE64_STANDARD.encode(key.public_key().as_bytes());
        let client_id = BASE64_STANDARD.encode(random::<24>()?);
        let reader = stream.try_clone().map_err(|_| Failure::Broken)?;
        let (sender, answers) = mpsc::channel();
        std::thread::spawn(move || read_messages(reader, &sender, &wake));

        let nonce = random::<24>()?;
        send(
            &mut stream,
            &json!({
                "action": "change-public-keys",
                "publicKey": public_key,
                "nonce": BASE64_STANDARD.encode(nonce),
                "clientID": client_id,
            }),
        )?;
        let answer = receive(&answers)?;
        let their_key: [u8; 32] = answer["publicKey"]
            .as_str()
            .and_then(|key| BASE64_STANDARD.decode(key).ok())
            .and_then(|key| key.try_into().ok())
            .ok_or(Failure::Broken)?;
        Ok(Self {
            stream,
            answers,
            cipher: SalsaBox::new(&PublicKey::from(their_key), &key),
            public_key,
            client_id,
            is_associated: false,
        })
    }

    fn call<T: DeserializeOwned>(
        &mut self,
        message: &Value,
        trigger_unlock: bool,
    ) -> Result<T, Failure> {
        let action = &message["action"];
        let mut nonce = random::<24>()?;
        let text = Zeroizing::new(serde_json::to_vec(message).map_err(|_| Failure::Broken)?);
        let boxed = self
            .cipher
            .encrypt(&Nonce::from(nonce), text.as_slice())
            .map_err(|_| Failure::Broken)?;
        let mut request = json!({
            "action": action,
            "message": BASE64_STANDARD.encode(boxed),
            "nonce": BASE64_STANDARD.encode(nonce),
            "clientID": self.client_id,
        });
        if trigger_unlock {
            // A string, as KeePassXC reads it.
            request["triggerUnlock"] = "true".into();
        }
        send(&mut self.stream, &request)?;

        let answer = receive(&self.answers)?;
        if answer["action"] != *action {
            return Err(Failure::Broken);
        }
        if let Some(code) = answer.get("errorCode") {
            // A number in a string, or a number.
            let code = code.as_str().and_then(|code| code.parse().ok());
            let code = code.or(answer["errorCode"].as_u64().map(|code| code as u32));
            return Err(Failure::Refused(code.unwrap_or_default()));
        }
        // The answer to this very request: its nonce, plus one.
        increment(&mut nonce);
        if answer["nonce"].as_str() != Some(BASE64_STANDARD.encode(nonce).as_str()) {
            return Err(Failure::Broken);
        }
        let boxed = answer["message"]
            .as_str()
            .and_then(|message| BASE64_STANDARD.decode(message).ok())
            .ok_or(Failure::Broken)?;
        let text = Zeroizing::new(
            self.cipher
                .decrypt(&Nonce::from(nonce), boxed.as_slice())
                .map_err(|_| Failure::Broken)?,
        );
        serde_json::from_slice(&text).map_err(|_| Failure::Broken)
    }
}

impl Drop for Connection {
    fn drop(&mut self) {
        // Ends the reader's thread.
        let _ = self.stream.shutdown(Shutdown::Both);
    }
}

fn send(stream: &mut UnixStream, message: &Value) -> Result<(), Failure> {
    stream
        .write_all(message.to_string().as_bytes())
        .map_err(|_| Failure::Broken)
}

fn receive(answers: &Receiver<Value>) -> Result<Value, Failure> {
    answers.recv_timeout(TIMEOUT).map_err(|_| Failure::Broken)
}

/// The messages follow each other with nothing in between.
fn read_messages(stream: UnixStream, answers: &Sender<Value>, wake: &Sender<Wake>) {
    let messages = serde_json::Deserializer::from_reader(BufReader::new(stream)).into_iter();
    for message in messages.map_while(Result::<Value, _>::ok) {
        let status = match message["action"].as_str() {
            Some("database-locked") => Status::Locked,
            Some("database-unlocked") => Status::Ready,
            _ => {
                let _ = answers.send(message);
                continue;
            }
        };
        let _ = wake.send(Wake::Status(status));
    }
    let _ = wake.send(Wake::Status(Status::NotRunning));
}

/// As libsodium's `sodium_increment`: a little-endian number, plus one.
fn increment(nonce: &mut [u8; 24]) {
    for byte in nonce {
        let overflowed;
        (*byte, overflowed) = byte.overflowing_add(1);
        if !overflowed {
            return;
        }
    }
}

#[cfg(test)]
mod tests {
    use std::os::unix::fs::PermissionsExt;
    use std::os::unix::net::UnixListener;
    use std::sync::{Arc, Mutex};

    use super::*;

    const STEAM: &str = "2dfa8646f066447b9e8cf6bbadf85120";

    /// KeePassXC as 2.8 answers, for one connection after another; tells
    /// the actions it was asked.
    struct Server {
        directory: tempfile::TempDir,
        actions: Arc<Mutex<Vec<String>>>,
    }

    impl Server {
        fn start(locked: bool) -> Self {
            let directory = tempfile::tempdir().unwrap();
            let listener = UnixListener::bind(directory.path().join("socket")).unwrap();
            let actions = Arc::new(Mutex::new(Vec::new()));
            let seen = actions.clone();
            std::thread::spawn(move || {
                let mut known = Vec::new();
                for stream in listener.incoming() {
                    serve(stream.unwrap(), locked, &mut known, &seen);
                }
            });
            Self { directory, actions }
        }

        fn associations(&self) -> PathBuf {
            self.directory.path().join("data/keepassxc.json")
        }

        fn client(&self) -> (KeePassXc, Receiver<Wake>) {
            let (wake, wakes) = mpsc::channel();
            let sockets = vec![
                self.directory.path().join("absent"),
                self.directory.path().join("socket"),
            ];
            (KeePassXc::at(sockets, self.associations(), wake), wakes)
        }

        fn count(&self, action: &str) -> usize {
            let actions = self.actions.lock().unwrap();
            actions.iter().filter(|seen| *seen == action).count()
        }
    }

    fn serve(
        mut stream: UnixStream,
        mut locked: bool,
        known: &mut Vec<String>,
        actions: &Mutex<Vec<String>>,
    ) {
        let key = SecretKey::from_bytes([7; 32]);
        let mut cipher = None;
        let mut associated = false;
        let reader = BufReader::new(stream.try_clone().unwrap());
        for message in serde_json::Deserializer::from_reader(reader).into_iter::<Value>() {
            let Ok(message) = message else { return };
            let action = message["action"].as_str().unwrap().to_owned();
            actions.lock().unwrap().push(action.clone());
            if action == "change-public-keys" {
                let theirs = BASE64_STANDARD
                    .decode(message["publicKey"].as_str().unwrap())
                    .unwrap();
                let theirs: [u8; 32] = theirs.try_into().unwrap();
                cipher = Some(SalsaBox::new(&PublicKey::from(theirs), &key));
                let mine = BASE64_STANDARD.encode(key.public_key().as_bytes());
                let answer = json!({"action": action, "publicKey": mine, "success": "true"});
                send(&mut stream, &answer).unwrap();
                continue;
            }
            let cipher = cipher.as_ref().unwrap();
            let decode = |name: &str| BASE64_STANDARD.decode(message[name].as_str().unwrap());
            let mut nonce: [u8; 24] = decode("nonce").unwrap().try_into().unwrap();
            let text = cipher
                .decrypt(&Nonce::from(nonce), decode("message").unwrap().as_slice())
                .unwrap();
            let request: Value = serde_json::from_slice(&text).unwrap();
            let is_known = |key: &Value| known.iter().any(|known| known == key);
            let refused = |code: u32| Err(code);
            let answer = match action.as_str() {
                _ if locked => {
                    if message["triggerUnlock"] == "true" {
                        locked = false;
                    }
                    refused(DATABASE_NOT_OPENED)
                }
                "get-databasehash" => Ok(json!({"hash": "h"})),
                "lock-database" => {
                    locked = true;
                    send(&mut stream, &json!({"action": "database-locked"})).unwrap();
                    Ok(json!({}))
                }
                "associate" => {
                    known.push(request["idKey"].as_str().unwrap().into());
                    associated = true;
                    Ok(json!({"id": "veshell"}))
                }
                "test-associate" if is_known(&request["key"]) => {
                    associated = true;
                    Ok(json!({}))
                }
                "get-logins" if associated && is_known(&request["keys"][0]["key"]) => {
                    match request["url"].as_str().unwrap() {
                        "app://steam" => Ok(json!({"entries": [{"uuid": STEAM, "name": "Steam",
                            "login": "gamer", "password": "pw", "group": "Root"}]})),
                        _ => refused(NO_LOGINS_FOUND),
                    }
                }
                "get-totp" if associated => Ok(json!({"totp": "123456"})),
                _ => refused(ASSOCIATION_FAILED),
            };
            let answer = match answer {
                Ok(answer) => {
                    increment(&mut nonce);
                    let boxed = cipher
                        .encrypt(&Nonce::from(nonce), answer.to_string().as_bytes())
                        .unwrap();
                    json!({"action": action, "nonce": BASE64_STANDARD.encode(nonce),
                        "message": BASE64_STANDARD.encode(boxed)})
                }
                Err(code) => json!({"action": action, "errorCode": code.to_string()}),
            };
            send(&mut stream, &answer).unwrap();
            if !locked && message["triggerUnlock"] == "true" {
                send(&mut stream, &json!({"action": "database-unlocked"})).unwrap();
            }
        }
    }

    #[test]
    fn associates_once_then_finds_and_reads() {
        let server = Server::start(false);
        let (mut keepassxc, _wakes) = server.client();
        assert_eq!(keepassxc.status(), Status::Ready);
        let accounts = keepassxc.find("app://steam").unwrap();
        assert_eq!(
            accounts,
            [Account {
                id: STEAM.into(),
                title: "Steam".into(),
                user_name: "gamer".into()
            }]
        );
        assert_eq!(keepassxc.get(STEAM, Field::Password), Ok(Secret::new("pw")));
        assert_eq!(keepassxc.get(STEAM, Field::Totp), Ok(Secret::new("123456")));
        assert_eq!(server.count("get-logins"), 1, "the password was held");
        assert_eq!(keepassxc.find("https://evil.org"), Ok(Vec::new()));

        let mode = fs::metadata(server.associations()).unwrap().permissions();
        assert_eq!(mode.mode() & 0o777, 0o600);
        drop(keepassxc);
        let (mut again, _wakes) = server.client();
        assert_eq!(again.find("app://steam").unwrap().len(), 1);
        assert_eq!(server.count("associate"), 1, "accepted once");
    }

    #[test]
    fn a_password_no_longer_held_is_read_again() {
        let server = Server::start(false);
        let (mut keepassxc, _wakes) = server.client();
        keepassxc.find("app://steam").unwrap();
        assert!(keepassxc.next_tick().is_some());
        keepassxc.tick();
        assert!(keepassxc.held.is_empty() && keepassxc.next_tick().is_none());
        assert_eq!(keepassxc.get(STEAM, Field::Password), Ok(Secret::new("pw")));
        assert_eq!(server.count("get-logins"), 2);
        assert_eq!(
            keepassxc.get("never-found", Field::Password),
            Err(Error::NotFound)
        );
    }

    #[test]
    fn unlocks_and_locks_with_its_signals() {
        let server = Server::start(true);
        let (mut keepassxc, wakes) = server.client();
        assert_eq!(keepassxc.status(), Status::Locked);
        assert_eq!(keepassxc.find("app://steam"), Err(Error::Locked));
        assert_eq!(
            server.count("associate"),
            0,
            "nothing is asked while locked"
        );

        assert_eq!(keepassxc.unlock(None), Ok(Status::Locked));
        let wait = || wakes.recv_timeout(Duration::from_secs(5)).unwrap();
        assert!(matches!(wait(), Wake::Status(Status::Ready)));
        keepassxc.find("app://steam").unwrap();

        keepassxc.lock().unwrap();
        assert!(matches!(wait(), Wake::Status(Status::Locked)));
        assert_eq!(keepassxc.get(STEAM, Field::Password), Err(Error::Locked));
    }

    #[test]
    fn without_keepassxc_it_is_not_running() {
        let directory = tempfile::tempdir().unwrap();
        let (wake, _wakes) = mpsc::channel();
        let mut keepassxc = KeePassXc::at(
            vec![directory.path().join("absent")],
            directory.path().join("keepassxc.json"),
            wake,
        );
        assert_eq!(keepassxc.status(), Status::NotRunning);
        assert_eq!(keepassxc.find("app://steam"), Err(Error::Unavailable));
    }

    #[test]
    fn nonces_count_from_their_first_byte() {
        let mut nonce = [0; 24];
        nonce[0] = 255;
        increment(&mut nonce);
        assert_eq!(nonce[..3], [0, 1, 0]);
    }
}
