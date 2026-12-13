//! `thumbnail-<kind>`: one small image of a file, for a folder's grid. The
//! first page of a PDF, a video's frame, a song's cover, a converted image.

use std::path::Path;

use super::{audio, image, pdf, video, Preview};

/// The kinds that make a thumbnail start with this.
pub const PREFIX: &str = "thumbnail-";

/// The long side, in pixels, of a thumbnail.
pub const THUMBNAIL_SIZE: u32 = 256;

/// The thumbnail of [path] as a [kind] of preview: an image, or nothing when
/// the file has no picture (a song without a cover).
pub fn make(kind: &str, path: &Path, directory: &Path) -> Result<Preview, String> {
    let preview = match kind {
        "pdf" => return pdf::thumbnail(path, directory, THUMBNAIL_SIZE),
        "image" => return image::convert(path, directory, THUMBNAIL_SIZE, "thumbnail.png"),
        "video" => video::preview_sized(path, directory, THUMBNAIL_SIZE)?,
        "audio" => audio::preview_sized(path, directory, THUMBNAIL_SIZE)?,
        other => return Err(format!("no thumbnail for the kind `{other}`")),
    };
    Ok(match preview {
        Preview::Media(details) => match details.poster {
            Some(file) => Preview::Image { file },
            None => Preview::Nothing,
        },
        other => other,
    })
}

#[cfg(test)]
mod tests {
    use super::super::tests::temporary_directory;
    use super::*;

    #[test]
    fn a_video_s_thumbnail_is_a_small_frame() {
        let directory = temporary_directory("video-thumbnail");
        let path = directory.join("clip.webm");
        video::tests::webm(&path);
        let Preview::Image { file } = make("video", &path, &directory).unwrap() else {
            panic!("no thumbnail");
        };
        let decoder = png::Decoder::new(std::io::BufReader::new(
            std::fs::File::open(directory.join(file)).unwrap(),
        ));
        let info = decoder.read_info().unwrap().info().clone();
        assert!(info.width.max(info.height) <= THUMBNAIL_SIZE);
    }

    #[test]
    fn a_kind_without_thumbnails_is_an_error() {
        let directory = temporary_directory("archive-thumbnail");
        assert!(make("archive", &directory.join("a.zip"), &directory).is_err());
    }
}
