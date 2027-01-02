pub mod format;
pub mod groups;
pub mod procs;
pub mod sample;

use std::collections::HashSet;
use std::io::Write;
use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use nsh_core::element::NodeRef;
use nsh_core::prelude::*;
use objc2::{MainThreadMarker, msg_send};
use objc2_quartz_core::CATransaction;

use crate::format::{bytes, duration};
use crate::groups::{Options, Show, Sort, Table};
use crate::sample::{Proc, Sampler};

const GIGABYTE: u64 = 1_000_000_000;
const FIXTURE_UID: u32 = 501;
const FIXTURE_WORKERS: i32 = 200;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, PropEnum)]
pub enum ShowKey {
    All,
    Apps,
    #[default]
    Mine,
    System,
}

impl From<ShowKey> for Show {
    fn from(key: ShowKey) -> Self {
        match key {
            ShowKey::All => Show::All,
            ShowKey::Apps => Show::Apps,
            ShowKey::Mine => Show::Mine,
            ShowKey::System => Show::System,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, PropEnum)]
pub enum SortKey {
    Name,
    Cpu,
    #[default]
    Memory,
    Threads,
    Disk,
    Time,
    Pid,
    User,
}

impl From<SortKey> for Sort {
    fn from(key: SortKey) -> Self {
        match key {
            SortKey::Name => Sort::Name,
            SortKey::Cpu => Sort::Cpu,
            SortKey::Memory => Sort::Memory,
            SortKey::Threads => Sort::Threads,
            SortKey::Disk => Sort::Disk,
            SortKey::Time => Sort::Time,
            SortKey::Pid => Sort::Pid,
            SortKey::User => Sort::User,
        }
    }
}

#[derive(Debug, Clone, Default, PartialEq, JsObject)]
pub struct View {
    pub show: ShowKey,
    pub sort: SortKey,
    pub reversed: bool,
    pub query: String,
    pub expanded: Vec<String>,
}

#[derive(Debug, Clone, Default, PartialEq, JsObject)]
pub struct Row {
    pub id: String,
    pub name: String,
    pub member: bool,
    pub expandable: bool,
    pub expanded: bool,
    pub count: u32,
    pub mine: bool,
    pub heavy: bool,
    pub cpu: String,
    pub memory: String,
    pub threads: String,
    pub disk: String,
    pub time: String,
    pub pid: String,
    pub user: String,
}

#[derive(Debug, Clone, Default, PartialEq, JsObject)]
pub struct Listing {
    pub rows: Vec<Row>,
    pub shown: u32,
    pub groups: u32,
    pub total: u32,
}

struct Values<'a> {
    known: bool,
    cpu: f32,
    memory: u64,
    threads: u32,
    disk: f32,
    time_ns: u64,
    pid: i32,
    user: &'a str,
}

fn row(values: Values<'_>, base: Row) -> Row {
    let read = |text: String| {
        if values.known { text } else { "–".to_owned() }
    };
    let disk = if values.disk >= 1.0 {
        format!("{}/s", bytes(values.disk as u64))
    } else {
        "0".to_owned()
    };
    Row {
        heavy: values.known && values.memory > GIGABYTE,
        cpu: read(format!("{:.1}", values.cpu)),
        memory: read(bytes(values.memory)),
        threads: read(values.threads.to_string()),
        disk: read(disk),
        time: read(duration(values.time_ns)),
        pid: values.pid.to_string(),
        user: values.user.to_owned(),
        ..base
    }
}

