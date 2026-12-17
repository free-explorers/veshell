//! The provider against a server of the tests': signing in (second step, new
//! device), the account's file, unlocking offline, synchronizing aside, a
//! session ended on the server.

use std::os::unix::fs::PermissionsExt;
use std::sync::{Arc, Mutex};

use super::vault::tests::{account, cipher};
use super::*;

const EMAIL: &str = "alice@example.org";

/// What the server knows and does.
struct Known {
    /// The master password's hash.
    hash: String,
    /// The user key, wrapped by the master key.
    user_key: String,
    /// Its vault, as the server sends it.
    vault: Value,
    /// Asks for an authenticator's code.
    second_step: bool,
    /// Verifies the device by e-mail.
    new_device: bool,
    access: String,
    refresh: String,
    /// The tokens given so far.
    given: u32,
    revoked: bool,
    /// Fails the synchronizations.
    sync_fails: bool,
    emails_sent: u32,
    /// The ciphers' revisions so far.
    revision: u32,
    /// What was sent to save ciphers.
    bodies: Vec<Value>,
}

#[derive(Clone)]
struct Server(Arc<Mutex<Known>>);

impl Server {
    fn tokens(account: &mut Known) -> Tokens {
        account.given += 1;
        account.access = format!("access-{}", account.given);
        account.refresh = format!("refresh-{}", account.given);
        Tokens {
            access: Secret::new(account.access.clone()),
            refresh: Some(Secret::new(account.refresh.clone())),
            key: Some(account.user_key.clone()),
        }
    }
}

impl Remote for Server {
    fn prelogin(&self, email: &str) -> Result<(Kdf, String), ApiError> {
        assert_eq!(email, EMAIL);
        Ok((
            Kdf::PBKDF2 {
                iterations: 5000.try_into().unwrap(),
            },
            EMAIL.to_owned(),
        ))
    }

    fn password_grant(
        &self,
        _email: &str,
        hash: &Secret,
        second: Option<Second>,
    ) -> Result<Grant, ApiError> {
        let mut account = self.0.lock().unwrap();
        if hash.expose() != account.hash {
            return Err(ApiError::WrongCredentials);
        }
        if account.second_step {
            match second {
                None => return Ok(Grant::SecondStep(vec![0, 1, 7])),
                Some(Second::Code {
                    provider: 0,
                    code: "424242",
                }) => {}
                Some(_) => {
                    return Err(ApiError::Refused(
                        "invalid_grant: two-step token is invalid".into(),
                    ))
                }
            }
        }
        if account.new_device {
            match second {
                None => return Ok(Grant::NewDevice),
                Some(Second::NewDevice("777777")) => {}
                Some(_) => {
                    return Err(ApiError::Refused(
                        "invalid_grant: two-step token is invalid".into(),
                    ))
                }
            }
        }
        Ok(Grant::Tokens(Self::tokens(&mut account)))
    }

    fn refresh(&self, refresh: &Secret) -> Result<Tokens, ApiError> {
        let mut account = self.0.lock().unwrap();
        if account.revoked || refresh.expose() != account.refresh {
            return Err(ApiError::Unauthorized);
        }
        Ok(Self::tokens(&mut account))
    }

    fn sync(&self, access: &Secret) -> Result<Zeroizing<Vec<u8>>, ApiError> {
        let account = self.0.lock().unwrap();
        if account.revoked || access.expose() != account.access {
            return Err(ApiError::Unauthorized);
        }
        if account.sync_fails {
            return Err(ApiError::Server(500));
        }
        Ok(Zeroizing::new(serde_json::to_vec(&account.vault).unwrap()))
    }

