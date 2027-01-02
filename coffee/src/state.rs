use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use coffee::{Cx, Sender, WindowId};

use crate::apps::{self, AppInfo, AppSort};
use crate::cleaner::{self, Cleaner};
use crate::fda;
use crate::format;
use crate::groups::{Options, Row, Show, Sort, Table};
use crate::iokit;
use crate::machine::{self, Machine};
use crate::metrics::{self, Metrics, Range};
use crate::objc;
use crate::procs::{self, QuitError, Signal};
use crate::sample::{Proc, Sampler, System};
use crate::usage::{self, Ledger};
use crate::walk;

pub const SAMPLE_EVERY: Duration = Duration::from_secs(2);
pub const SECOND_SAMPLE_AFTER: Duration = Duration::from_millis(600);
pub const HIDDEN_EVERY: Duration = Duration::from_secs(10);
pub const QUIT_GRACE: f64 = 5.0;

const QUIT_POLL: Duration = Duration::from_millis(100);
const MAX_LEAVING: usize = 8;
const NO_SELECTION: &str = "the process";

type BenchReady = Box<dyn FnOnce(&mut Cx, WindowId) + 'static>;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Page {
    Overview,
    Processes,
    Cpu,
    Memory,
    Gpu,
    Disk,
    Network,
    Energy,
    Apps,
    Cleanup,
    About,
}

impl Page {
    pub const ALL: [Page; 11] = [
        Page::Overview,
        Page::Processes,
        Page::Cpu,
        Page::Memory,
        Page::Gpu,
        Page::Disk,
        Page::Network,
        Page::Energy,
        Page::Apps,
        Page::Cleanup,
        Page::About,
    ];

