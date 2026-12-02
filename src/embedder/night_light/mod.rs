//! Night Light: warms the outputs' colour temperature at night.
//!
//! The compositor owns it, so it follows its schedule whatever the shell does,
//! and applies it in the outputs' colour lookup tables (see
//! [`crate::backend::Backend::set_color_gains`]): the tint costs nothing per
//! frame, covers every plane (cursor and directly scanned-out games included),
//! and stays out of screenshots and recordings.
//!
//! Night Light is on when the schedule says so, unless the user overrode it
//! from the Helm: turning it off during the scheduled window keeps it off
//! until the window ends, and turning it on outside the window keeps it on
//! until the window starts (after which the schedule keeps it on). The override
//! is in memory only. Without a schedule the toggle is the only switch, and it
//! holds until the compositor restarts.
//!
//! The schedule is a daily window, set by hand or from sunset to sunrise at
//! the time zone's location (see [`location`] and [`sun`]). A change the
//! schedule makes fades in slowly, like dusk, ending a fixed time after the
//! window's edge on the wall clock (so a machine waking long after it is
//! already there); a change the user makes fades in at once.
//!
//! See `docs/specifications/night_light.md`.

use std::time::{Duration, Instant};

use chrono::{Local, NaiveDate, TimeZone, Timelike};
use serde_json::json;
use smithay::reexports::calloop::timer::{TimeoutAction, Timer};
use smithay::reexports::calloop::RegistrationToken;

use crate::backend::Backend;
use crate::settings::{NightLightSchedule, NightLightSettings};
use crate::state::State;

use self::location::Coordinates;
use self::schedule::{Window, MINUTES_PER_DAY};

pub mod location;
pub mod schedule;
pub mod sun;
pub mod temperature;

/// How long a change the user makes (the Helm toggle, the settings) takes to
/// fade in.
const USER_FADE: Duration = Duration::from_secs(2);

/// How long a change the schedule makes takes to fade in: from the start of
/// the window to the full temperature, and back from its end.
const SCHEDULE_FADE: Duration = Duration::from_secs(30 * 60);

/// How many updates a fade makes, at most. Each update takes one of the
/// output's vblanks from rendering (see `crate::backend::gamma`).
const FADE_STEPS: u32 = 200;

/// The shortest interval between two updates of a fade: ten a second keep the
/// tint changing smoothly and leave the shell five frames in six.
const MIN_FADE_STEP: Duration = Duration::from_millis(100);

/// How often a fade of `duration` updates the lookup tables: a short one ten
/// times a second, a long one in steps too small to see.
fn fade_step(duration: Duration) -> Duration {
    (duration / FADE_STEPS).max(MIN_FADE_STEP)
}

/// An in-progress change of temperature.
#[derive(Debug, Clone, Copy)]
struct Fade {
    from: f64,
    to: f64,
    started: Instant,
    duration: Duration,
}

/// The Night Light state. The decisions are kept free of timers, the clock and
/// the backend so they can be tested on their own; see [`apply_settings`],
/// [`set_enabled`] and the private timers for the side effects.
#[derive(Debug)]
pub struct NightLight {
    settings: NightLightSettings,
    /// Today's scheduled window.
    window: Window,
    /// The time zone's coordinates for sunset to sunrise, and the day they
    /// were looked up on (the time zone may change): looked up once a day,
    /// and only for that schedule.
    location: Option<(NaiveDate, Option<Coordinates>)>,
    /// The schedule's verdict when it was last evaluated.
    scheduled: bool,
    /// The user's Helm choice, until the schedule's next transition.
    user_override: Option<bool>,
    /// The temperature currently in the lookup tables, in kelvin.
    applied_kelvin: f64,
    fade: Option<Fade>,
    fade_token: Option<RegistrationToken>,
    schedule_token: Option<RegistrationToken>,
}

impl NightLight {
    /// Night Light as `settings` have it on the local `date` at `minute` (after
    /// midnight), already at its temperature: there is nothing to fade from at
    /// startup.
    pub fn new(settings: &NightLightSettings, date: NaiveDate, minute: u16) -> Self {
        let mut night_light = Self {
            settings: *settings,
            window: Window::Never,
            location: None,
            scheduled: false,
            user_override: None,
            applied_kelvin: temperature::NEUTRAL_KELVIN,
            fade: None,
            fade_token: None,
            schedule_token: None,
        };
        night_light.refresh_window(date, &Local);
        night_light.scheduled = night_light.window.contains(minute);
        night_light.applied_kelvin = night_light.target_kelvin();
        night_light
    }

