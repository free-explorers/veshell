//! The terminal's screen as the shell draws it: each line a list of runs, each
//! run some text in one style at a column, its colors resolved.

use alacritty_terminal::grid::Row;
use alacritty_terminal::index::{Column, Line, Point};
use alacritty_terminal::selection::SelectionRange;
use alacritty_terminal::term::cell::{Cell, Flags};
use alacritty_terminal::term::color::Colors;
use alacritty_terminal::vte::ansi::{Color, CursorShape, NamedColor, Rgb};
use std::ops::Range;

use serde::Deserialize;

/// A run's style bits, as the shell reads them: as wide as they are on the
/// wire.
pub mod run_flags {
    pub const BOLD: u16 = 1;
    pub const ITALIC: u16 = 1 << 1;
    pub const UNDERLINE: u16 = 1 << 2;
    pub const STRIKEOUT: u16 = 1 << 3;
    /// One character two columns wide.
    pub const WIDE: u16 = 1 << 4;
    pub const DOUBLE_UNDERLINE: u16 = 1 << 5;
    pub const UNDERCURL: u16 = 1 << 6;
    /// Part of the selection (or of the search match).
    pub const SELECTED: u16 = 1 << 7;
    /// A run of one character the shell places on its own: wide, beyond
    /// the BMP (two UTF-16 units), or with combining marks. The others are
    /// one UTF-16 unit a column.
    pub const SINGLE: u16 = 1 << 8;
}

/// The colors the shell's theme gives the terminal, as `0xRRGGBB`.
#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ThemePalette {
    pub foreground: u32,
    pub background: u32,
    pub cursor: u32,
    pub selection: u32,
    pub selection_text: u32,
    /// The 16 ANSI colors: normal then bright.
    pub ansi: Vec<u32>,
}

impl Default for ThemePalette {
    fn default() -> Self {
        Self {
            foreground: 0xe6e1e5,
            background: 0x1c1b1f,
            cursor: 0xe6e1e5,
            selection: 0x4f378b,
            selection_text: 0xffffff,
            ansi: vec![
                0x1c1b1f, 0xe46876, 0x8bc48a, 0xe5c07b, 0x6aa1f0, 0xc58af9, 0x5fc4c9, 0xd0ccd4,
                0x5c5a60, 0xff8794, 0xa6e3a1, 0xf9e2af, 0x8cb8ff, 0xdab2ff, 0x89dceb, 0xffffff,
            ],
        }
    }
}

fn rgb(value: u32) -> Rgb {
    Rgb {
        r: (value >> 16) as u8,
        g: (value >> 8) as u8,
        b: value as u8,
    }
}

fn value(color: Rgb) -> u32 {
    (color.r as u32) << 16 | (color.g as u32) << 8 | color.b as u32
}

fn dim(color: Rgb) -> Rgb {
    let scale = |channel: u8| (channel as f32 * 0.66) as u8;
    Rgb {
        r: scale(color.r),
        g: scale(color.g),
        b: scale(color.b),
    }
}

/// The color of each index a cell can name: the theme's, then xterm's 256
/// color cube and gray ramp.
pub struct Palette {
    theme: ThemePalette,
    indexed: [Rgb; 256],
}

impl Palette {
    pub fn new(theme: ThemePalette) -> Self {
        let mut indexed = [Rgb::default(); 256];
        for (index, color) in indexed.iter_mut().enumerate() {
            *color = match index {
                0..=15 => rgb(*theme.ansi.get(index).unwrap_or(&0xffffff)),
                16..=231 => {
                    let cube = index - 16;
                    let level = |step: usize| if step == 0 { 0 } else { (step * 40 + 55) as u8 };
                    Rgb {
                        r: level(cube / 36),
                        g: level(cube / 6 % 6),
                        b: level(cube % 6),
                    }
                }
                _ => {
                    let gray = ((index - 232) * 10 + 8) as u8;
                    Rgb {
                        r: gray,
                        g: gray,
                        b: gray,
                    }
                }
            };
        }
        Self { theme, indexed }
    }