pub fn listing(procs: &[Proc], uid: u32, view: &View) -> Listing {
    let expanded: HashSet<String> = view.expanded.iter().cloned().collect();
    let options = Options {
        show: view.show.into(),
        sort: view.sort.into(),
        reversed: view.reversed,
        query: view.query.trim().to_owned(),
        uid,
    };
    let table = Table::build(procs, &options, &expanded);
    let rows = table
        .rows
        .iter()
        .filter_map(|entry| match *entry {
            groups::Row::Group(at) => {
                let g = table.groups.get(at)?;
                Some(row(
                    Values {
                        known: g.known,
                        cpu: g.cpu,
                        memory: g.memory,
                        threads: g.threads,
                        disk: g.disk,
                        time_ns: g.time_ns,
                        pid: g.pid,
                        user: &g.user,
                    },
                    Row {
                        id: g.id.clone(),
                        name: g.name.clone(),
                        expandable: g.members.len() > 1,
                        expanded: expanded.contains(&g.id),
                        count: g.members.len() as u32,
                        mine: g.mine,
                        ..Row::default()
                    },
                ))
            }
            groups::Row::Member { proc, .. } => {
                let p = procs.get(proc)?;
                Some(row(
                    Values {
                        known: p.known,
                        cpu: p.cpu,
                        memory: p.memory,
                        threads: p.threads,
                        disk: p.disk_rate,
                        time_ns: p.cpu_time_ns,
                        pid: p.pid,
                        user: &p.user,
                    },
                    Row {
                        id: format!("p:{}", p.pid),
                        name: p.name.clone(),
                        member: true,
                        count: 1,
                        mine: p.uid == uid,
                        ..Row::default()
                    },
                ))
            }
        })
        .collect();
    Listing {
        rows,
        shown: table.shown as u32,
        groups: table.groups.len() as u32,
        total: procs.len() as u32,
    }
}

fn fixed(pid: i32, uid: u32, name: &str, app: &str, cpu: f32, memory: u64) -> Proc {
    Proc {
        pid,
        uid,
        name: name.to_owned(),
        bundle: if app.is_empty() {
            String::new()
        } else {
            format!("/Applications/{app}.app")
        },
        user: if uid == 0 { "root" } else { "fixture" }.to_owned(),
        known: true,
        cpu,
        memory,
        threads: 4,
        disk_rate: 0.0,
        cpu_time_ns: pid as u64 * 10_000_000,
    }
}

pub fn fixture_procs(samples: u32) -> Vec<Proc> {
    let grown = samples.saturating_sub(1) as f32 * 10.0;
    let mut procs = vec![
        fixed(
            101,
            FIXTURE_UID,
            "Atlas",
            "Atlas",
            12.5 + grown,
            900_000_000,
        ),
        fixed(102, FIXTURE_UID, "Atlas Helper", "Atlas", 40.0, 400_000_000),
        fixed(
            103,
            FIXTURE_UID,
            "Atlas Renderer",
            "Atlas",
            2.0,
            200_000_000,
        ),
        fixed(201, FIXTURE_UID, "Editor", "Editor", 5.0, 2_000_000_000),
        fixed(301, FIXTURE_UID, "zsh", "", 0.1, 5_000_000),
        fixed(1, 0, "launchd", "", 0.3, 20_000_000),
        fixed(88, 0, "mds", "", 70.0, 300_000_000),
    ];
    for n in 1..=FIXTURE_WORKERS {
        let memory = 1_000_000 + (FIXTURE_WORKERS - n) as u64 * 1_000;
        let name = format!("worker-{n:03}");
        procs.push(fixed(1000 + n, FIXTURE_UID, &name, "", 0.0, memory));
    }
    procs
}

#[class]
pub struct Dashboard {
    procs: Vec<Proc>,
    uid: u32,
    fixed: bool,
    samples: u32,
    sampler: Option<Sampler>,
}

#[class]
impl Dashboard {
    pub fn new() -> Self {
        Dashboard {
            procs: Vec::new(),
            uid: procs::own_uid(),
            fixed: false,
            samples: 0,
            sampler: None,
        }
    }

    pub fn fixture() -> Self {
        Dashboard {
            procs: fixture_procs(0),
            uid: FIXTURE_UID,
            fixed: true,
            samples: 0,
            sampler: None,
        }
    }

    pub async fn sample(this: Instance<Self>) -> Result<(), String> {
        let (fixed, sampler) = this.with_mut(|d| (d.fixed, d.sampler.take()));
        if fixed {
            this.with_mut(|d| {
                d.samples += 1;
                d.procs = fixture_procs(d.samples);
            });
            return Ok(());
        }
        let (sampler, read) = blocking(move || {
            let mut sampler = sampler.unwrap_or_default();
            let read = procs::read().map(|raws| sampler.next(raws, Instant::now()));
            (sampler, read)
        })
        .await
        .map_err(|error| error.to_string())?;
        this.with_mut(|d| {
            d.sampler = Some(sampler);
            read.map(|procs| d.procs = procs)
                .map_err(|error| error.to_string())
        })
    }

