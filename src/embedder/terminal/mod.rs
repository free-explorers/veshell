//! The native Terminal's sessions: one pty and one terminal grid per open
//! Terminal tile, keyed by the tile's uuid.
//!
//! The pty is read on a thread of its own (alacritty's event loop), which
//! parses the output into the grid; the compositor's event loop is only woken
//! to send the shell the lines that changed, at most once a frame. The keys
//! the shell leaves unhandled while a terminal has the focus are encoded here,
//! next to the parser and its modes.
//!
//! While a session lives its content is saved now and then (see [snapshot]),
//! and once more as it closes, so a tile reopens on what it showed, even after
//! a compositor crash. See `docs/specifications/terminal.md`.

pub mod encode;
pub mod integration;
pub mod pty;
pub mod render;
pub mod snapshot;

use std::borrow::Cow;
use std::collections::HashMap;
use std::fs;
use std::io::Write as _;
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, UNIX_EPOCH};

use alacritty_terminal::event::{Event, EventListener, WindowSize};
use alacritty_terminal::event_loop::{EventLoop, EventLoopSender, Msg};
use alacritty_terminal::grid::{Dimensions, Scroll};
use alacritty_terminal::index::{Boundary, Column, Direction, Line, Point, Side};
use alacritty_terminal::selection::{Selection, SelectionType};
use alacritty_terminal::sync::FairMutex;
use alacritty_terminal::term::search::RegexSearch;
use alacritty_terminal::term::test::TermSize;
use alacritty_terminal::term::{viewport_to_point, Config, Term, TermMode};
use alacritty_terminal::tty::{self, Options, Shell};
use alacritty_terminal::vte::ansi::{CursorShape, Processor, Rgb};
use serde_json::{json, Value};
use smithay::backend::input::KeyState;
use smithay::input::keyboard::ModifiersState;
use smithay::reexports::calloop::channel::{self, Sender};
use smithay::reexports::calloop::timer::{TimeoutAction, Timer};
use smithay::reexports::calloop::RegistrationToken;
use tracing::{info, warn};

use crate::backend::Backend;
use crate::flutter_engine::platform_channel_callbacks::get_environment_variables::launch_environment;
use crate::flutter_engine::platform_channels::json_method_codec::JsonMethodCodec;
use crate::flutter_engine::platform_channels::method_channel::MethodChannel;
use crate::keyboard::compose::{ComposeOutcome, Composer};
use crate::keyboard::VeshellKeyEvent;
use crate::state::State;

use self::encode::{encode_key, encode_mouse, MouseEvent};
use self::render::{encode_row, row_text, Palette, ThemePalette};

/// The channel the compositor tells the shell about its terminals on.
const CHANNEL: &str = "veshell/terminal";

/// The shortest time between two updates of a terminal: a frame.
const FRAME: Duration = Duration::from_millis(8);

/// How often the foreground process is checked.
const TICK: Duration = Duration::from_secs(1);

/// How often, in ticks, a changed content is saved.
const SAVE_TICKS: u32 = 10;

/// The lines of scrollback a terminal keeps.
const SCROLLBACK: usize = 10_000;

/// The saved content of a tile's terminal, in its directory.
const SCREEN_FILE: &str = "screen";

/// The tile's own command history, in its directory.
const HISTORY_FILE: &str = "history";

/// The directory of the integration scripts, among the tiles' directories.
const SCRIPTS_DIRECTORY: &str = "integration";

