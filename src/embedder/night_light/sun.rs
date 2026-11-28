//! Sunrise and sunset, for the sunset-to-sunrise schedule.
//!
//! The sunrise equation, as used by NOAA's solar calculator: the solar
//! transit of the day from the Sun's mean anomaly and the equation of the
//! centre, then the hour angle at which the Sun's centre is 0.833° below the
//! horizon (refraction and the solar disc). Accurate to a minute or two away
//! from the poles, far beyond what Night Light needs.

use chrono::{NaiveDate, TimeZone, Timelike};

use super::schedule::Window;

/// The Sun's path over one day at one place.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum SunEvents {
    /// It rises and sets, at these Unix times (seconds).
    Daily { sunrise: i64, sunset: i64 },
    /// It never sets (polar day).
    AlwaysUp,
    /// It never rises (polar night).
    AlwaysDown,
}

/// Julian date of the J2000 epoch, 2000-01-01 12:00 UTC.
const J2000: f64 = 2_451_545.0;

/// Julian date of the Unix epoch.
const UNIX_EPOCH_JULIAN: f64 = 2_440_587.5;

/// Sunrise and sunset on `date` at `latitude`, `longitude` (degrees, north and
/// east positive).
pub fn sun_events(date: NaiveDate, latitude: f64, longitude: f64) -> SunEvents {
    let epoch = NaiveDate::from_ymd_opt(2000, 1, 1).expect("valid date");
    let days = (date - epoch).num_days() as f64;
    // Mean solar time: the transit nearest noon of `date` at this longitude.
    let mean_solar = days - longitude / 360.0;
    let anomaly = (357.5291 + 0.985_600_28 * mean_solar).rem_euclid(360.0);
    let anomaly_rad = anomaly.to_radians();
    let centre = 1.9148 * anomaly_rad.sin()
        + 0.0200 * (2.0 * anomaly_rad).sin()
        + 0.0003 * (3.0 * anomaly_rad).sin();
    let ecliptic_longitude = (anomaly + centre + 180.0 + 102.9372)
        .rem_euclid(360.0)
        .to_radians();
    let transit =
        J2000 + mean_solar + 0.0053 * anomaly_rad.sin() - 0.0069 * (2.0 * ecliptic_longitude).sin();
    let sin_declination = ecliptic_longitude.sin() * 23.4397_f64.to_radians().sin();
    let cos_declination = (1.0 - sin_declination * sin_declination).sqrt();
    let latitude = latitude.to_radians();
    let cos_hour_angle = ((-0.833_f64).to_radians().sin() - latitude.sin() * sin_declination)
        / (latitude.cos() * cos_declination);
    if cos_hour_angle < -1.0 {
        return SunEvents::AlwaysUp;
    }
    if cos_hour_angle > 1.0 {
        return SunEvents::AlwaysDown;
    }
    let hour_angle = cos_hour_angle.acos().to_degrees();
    let unix = |julian: f64| ((julian - UNIX_EPOCH_JULIAN) * 86_400.0).round() as i64;
    SunEvents::Daily {
        sunrise: unix(transit - hour_angle / 360.0),
        sunset: unix(transit + hour_angle / 360.0),
    }
}

