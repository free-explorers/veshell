//! The terminal's content written back as a VT stream: text and SGR
//! sequences, which any VT parser replays.
//!
//! Wrapped lines are kept as one, so the content reflows when it is replayed
//! at another width.

use std::fmt::Write;

use alacritty_terminal::grid::{Dimensions, Grid};
use alacritty_terminal::index::{Column, Line};
use alacritty_terminal::term::cell::{Cell, Flags};
use alacritty_terminal::vte::ansi::{Color, NamedColor};

/// The lines of scrollback written at most, counted from the bottom.
pub const MAX_SNAPSHOT_LINES: usize = 5000;

/// The SGR attributes of a cell.
#[derive(Clone, PartialEq)]
struct Style {
    fg: Color,
    bg: Color,
    flags: Flags,
}

const STYLE_FLAGS: Flags = Flags::BOLD
    .union(Flags::DIM)
    .union(Flags::ITALIC)
    .union(Flags::ALL_UNDERLINES)
    .union(Flags::INVERSE)
    .union(Flags::HIDDEN)
    .union(Flags::STRIKEOUT);

impl Style {
    fn of(cell: &Cell) -> Self {
        Self {
            fg: cell.fg,
            bg: cell.bg,
            flags: cell.flags & STYLE_FLAGS,
        }
    }

    fn plain() -> Self {
        Self {
            fg: Color::Named(NamedColor::Foreground),
            bg: Color::Named(NamedColor::Background),
            flags: Flags::empty(),
        }
    }

    /// The SGR sequence that sets this style from a reset.
    fn sgr(&self, out: &mut String) {
        out.push_str("\x1b[0");
        for (flag, code) in [
            (Flags::BOLD, "1"),
            (Flags::DIM, "2"),
            (Flags::ITALIC, "3"),
            (Flags::UNDERLINE, "4"),
            (Flags::DOUBLE_UNDERLINE, "4:2"),
            (Flags::UNDERCURL, "4:3"),
            (Flags::DOTTED_UNDERLINE, "4:4"),
            (Flags::DASHED_UNDERLINE, "4:5"),
            (Flags::INVERSE, "7"),
            (Flags::HIDDEN, "8"),
            (Flags::STRIKEOUT, "9"),
        ] {
            if self.flags.contains(flag) {
                out.push(';');
                out.push_str(code);
            }
        }
        color_sgr(self.fg, true, out);
        color_sgr(self.bg, false, out);
        out.push('m');
    }
}

fn color_sgr(color: Color, foreground: bool, out: &mut String) {
    let base = if foreground { 30 } else { 40 };
    match color {
        Color::Named(named) => {
            let index = named as usize;
            if index < 8 {
                let _ = write!(out, ";{}", base + index);
            } else if index < 16 {
                let _ = write!(out, ";{}", base + 60 + index - 8);
            }
            // The default colors need nothing after a reset.
        }
        Color::Indexed(index) => {
            let _ = write!(out, ";{};5;{index}", base + 8);
        }
        Color::Spec(rgb) => {
            let _ = write!(out, ";{};2;{};{};{}", base + 8, rgb.r, rgb.g, rgb.b);
        }
    }
}

fn is_blank(cell: &Cell) -> bool {
    cell.c == ' '
        && cell.bg == Color::Named(NamedColor::Background)
        && !cell
            .flags
            .intersects(Flags::INVERSE | Flags::ALL_UNDERLINES | Flags::STRIKEOUT)
        && cell.zerowidth().is_none()
}

