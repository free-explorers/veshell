//! Command-line parsing for the compositor binary.
//!
//! The parser is deliberately small and pure: `--version` and `--help` must be
//! answered before logging, the DRM backend, Flutter or the session bus are
//! touched, so the caller runs [`Cli::parse`] first.

use std::path::PathBuf;

/// The executable to run this binary's own subcommands with
/// ([`Cli::BROWSER`], [`Cli::PREVIEW`]): its path, unless the file was replaced
/// since it started (`make install-local` in a running session), in which case
/// the running one, through `/proc/self/exe`. A helper must speak the
/// protocol of the compositor that starts it, not the new one's; and the path
/// of a replaced binary reads `… (deleted)`, which cannot be run.
pub fn own_executable() -> PathBuf {
    std::env::current_exe()
        .ok()
        .filter(|path| path.exists())
        .unwrap_or_else(|| PathBuf::from("/proc/self/exe"))
}

/// What the process should do after parsing its arguments.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    /// Start the compositor.
    Run,
    /// Print [`Cli::USAGE`] and exit successfully.
    Help,
    /// Print the embedded build identity and exit successfully.
    Version,
    /// Make the preview of a file, for the shell (see `crate::preview`).
    Preview {
        kind: String,
        path: PathBuf,
        directory: PathBuf,
    },
    /// Run the Browser's helper, for the compositor (see `crate::browser`).
    Browser,
    /// Run a password manager's provider, for the compositor (see
    /// `crate::vault`).
    VaultProvider { name: String },
    /// Open links or files in one of the shell's applications, in the
    /// running session (see `crate::open_request`).
    Open { app: String, targets: Vec<String> },
}

/// The parsed command line.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Cli {
    /// Whether `--session` was requested.
    pub session: bool,
    /// The requested action.
    pub action: Action,
}

impl Cli {
    /// Usage text shown by `--help` and after an argument error.
    pub const USAGE: &'static str = "\
Usage: veshell [OPTIONS]
       veshell open APPLICATION [URI]...

Commands:
  open            Open links or folders in an application of the running
                  session: veshell.browser or veshell.files

Options:
      --session   Start as a real session, using the DRM backend
  -V, --version   Print the installed binary's version and build identity
  -h, --help      Print this help
";

    /// The subcommand the shell runs to preview a file. Not in [Self::USAGE]:
    /// it is the shell's, not the user's.
    const PREVIEW: &'static str = "preview";

    /// The subcommand the compositor runs as the Browser's helper. Not in
    /// [Self::USAGE] either.
    pub const BROWSER: &'static str = "browser";

    /// The subcommand the compositor runs as a password manager's provider.
    /// Not in [Self::USAGE] either.
    pub const VAULT_PROVIDER: &'static str = "vault-provider";

    /// The subcommand the desktop files of the shell's applications run.
    const OPEN: &'static str = "open";

    /// Parses arguments after the program name.
    ///
    /// Unknown options are errors: a typo such as `--versoin` must not silently
    /// start a compositor on the current VT.
    pub fn parse<I>(arguments: I) -> Result<Self, String>
    where
        I: IntoIterator<Item = String>,
    {
        let mut session = false;
        let mut action = Action::Run;

        let mut arguments = arguments.into_iter().peekable();
        if arguments.peek().is_some_and(|first| first == Self::PREVIEW) {
            arguments.next();
            let rest: Vec<String> = arguments.collect();
            let [kind, path, directory] = <[String; 3]>::try_from(rest)
                .map_err(|_| "preview expects a kind, a file and a directory".to_string())?;
            return Ok(Self {
                session,
                action: Action::Preview {
                    kind,
                    path: path.into(),
                    directory: directory.into(),
                },
            });
        }

        if arguments.peek().is_some_and(|first| first == Self::BROWSER) {
            arguments.next();
            if let Some(extra) = arguments.next() {
                return Err(format!("unexpected argument `{extra}`"));
            }
            return Ok(Self {
                session,
                action: Action::Browser,
            });
        }

        if arguments
            .peek()
            .is_some_and(|first| first == Self::VAULT_PROVIDER)
        {
            arguments.next();
            let [name] = <[String; 1]>::try_from(arguments.collect::<Vec<_>>())
                .map_err(|_| "vault-provider expects a password manager".to_string())?;
            return Ok(Self {
                session,
                action: Action::VaultProvider { name },
            });
        }

        if arguments.peek().is_some_and(|first| first == Self::OPEN) {
            arguments.next();
            let app = arguments
                .next()
                .filter(|app| !app.starts_with('-'))
                .ok_or("open expects an application")?;
            return Ok(Self {
                session,
                action: Action::Open {
                    app,
                    targets: arguments.collect(),
                },
            });
        }

        for argument in arguments {
            match argument.as_str() {
                "--session" => session = true,
                "-V" | "--version" => action = Action::Version,
                "-h" | "--help" => action = Action::Help,
                other if other.starts_with('-') => {
                    return Err(format!("unrecognized option `{other}`"));
                }
                other => return Err(format!("unexpected argument `{other}`")),
            }
        }

        Ok(Self { session, action })
    }
}