    /// The color [color] stands for, the application's changes ([colors])
    /// first.
    fn resolve(&self, color: Color, colors: &Colors) -> Rgb {
        match color {
            Color::Spec(rgb) => rgb,
            Color::Indexed(index) => colors[index as usize].unwrap_or(self.indexed[index as usize]),
            Color::Named(named) => colors[named].unwrap_or_else(|| self.named(named)),
        }
    }

    fn named(&self, named: NamedColor) -> Rgb {
        let index = named as usize;
        if index < 16 {
            return self.indexed[index];
        }
        match named {
            NamedColor::Foreground | NamedColor::BrightForeground => rgb(self.theme.foreground),
            NamedColor::Background => rgb(self.theme.background),
            NamedColor::Cursor => rgb(self.theme.cursor),
            NamedColor::DimForeground => dim(rgb(self.theme.foreground)),
            // The dim ANSI colors.
            _ => dim(self.indexed[(index - NamedColor::DimBlack as usize) % 8]),
        }
    }

    /// The color of the indexed color [index] (OSC 4/10/11 queries).
    pub fn query(&self, index: usize, colors: &Colors) -> Rgb {
        if let Some(color) = colors[index] {
            return color;
        }
        match index {
            0..=255 => self.indexed[index],
            _ => self.named(match index {
                256 => NamedColor::Foreground,
                257 => NamedColor::Background,
                _ => NamedColor::Cursor,
            }),
        }
    }
}

/// The start of a screen update, before its lines, little-endian (the
/// shell's `TerminalScreen.apply` reads it):
///
/// - the tile's id: its length (`u8`) and its UTF-8 bytes;
/// - the columns and rows (`u16` each);
/// - the cursor's row (`i32`), column (`u16`) and shape (`u8`, see
///   [cursor_shape_code]);
/// - the display offset and the history size (`u32` each);
/// - the state bits (`u8`): the mouse mode (1), the alternate screen (2), a
///   selection (4);
/// - the line count (`u16`).
///
/// Then come the lines: each its row (`u16`) and runs ([RowEncoder]).
pub struct UpdateHeader<'a> {
    pub id: &'a str,
    pub columns: usize,
    pub rows: usize,
    pub cursor_row: i32,
    pub cursor_column: usize,
    pub cursor_shape: CursorShape,
    pub display_offset: usize,
    pub history_size: usize,
    pub mouse: bool,
    pub alt_screen: bool,
    pub selection: bool,
    pub lines: usize,
}

impl UpdateHeader<'_> {
    /// Whether the id [id] and a grid of [columns] by [rows] fit their
    /// fields: a grid within them keeps every row, column and count of the
    /// lines and runs within theirs too.
    pub fn fits(id: &str, columns: usize, rows: usize) -> bool {
        id.len() <= u8::MAX as usize && columns <= u16::MAX as usize && rows <= u16::MAX as usize
    }

    /// Appends the header to [out]; its id and grid [fits].
    pub fn encode(&self, out: &mut Vec<u8>) {
        debug_assert!(Self::fits(self.id, self.columns, self.rows));
        let state =
            u8::from(self.mouse) | u8::from(self.alt_screen) << 1 | u8::from(self.selection) << 2;
        out.push(self.id.len() as u8);
        out.extend_from_slice(self.id.as_bytes());
        out.extend_from_slice(&(self.columns as u16).to_le_bytes());
        out.extend_from_slice(&(self.rows as u16).to_le_bytes());
        out.extend_from_slice(&self.cursor_row.to_le_bytes());
        out.extend_from_slice(&(self.cursor_column as u16).to_le_bytes());
        out.push(cursor_shape_code(self.cursor_shape));
        out.extend_from_slice(&(self.display_offset as u32).to_le_bytes());
        out.extend_from_slice(&(self.history_size as u32).to_le_bytes());
        out.push(state);
        out.extend_from_slice(&(self.lines as u16).to_le_bytes());
    }
}

