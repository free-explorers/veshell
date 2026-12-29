//! The memory of the Browser's pages, bounded on a computer with little of it.

use std::fs;
use std::sync::OnceLock;

/// A computer with less memory than this (MiB) has little of it: one sold
/// with 8 GiB, whose graphics and firmware keep a part.
const LITTLE_MEMORY: u64 = 10 * 1024;

/// The most memory (MiB) a page's process may use, with little memory: WebKit
/// starts to free what it can do without at a third of it, and gives up all
/// it can at half. None leaves WebKit its own limit (3 GiB).
fn page_limit() -> Option<u32> {
    static LIMIT: OnceLock<Option<u32>> = OnceLock::new();
    *LIMIT.get_or_init(|| limit_for(parse_total(&fs::read_to_string("/proc/meminfo").ok()?)?))
}

/// [`page_limit`] on a computer with [total] MiB.
fn limit_for(total: u64) -> Option<u32> {
    (total < LITTLE_MEMORY).then(|| (total / 6).max(512) as u32)
}

/// The computer's memory, in MiB.
fn parse_total(meminfo: &str) -> Option<u64> {
    let line = meminfo
        .lines()
        .find_map(|line| line.strip_prefix("MemTotal:"))?;
    let kibibytes: u64 = line.split_whitespace().next()?.parse().ok()?;
    Some(kibibytes / 1024)
}

/// The context of every page: WebKit's default one, or, with little memory,
/// one whose processes free theirs sooner.
pub fn context() -> webkit6::WebContext {
    if let Some(limit) = page_limit() {
        let mut settings = webkit6::MemoryPressureSettings::new();
        settings.set_memory_limit(limit);
        return webkit6::WebContext::builder()
            .memory_pressure_settings(&settings)
            .build();
    }
    webkit6::WebContext::default().unwrap_or_default()
}

/// Whether the pages a tile left stay alive, for back and forward to show
/// them at once: each may hold hundreds of megabytes in a process of its own.
/// With little memory they load again instead.
pub fn keeps_left_pages() -> bool {
    page_limit().is_none()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_total_memory() {
        let meminfo = "MemTotal:        7990272 kB\nMemFree:          846798 kB\n";
        assert_eq!(parse_total(meminfo), Some(7803));
        assert_eq!(parse_total("MemFree: 1 kB\n"), None);
    }

    #[test]
    fn bounds_the_pages_only_with_little_memory() {
        assert_eq!(limit_for(7803), Some(1300));
        assert_eq!(limit_for(1900), Some(512));
        assert_eq!(limit_for(15_800), None);
    }
}
