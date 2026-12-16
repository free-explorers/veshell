//! A provider without a password manager, for the tests and the probe: a vault
//! in memory, opened with the password `master`.

use super::contract::{Account, Capabilities, Error, Field, Secret, Status, UnlockWith};
use super::provider::Provider;

struct Entry {
    id: &'static str,
    title: &'static str,
    user_name: &'static str,
    password: &'static str,
    target: &'static str,
}

const ENTRIES: [Entry; 3] = [
    Entry {
        id: "1",
        title: "Example",
        user_name: "alice",
        password: "alice-password",
        target: "https://example.org",
    },
    Entry {
        id: "2",
        title: "Local",
        user_name: "bob",
        password: "bob-password",
        target: "http://localhost",
    },
    Entry {
        id: "3",
        title: "Alpha",
        user_name: "carol",
        password: "carol-password",
        target: "app://alpha",
    },
];

#[derive(Default)]
pub struct Fake {
    open: bool,
}

impl Fake {
    fn accounts(&self, keep: impl Fn(&Entry) -> bool) -> Result<Vec<Account>, Error> {
        if !self.open {
            return Err(Error::Locked);
        }
        Ok(ENTRIES
            .iter()
            .filter(|entry| keep(entry))
            .map(|entry| Account {
                id: entry.id.into(),
                title: entry.title.into(),
                user_name: entry.user_name.into(),
                url: Default::default(),
            })
            .collect())
    }
}

impl Provider for Fake {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            unlock: UnlockWith::Password,
            sign_in: false,
            edit: false,
            create: false,
            lock: true,
            search: true,
            totp: true,
            find_may_ask: false,
        }
    }

    fn status(&mut self) -> Status {
        if self.open {
            Status::Ready
        } else {
            Status::Locked
        }
    }

    fn unlock(&mut self, password: Option<Secret>) -> Result<Status, Error> {
        if password.is_none_or(|password| password.expose() != "master") {
            return Err(Error::WrongPassword);
        }
        self.open = true;
        Ok(Status::Ready)
    }

    fn lock(&mut self) -> Result<(), Error> {
        self.open = false;
        Ok(())
    }

    /// Any port of `localhost` is the same one.
    fn find(&mut self, target: &str) -> Result<Vec<Account>, Error> {
        self.accounts(|entry| {
            target == entry.target
                || (entry.target == "http://localhost" && target.starts_with("http://localhost:"))
        })
    }

    fn search(&mut self, text: &str) -> Result<Vec<Account>, Error> {
        let text = text.to_lowercase();
        self.accounts(|entry| {
            entry.title.to_lowercase().contains(&text) || entry.user_name.contains(&text)
        })
    }

    fn get(&mut self, account: &str, field: Field) -> Result<Secret, Error> {
        if !self.open {
            return Err(Error::Locked);
        }
        let entry = ENTRIES
            .iter()
            .find(|entry| entry.id == account)
            .ok_or(Error::NotFound)?;
        Ok(Secret::new(match field {
            Field::UserName => entry.user_name,
            Field::Password => entry.password,
            Field::Totp => "123456",
        }))
    }
}
