//! Recognizes multi-finger swipes among touches (see
//! `docs/specifications/touch.md`).

use smithay::utils::{Logical, Point};

/// How far the fingers travel together before it is a swipe (logical pixels).
const SLOP: f64 = 24.0;

/// How far each finger must have gone the way they go together. It tells a
/// swipe from a pinch or from fingers resting while one moves.
const FINGER_SLOP: f64 = 8.0;

/// How far a finger may go without a swipe being recognized. Past it, the
/// fingers are doing something else.
const GIVE_UP: f64 = 120.0;

const MIN_FINGERS: usize = 3;
const MAX_FINGERS: usize = 4;

#[derive(Debug, PartialEq)]
pub enum SwipeEvent {
    /// The fingers started a swipe, having already travelled this far.
    Begin {
        fingers: usize,
        delta: Point<f64, Logical>,
    },
    Update {
        delta: Point<f64, Logical>,
    },
    End {
        cancelled: bool,
    },
}

#[derive(Debug)]
struct Finger {
    id: i32,
    start: Point<f64, Logical>,
    location: Point<f64, Logical>,
}

#[derive(Debug, Default, PartialEq)]
enum Phase {
    /// Fingers may still make a swipe.
    #[default]
    Possible,
    Swiping,
    /// They will not, until all are lifted.
    Over,
}

/// The fingers on the screen, and whether they swipe.
#[derive(Debug, Default)]
pub struct SwipeRecognizer {
    fingers: Vec<Finger>,
    /// The view the first finger landed on.
    view_id: Option<i64>,
    phase: Phase,
}

impl SwipeRecognizer {
    pub fn is_swiping(&self) -> bool {
        self.phase == Phase::Swiping
    }

    /// How many fingers there are when they may be starting a swipe.
    pub fn undecided(&self) -> Option<usize> {
        let count = self.fingers.len();
        (self.phase == Phase::Possible && count >= MIN_FINGERS).then_some(count)
    }

    /// The fingers of the swipe.
    pub fn ids(&self) -> Vec<i32> {
        self.fingers.iter().map(|finger| finger.id).collect()
    }

    /// The fingers make no swipe, whatever they do.
    pub fn reject(&mut self) {
        if !self.fingers.is_empty() {
            self.phase = Phase::Over;
        }
    }

    /// A finger landed. During a swipe it changes what the gesture is, so it
    /// ends the swipe; a fourth finger may then start its own.
    pub fn down(
        &mut self,
        id: i32,
        view_id: i64,
        location: Point<f64, Logical>,
    ) -> Option<SwipeEvent> {
        let first_view = *self.view_id.get_or_insert(view_id);
        let ended = self.is_swiping();
        self.fingers.push(Finger {
            id,
            start: location,
            location,
        });
        if view_id != first_view || self.fingers.len() > MAX_FINGERS {
            self.phase = Phase::Over;
        } else if ended {
            self.phase = Phase::Possible;
        }
        // What the fingers did before they were all there is not the swipe.
        for finger in &mut self.fingers {
            finger.start = finger.location;
        }
        ended.then_some(SwipeEvent::End { cancelled: true })
    }

    /// A finger moved.
    pub fn motion(&mut self, id: i32, location: Point<f64, Logical>) -> Option<SwipeEvent> {
        let count = self.fingers.len();
        let finger = self.fingers.iter_mut().find(|finger| finger.id == id)?;
        let moved = location - finger.location;
        finger.location = location;
        match self.phase {
            Phase::Over => None,
            Phase::Swiping => Some(SwipeEvent::Update {
                delta: (moved.x / count as f64, moved.y / count as f64).into(),
            }),
            Phase::Possible => {
                if count < MIN_FINGERS {
                    return None;
                }
                let travels: Vec<Point<f64, Logical>> = self
                    .fingers
                    .iter()
                    .map(|finger| finger.location - finger.start)
                    .collect();
                let sum = travels
                    .iter()
                    .fold(Point::from((0.0, 0.0)), |sum: Point<f64, Logical>, t| {
                        sum + *t
                    });
                let mean: Point<f64, Logical> = (sum.x / count as f64, sum.y / count as f64).into();
                let distance = mean.x.hypot(mean.y);
                let together = distance >= SLOP
                    && travels.iter().all(|travel| {
                        (travel.x * mean.x + travel.y * mean.y) / distance >= FINGER_SLOP
                    });
                if together {
                    self.phase = Phase::Swiping;
                    return Some(SwipeEvent::Begin {
                        fingers: count,
                        delta: mean,
                    });
                }
                if travels
                    .iter()
                    .any(|travel| travel.x.hypot(travel.y) > GIVE_UP)
                {
                    self.phase = Phase::Over;
                }
                None
            }
        }
    }