/// [shape]'s number on the wire: its index in the shell's
/// `TerminalCursorShape` (block, underline, beam, hollow, hidden).
fn cursor_shape_code(shape: CursorShape) -> u8 {
    match shape {
        CursorShape::Block => 0,
        CursorShape::Underline => 1,
        CursorShape::Beam => 2,
        CursorShape::HollowBlock => 3,
        CursorShape::Hidden => 4,
    }
}

/// The combining marks of a cell sent at most.
const MAX_MARKS: usize = 16;

/// One run, its text the range [text] of the row's UTF-16 units.
#[derive(Debug, PartialEq)]
struct Run {
    column: usize,
    text: Range<usize>,
    fg: u32,
    bg: Option<u32>,
    flags: u16,
}

impl Run {
    /// Whether the run's blanks draw nothing: no background, no line.
    fn blanks_are_invisible(&self) -> bool {
        self.bg.is_none()
            && self.flags
                & (run_flags::UNDERLINE
                    | run_flags::DOUBLE_UNDERLINE
                    | run_flags::UNDERCURL
                    | run_flags::STRIKEOUT)
                == 0
    }
}

/// Writes the rows of the screen as the shell reads them, reusing its
/// buffers from row to row: a cell merged into the previous run allocates
/// nothing.
///
/// A row is, little-endian: its run count (`u16`), then each run's column
/// (`u16`), foreground (`u32`, `0xRRGGBB`), background (`i32`, `-1` where
/// it is the terminal's own), style bits ([run_flags], `u16`), and its text
/// as a count of UTF-16 units (`u16`) followed by them.
#[derive(Default)]
pub struct RowEncoder {
    runs: Vec<Run>,
    text: Vec<u16>,
}

impl RowEncoder {
    /// Appends to [out] the runs of [row], the line [line] of the grid.
    pub fn encode(
        &mut self,
        out: &mut Vec<u8>,
        row: &Row<Cell>,
        line: Line,
        palette: &Palette,
        colors: &Colors,
        selection: Option<&SelectionRange>,
    ) {
        self.runs.clear();
        self.text.clear();
        let background = rgb(palette.theme.background);
        for column in 0..row.len() {
            let cell = &row[Column(column)];
            if cell
                .flags
                .intersects(Flags::WIDE_CHAR_SPACER | Flags::LEADING_WIDE_CHAR_SPACER)
            {
                continue;
            }
            let mut fg = palette.resolve(cell.fg, colors);
            let mut bg = palette.resolve(cell.bg, colors);
            let mut default_bg =
                cell.bg == Color::Named(NamedColor::Background) && bg == background;
            if cell.flags.contains(Flags::DIM) {
                fg = match cell.fg {
                    Color::Named(named) if (named as usize) < 8 => {
                        palette.named(dim_variant(named))
                    }
                    _ => dim(fg),
                };
            }
            if cell.flags.contains(Flags::INVERSE) {
                std::mem::swap(&mut fg, &mut bg);
                default_bg = false;
            }
            if cell.flags.contains(Flags::HIDDEN) {
                fg = bg;
            }
            let mut flags = 0;
            for (cell_flag, run_flag) in [
                (Flags::BOLD, run_flags::BOLD),
                (Flags::ITALIC, run_flags::ITALIC),
                (Flags::UNDERLINE, run_flags::UNDERLINE),
                (Flags::DOTTED_UNDERLINE, run_flags::UNDERLINE),
                (Flags::DASHED_UNDERLINE, run_flags::UNDERLINE),
                (Flags::DOUBLE_UNDERLINE, run_flags::DOUBLE_UNDERLINE),
                (Flags::UNDERCURL, run_flags::UNDERCURL),
                (Flags::STRIKEOUT, run_flags::STRIKEOUT),
                (Flags::WIDE_CHAR, run_flags::WIDE),
            ] {
                if cell.flags.contains(cell_flag) {
                    flags |= run_flag;
                }
            }
            let point = Point::new(line, Column(column));
            if selection.is_some_and(|range| range.contains(point)) {
                fg = rgb(palette.theme.selection_text);
                bg = rgb(palette.theme.selection);
                default_bg = false;
                flags |= run_flags::SELECTED;
            }

            let marks = cell.zerowidth().unwrap_or_default();
            // A narrow character of one UTF-16 unit is one column a unit,
            // as ASCII is: it joins a run.
            if cell.c as u32 > 0xFFFF || cell.flags.contains(Flags::WIDE_CHAR) || !marks.is_empty()
            {
                flags |= run_flags::SINGLE;
            }
            let bg = (!default_bg).then_some(value(bg));
            let fg = value(fg);

            if let Some(last) = self.runs.last_mut() {
                // Neither is single: the last run has these flags, SINGLE unset.
                if flags & run_flags::SINGLE == 0
                    && last.fg == fg
                    && last.bg == bg
                    && last.flags == flags
                {
                    // ASCII: one unit, after the last run's.
                    self.text.push(cell.c as u16);
                    last.text.end += 1;
                    continue;
                }
            }
            let start = self.text.len();
            let mut units = [0; 2];
            self.text.extend_from_slice(cell.c.encode_utf16(&mut units));
            // The terminal keeps every mark an application sends; a few are
            // all a cell can show, and a run's length must fit its field.
            for &mark in marks.iter().take(MAX_MARKS) {
                self.text.extend_from_slice(mark.encode_utf16(&mut units));
            }
            self.runs.push(Run {
                column,
                text: start..self.text.len(),
                fg,
                bg,
                flags,
            });
        }

        let count_at = out.len();
        out.extend_from_slice(&0u16.to_le_bytes());
        let mut count: u16 = 0;
        for run in &mut self.runs {
            if run.blanks_are_invisible() {
                while run.text.end > run.text.start && self.text[run.text.end - 1] == 0x20 {
                    run.text.end -= 1;
                }
                if run.text.is_empty() {
                    continue;
                }
            }
            count += 1;
            out.extend_from_slice(&(run.column as u16).to_le_bytes());
            out.extend_from_slice(&run.fg.to_le_bytes());
            out.extend_from_slice(&run.bg.map_or(-1, |bg| bg as i32).to_le_bytes());
            out.extend_from_slice(&run.flags.to_le_bytes());
            out.extend_from_slice(&(run.text.len() as u16).to_le_bytes());
            for &unit in &self.text[run.text.clone()] {
                out.extend_from_slice(&unit.to_le_bytes());
            }
        }
        out[count_at..count_at + 2].copy_from_slice(&count.to_le_bytes());
    }
}

