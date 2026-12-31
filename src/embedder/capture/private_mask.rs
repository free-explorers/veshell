//! What captures hide of private tiles.
//!
//! The shell draws the desktop, clients' windows included, in one texture per
//! output: only it knows where a private tile shows. Before it submits a
//! frame, it says where in that frame (see [`report`], called on Flutter's UI
//! thread), and the raster thread keeps it with the frame as it is presented
//! ([`of_presented_frame`]). A capture then covers exactly what its frame
//! shows, moving or not.

use std::collections::VecDeque;
use std::sync::Mutex;

use base64::Engine as _;
use smithay::backend::allocator::Fourcc;
use smithay::backend::renderer::element::memory::{
    MemoryRenderBuffer, MemoryRenderBufferRenderElement,
};
use smithay::backend::renderer::element::solid::SolidColorRenderElement;
use smithay::backend::renderer::element::{Id, Kind};
use smithay::backend::renderer::gles::GlesRenderer;
use smithay::backend::renderer::Color32F;
use smithay::output::Output;
use smithay::utils::{Logical, Physical, Point, Rectangle, Size, Transform};

use crate::backend::render::VeshellRenderElements;

/// Reports a presented frame may come from: Flutter's UI thread is at most two
/// frames ahead of its raster thread, so the frame's own report is among the
/// last three; one more for margin. The shell renders as many frames once its
/// rects settle, so what is covered in excess does not last.
const PENDING_REPORTS: usize = 4;

/// Values the shell gives for one rect: its view, left, top, right, bottom,
/// and whether it is a line (a tab, a card).
const VALUES: usize = 6;

/// A part of a view, in the pixels of its frame.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MaskRect {
    pub left: f64,
    pub top: f64,
    pub right: f64,
    pub bottom: f64,
    /// A tab or a card, marked in one line; else a tile.
    pub is_line: bool,
}

/// What a presented frame shows of private tiles.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct FrameMask {
    /// Covered: wherever the frame may show a private tile.
    pub covered: Vec<MaskRect>,
    /// Marked too: where the shell last said they are.
    pub marked: Vec<MaskRect>,
}

type Report = Vec<(i64, MaskRect)>;

/// The last reports, the newest last. Written on Flutter's UI thread, read on
/// its raster thread.
static REPORTS: Mutex<VecDeque<Report>> = Mutex::new(VecDeque::new());

/// The shell is about to submit a frame that shows private tiles at the
/// `length / VALUES` rects of [values], in every view; none for an empty one.
///
/// # Safety
///
/// [values] points to [length] values, unless [length] is 0.
pub unsafe extern "C" fn report(values: *const f64, length: usize) {
    let values = if length == 0 || values.is_null() {
        &[]
    } else {
        std::slice::from_raw_parts(values, length)
    };
    let mut reports = REPORTS.lock().unwrap_or_else(|error| error.into_inner());
    push(&mut reports, parse(values));
}

fn parse(values: &[f64]) -> Report {
    values
        .as_chunks::<VALUES>()
        .0
        .iter()
        .map(|&[view, left, top, right, bottom, is_line]| {
            (
                view as i64,
                MaskRect {
                    left,
                    top,
                    right,
                    bottom,
                    is_line: is_line != 0.,
                },
            )
        })
        .collect()
}

fn push(reports: &mut VecDeque<Report>, report: Report) {
    if reports.len() == PENDING_REPORTS {
        reports.pop_front();
    }
    reports.push_back(report);
}

/// What the frame [view_id] presents now may show of private tiles.
pub fn of_presented_frame(view_id: i64) -> FrameMask {
    let reports = REPORTS.lock().unwrap_or_else(|error| error.into_inner());
    mask_of(&reports, view_id)
}

fn mask_of(reports: &VecDeque<Report>, view_id: i64) -> FrameMask {
    let rects = |report: &Report| -> Vec<MaskRect> {
        report
            .iter()
            .filter(|(view, _)| *view == view_id)
            .map(|(_, rect)| *rect)
            .collect()
    };
    let mut covered: Vec<MaskRect> = Vec::new();
    for rect in reports.iter().flat_map(rects) {
        if !covered.contains(&rect) {
            covered.push(rect);
        }
    }
    FrameMask {
        covered,
        marked: reports.back().map(rects).unwrap_or_default(),
    }
}

/// A picture of the shell's, as it sends it.
#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MaskPicture {
    width: i32,
    height: i32,
    /// Its size on screen, in logical pixels.
    logical_width: f64,
    logical_height: f64,
    /// Its pixels: RGBA, premultiplied, in base64.
    pixels: String,
}

/// How the shell wants private tiles covered.
#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MaskStylePayload {
    /// Red, green and blue, from 0 to 1.
    color: [f32; 3],
    icon: MaskPicture,
    label: MaskPicture,
}

