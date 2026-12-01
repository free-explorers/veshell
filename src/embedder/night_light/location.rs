//! Where the machine is, roughly: the coordinates tzdata gives the system's
//! time zone.
//!
//! Every time zone of `zone1970.tab` (and the older `zone.tab`) comes with the
//! coordinates of its principal city. Sunset there is close enough to sunset
//! here for Night Light: tens of minutes at worst in a wide time zone. It needs
//! no service, no network and no permission.

use std::path::{Path, PathBuf};

/// A place on Earth, in degrees: north and east positive.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Coordinates {
    pub latitude: f64,
    pub longitude: f64,
}

/// Where tzdata usually lives when the time zone does not say.
const DEFAULT_ZONEINFO: &str = "/usr/share/zoneinfo";

/// The coordinates of the system's time zone, or `None` when it cannot be
/// told (no time zone set, a zone without coordinates such as `UTC`, or no
/// tzdata tables).
pub fn timezone_coordinates() -> Option<Coordinates> {
    let (zone, root) = system_zone()?;
    let roots = [
        root,
        std::env::var_os("TZDIR").map(PathBuf::from),
        Some(PathBuf::from(DEFAULT_ZONEINFO)),
    ];
    let roots = roots.into_iter().flatten().collect::<Vec<_>>();
    let read = |name: &str| {
        roots
            .iter()
            .find_map(|root| std::fs::read_to_string(root.join(name)).ok())
    };
    let tables = [read("zone1970.tab"), read("zone.tab")]
        .into_iter()
        .flatten()
        .collect::<Vec<_>>();
    let find = |zone: &str| {
        tables
            .iter()
            .find_map(|table| zone_coordinates(table, zone))
    };
    find(&zone).or_else(|| {
        // A backward-compatible alias (`Europe/Kiev`, `US/Eastern`): its
        // target is in the tables.
        let target = link_target(&read("tzdata.zi")?, &zone)?;
        find(&target)
    })
}

/// The system's time zone name, and the tzdata directory it was found in when
/// known: `TZ`, else the `/etc/localtime` link, else `/etc/timezone`.
fn system_zone() -> Option<(String, Option<PathBuf>)> {
    if let Ok(tz) = std::env::var("TZ") {
        let tz = tz.trim_start_matches(':');
        if !tz.is_empty() {
            if tz.starts_with('/') {
                return zone_from_path(Path::new(tz)).map(|(zone, root)| (zone, Some(root)));
            }
            return Some((tz.to_owned(), None));
        }
    }
    if let Ok(target) = std::fs::read_link("/etc/localtime") {
        if let Some((zone, root)) = zone_from_path(&target) {
            return Some((zone, Some(root)));
        }
    }
    let zone = std::fs::read_to_string("/etc/timezone").ok()?;
    let zone = zone.trim();
    (!zone.is_empty()).then(|| (zone.to_owned(), None))
}

/// Splits a path into a tzdata file into the zone name and the tzdata root:
/// `/usr/share/zoneinfo/Europe/Paris` gives `Europe/Paris` in
/// `/usr/share/zoneinfo`. `posix/` and `right/` variants name the same zone.
fn zone_from_path(path: &Path) -> Option<(String, PathBuf)> {
    let text = path.to_str()?;
    let index = text.rfind("zoneinfo/")?;
    let root = PathBuf::from(&text[..index + "zoneinfo".len()]);
    let zone = &text[index + "zoneinfo/".len()..];
    let zone = zone
        .strip_prefix("posix/")
        .or_else(|| zone.strip_prefix("right/"))
        .unwrap_or(zone);
    (!zone.is_empty()).then(|| (zone.to_owned(), root))
}

/// The coordinates `table` (a `zone1970.tab` or `zone.tab`) gives `zone`.
fn zone_coordinates(table: &str, zone: &str) -> Option<Coordinates> {
    table
        .lines()
        .filter(|line| !line.starts_with('#'))
        .find_map(|line| {
            let mut fields = line.split('\t');
            let _countries = fields.next()?;
            let coordinates = fields.next()?;
            (fields.next()? == zone).then(|| parse_iso6709(coordinates))?
        })
}

/// The zone an alias of `tzdata.zi` links to (`L <target> <alias>` lines).
fn link_target(tzdata: &str, zone: &str) -> Option<String> {
    tzdata.lines().find_map(|line| {
        let mut fields = line.split_whitespace();
        (fields.next()? == "L").then_some(())?;
        let target = fields.next()?;
        (fields.next()? == zone).then(|| target.to_owned())
    })
}

