//! The preview's video and audio player: a GStreamer `playbin` in the
//! compositor, its video frames uploaded into an external texture the shell
//! paints, its sound played through the session's audio server.
//!
//! GStreamer decodes on its own threads. Each frame is converted to RGBA no
//! larger than [MAX_FRAME_SIZE] and handed to the event loop, which keeps the
//! newest one per player and uploads it into a fresh texture, the way a
//! client's shared-memory buffer is imported. The shell drives a player with
//! `media_player_*` platform calls and polls its state while it shows it.

use std::collections::HashMap;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use gstreamer as gst;
use gstreamer::prelude::*;
use gstreamer_app::AppSinkCallbacks;
use serde::Serialize;
use smithay::backend::allocator::Fourcc;
use smithay::backend::renderer::ImportMem;
use smithay::reexports::calloop::channel::{self, Event, Sender};
use smithay::utils::Size;
use tracing::warn;

use crate::backend::Backend;
use crate::preview::video::{playbin, rgba_rows, rgba_video_sink};
use crate::state::State;

/// The long side, in pixels, of the frames uploaded: a preview pane's worth.
pub const MAX_FRAME_SIZE: u32 = 1920;

/// A decoded frame waiting for the event loop.
struct Frame {
    width: u32,
    height: u32,
    pixels: Vec<u8>,
}

/// One file being played.
pub struct MediaPlayer {
    playbin: gst::Element,
    /// The external texture its frames go to; none for audio.
    texture_id: i64,
    /// The newest frame not uploaded yet.
    pending: Arc<Mutex<Option<Frame>>>,
    size: Option<(u32, u32)>,
    ended: bool,
    error: Option<String>,
    /// A seek GStreamer has not completed yet: its target, reported as the
    /// position meanwhile (the pipeline still answers the old one), and when
    /// it was asked.
    seeking: Option<(u64, Instant)>,
}

/// The longest a seek is reported as its target without completing.
const SEEK_TIMEOUT: Duration = Duration::from_secs(3);

/// The players the shell opened, by id.
#[derive(Default)]
pub struct MediaPlayers {
    players: HashMap<i64, MediaPlayer>,
    next_id: i64,
    /// Wakes the event loop with the id of a player that has a new frame.
    frames: Option<Sender<i64>>,
}

/// What the shell polls while it shows a player.
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MediaPlayerState {
    pub position_ms: Option<u64>,
    pub duration_ms: Option<u64>,
    pub is_playing: bool,
    pub has_ended: bool,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub error: Option<String>,
}

/// Opens [path] in a new player, paused on its first frame. Answers the
/// player's id and its texture's.
pub fn open<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    path: &Path,
) -> Result<(i64, i64), String> {
    let (video_sink, appsink) = rgba_video_sink(MAX_FRAME_SIZE)?;
    let playbin = playbin(path, &video_sink)?;
    let frames = frames_sender(state);

    let id = state.media_players.next_id;
    state.media_players.next_id += 1;
    let texture_id = state.get_new_texture_id();
    state
        .flutter_engine_mut()
        .register_external_texture(texture_id)
        .map_err(|error| error.to_string())?;

    let pending = Arc::new(Mutex::new(None));
    appsink.set_callbacks(
        AppSinkCallbacks::builder()
            // The paused first frame comes as a preroll, the rest as samples.
            .new_preroll({
                let pending = pending.clone();
                let frames = frames.clone();
                move |sink| {
                    if let Ok(sample) = sink.pull_preroll() {
                        hand_over(&sample, &pending, &frames, id);
                    }
                    Ok(gst::FlowSuccess::Ok)
                }
            })
            .new_sample({
                let pending = pending.clone();
                move |sink| {
                    let sample = sink.pull_sample().map_err(|_| gst::FlowError::Eos)?;
                    hand_over(&sample, &pending, &frames, id);
                    Ok(gst::FlowSuccess::Ok)
                }
            })
            .build(),
    );
    if playbin.set_state(gst::State::Paused).is_err() {
        let _ = playbin.set_state(gst::State::Null);
        state.release_texture_id(texture_id);
        return Err(format!("unable to play {}", path.display()));
    }
    state.media_players.players.insert(
        id,
        MediaPlayer {
            playbin,
            texture_id,
            pending,
            size: None,
            ended: false,
            error: None,
            seeking: None,
        },
    );
    Ok((id, texture_id))
}

