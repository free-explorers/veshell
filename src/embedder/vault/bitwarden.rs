//! Bitwarden, through its command line client's local API (`bw serve`), run
//! on a socket only this process holds.
//!
//! Unlocking gives a session key, kept in memory here: `bw` is stopped while
//! idle, and started again with the key, without the master password.

use std::io;
use std::os::fd::AsRawFd;
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

use serde::de::DeserializeOwned;
use serde::Deserialize;
use serde_json::{json, Value};

use super::contract::{Account, Capabilities, Error, Field, Secret, Status, UnlockWith};
use super::http::{encode, Connection};
use super::provider::Provider;

/// How long `bw` (about 200 MB) is kept running unused.
const IDLE: Duration = Duration::from_secs(5 * 60);

/// How long `bw` may take to answer, a synchronization included.
const TIMEOUT: Duration = Duration::from_secs(20);

/// The type of an item that is a login.
const LOGIN: u8 = 1;

/// `bw serve`, running.
pub struct Server {
    http: Connection<UnixStream>,
    child: Option<Child>,
}

impl Server {
    /// Starts `bw serve`, with the vault open when [key] is given.
    fn start(key: Option<&Secret>) -> io::Result<Self> {
        let (socket, theirs) = UnixStream::pair()?;
        let fd = theirs.as_raw_fd();
        let mut command = Command::new("bw");
        command
            .args(["serve", "--hostname", &format!("fd+connected://{fd}")])
            .stdin(Stdio::null())
            // The provider's output is the contract's.
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .env_remove("BW_SESSION");
        if let Some(key) = key {
            command.env("BW_SESSION", key.expose());
        }
        unsafe {
            command.pre_exec(move || {
                let flags = libc::fcntl(fd, libc::F_GETFD);
                if flags < 0 || libc::fcntl(fd, libc::F_SETFD, flags & !libc::FD_CLOEXEC) < 0 {
                    return Err(io::Error::last_os_error());
                }
                Ok(())
            });
        }
        let child = command.spawn()?;
        let mut server = Self::on(socket)?;
        server.child = Some(child);
        Ok(server)
    }