    fn save_cipher(
        &self,
        access: &Secret,
        id: Option<&str>,
        body: &Value,
    ) -> Result<String, ApiError> {
        let mut account = self.0.lock().unwrap();
        if account.revoked || access.expose() != account.access {
            return Err(ApiError::Unauthorized);
        }
        account.revision += 1;
        let revision = format!("revision-{}", account.revision);
        let mut saved = body.clone();
        saved["revisionDate"] = json!(revision);
        account.bodies.push(body.clone());
        let ciphers = account.vault["Ciphers"].as_array_mut().unwrap();
        match id {
            Some(id) => {
                let cipher = ciphers
                    .iter_mut()
                    .find(|cipher| cipher["id"] == id)
                    .ok_or(ApiError::Server(404))?;
                if body["lastKnownRevisionDate"] != cipher["revisionDate"] {
                    return Err(ApiError::Refused(
                        "The client copy of this cipher is out of date.".into(),
                    ));
                }
                saved["id"] = json!(id);
                *cipher = saved;
                Ok(id.to_owned())
            }
            None => {
                let id = uuid::Uuid::new_v4().to_string();
                saved["id"] = json!(id);
                ciphers.push(saved);
                Ok(id)
            }
        }
    }

    fn delete_cipher(&self, access: &Secret, id: &str) -> Result<(), ApiError> {
        let mut account = self.0.lock().unwrap();
        if account.revoked || access.expose() != account.access {
            return Err(ApiError::Unauthorized);
        }
        let ciphers = account.vault["Ciphers"].as_array_mut().unwrap();
        let cipher = ciphers
            .iter_mut()
            .find(|cipher| cipher["id"] == id)
            .ok_or(ApiError::Server(404))?;
        cipher["deletedDate"] = json!("2026-12-16T00:00:00.000Z");
        Ok(())
    }

    fn send_email_code(&self, _email: &str, hash: &Secret) -> Result<(), ApiError> {
        let mut account = self.0.lock().unwrap();
        if hash.expose() != account.hash {
            return Err(ApiError::WrongCredentials);
        }
        account.emails_sent += 1;
        Ok(())
    }
}

/// The server's vault: its keys spelled as the server spells them.
fn vault(user_key: &str, ciphers: Vec<Value>) -> Value {
    json!({
        "Profile": {"Key": user_key, "Organizations": []},
        "Ciphers": ciphers,
        "Domains": {
            "EquivalentDomains": [["example.org", "example.net"]],
            "GlobalEquivalentDomains": [
                {"Type": 1, "Domains": ["youtube.com", "google.com"], "Excluded": false},
            ],
        },
    })
}

struct Setup {
    server: Server,
    provider: Bitwarden,
    wakes: Receiver<Wake>,
    keys: Keys,
    directory: tempfile::TempDir,
}

fn setup(second_step: bool, new_device: bool) -> Setup {
    let (master, user_key) = account("master");
    let keys = Keys::open(&master, &user_key).unwrap();
    let alice = cipher(
        &keys,
        "1",
        "Example",
        "alice",
        "alice-password",
        "https://example.org/login",
    );
    let server = Server(Arc::new(Mutex::new(Known {
        hash: server_hash(&master, "master").expose().to_owned(),
        user_key: user_key.clone(),
        vault: vault(&user_key, vec![alice]),
        second_step,
        new_device,
        access: String::new(),
        refresh: String::new(),
        given: 0,
        revoked: false,
        sync_fails: false,
        emails_sent: 0,
        revision: 0,
        bodies: Vec::new(),
    })));
    let directory = tempfile::tempdir().unwrap();
    let (wake, wakes) = mpsc::channel();
    let remote = server.clone();
    let provider = Bitwarden::at(
        directory.path().to_owned(),
        Box::new(move |server, _device| {
            assert_eq!(server.api, "https://api.bitwarden.eu");
            Ok(Arc::new(remote.clone()))
        }),
        wake,
    );
    Setup {
        server,
        provider,
        wakes,
        keys,
        directory,
    }
}

const SERVER: &str = "https://vault.bitwarden.eu";