/// Keeps [sample] as [pending]'s newest frame and wakes the event loop.
fn hand_over(
    sample: &gst::Sample,
    pending: &Arc<Mutex<Option<Frame>>>,
    frames: &Sender<i64>,
    id: i64,
) {
    let Some(frame) = frame_of(sample) else {
        return;
    };
    let had_frame = pending
        .lock()
        .map(|mut slot| slot.replace(frame).is_some())
        .unwrap_or(true);
    // A frame still waiting was already signalled: replacing it is enough.
    if !had_frame {
        let _ = frames.send(id);
    }
}

fn frame_of(sample: &gst::Sample) -> Option<Frame> {
    let structure = sample.caps()?.structure(0)?.to_owned();
    let width = structure.get::<i32>("width").ok()? as u32;
    let height = structure.get::<i32>("height").ok()? as u32;
    let map = sample.buffer()?.map_readable().ok()?;
    let pixels = rgba_rows(map.as_slice(), width, height).ok()?;
    Some(Frame {
        width,
        height,
        pixels,
    })
}

/// The sender frames wake the event loop with, made with its source on the
/// first player.
fn frames_sender<BackendData: Backend + 'static>(state: &mut State<BackendData>) -> Sender<i64> {
    if let Some(sender) = &state.media_players.frames {
        return sender.clone();
    }
    let (sender, receiver) = channel::channel::<i64>();
    if let Err(error) =
        state
            .loop_handle
            .insert_source(receiver, |event, _, state: &mut State<BackendData>| {
                if let Event::Msg(id) = event {
                    upload_frame(state, id);
                }
            })
    {
        warn!("Unable to receive the media players' frames: {error}");
    }
    state.media_players.frames = Some(sender.clone());
    sender
}

/// Uploads player [id]'s newest frame into a texture of its own and hands it
/// to the shell.
fn upload_frame<BackendData: Backend + 'static>(state: &mut State<BackendData>, id: i64) {
    let Some(player) = state.media_players.players.get_mut(&id) else {
        return;
    };
    let Some(frame) = player.pending.lock().ok().and_then(|mut slot| slot.take()) else {
        return;
    };
    player.size = Some((frame.width, frame.height));
    let texture_id = player.texture_id;
    let texture = state.backend_data.with_primary_renderer_mut(|renderer| {
        // RGBA in memory is ABGR8888 in DRM's little-endian naming.
        renderer.import_memory(
            &frame.pixels,
            Fourcc::Abgr8888,
            Size::from((frame.width as i32, frame.height as i32)),
            false,
        )
    });
    match texture {
        Some(Ok(texture)) => {
            state
                .texture_swapchains
                .entry(texture_id)
                .or_default()
                .commit(texture);
            let _ = state
                .flutter_engine_mut()
                .mark_external_texture_frame_available(texture_id);
        }
        Some(Err(error)) => warn!("Unable to upload a video frame: {error}"),
        None => {}
    }
}

/// Plays, pauses, seeks or sets the volume of player [id].
pub fn command<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    id: i64,
    command: &str,
    position_ms: Option<u64>,
    volume: Option<f64>,
) -> Result<(), String> {
    let player = state
        .media_players
        .players
        .get_mut(&id)
        .ok_or_else(|| format!("no media player {id}"))?;
    match command {
        "play" => {
            if player.ended {
                // Playing again from the end starts over.
                player.ended = false;
                seek(player, 0)?;
            }
            player
                .playbin
                .set_state(gst::State::Playing)
                .map_err(|error| error.to_string())?;
        }
        "pause" => {
            player
                .playbin
                .set_state(gst::State::Paused)
                .map_err(|error| error.to_string())?;
        }
        "seek" => {
            player.ended = false;
            seek(player, position_ms.unwrap_or(0))?;
        }
        "volume" => {
            player
                .playbin
                .set_property("volume", volume.unwrap_or(1.0).clamp(0.0, 1.0));
        }
        other => return Err(format!("unknown media player command `{other}`")),
    }
    Ok(())
}

