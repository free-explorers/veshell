use std::io::Write;
use std::os::unix::fs::PermissionsExt;

use ::keepass::config::KdfConfig;
use ::keepass::db::{CustomDataItem, CustomDataValue, Value};

use super::*;

const PASSWORD: &str = "correct horse";

/// A database with logins, as a KeePass application writes it, in a
/// directory of its own.
struct Fixture {
    directory: tempfile::TempDir,
}

impl Fixture {
    fn path(&self) -> PathBuf {
        self.directory.path().join("vault.kdbx")
    }

    fn key_file(&self) -> PathBuf {
        self.directory.path().join("vault.keyx")
    }

    fn provider(&self) -> KeePassFile {
        KeePassFile::new(Some(self.path()), None)
    }
}

fn flag(value: bool) -> CustomDataItem {
    CustomDataItem {
        value: Some(CustomDataValue::String(value.to_string())),
        last_modification_time: None,
    }
}

/// Writes [database] at [path] with [password], and the key file's content
/// [key] if any.
fn save(database: &Database, path: &Path, key: Option<&[u8]>) {
    let mut database_key = DatabaseKey::new().with_password(PASSWORD);
    if let Some(key) = key {
        database_key = database_key.with_keyfile(&mut &key[..]).unwrap();
    }
    let mut file = File::create(path).unwrap();
    database.save(&mut file, database_key).unwrap();
    file.flush().unwrap();
}

/// The logins: two of example.org (one by an additional URL), one of
/// another site, one hidden from browsers, one in the recycle bin, one
/// referring to another's password, one without any address.
fn database() -> Database {
    // A cheap key derivation: the tests open it often.
    let mut database = Database::new();
    database.config.kdf_config = KdfConfig::Aes { rounds: 10 };
    let mut root = database.root_mut();
    let alice = {
        let mut entry = root.add_entry();
        entry.set_unprotected("Title", "Example");
        entry.set_unprotected("UserName", "alice");
        entry.set_protected("Password", "alice-password");
        entry.set_unprotected("URL", "https://example.org/login");
        entry.id().uuid().simple().to_string()
    };
    {
        let mut entry = root.add_entry();
        entry.set_unprotected("Title", "Example, mobile");
        entry.set_unprotected("UserName", "bob");
        entry.set_protected("Password", "bob-password");
        entry.set_unprotected("KP2A_URL", "https://m.example.org");
        // As KeePassXC writes a one-time code.
        entry.set_protected(
            "otp",
            "otpauth://totp/Example:bob?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&period=30&digits=6",
        );
    }
    {
        let mut entry = root.add_entry();
        entry.set_unprotected("Title", "Elsewhere");
        entry.set_unprotected("UserName", "carol");
        entry.set_protected("Password", "carol-password");
        entry.set_unprotected("URL", "https://elsewhere.net");
    }
    {
        let mut entry = root.add_entry();
        entry.set_unprotected("Title", "Shared");
        entry.set_unprotected("UserName", format!("{{REF:U@I:{}}}", alice.to_uppercase()));
        entry.set(
            "Password",
            Value::protected(format!("{{REF:P@I:{}}}", alice.to_uppercase())),
        );
        entry.set_unprotected("URL", "https://shared.example.org");
    }
    {
        let mut entry = root.add_entry();
        entry.set_unprotected("Title", "Notes only");
        entry.set_protected("Password", "no-address");
    }
    {
        let mut hidden = root.add_group();
        hidden.name = "Hidden".into();
        hidden.custom_data.insert(HIDE_ENTRIES.into(), flag(true));
        let mut entry = hidden.add_entry();
        entry.set_unprotected("Title", "Hidden");
        entry.set_unprotected("UserName", "dave");
        entry.set_unprotected("URL", "https://example.org");
        // Its subgroup shows them again.
        let mut shown = hidden.add_group();
        shown.custom_data.insert(HIDE_ENTRIES.into(), flag(false));
        let mut entry = shown.add_entry();
        entry.set_unprotected("Title", "Shown again");
        entry.set_unprotected("UserName", "erin");
        entry.set_unprotected("URL", "https://example.org");
    }
    let bin = {
        let mut bin = root.add_group();
        bin.name = "Recycle Bin".into();
        let mut entry = bin.add_entry();
        entry.set_unprotected("Title", "Deleted");
        entry.set_unprotected("UserName", "frank");
        entry.set_unprotected("URL", "https://example.org");
        bin.id().uuid()
    };
    database.meta.recyclebin_uuid = Some(bin);
    database.meta.recyclebin_enabled = Some(true);
    database
}

