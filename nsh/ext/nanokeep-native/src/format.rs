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