/// What a terminal's threads tell the compositor's event loop.
enum SessionEvent {
    Wakeup,
    Title(Option<String>),
    Cwd(String),
    PtyWrite(String),
    Clipboard(String),
    ColorRequest(usize, Arc<dyn Fn(Rgb) -> String + Sync + Send + 'static>),
    TextAreaSize(Arc<dyn Fn(WindowSize) -> String + Sync + Send + 'static>),
    Bell,
    Exit,
}

/// Hands the parser's events to the compositor's event loop.
#[derive(Clone)]
pub struct Listener {
    uuid: Arc<str>,
    sender: Sender<(Arc<str>, SessionEvent)>,
    /// A wake-up is on its way: the next ones are folded into it.
    wake_pending: Arc<AtomicBool>,
}

impl EventListener for Listener {
    fn send_event(&self, event: Event) {
        let event = match event {
            Event::Wakeup => {
                if self.wake_pending.swap(true, Ordering::AcqRel) {
                    return;
                }
                SessionEvent::Wakeup
            }
            Event::Title(title) => SessionEvent::Title(Some(title)),
            Event::ResetTitle => SessionEvent::Title(None),
            Event::PtyWrite(text) => SessionEvent::PtyWrite(text),
            Event::ClipboardStore(_, text) => SessionEvent::Clipboard(text),
            Event::ColorRequest(index, format) => SessionEvent::ColorRequest(index, format),
            Event::TextAreaSizeRequest(format) => SessionEvent::TextAreaSize(format),
            Event::Bell => SessionEvent::Bell,
            Event::ChildExit(_) | Event::Exit => SessionEvent::Exit,
            // The clipboard is never read for an application (OSC 52).
            _ => return,
        };
        let _ = self.sender.send((self.uuid.clone(), event));
    }
}

/// One open terminal.
struct Session {
    term: Arc<FairMutex<Term<Listener>>>,
    sender: EventLoopSender,
    wake_pending: Arc<AtomicBool>,
    /// The pty's controller, to ask for its foreground process group.
    pty: OwnedFd,
    shell_pid: i32,
    /// The systemd scope the shell runs in, stopped with the terminal.
    scope: Option<String>,
    directory: PathBuf,
    size: WindowSize,
    /// The foreground process last reported: none at the prompt.
    foreground: Option<String>,
    /// A wake-up came while the last update was too recent.
    dirty: bool,
    /// An update was sent less than a [FRAME] ago.
    cooling: bool,
    /// The next update sends every line (a resize, a scroll, the selection).
    full: bool,
    /// The main screen changed since it was saved.
    unsaved: bool,
    exited: bool,
    search: Option<(String, RegexSearch)>,
}

impl Session {
    fn write(&self, bytes: impl Into<Cow<'static, [u8]>>) {
        let bytes = bytes.into();
        if !bytes.is_empty() {
            let _ = self.sender.send(Msg::Input(bytes));
        }
    }

    /// Saves the main screen, unless an application holds the alternate one:
    /// what was saved before it stays.
    fn save(&mut self) {
        let content = {
            let term = self.term.lock();
            if term.mode().contains(TermMode::ALT_SCREEN) {
                return;
            }
            snapshot::snapshot(term.grid())
        };
        if let Err(error) = write_private(&self.directory.join(SCREEN_FILE), content.as_bytes()) {
            warn!("Unable to save the terminal's content: {error}");
        }
        self.unsaved = false;
    }

    /// The process the shell runs in the foreground: none at the prompt.
    fn foreground_process(&self) -> Option<String> {
        // SAFETY: the descriptor is the pty's, open as long as the session.
        let group = unsafe { libc::tcgetpgrp(self.pty.as_raw_fd()) };
        if group <= 0 || group == self.shell_pid {
            return None;
        }
        fs::read_to_string(format!("/proc/{group}/comm"))
            .ok()
            .map(|name| name.trim().to_owned())
            .filter(|name| !name.is_empty())
    }
}

/// The terminals of the open Terminal tiles.
pub struct Terminals {
    sessions: HashMap<String, Session>,
    /// The terminal the keyboard types into: the shell says which.
    focused: Option<String>,
    events: Option<Sender<(Arc<str>, SessionEvent)>>,
    palette: Palette,
    composer: Composer,
    tick: Option<RegistrationToken>,
    ticks: u32,
}

impl Default for Terminals {
    fn default() -> Self {
        Self {
            sessions: HashMap::new(),
            focused: None,
            events: None,
            palette: Palette::new(ThemePalette::default()),
            composer: Composer::from_locale(),
            tick: None,
            ticks: 0,
        }
    }
}

impl Terminals {
    /// Whether a terminal has the keyboard.
    pub fn is_focused(&self) -> bool {
        self.focused
            .as_ref()
            .is_some_and(|uuid| self.sessions.contains_key(uuid))
    }
}

/// The directory of the terminals' saved state: `terminal/` in Veshell's data
/// directory (`$XDG_DATA_HOME/veshell`).
pub fn terminals_directory() -> Option<PathBuf> {
    let data_home = std::env::var_os("XDG_DATA_HOME")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .or_else(|| {
            std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".local/share"))
        })?;
    Some(data_home.join("veshell").join("terminal"))
}

/// The directory of tile [uuid]'s terminal, refused for anything but a uuid.
fn session_directory(uuid: &str) -> Option<PathBuf> {
    uuid::Uuid::parse_str(uuid).ok()?;
    Some(terminals_directory()?.join(uuid))
}

/// Creates [path] and its parents, readable by the user only.
fn create_private_directory(path: &Path) -> std::io::Result<()> {
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(path)
}

/// Writes [content] to [path] atomically, readable by the user only.
fn write_private(path: &Path, content: &[u8]) -> std::io::Result<()> {
    let part = path.with_extension("part");
    let written = fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&part)
        .and_then(|mut file| file.write_all(content))
        .and_then(|()| fs::rename(&part, path));
    if written.is_err() {
        let _ = fs::remove_file(&part);
    }
    written
}

/// When tile [uuid]'s content was last saved, in milliseconds since the
/// epoch: none when it has none.
pub fn saved_at(uuid: &str) -> Option<u64> {
    let path = session_directory(uuid)?.join(SCREEN_FILE);
    let modified = fs::metadata(path)
        .ok()
        .filter(|meta| meta.len() > 0)?
        .modified()
        .ok()?;
    Some(modified.duration_since(UNIX_EPOCH).ok()?.as_millis() as u64)
}

