//! Waiting for the programs the compositor starts.
//!
//! While a process the shell started runs, the Dart VM has a thread in `wait()`
//! that takes the exit status of any child of the compositor. Waiting for a
//! child still lasts until it ended, but may find its status gone: nothing may
//! depend on that status. What needs it runs in a process of its own (see
//! `crate::lock::pam`).

use std::io::{self, Read};
use std::process::{Child, ExitStatus};

/// Waits until `child` ended. `None` if the Dart VM took its status.
pub fn wait(child: &mut Child) -> io::Result<Option<ExitStatus>> {
    match child.wait() {
        Ok(status) => Ok(Some(status)),
        Err(error) if error.raw_os_error() == Some(libc::ECHILD) => Ok(None),
        Err(error) => Err(error),
    }
}

/// What `child` writes on its piped standard output until it ends, whatever
/// its status. Unlike `Command::output`, which loses it with the status.
pub fn output(mut child: Child) -> io::Result<Vec<u8>> {
    let mut output = Vec::new();
    let read = match child.stdout.take() {
        Some(mut stdout) => stdout.read_to_end(&mut output),
        None => Ok(0),
    };
    wait(&mut child)?;
    read.map(|_| output)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::{Command, Stdio};

    fn shell(script: &str) -> Child {
        Command::new("/bin/sh")
            .args(["-c", script])
            .stdout(Stdio::piped())
            .spawn()
            .unwrap()
    }

    /// Takes the status of `child`, as the Dart VM does.
    fn take_status(child: &Child) {
        let pid = child.id() as libc::pid_t;
        // SAFETY: a plain system call, which accepts a null status.
        assert_eq!(unsafe { libc::waitpid(pid, std::ptr::null_mut(), 0) }, pid);
    }

    #[test]
    fn a_status_is_returned() {
        let status = wait(&mut shell("exit 3")).unwrap().unwrap();
        assert_eq!(status.code(), Some(3));
    }

    #[test]
    fn a_taken_status_is_no_error() {
        let mut child = shell("exit 0");
        take_status(&child);
        assert_eq!(wait(&mut child).unwrap(), None);
    }

    #[test]
    fn the_output_outlives_a_taken_status() {
        let child = shell("printf font");
        take_status(&child);
        assert_eq!(output(child).unwrap(), b"font");
    }
}