    fn on(socket: UnixStream) -> io::Result<Self> {
        socket.set_read_timeout(Some(TIMEOUT))?;
        socket.set_write_timeout(Some(TIMEOUT))?;
        Ok(Self {
            http: Connection::new(socket),
            child: None,
        })
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        if let Some(child) = &mut self.child {
            // It has nothing to save: what it writes is written as it answers.
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

type Start = Box<dyn Fn(Option<&Secret>) -> io::Result<Server>>;

pub struct Bitwarden {
    start: Start,
    server: Option<Server>,
    /// Opens the vault for a new `bw`; none while it is locked.
    key: Option<Secret>,
    last_used: Instant,
}

/// What `bw serve` answers.
#[derive(Deserialize)]
struct Reply<T> {
    success: bool,
    message: Option<String>,
    data: Option<T>,
}

#[derive(Deserialize)]
struct StatusData {
    template: StatusTemplate,
}

#[derive(Deserialize)]
struct StatusTemplate {
    status: String,
}

#[derive(Deserialize)]
struct UnlockData {
    raw: Secret,
}

#[derive(Deserialize)]
struct List {
    data: Vec<Item>,
}

/// An item as a list shows it: its secrets are not even read.
#[derive(Deserialize)]
struct Item {
    id: String,
    name: String,
    #[serde(rename = "type")]
    kind: u8,
    login: Option<ItemLogin>,
}

#[derive(Deserialize)]
struct ItemLogin {
    username: Option<String>,
}

#[derive(Deserialize)]
struct FullItem {
    /// Not zero: the vault asks for the master password again.
    #[serde(default)]
    reprompt: u8,
    login: Option<FullLogin>,
}

#[derive(Deserialize)]
struct FullLogin {
    username: Option<String>,
    password: Option<Secret>,
}

#[derive(Deserialize)]
struct Text {
    data: Secret,
}

impl Bitwarden {
    pub fn new() -> Self {
        Self::starting(Box::new(Server::start))
    }

    fn starting(start: Start) -> Self {
        Self {
            start,
            server: None,
            key: None,
            last_used: Instant::now(),
        }
    }

    /// Sends a request to `bw`, started if need be.
    fn request<T: DeserializeOwned>(
        &mut self,
        method: &str,
        path: &str,
        body: Option<&Value>,
    ) -> Result<Reply<T>, Error> {
        self.last_used = Instant::now();
        if self.server.is_none() {
            let server = (self.start)(self.key.as_ref()).map_err(|error| {
                eprintln!("veshell: unable to start bw: {error}");
                Error::Unavailable
            })?;
            self.server = Some(server);
        }
        let server = self.server.as_mut().ok_or(Error::Failed)?;
        let reply = server.http.request(method, path, body).and_then(|body| {
            serde_json::from_slice(&body).map_err(|_| io::ErrorKind::Other.into())
        });
        reply.map_err(|error| {
            // Its answers can no longer be told apart: the next request
            // starts another one.
            eprintln!("veshell: bw failed to answer: {error}");
            self.server = None;
            Error::Failed
        })
    }

    /// A request on the open vault.
    fn read<T: DeserializeOwned>(&mut self, path: &str) -> Result<T, Error> {
        if self.key.is_none() {
            return Err(Error::Locked);
        }
        let reply = self.request("GET", path, None)?;
        if reply.success {
            return reply.data.ok_or(Error::Failed);
        }
        match reply.message.as_deref() {
            // Locked elsewhere (`bw lock`, `bw logout`): the key is no good.
            Some("Vault is locked." | "You are not logged in.") => {
                self.forget();
                Err(Error::Locked)
            }
            _ => Err(Error::NotFound),
        }
    }

    fn accounts(&mut self, query: &str) -> Result<Vec<Account>, Error> {
        let list: List = self.read(&format!("/list/object/items?{query}"))?;
        Ok(list
            .data
            .into_iter()
            .filter(|item| item.kind == LOGIN)
            .map(|item| Account {
                id: item.id,
                title: item.name,
                user_name: item
                    .login
                    .and_then(|login| login.username)
                    .unwrap_or_default(),
            })
            .collect())
    }

    fn forget(&mut self) {
        self.key = None;
        self.server = None;
    }

    /// Brings the changes made on the other devices; without a network, the
    /// vault stays as it was.
    fn synchronize(&mut self) {
        let _ = self.request::<Value>("POST", "/sync", None);
    }
}

impl Provider for Bitwarden {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            unlock: UnlockWith::Password,
            lock: true,
            search: true,
            totp: true,
            find_may_ask: false,
        }
    }

    fn status(&mut self) -> Status {
        if self.key.is_some() {
            return Status::Ready;
        }
        match self.request::<StatusData>("GET", "/status", None) {
            Ok(Reply {
                data: Some(StatusData { template }),
                ..
            }) if template.status != "unauthenticated" => Status::Locked,
            Err(Error::Unavailable) => Status::NotInstalled,
            // Signed out, `bw serve` says so and ends.
            _ => {
                self.server = None;
                Status::NotSignedIn
            }
        }
    }

    fn unlock(&mut self, password: Option<Secret>) -> Result<Status, Error> {
        let password = password.ok_or(Error::BadRequest)?;
        match self.status() {
            Status::Locked => {}
            status => return Ok(status),
        }
        let body = json!({ "password": password.expose() });
        let reply: Reply<UnlockData> = self.request("POST", "/unlock", Some(&body))?;
        if !reply.success {
            return Err(Error::WrongPassword);
        }
        self.key = Some(reply.data.ok_or(Error::Failed)?.raw);
        self.synchronize();
        Ok(Status::Ready)
    }

    fn lock(&mut self) -> Result<(), Error> {
        // Locked by `bw` too, which makes the key useless.
        let locked = match self.key {
            Some(_) => self.request::<Value>("POST", "/lock", None).map(|_| ()),
            None => Ok(()),
        };
        self.forget();
        locked
    }

    fn find(&mut self, target: &str) -> Result<Vec<Account>, Error> {
        self.accounts(&format!("url={}", encode(target)))
    }

    fn search(&mut self, text: &str) -> Result<Vec<Account>, Error> {
        self.accounts(&format!("search={}", encode(text)))
    }

    fn get(&mut self, account: &str, field: Field) -> Result<Secret, Error> {
        if uuid::Uuid::parse_str(account).is_err() {
            return Err(Error::NotFound);
        }
        let item: FullItem = self.read(&format!("/object/item/{account}"))?;
        let login = item.login.ok_or(Error::NotFound)?;
        match field {
            Field::UserName => login.username.map(Secret::new).ok_or(Error::NotFound),
            _ if item.reprompt != 0 => Err(Error::Protected),
            Field::Password => login.password.ok_or(Error::NotFound),
            Field::Totp => self
                .read::<Text>(&format!("/object/totp/{account}"))
                .map(|text| text.data),
        }
    }

    fn next_tick(&self) -> Option<Instant> {
        self.server.as_ref().map(|_| self.last_used + IDLE)
    }

    /// Idle: synchronizes, as nobody waits for it, then stops `bw`.
    fn tick(&mut self) {
        if self.key.is_some() {
            self.synchronize();
        }
        self.server = None;
    }
}

#[cfg(test)]
mod tests {
    use std::io::{BufRead, BufReader, Read, Write};
    use std::sync::{Arc, Mutex};

    use super::*;

    const ID: &str = "8f38d0fd-fdc4-4243-8e68-f7a499d70515";