    /// Whether Night Light is on (it may still be fading in or out).
    pub fn is_active(&self) -> bool {
        self.user_override.unwrap_or(self.scheduled)
    }

    /// The per-channel gains for the temperature currently applied.
    pub fn gains(&self) -> [f64; 3] {
        temperature::gains(self.applied_kelvin)
    }

    /// The temperature Night Light is heading to.
    fn target_kelvin(&self) -> f64 {
        if self.is_active() {
            f64::from(self.settings.temperature)
        } else {
            temperature::NEUTRAL_KELVIN
        }
    }

    /// Computes the scheduled window of `date`, in `zone`'s local time.
    /// Returns whether it changed.
    fn refresh_window<Tz: TimeZone>(&mut self, date: NaiveDate, zone: &Tz) -> bool {
        let window = match self.settings.schedule {
            NightLightSchedule::Off => Window::Never,
            NightLightSchedule::Manual => Window::daily(self.settings.from, self.settings.to),
            NightLightSchedule::SunsetToSunrise => match self.coordinates(date) {
                Some(place) => sun::night_window(date, place.latitude, place.longitude, zone),
                None => Window::Never,
            },
        };
        let changed = window != self.window;
        self.window = window;
        changed
    }

    /// The time zone's coordinates, looked up again on a new day.
    fn coordinates(&mut self, date: NaiveDate) -> Option<Coordinates> {
        match self.location {
            Some((looked_up, place)) if looked_up == date => place,
            _ => {
                let place = location::timezone_coordinates();
                if place.is_none() {
                    tracing::warn!(
                        "Night Light: the time zone gives no location, so sunset to sunrise never \
                         turns on"
                    );
                }
                self.location = Some((date, place));
                place
            }
        }
    }

    /// Records the schedule's verdict on `date` at `minute`. A transition ends
    /// the user's override: from then on the schedule decides again. Returns
    /// whether the window changed.
    fn evaluate_schedule<Tz: TimeZone>(&mut self, date: NaiveDate, minute: u16, zone: &Tz) -> bool {
        let window_changed = self.refresh_window(date, zone);
        let scheduled = self.window.contains(minute);
        if scheduled != self.scheduled {
            self.scheduled = scheduled;
            self.user_override = None;
        }
        window_changed
    }

    /// The user's Helm choice. Choosing what the schedule already says clears
    /// the override instead of pinning it.
    fn set_user_choice(&mut self, enabled: bool) {
        self.user_override = (enabled != self.scheduled).then_some(enabled);
    }

    /// Adopts new settings, re-evaluating the schedule on `date` at `minute`.
    fn set_settings<Tz: TimeZone>(
        &mut self,
        settings: &NightLightSettings,
        date: NaiveDate,
        minute: u16,
        zone: &Tz,
    ) {
        self.settings = *settings;
        self.evaluate_schedule(date, minute, zone);
    }

    /// Starts fading toward the target over `duration`, from where the tables
    /// are now. Returns whether a new fade started.
    fn retarget(&mut self, now: Instant, duration: Duration) -> bool {
        let target = self.target_kelvin();
        let heading = self.fade.map_or(self.applied_kelvin, |fade| fade.to);
        if (heading - target).abs() < 0.5 {
            return false;
        }
        self.fade = Some(Fade {
            from: self.applied_kelvin,
            to: target,
            started: now,
            duration,
        });
        true
    }

    /// Minutes since the scheduled window's last edge (its start while the
    /// schedule says on, its end while it says off), or `None` when the window
    /// has no edge.
    fn minutes_since_transition(&self, minute: u16) -> Option<u16> {
        let Window::Daily { from, to } = self.window else {
            return None;
        };
        let edge = if self.scheduled { from } else { to };
        Some((minute + MINUTES_PER_DAY - edge) % MINUTES_PER_DAY)
    }