/// Removes what tile [uuid]'s terminal saved: the tile is gone.
pub fn forget(uuid: &str) {
    if let Some(directory) = session_directory(uuid) {
        if directory.exists() {
            if let Err(error) = fs::remove_dir_all(&directory) {
                warn!("Unable to remove {}: {error}", directory.display());
            }
        }
    }
    if let Some(file) = integration::fish_history_file(&integration::fish_history_name(uuid)) {
        let _ = fs::remove_file(file);
    }
}

/// Removes the saved terminals of tiles that no longer exist: a tile whose
/// state file (`persistent_window_<uuid>.json` in [persistence_directory]) is
/// gone. A crash between the tile's removal and its terminal's would leave
/// them otherwise.
pub fn sweep_orphans(persistence_directory: &Path) {
    let Some(directory) = terminals_directory() else {
        return;
    };
    let Ok(entries) = fs::read_dir(directory) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(uuid) = name.to_str() else {
            continue;
        };
        if uuid::Uuid::parse_str(uuid).is_err() {
            continue;
        }
        if !persistence_directory
            .join(format!("persistent_window_{uuid}.json"))
            .exists()
        {
            forget(uuid);
        }
    }
}

/// What the shell asks to open a terminal with.
#[derive(Debug, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OpenRequest {
    pub id: String,
    /// The directory the shell starts in, if it still exists.
    pub cwd: Option<String>,
    pub columns: usize,
    pub rows: usize,
    pub cell_width: f64,
    pub cell_height: f64,
    /// The line shown under the restored content, if any.
    pub restored_label: Option<String>,
}

fn window_size(columns: usize, rows: usize, cell_width: f64, cell_height: f64) -> WindowSize {
    WindowSize {
        num_cols: columns.clamp(1, u16::MAX as usize) as u16,
        num_lines: rows.clamp(1, u16::MAX as usize) as u16,
        cell_width: cell_width.round().clamp(1.0, u16::MAX as f64) as u16,
        cell_height: cell_height.round().clamp(1.0, u16::MAX as f64) as u16,
    }
}

/// Whether the shell can run in a systemd scope of its own.
fn has_systemd_user_manager() -> bool {
    let runtime = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from);
    let bus = runtime.is_some_and(|runtime| runtime.join("bus").exists())
        || std::env::var_os("DBUS_SESSION_BUS_ADDRESS").is_some();
    bus && find_in_path("systemd-run").is_some()
}

fn find_in_path(program: &str) -> Option<PathBuf> {
    std::env::var_os("PATH").and_then(|paths| {
        std::env::split_paths(&paths)
            .map(|path| path.join(program))
            .find(|path| path.is_file())
    })
}