struct Picture {
    buffer: MemoryRenderBuffer,
    /// Its size in the buffer, of scale 1.
    pixels: Size<f64, Logical>,
    size: Size<f64, Logical>,
}

impl Picture {
    fn new(picture: MaskPicture) -> Option<Self> {
        let pixels = base64::engine::general_purpose::STANDARD
            .decode(picture.pixels)
            .ok()?;
        let expected = usize::try_from(picture.width)
            .ok()?
            .checked_mul(usize::try_from(picture.height).ok()?)?
            .checked_mul(4)?;
        if expected == 0 || pixels.len() != expected {
            return None;
        }
        Some(Self {
            buffer: MemoryRenderBuffer::from_slice(
                &pixels,
                Fourcc::Abgr8888,
                (picture.width, picture.height),
                1,
                Transform::Normal,
                None,
            ),
            pixels: (picture.width as f64, picture.height as f64).into(),
            size: (picture.logical_width, picture.logical_height).into(),
        })
    }
}

/// How private tiles are covered: plain black until the shell said how.
#[derive(Default)]
pub struct MaskStyle {
    color: [f32; 3],
    /// The private mark, for a tile.
    icon: Option<Picture>,
    /// The mark and *Private*, for a tab.
    label: Option<Picture>,
}

impl From<MaskStylePayload> for MaskStyle {
    fn from(payload: MaskStylePayload) -> Self {
        Self {
            color: payload.color,
            icon: Picture::new(payload.icon),
            label: Picture::new(payload.label),
        }
    }
}

/// The side of the mark where its picture does not fit, and the least room it
/// is drawn in, in logical pixels.
const SMALL_MARK: f64 = 20.;
/// The room left around a mark, in logical pixels.
const MARK_MARGIN: f64 = 4.;

/// The pixels of an output of [output_size] that [rect] covers in a frame of
/// [frame_size]: grown to whole pixels, inside the output.
fn output_rect(
    rect: &MaskRect,
    frame_size: Size<i32, Physical>,
    output_size: Size<i32, Physical>,
) -> Option<Rectangle<i32, Physical>> {
    if frame_size.w <= 0 || frame_size.h <= 0 {
        return None;
    }
    let scale_x = output_size.w as f64 / frame_size.w as f64;
    let scale_y = output_size.h as f64 / frame_size.h as f64;
    // Not a number (never expected): covers it all rather than nothing.
    let bound = |value: f64, otherwise: i32, end: i32| {
        if value.is_nan() {
            otherwise
        } else {
            value.clamp(0., end as f64) as i32
        }
    };
    let left = bound((rect.left * scale_x).floor(), 0, output_size.w);
    let top = bound((rect.top * scale_y).floor(), 0, output_size.h);
    let right = bound((rect.right * scale_x).ceil(), output_size.w, output_size.w);
    let bottom = bound((rect.bottom * scale_y).ceil(), output_size.h, output_size.h);
    (right > left && bottom > top)
        .then(|| Rectangle::new((left, top).into(), (right - left, bottom - top).into()))
}

/// What covers private tiles over a frame of [frame_size] on [output], the
/// topmost first; the whole output if [covers_output].
pub fn elements(
    renderer: &mut GlesRenderer,
    output: &Output,
    mask: &FrameMask,
    frame_size: Size<i32, Physical>,
    style: &MaskStyle,
    covers_output: bool,
) -> Vec<VeshellRenderElements<GlesRenderer>> {
    let Some(mode) = output.current_mode() else {
        return Vec::new();
    };
    let output_size = output.current_transform().transform_size(mode.size);
    let scale = output.current_scale().fractional_scale();
    let whole = MaskRect {
        left: 0.,
        top: 0.,
        right: frame_size.w as f64,
        bottom: frame_size.h as f64,
        is_line: false,
    };
    let (covered, marked) = if covers_output {
        (std::slice::from_ref(&whole), std::slice::from_ref(&whole))
    } else {
        (mask.covered.as_slice(), mask.marked.as_slice())
    };

    let mut elements = Vec::new();
    for rect in marked {
        let Some(area) = output_rect(rect, frame_size, output_size) else {
            continue;
        };
        let Some((picture, size)) = style.mark(rect.is_line, area.size.to_f64().to_logical(scale))
        else {
            continue;
        };
        let physical = size.to_physical(scale);
        let location = Point::<f64, Physical>::from((
            (area.loc.x as f64 + (area.size.w as f64 - physical.w) / 2.).round(),
            (area.loc.y as f64 + (area.size.h as f64 - physical.h) / 2.).round(),
        ));
        if let Ok(element) = MemoryRenderBufferRenderElement::from_buffer(
            renderer,
            location,
            &picture.buffer,
            None,
            // All of it, scaled to the size: by default, a part of that size.
            Some(Rectangle::from_size(picture.pixels)),
            Some(size.to_i32_round()),
            Kind::Unspecified,
        ) {
            elements.push(VeshellRenderElements::Memory(element));
        }
    }
    let [red, green, blue] = style.color;
    elements.extend(
        covered
            .iter()
            .filter_map(|rect| output_rect(rect, frame_size, output_size))
            .map(|area| {
                VeshellRenderElements::Solid(SolidColorRenderElement::new(
                    Id::new(),
                    area,
                    1,
                    Color32F::new(red, green, blue, 1.),
                    Kind::Unspecified,
                ))
            }),
    );
    elements
}

