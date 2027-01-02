use std::collections::HashMap;
use std::fmt::Write as _;
use std::path::{Path, PathBuf};

const DIR: &str = "Library/Application Support/nanokeep";
pub const SAVE_EVERY: i64 = 300;

const PER_PICK: i32 = 4;
const MAX_PICKS: u32 = 8;
const RECENCY_TIERS: [(i64, i32); 4] = [(3_600, 24), (86_400, 16), (604_800, 8), (30 * 86_400, 4)];

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Use {
    pub at: i64,
    pub picks: u32,
}

pub struct Ledger {
    seen: HashMap<String, Use>,
    home: PathBuf,
    pub dirty: bool,
    pub saved_at: i64,
    pub runs: u64,
}

impl Ledger {
    pub fn new(home: impl Into<PathBuf>) -> Self {
        Self {
            seen: HashMap::new(),
            home: home.into(),
            dirty: false,
            saved_at: 0,
            runs: 0,
        }
    }

    pub fn observe(&mut self, procs: &[crate::sample::Proc], now: i64) {
        for p in procs {
            self.record(&p.bundle, now);
        }
    }

    pub fn record(&mut self, bundle: &str, at: i64) {
        let Some(u) = self.entry(bundle) else {
            return;
        };
        if at > u.at {
            u.at = at;
            self.dirty = true;
            self.runs += 1;
        }
    }

    fn entry(&mut self, bundle: &str) -> Option<&mut Use> {
        if bundle.is_empty() || bundle.contains(['\t', '\n']) {
            return None;
        }
        if !self.seen.contains_key(bundle) {
            self.seen.insert(bundle.to_owned(), Use::default());
        }
        self.seen.get_mut(bundle)
    }

    pub fn pick(&mut self, bundle: &str) {
        let Some(u) = self.entry(bundle) else {
            return;
        };
        u.picks = u.picks.saturating_add(1);
        self.dirty = true;
    }

    pub fn last_seen(&self, bundle: &str) -> i64 {
        self.seen.get(bundle).map_or(0, |u| u.at)
    }

    pub fn boost(&self, bundle: &str, now: i64) -> i32 {
        let Some(u) = self.seen.get(bundle) else {
            return 0;
        };
        let age = now.saturating_sub(u.at);
        let mut recent = 0;
        if u.at != 0 {
            for (within, boost) in RECENCY_TIERS {
                if age < within {
                    recent = boost;
                    break;
                }
            }
        }
        recent + PER_PICK * u.picks.min(MAX_PICKS) as i32
    }

    pub fn apply(&self, list: &mut [crate::apps::AppInfo]) -> bool {
        let mut changed = false;
        for info in list {
            let seen = self.last_seen(&info.path.to_string_lossy());
            changed = changed || seen != info.last_opened;
            info.last_opened = seen;
        }
        changed
    }

    pub fn load(&mut self) {
        let path = self.home.join(DIR).join("usage.tsv");
        let Ok(data) = std::fs::read(path) else {
            return;
        };
        let mut gone = false;
        for line in data.split(|&b| b == b'\n') {
            let Some(tab) = line.iter().position(|&b| b == b'\t') else {
                continue;
            };
            let Ok(at_str) = std::str::from_utf8(&line[..tab]) else {
                continue;
            };
            let Ok(at) = at_str.parse::<i64>() else {
                continue;
            };
            let rest = &line[tab + 1..];
            let (bundle_bytes, count) = match rest.iter().position(|&b| b == b'\t') {
                Some(end) => {
                    let count = std::str::from_utf8(&rest[end + 1..])
                        .ok()
                        .and_then(|s| s.parse::<u32>().ok())
                        .unwrap_or(0);
                    (&rest[..end], count)
                }
                None => (rest, 0),
            };
            let Ok(bundle) = std::str::from_utf8(bundle_bytes) else {
                continue;
            };
            if bundle.is_empty() || !Path::new(bundle).exists() {
                gone = true;
                continue;
            }
            let Some(u) = self.entry(bundle) else {
                continue;
            };
            u.at = u.at.max(at);
            u.picks = count;
        }
        self.dirty = gone;
    }