/// Opens the terminal of tile [request.id]: its saved content first, then a
/// new shell in [request.cwd].
pub fn open<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    request: OpenRequest,
) -> Result<(), String> {
    let OpenRequest {
        id,
        cwd,
        columns,
        rows,
        cell_width,
        cell_height,
        restored_label,
    } = request;
    if state.terminals.sessions.contains_key(&id) {
        resize(state, &id, columns, rows, cell_width, cell_height);
        return Ok(());
    }
    let directory = session_directory(&id).ok_or("not a tile id")?;
    create_private_directory(&directory).map_err(|error| error.to_string())?;
    let scripts = directory
        .parent()
        .map(|parent| parent.join(SCRIPTS_DIRECTORY))
        .ok_or("no data directory")?;
    if let Err(error) = integration::install_scripts(&scripts) {
        warn!("Unable to install the terminal's shell integration: {error}");
    }

    let size = window_size(columns, rows, cell_width, cell_height);
    let sender = events_sender(state);
    let uuid: Arc<str> = Arc::from(id.as_str());
    let wake_pending = Arc::new(AtomicBool::new(false));
    let listener = Listener {
        uuid: uuid.clone(),
        sender: sender.clone(),
        wake_pending: wake_pending.clone(),
    };
    let mut term = Term::new(
        Config {
            scrolling_history: SCROLLBACK,
            ..Config::default()
        },
        &TermSize::new(size.num_cols as usize, size.num_lines as usize),
        listener.clone(),
    );

    // What the tile showed, replayed before the new shell writes anything.
    let saved = fs::read(directory.join(SCREEN_FILE)).unwrap_or_default();
    if !saved.is_empty() {
        let mut parser: Processor = Processor::new();
        parser.advance(&mut term, &saved);
        let label = restored_label.unwrap_or_default();
        parser.advance(
            &mut term,
            format!("\x1b[0m\r\n\x1b[2m{label}\x1b[0m\r\n").as_bytes(),
        );
    }
    let term = Arc::new(FairMutex::new(term));

    // The shell: the user's, with its integration, in its own scope.
    let launch: HashMap<String, String> = launch_environment(state)
        .into_iter()
        .filter_map(|(key, value)| Some((key, value?)))
        .collect();
    let mut process_environment: HashMap<String, String> = std::env::vars().collect();
    process_environment.extend(launch.clone());
    let shell = integration::user_shell();
    let history = directory.join(HISTORY_FILE);
    // The shell appends to it: created first, readable by the user only, as
    // scrollback and commands may hold secrets.
    if let Err(error) = fs::OpenOptions::new()
        .append(true)
        .create(true)
        .mode(0o600)
        .open(&history)
    {
        warn!("Unable to create the terminal's history: {error}");
    }
    let (shell_arguments, shell_variables) = integration::shell_invocation(
        &shell,
        &scripts,
        &history,
        &integration::fish_history_name(&id),
        &process_environment,
    );
    let mut env = launch;
    env.extend(shell_variables);
    env.insert("TERM".to_owned(), "xterm-256color".to_owned());
    env.insert("COLORTERM".to_owned(), "truecolor".to_owned());
    env.insert("TERM_PROGRAM".to_owned(), "veshell".to_owned());
    env.insert("VESHELL_TERMINAL_SESSION".to_owned(), id.clone());

    // `env` drops what alacritty's pty sets for its own windows; `systemd-run
    // --scope` then execs the shell, which keeps the pty's process.
    let mut arguments: Vec<String> = ["-u", "ALACRITTY_WINDOW_ID", "-u", "WINDOWID"]
        .into_iter()
        .map(str::to_owned)
        .collect();
    let scope = has_systemd_user_manager().then(|| {
        format!(
            "app-veshell-terminal-{}",
            uuid::Uuid::new_v4()
                .simple()
                .to_string()
                .get(..12)
                .unwrap_or_default()
        )
    });
    if let Some(scope) = &scope {
        arguments.extend(
            [
                "systemd-run",
                "--user",
                "--scope",
                "--quiet",
                "--collect",
                "--slice=app.slice",
            ]
            .into_iter()
            .map(str::to_owned),
        );
        arguments.push(format!("--unit={scope}"));
        arguments.push("--".to_owned());
    }
    arguments.push(shell.clone());
    arguments.extend(shell_arguments);

    let working_directory = cwd
        .map(PathBuf::from)
        .filter(|path| path.is_dir())
        .or_else(|| std::env::var_os("HOME").map(PathBuf::from));
    let options = Options {
        shell: Some(Shell::new("env".to_owned(), arguments)),
        working_directory,
        drain_on_exit: true,
        env,
    };
    let pty = tty::new(&options, size, 0).map_err(|error| error.to_string())?;
    let shell_pid = pty.child().id() as i32;
    let controller = OwnedFd::from(pty.file().try_clone().map_err(|error| error.to_string())?);
    let cwd_sender = sender.clone();
    let cwd_uuid = uuid.clone();
    let pty = pty::ScanningPty::new(pty, move |cwd| {
        let _ = cwd_sender.send((cwd_uuid.clone(), SessionEvent::Cwd(cwd)));
    })
    .map_err(|error| error.to_string())?;
    let event_loop = EventLoop::new(term.clone(), listener, pty, true, false)
        .map_err(|error| error.to_string())?;
    let loop_sender = event_loop.channel();
    // The thread ends with the session (`Msg::Shutdown`) or the shell.
    drop(event_loop.spawn());
    info!(uuid = %id, %shell, pid = shell_pid, "Terminal opened");

    state.terminals.sessions.insert(
        id.clone(),
        Session {
            term,
            sender: loop_sender,
            wake_pending,
            pty: controller,
            shell_pid,
            scope,
            directory,
            size,
            foreground: None,
            dirty: false,
            cooling: false,
            full: true,
            unsaved: false,
            exited: false,
            search: None,
        },
    );
    arm_tick(state);
    update(state, &id);
    Ok(())
}

/// Closes tile [uuid]'s terminal: its content saved, its shell and the
/// processes of its scope ended.
pub fn close<BackendData: Backend + 'static>(state: &mut State<BackendData>, uuid: &str) {
    let Some(mut session) = state.terminals.sessions.remove(uuid) else {
        return;
    };
    session.save();
    // The event loop's thread hangs the shell up (SIGHUP) as it ends.
    let _ = session.sender.send(Msg::Shutdown);
    if let Some(scope) = session.scope.take() {
        // What the shell left running (a background job, `nohup`) goes with
        // the scope, once the shell had time to save its history.
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_secs(3));
            let _ = std::process::Command::new("systemctl")
                .args(["--user", "stop", "--no-block", &format!("{scope}.scope")])
                .stdout(std::process::Stdio::null())
                .stderr(std::process::Stdio::null())
                .status();
        });
    }
    if state.terminals.focused.as_deref() == Some(uuid) {
        state.terminals.focused = None;
    }
    info!(uuid, "Terminal closed");
}

/// Saves every terminal's content: the session is ending.
pub fn save_all<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    for session in state.terminals.sessions.values_mut() {
        session.save();
    }
}

fn events_sender<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
) -> Sender<(Arc<str>, SessionEvent)> {
    if let Some(sender) = &state.terminals.events {
        return sender.clone();
    }
    let (sender, receiver) = channel::channel::<(Arc<str>, SessionEvent)>();
    if let Err(error) =
        state
            .loop_handle
            .insert_source(receiver, |event, _, state: &mut State<BackendData>| {
                if let channel::Event::Msg((uuid, event)) = event {
                    handle_event(state, &uuid, event);
                }
            })
    {
        warn!("Unable to receive the terminals' events: {error}");
    }
    state.terminals.events = Some(sender.clone());
    sender
}