/// Parses tzdata's ISO 6709 coordinates: `±DDMM±DDDMM` or
/// `±DDMMSS±DDDMMSS`.
fn parse_iso6709(text: &str) -> Option<Coordinates> {
    let split = text.get(1..)?.find(['+', '-'])? + 1;
    let (latitude, longitude) = text.split_at(split);
    Some(Coordinates {
        latitude: parse_angle(latitude, 2)?,
        longitude: parse_angle(longitude, 3)?,
    })
}

/// A signed angle with `degree_digits` digits of degrees, then minutes and
/// optionally seconds.
fn parse_angle(text: &str, degree_digits: usize) -> Option<f64> {
    let sign = match text.as_bytes().first()? {
        b'+' => 1.0,
        b'-' => -1.0,
        _ => return None,
    };
    let digits = text.get(1..)?;
    if !digits.bytes().all(|byte| byte.is_ascii_digit()) {
        return None;
    }
    let field = |range: std::ops::Range<usize>| digits.get(range)?.parse::<f64>().ok();
    let degrees = field(0..degree_digits)?;
    let minutes = field(degree_digits..degree_digits + 2)?;
    let seconds = match digits.len() - degree_digits {
        2 => 0.0,
        4 => field(degree_digits + 2..degree_digits + 4)?,
        _ => return None,
    };
    Some(sign * (degrees + minutes / 60.0 + seconds / 3600.0))
}

#[cfg(test)]
mod tests {
    use super::*;

    const TABLE: &str = "# tzdb timezone descriptions\n\
        FR,MC\t+4852+00220\tEurope/Paris\n\
        US\t+404251-0740023\tAmerica/New_York\tEastern (most areas)\n\
        AU\t-3352+15113\tAustralia/Sydney\tNew South Wales (most areas)\n";

    fn close(actual: Coordinates, latitude: f64, longitude: f64) {
        assert!(
            (actual.latitude - latitude).abs() < 1e-6
                && (actual.longitude - longitude).abs() < 1e-6,
            "{actual:?}"
        );
    }

    #[test]
    fn rejects_malformed_coordinates() {
        for text in ["", "+", "é+4852", "+4852é0220", "+48520220"] {
            assert!(parse_iso6709(text).is_none(), "{text:?}");
        }
    }

    #[test]
    fn reads_both_coordinate_precisions() {
        close(
            zone_coordinates(TABLE, "Europe/Paris").unwrap(),
            48.0 + 52.0 / 60.0,
            2.0 + 20.0 / 60.0,
        );
        close(
            zone_coordinates(TABLE, "America/New_York").unwrap(),
            40.0 + 42.0 / 60.0 + 51.0 / 3600.0,
            -(74.0 + 0.0 / 60.0 + 23.0 / 3600.0),
        );
        close(
            zone_coordinates(TABLE, "Australia/Sydney").unwrap(),
            -(33.0 + 52.0 / 60.0),
            151.0 + 13.0 / 60.0,
        );
    }

    #[test]
    fn unknown_zones_and_bad_coordinates_have_none() {
        assert_eq!(zone_coordinates(TABLE, "UTC"), None);
        assert_eq!(zone_coordinates(TABLE, "Europe"), None);
        assert_eq!(parse_iso6709("+48x2+00220"), None);
        assert_eq!(parse_iso6709("4852+00220"), None);
        assert_eq!(parse_iso6709("+485+00220"), None);
    }

    #[test]
    fn aliases_resolve_through_tzdata_links() {
        let tzdata = "Z Europe/Kyiv 2:2:4 - LMT 1880\nL Europe/Kyiv Europe/Kiev\nL America/New_York US/Eastern\n";
        assert_eq!(
            link_target(tzdata, "Europe/Kiev").as_deref(),
            Some("Europe/Kyiv")
        );
        assert_eq!(
            link_target(tzdata, "US/Eastern").as_deref(),
            Some("America/New_York")
        );
        assert_eq!(link_target(tzdata, "Europe/Kyiv"), None);
    }

    #[test]
    fn the_localtime_link_names_the_zone_and_its_tzdata() {
        assert_eq!(
            zone_from_path(Path::new("/usr/share/zoneinfo/Europe/Paris")),
            Some(("Europe/Paris".into(), PathBuf::from("/usr/share/zoneinfo")))
        );
        // NixOS links through /etc/zoneinfo.
        assert_eq!(
            zone_from_path(Path::new("/etc/zoneinfo/America/New_York")),
            Some(("America/New_York".into(), PathBuf::from("/etc/zoneinfo")))
        );
        assert_eq!(
            zone_from_path(Path::new("../usr/share/zoneinfo/posix/Europe/Paris")),
            Some((
                "Europe/Paris".into(),
                PathBuf::from("../usr/share/zoneinfo")
            ))
        );
        assert_eq!(zone_from_path(Path::new("/etc/localtime")), None);
    }
}
