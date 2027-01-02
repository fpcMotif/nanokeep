use std::ffi::OsStr;
use std::fs;
use std::os::unix::ffi::OsStrExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use crate::walk;
use crate::worktree;

const STALE_SECONDS: i64 = 3 * 86_400;
const SESSION_AGE: i64 = 30 * 86_400;
const MAX_SESSION_DEPTH: usize = 4;
const RM_FOREVER: &[&str] = &["/bin/rm", "-rf", "--"];
const CMD_PATH: &str = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    Caches,
    Packages,
    Developer,
    Agents,
    Installers,
    Logs,
    Temporary,
    Trash,
}

impl Kind {
    pub const ALL: [Kind; 8] = [
        Self::Caches,
        Self::Packages,
        Self::Developer,
        Self::Agents,
        Self::Installers,
        Self::Logs,
        Self::Temporary,
        Self::Trash,
    ];

    pub fn id(self) -> &'static str {
        match self {
            Self::Caches => "caches",
            Self::Packages => "packages",
            Self::Developer => "developer",
            Self::Agents => "agents",
            Self::Installers => "installers",
            Self::Logs => "logs",
            Self::Temporary => "temporary",
            Self::Trash => "trash",
        }
    }

    pub fn icon(self) -> &'static str {
        match self {
            Self::Caches => "archivebox",
            Self::Packages => "shippingbox",
            Self::Developer => "hammer",
            Self::Agents => "bubble.left.and.bubble.right",
            Self::Installers => "arrow.down.circle",
            Self::Logs => "doc.text",
            Self::Temporary => "clock",
            Self::Trash => "trash",
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Filter {
    Any,
    NotApple,
    Installer,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SourceKind {
    Children,
    Worktrees,
    Temp,
    Sessions,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Source {
    pub dir: &'static str,
    pub filter: Filter,
    pub kind: SourceKind,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Spec {
    pub kind: Kind,
    pub title: &'static str,
    pub desc: &'static str,
    pub note: &'static str,
    pub doing: &'static str,
    pub color: u32,
    pub sources: &'static [Source],
    pub forever: bool,
    pub selected: bool,
}

pub const SPECS: [Spec; 8] = [
    Spec {
        kind: Kind::Caches,
        title: "Caches",
        desc: "Apps make them again as they need them",
        note: "Open apps may rebuild some of them right away.",
        doing: "Measuring caches…",
        color: 0x0a84ff,
        sources: &[Source {
            dir: "Library/Caches",
            filter: Filter::NotApple,
            kind: SourceKind::Children,
        }],
        forever: false,
        selected: true,
    },
    Spec {
        kind: Kind::Packages,
        title: "Package Caches",
        desc: "Downloads package managers fetch again as they install",
        note: "The next install downloads these packages again.",
        doing: "Measuring package caches…",
        color: 0xff6b00,
        sources: &[
            Source {
                dir: ".npm/_cacache",
                filter: Filter::Any,
                kind: SourceKind::Children,
            },
            Source {
                dir: ".bun/install/cache",
                filter: Filter::Any,
                kind: SourceKind::Children,
            },
            Source {
                dir: ".cache/uv",
                filter: Filter::Any,
                kind: SourceKind::Children,
            },
            Source {
                dir: ".cache/zig",
                filter: Filter::Any,
                kind: SourceKind::Children,
            },
            Source {
                dir: ".cargo/registry/cache",
                filter: Filter::Any,
                kind: SourceKind::Children,
            },
            Source {
                dir: ".gradle/caches",
                filter: Filter::Any,
                kind: SourceKind::Children,
            },
        ],
        forever: false,
        selected: false,
    },
    Spec {
        kind: Kind::Developer,
        title: "Developer",
        desc: "Xcode's builds, and git worktrees with nothing to commit",
        note: "Xcode builds from scratch the next time. Git removes the worktrees; their branches and commits stay.",
        doing: "Measuring git worktrees…",
        color: 0xff375f,
        sources: &[
            Source {
                dir: "Library/Developer/Xcode/DerivedData",
                filter: Filter::Any,
                kind: SourceKind::Children,
            },
            Source {
                dir: "Library/Developer/Xcode/iOS DeviceSupport",
                filter: Filter::Any,
                kind: SourceKind::Children,
            },
            Source {
                dir: "Library/Developer/Xcode/macOS DeviceSupport",
                filter: Filter::Any,
                kind: SourceKind::Children,
            },
            Source {
                dir: "Library/Developer/Xcode/UserData/Previews",
                filter: Filter::Any,
                kind: SourceKind::Children,
            },
            Source {
                dir: "Library/Developer/CoreSimulator/Caches",
                filter: Filter::Any,
                kind: SourceKind::Children,
            },
            Source {
                dir: "",
                filter: Filter::Any,
                kind: SourceKind::Worktrees,
            },
        ],
        forever: false,
        selected: false,
    },
    Spec {
        kind: Kind::Agents,
        title: "Agent Sessions",
        desc: "Claude Code's and Codex's sessions over a month old",
        note: "You can't resume these conversations after they go.",
        doing: "Looking through agent sessions…",
        color: 0x5ac8fa,
        sources: &[
            Source {
                dir: ".claude/projects",
                filter: Filter::Any,
                kind: SourceKind::Sessions,
            },
            Source {
                dir: ".codex/sessions",
                filter: Filter::Any,
                kind: SourceKind::Sessions,
            },
            Source {
                dir: ".codex/archived_sessions",
                filter: Filter::Any,
                kind: SourceKind::Sessions,
            },
        ],
        forever: false,
        selected: false,
    },
    Spec {
        kind: Kind::Installers,
        title: "Installers",
        desc: "Disk images and packages left in Downloads",
        note: "Download them again to install the apps again.",
        doing: "Looking for installers in Downloads…",
        color: 0xa2845e,
        sources: &[Source {
            dir: "Downloads",
            filter: Filter::Installer,
            kind: SourceKind::Children,
        }],
        forever: false,
        selected: false,
    },
    Spec {
        kind: Kind::Logs,
        title: "Logs",
        desc: "Apps' logs and crash reports",
        note: "Crash reports you have not sent go too.",
        doing: "Measuring logs…",
        color: 0xff9f0a,
        sources: &[Source {
            dir: "Library/Logs",
            filter: Filter::Any,
            kind: SourceKind::Children,
        }],
        forever: false,
        selected: true,
    },
    Spec {
        kind: Kind::Temporary,
        title: "Temporary Files",
        desc: "Left by apps, unchanged for three days",
        note: "Only files nothing changed for three days.",
        doing: "Measuring temporary files…",
        color: 0x30b0c7,
        sources: &[Source {
            dir: "",
            filter: Filter::NotApple,
            kind: SourceKind::Temp,
        }],
        forever: false,
        selected: true,
    },
    Spec {
        kind: Kind::Trash,
        title: "Trash",
        desc: "Deleted for good",
        note: "What is in the Trash is deleted for good.",
        doing: "Measuring the Trash…",
        color: 0x8e8e93,
        sources: &[Source {
            dir: ".Trash",
            filter: Filter::Any,
            kind: SourceKind::Children,
        }],
        forever: true,
        selected: false,
    },
];

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Item {
    pub path: PathBuf,
    pub repo: Option<PathBuf>,
    pub size: walk::Size,
}

#[derive(Clone, Debug, Default)]
pub struct Gathered {
    pub items: Vec<Item>,
    pub denied: bool,
}

pub struct Category {
    pub spec: &'static Spec,
    pub found: Gathered,
    pub selected: bool,
    pub measured: bool,
}

impl Category {
    pub fn items(&self) -> &[Item] {
        &self.found.items
    }

    pub fn bytes(&self) -> u64 {
        self.found.items.iter().map(|it| it.size.bytes).sum()
    }

    pub fn files(&self) -> u64 {
        self.found.items.iter().map(|it| it.size.files).sum()
    }

    pub fn newest(&self) -> i64 {
        self.found
            .items
            .iter()
            .map(|it| it.size.newest)
            .max()
            .unwrap_or(0)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Idle,
    Scanning,
    Cleaning,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Result {
    pub moved: u64,
    pub deleted: u64,
    pub failed: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum How {
    Trash,
    Forever,
    Worktree,
}

#[derive(Clone, Debug)]
pub struct Action {
    pub path: PathBuf,
    pub repo: Option<PathBuf>,
    pub how: How,
    pub kind: Kind,
    pub bytes: u64,
}

pub fn keep(filter: Filter, name: &str) -> bool {
    if name == "." || name == ".." {
        return false;
    }
    match filter {
        Filter::Any => true,
        Filter::NotApple => !name.starts_with("com.apple."),
        Filter::Installer => name.ends_with(".dmg") || name.ends_with(".pkg"),
    }
}

/// Splits `cells` dots across `bytes` proportionally, reserving at least one dot for non-empty slices.
pub fn allocate(dots: &mut [usize], bytes: &[u64], all: u64, cells: usize) {
    if bytes.is_empty() || dots.len() < bytes.len() {
        return;
    }
    let mut given: usize = 0;
    let last = bytes.len() - 1;
    let denom = u128::from(all.max(1));
    for (i, &n) in bytes[..last].iter().enumerate() {
        let share = if n == 0 {
            0
        } else {
            let scaled = (u128::from(n) * (cells as u128) / denom).min(cells as u128) as usize;
            scaled.max(1)
        };
        let clamped = share.min(cells.saturating_sub(given));
        dots[i] = clamped;
        given += clamped;
    }
    dots[last] = cells.saturating_sub(given);
}

pub fn now_secs() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| i64::try_from(d.as_secs()).unwrap_or(i64::MAX))
}

#[derive(Default)]
pub struct Progress {
    pub stop: AtomicBool,
    pub measured: AtomicU64,
    pub listed: AtomicU64,
}

#[derive(Clone, Debug)]
pub struct Env {
    pub home: PathBuf,
    pub tmpdir: PathBuf,
    pub now: i64,
}

pub fn measure_category(
    env: &Env,
    spec: &Spec,
    progress: &Progress,
    old_cache: &walk::Cache,
    new_cache: &mut walk::Cache,
) -> Gathered {
    measure_category_with_stop(
        env,
        spec,
        &progress.stop,
        &progress.measured,
        &progress.listed,
        old_cache,
        new_cache,
    )
}

fn measure_category_with_stop(
    env: &Env,
    spec: &Spec,
    stop: &AtomicBool,
    measured: &AtomicU64,
    listed: &AtomicU64,
    old_cache: &walk::Cache,
    new_cache: &mut walk::Cache,
) -> Gathered {
    let mut g = Gathered::default();
    for &src in spec.sources {
        list_source(env, &mut g, src);
    }
    let age = match spec.kind {
        Kind::Temporary => Some(STALE_SECONDS),
        Kind::Agents => Some(SESSION_AGE),
        _ => None,
    };
    let paths: Vec<PathBuf> = g.items.iter().map(|it| it.path.clone()).collect();
    let cached = if age.is_none() { paths.len() } else { 0 };
    let prev: Vec<Option<&walk::Tree>> = paths[..cached].iter().map(|p| old_cache.get(p)).collect();
    let mut trees: Vec<Option<walk::Tree>> = (0..cached).map(|_| None).collect();
    let mut out = vec![walk::Size::default(); paths.len()];
    let mut pool = walk::Pool {
        paths: &paths,
        out: &mut out,
        cancel: stop,
        measured: Some(measured),
        listed: Some(listed),
        prev: &prev,
        trees: (cached > 0).then_some(&mut trees[..]),
        limit: walk::MAX_NODES as u32,
    };
    pool.run();
    for (p, tree) in paths[..cached].iter().zip(trees) {
        if let Some(tree) = tree {
            new_cache.put(p, tree);
        }
    }
    for (it, size) in g.items.iter_mut().zip(out) {
        it.size = size;
    }
    if let Some(min_age) = age {
        let mut k = 0;
        while k < g.items.len() {
            if env.now.saturating_sub(g.items[k].size.newest) < min_age {
                let bytes = g.items[k].size.bytes;
                measured.fetch_sub(bytes, Ordering::Relaxed);
                g.items.swap_remove(k);
            } else {
                k += 1;
            }
        }
    }
    g.items.sort_by_key(|a| std::cmp::Reverse(a.size.bytes));
    g
}

fn trim_trailing_slashes(path: &Path) -> PathBuf {
    let bytes = path.as_os_str().as_bytes();
    let end = bytes
        .iter()
        .rposition(|&b| b != b'/')
        .map_or(usize::from(!bytes.is_empty()), |i| i + 1);
    PathBuf::from(OsStr::from_bytes(&bytes[..end]))
}

fn list_source(env: &Env, g: &mut Gathered, src: Source) {
    if src.kind == SourceKind::Worktrees {
        for f in worktree::find(&env.home) {
            g.items.push(Item {
                path: f.path,
                repo: Some(f.repo),
                size: walk::Size::default(),
            });
        }
        return;
    }
    if src.kind == SourceKind::Sessions {
        let root = env.home.join(src.dir);
        if fs::metadata(&root).is_err() {
            return;
        }
        list_sessions(g, &root, 0);
        return;
    }
    if src.kind == SourceKind::Temp && env.tmpdir.as_os_str().is_empty() {
        return;
    }
    let dir = if src.kind == SourceKind::Temp {
        trim_trailing_slashes(&env.tmpdir)
    } else {
        env.home.join(src.dir)
    };
    let entries = match fs::read_dir(&dir) {
        Ok(it) => it,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return,
        Err(_) => {
            g.denied = true;
            return;
        }
    };
    for ent in entries.flatten() {
        let name = ent.file_name();
        let name = name.to_string_lossy();
        if !keep(src.filter, &name) {
            continue;
        }
        g.items.push(Item {
            path: ent.path(),
            repo: None,
            size: walk::Size::default(),
        });
    }
}

fn list_sessions(g: &mut Gathered, dir: &Path, depth: usize) {
    let entries = match fs::read_dir(dir) {
        Ok(it) => it,
        Err(_) => {
            g.denied = true;
            return;
        }
    };
    for ent in entries.flatten() {
        let name = ent.file_name();
        let name = name.to_string_lossy();
        if !keep(Filter::Any, &name) {
            continue;
        }
        let Ok(file_type) = ent.file_type() else {
            continue;
        };
        if file_type.is_dir() && depth < MAX_SESSION_DEPTH {
            list_sessions(g, &ent.path(), depth + 1);
        } else if file_type.is_file() && name.ends_with(".jsonl") {
            g.items.push(Item {
                path: ent.path(),
                repo: None,
                size: walk::Size::default(),
            });
        }
    }
}

/// Rechecks each target immediately before acting so newly modified files and dirty worktrees are never removed.
pub fn recheck_and_perform(
    actions: &[Action],
    now: i64,
    trash_fn: &dyn Fn(&Path) -> bool,
) -> Result {
    let mut r = Result::default();
    let mut forever_paths: Vec<&Path> = Vec::new();
    let mut forever_bytes: u64 = 0;

    for action in actions {
        if fs::symlink_metadata(&action.path).is_err() {
            continue;
        }
        if action.kind == Kind::Temporary {
            let sz = walk::measure(&action.path);
            if now.saturating_sub(sz.newest) < STALE_SECONDS {
                continue;
            }
        } else if action.kind == Kind::Agents {
            let sz = walk::measure(&action.path);
            if now.saturating_sub(sz.newest) < SESSION_AGE {
                continue;
            }
        }
        match action.how {
            How::Trash => {
                if trash_fn(&action.path) {
                    r.moved += action.bytes;
                } else {
                    r.failed += 1;
                }
            }
            How::Worktree => {
                if !worktree::is_clean(&action.path) {
                    r.failed += 1;
                    continue;
                }
                let Some(repo) = action.repo.as_deref() else {
                    r.failed += 1;
                    continue;
                };
                if worktree::remove(repo, &action.path) {
                    r.deleted += action.bytes;
                } else {
                    r.failed += 1;
                }
            }
            How::Forever => {
                forever_paths.push(&action.path);
                forever_bytes += action.bytes;
            }
        }
    }

    if !forever_paths.is_empty() {
        let ok = Command::new(RM_FOREVER[0])
            .args(&RM_FOREVER[1..])
            .args(&forever_paths)
            .env("LC_ALL", "C")
            .env("PATH", CMD_PATH)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .is_ok_and(|s| s.success());
        if ok {
            r.deleted += forever_bytes;
        } else {
            r.failed += 1;
        }
    }

    r
}

pub struct ScanUpdate {
    pub index: usize,
    pub gathered: Gathered,
    pub listed: u64,
    pub measured: u64,
}

pub struct Cleaner {
    pub home: PathBuf,
    pub tmpdir: PathBuf,
    pub cats: Vec<Category>,
    pub phase: Phase,
    pub scanned: bool,
    pub scanned_at: i64,
    pub scan_ms: u64,
    pub listed: u64,
    pub applied: usize,
    pub cancelled: bool,
    pub last: Option<Result>,
    pub cache: walk::Cache,
    stop: Arc<AtomicBool>,
    live_measured: u64,
}

impl Cleaner {
    pub fn new(home: impl Into<PathBuf>, tmpdir: impl Into<PathBuf>) -> Self {
        let cats = SPECS
            .iter()
            .map(|spec| Category {
                spec,
                found: Gathered::default(),
                selected: spec.selected,
                measured: false,
            })
            .collect();
        Self {
            home: home.into(),
            tmpdir: tmpdir.into(),
            cats,
            phase: Phase::Idle,
            scanned: false,
            scanned_at: 0,
            scan_ms: 0,
            listed: 0,
            applied: 0,
            cancelled: false,
            last: None,
            cache: walk::Cache::default(),
            stop: Arc::new(AtomicBool::new(false)),
            live_measured: 0,
        }
    }

    pub fn total(&self) -> u64 {
        self.cats.iter().map(Category::bytes).sum()
    }

    pub fn selected_bytes(&self) -> u64 {
        self.cats
            .iter()
            .filter(|c| c.selected)
            .map(Category::bytes)
            .sum()
    }

    pub fn selected_items(&self) -> usize {
        self.cats
            .iter()
            .filter(|c| c.selected)
            .map(|c| c.items().len())
            .sum()
    }

    pub fn selected_forever(&self) -> bool {
        self.cats.iter().any(|c| {
            c.selected
                && !c.items().is_empty()
                && (c.spec.forever || c.items().iter().any(|it| it.repo.is_some()))
        })
    }

    pub fn step(&self) -> Option<&'static Spec> {
        if self.phase != Phase::Scanning {
            return None;
        }
        Some(&SPECS[self.applied.min(SPECS.len() - 1)])
    }

    pub fn found(&self) -> u64 {
        if self.phase == Phase::Scanning {
            self.live_measured.max(self.total())
        } else {
            self.total()
        }
    }

    pub fn take_cache(&mut self) -> walk::Cache {
        std::mem::take(&mut self.cache)
    }

    pub fn prepare_scan(&mut self) -> (Env, Arc<AtomicBool>, walk::Cache) {
        for cat in &mut self.cats {
            cat.found = Gathered::default();
            cat.measured = false;
        }
        self.applied = 0;
        self.cancelled = false;
        self.scanned = false;
        self.live_measured = 0;
        self.phase = Phase::Scanning;
        self.stop = Arc::new(AtomicBool::new(false));
        let env = Env {
            home: self.home.clone(),
            tmpdir: self.tmpdir.clone(),
            now: now_secs(),
        };
        let old_cache = self.take_cache();
        (env, Arc::clone(&self.stop), old_cache)
    }

    pub fn apply_category(&mut self, index: usize, gathered: Gathered) {
        if let Some(cat) = self.cats.get_mut(index) {
            cat.found = gathered;
            cat.measured = true;
            self.applied = self.applied.max(index + 1);
            self.live_measured = self.live_measured.max(self.total());
        }
    }

    pub fn finish_scan(
        &mut self,
        cache: walk::Cache,
        listed: u64,
        scan_ms: u64,
        scanned_at: i64,
        cancelled: bool,
    ) {
        self.phase = Phase::Idle;
        self.scan_ms = scan_ms;
        self.listed = listed;
        if cancelled {
            self.cancelled = true;
        }
        self.cache = cache;
        if !self.cancelled && self.applied == SPECS.len() {
            self.scanned = true;
            self.scanned_at = scanned_at;
        }
    }

    pub fn cancel(&mut self) {
        if self.phase != Phase::Scanning {
            return;
        }
        self.stop.store(true, Ordering::Relaxed);
        self.cancelled = true;
    }

    pub fn collect_actions(&self) -> Vec<Action> {
        let mut actions = Vec::new();
        for cat in &self.cats {
            if !cat.selected {
                continue;
            }
            for it in cat.items() {
                let how = if it.repo.is_some() {
                    How::Worktree
                } else if cat.spec.forever {
                    How::Forever
                } else {
                    How::Trash
                };
                actions.push(Action {
                    path: it.path.clone(),
                    repo: it.repo.clone(),
                    how,
                    kind: cat.spec.kind,
                    bytes: it.size.bytes,
                });
            }
        }
        actions
    }

    pub fn run_scan_worker(
        env: Env,
        old_cache: walk::Cache,
        stop: Arc<AtomicBool>,
        on_step: impl Fn(usize, Gathered, u64) + Send + 'static,
    ) -> (walk::Cache, u64, bool) {
        let measured = AtomicU64::new(0);
        let listed = AtomicU64::new(0);
        let mut new_cache = walk::Cache::default();
        for (i, spec) in SPECS.iter().enumerate() {
            if stop.load(Ordering::Relaxed) {
                return (old_cache, listed.load(Ordering::Relaxed), true);
            }
            let gathered = measure_category_with_stop(
                &env,
                spec,
                &stop,
                &measured,
                &listed,
                &old_cache,
                &mut new_cache,
            );
            if stop.load(Ordering::Relaxed) {
                return (old_cache, listed.load(Ordering::Relaxed), true);
            }
            on_step(i, gathered, listed.load(Ordering::Relaxed));
        }
        (new_cache, listed.load(Ordering::Relaxed), false)
    }

    pub fn scan_sync(&mut self) {
        let started = Instant::now();
        let (env, stop, old_cache) = self.prepare_scan();
        let scanned_at = env.now;
        let measured = AtomicU64::new(0);
        let listed = AtomicU64::new(0);
        let mut new_cache = walk::Cache::default();
        for (i, spec) in SPECS.iter().enumerate() {
            if stop.load(Ordering::Relaxed) {
                break;
            }
            let gathered = measure_category_with_stop(
                &env,
                spec,
                &stop,
                &measured,
                &listed,
                &old_cache,
                &mut new_cache,
            );
            if stop.load(Ordering::Relaxed) {
                break;
            }
            self.apply_category(i, gathered);
        }
        let cancelled = stop.load(Ordering::Relaxed);
        let cache = if cancelled { old_cache } else { new_cache };
        let ms = u64::try_from(started.elapsed().as_millis()).unwrap_or(u64::MAX);
        self.finish_scan(
            cache,
            listed.load(Ordering::Relaxed),
            ms,
            scanned_at,
            cancelled,
        );
    }

    pub fn clean_sync(&mut self, trash_fn: &dyn Fn(&Path) -> bool) -> Result {
        self.phase = Phase::Cleaning;
        let actions = self.collect_actions();
        let res = recheck_and_perform(&actions, now_secs(), trash_fn);
        self.last = Some(res);
        self.scan_sync();
        res
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keep_filters() {
        assert!(!keep(Filter::Any, "."));
        assert!(!keep(Filter::Any, ".."));
        assert!(keep(Filter::Any, "foo"));

        assert!(keep(Filter::NotApple, "com.example.app"));
        assert!(!keep(Filter::NotApple, "com.apple.Safari"));
        assert!(!keep(Filter::NotApple, "."));

        assert!(keep(Filter::Installer, "App.dmg"));
        assert!(keep(Filter::Installer, "Tool.pkg"));
        assert!(!keep(Filter::Installer, "App.zip"));
        assert!(!keep(Filter::Installer, "notes.txt"));
    }

    #[test]
    fn allocate_proportional_and_remainder() {
        let mut dots = [0usize; 4];
        allocate(&mut dots, &[0, 1, 50, 49], 100, 100);
        assert_eq!(dots, [0, 1, 50, 49]);
        assert_eq!(dots.iter().sum::<usize>(), 100);

        let mut tiny = [0usize; 3];
        allocate(&mut tiny, &[1, 1, 10_000], 10_002, 10);
        assert_eq!(tiny, [1, 1, 8]);

        let mut overflow = [0usize; 3];
        allocate(&mut overflow, &[80, 50, 10], 100, 100);
        assert_eq!(overflow, [80, 20, 0]);
    }
}