fn handle_event<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    uuid: &str,
    event: SessionEvent,
) {
    let Some(session) = state.terminals.sessions.get_mut(uuid) else {
        return;
    };
    match event {
        SessionEvent::Wakeup => {
            session.wake_pending.store(false, Ordering::Release);
            update(state, uuid);
        }
        SessionEvent::Title(title) => push(state, "title", json!({ "id": uuid, "title": title })),
        SessionEvent::Cwd(cwd) => push(state, "cwd", json!({ "id": uuid, "cwd": cwd })),
        SessionEvent::PtyWrite(text) => session.write(text.into_bytes()),
        SessionEvent::Clipboard(text) => {
            push(state, "clipboard", json!({ "id": uuid, "text": text }))
        }
        SessionEvent::ColorRequest(index, format) => {
            let color = state
                .terminals
                .palette
                .query(index, session.term.lock().colors());
            session.write(format(color).into_bytes());
        }
        SessionEvent::TextAreaSize(format) => session.write(format(session.size).into_bytes()),
        SessionEvent::Bell => push(state, "bell", json!({ "id": uuid })),
        SessionEvent::Exit => {
            if !session.exited {
                session.exited = true;
                update(state, uuid);
                push(state, "exited", json!({ "id": uuid }));
            }
        }
    }
}

fn push<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    method: &str,
    payload: Value,
) {
    let Some(engine) = state.flutter_engine.as_mut() else {
        return;
    };
    MethodChannel::new(
        engine.binary_messenger.clone(),
        CHANNEL.to_owned(),
        Rc::new(JsonMethodCodec::new()),
    )
    .invoke_method(method, Some(Box::new(payload)), None);
}

/// Sends the shell tile [uuid]'s changed lines now, or at the end of the
/// frame when it was sent some less than a frame ago.
fn update<BackendData: Backend + 'static>(state: &mut State<BackendData>, uuid: &str) {
    let Some(session) = state.terminals.sessions.get_mut(uuid) else {
        return;
    };
    if session.cooling {
        session.dirty = true;
        return;
    }
    send_lines(state, uuid);
    let Some(session) = state.terminals.sessions.get_mut(uuid) else {
        return;
    };
    session.cooling = true;
    let timer_uuid = uuid.to_owned();
    let armed = state.loop_handle.insert_source(
        Timer::from_duration(FRAME),
        move |_, _, state: &mut State<BackendData>| {
            let uuid = &timer_uuid;
            if let Some(session) = state.terminals.sessions.get_mut(uuid) {
                session.cooling = false;
                if std::mem::take(&mut session.dirty) {
                    update(state, uuid);
                }
            }
            TimeoutAction::Drop
        },
    );
    if armed.is_err() {
        if let Some(session) = state.terminals.sessions.get_mut(uuid) {
            session.cooling = false;
        }
    }
}

fn send_lines<BackendData: Backend + 'static>(state: &mut State<BackendData>, uuid: &str) {
    let palette = &state.terminals.palette;
    let Some(session) = state.terminals.sessions.get_mut(uuid) else {
        return;
    };
    let full = std::mem::take(&mut session.full);
    let payload = {
        let mut term = session.term.lock();
        let damaged: Option<Vec<usize>> = match term.damage() {
            alacritty_terminal::term::TermDamage::Full => None,
            alacritty_terminal::term::TermDamage::Partial(lines) => {
                Some(lines.map(|bounds| bounds.line).collect())
            }
        };
        term.reset_damage();
        let rows = term.screen_lines();
        let columns = term.columns();
        let lines: Vec<usize> = match damaged {
            Some(lines) if !full => lines.into_iter().filter(|&line| line < rows).collect(),
            _ => (0..rows).collect(),
        };
        let content = term.renderable_content();
        let selection = content.selection;
        let offset = content.display_offset;
        let cursor = content.cursor;
        let mode = content.mode;
        let colors = content.colors;
        let grid = term.grid();
        let encoded: Vec<Value> = lines
            .iter()
            .map(|&row| {
                let line = Line(row as i32 - offset as i32);
                json!([
                    row,
                    encode_row(&grid[line], line, palette, colors, selection.as_ref())
                ])
            })
            .collect();
        if !mode.contains(TermMode::ALT_SCREEN) {
            session.unsaved = true;
        }
        let cursor_row = cursor.point.line.0 + offset as i32;
        let shape = match cursor.shape {
            CursorShape::Block => "block",
            CursorShape::Underline => "underline",
            CursorShape::Beam => "beam",
            CursorShape::HollowBlock => "hollow",
            CursorShape::Hidden => "hidden",
        };
        json!({
            "id": uuid,
            "columns": columns,
            "rows": rows,
            "full": full || lines.len() == rows,
            "lines": encoded,
            "cursor": {
                "row": cursor_row,
                "column": cursor.point.column.0,
                "shape": if session.exited { "hidden" } else { shape },
            },
            "displayOffset": offset,
            "historySize": grid.history_size(),
            "mouse": mode.intersects(TermMode::MOUSE_MODE),
            "altScreen": mode.contains(TermMode::ALT_SCREEN),
            "selection": selection.is_some(),
        })
    };
    push(state, "update", payload);
}

