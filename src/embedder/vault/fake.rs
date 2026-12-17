//! A provider without a password manager, for the tests and the probe: a vault
//! in memory, opened with the password `master`, written in memory only.

use super::contract::{
    Account, Capabilities, EntryChange, EntryDetails, Error, Field, Listing, Secret, Status,
    UnlockWith,
};
use super::provider::Provider;

struct Entry {
    id: String,
    title: String,
    user_name: String,
    password: String,
    targets: Vec<String>,
    notes: String,
    /// Its one-time code, the same at every moment.
    totp: Option<&'static str>,
}

impl Entry {
    fn new(id: &str, title: &str, user_name: &str, target: &str) -> Self {
        Self {
            id: id.into(),
            title: title.into(),
            user_name: user_name.into(),
            password: format!("{user_name}-password"),
            targets: vec![target.into()],
            notes: String::new(),
            totp: None,
        }
    }

    fn account(&self) -> Account {
        Account {
            id: self.id.clone(),
            title: self.title.clone(),
            user_name: self.user_name.clone(),
            url: self.targets.first().cloned().unwrap_or_default(),
            has_totp: self.totp.is_some(),
        }
    }

    fn details(&self) -> EntryDetails {
        EntryDetails {
            id: self.id.clone(),
            title: self.title.clone(),
            user_name: self.user_name.clone(),
            urls: self.targets.clone(),
            notes: self.notes.clone(),
            has_password: !self.password.is_empty(),
            has_totp: self.totp.is_some(),
        }
    }

    /// Any port of `localhost` is the same one.
    fn matches(&self, target: &str) -> bool {
        self.targets.iter().any(|known| {
            known.eq_ignore_ascii_case(target)
                || (known == "http://localhost" && target.starts_with("http://localhost:"))
        })
    }
}

pub struct Fake {
    open: bool,
    entries: Vec<Entry>,
}

impl Default for Fake {
    fn default() -> Self {
        Self {
            open: false,
            entries: vec![
                Entry {
                    totp: Some("123456"),
                    ..Entry::new("1", "Example", "alice", "https://example.org")
                },
                Entry::new("2", "Local", "bob", "http://localhost"),
                Entry::new("3", "Alpha", "carol", "app://probe-alpha"),
            ],
        }
    }
}

impl Fake {
    fn accounts(&self, keep: impl Fn(&Entry) -> bool) -> Result<Vec<Account>, Error> {
        if !self.open {
            return Err(Error::Locked);
        }
        Ok(self
            .entries
            .iter()
            .filter(|entry| keep(entry))
            .map(Entry::account)
            .collect())
    }

    fn entry_mut(&mut self, account: &str) -> Result<&mut Entry, Error> {
        if !self.open {
            return Err(Error::Locked);
        }
        self.entries
            .iter_mut()
            .find(|entry| entry.id == account)
            .ok_or(Error::NotFound)
    }
}

impl Provider for Fake {
    fn capabilities(&self) -> Capabilities {
        Capabilities {
            unlock: UnlockWith::Password,
            sign_in: false,
            edit: true,
            create: false,
            lock: true,
            sync: true,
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

    fn sync(&mut self) -> Result<(), Error> {
        if self.open {
            Ok(())
        } else {
            Err(Error::Locked)
        }
    }

    fn find(&mut self, target: &str) -> Result<Vec<Account>, Error> {
        self.accounts(|entry| entry.matches(target))
    }

    fn search(&mut self, text: &str) -> Result<Vec<Account>, Error> {
        let text = text.to_lowercase();
        self.accounts(|entry| {
            entry.title.to_lowercase().contains(&text) || entry.user_name.contains(&text)
        })
    }

    fn entries(&mut self, text: &str) -> Result<Listing, Error> {
        Ok(Listing {
            accounts: self.search(text)?,
            read_only: false,
        })
    }

    fn entry(&mut self, account: &str) -> Result<EntryDetails, Error> {
        Ok(self.entry_mut(account)?.details())
    }

    fn save(&mut self, change: EntryChange) -> Result<EntryDetails, Error> {
        let entry = match &change.id {
            Some(id) => self.entry_mut(id)?,
            None => {
                if !self.open {
                    return Err(Error::Locked);
                }
                let last = self
                    .entries
                    .iter()
                    .filter_map(|entry| entry.id.parse::<u32>().ok());
                let id = (last.max().unwrap_or(0) + 1).to_string();
                self.entries.push(Entry::new(&id, "", "", ""));
                self.entries.last_mut().expect("just pushed")
            }
        };
        entry.title = change.title;
        entry.user_name = change.user_name;
        entry.targets = change.urls;
        entry.notes = change.notes;
        if let Some(password) = change.password {
            entry.password = password.expose().to_owned();
        }
        Ok(entry.details())
    }

    fn delete(&mut self, account: &str) -> Result<(), Error> {
        self.entry_mut(account)?;
        self.entries.retain(|entry| entry.id != account);
        Ok(())
    }

    fn get(&mut self, account: &str, field: Field) -> Result<Secret, Error> {
        let entry = self.entry_mut(account)?;
        Ok(Secret::new(match field {
            Field::UserName => entry.user_name.as_str(),
            Field::Password => entry.password.as_str(),
            Field::Totp => entry.totp.ok_or(Error::NotFound)?,
        }))
    }
}