/// Seeks [player] to exactly [position_ms], not the keyframe before it: the
/// position clicked on the bar is the one played.
fn seek(player: &mut MediaPlayer, position_ms: u64) -> Result<(), String> {
    // Messages from before the seek must not complete it.
    read_bus(player);
    player
        .playbin
        .seek_simple(
            gst::SeekFlags::FLUSH | gst::SeekFlags::ACCURATE,
            gst::ClockTime::from_mseconds(position_ms),
        )
        .map_err(|error| error.to_string())?;
    player.seeking = Some((position_ms, Instant::now()));
    Ok(())
}

/// Takes in what [player]'s pipeline posted: its end, an error, a seek done.
fn read_bus(player: &mut MediaPlayer) {
    let Some(bus) = player.playbin.bus() else {
        return;
    };
    while let Some(message) = bus.pop() {
        match message.view() {
            gst::MessageView::Eos(_) => {
                player.ended = true;
                let _ = player.playbin.set_state(gst::State::Paused);
            }
            gst::MessageView::Error(error) => {
                player.error = Some(error.error().to_string());
            }
            gst::MessageView::AsyncDone(_) => player.seeking = None,
            _ => {}
        }
    }
}

impl MediaPlayer {
    /// Its position, length and whether it plays, ended or failed.
    fn state(&mut self) -> MediaPlayerState {
        let player = self;
        read_bus(player);
        if player
            .seeking
            .is_some_and(|(_, asked)| asked.elapsed() > SEEK_TIMEOUT)
        {
            player.seeking = None;
        }
        let (_, current, pending) = player.playbin.state(gst::ClockTime::ZERO);
        let is_playing = pending == gst::State::Playing
            || (current == gst::State::Playing && pending == gst::State::VoidPending);
        MediaPlayerState {
            position_ms: match player.seeking {
                Some((target, _)) => Some(target),
                None => player
                    .playbin
                    .query_position::<gst::ClockTime>()
                    .map(|position| position.mseconds()),
            },
            duration_ms: player
                .playbin
                .query_duration::<gst::ClockTime>()
                .map(|duration| duration.mseconds()),
            is_playing: is_playing && !player.ended,
            has_ended: player.ended,
            width: player.size.map(|(width, _)| width),
            height: player.size.map(|(_, height)| height),
            error: player.error.clone(),
        }
    }
}

/// Player [id]'s position, length and whether it plays, ended or failed.
pub fn player_state<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    id: i64,
) -> Option<MediaPlayerState> {
    Some(state.media_players.players.get_mut(&id)?.state())
}

/// Stops player [id] and releases its texture.
pub fn close<BackendData: Backend + 'static>(state: &mut State<BackendData>, id: i64) {
    if let Some(player) = state.media_players.players.remove(&id) {
        let _ = player.playbin.set_state(gst::State::Null);
        state.release_texture_id(player.texture_id);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::preview::tests::temporary_directory;
    use crate::preview::video::tests::webm;

    /// A player of a two-second video, its sinks discarding everything.
    fn player() -> MediaPlayer {
        let directory = temporary_directory("player");
        let path = directory.join("clip.webm");
        webm(&path);
        let sink = gst::ElementFactory::make("fakesink").build().unwrap();
        let playbin = playbin(&path, &sink).unwrap();
        playbin.set_property(
            "audio-sink",
            gst::ElementFactory::make("fakesink").build().unwrap(),
        );
        playbin.set_state(gst::State::Paused).unwrap();
        let (result, ..) = playbin.state(gst::ClockTime::from_seconds(10));
        result.unwrap();
        MediaPlayer {
            playbin,
            texture_id: 0,
            pending: Arc::new(Mutex::new(None)),
            size: None,
            ended: false,
            error: None,
            seeking: None,
        }
    }

    #[test]
    fn a_seek_reports_its_target_then_lands_on_it() {
        let mut player = player();
        seek(&mut player, 1500).unwrap();
        // At once, while GStreamer still answers the old position.
        assert_eq!(player.state().position_ms, Some(1500));
        let deadline = Instant::now() + Duration::from_secs(10);
        while player.seeking.is_some() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(20));
            player.state();
        }
        assert!(player.seeking.is_none(), "the seek never completed");
        // Where it was asked, not on the keyframe before it.
        let position = player.state().position_ms.unwrap();
        assert!(position.abs_diff(1500) <= 40, "landed at {position} ms");
        let _ = player.playbin.set_state(gst::State::Null);
    }
}