fn fixture() -> Fixture {
    let fixture = Fixture {
        directory: tempfile::tempdir().unwrap(),
    };
    save(&database(), &fixture.path(), None);
    fixture
}

fn names(accounts: &[Account]) -> Vec<&str> {
    accounts
        .iter()
        .map(|account| account.user_name.as_str())
        .collect()
}

#[test]
fn no_database_is_not_signed_in() {
    let mut provider = KeePassFile::new(None, None);
    assert_eq!(provider.status(), Status::NotSignedIn);
    let directory = tempfile::tempdir().unwrap();
    let mut gone = KeePassFile::new(Some(directory.path().join("gone.kdbx")), None);
    assert_eq!(gone.status(), Status::NotSignedIn);
    assert_eq!(
        gone.unlock(Some(Secret::new(PASSWORD))),
        Ok(Status::NotSignedIn)
    );
}

#[test]
fn opened_with_its_master_password() {
    let fixture = fixture();
    let mut provider = fixture.provider();
    assert_eq!(provider.status(), Status::Locked);
    assert_eq!(provider.find("https://example.org"), Err(Error::Locked));
    assert_eq!(
        provider.unlock(Some(Secret::new("wrong"))),
        Err(Error::WrongPassword)
    );
    assert_eq!(
        provider.unlock(Some(Secret::new(PASSWORD))),
        Ok(Status::Ready)
    );
    assert_eq!(provider.status(), Status::Ready);
    provider.lock().unwrap();
    assert_eq!(provider.status(), Status::Locked);
}

#[test]
fn logins_of_a_site_as_keepassxc_offers_them() {
    let fixture = fixture();
    let mut provider = fixture.provider();
    provider.unlock(Some(Secret::new(PASSWORD))).unwrap();
    // Neither hidden from browsers, nor deleted; a subgroup may show again.
    // The exact address first.
    let found = provider.find("https://example.org").unwrap();
    assert_eq!(names(&found), ["erin", "alice"]);
    // A subdomain's own login first, then its domain's.
    let mobile = provider.find("https://m.example.org").unwrap();
    assert_eq!(names(&mobile), ["bob", "alice", "erin"]);
    assert!(provider.find("https://example.com").unwrap().is_empty());
    assert_eq!(provider.find("example.org"), Err(Error::BadRequest));
    // An entry without any address is offered by the search only.
    let all = provider.search("").unwrap();
    assert_eq!(all.len(), 6);
    assert_eq!(names(&provider.search("ELSE").unwrap()), ["carol"]);
}

#[test]
fn secrets_are_given_one_at_a_time() {
    let fixture = fixture();
    let mut provider = fixture.provider();
    provider.unlock(Some(Secret::new(PASSWORD))).unwrap();
    let alice = &provider.search("alice").unwrap()[0];
    assert_eq!(
        provider.get(&alice.id, Field::Password).unwrap().expose(),
        "alice-password"
    );
    assert_eq!(
        provider.get(&alice.id, Field::UserName).unwrap().expose(),
        "alice"
    );
    // Without a one-time code; with one, the code of the moment.
    assert!(!alice.has_totp);
    assert_eq!(provider.get(&alice.id, Field::Totp), Err(Error::NotFound));
    let bob = &provider.search("bob").unwrap()[0];
    assert!(bob.has_totp);
    assert!(provider.entry(&bob.id).unwrap().has_totp);
    let code = provider.get(&bob.id, Field::Totp).unwrap();
    assert_eq!(code.expose().len(), 6);
    assert!(code.expose().bytes().all(|byte| byte.is_ascii_digit()));
    assert_eq!(
        provider.get("nobody", Field::Password),
        Err(Error::NotFound)
    );
    // A reference reads the other entry's field.
    let shared = &provider.find("https://shared.example.org").unwrap()[0];
    assert_eq!(shared.user_name, "alice");
    assert_eq!(
        provider.get(&shared.id, Field::Password).unwrap().expose(),
        "alice-password"
    );
}