    /// A finger was lifted, or taken back by the device. The swipe ends with
    /// its first finger.
    pub fn up(&mut self, id: i32, cancelled: bool) -> Option<SwipeEvent> {
        let count = self.fingers.len();
        self.fingers.retain(|finger| finger.id != id);
        if self.fingers.len() == count {
            return None;
        }
        let ended = self.is_swiping();
        self.phase = Phase::Over;
        if self.fingers.is_empty() {
            *self = SwipeRecognizer::default();
        }
        ended.then_some(SwipeEvent::End { cancelled })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn land(recognizer: &mut SwipeRecognizer, count: i32) {
        for id in 0..count {
            let location = (100.0 * f64::from(id), 100.0).into();
            assert_eq!(recognizer.down(id, 0, location), None);
        }
    }

    /// Moves every finger by (dx, dy) and returns what came of it.
    fn slide(recognizer: &mut SwipeRecognizer, dx: f64, dy: f64) -> Vec<SwipeEvent> {
        let fingers: Vec<(i32, Point<f64, Logical>)> = recognizer
            .fingers
            .iter()
            .map(|finger| (finger.id, finger.location))
            .collect();
        fingers
            .into_iter()
            .filter_map(|(id, location)| recognizer.motion(id, location + Point::from((dx, dy))))
            .collect()
    }

    #[test]
    fn three_fingers_swipe() {
        let mut recognizer = SwipeRecognizer::default();
        land(&mut recognizer, 3);
        assert_eq!(slide(&mut recognizer, 10.0, 0.0), []);
        let events = slide(&mut recognizer, 20.0, 0.0);
        assert!(matches!(events[0], SwipeEvent::Begin { fingers: 3, .. }));
        // The mean of the fingers' movements, one third of each finger's.
        let total: f64 = slide(&mut recognizer, 30.0, 0.0)
            .iter()
            .map(|event| match event {
                SwipeEvent::Update { delta } => delta.x,
                _ => panic!(),
            })
            .sum();
        assert!((total - 30.0).abs() < 1e-6);
        assert_eq!(
            recognizer.up(1, false),
            Some(SwipeEvent::End { cancelled: false })
        );
        // The fingers left make nothing more.
        assert_eq!(slide(&mut recognizer, 100.0, 0.0), []);
        recognizer.up(0, false);
        recognizer.up(2, false);
        land(&mut recognizer, 3);
        assert!(!slide(&mut recognizer, 0.0, 60.0).is_empty());
    }

    #[test]
    fn a_hand_is_undecided_until_it_swipes() {
        let mut recognizer = SwipeRecognizer::default();
        land(&mut recognizer, 2);
        assert_eq!(recognizer.undecided(), None);
        recognizer.down(2, 0, (200.0, 100.0).into());
        assert_eq!(recognizer.undecided(), Some(3));
        slide(&mut recognizer, 40.0, 0.0);
        assert_eq!(recognizer.undecided(), None);
    }

    #[test]
    fn two_fingers_do_not_swipe() {
        let mut recognizer = SwipeRecognizer::default();
        land(&mut recognizer, 2);
        assert_eq!(slide(&mut recognizer, 100.0, 0.0), []);
    }

    #[test]
    fn a_pinch_is_not_a_swipe() {
        let mut recognizer = SwipeRecognizer::default();
        land(&mut recognizer, 3);
        for step in 1..20 {
            let spread = 8.0 * f64::from(step);
            assert_eq!(recognizer.motion(0, (-spread, 100.0).into()), None);
            assert_eq!(recognizer.motion(2, (200.0 + spread, 100.0).into()), None);
        }
        assert_eq!(recognizer.phase, Phase::Over);
    }

    #[test]
    fn a_resting_hand_is_not_a_swipe() {
        let mut recognizer = SwipeRecognizer::default();
        land(&mut recognizer, 3);
        assert_eq!(recognizer.motion(0, (110.0, 100.0).into()), None);
        assert_eq!(recognizer.motion(0, (200.0, 100.0).into()), None);
    }

    #[test]
    fn a_third_finger_turns_a_scroll_into_a_swipe() {
        let mut recognizer = SwipeRecognizer::default();
        land(&mut recognizer, 2);
        assert_eq!(slide(&mut recognizer, 0.0, 300.0), []);
        recognizer.down(2, 0, (200.0, 400.0).into());
        let events = slide(&mut recognizer, 0.0, 40.0);
        assert!(matches!(events[0], SwipeEvent::Begin { fingers: 3, .. }));
    }

    #[test]
    fn fingers_on_two_views_do_not_swipe() {
        let mut recognizer = SwipeRecognizer::default();
        land(&mut recognizer, 2);
        recognizer.down(2, 1, (200.0, 100.0).into());
        assert_eq!(slide(&mut recognizer, 100.0, 0.0), []);
    }

    #[test]
    fn a_fourth_finger_turns_the_swipe_into_its_own() {
        let mut recognizer = SwipeRecognizer::default();
        land(&mut recognizer, 3);
        slide(&mut recognizer, 40.0, 0.0);
        assert!(recognizer.is_swiping());
        assert_eq!(
            recognizer.down(3, 0, (300.0, 100.0).into()),
            Some(SwipeEvent::End { cancelled: true })
        );
        let events = slide(&mut recognizer, 0.0, -40.0);
        assert!(matches!(events[0], SwipeEvent::Begin { fingers: 4, .. }));
    }

    #[test]
    fn five_fingers_do_not_swipe() {
        let mut recognizer = SwipeRecognizer::default();
        land(&mut recognizer, 5);
        assert_eq!(slide(&mut recognizer, 100.0, 0.0), []);
    }
}