    /// Keeps the tint on the schedule's fade at `minute`: the fade toward a
    /// transition ends [`SCHEDULE_FADE`] after the window's edge on the wall
    /// clock, not after the moment the transition is noticed. A machine that
    /// sleeps through dawn wakes up already there (in a quick fade), and one
    /// that slept mid-fade catches up instead of resuming where it stopped
    /// (the monotonic clock of a fade stops during suspend). Leaves a user's
    /// override alone. Returns whether a new fade started.
    fn follow_schedule(&mut self, now: Instant, minute: u16) -> bool {
        if self.user_override.is_some() {
            return false;
        }
        let Some(since) = self.minutes_since_transition(minute) else {
            return self.retarget(now, SCHEDULE_FADE);
        };
        let remaining = SCHEDULE_FADE
            .saturating_sub(Duration::from_secs(60 * u64::from(since)))
            .max(USER_FADE);
        // The edge is known to the minute: only a fade ending more than a
        // minute late is behind the schedule.
        let deadline = now + remaining + Duration::from_secs(60);
        if self
            .fade
            .is_some_and(|fade| fade.started + fade.duration > deadline)
        {
            self.fade = None;
        }
        self.retarget(now, remaining)
    }

    /// Advances the fade to `now`. Returns whether it is still running.
    fn step_fade(&mut self, now: Instant) -> bool {
        let Some(fade) = self.fade else {
            return false;
        };
        let progress = now.saturating_duration_since(fade.started).as_secs_f64()
            / fade.duration.as_secs_f64().max(f64::EPSILON);
        self.applied_kelvin = temperature::interpolate(fade.from, fade.to, progress);
        if progress >= 1.0 {
            self.applied_kelvin = fade.to;
            self.fade = None;
        }
        self.fade.is_some()
    }
}

/// The local date and time of day, in minutes after midnight.
pub fn local_now() -> (NaiveDate, u16) {
    let now = Local::now();
    (now.date_naive(), (now.hour() * 60 + now.minute()) as u16)
}

/// How long until the next local minute starts, with a little slack so the
/// evaluation lands inside the new minute.
fn until_next_minute() -> Duration {
    let now = Local::now();
    let elapsed = Duration::from_secs(u64::from(now.second()))
        + Duration::from_nanos(u64::from(now.nanosecond().min(999_999_999)));
    Duration::from_secs(60).saturating_sub(elapsed) + Duration::from_millis(50)
}

/// Applies the startup settings: the tables get the current temperature, and
/// the schedule starts being followed. Called once the state exists.
pub fn init<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    let gains = state.night_light.gains();
    state.backend_data.set_color_gains(gains);
    sync_schedule_timer(state);
}

/// Adopts changed settings: a new schedule or temperature fades in like a
/// change the user makes.
pub fn apply_settings<BackendData: Backend + 'static>(
    state: &mut State<BackendData>,
    settings: &NightLightSettings,
) {
    if *settings == state.night_light.settings {
        return;
    }
    let (date, minute) = local_now();
    state
        .night_light
        .set_settings(settings, date, minute, &Local);
    sync_schedule_timer(state);
    start_fade(state, USER_FADE);
    // The window shown in the Helm may have changed even when Night Light
    // did not turn on or off.
    notify(state);
}

/// The user's Helm toggle.
pub fn set_enabled<BackendData: Backend + 'static>(state: &mut State<BackendData>, enabled: bool) {
    // The minute timer may be up to a minute behind: decide on fresh ground.
    let (date, minute) = local_now();
    state.night_light.evaluate_schedule(date, minute, &Local);
    state.night_light.set_user_choice(enabled);
    start_fade(state, USER_FADE);
    notify(state);
}

/// Tells the shell whether Night Light is on, today's scheduled window (when
/// it has one) and whether any output can show it. Sent on every change, on
/// output changes and when the shell starts.
pub fn notify<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    let active = state.night_light.is_active();
    let supported = state.backend_data.color_gains_supported();
    let (from, to) = match state.night_light.window {
        Window::Daily { from, to } => (
            Some(schedule::format_time(from)),
            Some(schedule::format_time(to)),
        ),
        Window::Always | Window::Never => (None, None),
    };
    let Some(flutter_engine) = state.flutter_engine.as_mut() else {
        return;
    };
    flutter_engine.platform_method_channel.invoke_method(
        "night_light_changed",
        Some(Box::new(json!({
            "active": active,
            "supported": supported,
            "from": from,
            "to": to,
        }))),
        None,
    );
}