#[test]
fn opened_with_its_key_file_too() {
    let fixture = Fixture {
        directory: tempfile::tempdir().unwrap(),
    };
    let key = b"0123456789abcdef0123456789abcdef";
    std::fs::write(fixture.key_file(), key).unwrap();
    save(&database(), &fixture.path(), Some(key));
    let mut without = fixture.provider();
    assert_eq!(
        without.unlock(Some(Secret::new(PASSWORD))),
        Err(Error::WrongPassword)
    );
    let mut with = KeePassFile::new(Some(fixture.path()), Some(fixture.key_file()));
    assert_eq!(with.unlock(Some(Secret::new(PASSWORD))), Ok(Status::Ready));
}

#[test]
fn read_again_once_the_file_changed() {
    let fixture = fixture();
    let mut provider = fixture.provider();
    provider.unlock(Some(Secret::new(PASSWORD))).unwrap();
    assert!(provider.next_tick().is_some());
    let mut changed = database();
    {
        let mut root = changed.root_mut();
        let mut entry = root.add_entry();
        entry.set_unprotected("Title", "New");
        entry.set_unprotected("UserName", "grace");
        entry.set_unprotected("URL", "https://example.org");
    }
    // Another modification time than the first write's.
    std::thread::sleep(Duration::from_millis(20));
    save(&changed, &fixture.path(), None);
    let later = SystemTime::now() + Duration::from_secs(1);
    File::options()
        .write(true)
        .open(fixture.path())
        .unwrap()
        .set_modified(later)
        .unwrap();
    provider.tick();
    let found = provider.find("https://example.org").unwrap();
    assert!(names(&found).contains(&"grace"), "{:?}", names(&found));
    // Gone: locked.
    std::fs::remove_file(fixture.path()).unwrap();
    provider.tick();
    assert_eq!(provider.status(), Status::NotSignedIn);
    assert_eq!(provider.find("https://example.org"), Err(Error::Locked));
}

#[test]
fn a_new_database_is_written_then_opened() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("Personal.kdbx");
    let mut provider = KeePassFile::new(Some(path.clone()), None);
    assert_eq!(provider.status(), Status::NotSignedIn);
    let started = Instant::now();
    assert_eq!(provider.create(Secret::new(PASSWORD)), Ok(Status::Ready));
    eprintln!("created and opened in {:?}", started.elapsed());
    assert_eq!(provider.search(""), Ok(Vec::new()));
    // The user's alone.
    let mode = fs::metadata(&path).unwrap().permissions().mode();
    assert_eq!(mode & 0o777, 0o600);

    // Another provider opens it with the same password, the name its file's.
    let mut again = KeePassFile::new(Some(path.clone()), None);
    assert_eq!(again.status(), Status::Locked);
    assert_eq!(
        again.unlock(Some(Secret::new("wrong"))),
        Err(Error::WrongPassword)
    );
    assert_eq!(again.unlock(Some(Secret::new(PASSWORD))), Ok(Status::Ready));
    let database = &again.opened().unwrap().database;
    assert_eq!(database.meta.database_name.as_deref(), Some("Personal"));
    assert!(matches!(
        database.config.kdf_config,
        KdfConfig::Argon2id {
            memory: NEW_KDF_MEMORY,
            ..
        }
    ));
}

#[test]
fn a_new_database_is_never_written_over_a_file() {
    let fixture = Fixture {
        directory: tempfile::tempdir().unwrap(),
    };
    std::fs::write(fixture.path(), b"kept").unwrap();
    let mut provider = fixture.provider();
    assert_eq!(
        provider.create(Secret::new(PASSWORD)),
        Err(Error::BadRequest)
    );
    assert_eq!(std::fs::read(fixture.path()).unwrap(), b"kept");
}