/// Resizes tile [uuid]'s terminal to [columns] by [rows] cells.
pub fn resize<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    uuid: &str,
    columns: usize,
    rows: usize,
    cell_width: f64,
    cell_height: f64,
) {
    let Some(session) = state.terminals.sessions.get_mut(uuid) else {
        return;
    };
    let size = window_size(columns, rows, cell_width, cell_height);
    let current = session.size;
    if (
        size.num_cols,
        size.num_lines,
        size.cell_width,
        size.cell_height,
    ) == (
        current.num_cols,
        current.num_lines,
        current.cell_width,
        current.cell_height,
    ) {
        return;
    }
    session.size = size;
    session.term.lock().resize(TermSize::new(
        size.num_cols as usize,
        size.num_lines as usize,
    ));
    let _ = session.sender.send(Msg::Resize(size));
    session.full = true;
    update(state, uuid);
}

/// The theme's colors changed: every terminal draws again in them.
pub fn set_palette<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    palette: ThemePalette,
) {
    state.terminals.palette = Palette::new(palette);
    let uuids: Vec<String> = state.terminals.sessions.keys().cloned().collect();
    for uuid in uuids {
        if let Some(session) = state.terminals.sessions.get_mut(&uuid) {
            session.full = true;
        }
        update(state, &uuid);
    }
}

/// The keyboard goes to tile [uuid]'s terminal, or to none.
pub fn focus<BackendData: Backend + 'static>(state: &mut State<BackendData>, uuid: Option<String>) {
    if state.terminals.focused == uuid {
        return;
    }
    state.terminals.composer.reset();
    // The applications that asked are told (focus reporting).
    let report =
        |state: &mut State<BackendData>, uuid: &Option<String>, sequence: &'static [u8]| {
            if let Some(session) = uuid
                .as_ref()
                .and_then(|uuid| state.terminals.sessions.get(uuid))
            {
                let mut term = session.term.lock();
                term.is_focused = sequence == b"\x1b[I";
                if term.mode().contains(TermMode::FOCUS_IN_OUT) {
                    drop(term);
                    session.write(sequence);
                }
            }
        };
    let previous = state.terminals.focused.take();
    report(state, &previous, b"\x1b[O");
    report(state, &uuid, b"\x1b[I");
    state.terminals.focused = uuid;
}

/// Types a key the shell left unhandled into the focused terminal.
pub fn key<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    event: &VeshellKeyEvent,
) {
    if event.state != KeyState::Pressed {
        return;
    }
    let Some(uuid) = state.terminals.focused.clone() else {
        return;
    };
    let mods: ModifiersState = event.mods;
    let composed = if mods.ctrl || mods.alt {
        None
    } else {
        match state.terminals.composer.feed(event.keysym) {
            ComposeOutcome::Pass => None,
            ComposeOutcome::Swallowed => return,
            ComposeOutcome::Composed(text) => Some(text.into_bytes()),
        }
    };
    let Some(session) = state.terminals.sessions.get_mut(&uuid) else {
        return;
    };
    let mode = *session.term.lock().mode();
    let Some(bytes) = composed.or_else(|| encode_key(event.keysym, event.raw_keysym, mods, mode))
    else {
        return;
    };
    typed(session);
    session.write(bytes);
    update(state, &uuid);
}

/// Typing brings the view back to the bottom.
fn typed(session: &mut Session) {
    let mut term = session.term.lock();
    if term.grid().display_offset() != 0 {
        term.scroll_display(Scroll::Bottom);
        session.full = true;
    }
}

/// Pastes [text], bracketed when the application asked.
pub fn paste<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    uuid: &str,
    text: &str,
) {
    let Some(session) = state.terminals.sessions.get_mut(uuid) else {
        return;
    };
    let bracketed = session
        .term
        .lock()
        .mode()
        .contains(TermMode::BRACKETED_PASTE);
    let bytes = if bracketed {
        // The text cannot end the paste itself.
        let clean = text.replace(['\x1b', '\x03'], "");
        format!("\x1b[200~{clean}\x1b[201~").into_bytes()
    } else {
        // Without brackets, newlines are carriage returns, as typed.
        text.replace("\r\n", "\r").replace('\n', "\r").into_bytes()
    };
    typed(session);
    session.write(bytes);
    update(state, uuid);
}

