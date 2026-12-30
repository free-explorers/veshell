//! Capture-owned state carried by the compositor [State](crate::state::State):
//! the active native selection session and the delivery channels that bring
//! background encode/recording work back onto the compositor loop.

use std::collections::HashSet;

use smithay::reexports::calloop::{channel, LoopHandle};

use super::private_mask::MaskStyle;
use super::recording::RecordingEvent;
use super::{
    insert_recording_delivery_source, insert_screenshot_delivery_source, CaptureSession,
    LiveRecording, ScreenshotDeliveryEvent,
};
use crate::{Backend, State};

pub struct CaptureState {
    pub session: Option<CaptureSession>,
    pub screenshot_delivery_sender: channel::Sender<ScreenshotDeliveryEvent>,
    pub recording_session: Option<LiveRecording>,
    pub recording_delivery_sender: channel::Sender<RecordingEvent>,
    /// The meta windows of private tiles: never shared.
    pub private_windows: HashSet<String>,
    /// How captures cover private tiles.
    pub mask_style: MaskStyle,
}

impl CaptureState {
    pub fn new<BackendData: Backend + 'static>(
        loop_handle: &LoopHandle<'static, State<BackendData>>,
    ) -> Self {
        Self {
            session: None,
            screenshot_delivery_sender: insert_screenshot_delivery_source(loop_handle),
            recording_session: None,
            recording_delivery_sender: insert_recording_delivery_source(loop_handle),
            private_windows: HashSet::new(),
            mask_style: MaskStyle::default(),
        }
    }
}