    pub fn list(&self, view: View) -> Listing {
        listing(&self.procs, self.uid, &view)
    }
}

impl Default for Dashboard {
    fn default() -> Self {
        Self::new()
    }
}

fn argument(name: &str) -> bool {
    std::env::args().any(|arg| arg == name)
}

#[module]
pub struct Launch;

#[module]
impl Launch {
    pub fn fixture() -> bool {
        argument("--fixture")
    }

    pub fn ready_wanted() -> bool {
        argument("--bench-ready")
    }

    pub fn bench() -> Result<Option<u32>, String> {
        let args: Vec<String> = std::env::args().collect();
        let Some(at) = args.iter().position(|arg| arg == "--bench") else {
            return Ok(None);
        };
        match args.get(at + 1).and_then(|count| count.parse::<u32>().ok()) {
            Some(count) if count > 0 => Ok(Some(count)),
            _ => Err("--bench needs a positive count".to_owned()),
        }
    }

    pub fn parity_strict() -> bool {
        std::env::var("PARITY_STRICT").is_ok_and(|value| value == "1")
    }
}

static STARTED: Mutex<Option<Instant>> = Mutex::new(None);

fn say(line: &str) {
    let mut out = std::io::stdout().lock();
    if writeln!(out, "{line}").and_then(|()| out.flush()).is_err() {
        std::process::exit(1);
    }
}

fn action_line(elapsed: Duration) -> String {
    format!("action_ms={:.3}", elapsed.as_secs_f64() * 1000.0)
}

fn press_view(node: NodeRef) -> Result<(), String> {
    let mtm = MainThreadMarker::new().ok_or("press needs the main thread")?;
    let view = nsh_platform_macos::native_view(mtm, node.0).ok_or("no native view to press")?;
    *STARTED.lock().map_err(|error| error.to_string())? = Some(Instant::now());
    let pressed: bool = unsafe { msg_send![&*view, accessibilityPerformPress] };
    if pressed {
        Ok(())
    } else {
        Err("the view did not take the press".to_owned())
    }
}

#[module]
pub struct Bench;

#[module]
impl Bench {
    pub fn begin() {
        say("frame=committed");
    }

    pub async fn ready() -> Result<(), String> {
        run_on_main_thread(CATransaction::flush)
            .await
            .map_err(|error| error.to_string())?;
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(|error| error.to_string())?;
        say(&format!("ready_at_ms={}", now.as_millis()));
        Ok(())
    }

    pub async fn press(node: NodeRef) -> Result<(), String> {
        run_on_main_thread(move || press_view(node))
            .await
            .map_err(|error| error.to_string())?
    }

    pub async fn mark() -> Result<(), String> {
        let elapsed = run_on_main_thread(|| {
            CATransaction::flush();
            STARTED
                .lock()
                .ok()
                .and_then(|mut started| started.take())
                .map(|started| started.elapsed())
        })
        .await
        .map_err(|error| error.to_string())?
        .ok_or("Bench.mark needs Bench.press first")?;
        say(&action_line(elapsed));
        Ok(())
    }

    pub fn finish() {
        std::process::exit(0);
    }

    pub fn fail(message: String) {
        eprintln!("bench failed: {message}");
        std::process::exit(1);
    }
}

#[native_module("nanokeep-native")]
fn native(registry: &mut Registry) {
    registry
        .class::<Dashboard>()
        .module::<Launch>()
        .module::<Bench>();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn action_line_has_three_decimals() {
        assert_eq!(
            action_line(Duration::from_micros(12_345)),
            "action_ms=12.345"
        );
    }

    #[test]
    fn listing_counts_and_expands_the_fixture() {
        let procs = fixture_procs(1);
        let mut view = View::default();
        let closed = listing(&procs, FIXTURE_UID, &view);
        assert_eq!((closed.shown, closed.groups, closed.total), (205, 203, 207));
        assert_eq!(closed.rows[0].name, "Editor");
        view.expanded = vec![closed.rows[1].id.clone()];
        let open = listing(&procs, FIXTURE_UID, &view);
        assert_eq!(open.rows.len(), closed.rows.len() + 3);
        assert_eq!(open.rows[2].name, "Atlas");
    }
}
