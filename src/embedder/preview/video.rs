//! A video's details and poster frame, through GStreamer: the playback the
//! compositor already links for recording, with the decoders installed.

use std::path::Path;
use std::time::{Duration, Instant};

use gstreamer as gst;
use gstreamer::prelude::*;
use gstreamer_app::AppSink;

use super::{non_empty, write_png, MediaDetails, Preview, RENDERED_IMAGE_SIZE};

/// The longest a step of the pipeline may take.
const STEP_TIMEOUT: Duration = Duration::from_secs(10);

/// A sink bin turning decoded video into RGBA frames no larger than [max]
/// pixels on their long side, square pixels, for [AppSink]: what the preview
/// grabs a poster from and the player uploads into a texture.
pub(crate) fn rgba_video_sink(max: u32) -> Result<(gst::Element, AppSink), String> {
    gst::init().map_err(|error| format!("GStreamer is unavailable: {error}"))?;
    let make = |factory: &str| {
        gst::ElementFactory::make(factory)
            .build()
            .map_err(|_| format!("GStreamer's {factory} is missing"))
    };
    let convert = make("videoconvert")?;
    let scale = make("videoscale")?;
    let filter = make("capsfilter")?;
    filter.set_property(
        "caps",
        gst::Caps::builder("video/x-raw")
            .field("format", "RGBA")
            .field("width", gst::IntRange::new(1, max as i32))
            .field("height", gst::IntRange::new(1, max as i32))
            .field("pixel-aspect-ratio", gst::Fraction::new(1, 1))
            .build(),
    );
    let sink = AppSink::builder().max_buffers(2).drop(true).build();
    let bin = gst::Bin::new();
    bin.add_many([&convert, &scale, &filter, sink.upcast_ref()])
        .map_err(|error| error.to_string())?;
    gst::Element::link_many([&convert, &scale, &filter, sink.upcast_ref()])
        .map_err(|error| error.to_string())?;
    let pad = convert
        .static_pad("sink")
        .ok_or_else(|| "videoconvert has no sink pad".to_owned())?;
    let ghost = gst::GhostPad::with_target(&pad).map_err(|error| error.to_string())?;
    bin.add_pad(&ghost).map_err(|error| error.to_string())?;
    Ok((bin.upcast(), sink))
}

/// A `playbin` of [path] with [video_sink], or an error naming what is
/// missing.
pub(crate) fn playbin(path: &Path, video_sink: &gst::Element) -> Result<gst::Element, String> {
    let uri = gst::glib::filename_to_uri(path, None).map_err(|error| error.to_string())?;
    gst::ElementFactory::make("playbin")
        .property("uri", uri.as_str())
        .property("video-sink", video_sink)
        .build()
        .map_err(|_| "GStreamer's playbin is missing (gst-plugins-base)".to_owned())
}

pub fn preview(path: &Path, directory: &Path) -> Result<Preview, String> {
    preview_sized(path, directory, RENDERED_IMAGE_SIZE)
}

/// The preview, its poster at most [size] pixels on its long side.
pub fn preview_sized(path: &Path, directory: &Path, size: u32) -> Result<Preview, String> {
    let (video_sink, appsink) = rgba_video_sink(size)?;
    let playbin = playbin(path, &video_sink)?;
    let fakesink = gst::ElementFactory::make("fakesink")
        .build()
        .map_err(|_| "GStreamer's fakesink is missing".to_owned())?;
    playbin.set_property("audio-sink", &fakesink);
    let result = grab(path, directory, &playbin, &appsink);
    let _ = playbin.set_state(gst::State::Null);
    result
}

fn grab(
    path: &Path,
    directory: &Path,
    playbin: &gst::Element,
    appsink: &AppSink,
) -> Result<Preview, String> {
    let bus = playbin
        .bus()
        .ok_or_else(|| "playbin has no bus".to_owned())?;
    let mut tags = Vec::new();
    playbin
        .set_state(gst::State::Paused)
        .map_err(|_| format!("unable to read {}", path.display()))?;
    wait_until_prerolled(&bus, &mut tags)?;

    let duration = playbin.query_duration::<gst::ClockTime>();
    let video_streams = playbin.property::<i32>("n-video");
    let audio_streams = playbin.property::<i32>("n-audio");
    for index in 0..video_streams {
        tags.extend(playbin.emit_by_name::<Option<gst::TagList>>("get-video-tags", &[&index]));
    }
    for index in 0..audio_streams {
        tags.extend(playbin.emit_by_name::<Option<gst::TagList>>("get-audio-tags", &[&index]));
    }

    let mut details = MediaDetails {
        is_video: video_streams > 0,
        duration_ms: duration.map(|duration| duration.mseconds()),
        title: non_empty(tag::<gst::tags::Title>(&tags)),
        artist: non_empty(tag::<gst::tags::Artist>(&tags)),
        album: non_empty(tag::<gst::tags::Album>(&tags)),
        codecs: [
            tag::<gst::tags::VideoCodec>(&tags),
            tag::<gst::tags::AudioCodec>(&tags),
        ]
        .into_iter()
        .flatten()
        .collect(),
        ..Default::default()
    };

    if video_streams > 0 {
        if let Some(pad) = playbin.emit_by_name::<Option<gst::Pad>>("get-video-pad", &[&0i32]) {
            if let Some(structure) = pad
                .current_caps()
                .and_then(|caps| caps.structure(0).map(|s| s.to_owned()))
            {
                details.width = structure.get::<i32>("width").ok().map(|width| width as u32);
                details.height = structure
                    .get::<i32>("height")
                    .ok()
                    .map(|height| height as u32);
            }
        }
        // A tenth in: past a black first frame or a fade-in.
        if let Some(duration) = duration.filter(|duration| !duration.is_zero()) {
            if playbin
                .seek_simple(
                    gst::SeekFlags::FLUSH | gst::SeekFlags::KEY_UNIT,
                    duration / 10,
                )
                .is_ok()
            {
                wait_until_prerolled(&bus, &mut tags)?;
            }
        }
        if let Some(sample) = appsink.try_pull_preroll(gst::ClockTime::from_seconds(5)) {
            details.poster = write_poster(directory, &sample).ok();
        }
    }
    Ok(Preview::Media(details))
}

