//! An audio file's tags, length and embedded cover, read by lofty; a format
//! it does not read goes through GStreamer like a video.

use std::fs;
use std::path::Path;

use lofty::file::{AudioFile, FileType, TaggedFileExt};
use lofty::picture::MimeType;
use lofty::tag::Accessor;

use super::{non_empty, video, MediaDetails, Preview};

pub fn preview(path: &Path, directory: &Path) -> Result<Preview, String> {
    preview_sized(path, directory, super::RENDERED_IMAGE_SIZE)
}

/// The preview; a cover GStreamer grabs is at most [size] pixels on its long
/// side (an embedded one is kept as it is).
pub fn preview_sized(path: &Path, directory: &Path, size: u32) -> Result<Preview, String> {
    let Ok(file) = lofty::read_from_path(path) else {
        return video::preview_sized(path, directory, size);
    };
    let tag = file.primary_tag().or_else(|| file.first_tag());
    let poster = match tag.and_then(|tag| tag.pictures().first()) {
        Some(picture) => {
            let name = match picture.mime_type() {
                Some(MimeType::Png) => "cover.png",
                _ => "cover.jpg",
            };
            fs::write(directory.join(name), picture.data()).map_err(|error| error.to_string())?;
            Some(name.to_owned())
        }
        None => None,
    };
    let duration = file.properties().duration();
    Ok(Preview::Media(MediaDetails {
        is_video: false,
        poster,
        duration_ms: (!duration.is_zero()).then_some(duration.as_millis() as u64),
        title: non_empty(tag.and_then(|tag| tag.title())),
        artist: non_empty(tag.and_then(|tag| tag.artist())),
        album: non_empty(tag.and_then(|tag| tag.album())),
        codecs: vec![codec_name(file.file_type())],
        ..Default::default()
    }))
}

fn codec_name(file_type: FileType) -> String {
    match file_type {
        FileType::Mpeg => "mp3".to_owned(),
        FileType::Mp4 => "aac".to_owned(),
        other => format!("{other:?}").to_lowercase(),
    }
}

#[cfg(test)]
mod tests {
    use super::super::tests::temporary_directory;
    use super::*;

    /// A WAV of [seconds] seconds of silence.
    fn wav(path: &Path, seconds: u32) {
        let rate: u32 = 8000;
        let data = vec![0u8; (rate * seconds) as usize];
        let mut bytes = Vec::new();
        bytes.extend_from_slice(b"RIFF");
        bytes.extend_from_slice(&(36 + data.len() as u32).to_le_bytes());
        bytes.extend_from_slice(b"WAVEfmt ");
        bytes.extend_from_slice(&16u32.to_le_bytes());
        bytes.extend_from_slice(&1u16.to_le_bytes()); // PCM
        bytes.extend_from_slice(&1u16.to_le_bytes()); // mono
        bytes.extend_from_slice(&rate.to_le_bytes());
        bytes.extend_from_slice(&rate.to_le_bytes()); // bytes per second
        bytes.extend_from_slice(&1u16.to_le_bytes()); // block align
        bytes.extend_from_slice(&8u16.to_le_bytes()); // bits
        bytes.extend_from_slice(b"data");
        bytes.extend_from_slice(&(data.len() as u32).to_le_bytes());
        bytes.extend_from_slice(&data);
        fs::write(path, bytes).unwrap();
    }

    #[test]
    fn reads_an_audio_file_s_length() {
        let directory = temporary_directory("wav");
        let path = directory.join("silence.wav");
        wav(&path, 2);
        let Preview::Media(details) = preview(&path, &directory).unwrap() else {
            panic!("expected media");
        };
        assert!(!details.is_video);
        assert_eq!(details.duration_ms, Some(2000));
        assert_eq!(details.codecs, vec!["wav".to_owned()]);
        assert_eq!(details.poster, None);
    }
}