#[test]
fn a_new_database_needs_a_password_and_a_place() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("vault.kdbx");
    let mut provider = KeePassFile::new(Some(path.clone()), None);
    assert_eq!(provider.create(Secret::new("")), Err(Error::BadRequest));
    assert!(!path.exists());
    let mut nowhere = KeePassFile::new(None, None);
    assert_eq!(
        nowhere.create(Secret::new(PASSWORD)),
        Err(Error::BadRequest)
    );
    // A folder that is not there: nothing is left behind.
    let mut missing = KeePassFile::new(Some(directory.path().join("no/vault.kdbx")), None);
    assert_eq!(
        missing.create(Secret::new(PASSWORD)),
        Err(Error::Unavailable)
    );
}

fn opened(fixture: &Fixture) -> KeePassFile {
    let mut provider = fixture.provider();
    provider.unlock(Some(Secret::new(PASSWORD))).unwrap();
    provider
}

fn change(title: &str) -> EntryChange {
    EntryChange {
        id: None,
        title: title.into(),
        user_name: String::new(),
        password: None,
        urls: Vec::new(),
        notes: String::new(),
    }
}

/// The database as another application reads it from the file.
fn on_disk(fixture: &Fixture) -> Database {
    let mut file = File::open(fixture.path()).unwrap();
    Database::open(&mut file, DatabaseKey::new().with_password(PASSWORD)).unwrap()
}

#[test]
fn every_entry_is_listed_out_of_the_recycle_bin() {
    let fixture = fixture();
    let mut provider = opened(&fixture);
    let listing = provider.entries("").unwrap();
    assert!(!listing.read_only);
    let titles: Vec<&str> = listing.accounts.iter().map(|a| a.title.as_str()).collect();
    // Those hidden from browsers too, by title.
    assert_eq!(
        titles,
        [
            "Elsewhere",
            "Example",
            "Example, mobile",
            "Hidden",
            "Notes only",
            "Shared",
            "Shown again"
        ]
    );
    let mobile = &listing.accounts[2];
    assert_eq!(mobile.url, "https://m.example.org");
    assert_eq!(
        names(&provider.entries("CAROL").unwrap().accounts),
        ["carol"]
    );

    let shared = listing
        .accounts
        .iter()
        .find(|a| a.title == "Shared")
        .unwrap();
    let details = provider.entry(&shared.id).unwrap();
    assert_eq!(details.user_name, "alice");
    assert_eq!(details.urls, ["https://shared.example.org"]);
    assert!(details.has_password);
}

#[test]
fn a_new_entry_is_written_to_the_file() {
    let fixture = fixture();
    let mut provider = opened(&fixture);
    let saved = provider
        .save(EntryChange {
            user_name: "grace".into(),
            password: Some(Secret::new("grace-password")),
            urls: vec![
                "https://new.example".into(),
                " ".into(),
                "https://other.example".into(),
            ],
            notes: "A note".into(),
            ..change("New")
        })
        .unwrap();
    assert_eq!(saved.title, "New");
    assert_eq!(saved.urls, ["https://new.example", "https://other.example"]);
    assert_eq!(
        provider.get(&saved.id, Field::Password).unwrap().expose(),
        "grace-password"
    );
    // Another application reads it, nothing left beside the file.
    let database = on_disk(&fixture);
    let entry = database
        .iter_all_entries()
        .find(|entry| entry.get_title() == Some("New"))
        .unwrap();
    assert_eq!(entry.get_username(), Some("grace"));
    assert_eq!(entry.get_password(), Some("grace-password"));
    assert_eq!(entry.get("KP2A_URL"), Some("https://other.example"));
    assert_eq!(entry.get("Notes"), Some("A note"));
    let files: Vec<_> = std::fs::read_dir(fixture.directory.path())
        .unwrap()
        .map(|file| file.unwrap().file_name())
        .collect();
    assert_eq!(files, ["vault.kdbx"]);
    // A title is needed.
    assert_eq!(provider.save(change(" ")), Err(Error::BadRequest));
}