/// Brings Night Light to what the schedule says now, fading toward it as the
/// schedule's fade would be by now, and tells the shell when that changed it.
fn follow_clock<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    let was_active = state.night_light.is_active();
    let (date, minute) = local_now();
    let window_changed = state.night_light.evaluate_schedule(date, minute, &Local);
    let active_changed = state.night_light.is_active() != was_active;
    if state.night_light.follow_schedule(Instant::now(), minute) {
        run_fade(state);
    }
    if active_changed || window_changed {
        notify(state);
    }
}

/// The system just resumed from suspend: the minute timer, whose monotonic
/// clock stopped while the machine slept, may be most of a minute away, so
/// catch up with the schedule at once, and re-arm the timer on the new
/// minute.
pub fn on_resume<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    if let Some(token) = state.night_light.schedule_token.take() {
        state.loop_handle.remove(token);
    } else {
        return;
    }
    follow_clock(state);
    sync_schedule_timer(state);
}

/// Arms the minute timer that follows the schedule, or removes it when there
/// is no schedule. Ticking every minute follows wall-clock and DST changes
/// without computing them. Its monotonic clock stops during suspend, so a
/// resume catches up on its own (see [`on_resume`]).
fn sync_schedule_timer<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    let wanted = state.night_light.settings.schedule != NightLightSchedule::Off;
    match (wanted, state.night_light.schedule_token.is_some()) {
        (true, false) => {
            let token = state
                .loop_handle
                .insert_source(
                    Timer::from_duration(until_next_minute()),
                    |_, _, state: &mut State<BackendData>| {
                        follow_clock(state);
                        TimeoutAction::ToDuration(until_next_minute())
                    },
                )
                .expect("Failed to insert the Night Light schedule timer");
            state.night_light.schedule_token = Some(token);
        }
        (false, true) => {
            if let Some(token) = state.night_light.schedule_token.take() {
                state.loop_handle.remove(token);
            }
        }
        _ => {}
    }
}

/// Fades toward the current target over `duration`. A new fade replaces the
/// timer of the one it interrupts, whose steps may be far apart.
fn start_fade<BackendData: Backend + 'static>(state: &mut State<BackendData>, duration: Duration) {
    if state.night_light.retarget(Instant::now(), duration) {
        run_fade(state);
    }
}