/// Waits for the pipeline to preroll, keeping the tags posted meanwhile.
fn wait_until_prerolled(bus: &gst::Bus, tags: &mut Vec<gst::TagList>) -> Result<(), String> {
    let deadline = Instant::now() + STEP_TIMEOUT;
    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err("timed out".to_owned());
        }
        let Some(message) =
            bus.timed_pop(gst::ClockTime::from_nseconds(remaining.as_nanos() as u64))
        else {
            continue;
        };
        match message.view() {
            gst::MessageView::AsyncDone(_) => return Ok(()),
            gst::MessageView::Error(error) => return Err(error.error().to_string()),
            gst::MessageView::Tag(tag) => tags.push(tag.tags()),
            _ => {}
        }
    }
}

/// The first value of tag [T] among [tags].
fn tag<'a, T: gst::Tag<'a, TagType = &'a str>>(tags: &'a [gst::TagList]) -> Option<String> {
    tags.iter()
        .find_map(|list| list.get::<T>().map(|value| value.get().to_owned()))
}

fn write_poster(directory: &Path, sample: &gst::Sample) -> Result<String, String> {
    let (width, height, pixels) = rgba_frame(sample)?;
    let file = "poster.png";
    write_png(&directory.join(file), width, height, &pixels)?;
    Ok(file.to_owned())
}

/// The width, height and RGBA pixels of a frame of [rgba_video_sink].
pub(crate) fn rgba_frame(sample: &gst::Sample) -> Result<(u32, u32, Vec<u8>), String> {
    let structure = sample
        .caps()
        .and_then(|caps| caps.structure(0).map(|s| s.to_owned()))
        .ok_or_else(|| "the frame has no caps".to_owned())?;
    let width = structure
        .get::<i32>("width")
        .map_err(|error| error.to_string())? as u32;
    let height = structure
        .get::<i32>("height")
        .map_err(|error| error.to_string())? as u32;
    let buffer = sample
        .buffer()
        .ok_or_else(|| "the frame has no buffer".to_owned())?;
    let map = buffer.map_readable().map_err(|error| error.to_string())?;
    Ok((width, height, rgba_rows(map.as_slice(), width, height)?))
}

/// The RGBA pixels of a [width] by [height] frame in [data], without the row
/// padding GStreamer may add.
fn rgba_rows(data: &[u8], width: u32, height: u32) -> Result<Vec<u8>, String> {
    let row = width as usize * 4;
    if height == 0 || data.len() < row * height as usize {
        return Err("the frame is smaller than its caps".to_owned());
    }
    let stride = data.len() / height as usize;
    if stride == row {
        return Ok(data[..row * height as usize].to_vec());
    }
    let mut pixels = Vec::with_capacity(row * height as usize);
    for line in data.chunks(stride).take(height as usize) {
        pixels.extend_from_slice(&line[..row]);
    }
    Ok(pixels)
}

#[cfg(test)]
pub(crate) mod tests {
    use super::super::tests::temporary_directory;
    use super::*;

    /// A two-second 320×240 WebM, with the encoder recording already needs.
    pub(crate) fn webm(path: &Path) {
        gst::init().unwrap();
        let pipeline = gst::parse::launch(&format!(
            "videotestsrc num-buffers=50 ! video/x-raw,width=320,height=240,framerate=25/1 \
             ! vp8enc deadline=1 ! webmmux ! filesink location={}",
            path.display()
        ))
        .unwrap();
        pipeline.set_state(gst::State::Playing).unwrap();
        let bus = pipeline.bus().unwrap();
        for message in bus.iter_timed(gst::ClockTime::from_seconds(30)) {
            match message.view() {
                gst::MessageView::Eos(_) => break,
                gst::MessageView::Error(error) => panic!("{}", error.error()),
                _ => {}
            }
        }
        pipeline.set_state(gst::State::Null).unwrap();
    }

    #[test]
    fn grabs_a_poster_and_reads_the_details() {
        let directory = temporary_directory("webm");
        let path = directory.join("clip.webm");
        webm(&path);
        let Preview::Media(details) = preview(&path, &directory).unwrap() else {
            panic!("expected media");
        };
        assert!(details.is_video);
        assert_eq!((details.width, details.height), (Some(320), Some(240)));
        assert!(details.duration_ms.is_some_and(|duration| duration >= 1900));
        assert_eq!(details.poster.as_deref(), Some("poster.png"));
        assert!(directory.join("poster.png").exists());
    }

    #[test]
    fn padded_rows_are_packed() {
        // Two 1-pixel rows, each padded to 8 bytes.
        let data = [1, 2, 3, 4, 0, 0, 0, 0, 5, 6, 7, 8, 0, 0, 0, 0];
        assert_eq!(
            rgba_rows(&data, 1, 2).unwrap(),
            vec![1, 2, 3, 4, 5, 6, 7, 8]
        );
    }

    #[test]
    fn a_file_that_is_not_a_video_is_an_error() {
        let directory = temporary_directory("not-video");
        let path = directory.join("clip.mp4");
        std::fs::write(&path, b"not a video").unwrap();
        assert!(preview(&path, &directory).is_err());
    }
}
