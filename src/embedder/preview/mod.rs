//! `veshell preview <kind> <file> <directory>`: the preview of one file, made
//! for the shell's preview pane in a process of its own.
//!
//! The shell picks the `kind` from the file's extension and runs this
//! subcommand of the compositor's own binary, so a preview needs no program
//! besides Veshell. It writes `preview.json` (the [Preview]) and the images it
//! names into `directory` (or, for `thumbnail-<kind>`, one small image), which the shell then publishes in its preview
//! cache. A file that crashes or hangs a decoder takes this process down, not
//! the compositor: the shell kills it when it takes too long or the selection
//! moves on.

mod archive;
mod audio;
mod document;
mod image;
mod pdf;
mod thumbnail;
pub(crate) mod video;

use std::fs;
use std::io::BufWriter;
use std::path::{Path, PathBuf};

use serde::Serialize;

/// The file the preview is described in, inside the output directory.
pub const PREVIEW_FILE: &str = "preview.json";

/// The long side, in pixels, of the images a preview renders.
pub const RENDERED_IMAGE_SIZE: u32 = 1200;

/// What a preview shows. Files it names are relative to the output directory.
#[derive(Debug, Serialize, PartialEq)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Preview {
    /// A PDF's first pages, out of `page_count`.
    #[serde(rename_all = "camelCase")]
    Pages {
        pages: Vec<String>,
        page_count: usize,
    },
    /// A document's content as Markdown, in `file`.
    #[serde(rename_all = "camelCase")]
    Markdown { file: String, is_truncated: bool },
    /// A video or audio file.
    #[serde(rename_all = "camelCase")]
    Media(MediaDetails),
    /// An archive's first entries (folders end with `/`).
    #[serde(rename_all = "camelCase")]
    Archive {
        entries: Vec<String>,
        is_truncated: bool,
    },
    /// An image converted to PNG, in `file`.
    #[serde(rename_all = "camelCase")]
    Image { file: String },
    /// Nothing to show (a document without text): the shell shows the file's
    /// details.
    Nothing,
}

/// What a media file's streams and tags say.
#[derive(Debug, Default, Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct MediaDetails {
    pub is_video: bool,
    pub poster: Option<String>,
    pub duration_ms: Option<u64>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub title: Option<String>,
    pub artist: Option<String>,
    pub album: Option<String>,
    pub codecs: Vec<String>,
}

/// Runs the subcommand and answers the process's exit code.
pub fn run(kind: String, path: PathBuf, directory: PathBuf) -> i32 {
    match make(&kind, &path, &directory) {
        Ok(preview) => match write_preview(&directory, &preview) {
            Ok(()) => 0,
            Err(error) => {
                eprintln!("veshell preview: {error}");
                1
            }
        },
        Err(error) => {
            eprintln!("veshell preview: {}: {error}", path.display());
            1
        }
    }
}

/// Makes the preview of [path] as a [kind], writing its images into
/// [directory].
pub fn make(kind: &str, path: &Path, directory: &Path) -> Result<Preview, String> {
    match kind {
        "document" => document::preview(path, directory),
        "pdf" => pdf::preview(path, directory),
        "audio" => audio::preview(path, directory),
        "video" => video::preview(path, directory),
        "archive" => archive::preview(path),
        "image" => image::preview(path, directory),
        other if other.starts_with(thumbnail::PREFIX) => {
            thumbnail::make(&other[thumbnail::PREFIX.len()..], path, directory)
        }
        other => Err(format!("unknown preview kind `{other}`")),
    }
}

fn write_preview(directory: &Path, preview: &Preview) -> Result<(), String> {
    let json = serde_json::to_vec(preview).map_err(|error| error.to_string())?;
    fs::write(directory.join(PREVIEW_FILE), json).map_err(|error| error.to_string())
}

/// Writes RGBA [pixels] of [width] by [height] to [path] as a PNG.
pub(crate) fn write_png(path: &Path, width: u32, height: u32, pixels: &[u8]) -> Result<(), String> {
    let file = fs::File::create(path).map_err(|error| error.to_string())?;
    let mut encoder = png::Encoder::new(BufWriter::new(file), width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    // Previews are read once and cached: encode fast.
    encoder.set_compression(png::Compression::Fast);
    let mut writer = encoder.write_header().map_err(|error| error.to_string())?;
    writer
        .write_image_data(pixels)
        .map_err(|error| error.to_string())?;
    writer.finish().map_err(|error| error.to_string())?;
    Ok(())
}

/// Trims [value], or none when nothing is left.
pub(crate) fn non_empty(value: Option<impl AsRef<str>>) -> Option<String> {
    value
        .map(|value| value.as_ref().trim().to_owned())
        .filter(|value| !value.is_empty())
}

#[cfg(test)]
pub(crate) mod tests {
    use std::path::PathBuf;

    /// A fresh directory for one test, never in the user's directories.
    pub(crate) fn temporary_directory(name: &str) -> PathBuf {
        let directory = std::env::temp_dir().join(format!(
            "veshell-preview-test-{name}-{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&directory);
        std::fs::create_dir_all(&directory).unwrap();
        directory
    }

    #[test]
    fn the_preview_is_described_in_camel_case() {
        let preview = super::Preview::Pages {
            pages: vec!["page-1.png".to_owned()],
            page_count: 3,
        };
        assert_eq!(
            serde_json::to_value(&preview).unwrap(),
            serde_json::json!({"kind": "pages", "pages": ["page-1.png"], "pageCount": 3})
        );
    }

    #[test]
    fn an_unknown_kind_is_an_error() {
        let directory = temporary_directory("unknown");
        assert!(super::make("spreadsheet", &directory, &directory).is_err());
    }
}