/// The wheel turned by [lines] (up when positive) over the cell ([column],
/// [row]): the application gets it when it asked, else the view scrolls.
pub fn scroll<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    uuid: &str,
    lines: i32,
    column: usize,
    row: usize,
    mods: ModifiersState,
) {
    let Some(session) = state.terminals.sessions.get_mut(uuid) else {
        return;
    };
    let mode = *session.term.lock().mode();
    if lines == 0 {
        return;
    }
    if mode.intersects(TermMode::MOUSE_MODE) && !mods.shift {
        for _ in 0..lines.unsigned_abs() {
            if let Some(bytes) =
                encode_mouse(MouseEvent::Wheel { up: lines > 0 }, column, row, mods, mode)
            {
                session.write(bytes);
            }
        }
        return;
    }
    if mode.contains(TermMode::ALT_SCREEN | TermMode::ALTERNATE_SCROLL) && !mods.shift {
        // A pager or an editor without the mouse: the wheel is the arrows.
        let arrow: &[u8] = match (lines > 0, mode.contains(TermMode::APP_CURSOR)) {
            (true, true) => b"\x1bOA",
            (true, false) => b"\x1b[A",
            (false, true) => b"\x1bOB",
            (false, false) => b"\x1b[B",
        };
        session.write(arrow.repeat(lines.unsigned_abs() as usize));
        return;
    }
    session.term.lock().scroll_display(Scroll::Delta(lines));
    session.full = true;
    update(state, uuid);
}

/// Scrolls the view by pages (up when positive), or to the bottom with 0.
pub fn scroll_pages<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    uuid: &str,
    pages: i32,
) {
    let Some(session) = state.terminals.sessions.get_mut(uuid) else {
        return;
    };
    {
        let mut term = session.term.lock();
        match pages {
            0 => term.scroll_display(Scroll::Bottom),
            pages if pages > 0 => (0..pages).for_each(|_| term.scroll_display(Scroll::PageUp)),
            pages => (0..-pages).for_each(|_| term.scroll_display(Scroll::PageDown)),
        }
    }
    session.full = true;
    update(state, uuid);
}

/// A mouse button or move over the cell ([column], [row]), for an application
/// that asked for the mouse. Whether it was reported.
pub fn mouse<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    uuid: &str,
    event: MouseEvent,
    column: usize,
    row: usize,
    mods: ModifiersState,
) -> bool {
    let Some(session) = state.terminals.sessions.get_mut(uuid) else {
        return false;
    };
    let mode = *session.term.lock().mode();
    match encode_mouse(event, column, row, mods, mode) {
        Some(bytes) => {
            session.write(bytes);
            true
        }
        None => false,
    }
}

/// What a selection request does.
#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SelectionAction {
    /// A new selection at the cell: by character, word or line.
    Start,
    StartWord,
    StartLine,
    /// The selection's end moves to the cell.
    Update,
    Clear,
    All,
}

/// Selects from or to the cell ([column], [row]) of the view, on its [right]
/// half or not.
pub fn select<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    uuid: &str,
    action: SelectionAction,
    column: usize,
    row: usize,
    right: bool,
) {
    let Some(session) = state.terminals.sessions.get_mut(uuid) else {
        return;
    };
    {
        let mut term = session.term.lock();
        let offset = term.grid().display_offset();
        let columns = term.columns();
        let rows = term.screen_lines();
        let point = viewport_to_point(
            offset,
            Point::new(
                row.min(rows.saturating_sub(1)),
                Column(column.min(columns - 1)),
            ),
        );
        let side = if right { Side::Right } else { Side::Left };
        let start = |kind| Some(Selection::new(kind, point, side));
        match action {
            SelectionAction::Start => term.selection = start(SelectionType::Simple),
            SelectionAction::StartWord => term.selection = start(SelectionType::Semantic),
            SelectionAction::StartLine => term.selection = start(SelectionType::Lines),
            SelectionAction::Update => {
                if let Some(selection) = term.selection.as_mut() {
                    selection.update(point, side);
                }
            }
            SelectionAction::Clear => term.selection = None,
            SelectionAction::All => {
                let top = term.topmost_line();
                let bottom = term.bottommost_line();
                let mut selection =
                    Selection::new(SelectionType::Lines, Point::new(top, Column(0)), Side::Left);
                selection.update(Point::new(bottom, Column(columns - 1)), Side::Right);
                term.selection = Some(selection);
            }
        }
    }
    session.full = true;
    update(state, uuid);
}

/// The selected text, if any.
pub fn selection_text<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    uuid: &str,
) -> Option<String> {
    let session = state.terminals.sessions.get(uuid)?;
    let text = session.term.lock().selection_to_string()?;
    (!text.is_empty()).then_some(text)
}