#[cfg(test)]
mod tests {
    use super::{own_executable, Action, Cli};

    #[test]
    fn own_executable_can_be_run() {
        // The test binary is not replaced while it runs: its own path.
        let executable = own_executable();
        assert!(executable.exists());
        assert_eq!(executable, std::env::current_exe().unwrap());
    }

    fn parse(arguments: &[&str]) -> Result<Cli, String> {
        Cli::parse(arguments.iter().map(|argument| (*argument).to_owned()))
    }

    #[test]
    fn no_arguments_starts_the_compositor() {
        assert_eq!(
            parse(&[]),
            Ok(Cli {
                session: false,
                action: Action::Run,
            })
        );
    }

    #[test]
    fn session_is_kept_for_backend_selection() {
        assert_eq!(
            parse(&["--session"]),
            Ok(Cli {
                session: true,
                action: Action::Run,
            })
        );
    }

    #[test]
    fn version_wins_over_starting_a_session() {
        assert_eq!(
            parse(&["--session", "--version"]),
            Ok(Cli {
                session: true,
                action: Action::Version,
            })
        );
        assert_eq!(
            parse(&["-V"]),
            Ok(Cli {
                session: false,
                action: Action::Version,
            })
        );
    }

    #[test]
    fn help_is_available() {
        assert_eq!(
            parse(&["--help"]),
            Ok(Cli {
                session: false,
                action: Action::Help,
            })
        );
        assert_eq!(parse(&["-h"]).unwrap().action, Action::Help);
    }

    #[test]
    fn open_takes_an_application_and_addresses() {
        assert_eq!(
            parse(&["open", "veshell.browser", "https://a.example/", "-x"])
                .unwrap()
                .action,
            Action::Open {
                app: "veshell.browser".to_owned(),
                targets: vec!["https://a.example/".to_owned(), "-x".to_owned()],
            }
        );
        assert!(parse(&["open"]).is_err());
        assert!(parse(&["open", "--session"]).is_err());
    }

    #[test]
    fn preview_takes_a_kind_a_file_and_a_directory() {
        assert_eq!(
            parse(&["preview", "pdf", "/a/b.pdf", "/tmp/out"])
                .unwrap()
                .action,
            Action::Preview {
                kind: "pdf".to_owned(),
                path: "/a/b.pdf".into(),
                directory: "/tmp/out".into(),
            }
        );
        assert!(parse(&["preview", "pdf"]).is_err());
        // Only as the first argument.
        assert!(parse(&["--session", "preview", "pdf", "/a", "/b"]).is_err());
    }

    #[test]
    fn vault_provider_takes_a_name() {
        assert_eq!(
            parse(&["vault-provider", "keepass"]).unwrap().action,
            Action::VaultProvider {
                name: "keepass".into()
            }
        );
        assert!(parse(&["vault-provider"]).is_err());
        assert!(parse(&["vault-provider", "keepass", "x"]).is_err());
    }

    #[test]
    fn browser_takes_nothing() {
        assert_eq!(parse(&["browser"]).unwrap().action, Action::Browser);
        assert!(parse(&["browser", "x"]).is_err());
    }

    #[test]
    fn unknown_options_and_positionals_are_errors() {
        assert!(parse(&["--versoin"]).unwrap_err().contains("--versoin"));
        assert!(parse(&["launch"]).unwrap_err().contains("launch"));
        assert!(parse(&["-v"]).is_err());
    }
}