fn dim_variant(named: NamedColor) -> NamedColor {
    match named {
        NamedColor::Black => NamedColor::DimBlack,
        NamedColor::Red => NamedColor::DimRed,
        NamedColor::Green => NamedColor::DimGreen,
        NamedColor::Yellow => NamedColor::DimYellow,
        NamedColor::Blue => NamedColor::DimBlue,
        NamedColor::Magenta => NamedColor::DimMagenta,
        NamedColor::Cyan => NamedColor::DimCyan,
        _ => NamedColor::DimWhite,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use alacritty_terminal::event::VoidListener;
    use alacritty_terminal::term::test::TermSize;
    use alacritty_terminal::term::{Config, Term};
    use alacritty_terminal::vte::ansi::Processor;

    /// A run as the shell decodes it: column, text, foreground, background,
    /// flags.
    type Decoded = (u16, String, u32, i32, u16);

    fn decode(bytes: &[u8]) -> Vec<Decoded> {
        let mut at = 0;
        let mut take = |count: usize| {
            at += count;
            &bytes[at - count..at]
        };
        let count = u16::from_le_bytes(take(2).try_into().unwrap());
        let runs = (0..count)
            .map(|_| {
                let column = u16::from_le_bytes(take(2).try_into().unwrap());
                let fg = u32::from_le_bytes(take(4).try_into().unwrap());
                let bg = i32::from_le_bytes(take(4).try_into().unwrap());
                let flags = u16::from_le_bytes(take(2).try_into().unwrap());
                let length = u16::from_le_bytes(take(2).try_into().unwrap()) as usize;
                let units: Vec<u16> = take(length * 2)
                    .chunks(2)
                    .map(|unit| u16::from_le_bytes([unit[0], unit[1]]))
                    .collect();
                (column, String::from_utf16(&units).unwrap(), fg, bg, flags)
            })
            .collect();
        assert_eq!(at, bytes.len(), "the row is read to its end");
        runs
    }

    fn row(input: &str) -> Vec<Decoded> {
        let mut term = Term::new(Config::default(), &TermSize::new(12, 2), VoidListener);
        let mut parser: Processor = Processor::new();
        parser.advance(&mut term, input.as_bytes());
        let palette = Palette::new(ThemePalette::default());
        let mut out = Vec::new();
        RowEncoder::default().encode(
            &mut out,
            &term.grid()[Line(0)],
            Line(0),
            &palette,
            term.colors(),
            None,
        );
        decode(&out)
    }

    #[test]
    fn groups_cells_of_one_style_and_drops_blanks() {
        let theme = ThemePalette::default();
        assert_eq!(
            row("ab \x1b[31mcd"),
            [
                (0, "ab".into(), theme.foreground, -1, 0),
                (3, "cd".into(), theme.ansi[1], -1, 0)
            ]
        );
    }

    #[test]
    fn wide_and_astral_characters_stand_alone_narrow_ones_join() {
        use run_flags::{SINGLE, WIDE};
        let theme = ThemePalette::default();
        assert_eq!(
            row("a日é─😀𝄞"),
            [
                (0, "a".into(), theme.foreground, -1, 0),
                (1, "日".into(), theme.foreground, -1, WIDE | SINGLE),
                (3, "é─".into(), theme.foreground, -1, 0),
                (5, "😀".into(), theme.foreground, -1, WIDE | SINGLE),
                (7, "𝄞".into(), theme.foreground, -1, SINGLE)
            ]
        );
    }

    #[test]
    fn combining_marks_stay_with_their_character() {
        let theme = ThemePalette::default();
        assert_eq!(
            row("e\u{301}x"),
            [
                (
                    0,
                    "e\u{301}".into(),
                    theme.foreground,
                    -1,
                    run_flags::SINGLE
                ),
                (1, "x".into(), theme.foreground, -1, 0)
            ]
        );
    }

    #[test]
    fn inverse_paints_its_background() {
        let theme = ThemePalette::default();
        assert_eq!(
            row("\x1b[7mx  "),
            [(
                0,
                "x  ".into(),
                theme.background,
                theme.foreground as i32,
                0
            )]
        );
    }

    #[test]
    fn a_header_is_its_fields_in_order() {
        let header = UpdateHeader {
            id: "ab",
            columns: 80,
            rows: 24,
            cursor_row: -1,
            cursor_column: 3,
            cursor_shape: CursorShape::Beam,
            display_offset: 5,
            history_size: 1000,
            mouse: true,
            alt_screen: false,
            selection: true,
            lines: 2,
        };
        let mut out = Vec::new();
        header.encode(&mut out);
        assert_eq!(
            out,
            [
                &[2, b'a', b'b'][..],
                &80u16.to_le_bytes(),
                &24u16.to_le_bytes(),
                &(-1i32).to_le_bytes(),
                &3u16.to_le_bytes(),
                &[2],
                &5u32.to_le_bytes(),
                &1000u32.to_le_bytes(),
                &[1 | 4],
                &2u16.to_le_bytes(),
            ]
            .concat()
        );

        assert!(UpdateHeader::fits(&"x".repeat(255), 65535, 65535));
        assert!(!UpdateHeader::fits(&"x".repeat(256), 80, 24));
        assert!(!UpdateHeader::fits("ab", 65536, 24));
    }

    #[test]
    fn a_cell_sends_a_few_of_its_marks() {
        let theme = ThemePalette::default();
        let input = format!("e{}x", "\u{301}".repeat(70_000));
        assert_eq!(
            row(&input),
            [
                (
                    0,
                    format!("e{}", "\u{301}".repeat(MAX_MARKS)),
                    theme.foreground,
                    -1,
                    run_flags::SINGLE
                ),
                (1, "x".into(), theme.foreground, -1, 0)
            ]
        );
    }
}