fn sign_in(provider: &mut Bitwarden, step: Option<SignInStep>) -> Result<SignIn, Error> {
    provider.sign_in(SERVER, EMAIL, Secret::new("master"), step)
}

fn titles(accounts: Result<Vec<Account>, Error>) -> Vec<String> {
    accounts
        .unwrap()
        .into_iter()
        .map(|account| account.title)
        .collect()
}

/// Lets the synchronization due run aside, and takes it.
fn synchronize(setup: &mut Setup) {
    setup.provider.next_sync = Some(Instant::now());
    setup.provider.tick();
    assert!(setup.provider.syncing.is_some());
    loop {
        match setup.wakes.recv_timeout(Duration::from_secs(10)).unwrap() {
            Wake::Tick => break,
            _ => continue,
        }
    }
    setup.provider.tick();
}

#[test]
fn signing_in_with_a_second_step_then_using_the_vault() {
    let mut setup = setup(true, false);
    let provider = &mut setup.provider;
    assert_eq!(provider.status(), Status::NotSignedIn);
    assert_eq!(provider.find("https://example.org"), Err(Error::Locked));

    // A wrong master password, then the second step: the authenticator and
    // the e-mail, not the methods Veshell cannot take.
    assert_eq!(
        provider.sign_in(SERVER, EMAIL, Secret::new("wrong"), None),
        Err(Error::WrongPassword)
    );
    assert_eq!(
        sign_in(provider, None),
        Ok(SignIn::SecondStep {
            methods: vec![Method::Authenticator, Method::Email]
        })
    );
    assert_eq!(
        sign_in(provider, Some(SignInStep::SendEmail)),
        Ok(SignIn::EmailSent)
    );
    assert_eq!(setup.server.0.lock().unwrap().emails_sent, 1);
    let code = |code: &str| {
        Some(SignInStep::Code {
            method: Method::Authenticator,
            code: Secret::new(code),
        })
    };
    assert_eq!(sign_in(provider, code("000000")), Err(Error::WrongCode));
    assert_eq!(
        sign_in(provider, code(" 424242 ")),
        Ok(SignIn::Done {
            status: Status::Ready
        })
    );
    assert_eq!(provider.status(), Status::Ready);

    // Found by an equivalent domain; filled.
    assert_eq!(
        titles(provider.find("https://www.example.net")),
        ["Example"]
    );
    assert_eq!(
        titles(provider.find("https://example.com")),
        Vec::<String>::new()
    );
    assert_eq!(titles(provider.search("ALI")), ["Example"]);
    assert_eq!(
        provider.get("1", Field::Password).unwrap().expose(),
        "alice-password"
    );
    assert_eq!(
        provider.get("1", Field::UserName).unwrap().expose(),
        "alice"
    );
    assert_eq!(provider.get("9", Field::Password), Err(Error::NotFound));

    // The file is this user's alone, and holds no secret in the clear.
    let file = setup.directory.path().join("bitwarden.json");
    let mode = fs::metadata(&file).unwrap().permissions().mode();
    assert_eq!(mode & 0o777, 0o600);
    let content = fs::read_to_string(&file).unwrap();
    for secret in [
        "alice-password",
        "refresh-1",
        "access-1",
        "\"alice\"",
        "master",
    ] {
        assert!(!content.contains(secret), "{secret}");
    }
    let device = fs::read_to_string(setup.directory.path().join("bitwarden-device")).unwrap();
    assert!(uuid::Uuid::parse_str(&device).is_ok());
}

#[test]
fn a_new_device_is_verified_by_a_code() {
    let mut setup = setup(false, true);
    let provider = &mut setup.provider;
    assert_eq!(sign_in(provider, None), Ok(SignIn::NewDeviceCode));
    let code = |code: &str| {
        Some(SignInStep::NewDeviceCode {
            code: Secret::new(code),
        })
    };
    assert_eq!(sign_in(provider, code("123")), Err(Error::WrongCode));
    assert_eq!(
        sign_in(provider, code("777777")),
        Ok(SignIn::Done {
            status: Status::Ready
        })
    );
}