/// The content of [grid], its scrollback ([MAX_SNAPSHOT_LINES] lines at most)
/// and screen down to the last line written, as a VT stream.
pub fn snapshot(grid: &Grid<Cell>) -> String {
    let columns = grid.columns();
    let screen_lines = grid.screen_lines() as i32;
    let history = grid.history_size() as i32;
    let top = (-history).max(screen_lines - MAX_SNAPSHOT_LINES as i32);

    // The last line holding anything: the empty screen below is not content.
    let mut bottom = screen_lines - 1;
    while bottom >= top {
        let row = &grid[Line(bottom)];
        if (0..columns).any(|column| !is_blank(&row[Column(column)])) {
            break;
        }
        bottom -= 1;
    }

    let mut out = String::new();
    let mut style = Style::plain();
    for line in top..=bottom {
        let row = &grid[Line(line)];
        let wrapped = row[Column(columns - 1)].flags.contains(Flags::WRAPLINE);
        // A wrapped line is written whole, blanks included, so its
        // continuation follows on; another stops at its last character.
        let end = if wrapped {
            columns
        } else {
            (0..columns)
                .rev()
                .find(|&column| !is_blank(&row[Column(column)]))
                .map_or(0, |column| column + 1)
        };
        for column in 0..end {
            let cell = &row[Column(column)];
            if cell
                .flags
                .intersects(Flags::WIDE_CHAR_SPACER | Flags::LEADING_WIDE_CHAR_SPACER)
            {
                continue;
            }
            let cell_style = Style::of(cell);
            if cell_style != style {
                cell_style.sgr(&mut out);
                style = cell_style;
            }
            out.push(cell.c);
            for &mark in cell.zerowidth().unwrap_or_default() {
                out.push(mark);
            }
        }
        if !wrapped && line != bottom {
            if style.bg != Color::Named(NamedColor::Background) {
                // The next line must not start in this one's background.
                Style::plain().sgr(&mut out);
                style = Style::plain();
            }
            out.push_str("\r\n");
        }
    }
    if style != Style::plain() {
        out.push_str("\x1b[0m");
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use alacritty_terminal::event::VoidListener;
    use alacritty_terminal::term::test::TermSize;
    use alacritty_terminal::term::{Config, Term};
    use alacritty_terminal::vte::ansi::Processor;

    fn term(columns: usize, lines: usize, input: &str) -> Term<VoidListener> {
        let mut term = Term::new(
            Config::default(),
            &TermSize::new(columns, lines),
            VoidListener,
        );
        let mut parser: Processor = Processor::new();
        parser.advance(&mut term, input.as_bytes());
        term
    }

    fn text(term: &Term<VoidListener>) -> Vec<String> {
        let grid = term.grid();
        (0..grid.screen_lines() as i32)
            .map(|line| {
                let row = &grid[Line(line)];
                (0..grid.columns())
                    .map(|column| row[Column(column)].c)
                    .collect::<String>()
                    .trim_end()
                    .to_owned()
            })
            .collect()
    }

    #[test]
    fn replays_text_and_colors() {
        let original = term(20, 5, "$ ls\r\n\x1b[1;34mdir\x1b[0m  file\r\n$ ");
        let stream = snapshot(original.grid());
        assert_eq!(stream, "$ ls\r\n\x1b[0;1;34mdir\x1b[0m  file\r\n$");
        let replayed = term(20, 5, &stream);
        assert_eq!(text(&replayed)[..3], ["$ ls", "dir  file", "$"]);
        let cell = &replayed.grid()[Line(1)][Column(0)];
        assert_eq!(cell.fg, Color::Named(NamedColor::Blue));
        assert!(cell.flags.contains(Flags::BOLD));
    }

    #[test]
    fn wrapped_lines_reflow_at_another_width() {
        let original = term(4, 4, "abcdefgh\r\nx");
        let stream = snapshot(original.grid());
        assert_eq!(stream, "abcdefgh\r\nx");
        assert_eq!(text(&term(10, 3, &stream))[..2], ["abcdefgh", "x"]);
    }

    #[test]
    fn keeps_the_scrollback() {
        let input: String = (0..8).map(|n| format!("line {n}\r\n")).collect();
        let original = term(10, 3, &input);
        let stream = snapshot(original.grid());
        assert!(stream.starts_with("line 0\r\nline 1"));
        assert!(stream.ends_with("line 7"));
    }

    #[test]
    fn an_empty_screen_is_empty() {
        assert_eq!(snapshot(term(10, 3, "").grid()), "");
    }
}
