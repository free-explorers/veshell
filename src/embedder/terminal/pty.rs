//! The terminal's pty, as alacritty's event loop drives it, with one addition:
//! the bytes the shell writes are scanned for the working-directory reports
//! (OSC 7) that the VT parser ignores.

use std::fs::File;
use std::io::{self, Read};
use std::sync::Arc;

use alacritty_terminal::event::{OnResize, WindowSize};
use alacritty_terminal::tty::{ChildEvent, EventedPty, EventedReadWrite, Pty};
use polling::{Event, PollMode, Poller};

/// The longest OSC payload kept: a path is far shorter, anything longer is not
/// a working directory.
const MAX_OSC_LENGTH: usize = 4096;

/// A pty whose reader reports the working directory the shell announces.
pub struct ScanningPty {
    pty: Pty,
    reader: ScanningReader,
}

impl ScanningPty {
    /// Wraps [pty]: [on_cwd] is called, on the pty's reader thread, with each
    /// local directory announced.
    pub fn new(pty: Pty, on_cwd: impl FnMut(String) + Send + 'static) -> io::Result<Self> {
        let file = pty.file().try_clone()?;
        Ok(Self {
            pty,
            reader: ScanningReader {
                file,
                scanner: OscScanner::default(),
                hostname: hostname(),
                on_cwd: Box::new(on_cwd),
            },
        })
    }
}

pub struct ScanningReader {
    /// The pty's own file, shared: the same open file, non-blocking.
    file: File,
    scanner: OscScanner,
    hostname: Option<String>,
    on_cwd: Box<dyn FnMut(String) + Send>,
}

impl Read for ScanningReader {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let read = self.file.read(buf)?;
        let Self {
            scanner,
            hostname,
            on_cwd,
            ..
        } = self;
        scanner.feed(&buf[..read], |payload| {
            if let Some(path) = osc7_path(payload, hostname.as_deref()) {
                on_cwd(path);
            }
        });
        Ok(read)
    }
}

impl EventedReadWrite for ScanningPty {
    type Reader = ScanningReader;
    type Writer = File;

    unsafe fn register(
        &mut self,
        poll: &Arc<Poller>,
        interest: Event,
        mode: PollMode,
    ) -> io::Result<()> {
        unsafe { self.pty.register(poll, interest, mode) }
    }

    fn reregister(
        &mut self,
        poll: &Arc<Poller>,
        interest: Event,
        mode: PollMode,
    ) -> io::Result<()> {
        self.pty.reregister(poll, interest, mode)
    }

    fn deregister(&mut self, poll: &Arc<Poller>) -> io::Result<()> {
        self.pty.deregister(poll)
    }

    fn reader(&mut self) -> &mut ScanningReader {
        &mut self.reader
    }

    fn writer(&mut self) -> &mut File {
        self.pty.writer()
    }
}

impl EventedPty for ScanningPty {
    fn next_child_event(&mut self) -> Option<ChildEvent> {
        self.pty.next_child_event()
    }
}

impl OnResize for ScanningPty {
    fn on_resize(&mut self, window_size: WindowSize) {
        self.pty.on_resize(window_size);
    }
}

/// Finds the OSC sequences in a byte stream, across reads.
#[derive(Default)]
pub struct OscScanner {
    state: ScanState,
    payload: Vec<u8>,
}

#[derive(Default, Clone, Copy, PartialEq, Eq)]
enum ScanState {
    #[default]
    Ground,
    Escape,
    Osc,
    /// An ESC inside an OSC: the start of its `ESC \` terminator.
    OscEscape,
}