/// Runs the fade just set, replacing the timer of the one before it.
fn run_fade<BackendData: Backend + 'static>(state: &mut State<BackendData>) {
    let Some(fade) = state.night_light.fade else {
        return;
    };
    if let Some(token) = state.night_light.fade_token.take() {
        state.loop_handle.remove(token);
    }
    let step = fade_step(fade.duration);
    let token = state
        .loop_handle
        .insert_source(
            Timer::immediate(),
            move |_, _, state: &mut State<BackendData>| {
                let running = state.night_light.step_fade(Instant::now());
                let gains = state.night_light.gains();
                state.backend_data.set_color_gains(gains);
                if running {
                    TimeoutAction::ToDuration(step)
                } else {
                    state.night_light.fade_token = None;
                    TimeoutAction::Drop
                }
            },
        )
        .expect("Failed to insert the Night Light fade timer");
    state.night_light.fade_token = Some(token);
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::FixedOffset;

    fn manual(from: &str, to: &str) -> NightLightSettings {
        NightLightSettings {
            schedule: NightLightSchedule::Manual,
            from: schedule::parse_time(from).unwrap(),
            to: schedule::parse_time(to).unwrap(),
            temperature: 2700,
        }
    }

    /// No schedule: only the toggle turns Night Light on.
    fn off() -> NightLightSettings {
        NightLightSettings {
            schedule: NightLightSchedule::Off,
            ..NightLightSettings::default()
        }
    }

    const NOON: u16 = 12 * 60;
    const NIGHT: u16 = 23 * 60;

    fn day() -> NaiveDate {
        NaiveDate::from_ymd_opt(2026, 12, 21).unwrap()
    }

    fn cet() -> FixedOffset {
        FixedOffset::east_opt(3600).unwrap()
    }

    fn light(settings: &NightLightSettings, minute: u16) -> NightLight {
        NightLight::new(settings, day(), minute)
    }

    fn evaluate(light: &mut NightLight, minute: u16) {
        light.evaluate_schedule(day(), minute, &cet());
    }

    #[test]
    fn starts_at_its_temperature_without_fading() {
        let night = light(&manual("20:00", "06:00"), NIGHT);
        assert!(night.is_active());
        assert_eq!(night.applied_kelvin, 2700.0);
        let day = light(&manual("20:00", "06:00"), NOON);
        assert!(!day.is_active());
        assert_eq!(day.gains(), [1.0; 3]);
    }

    #[test]
    fn without_a_schedule_only_the_toggle_turns_it_on() {
        let mut light = light(&off(), NIGHT);
        assert!(!light.is_active());
        light.set_user_choice(true);
        assert!(light.is_active());
        // No schedule transition ever clears it.
        evaluate(&mut light, NOON);
        evaluate(&mut light, NIGHT);
        assert!(light.is_active());
        light.set_user_choice(false);
        assert!(!light.is_active());
    }

    #[test]
    fn turning_it_off_at_night_holds_until_the_morning() {
        let mut light = light(&manual("20:00", "06:00"), NIGHT);
        light.set_user_choice(false);
        assert!(!light.is_active());
        evaluate(&mut light, 2 * 60);
        assert!(!light.is_active(), "still the same night");
        // 06:00 ends the window and the override with it.
        evaluate(&mut light, 6 * 60);
        assert!(!light.is_active());
        assert_eq!(light.user_override, None);
        // The next evening turns it on again.
        evaluate(&mut light, 20 * 60);
        assert!(light.is_active());
    }

    #[test]
    fn turning_it_on_in_the_day_holds_through_the_next_night() {
        let mut light = light(&manual("20:00", "06:00"), NOON);
        light.set_user_choice(true);
        assert!(light.is_active());
        evaluate(&mut light, 20 * 60);
        assert!(light.is_active());
        assert_eq!(light.user_override, None, "the schedule took over");
        evaluate(&mut light, 6 * 60);
        assert!(!light.is_active());
    }

    #[test]
    fn choosing_what_the_schedule_says_clears_the_override() {
        let mut light = light(&manual("20:00", "06:00"), NIGHT);
        light.set_user_choice(false);
        light.set_user_choice(true);
        assert_eq!(light.user_override, None);
        assert!(light.is_active());
    }

    #[test]
    fn a_new_schedule_is_evaluated_at_once() {
        let mut light = light(&off(), NIGHT);
        light.set_settings(&manual("20:00", "06:00"), day(), NIGHT, &cet());
        assert!(light.is_active());
        light.set_settings(&off(), day(), NIGHT, &cet());
        assert!(!light.is_active());
    }

    #[test]
    fn a_new_temperature_keeps_the_override() {
        let mut light = light(&off(), NOON);
        light.set_user_choice(true);
        let warmer = NightLightSettings {
            temperature: 2000,
            ..off()
        };
        light.set_settings(&warmer, day(), NOON, &cet());
        assert!(light.is_active());
        assert_eq!(light.target_kelvin(), 2000.0);
    }

    #[test]
    fn sunset_to_sunrise_follows_the_sun_at_the_location() {
        let mut light = light(&off(), NOON);
        // Paris, as its time zone places it: on 2026-12-21 the Sun sets at
        // 16:56 and rises at 08:41 (CET).
        light.location = Some((
            day(),
            Some(Coordinates {
                latitude: 48.0 + 52.0 / 60.0,
                longitude: 2.0 + 20.0 / 60.0,
            }),
        ));
        let sun = NightLightSettings {
            schedule: NightLightSchedule::SunsetToSunrise,
            ..off()
        };
        light.set_settings(&sun, day(), NOON, &cet());
        let Window::Daily { from, to } = light.window else {
            panic!("a night with a sunset and a sunrise: {:?}", light.window);
        };
        assert!(
            (16 * 60 + 50..=17 * 60 + 2).contains(&from),
            "sunset {from}"
        );
        assert!((8 * 60 + 35..=8 * 60 + 47).contains(&to), "sunrise {to}");
        assert!(!light.is_active());
        evaluate(&mut light, 17 * 60 + 30);
        assert!(light.is_active());
        evaluate(&mut light, 7 * 60);
        assert!(light.is_active());
        evaluate(&mut light, 9 * 60);
        assert!(!light.is_active());
    }

    #[test]
    fn sunset_to_sunrise_without_a_location_never_turns_on() {
        let mut light = light(&off(), NIGHT);
        light.location = Some((day(), None));
        let sun = NightLightSettings {
            schedule: NightLightSchedule::SunsetToSunrise,
            ..off()
        };
        light.set_settings(&sun, day(), NIGHT, &cet());
        assert_eq!(light.window, Window::Never);
        assert!(!light.is_active());
    }

    #[test]
    fn the_window_is_reported_when_it_changes() {
        let mut light = light(&off(), NOON);
        assert!(!light.refresh_window(day(), &cet()));
        light.settings = manual("20:00", "06:00");
        assert!(light.refresh_window(day(), &cet()));
        assert!(!light.refresh_window(day(), &cet()));
    }

    #[test]
    fn fades_from_where_it_is_to_the_target() {
        let mut light = light(&off(), NOON);
        let start = Instant::now();
        light.set_user_choice(true);
        assert!(light.retarget(start, USER_FADE));
        assert!(light.step_fade(start + USER_FADE / 2));
        let midway = light.applied_kelvin;
        assert!(midway < 6500.0 && midway > 2700.0, "{midway}");
        // Reversing mid-fade starts from the midway temperature.
        light.set_user_choice(false);
        assert!(light.retarget(start + USER_FADE / 2, USER_FADE));
        assert_eq!(light.fade.unwrap().from, midway);
        assert!(!light.step_fade(start + USER_FADE * 2));
        assert_eq!(light.applied_kelvin, 6500.0);
        assert_eq!(light.gains(), [1.0; 3]);
    }

    #[test]
    fn a_scheduled_change_fades_in_over_its_own_duration() {
        let mut light = light(&manual("20:00", "06:00"), NOON);
        let start = Instant::now();
        evaluate(&mut light, 20 * 60);
        assert!(light.retarget(start, SCHEDULE_FADE));
        assert!(light.step_fade(start + USER_FADE));
        assert!(light.applied_kelvin > 6000.0, "barely started after 2 s");
        assert!(light.step_fade(start + SCHEDULE_FADE / 2));
        assert!(!light.step_fade(start + SCHEDULE_FADE));
        assert_eq!(light.applied_kelvin, 2700.0);
    }

    #[test]
    fn a_toggle_during_a_slow_fade_restarts_it_quickly() {
        let mut light = light(&manual("20:00", "06:00"), NOON);
        let start = Instant::now();
        evaluate(&mut light, 20 * 60);
        assert!(light.retarget(start, SCHEDULE_FADE));
        light.step_fade(start + SCHEDULE_FADE / 4);
        light.set_user_choice(false);
        assert!(light.retarget(start + SCHEDULE_FADE / 4, USER_FADE));
        assert_eq!(light.fade.unwrap().duration, USER_FADE);
        assert!(!light.step_fade(start + SCHEDULE_FADE / 4 + USER_FADE));
        assert_eq!(light.applied_kelvin, 6500.0);
    }

    #[test]
    fn a_transition_noticed_on_time_fades_like_dusk() {
        let mut light = light(&manual("20:00", "06:00"), NOON);
        let start = Instant::now();
        evaluate(&mut light, 20 * 60);
        assert!(light.follow_schedule(start, 20 * 60));
        assert_eq!(light.fade.unwrap().duration, SCHEDULE_FADE);
        // The next minutes keep the same fade.
        let later = start + Duration::from_secs(60);
        evaluate(&mut light, 20 * 60 + 1);
        assert!(!light.follow_schedule(later, 20 * 60 + 1));
        assert_eq!(light.fade.unwrap().started, start);
    }

    #[test]
    fn waking_long_after_dawn_is_already_day() {
        // Asleep with Night Light on, woken at 10:00, four hours after the
        // window ended.
        let mut light = light(&manual("20:00", "06:00"), NIGHT);
        let wake = Instant::now();
        evaluate(&mut light, 10 * 60);
        assert!(!light.is_active());
        assert!(light.follow_schedule(wake, 10 * 60));
        assert_eq!(light.fade.unwrap().duration, USER_FADE);
        assert!(!light.step_fade(wake + USER_FADE));
        assert_eq!(light.gains(), [1.0; 3]);
    }

    #[test]
    fn waking_mid_dawn_finishes_with_the_dawn() {
        let mut light = light(&manual("20:00", "06:00"), NIGHT);
        let wake = Instant::now();
        evaluate(&mut light, 6 * 60 + 10);
        assert!(light.follow_schedule(wake, 6 * 60 + 10));
        assert_eq!(
            light.fade.unwrap().duration,
            SCHEDULE_FADE - Duration::from_secs(10 * 60)
        );
    }

    #[test]
    fn a_fade_interrupted_by_sleep_catches_up() {
        let mut light = light(&manual("20:00", "06:00"), NIGHT);
        let start = Instant::now();
        evaluate(&mut light, 6 * 60);
        assert!(light.follow_schedule(start, 6 * 60));
        light.step_fade(start + SCHEDULE_FADE / 6);
        // Suspended at 06:05: the monotonic clock stops, the wall clock does
        // not. Woken at 09:00, five monotonic minutes later.
        let wake = start + SCHEDULE_FADE / 6 + Duration::from_secs(1);
        evaluate(&mut light, 9 * 60);
        assert!(light.follow_schedule(wake, 9 * 60));
        assert_eq!(light.fade.unwrap().duration, USER_FADE);
        assert!(!light.step_fade(wake + USER_FADE));
        assert_eq!(light.applied_kelvin, 6500.0);
    }

    #[test]
    fn the_schedule_leaves_an_override_alone() {
        let mut light = light(&manual("20:00", "06:00"), NOON);
        light.set_user_choice(true);
        assert!(!light.follow_schedule(Instant::now(), NOON));
    }

    #[test]
    fn fade_steps_scale_with_the_fade() {
        assert_eq!(fade_step(USER_FADE), MIN_FADE_STEP);
        assert_eq!(fade_step(SCHEDULE_FADE), Duration::from_secs(9));
    }

    #[test]
    fn retargeting_to_where_it_is_does_nothing() {
        let mut light = light(&off(), NOON);
        assert!(!light.retarget(Instant::now(), USER_FADE));
        assert!(light.fade.is_none());
    }

    #[test]
    fn settings_parse_leniently() {
        let settings: NightLightSettings = serde_json::from_value(json!({
            "schedule": "manual",
            "from": "21:30",
            "to": "07:15",
            "temperature": 3000,
        }))
        .unwrap();
        assert_eq!(settings, {
            let mut expected = manual("21:30", "07:15");
            expected.temperature = 3000;
            expected
        });

        let sun: NightLightSettings =
            serde_json::from_value(json!({"schedule": "sunsetToSunrise"})).unwrap();
        assert_eq!(sun.schedule, NightLightSchedule::SunsetToSunrise);
        let off: NightLightSettings = serde_json::from_value(json!({"schedule": "off"})).unwrap();
        assert_eq!(off.schedule, NightLightSchedule::Off);

        let garbled: NightLightSettings = serde_json::from_value(json!({
            "schedule": "sometimes",
            "from": "25:00",
            "to": 7,
            "temperature": 100000,
        }))
        .unwrap();
        assert_eq!(garbled.schedule, NightLightSchedule::SunsetToSunrise);
        assert_eq!(garbled.from, 20 * 60);
        assert_eq!(garbled.to, 6 * 60);
        assert_eq!(garbled.temperature, 6500);

        let missing: NightLightSettings = serde_json::from_value(json!({})).unwrap();
        assert_eq!(missing, NightLightSettings::default());
        assert_eq!(missing.schedule, NightLightSchedule::SunsetToSunrise);
    }

    #[test]
    fn settings_round_trip_as_times_of_day() {
        let value = serde_json::to_value(manual("20:00", "06:00")).unwrap();
        assert_eq!(value["from"], "20:00");
        assert_eq!(value["to"], "06:00");
        assert_eq!(value["schedule"], "manual");
    }
}