#[test]
fn a_change_keeps_the_entry_s_history_and_references() {
    let fixture = fixture();
    let mut provider = opened(&fixture);
    let shared = provider.entries("shared").unwrap().accounts.remove(0);
    let details = provider.entry(&shared.id).unwrap();
    provider
        .save(EntryChange {
            id: Some(shared.id.clone()),
            user_name: details.user_name.clone(),
            urls: details.urls.clone(),
            ..change("Shared, renamed")
        })
        .unwrap();
    let database = on_disk(&fixture);
    let entry = database
        .iter_all_entries()
        .find(|entry| entry.get_title() == Some("Shared, renamed"))
        .unwrap();
    // What was not changed still refers to the other entry.
    assert!(entry.get_username().unwrap().starts_with("{REF:U@I:"));
    assert!(entry.get_password().unwrap().starts_with("{REF:P@I:"));
    assert_eq!(entry.history.as_ref().unwrap().get_entries().len(), 1);
    // The password changed, given.
    provider
        .save(EntryChange {
            id: Some(shared.id.clone()),
            password: Some(Secret::new("its own")),
            user_name: details.user_name,
            urls: details.urls,
            ..change("Shared, renamed")
        })
        .unwrap();
    assert_eq!(
        provider.get(&shared.id, Field::Password).unwrap().expose(),
        "its own"
    );
}

#[test]
fn deleted_to_the_recycle_bin_then_for_good() {
    let fixture = fixture();
    let mut provider = opened(&fixture);
    let carol = provider.entries("carol").unwrap().accounts.remove(0);
    provider.delete(&carol.id).unwrap();
    assert!(provider.entries("carol").unwrap().accounts.is_empty());
    assert!(provider.find("https://elsewhere.net").unwrap().is_empty());
    let database = on_disk(&fixture);
    let bin = database.recycle_bin().unwrap();
    assert!(bin
        .entries()
        .any(|entry| entry.get_username() == Some("carol")));
    // From the recycle bin, for good.
    provider.delete(&carol.id).unwrap();
    assert!(on_disk(&fixture)
        .iter_all_entries()
        .all(|entry| entry.get_username() != Some("carol")));
}

#[test]
fn a_recycle_bin_is_made_when_there_is_none() {
    let fixture = Fixture {
        directory: tempfile::tempdir().unwrap(),
    };
    let mut database = Database::new();
    database.config.kdf_config = KdfConfig::Aes { rounds: 10 };
    database
        .root_mut()
        .add_entry()
        .set_unprotected("Title", "Only");
    save(&database, &fixture.path(), None);
    let mut provider = opened(&fixture);
    let only = provider.entries("").unwrap().accounts.remove(0);
    provider.delete(&only.id).unwrap();
    let database = on_disk(&fixture);
    let bin = database.recycle_bin().unwrap();
    assert_eq!(bin.name, "Recycle Bin");
    assert_eq!(bin.entries().count(), 1);
}

#[test]
fn a_change_is_made_to_the_file_as_it_is_now() {
    let fixture = fixture();
    let mut provider = opened(&fixture);
    // Another application adds an entry meanwhile.
    std::thread::sleep(Duration::from_millis(20));
    let mut database = on_disk(&fixture);
    database
        .root_mut()
        .add_entry()
        .set_unprotected("Title", "From elsewhere");
    save(&database, &fixture.path(), None);
    provider.save(change("From here")).unwrap();
    let titles: Vec<String> = on_disk(&fixture)
        .iter_all_entries()
        .filter_map(|entry| entry.get_title().map(str::to_owned))
        .collect();
    assert!(titles.contains(&"From elsewhere".to_owned()));
    assert!(titles.contains(&"From here".to_owned()));
}

#[test]
fn an_older_format_is_read_only() {
    let fixture = fixture();
    let mut provider = opened(&fixture);
    provider.open.as_mut().unwrap().database.config.version = DatabaseVersion::KDB3(1);
    assert!(provider.entries("").unwrap().read_only);
    assert_eq!(provider.save(change("New")), Err(Error::ReadOnly));
    let carol = provider.entries("carol").unwrap().accounts.remove(0);
    assert_eq!(provider.delete(&carol.id), Err(Error::ReadOnly));
}

#[test]
fn the_file_keeps_its_permissions() {
    use std::os::unix::fs::PermissionsExt;
    let fixture = fixture();
    std::fs::set_permissions(fixture.path(), std::fs::Permissions::from_mode(0o640)).unwrap();
    let mut provider = opened(&fixture);
    provider.save(change("New")).unwrap();
    let mode = std::fs::metadata(fixture.path())
        .unwrap()
        .permissions()
        .mode();
    assert_eq!(mode & 0o777, 0o640);
}