    pub fn save(&mut self) -> std::io::Result<()> {
        let dir = self.home.join(DIR);
        std::fs::create_dir_all(&dir)?;
        let mut text = String::new();
        for (bundle, u) in &self.seen {
            let _ = writeln!(text, "{}\t{}\t{}", u.at, bundle, u.picks);
        }
        let tmp = dir.join("usage.tsv.tmp");
        let final_path = dir.join("usage.tsv");
        std::fs::write(&tmp, text.as_bytes())?;
        std::fs::rename(&tmp, &final_path)?;
        self.dirty = false;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sample::Proc;

    struct TempDir(PathBuf);

    impl TempDir {
        fn new(label: &str) -> Self {
            let nanos = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_nanos();
            let path = std::env::temp_dir().join(format!(
                "nanokeep_usage_{label}_{}_{nanos}",
                std::process::id()
            ));
            std::fs::create_dir_all(&path).expect("create temp dir");
            Self(path)
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn proc_with_bundle(pid: i32, bundle: &str) -> Proc {
        Proc {
            pid,
            bundle: bundle.to_owned(),
            ..Proc::default()
        }
    }

    #[test]
    fn observe_save_load_and_prune_deleted_bundles() {
        let tmp = TempDir::new("observe");
        let foo = tmp.0.join("Foo.app");
        let bar = tmp.0.join("Bar.app");
        let gone = tmp.0.join("Gone.app");
        let never = tmp.0.join("Never.app");
        for p in [&foo, &bar, &gone] {
            std::fs::create_dir_all(p).unwrap();
        }
        let foo_s = foo.to_string_lossy().into_owned();
        let bar_s = bar.to_string_lossy().into_owned();
        let gone_s = gone.to_string_lossy().into_owned();
        let never_s = never.to_string_lossy().into_owned();

        let mut first = Ledger::new(&tmp.0);
        first.observe(
            &[
                proc_with_bundle(10, &foo_s),
                proc_with_bundle(11, ""),
                proc_with_bundle(12, &bar_s),
                proc_with_bundle(13, &gone_s),
                proc_with_bundle(14, "bad\tname"),
                proc_with_bundle(15, "bad\nname"),
            ],
            1_000,
        );
        assert_eq!(first.runs, 3);
        first.observe(&[proc_with_bundle(10, &foo_s)], 2_000);
        assert_eq!(first.runs, 4);
        assert_eq!(first.last_seen(&foo_s), 2_000);
        assert_eq!(first.last_seen(&bar_s), 1_000);
        assert_eq!(first.last_seen(&gone_s), 1_000);
        assert_eq!(first.last_seen(&never_s), 0);
        assert_eq!(first.last_seen(""), 0);
        assert!(first.dirty);
        first.save().unwrap();
        assert!(!first.dirty);

        std::fs::remove_dir(&gone).unwrap();

        let mut second = Ledger::new(&tmp.0);
        second.load();
        assert!(second.dirty);
        assert_eq!(second.last_seen(&foo_s), 2_000);
        assert_eq!(second.last_seen(&bar_s), 1_000);
        assert_eq!(second.last_seen(&gone_s), 0);
        assert_eq!(second.last_seen(&never_s), 0);

        second.observe(&[proc_with_bundle(12, &bar_s)], 500);
        assert_eq!(second.last_seen(&bar_s), 1_000);
    }

    #[test]
    fn picks_and_recency_tiers_boost_scores() {
        let tmp = TempDir::new("picks");
        let foo = tmp.0.join("Foo.app");
        let bar = tmp.0.join("Bar.app");
        let old = tmp.0.join("Old.app");
        for p in [&foo, &bar, &old] {
            std::fs::create_dir_all(p).unwrap();
        }
        let foo_s = foo.to_string_lossy().into_owned();
        let bar_s = bar.to_string_lossy().into_owned();
        let old_s = old.to_string_lossy().into_owned();

        let mut first = Ledger::new(&tmp.0);
        first.observe(&[proc_with_bundle(10, &foo_s)], 1_000);
        first.pick(&foo_s);
        first.pick(&foo_s);
        first.pick(&bar_s);
        assert_eq!(first.boost(&foo_s, 1_000 + 3_599), 24 + 8);
        assert_eq!(first.boost(&foo_s, 1_000 + 3_600), 16 + 8);
        assert_eq!(first.boost(&foo_s, 1_000 + 86_400), 8 + 8);
        assert_eq!(first.boost(&foo_s, 1_000 + 604_800), 4 + 8);
        assert_eq!(first.boost(&foo_s, 1_000 + 30 * 86_400), 8);
        assert_eq!(first.boost(&bar_s, 1_000), 4);
        for _ in 0..20 {
            first.pick(&bar_s);
        }
        assert_eq!(first.boost(&bar_s, 1_000), 32);
        first.save().unwrap();

        let mut second = Ledger::new(&tmp.0);
        second.load();
        assert!(!second.dirty);
        let year_later = 1_000 + 365 * 86_400;
        assert_eq!(second.boost(&foo_s, year_later), 8);
        assert_eq!(second.boost(&bar_s, year_later), 32);
        assert_eq!(second.boost(&old_s, year_later), 0);
        assert_eq!(second.last_seen(&foo_s), 1_000);
        assert_eq!(second.last_seen(&bar_s), 0);

        let tsv = tmp.0.join(DIR).join("usage.tsv");
        std::fs::write(&tsv, format!("700\t{old_s}\n")).unwrap();
        let mut third = Ledger::new(&tmp.0);
        third.load();
        assert_eq!(third.last_seen(&old_s), 700);
        assert_eq!(third.boost(&old_s, year_later), 0);
    }
}
