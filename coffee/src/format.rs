pub fn bytes(n: u64) -> String {
    const UNITS: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut v = n as f64;
    let mut u = 0;
    while v >= 1000.0 && u + 1 < UNITS.len() {
        v /= 1000.0;
        u += 1;
    }
    match (u, v >= 100.0) {
        (0, _) => format!("{n} B"),
        (_, true) => format!("{v:.0} {}", UNITS[u]),
        (_, false) => format!("{v:.1} {}", UNITS[u]),
    }
}

pub fn duration(ns: u64) -> String {
    let total_cs = ns / 10_000_000;
    let (cs, secs) = (total_cs % 100, total_cs / 100);
    let (h, m, sec) = (secs / 3600, secs % 3600 / 60, secs % 60);
    if h > 0 {
        format!("{h}:{m:02}:{sec:02}")
    } else {
        format!("{m}:{sec:02}.{cs:02}")
    }
}

pub fn rate(bytes_per_s: f32) -> String {
    const UNITS: [&str; 4] = ["B/s", "KB/s", "MB/s", "GB/s"];
    let mut v = f64::from(bytes_per_s.max(0.0));
    let mut u = 0;
    while v >= 1000.0 && u + 1 < UNITS.len() {
        v /= 1000.0;
        u += 1;
    }
    if v >= 100.0 || u == 0 {
        format!("{v:.0} {}", UNITS[u])
    } else {
        format!("{v:.1} {}", UNITS[u])
    }
}

pub fn watts(w: f32) -> String {
    if w < 1.0 {
        format!("{:.0} mW", w * 1000.0)
    } else if w >= 100.0 {
        format!("{w:.0} W")
    } else {
        format!("{w:.1} W")
    }
}

pub fn uptime(seconds: i64) -> String {
    let s = seconds.max(0) as u64;
    let d = s / 86_400;
    let h = (s % 86_400) / 3_600;
    let m = (s % 3_600) / 60;
    if d > 0 {
        format!("{d}d {h}h")
    } else if h > 0 {
        format!("{h}h {m}m")
    } else {
        format!("{m}m")
    }
}

pub fn ago(now: i64, then: i64) -> String {
    if then <= 0 {
        return "–".to_owned();
    }
    const MIN: i64 = 60;
    const HOUR: i64 = 3_600;
    const DAY: i64 = 86_400;
    const WEEK: i64 = 7 * DAY;
    const MONTH: i64 = 30 * DAY;
    const YEAR: i64 = 365 * DAY;
    let d = now - then;
    if d < MIN {
        "Just now".to_owned()
    } else if d < HOUR {
        format!("{} min ago", d / MIN)
    } else if d < DAY {
        format!("{} hours ago", d / HOUR)
    } else if d < 2 * DAY {
        "Yesterday".to_owned()
    } else if d < 2 * WEEK {
        format!("{} days ago", d / DAY)
    } else if d < 2 * MONTH {
        format!("{} weeks ago", d / WEEK)
    } else if d < YEAR {
        format!("{} months ago", d / MONTH)
    } else {
        let y = d / YEAR;
        if y == 1 {
            "1 year ago".to_owned()
        } else {
            format!("{y} years ago")
        }
    }
}

pub fn installed_gb(bytes: u64) -> String {
    format!("{} GB", bytes.saturating_add(1 << 29) >> 30)
}

pub fn split_value_unit(s: &str) -> (&str, &str) {
    s.split_once(' ').unwrap_or((s, ""))
}

pub fn started_at(boot: i64) -> String {
    let t: libc::time_t = boot;
    let mut tm = std::mem::MaybeUninit::<libc::tm>::zeroed();
    let mut buf = [0u8; 64];
    // SAFETY: `t` and `tm` are valid pointers for `localtime_r`; when it returns non-null,
    // `tm` is initialized and valid to pass to `strftime` with a NUL-terminated format string
    // and writable output buffer `buf`.
    let n = unsafe {
        if libc::localtime_r(&t, tm.as_mut_ptr()).is_null() {
            return "–".to_owned();
        }
        let tm = tm.assume_init();
        libc::strftime(
            buf.as_mut_ptr().cast::<libc::c_char>(),
            buf.len(),
            c"%a, %b %e, %Y, %H:%M".as_ptr(),
            &tm,
        )
    };
    if n == 0 {
        return "–".to_owned();
    }
    String::from_utf8_lossy(&buf[..n]).into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bytes_durations_dates_and_uptime_match_finder_format() {
        const MIN: i64 = 60;
        const HOUR: i64 = 3_600;
        const DAY: i64 = 86_400;
        const WEEK: i64 = 7 * DAY;

        assert_eq!(bytes(999), "999 B");
        assert_eq!(bytes(1_500_000), "1.5 MB");
        assert_eq!(bytes(120_000_000_000), "120 GB");
        assert_eq!(duration(1_500_000_000), "0:01.50");
        assert_eq!(
            duration(((HOUR + MIN + 5) as u64) * 1_000_000_000),
            "1:01:05"
        );

        let now: i64 = 1_800_000_000;
        assert_eq!(ago(now, 0), "–");
        assert_eq!(ago(now, now - 10), "Just now");
        assert_eq!(ago(now, now - 5 * MIN), "5 min ago");
        assert_eq!(ago(now, now - 3 * HOUR), "3 hours ago");
        assert_eq!(ago(now, now - 30 * HOUR), "Yesterday");
        assert_eq!(ago(now, now - 4 * DAY), "4 days ago");
        assert_eq!(ago(now, now - 3 * WEEK), "3 weeks ago");
        assert_eq!(ago(now, now - 5 * 30 * DAY), "5 months ago");
        assert_eq!(ago(now, now - 400 * DAY), "1 year ago");
        assert_eq!(ago(now, now - 800 * DAY), "2 years ago");

        assert_eq!(uptime(7 * MIN + 30), "7m");
        assert_eq!(uptime(5 * HOUR + 7 * MIN), "5h 7m");
        assert_eq!(uptime(2 * DAY + 5 * HOUR + 7 * MIN), "2d 5h");
    }

    #[test]
    fn rate_watts_installed_split_and_started_at() {
        assert_eq!(rate(-5.0), "0 B/s");
        assert_eq!(rate(512.0), "512 B/s");
        assert_eq!(rate(1_500.0), "1.5 KB/s");
        assert_eq!(rate(125_000.0), "125 KB/s");
        assert_eq!(rate(2_500_000_000.0), "2.5 GB/s");

        assert_eq!(watts(0.42), "420 mW");
        assert_eq!(watts(12.34), "12.3 W");
        assert_eq!(watts(123.6), "124 W");

        assert_eq!(installed_gb(16 * (1 << 30)), "16 GB");
        assert_eq!(installed_gb(16 * (1 << 30) - (1 << 28)), "16 GB");
        assert_eq!(installed_gb(0), "0 GB");

        assert_eq!(split_value_unit("12.3 GB"), ("12.3", "GB"));
        assert_eq!(split_value_unit("42%"), ("42%", ""));

        let s = started_at(0);
        assert!(s.contains("1970") || s.contains("1969"));
    }
}
