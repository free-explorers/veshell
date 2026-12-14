//! `veshell open <application> <uri>...`: hands what another application
//! opens to the running Veshell session.

use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::time::Duration;

use super::{socket_path, OpenRequest};
use crate::portal::service::uri_for_path;

/// How long the session may take to acknowledge a request.
const REPLY_TIMEOUT: Duration = Duration::from_secs(5);

/// Sends [targets] (links, `file:` addresses or paths) to [app], in the
/// session this process is shown by. Returns the process's exit code.
pub fn run(app: &str, targets: &[String]) -> i32 {
    let variable = |name| std::env::var(name).ok().filter(|value| !value.is_empty());
    let (Some(runtime_directory), Some(display)) = (
        std::env::var_os("XDG_RUNTIME_DIR"),
        variable("WAYLAND_DISPLAY"),
    ) else {
        eprintln!("veshell: no Wayland session to open this in");
        return 1;
    };
    let directory = std::env::current_dir().unwrap_or_default();
    let request = OpenRequest {
        app: Some(app.to_owned()),
        uris: targets
            .iter()
            .map(|target| uri(target, &directory))
            .collect(),
        select: false,
        token: variable("XDG_ACTIVATION_TOKEN").or_else(|| variable("DESKTOP_STARTUP_ID")),
    };
    let path = socket_path(Path::new(&runtime_directory), &display);
    match send(&path, &request) {
        Ok(()) => 0,
        Err(error) => {
            eprintln!("veshell: this session is not a Veshell one ({error})");
            1
        }
    }
}

pub(super) fn send(path: &Path, request: &OpenRequest) -> std::io::Result<()> {
    let mut stream = UnixStream::connect(path)?;
    stream.set_read_timeout(Some(REPLY_TIMEOUT))?;
    let mut line = serde_json::to_vec(request)?;
    line.push(b'\n');
    stream.write_all(&line)?;
    let mut reply = String::new();
    BufReader::new(&stream).read_line(&mut reply)?;
    if reply.trim() == "ok" {
        Ok(())
    } else {
        Err(std::io::Error::other("the request was refused"))
    }
}

/// [target] as an address: a launcher gives a local file as an address or as
/// a path, relative to [directory] when the user typed it.
fn uri(target: &str, directory: &Path) -> String {
    if has_scheme(target) {
        return target.to_owned();
    }
    uri_for_path(&directory.join(target))
}

/// Whether [target] starts with a scheme: a letter, then letters, digits,
/// `+`, `-` or `.`, then a colon.
fn has_scheme(target: &str) -> bool {
    target.split_once(':').is_some_and(|(scheme, _)| {
        scheme.starts_with(|first: char| first.is_ascii_alphabetic())
            && scheme
                .chars()
                .all(|character| character.is_ascii_alphanumeric() || "+-.".contains(character))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_become_addresses() {
        let directory = Path::new("/home/ada");
        assert_eq!(uri("/tmp/a b", directory), "file:///tmp/a%20b");
        assert_eq!(uri("notes", directory), "file:///home/ada/notes");
        assert_eq!(uri("/tmp/1:2", directory), "file:///tmp/1%3A2");
    }

    #[test]
    fn addresses_are_kept() {
        let directory = Path::new("/home/ada");
        for address in ["https://example.com/?q=a:b", "file:///tmp/a%20b"] {
            assert_eq!(uri(address, directory), address);
        }
    }
}