    /// `bw serve` as 2026.11 answers, with the keys it was started with.
    fn fake_bw(reprompt: u8) -> (Bitwarden, Arc<Mutex<Vec<Option<String>>>>) {
        let starts = Arc::new(Mutex::new(Vec::new()));
        let seen = starts.clone();
        let bitwarden = Bitwarden::starting(Box::new(move |key| {
            let key = key.map(|key| key.expose().to_owned());
            seen.lock().unwrap().push(key.clone());
            let (ours, theirs) = UnixStream::pair()?;
            std::thread::spawn(move || serve(theirs, key.as_deref() == Some("the-key"), reprompt));
            Server::on(ours)
        }));
        (bitwarden, starts)
    }

    fn serve(mut socket: UnixStream, mut open: bool, reprompt: u8) {
        let mut reader = BufReader::new(socket.try_clone().unwrap());
        loop {
            let mut head = Vec::new();
            loop {
                let mut line = String::new();
                if reader.read_line(&mut line).unwrap_or(0) == 0 {
                    return;
                }
                if line == "\r\n" {
                    break;
                }
                head.push(line);
            }
            let length = head
                .iter()
                .find_map(|line| line.strip_prefix("Content-Length: "))
                .map_or(0, |length| length.trim().parse().unwrap());
            let mut body = vec![0; length];
            reader.read_exact(&mut body).unwrap();
            let path = head[0].split(' ').nth(1).unwrap();
            let item = json!({"id": ID, "name": "Steam", "type": 1, "reprompt": reprompt,
                "login": {"username": "gamer", "password": "pw", "totp": null}});
            let note = json!({"id": "n", "name": "Note", "type": 2});
            let data = match path {
                "/status" => json!({"template": {"status": if open {"unlocked"} else {"locked"}}}),
                "/unlock" if body == br#"{"password":"right"}"# => {
                    open = true;
                    json!({"raw": "the-key"})
                }
                "/lock" => {
                    open = false;
                    json!({})
                }
                _ if !open => Value::Null,
                "/sync" => json!({}),
                "/list/object/items?url=app%3A%2F%2Fsteam" => json!({"data": [item, note]}),
                _ if path == format!("/object/item/{ID}") => item,
                _ if path == format!("/object/totp/{ID}") => json!({"data": "123456"}),
                _ => Value::Null,
            };
            let reply = if data.is_null() {
                let message = if open {
                    "Not found."
                } else {
                    "Vault is locked."
                };
                json!({"success": false, "message": message})
            } else {
                json!({"success": true, "data": data})
            }
            .to_string();
            let _ = write!(
                socket,
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{reply}",
                reply.len()
            );
        }
    }

    #[test]
    fn unlocks_finds_and_reads() {
        let (mut bitwarden, _) = fake_bw(0);
        assert_eq!(bitwarden.status(), Status::Locked);
        assert_eq!(bitwarden.find("app://steam"), Err(Error::Locked));
        assert_eq!(
            bitwarden.unlock(Some(Secret::new("wrong"))),
            Err(Error::WrongPassword)
        );
        assert_eq!(
            bitwarden.unlock(Some(Secret::new("right"))),
            Ok(Status::Ready)
        );
        let accounts = bitwarden.find("app://steam").unwrap();
        assert_eq!(accounts.len(), 1, "only the login: {accounts:?}");
        assert_eq!(accounts[0].user_name, "gamer");
        assert_eq!(bitwarden.get(ID, Field::Password), Ok(Secret::new("pw")));
        assert_eq!(bitwarden.get(ID, Field::Totp), Ok(Secret::new("123456")));
        assert_eq!(
            bitwarden.get("../status", Field::Password),
            Err(Error::NotFound)
        );
    }

    #[test]
    fn idle_stops_bw_and_the_key_opens_it_again() {
        let (mut bitwarden, starts) = fake_bw(0);
        bitwarden.unlock(Some(Secret::new("right"))).unwrap();
        bitwarden.tick();
        assert!(bitwarden.server.is_none());
        assert_eq!(bitwarden.status(), Status::Ready);
        assert_eq!(bitwarden.get(ID, Field::Password), Ok(Secret::new("pw")));
        assert_eq!(*starts.lock().unwrap(), [None, Some("the-key".into())]);

        bitwarden.lock().unwrap();
        assert_eq!(bitwarden.get(ID, Field::Password), Err(Error::Locked));
        assert_eq!(bitwarden.status(), Status::Locked);
    }

    #[test]
    fn a_protected_entry_gives_only_its_user_name() {
        let (mut bitwarden, _) = fake_bw(1);
        bitwarden.unlock(Some(Secret::new("right"))).unwrap();
        assert_eq!(bitwarden.get(ID, Field::UserName), Ok(Secret::new("gamer")));
        assert_eq!(bitwarden.get(ID, Field::Password), Err(Error::Protected));
        assert_eq!(bitwarden.get(ID, Field::Totp), Err(Error::Protected));
    }

    #[test]
    fn without_bw_it_is_not_installed() {
        let mut bitwarden = Bitwarden::starting(Box::new(|_| Err(io::ErrorKind::NotFound.into())));
        assert_eq!(bitwarden.status(), Status::NotInstalled);
    }
}