/// The night of `date` in `zone`'s local time: from that day's sunset to its
/// sunrise, read as a window running past midnight. Sunrise moves by a minute
/// or two from one day to the next, so the morning half uses the same day's.
pub fn night_window<Tz: TimeZone>(
    date: NaiveDate,
    latitude: f64,
    longitude: f64,
    zone: &Tz,
) -> Window {
    match sun_events(date, latitude, longitude) {
        SunEvents::Daily { sunrise, sunset } => {
            let minute = |unix: i64| {
                zone.timestamp_opt(unix, 0).single().map(|time| {
                    let time = time.naive_local();
                    (time.hour() * 60 + time.minute()) as u16
                })
            };
            match (minute(sunset), minute(sunrise)) {
                (Some(from), Some(to)) if from != to => Window::Daily { from, to },
                _ => Window::Never,
            }
        }
        SunEvents::AlwaysUp => Window::Never,
        SunEvents::AlwaysDown => Window::Always,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::{DateTime, FixedOffset, Utc};

    /// Paris, as `zone1970.tab` places `Europe/Paris`.
    const PARIS: (f64, f64) = (48.0 + 52.0 / 60.0, 2.0 + 20.0 / 60.0);

    fn utc_minute(unix: i64) -> i64 {
        let time: DateTime<Utc> = DateTime::from_timestamp(unix, 0).unwrap();
        i64::from(time.hour() * 60 + time.minute())
    }

    fn assert_near(actual: i64, expected: i64, what: &str) {
        assert!(
            (actual - expected).abs() <= 5,
            "{what}: {actual} minutes, expected {expected} ± 5"
        );
    }

    #[test]
    fn paris_at_the_summer_solstice() {
        let date = NaiveDate::from_ymd_opt(2026, 6, 21).unwrap();
        let SunEvents::Daily { sunrise, sunset } = sun_events(date, PARIS.0, PARIS.1) else {
            panic!("the Sun rises and sets in Paris");
        };
        // 05:47 and 21:58 CEST.
        assert_near(utc_minute(sunrise), 3 * 60 + 47, "sunrise");
        assert_near(utc_minute(sunset), 19 * 60 + 58, "sunset");
    }

    #[test]
    fn paris_at_the_winter_solstice() {
        let date = NaiveDate::from_ymd_opt(2026, 12, 21).unwrap();
        let SunEvents::Daily { sunrise, sunset } = sun_events(date, PARIS.0, PARIS.1) else {
            panic!("the Sun rises and sets in Paris");
        };
        // 08:41 and 16:56 CET.
        assert_near(utc_minute(sunrise), 7 * 60 + 41, "sunrise");
        assert_near(utc_minute(sunset), 15 * 60 + 56, "sunset");
    }

    #[test]
    fn the_southern_hemisphere_has_its_summer_in_december() {
        // Sydney, 2026-12-21: 05:41 and 20:05 AEDT (UTC+11).
        let date = NaiveDate::from_ymd_opt(2026, 12, 21).unwrap();
        let SunEvents::Daily { sunrise, sunset } = sun_events(date, -33.8667, 151.2167) else {
            panic!("the Sun rises and sets in Sydney");
        };
        assert_near(utc_minute(sunrise), 18 * 60 + 41, "sunrise");
        assert_near(utc_minute(sunset), 9 * 60 + 5, "sunset");
    }

    #[test]
    fn polar_day_and_night() {
        let tromso = (69.65, 18.96);
        let summer = NaiveDate::from_ymd_opt(2026, 6, 21).unwrap();
        let winter = NaiveDate::from_ymd_opt(2026, 12, 21).unwrap();
        assert_eq!(sun_events(summer, tromso.0, tromso.1), SunEvents::AlwaysUp);
        assert_eq!(
            sun_events(winter, tromso.0, tromso.1),
            SunEvents::AlwaysDown
        );
        let zone = FixedOffset::east_opt(3600).unwrap();
        assert_eq!(
            night_window(summer, tromso.0, tromso.1, &zone),
            Window::Never
        );
        assert_eq!(
            night_window(winter, tromso.0, tromso.1, &zone),
            Window::Always
        );
    }

    #[test]
    fn the_night_window_is_in_local_time() {
        let date = NaiveDate::from_ymd_opt(2026, 12, 21).unwrap();
        let cet = FixedOffset::east_opt(3600).unwrap();
        let Window::Daily { from, to } = night_window(date, PARIS.0, PARIS.1, &cet) else {
            panic!("a night with a sunset and a sunrise");
        };
        assert_near(i64::from(from), 16 * 60 + 56, "sunset");
        assert_near(i64::from(to), 8 * 60 + 41, "sunrise");
    }
}