/// Finds the next match of [pattern] (backwards: towards the top), selects
/// and shows it. Whether there is one. An empty pattern clears the search.
pub fn search<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    uuid: &str,
    pattern: &str,
    backwards: bool,
) -> bool {
    let Some(session) = state.terminals.sessions.get_mut(uuid) else {
        return false;
    };
    if pattern.is_empty() {
        session.search = None;
        session.term.lock().selection = None;
        session.full = true;
        update(state, uuid);
        return false;
    }
    let changed = session
        .search
        .as_ref()
        .is_none_or(|(current, _)| current != pattern);
    if changed {
        // Literal text, case ignored unless it has capitals.
        let escaped = regex_escape(pattern);
        let regex = if pattern.chars().any(char::is_uppercase) {
            escaped
        } else {
            format!("(?i){escaped}")
        };
        match RegexSearch::new(&regex) {
            Ok(search) => session.search = Some((pattern.to_owned(), search)),
            Err(_) => return false,
        }
    }
    let found = {
        let mut term = session.term.lock();
        let direction = if backwards {
            Direction::Left
        } else {
            Direction::Right
        };
        // From the current match, else from the bottom of the view.
        let origin = match (&term.selection, changed) {
            (Some(selection), false) => {
                let range = selection.to_range(&term);
                match (range, backwards) {
                    (Some(range), true) => range.start,
                    (Some(range), false) => range.end,
                    (None, _) => Point::new(term.bottommost_line(), term.last_column()),
                }
            }
            _ if backwards => {
                let offset = term.grid().display_offset() as i32;
                Point::new(
                    Line(term.screen_lines() as i32 - 1 - offset),
                    term.last_column(),
                )
            }
            _ => {
                let offset = term.grid().display_offset() as i32;
                Point::new(Line(-offset), Column(0))
            }
        };
        let side = if backwards { Side::Left } else { Side::Right };
        let origin = if changed {
            origin
        } else {
            match backwards {
                true => origin.sub(&*term, Boundary::None, 1),
                false => origin.add(&*term, Boundary::None, 1),
            }
        };
        let regex = &mut session.search.as_mut().unwrap().1;
        match term.search_next(regex, origin, direction, side, None) {
            Some(found) => {
                let mut selection =
                    Selection::new(SelectionType::Simple, *found.start(), Side::Left);
                selection.update(*found.end(), Side::Right);
                term.selection = Some(selection);
                term.scroll_to_point(*found.start());
                true
            }
            None => false,
        }
    };
    session.full = true;
    update(state, uuid);
    found
}

fn regex_escape(text: &str) -> String {
    let mut escaped = String::with_capacity(text.len());
    for character in text.chars() {
        if "\\.+*?()|[]{}^$#&-~".contains(character) {
            escaped.push('\\');
        }
        escaped.push(character);
    }
    escaped
}

/// The text of the view's line [row], one character per column, for the
/// links under the pointer.
pub fn line_text<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    uuid: &str,
    row: usize,
) -> Option<String> {
    let session = state.terminals.sessions.get(uuid)?;
    let term = session.term.lock();
    if row >= term.screen_lines() {
        return None;
    }
    let line = Line(row as i32 - term.grid().display_offset() as i32);
    Some(row_text(&term.grid()[line]))
}

/// The process running in the foreground of tile [uuid]'s terminal: none at
/// the prompt.
pub fn foreground<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    uuid: &str,
) -> Option<String> {
    state
        .terminals
        .sessions
        .get(uuid)
        .and_then(Session::foreground_process)
}

/// Checks the foreground processes every [TICK], and saves the changed
/// contents every [SAVE_TICKS], while a terminal is open.
fn arm_tick<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    if state.terminals.tick.is_some() {
        return;
    }
    let token = state.loop_handle.insert_source(
        Timer::from_duration(TICK),
        |_, _, state: &mut State<BackendData>| {
            if state.terminals.sessions.is_empty() {
                state.terminals.tick = None;
                return TimeoutAction::Drop;
            }
            state.terminals.ticks = state.terminals.ticks.wrapping_add(1);
            let save = state.terminals.ticks % SAVE_TICKS == 0;
            let mut changed = Vec::new();
            for (uuid, session) in state.terminals.sessions.iter_mut() {
                if session.exited {
                    continue;
                }
                let foreground = session.foreground_process();
                if foreground != session.foreground {
                    session.foreground = foreground.clone();
                    changed.push((uuid.clone(), foreground));
                }
                if save && session.unsaved {
                    session.save();
                }
            }
            for (uuid, foreground) in changed {
                push(
                    state,
                    "foreground",
                    json!({ "id": uuid, "process": foreground }),
                );
            }
            TimeoutAction::ToDuration(TICK)
        },
    );
    match token {
        Ok(token) => state.terminals.tick = Some(token),
        Err(error) => warn!("Unable to watch the terminals: {error}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn search_patterns_are_literal() {
        assert_eq!(regex_escape("a.b*(c)"), "a\\.b\\*\\(c\\)");
    }

    #[test]
    fn only_uuids_have_a_directory() {
        assert!(session_directory("../../etc").is_none());
        assert!(session_directory("not-a-uuid").is_none());
    }

    #[test]
    fn private_files_are_private() {
        use std::os::unix::fs::PermissionsExt;
        let directory =
            std::env::temp_dir().join(format!("veshell-terminal-private-{}", std::process::id()));
        create_private_directory(&directory.join("tile")).unwrap();
        let file = directory.join("tile").join(SCREEN_FILE);
        write_private(&file, b"secret").unwrap();
        assert_eq!(
            fs::metadata(&file).unwrap().permissions().mode() & 0o777,
            0o600
        );
        assert_eq!(
            fs::metadata(directory.join("tile"))
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            0o700
        );
        fs::remove_dir_all(directory).unwrap();
    }
}