#[test]
fn locked_then_opened_offline_then_synchronized() {
    let mut setup = setup(false, false);
    assert!(sign_in(&mut setup.provider, None).is_ok());
    setup.provider.lock().unwrap();
    assert_eq!(setup.provider.status(), Status::Locked);
    assert_eq!(setup.provider.get("1", Field::Password), Err(Error::Locked));
    assert_eq!(
        setup.provider.unlock(Some(Secret::new("wrong"))),
        Err(Error::WrongPassword)
    );
    // The server is away: the vault opens from its file.
    setup.server.0.lock().unwrap().access = String::new();
    assert_eq!(
        setup.provider.unlock(Some(Secret::new("master"))),
        Ok(Status::Ready)
    );
    assert_eq!(
        titles(setup.provider.find("https://example.org")),
        ["Example"]
    );

    // An entry added elsewhere arrives with the next synchronization, which
    // refreshes the session first.
    let bob = cipher(
        &setup.keys,
        "2",
        "Bob's",
        "bob",
        "bob-password",
        "https://bob.example",
    );
    {
        let mut account = setup.server.0.lock().unwrap();
        let user_key = account.user_key.clone();
        let alice = account.vault["Ciphers"][0].clone();
        account.vault = vault(&user_key, vec![alice, bob]);
    }
    synchronize(&mut setup);
    assert_eq!(titles(setup.provider.search("")), ["Example", "Bob's"]);
    let file: AccountFile =
        serde_json::from_slice(&fs::read(setup.directory.path().join("bitwarden.json")).unwrap())
            .unwrap();
    let refresh = setup.server.0.lock().unwrap().refresh.clone();
    assert_eq!(setup.keys.unseal(&file.refresh).unwrap().expose(), refresh);
    assert_eq!(setup.provider.next_tick().is_some(), true);

    // The session ends on the server: signed out here too.
    setup.server.0.lock().unwrap().revoked = true;
    setup.provider.open.as_mut().unwrap().access = None;
    synchronize(&mut setup);
    assert_eq!(setup.provider.status(), Status::NotSignedIn);
    assert!(!setup.directory.path().join("bitwarden.json").exists());
    assert!(matches!(
        setup.wakes.try_recv(),
        Ok(Wake::Status(Status::NotSignedIn))
    ));
}

#[test]
fn a_refresh_token_given_before_a_failed_synchronization_is_kept() {
    let mut setup = setup(false, false);
    assert!(sign_in(&mut setup.provider, None).is_ok());
    // The access token expired, and the server fails once it gave a new
    // refresh token, the last one no longer valid.
    setup.provider.open.as_mut().unwrap().access = None;
    setup.server.0.lock().unwrap().sync_fails = true;
    synchronize(&mut setup);
    assert_eq!(setup.provider.status(), Status::Ready);
    let file: AccountFile =
        serde_json::from_slice(&fs::read(setup.directory.path().join("bitwarden.json")).unwrap())
            .unwrap();
    let refresh = setup.server.0.lock().unwrap().refresh.clone();
    assert_eq!(setup.keys.unseal(&file.refresh).unwrap().expose(), refresh);

    // The next one is made with it: still signed in.
    setup.server.0.lock().unwrap().sync_fails = false;
    synchronize(&mut setup);
    assert_eq!(setup.provider.status(), Status::Ready);
    assert!(setup.directory.path().join("bitwarden.json").exists());
}

#[test]
fn an_unreadable_session_is_synchronized_again_later() {
    let mut setup = setup(false, false);
    assert!(sign_in(&mut setup.provider, None).is_ok());
    setup.provider.open.as_mut().unwrap().file.refresh = "unreadable".to_owned();
    setup.provider.next_sync = Some(Instant::now());
    setup.provider.tick();
    assert!(setup.provider.syncing.is_none());
    assert!(setup
        .provider
        .next_tick()
        .is_some_and(|due| due > Instant::now() + Duration::from_secs(30)));
}