impl MaskStyle {
    /// The mark for a part of [room], and its size: the shell's picture, a
    /// small mark where it does not fit, or none.
    fn mark(
        &self,
        is_line: bool,
        room: Size<f64, Logical>,
    ) -> Option<(&Picture, Size<f64, Logical>)> {
        let fits = |size: Size<f64, Logical>| {
            size.w + 2. * MARK_MARGIN <= room.w && size.h + 2. * MARK_MARGIN <= room.h
        };
        let picture = if is_line { &self.label } else { &self.icon };
        if let Some(picture) = picture.as_ref().filter(|picture| fits(picture.size)) {
            return Some((picture, picture.size));
        }
        (room.w >= SMALL_MARK && room.h >= SMALL_MARK)
            .then_some(self.icon.as_ref()?)
            .map(|icon| (icon, (SMALL_MARK, SMALL_MARK).into()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rect(left: f64, top: f64, right: f64, bottom: f64) -> MaskRect {
        MaskRect {
            left,
            top,
            right,
            bottom,
            is_line: false,
        }
    }

    #[test]
    fn a_frame_is_covered_where_the_last_reports_say() {
        let mut reports = VecDeque::new();
        // A tile slides by 10 pixels a frame, in view 1.
        for step in 0..6 {
            let left = step as f64 * 10.;
            push(
                &mut reports,
                parse(&[1., left, 0., left + 100., 50., 0., 2., 0., 0., 9., 9., 1.]),
            );
        }
        let mask = mask_of(&reports, 1);
        // The frame presented may be any of the last ones.
        assert_eq!(
            mask.covered,
            [20., 30., 40., 50.].map(|left| rect(left, 0., left + 100., 50.))
        );
        assert_eq!(mask.marked, [rect(50., 0., 150., 50.)]);
        let line = mask_of(&reports, 2).covered;
        assert!(line.len() == 1 && line[0].is_line);
        assert_eq!(mask_of(&reports, 3), FrameMask::default());
    }

    #[test]
    fn what_is_gone_is_covered_until_its_frames_are() {
        let mut reports = VecDeque::new();
        push(&mut reports, parse(&[1., 0., 0., 10., 10., 0.]));
        for _ in 1..PENDING_REPORTS {
            push(&mut reports, parse(&[]));
            assert_eq!(mask_of(&reports, 1).covered, [rect(0., 0., 10., 10.)]);
            assert!(mask_of(&reports, 1).marked.is_empty());
        }
        push(&mut reports, parse(&[]));
        assert_eq!(mask_of(&reports, 1), FrameMask::default());
    }

    #[test]
    fn a_rect_covers_whole_pixels_inside_the_output() {
        let frame = Size::from((100, 100));
        let area = |rect| output_rect(&rect, frame, (200, 100).into());
        assert_eq!(
            area(rect(10.2, 10.2, 20.2, 20.2)),
            Some(Rectangle::new((20, 10).into(), (21, 11).into()))
        );
        assert_eq!(
            area(rect(-50., 90., 10., 400.)),
            Some(Rectangle::new((0, 90).into(), (20, 10).into()))
        );
        assert_eq!(area(rect(100., 0., 150., 100.)), None);
        assert_eq!(
            area(rect(f64::NAN, 0., f64::NAN, 100.)),
            Some(Rectangle::new((0, 0).into(), (200, 100).into()))
        );
    }

    #[test]
    fn a_mark_is_as_large_as_its_room() {
        let picture = |width: i32, height: i32| {
            Picture::new(MaskPicture {
                width,
                height,
                logical_width: width as f64,
                logical_height: height as f64,
                pixels: base64::engine::general_purpose::STANDARD.encode(vec![
                    0u8;
                    (width * height * 4)
                        as usize
                ]),
            })
        };
        assert!(picture(0, 1).is_none());
        let style = MaskStyle {
            color: [0.; 3],
            icon: picture(48, 48),
            label: picture(90, 24),
        };
        let size = |is_line, room: (f64, f64)| style.mark(is_line, room.into()).map(|mark| mark.1);
        assert_eq!(size(false, (800., 600.)), Some((48., 48.).into()));
        assert_eq!(size(true, (200., 48.)), Some((90., 24.).into()));
        assert_eq!(size(true, (60., 48.)), Some((20., 20.).into()));
        assert_eq!(size(false, (10., 600.)), None);
    }
}