impl OscScanner {
    /// Scans [bytes], calling [on_osc] with the payload of each complete OSC.
    pub fn feed(&mut self, bytes: &[u8], mut on_osc: impl FnMut(&[u8])) {
        for &byte in bytes {
            self.state = match (self.state, byte) {
                (ScanState::Ground, 0x1b) => ScanState::Escape,
                (ScanState::Ground, _) => ScanState::Ground,
                (ScanState::Escape, b']') => {
                    self.payload.clear();
                    ScanState::Osc
                }
                (ScanState::Escape, 0x1b) => ScanState::Escape,
                (ScanState::Escape, _) => ScanState::Ground,
                (ScanState::Osc, 0x07) => {
                    on_osc(&self.payload);
                    ScanState::Ground
                }
                (ScanState::Osc, 0x1b) => ScanState::OscEscape,
                // CAN and SUB cancel the sequence.
                (ScanState::Osc, 0x18 | 0x1a) => ScanState::Ground,
                (ScanState::Osc, _) => {
                    if self.payload.len() < MAX_OSC_LENGTH {
                        self.payload.push(byte);
                    }
                    ScanState::Osc
                }
                (ScanState::OscEscape, b'\\') => {
                    on_osc(&self.payload);
                    ScanState::Ground
                }
                (ScanState::OscEscape, b']') => {
                    self.payload.clear();
                    ScanState::Osc
                }
                (ScanState::OscEscape, 0x1b) => ScanState::Escape,
                (ScanState::OscEscape, _) => ScanState::Ground,
            };
        }
    }
}

/// The directory of an OSC 7 payload (`7;file://host/path`), when it is on
/// this machine: a shell over ssh announces the remote one.
pub fn osc7_path(payload: &[u8], hostname: Option<&str>) -> Option<String> {
    let url = payload.strip_prefix(b"7;")?;
    let rest = url.strip_prefix(b"file://")?;
    let slash = rest.iter().position(|&byte| byte == b'/')?;
    let host = std::str::from_utf8(&rest[..slash]).ok()?;
    let local = host.is_empty()
        || host.eq_ignore_ascii_case("localhost")
        || hostname.is_some_and(|name| name.eq_ignore_ascii_case(host));
    if !local {
        return None;
    }
    let path = percent_decode(&rest[slash..]);
    String::from_utf8(path).ok()
}

fn percent_decode(bytes: &[u8]) -> Vec<u8> {
    let mut decoded = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%' && index + 2 < bytes.len() {
            let hex = std::str::from_utf8(&bytes[index + 1..index + 3])
                .ok()
                .and_then(|hex| u8::from_str_radix(hex, 16).ok());
            if let Some(byte) = hex {
                decoded.push(byte);
                index += 3;
                continue;
            }
        }
        decoded.push(bytes[index]);
        index += 1;
    }
    decoded
}

fn hostname() -> Option<String> {
    std::fs::read_to_string("/proc/sys/kernel/hostname")
        .ok()
        .map(|name| name.trim().to_owned())
        .filter(|name| !name.is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn payloads(chunks: &[&[u8]]) -> Vec<String> {
        let mut scanner = OscScanner::default();
        let mut found = Vec::new();
        for chunk in chunks {
            scanner.feed(chunk, |payload| {
                found.push(String::from_utf8_lossy(payload).into_owned())
            });
        }
        found
    }

    #[test]
    fn finds_oscs_ended_by_bel_or_st_across_reads() {
        assert_eq!(
            payloads(&[
                b"ls\r\n\x1b]7;file://h/a\x07$ ",
                b"\x1b]0;ti",
                b"tle\x1b\\x"
            ]),
            ["7;file://h/a", "0;title"]
        );
    }

    #[test]
    fn ignores_other_escapes_and_cancelled_oscs() {
        assert_eq!(payloads(&[b"\x1b[31mred\x1b]7;x\x18\x1b]2;t\x07"]), ["2;t"]);
    }

    #[test]
    fn reads_local_directories_only() {
        assert_eq!(
            osc7_path(b"7;file://box/home/me/My%20Files", Some("box")).as_deref(),
            Some("/home/me/My Files")
        );
        assert_eq!(osc7_path(b"7;file:///tmp", None).as_deref(), Some("/tmp"));
        assert_eq!(
            osc7_path(b"7;file://localhost/tmp", Some("box")).as_deref(),
            Some("/tmp")
        );
        assert_eq!(osc7_path(b"7;file://server/srv", Some("box")), None);
        assert_eq!(osc7_path(b"2;file://box/tmp", Some("box")), None);
        assert_eq!(
            osc7_path(b"7;file://box/a%2", Some("box")).as_deref(),
            Some("/a%2")
        );
    }
}