#[test]
fn signing_out_forgets_the_vault() {
    let mut setup = setup(false, false);
    assert!(sign_in(&mut setup.provider, None).is_ok());
    setup.provider.sign_out().unwrap();
    assert_eq!(setup.provider.status(), Status::NotSignedIn);
    assert!(!setup.directory.path().join("bitwarden.json").exists());
    assert_eq!(
        setup.provider.unlock(Some(Secret::new("master"))),
        Ok(Status::NotSignedIn)
    );
    // The device stays the same.
    assert!(setup.directory.path().join("bitwarden-device").exists());
}

#[test]
fn equivalent_domains_of_a_synchronization() {
    let domains = equivalent_domains(Some(&lower_keys(json!({
        "EquivalentDomains": [["a.com", "b.com"], []],
        "GlobalEquivalentDomains": [
            {"Type": 1, "Domains": ["c.com", "d.com"], "Excluded": false},
            {"Type": 2, "Domains": ["e.com", "f.com"], "Excluded": true},
        ],
    }))));
    assert_eq!(
        domains,
        [
            vec!["a.com".to_owned(), "b.com".to_owned()],
            vec!["c.com".to_owned(), "d.com".to_owned()],
        ]
    );
}

/// An entry of the server's, with an identifier as the server gives them.
const DANA: &str = "8b5a8f4e-2b7f-4b0e-9a55-3f1d2c6e7a10";

/// Signed in, with Dana's entry on the server beside Alice's: an address
/// matched exactly, a folder and a custom field Veshell does not write.
fn signed_in_with_dana() -> Setup {
    let mut setup = setup(false, false);
    let mut dana = cipher(
        &setup.keys,
        DANA,
        "Dana",
        "dana",
        "dana-password",
        "https://dana.example",
    );
    dana["login"]["uris"][0]["match"] = json!(3);
    dana["revisionDate"] = json!("revision-0");
    dana["folderId"] = json!("folder");
    dana["fields"] = json!([{"type": 0, "name": "kept", "value": "kept"}]);
    setup.server.0.lock().unwrap().vault["Ciphers"]
        .as_array_mut()
        .unwrap()
        .push(dana);
    assert!(sign_in(&mut setup.provider, None).is_ok());
    setup
}

fn server_cipher(setup: &Setup, id: &str) -> Value {
    let account = setup.server.0.lock().unwrap();
    account.vault["Ciphers"]
        .as_array()
        .unwrap()
        .iter()
        .find(|cipher| cipher["id"] == id)
        .unwrap()
        .clone()
}

