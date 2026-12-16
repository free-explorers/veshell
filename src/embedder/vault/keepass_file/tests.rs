use std::io::Write;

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
    assert_eq!(
        provider.get(&alice.id, Field::Totp),
        Err(Error::Unsupported)
    );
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