    pub fn id(self) -> &'static str {
        match self {
            Page::Overview => "overview",
            Page::Processes => "processes",
            Page::Cpu => "cpu",
            Page::Memory => "memory",
            Page::Gpu => "gpu",
            Page::Disk => "disk",
            Page::Network => "network",
            Page::Energy => "energy",
            Page::Apps => "apps",
            Page::Cleanup => "cleanup",
            Page::About => "about",
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            Page::Overview => "Overview",
            Page::Processes => "Processes",
            Page::Cpu => "CPU",
            Page::Memory => "Memory",
            Page::Gpu => "GPU",
            Page::Disk => "Disk",
            Page::Network => "Network",
            Page::Energy => "Energy",
            Page::Apps => "Apps",
            Page::Cleanup => "Cleanup",
            Page::About => "About This Mac",
        }
    }

    pub fn icon(self) -> &'static str {
        match self {
            Page::Overview => "square.grid.2x2",
            Page::Processes => "list.bullet",
            Page::Cpu => "cpu",
            Page::Memory => "memorychip",
            Page::Gpu => "cube",
            Page::Disk => "internaldrive",
            Page::Network => "network",
            Page::Energy => "bolt.fill",
            Page::Apps => "square.grid.3x3.fill",
            Page::Cleanup => "sparkles",
            Page::About => "laptopcomputer",
        }
    }

    pub fn tint(self) -> u32 {
        match self {
            Page::Overview => 0x636366,
            Page::Processes => 0x8e8e93,
            Page::Cpu => 0x0a84ff,
            Page::Memory => 0x34c759,
            Page::Gpu => 0xff2d55,
            Page::Disk => 0xff9500,
            Page::Network => 0x30b0c7,
            Page::Energy => 0xe5a00d,
            Page::Apps => 0x8e8e93,
            Page::Cleanup => 0xff9f0a,
            Page::About => 0x8e8e93,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Selection {
    pub group: String,
    pub pid: Option<i32>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ToastKind {
    Success,
    Warning,
    Danger,
}

#[derive(Clone, Debug)]
pub struct Toast {
    pub id: u64,
    pub kind: ToastKind,
    pub title: String,
    pub message: String,
}

#[derive(Clone, Debug)]
pub struct Leaving {
    pub pid: i32,
    pub start: u64,
    pub force: bool,
    pub selection: Selection,
    pub since: Option<f64>,
    pub name: String,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Dialog {
    Quit,
    Uninstall,
    Clean,
}

enum AppsMsg {
    Listed(Vec<AppInfo>),
    Measured(Vec<(PathBuf, walk::Size)>),
}

enum CleanMsg {
    Step {
        index: usize,
        gathered: cleaner::Gathered,
        listed: u64,
    },
    Done {
        cache: walk::Cache,
        listed: u64,
        scan_ms: u64,
        scanned_at: i64,
        cancelled: bool,
    },
    Cleaned(cleaner::Result),
}

pub type AccessFn = Box<dyn FnMut(&mut State)>;

pub struct State {
    pub page: Page,
    pub range: Range,
    pub live: bool,
    pub hidden: bool,
    pub procs: Vec<Proc>,
    pub table: Table,
    pub everyone: Table,
    pub show: Show,
    pub sort: Sort,
    pub reversed: bool,
    pub query: String,
    pub expanded: HashSet<String>,
    pub selected: Option<Selection>,
    pub uid: u32,
    pub samples: u64,
    pub sampler: Sampler,
    pub system: System,
    pub metrics: Metrics,
    pub machine: Machine,
    pub usage: Ledger,
    pub awake: Vec<iokit::Assertion>,
    pub interfaces: Vec<(String, String)>,
    pub show_serial: bool,
    pub confirm_quit: bool,
    pub force: bool,
    pub confirm_clean: bool,
    pub confirm_uninstall: bool,
    pub expanded_cats: [bool; 8],
    pub apps: Vec<AppInfo>,
    pub apps_loaded: bool,
    pub apps_measuring: bool,
    pub app_dirs: Vec<PathBuf>,
    pub app_query: String,
    pub app_sort: AppSort,
    pub app_reversed: bool,
    pub app_rows: Vec<usize>,
    pub app_selected: Option<usize>,
    pub cleaner: Cleaner,
    pub toasts: Vec<Toast>,
    pub home: PathBuf,
    pub tmpdir: PathBuf,
    pub fda_guide: Option<fda::Guide>,
    pub leaving: Vec<Leaving>,
    pub last_sample_t: Option<f64>,
    pub now_fn: fn() -> i64,
    pub send_kill: fn(i32, i32) -> i32,
    pub terminate_app: fn(i32, &str) -> bool,
    pub alive_fn: fn(i32, u64) -> bool,
    pub trash_fn: fn(&Path) -> bool,
    pub access_fn: Option<AccessFn>,
    live_mode: bool,
    bench_mode: bool,
    bench_on_ready: Option<BenchReady>,
    window: Option<WindowId>,
    sampling: bool,
    next_toast_id: u64,
    next_tick: Option<Arc<AtomicBool>>,
    apps_cancel: Arc<AtomicBool>,
    apps_gen: u64,
    apps_tx: Option<Sender<(u64, AppsMsg)>>,
    clean_tx: Option<Sender<CleanMsg>>,
    access_tx: Option<Sender<()>>,
    epoch: Instant,
}

impl Drop for State {
    fn drop(&mut self) {
        self.cancel_tick();
        self.apps_cancel.store(true, Ordering::Relaxed);
        self.cleaner.cancel();
    }
}

impl State {
    pub fn live() -> State {
        let home = std::env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("/"));
        let tmpdir = std::env::var_os("TMPDIR")
            .map(PathBuf::from)
            .unwrap_or_default();
        let app_dirs = apps::default_app_dirs(&home);
        let sampler = Sampler::init(home.to_string_lossy().into_owned());
        let uid = sampler.uid;
        let system = sampler.system;
        let mut machine = Machine::default();
        machine.read();
        let mut usage = Ledger::new(&home);
        usage.load();
        let cleaner = Cleaner::new(&home, &tmpdir);
        let metrics = Metrics::init();
        let interfaces = metrics::list_ipv4_interfaces();
        let mut state = State {
            page: Page::Overview,
            range: Range::H1,
            live: true,
            hidden: false,
            procs: Vec::new(),
            table: Table::default(),
            everyone: Table::default(),
            show: Show::Mine,
            sort: Sort::Memory,
            reversed: false,
            query: String::new(),
            expanded: HashSet::new(),
            selected: None,
            uid,
            samples: 0,
            sampler,
            system,
            metrics,
            machine,
            usage,
            awake: Vec::new(),
            interfaces,
            show_serial: false,
            confirm_quit: false,
            force: false,
            confirm_clean: false,
            confirm_uninstall: false,
            expanded_cats: [false; 8],
            apps: Vec::new(),
            apps_loaded: false,
            apps_measuring: false,
            app_dirs,
            app_query: String::new(),
            app_sort: AppSort::Name,
            app_reversed: false,
            app_rows: Vec::new(),
            app_selected: None,
            cleaner,
            toasts: Vec::new(),
            home,
            tmpdir,
            fda_guide: None,
            leaving: Vec::new(),
            last_sample_t: None,
            now_fn: cleaner::now_secs,
            send_kill: procs::send_kill,
            terminate_app: objc::terminate_app,
            alive_fn: procs::alive,
            trash_fn: objc::trash_path,
            access_fn: None,
            live_mode: true,
            bench_mode: false,
            bench_on_ready: None,
            window: None,
            sampling: false,
            next_toast_id: 1,
            next_tick: None,
            apps_cancel: Arc::new(AtomicBool::new(false)),
            apps_gen: 0,
            apps_tx: None,
            clean_tx: None,
            access_tx: None,
            epoch: Instant::now(),
        };
        state.rebuild_everyone();
        state.rebuild();
        state
    }

    pub fn live_bench(on_ready: impl FnOnce(&mut Cx, WindowId) + 'static) -> State {
        let mut state = State::live();
        state.page = Page::Processes;
        state.show = Show::All;
        state.bench_mode = true;
        state.bench_on_ready = Some(Box::new(on_ready));
        state
    }

    pub fn held(procs: Vec<Proc>, uid: u32) -> State {
        let home = PathBuf::from("/");
        let tmpdir = PathBuf::new();
        let sampler = Sampler {
            uid,
            self_pid: procs::own_pid(),
            home: "/".to_owned(),
            ..Sampler::default()
        };
        let mut state = State {
            page: Page::Processes,
            range: Range::H1,
            live: false,
            hidden: false,
            procs,
            table: Table::default(),
            everyone: Table::default(),
            show: Show::Mine,
            sort: Sort::Memory,
            reversed: false,
            query: String::new(),
            expanded: HashSet::new(),
            selected: None,
            uid,
            samples: 0,
            sampler,
            system: System::default(),
            metrics: Metrics::init(),
            machine: Machine::default(),
            usage: Ledger::new(&home),
            awake: Vec::new(),
            interfaces: Vec::new(),
            show_serial: false,
            confirm_quit: false,
            force: false,
            confirm_clean: false,
            confirm_uninstall: false,
            expanded_cats: [false; 8],
            apps: Vec::new(),
            apps_loaded: false,
            apps_measuring: false,
            app_dirs: Vec::new(),
            app_query: String::new(),
            app_sort: AppSort::Name,
            app_reversed: false,
            app_rows: Vec::new(),
            app_selected: None,
            cleaner: Cleaner::new(&home, &tmpdir),
            toasts: Vec::new(),
            home,
            tmpdir,
            fda_guide: None,
            leaving: Vec::new(),
            last_sample_t: None,
            now_fn: cleaner::now_secs,
            send_kill: procs::send_kill,
            terminate_app: objc::terminate_app,
            alive_fn: procs::alive,
            trash_fn: objc::trash_path,
            access_fn: None,
            live_mode: false,
            bench_mode: false,
            bench_on_ready: None,
            window: None,
            sampling: false,
            next_toast_id: 1,
            next_tick: None,
            apps_cancel: Arc::new(AtomicBool::new(false)),
            apps_gen: 0,
            apps_tx: None,
            clean_tx: None,
            access_tx: None,
            epoch: Instant::now(),
        };
        state.sync_sampler_procs();
        state.rebuild_everyone();
        state.rebuild();
        state
    }

    pub fn with_paths(mut self, home: PathBuf, tmpdir: PathBuf, app_dirs: Vec<PathBuf>) -> Self {
        self.home = home;
        self.tmpdir = tmpdir;
        self.app_dirs = app_dirs;
        self.sampler.home = self.home.to_string_lossy().into_owned();
        self.cleaner = Cleaner::new(&self.home, &self.tmpdir);
        self.usage = Ledger::new(&self.home);
        self.fda_guide = None;
        self
    }

    pub fn is_live_mode(&self) -> bool {
        self.live_mode
    }

    pub fn is_bench_mode(&self) -> bool {
        self.bench_mode
    }

    pub fn set_window(&mut self, id: WindowId) {
        self.window = Some(id);
    }

    pub fn window(&self) -> Option<WindowId> {
        self.window
    }

    pub fn now_unix(&self) -> i64 {
        (self.now_fn)()
    }

    pub fn sync_sampler_procs(&mut self) {
        self.sampler.procs = self.procs.clone();
        self.sampler.uid = self.uid;
    }

    fn take_sampler(&mut self) -> Sampler {
        let stub = Sampler {
            uid: self.sampler.uid,
            self_pid: self.sampler.self_pid,
            home: self.sampler.home.clone(),
            count_threads: self.sampler.count_threads,
            ..Sampler::default()
        };
        std::mem::replace(&mut self.sampler, stub)
    }

    fn window_is_hidden(&self, cx: &Cx) -> bool {
        if cx.is_headless() {
            return false;
        }
        let Some(id) = self.window else {
            return false;
        };
        let ns = cx.ns_window(id);
        if ns.is_null() {
            return false;
        }
        !objc::window_is_visible(ns)
    }

    fn cancel_tick(&mut self) {
        if let Some(alive) = self.next_tick.take() {
            alive.store(false, Ordering::Relaxed);
        }
    }

    fn schedule_tick(&mut self, cx: &mut Cx, delay: Duration) {
        self.cancel_tick();
        let entity = cx.entity();
        let alive = Arc::new(AtomicBool::new(true));
        let flag = Arc::clone(&alive);
        self.next_tick = Some(alive);
        let ms = u64::try_from(delay.as_millis()).unwrap_or(u64::MAX);
        objc::dispatch_main_after(ms, move || {
            if !flag.load(Ordering::Relaxed) {
                return;
            }
            coffee::on_main(move |cx| {
                if flag.load(Ordering::Relaxed) && entity.is_alive(cx) {
                    entity.update_if(cx, |s: &mut State, cx| s.tick_inner(cx));
                }
            });
        });
    }

    pub fn tick(&mut self, cx: &mut Cx) {
        self.tick_inner(cx);
    }

    fn tick_inner(&mut self, cx: &mut Cx) -> bool {
        if self.sampling || (!self.live_mode && !self.bench_mode) {
            return false;
        }
        if let Some(on_ready) = self.bench_on_ready.take() {
            self.sampling = true;
            let entity = cx.entity();
            let mut sampler = self.take_sampler();
            sampler.count_threads = self.shows_threads();
            let epoch = self.epoch;
            cx.spawn_app(
                move || {
                    let t1 = epoch.elapsed().as_secs_f64();
                    sampler.sample(t1);
                    std::thread::sleep(Duration::from_secs(1));
                    let t2 = epoch.elapsed().as_secs_f64();
                    sampler.sample(t2);
                    (sampler, t2)
                },
                move |(sampler, t2), cx| {
                    if !entity.is_alive(cx) {
                        return;
                    }
                    let mut window = None;
                    entity.update(cx, |s, _| {
                        s.sampling = false;
                        s.sampler = sampler;
                        s.procs = s.sampler.procs.clone();
                        s.system = s.sampler.system;
                        s.last_sample_t = Some(t2);
                        s.samples = s.sampler.samples as u64;
                        s.rebuild_everyone();
                        s.rebuild();
                        s.live = false;
                        s.live_mode = false;
                        s.bench_mode = false;
                        window = s.window;
                    });
                    let win = window.unwrap_or_else(|| cx.this_window());
                    on_ready(cx, win);
                },
            );
            return false;
        }

        let now = self.epoch.elapsed().as_secs_f64();
        let quit_changed = self.settle_quits_inner(now);
        let hidden = self.hidden || self.window_is_hidden(cx);
        if !self.live {
            let delay = if hidden {
                HIDDEN_EVERY
            } else if !self.leaving.is_empty() {
                QUIT_POLL
            } else {
                SAMPLE_EVERY
            };
            self.schedule_tick(cx, delay);
            return quit_changed;
        }

        self.sampling = true;
        let entity = cx.entity();
        let mut sampler = self.take_sampler();
        sampler.count_threads = self.shows_threads();
        let epoch = self.epoch;
        cx.spawn_app(
            move || {
                let t = epoch.elapsed().as_secs_f64();
                sampler.sample(t);
                let awake = iokit::assertions();
                let interfaces = metrics::list_ipv4_interfaces();
                (t, sampler, awake, interfaces)
            },
            move |(t, sampler, awake, interfaces), cx| {
                if !entity.is_alive(cx) {
                    return;
                }
                entity.update_if(cx, |s, cx| {
                    s.sampling = false;
                    let quit_changed = s.settle_quits_inner(t);
                    let wanted_threads = s.shows_threads();
                    let sampled_threads = sampler.count_threads;
                    s.sampler = sampler;
                    s.sampler.count_threads = wanted_threads;
                    s.procs = s.sampler.procs.clone();
                    s.system = s.sampler.system;
                    s.metrics.sample(t, s.system.power);
                    s.awake = awake;
                    s.interfaces = interfaces;
                    s.rebuild_everyone();
                    s.rebuild();
                    s.note_usage();
                    s.last_sample_t = Some(t);
                    s.samples += 1;

                    let now_hidden = s.hidden || s.window_is_hidden(cx);
                    let delay = if now_hidden {
                        HIDDEN_EVERY
                    } else if wanted_threads && !sampled_threads {
                        Duration::from_millis(50)
                    } else if s.samples == 1 {
                        SECOND_SAMPLE_AFTER
                    } else if !s.leaving.is_empty() {
                        QUIT_POLL
                    } else {
                        SAMPLE_EVERY
                    };
                    if s.live_mode {
                        s.schedule_tick(cx, delay);
                    }
                    !now_hidden || quit_changed
                });
            },
        );
        quit_changed
    }

    pub fn start_machine_lookup(&mut self, cx: &mut Cx) {
        if !self.live_mode {
            return;
        }
        cx.spawn(
            &cx.entity(),
            machine::look_up_name,
            |s: &mut State, name, _| {
                if let Some(name) = name
                    && !name.is_empty()
                {
                    s.machine.name = name;
                }
            },
        );
    }

    pub fn switch_page(&mut self, page: Page, cx: &mut Cx) {
        let prev_wanted = self.shows_threads();
        self.page = page;
        let wanted = self.shows_threads();
        if wanted && (!prev_wanted || !self.sampler.count_threads) {
            self.sampler.count_threads = true;
            self.last_sample_t = None;
            if self.live_mode && self.live && !self.sampling {
                self.cancel_tick();
                self.tick(cx);
            }
        }
        if page == Page::Apps && !self.apps_loaded && !self.apps_measuring {
            self.load_apps(cx);
        }
    }

    pub fn go(&mut self, page: Page) {
        self.page = page;
    }

    pub fn set_range(&mut self, range: Range) {
        self.range = range;
    }

    pub fn toggle_live(&mut self) {
        self.live = !self.live;
    }

    pub fn set_hidden(&mut self, hidden: bool) {
        self.hidden = hidden;
    }

    pub fn active_dialog(&self) -> Option<Dialog> {
        if self.confirm_quit {
            Some(Dialog::Quit)
        } else if self.confirm_uninstall {
            Some(Dialog::Uninstall)
        } else if self.confirm_clean {
            Some(Dialog::Clean)
        } else {
            None
        }
    }

    pub fn close_dialog(&mut self) {
        self.confirm_quit = false;
        self.confirm_uninstall = false;
        self.confirm_clean = false;
    }

    pub fn rebuild(&mut self) {
        if self.everyone.shown != self.procs.len() {
            self.rebuild_everyone();
        }
        let options = Options {
            show: self.show,
            sort: self.sort,
            reversed: self.reversed,
            query: self.query.trim().to_owned(),
            uid: self.uid,
        };
        self.table = Table::build_ranked(
            &self.procs,
            &options,
            &self.expanded,
            Some(&self.usage),
            self.now_unix(),
        );
    }

    pub fn rebuild_everyone(&mut self) {
        let options = Options {
            show: Show::All,
            sort: Sort::Memory,
            reversed: false,
            query: String::new(),
            uid: self.uid,
        };
        let empty = HashSet::new();
        self.everyone = Table::build(&self.procs, &options, &empty);
    }

    pub fn sort_by(&mut self, sort: Sort) {
        self.reversed = self.sort == sort && !self.reversed;
        self.sort = sort;
        self.rebuild();
    }

    pub fn show_only(&mut self, show: Show) {
        self.show = show;
        self.rebuild();
    }

    pub fn find(&mut self, query: &str) {
        self.query = query.to_owned();
        self.rebuild();
    }

    pub fn toggle(&mut self, id: &str) {
        if !self.expanded.remove(id) {
            self.expanded.insert(id.to_owned());
        }
        self.rebuild();
    }

    pub fn select_row(&mut self, group_id: &str, pid: Option<i32>) {
        let sel = Selection {
            group: group_id.to_owned(),
            pid,
        };
        if self.selected.as_ref() == Some(&sel) {
            self.selected = None;
            return;
        }
        if let Some(g) = self.table.group(group_id)
            && !g.bundle.is_empty()
        {
            self.usage.pick(&g.bundle);
        }
        self.selected = Some(sel);
    }

    pub fn is_selected(&self, group_id: &str, pid: Option<i32>) -> bool {
        self.selected
            .as_ref()
            .is_some_and(|s| s.group == group_id && s.pid == pid)
    }

    pub fn quit_targets(&self) -> Vec<i32> {
        let Some(sel) = &self.selected else {
            return Vec::new();
        };
        if let Some(pid) = sel.pid {
            return vec![pid];
        }
        let Some(g) = self.table.group(&sel.group) else {
            return Vec::new();
        };
        self.table.pids_of(g, &self.procs)
    }

    pub fn selection_name(&self) -> String {
        let Some(sel) = &self.selected else {
            return NO_SELECTION.to_owned();
        };
        if let Some(pid) = sel.pid
            && let Some(p) = self.procs.iter().find(|p| p.pid == pid)
        {
            return p.name.clone();
        }
        if let Some(g) = self.table.group(&sel.group) {
            return g.name.clone();
        }
        NO_SELECTION.to_owned()
    }

    pub fn request_quit(&mut self, force: bool) {
        if self.selected.is_some() {
            self.force = force;
            self.confirm_quit = true;
        }
    }

    pub fn quit_selected(&mut self) {
        self.confirm_quit = false;
        let mut pids = self.quit_targets();
        if pids.is_empty() {
            return;
        }
        let Some(sel) = self.selected.clone() else {
            return;
        };
        let name = self.selection_name();
        let mut parents: Vec<i32> = pids
            .iter()
            .map(|&pid| {
                let cached = self.sampler.parent_of(pid);
                if cached != 0 {
                    cached
                } else {
                    self.procs
                        .iter()
                        .find(|p| p.pid == pid)
                        .map_or(0, |p| p.ppid)
                }
            })
            .collect();
        procs::roots_first(&mut pids, &mut parents);
        let mut failed = 0usize;
        let mut why = "";
        let mut lead: Option<i32> = if self.force {
            None
        } else {
            self.ask_app(&sel.group, &pids)
        };
        if lead.is_none() {
            let sig = if self.force {
                Signal::Force
            } else {
                Signal::Quit
            };
            for &pid in &pids {
                match self.sampler.quit(pid, sig, self.send_kill) {
                    Ok(()) => {
                        if lead.is_none() {
                            lead = Some(pid);
                        }
                    }
                    Err(QuitError::Gone) => continue,
                    Err(err) => {
                        failed += 1;
                        why = match err {
                            QuitError::NotYours => "It belongs to another user.",
                            QuitError::Itself => "nanokeep can't quit itself here.",
                            QuitError::Failed => "The process didn't take the signal.",
                            QuitError::Protected => {
                                "macOS needs it running. Quitting it would log you out."
                            }
                            QuitError::Gone => unreachable!(),
                        };
                    }
                }
            }
        }
        if let Some(pid) = lead {
            self.expect_exit(pid, sel, &name);
        }
        if failed > 0 {
            let title = if pids.len() == 1 {
                format!("Couldn't quit {name}")
            } else {
                format!("Couldn't quit {failed} of {}", pids.len())
            };
            self.push_toast(ToastKind::Danger, title, why);
        } else {
            let verb = if self.force {
                "Force quit"
            } else {
                "Asked to quit"
            };
            self.push_toast(ToastKind::Success, format!("{verb} {name}"), "");
        }
        self.selected = None;
    }

    fn ask_app(&self, group_id: &str, pids: &[i32]) -> Option<i32> {
        let g = self.table.group(group_id)?;
        if g.bundle.is_empty() {
            return None;
        }
        for &pid in pids {
            if self.sampler.may_quit(pid).is_err() {
                continue;
            }
            if (self.terminate_app)(pid, &g.bundle) {
                return Some(pid);
            }
        }
        None
    }

    fn expect_exit(&mut self, pid: i32, selection: Selection, name: &str) {
        if self.leaving.len() >= MAX_LEAVING {
            return;
        }
        let cached = self.sampler.start_of(pid);
        let start = if cached != 0 {
            cached
        } else {
            self.procs
                .iter()
                .find(|p| p.pid == pid)
                .map_or(0, |p| p.start)
        };
        self.leaving.push(Leaving {
            pid,
            start,
            force: self.force,
            selection,
            since: None,
            name: name.to_owned(),
        });
    }

    pub fn settle_quits(&mut self, t: f64) {
        self.settle_quits_inner(t);
    }

    fn settle_quits_inner(&mut self, t: f64) -> bool {
        let mut changed = false;
        let mut i = 0;
        while i < self.leaving.len() {
            let since = *self.leaving[i].since.get_or_insert(t);
            let gone = !(self.alive_fn)(self.leaving[i].pid, self.leaving[i].start);
            if !gone && t - since < QUIT_GRACE {
                i += 1;
                continue;
            }
            let entry = self.leaving.swap_remove(i);
            changed = true;
            if gone {
                self.last_sample_t = None;
            } else {
                self.still_running(entry);
            }
        }
        changed
    }

    fn still_running(&mut self, entry: Leaving) {
        if entry.force {
            self.push_toast(
                ToastKind::Danger,
                format!("Couldn't force quit {}", entry.name),
                "macOS did not stop it.",
            );
            return;
        }
        self.push_toast(
            ToastKind::Warning,
            format!("{} is still running", entry.name),
            "It may be asking you to save. Force Quit stops it at once.",
        );
        if self.selected.is_none() {
            self.selected = Some(entry.selection);
        }
    }

    pub fn shows_threads(&self) -> bool {
        matches!(self.page, Page::Processes | Page::Cpu)
    }

    pub fn sample_at(&mut self, t: f64) {
        self.sampler.count_threads = self.shows_threads();
        self.sampler.sample(t);
        self.procs = self.sampler.procs.clone();
        self.system = self.sampler.system;
        self.metrics.sample(t, self.system.power);
        self.awake = iokit::assertions();
        self.interfaces = metrics::list_ipv4_interfaces();
        self.rebuild_everyone();
        self.rebuild();
        self.note_usage();
        self.last_sample_t = Some(t);
        self.samples += 1;
    }

    pub fn tick_at(&mut self, t: f64) {
        self.settle_quits(t);
        let wanted = self.shows_threads();
        if wanted && !self.sampler.count_threads {
            self.last_sample_t = None;
        }
        self.sampler.count_threads = wanted;
        let due = self
            .last_sample_t
            .is_none_or(|last| t - last >= SAMPLE_EVERY.as_secs_f64());
        if self.live && due {
            self.sample_at(t);
        }
    }

    pub fn heartbeat_at(&mut self, t: f64) {
        let due = self
            .last_sample_t
            .is_none_or(|last| t - last >= HIDDEN_EVERY.as_secs_f64());
        if self.live && due {
            self.sample_at(t);
        }
    }

    fn note_usage(&mut self) {
        let now = self.now_unix();
        self.usage.observe(&self.procs, now);
        if self.usage.apply(&mut self.apps) && self.app_sort == AppSort::Opened {
            self.order_apps();
        }
        if self.usage.dirty && now.saturating_sub(self.usage.saved_at) >= usage::SAVE_EVERY {
            let _ = self.usage.save();
            self.usage.saved_at = now;
        }
    }

    fn ensure_apps_channel(&mut self, cx: &mut Cx) -> Sender<(u64, AppsMsg)> {
        if let Some(tx) = &self.apps_tx {
            return tx.clone();
        }
        let (tx, rx) = coffee::channel();
        cx.on_message(&cx.entity(), rx, |s: &mut State, (msg_gen, msg), _| {
            if msg_gen != s.apps_gen {
                return;
            }
            match msg {
                AppsMsg::Listed(mut listed) => {
                    let _ = s.usage.apply(&mut listed);
                    s.apps = listed;
                    s.apps_loaded = true;
                    s.app_selected = None;
                    s.order_apps();
                }
                AppsMsg::Measured(pairs) => {
                    let sizes: HashMap<PathBuf, walk::Size> = pairs.into_iter().collect();
                    for app in &mut s.apps {
                        if let Some(size) = sizes.get(&app.path) {
                            app.size = *size;
                            app.measured = true;
                        }
                    }
                    s.apps_measuring = false;
                    s.order_apps();
                }
            }
        });
        self.apps_tx = Some(tx.clone());
        tx
    }

    pub fn load_apps(&mut self, cx: &mut Cx) {
        self.apps_cancel.store(true, Ordering::Relaxed);
        let cancel = Arc::new(AtomicBool::new(false));
        self.apps_cancel = Arc::clone(&cancel);
        self.apps_gen = self.apps_gen.wrapping_add(1);
        let generation = self.apps_gen;
        self.apps_measuring = true;
        let dirs = self.app_dirs.clone();
        let tx = self.ensure_apps_channel(cx);
        std::thread::spawn(move || {
            let listed = apps::list_apps(&dirs);
            let paths: Vec<PathBuf> = listed.iter().map(|a| a.path.clone()).collect();
            tx.send((generation, AppsMsg::Listed(listed)));
            if cancel.load(Ordering::Relaxed) {
                return;
            }
            let sizes = apps::measure_apps(&paths, &cancel);
            if cancel.load(Ordering::Relaxed) {
                return;
            }
            let pairs = paths.into_iter().zip(sizes).collect();
            tx.send((generation, AppsMsg::Measured(pairs)));
        });
    }

    pub fn load_apps_sync(&mut self) {
        let mut listed = apps::list_apps(&self.app_dirs);
        let paths: Vec<PathBuf> = listed.iter().map(|a| a.path.clone()).collect();
        let cancel = AtomicBool::new(false);
        let sizes = apps::measure_apps(&paths, &cancel);
        for (app, size) in listed.iter_mut().zip(sizes) {
            app.size = size;
            app.measured = true;
        }
        let _ = self.usage.apply(&mut listed);
        self.apps = listed;
        self.apps_loaded = true;
        self.apps_measuring = false;
        self.app_selected = None;
        self.order_apps();
    }

    pub fn order_apps(&mut self) {
        self.app_rows = apps::order_apps(
            &self.apps,
            &self.app_query,
            self.app_sort,
            self.app_reversed,
            Some(&self.usage),
            self.now_unix(),
        );
    }

    pub fn sort_apps_by(&mut self, sort: AppSort) {
        if self.app_sort == sort {
            self.app_reversed = !self.app_reversed;
        } else {
            self.app_sort = sort;
            self.app_reversed = false;
        }
        self.order_apps();
    }

    pub fn find_app(&mut self, query: &str) {
        self.app_query = query.to_owned();
        self.order_apps();
    }

    pub fn select_app(&mut self, index: usize) {
        if self.app_selected == Some(index) {
            self.app_selected = None;
            return;
        }
        if let Some(info) = self.apps.get(index) {
            self.app_selected = Some(index);
            self.usage.pick(&info.path.to_string_lossy());
        }
    }

    pub fn selected_app(&self) -> Option<&AppInfo> {
        self.app_selected.and_then(|i| self.apps.get(i))
    }

    pub fn app_running(&self, info: &AppInfo) -> bool {
        let path = info.path.to_string_lossy();
        self.procs
            .iter()
            .any(|p| !p.bundle.is_empty() && p.bundle == path)
    }

    pub fn request_uninstall(&mut self) {
        if self.selected_app().is_some() {
            self.confirm_uninstall = true;
        }
    }

    pub fn uninstall_selected(&mut self) {
        self.confirm_uninstall = false;
        let Some(i) = self.app_selected else {
            return;
        };
        let Some(info) = self.apps.get(i).cloned() else {
            self.app_selected = None;
            return;
        };
        if self.app_running(&info) {
            self.push_toast(
                ToastKind::Warning,
                format!("{} is open", info.name),
                "Quit it first, then uninstall it.",
            );
            return;
        }
        if !(self.trash_fn)(&info.path) {
            self.push_toast(
                ToastKind::Danger,
                format!("Couldn't move {} to the Trash", info.name),
                "macOS may ask an administrator's password for apps it installed.",
            );
            return;
        }
        self.push_toast(
            ToastKind::Success,
            format!("Moved {} to the Trash", info.name),
            "Its settings and data stay. You can put it back from the Trash.",
        );
        self.app_selected = None;
        self.apps.remove(i);
        self.order_apps();
    }

    fn ensure_clean_channel(&mut self, cx: &mut Cx) -> Sender<CleanMsg> {
        if let Some(tx) = &self.clean_tx {
            return tx.clone();
        }
        let (tx, rx) = coffee::channel();
        cx.on_message(&cx.entity(), rx, |s: &mut State, msg, cx| match msg {
            CleanMsg::Step {
                index,
                gathered,
                listed,
            } => {
                s.cleaner.listed = listed;
                s.cleaner.apply_category(index, gathered);
            }
            CleanMsg::Done {
                cache,
                listed,
                scan_ms,
                scanned_at,
                cancelled,
            } => {
                s.cleaner
                    .finish_scan(cache, listed, scan_ms, scanned_at, cancelled);
            }
            CleanMsg::Cleaned(res) => {
                s.cleaner.last = Some(res);
                s.cleaner.phase = cleaner::Phase::Idle;
                s.report_clean();
                s.start_scan(cx);
            }
        });
        self.clean_tx = Some(tx.clone());
        tx
    }

    pub fn start_scan(&mut self, cx: &mut Cx) {
        if self.cleaner.phase != cleaner::Phase::Idle {
            return;
        }
        let started = Instant::now();
        let (env, stop, old_cache) = self.cleaner.prepare_scan();
        let scanned_at = env.now;
        let tx = self.ensure_clean_channel(cx);
        let step_tx = tx.clone();
        std::thread::spawn(move || {
            let (cache, listed, cancelled) =
                Cleaner::run_scan_worker(env, old_cache, stop, move |index, gathered, listed| {
                    step_tx.send(CleanMsg::Step {
                        index,
                        gathered,
                        listed,
                    });
                });
            let scan_ms = u64::try_from(started.elapsed().as_millis()).unwrap_or(u64::MAX);
            tx.send(CleanMsg::Done {
                cache,
                listed,
                scan_ms,
                scanned_at,
                cancelled,
            });
        });
    }

    pub fn scan_sync(&mut self) {
        self.cleaner.scan_sync();
    }

    pub fn cancel_scan(&mut self) {
        self.cleaner.cancel();
    }

    pub fn request_clean(&mut self) {
        if self.cleaner.phase == cleaner::Phase::Idle && self.cleaner.selected_bytes() > 0 {
            self.confirm_clean = true;
        }
    }

    fn report_clean(&mut self) {
        let Some(r) = self.cleaner.last.take() else {
            return;
        };
        let message = if r.deleted > 0 {
            format!(
                "Moved {} to the Trash, removed {} for good.",
                format::bytes(r.moved),
                format::bytes(r.deleted),
            )
        } else {
            format!(
                "Moved {} to the Trash. Empty the Trash to free it.",
                format::bytes(r.moved),
            )
        };
        let (kind, title) = if r.failed > 0 {
            (ToastKind::Warning, "Cleaned, with some left")
        } else {
            (ToastKind::Success, "Cleaned")
        };
        self.push_toast(kind, title, message);
    }

    pub fn run_clean(&mut self, cx: &mut Cx) {
        self.confirm_clean = false;
        if self.cleaner.phase != cleaner::Phase::Idle {
            return;
        }
        let actions = self.cleaner.collect_actions();
        if actions.is_empty() {
            return;
        }
        self.cleaner.phase = cleaner::Phase::Cleaning;
        let trash = self.trash_fn;
        let now = self.now_unix();
        let tx = self.ensure_clean_channel(cx);
        std::thread::spawn(move || {
            let res = cleaner::recheck_and_perform(&actions, now, &trash);
            tx.send(CleanMsg::Cleaned(res));
        });
    }

    pub fn clean_sync(&mut self) {
        self.confirm_clean = false;
        if self.cleaner.phase != cleaner::Phase::Idle {
            return;
        }
        let actions = self.cleaner.collect_actions();
        self.cleaner.phase = cleaner::Phase::Cleaning;
        let trash = self.trash_fn;
        let res = cleaner::recheck_and_perform(&actions, self.now_unix(), &trash);
        self.cleaner.last = Some(res);
        self.cleaner.phase = cleaner::Phase::Idle;
        self.report_clean();
        self.cleaner.scan_sync();
    }

    pub fn toggle_cat(&mut self, index: usize) {
        if let Some(open) = self.expanded_cats.get_mut(index) {
            *open = !*open;
        }
    }

    pub fn toggle_cat_selected(&mut self, index: usize) {
        if let Some(cat) = self.cleaner.cats.get_mut(index) {
            cat.selected = !cat.selected;
        }
    }

    fn ensure_access_channel(&mut self, cx: &mut Cx) -> Sender<()> {
        if let Some(tx) = &self.access_tx {
            return tx.clone();
        }
        let (tx, rx) = coffee::channel();
        cx.on_message(&cx.entity(), rx, |s: &mut State, (), cx| {
            s.push_toast(
                ToastKind::Success,
                "Full Disk Access is on",
                "Looking through Installers and the Trash now.",
            );
            s.start_scan(cx);
        });
        self.access_tx = Some(tx.clone());
        tx
    }

    pub fn request_access(&mut self, cx: &mut Cx) {
        if let Some(mut f) = self.access_fn.take() {
            f(self);
            if self.access_fn.is_none() {
                self.access_fn = Some(f);
            }
            return;
        }
        let tx = self.ensure_access_channel(cx);
        let guide = self.fda_guide.get_or_insert_with(|| {
            let tx = tx.clone();
            fda::Guide::new(self.home.clone(), Box::new(move || tx.send(())))
        });
        guide.begin();
    }

    pub fn reveal_serial(&mut self) {
        self.show_serial = true;
    }

    pub fn push_toast(
        &mut self,
        kind: ToastKind,
        title: impl Into<String>,
        message: impl Into<String>,
    ) {
        let id = self.next_toast_id;
        self.next_toast_id += 1;
        self.toasts.push(Toast {
            id,
            kind,
            title: title.into(),
            message: message.into(),
        });
    }

    pub fn dismiss_toast(&mut self, id: u64) {
        self.toasts.retain(|t| t.id != id);
    }

    pub fn since_t(&self) -> f64 {
        self.metrics
            .history
            .last()
            .map_or(0.0, |s| s.t - self.range.seconds())
    }

    pub fn line(&self, row: usize) -> Option<Line<'_>> {
        Some(match *self.table.rows.get(row)? {
            Row::Group(at) => {
                let g = self.table.groups.get(at)?;
                Line {
                    key: g.id.clone(),
                    member: false,
                    group: (g.members.len() > 1).then_some(g.id.as_str()),
                    name: &g.name,
                    bundle: &g.bundle,
                    count: g.members.len(),
                    known: g.known,
                    mine: g.mine,
                    cpu: g.cpu,
                    memory: g.memory,
                    threads: g.threads,
                    disk: g.disk,
                    time_ns: g.time_ns,
                    pid: g.pid,
                    user: &g.user,
                }
            }
            Row::Member { proc, .. } => {
                let p = self.procs.get(proc)?;
                Line {
                    key: format!("p:{}", p.pid),
                    member: true,
                    group: None,
                    name: &p.name,
                    bundle: &p.bundle,
                    count: 1,
                    known: p.known,
                    mine: p.uid == self.uid,
                    cpu: p.cpu,
                    memory: p.memory,
                    threads: p.threads,
                    disk: p.disk_rate,
                    time_ns: p.cpu_time_ns,
                    pid: p.pid,
                    user: &p.user,
                }
            }
        })
    }
}

pub struct Line<'a> {
    pub key: String,
    pub member: bool,
    pub group: Option<&'a str>,
    pub name: &'a str,
    pub bundle: &'a str,
    pub count: usize,
    pub known: bool,
    pub mine: bool,
    pub cpu: f32,
    pub memory: u64,
    pub threads: u32,
    pub disk: f32,
    pub time_ns: u64,
    pub pid: i32,
    pub user: &'a str,
}
