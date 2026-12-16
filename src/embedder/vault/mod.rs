//! Password managers (see `docs/specifications/password_managers.md`). Each
//! is reached through a provider, a process of its own speaking one contract
//! ([`contract`]). Veshell's own providers are `veshell vault-provider NAME`.

pub mod bitwarden;
pub mod contract;
pub mod fake;
pub mod keepass_file;
pub mod keepassxc;
pub mod manager;
pub mod matching;
pub mod provider;

/// Runs the provider [name] until its standard input closes; answers the
/// process's exit code.
pub fn run(name: &str) -> i32 {
    let result = match name {
        "keepassxc" => provider::run(keepassxc::KeePassXc::new),
        "keepass" => provider::run(|_| keepass_file::KeePassFile::from_env()),
        "bitwarden" => provider::run(bitwarden::Bitwarden::new),
        "fake" => provider::run(|_| fake::Fake::default()),
        _ => {
            eprintln!("veshell: unknown password manager `{name}`");
            return 2;
        }
    };
    match result {
        Ok(()) => 0,
        Err(error) => {
            eprintln!("veshell vault-provider {name}: {error}");
            1
        }
    }
}
