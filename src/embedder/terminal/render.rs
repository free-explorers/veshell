//! The terminal's screen as the shell draws it: each line a list of runs, each
//! run some text in one style at a column, its colors resolved.

use alacritty_terminal::grid::Row;
use alacritty_terminal::index::{Column, Line, Point};
use alacritty_terminal::selection::SelectionRange;
use alacritty_terminal::term::cell::{Cell, Flags};
use alacritty_terminal::term::color::Colors;
use alacritty_terminal::vte::ansi::{Color, NamedColor, Rgb};
use serde::Deserialize;
use serde_json::{json, Value};

/// A run's style bits, as the shell reads them.
pub mod run_flags {
    pub const BOLD: u32 = 1;
    pub const ITALIC: u32 = 1 << 1;
    pub const UNDERLINE: u32 = 1 << 2;
    pub const STRIKEOUT: u32 = 1 << 3;
    /// One character two columns wide.
    pub const WIDE: u32 = 1 << 4;
    pub const DOUBLE_UNDERLINE: u32 = 1 << 5;
    pub const UNDERCURL: u32 = 1 << 6;
    /// Part of the selection (or of the search match).
    pub const SELECTED: u32 = 1 << 7;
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

/// One run: `[column, text, foreground, background, flags]`, the background
/// `-1` where it is the terminal's own.
#[derive(Debug, PartialEq)]
struct Run {
    column: usize,
    text: String,
    fg: u32,
    bg: Option<u32>,
    flags: u32,
    /// A run of one character the shell places on its own: wide or not ASCII.
    single: bool,
}

impl Run {
    fn to_json(&self) -> Value {
        json!([
            self.column,
            self.text,
            self.fg,
            self.bg.map_or(-1, |bg| bg as i64),
            self.flags
        ])
    }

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

/// The runs of [row], the line [line] of the grid, as the shell draws them.
pub fn encode_row(
    row: &Row<Cell>,
    line: Line,
    palette: &Palette,
    colors: &Colors,
    selection: Option<&SelectionRange>,
) -> Value {
    let mut runs: Vec<Run> = Vec::new();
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
        let mut default_bg = cell.bg == Color::Named(NamedColor::Background) && bg == background;
        if cell.flags.contains(Flags::DIM) {
            fg = match cell.fg {
                Color::Named(named) if (named as usize) < 8 => palette.named(dim_variant(named)),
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

        let mut text = String::new();
        text.push(cell.c);
        for &mark in cell.zerowidth().unwrap_or_default() {
            text.push(mark);
        }
        let single = !cell.c.is_ascii() || cell.flags.contains(Flags::WIDE_CHAR) || text.len() > 1;
        let bg = (!default_bg).then_some(value(bg));
        let fg = value(fg);

        if let Some(last) = runs.last_mut() {
            if !single && !last.single && last.fg == fg && last.bg == bg && last.flags == flags {
                last.text.push(cell.c);
                continue;
            }
        }
        runs.push(Run {
            column,
            text,
            fg,
            bg,
            flags,
            single,
        });
    }
    Value::Array(
        runs.into_iter()
            .filter_map(|mut run| {
                if run.blanks_are_invisible() {
                    let visible = run.text.trim_end_matches(' ').len();
                    run.text.truncate(visible);
                    if run.text.is_empty() {
                        return None;
                    }
                }
                Some(run.to_json())
            })
            .collect(),
    )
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

/// The text of [row], one character per column (a wide character's spacer
/// left out), for search and links.
pub fn row_text(row: &Row<Cell>) -> String {
    (0..row.len())
        .map(|column| &row[Column(column)])
        .filter(|cell| !cell.flags.contains(Flags::WIDE_CHAR_SPACER))
        .map(|cell| cell.c)
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use alacritty_terminal::event::VoidListener;
    use alacritty_terminal::term::test::TermSize;
    use alacritty_terminal::term::{Config, Term};
    use alacritty_terminal::vte::ansi::Processor;

    fn row(input: &str) -> Value {
        let mut term = Term::new(Config::default(), &TermSize::new(12, 2), VoidListener);
        let mut parser: Processor = Processor::new();
        parser.advance(&mut term, input.as_bytes());
        let palette = Palette::new(ThemePalette::default());
        encode_row(
            &term.grid()[Line(0)],
            Line(0),
            &palette,
            term.colors(),
            None,
        )
    }

    #[test]
    fn groups_cells_of_one_style_and_drops_blanks() {
        let theme = ThemePalette::default();
        assert_eq!(
            row("ab \x1b[31mcd"),
            json!([
                [0, "ab", theme.foreground, -1, 0],
                [3, "cd", theme.ansi[1], -1, 0]
            ])
        );
    }

    #[test]
    fn wide_and_non_ascii_characters_stand_alone() {
        let theme = ThemePalette::default();
        assert_eq!(
            row("a日é"),
            json!([
                [0, "a", theme.foreground, -1, 0],
                [1, "日", theme.foreground, -1, run_flags::WIDE],
                [3, "é", theme.foreground, -1, 0]
            ])
        );
    }

    #[test]
    fn inverse_paints_its_background() {
        let theme = ThemePalette::default();
        assert_eq!(
            row("\x1b[7mx"),
            json!([[0, "x", theme.background, theme.foreground, 0]])
        );
    }
}