#[test]
fn entries_are_listed_then_written_on_the_server() {
    let mut setup = signed_in_with_dana();
    let provider = &mut setup.provider;
    let listing = provider.entries("").unwrap();
    assert!(!listing.read_only);
    let titles: Vec<_> = listing.accounts.iter().map(|a| a.title.as_str()).collect();
    assert_eq!(titles, ["Dana", "Example"]);
    assert_eq!(listing.accounts[0].url, "https://dana.example");
    assert_eq!(
        provider.entry(DANA),
        Ok(EntryDetails {
            id: DANA.to_owned(),
            title: "Dana".into(),
            user_name: "dana".into(),
            urls: vec!["https://dana.example".into()],
            notes: String::new(),
            has_password: true,
            has_totp: false,
        })
    );

    // A new entry: encrypted before it is sent, then read back.
    let new = provider
        .save(EntryChange {
            id: None,
            title: " Nina ".into(),
            user_name: "nina".into(),
            password: Some(Secret::new("nina-password")),
            urls: vec!["https://nina.example".into(), " ".into()],
            notes: "Nina's notes".into(),
        })
        .unwrap();
    assert_eq!(new.title, "Nina");
    assert_eq!(new.urls, ["https://nina.example"]);
    assert_eq!(new.notes, "Nina's notes");
    assert_eq!(
        provider.get(&new.id, Field::Password).unwrap().expose(),
        "nina-password"
    );
    let sent = setup.server.0.lock().unwrap().bodies[0].to_string();
    for clear in ["Nina", "nina", "nina-password", "nina.example"] {
        assert!(!sent.contains(clear), "{clear}");
    }

    // Dana's entry changed: what Veshell does not write stays, the former
    // password goes to the history.
    let changed = setup
        .provider
        .save(EntryChange {
            id: Some(DANA.into()),
            title: "Dana's".into(),
            user_name: "dana".into(),
            password: Some(Secret::new("new-password")),
            urls: vec!["https://dana.example".into(), "https://dana.net".into()],
            notes: String::new(),
        })
        .unwrap();
    assert_eq!(changed.title, "Dana's");
    assert_eq!(
        setup.provider.get(DANA, Field::Password).unwrap().expose(),
        "new-password"
    );
    let dana = server_cipher(&setup, DANA);
    assert_eq!(dana["folderId"], "folder");
    assert_eq!(dana["fields"][0]["name"], "kept");
    assert_eq!(dana["login"]["uris"][0]["match"], 3);
    assert_eq!(dana["login"]["uris"][1]["match"], Value::Null);
    assert!(dana["login"]["passwordRevisionDate"].is_string());
    let history = dana["passwordHistory"].as_array().unwrap();
    assert_eq!(history.len(), 1);
    let former = history[0]["password"].as_str().unwrap();
    assert_eq!(setup.keys.unseal(former).unwrap().expose(), "dana-password");

    // Unchanged: nothing is sent.
    let sent = setup.server.0.lock().unwrap().bodies.len();
    setup
        .provider
        .save(EntryChange {
            id: Some(DANA.into()),
            title: "Dana's".into(),
            user_name: "dana".into(),
            password: None,
            urls: changed.urls.clone(),
            notes: String::new(),
        })
        .unwrap();
    assert_eq!(setup.server.0.lock().unwrap().bodies.len(), sent);

    // Deleted: in the account's trash, out of the list.
    setup.provider.delete(DANA).unwrap();
    assert!(server_cipher(&setup, DANA)["deletedDate"].is_string());
    assert_eq!(setup.provider.entry(DANA), Err(Error::NotFound));
    assert_eq!(setup.provider.delete("1"), Err(Error::NotFound));
}

#[test]
fn an_entry_changed_elsewhere_or_only_read_is_not_written() {
    let mut setup = signed_in_with_dana();
    let change = |password: &str| EntryChange {
        id: Some(DANA.into()),
        title: "Dana".into(),
        user_name: "dana".into(),
        password: Some(Secret::new(password)),
        urls: Vec::new(),
        notes: String::new(),
    };
    // The access token expired: refreshed, then written.
    setup.provider.open.as_mut().unwrap().access = Some(Secret::new("expired"));
    assert!(setup.provider.save(change("first")).is_ok());

    // Changed elsewhere since the last synchronization: refused, then read
    // again.
    setup.server.0.lock().unwrap().vault["Ciphers"][1]["revisionDate"] = json!("elsewhere");
    assert_eq!(setup.provider.save(change("second")), Err(Error::Failed));
    assert!(setup
        .provider
        .next_tick()
        .is_some_and(|due| due <= Instant::now()));
    synchronize(&mut setup);
    assert!(setup.provider.save(change("second")).is_ok());

    // In a collection the account only reads.
    setup.server.0.lock().unwrap().vault["Ciphers"][1]["edit"] = json!(false);
    synchronize(&mut setup);
    assert_eq!(setup.provider.save(change("third")), Err(Error::ReadOnly));
    assert_eq!(setup.provider.delete(DANA), Err(Error::ReadOnly));
}
