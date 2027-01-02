use std::collections::BTreeSet;
use std::ffi::CString;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use coffee::{Cx, Driver, Entity, pt};
use nanokeep_coffee::{
    apps::{AppSort, Kind as AppKind},
    cleaner::{Cleaner, Kind as CleanKind, Phase as CleanPhase},
    fda, fuzzy,
    groups::{Options, Show, Sort, Table, group_id},
    iokit,
    machine::{Display, Machine},
    metrics::{self, Metrics, Pressure, Range, Sample},
    open,
    procs::{self, QuitError, Signal},
    sample::{Proc, Sampler, System},
    state::{Page, State},
    usage::Ledger,
    worktree,
};

const ME: u32 = 501;
const GB: u64 = 1_000_000_000;
const NAMES: [&str; 4] = ["Safari", "canary", "Zed", "launchd"];

type Case = fn(&mut Ui);

const CASES: [(&str, Case); 27] = [
    ("my-processes", the_page_starts_with_my_processes_by_memory),
    ("sort", every_column_sorts_and_a_second_click_reverses),
    ("groups", the_chevron_shows_a_group_s_members),
    ("show-filter", all_adds_other_users_processes),
    ("search", the_search_narrows_the_rows),
    ("long-list", a_long_list_builds_only_visible_rows),
    ("live-sample", a_live_sample_reads_this_process),
    ("overview-page", overview_shows_cards_and_opens_each_page),
    ("sidebar", sidebar_buttons_and_shortcuts_switch_pages),
    ("cpu-page", cpu_page_shows_cores_load_and_show_all_link),
    ("memory-page", memory_page_shows_pressure_swap_and_treemap),
    ("gpu-page", gpu_page_shows_engines_and_about),
    ("disk-page", disk_page_shows_volume_map_and_metadata),
    ("network-page", network_sums_non_loopback_and_shows_page),
    ("energy-page", energy_page_shows_temps_awake_and_power),
    ("history-range", history_range_switches_axis_and_filters),
    (
        "fuzzy-search",
        fuzzy_search_ranks_tolerates_typos_and_learns,
    ),
    (
        "quit-process",
        quit_process_refuses_confirms_and_quits_child,
    ),
    ("thread-demand", thread_counts_only_read_on_thread_pages),
    ("apps-page", apps_page_parses_bundles_sorts_and_searches),
    (
        "uninstall",
        uninstall_confirms_trashes_closed_and_refuses_open,
    ),
    (
        "cleanup-scan",
        cleanup_scan_streams_reuses_cache_and_cancels,
    ),
    ("cleanup-run", cleanup_run_rechecks_spares_fresh_and_dirty),
    ("worktrees", worktrees_finds_only_clean_and_keeps_branch),
    ("disk-access", disk_access_checks_tcc_anchor_drag_and_button),
    ("about-page", about_page_hides_serial_and_opens_credit),
    ("hidden-idle", hidden_idle_samples_history_without_frames),
];

const TODO: [&str; 0] = [];

struct Ui<'a> {
    driver: Driver<'a>,
    state: Entity<State>,
}

impl Ui<'_> {
    fn click(&mut self, key: &str) {
        let at = self
            .driver
            .anchor(key)
            .unwrap_or_else(|| panic!("{key} is not shown"));
        self.driver.click(at.x + at.w / 2.0, at.y + at.h / 2.0);
        self.driver.settle();
    }

    fn shown(&mut self, key: &str) -> bool {
        self.driver.tree(None).contains(&format!("#{key} "))
    }

    fn update(&mut self, change: impl FnOnce(&mut State) + 'static) {
        self.state
            .update(self.driver.cx(), |state, _| change(state));
        self.driver.settle();
    }

    fn order(&mut self) -> Vec<&'static str> {
        let mut found: Vec<(f32, &str)> = NAMES
            .into_iter()
            .filter_map(|name| Some((self.driver.anchor(&id(name))?.y, name)))
            .collect();
        found.sort_by(|a, b| a.0.total_cmp(&b.0));
        found.into_iter().map(|(_, name)| name).collect()
    }

    fn shot(&mut self, name: &str) {
        if let Ok(dir) = std::env::var("PARITY_SHOTS") {
            std::fs::create_dir_all(&dir).expect("create the screenshot folder");
            self.driver.shot(&format!("{dir}/{name}.png"));
        }
    }
}

fn id(name: &str) -> String {
    match name {
        "Safari" | "Zed" => group_id(&format!("/Applications/{name}.app")),
        other => group_id(other),
    }
}

fn proc(pid: i32, name: &str, uid: u32, cpu: f32, memory: u64) -> Proc {
    let bundled = matches!(name, "Safari" | "Zed");
    Proc {
        pid,
        uid,
        name: name.into(),
        bundle: if bundled {
            format!("/Applications/{name}.app")
        } else {
            String::new()
        },
        user: if uid == 0 { "root" } else { "me" }.into(),
        known: true,
        cpu,
        memory,
        threads: 4,
        ..Proc::default()
    }
}

fn procs() -> Vec<Proc> {
    vec![
        proc(245, "Safari", ME, 3.0, 9 * GB / 10),
        proc(301, "canary", ME, 12.0, GB / 5),
        proc(302, "canary", ME, 1.0, GB / 10),
        proc(400, "Zed", ME, 0.5, 3 * GB / 2),
        proc(1, "launchd", 0, 0.1, GB / 50),
    ]
}

fn the_page_starts_with_my_processes_by_memory(ui: &mut Ui) {
    assert_eq!(ui.order(), ["Zed", "Safari", "canary"]);
    ui.shot("processes");
}

fn every_column_sorts_and_a_second_click_reverses(ui: &mut Ui) {
    ui.update(|s| {
        for p in &mut s.procs {
            let (threads, disk, secs, user) = match p.pid {
                245 => (20, 100.0, 50, "bob"),
                301 => (4, 9000.0, 10, "alice"),
                302 => (4, 0.0, 5, "alice"),
                _ => (2, 5000.0, 100, "aaron"),
            };
            p.threads = threads;
            p.disk_rate = disk;
            p.cpu_time_ns = secs * 1_000_000_000;
            p.user = user.into();
        }
        s.rebuild();
    });
    for (column, mut order) in [
        ("name", ["canary", "Safari", "Zed"]),
        ("cpu", ["canary", "Safari", "Zed"]),
        ("memory", ["Zed", "Safari", "canary"]),
        ("threads", ["Safari", "canary", "Zed"]),
        ("disk", ["canary", "Zed", "Safari"]),
        ("time", ["Zed", "Safari", "canary"]),
        ("pid", ["Safari", "canary", "Zed"]),
        ("user", ["Zed", "canary", "Safari"]),
    ] {
        ui.click(&format!("sort-{column}"));
        assert_eq!(ui.order(), order, "sorted by {column}");
        ui.click(&format!("sort-{column}"));
        order.reverse();
        assert_eq!(ui.order(), order, "{column} reversed");
    }
}

fn the_chevron_shows_a_group_s_members(ui: &mut Ui) {
    assert!(!ui.shown("p:301"));
    assert!(!ui.shown(&format!("toggle-{}", id("Safari"))));
    ui.click(&format!("toggle-{}", id("canary")));
    assert!(ui.shown("p:301") && ui.shown("p:302"));
    ui.shot("group");
    ui.click(&format!("toggle-{}", id("canary")));
    assert!(!ui.shown("p:301"));
}

fn all_adds_other_users_processes(ui: &mut Ui) {
    assert!(!ui.shown(&id("launchd")));
    let at = ui.driver.anchor("show").expect("the picker is shown");
    ui.driver.click(at.x + at.w / 8.0, at.y + at.h / 2.0);
    ui.driver.settle();
    assert!(ui.shown(&id("launchd")));
}

fn the_search_narrows_the_rows(ui: &mut Ui) {
    ui.driver.command("set search saf");
    ui.driver.settle();
    assert_eq!(ui.order(), ["Safari"]);
}

fn a_long_list_builds_only_visible_rows(ui: &mut Ui) {
    ui.update(|s| {
        s.procs = (0..3_000)
            .map(|i| proc(1_000 + i, &format!("p{i:04}"), ME, 0.0, GB))
            .collect();
        s.rebuild();
    });
    assert_eq!(ui.update_rows(), 3_000);
    let built = ui.driver.tree(None).matches("#g:").count();
    assert!((1..80).contains(&built), "{built} rows built");
}

fn a_live_sample_reads_this_process(ui: &mut Ui) {
    let root = open(ui.driver.cx(), State::live());
    let deadline = Instant::now() + Duration::from_secs(10);
    let own = std::process::id() as i32;
    loop {
        ui.driver.settle();
        let found = root.update(ui.driver.cx(), move |s, _| {
            s.procs.iter().any(|p| p.pid == own && p.known)
        });
        if found {
            return;
        }
        assert!(Instant::now() < deadline, "no sample within 10 s");
        std::thread::sleep(Duration::from_millis(20));
    }
}

impl Ui<'_> {
    fn update_rows(&mut self) -> usize {
        self.state
            .update(self.driver.cx(), |state, _| state.table.rows.len())
    }

    fn page(&mut self) -> Page {
        self.state.update(self.driver.cx(), |state, _| state.page)
    }

    fn click_scrolled(&mut self, key: &str) {
        let mut at = self
            .driver
            .anchor(key)
            .unwrap_or_else(|| panic!("{key} is not shown"));
        for _ in 0..8 {
            if at.y >= 60.0 && at.y + at.h <= 710.0 {
                break;
            }
            let dy = if at.y + at.h > 710.0 { -220.0 } else { 220.0 };
            self.driver.scroll(pt(650.0, 400.0), pt(0.0, dy), false);
            at = self
                .driver
                .anchor(key)
                .unwrap_or_else(|| panic!("{key} is not shown"));
        }
        self.driver.click(at.x + at.w / 2.0, at.y + at.h / 2.0);
        self.driver.settle();
    }

    fn app_index(&mut self, name: &str) -> usize {
        let target = name.to_owned();
        self.state
            .update(self.driver.cx(), move |s, _| {
                s.apps.iter().position(|a| a.name == target)
            })
            .unwrap_or_else(|| panic!("app {name} is not loaded"))
    }

    fn app_order(&mut self, names: &[&str]) -> Vec<String> {
        let mut found: Vec<(f32, String)> = names
            .iter()
            .filter_map(|&name| {
                let target = name.to_owned();
                let idx = self.state.update(self.driver.cx(), move |s, _| {
                    s.apps.iter().position(|a| a.name == target)
                })?;
                let y = self.driver.anchor(&format!("app-{idx}"))?.y;
                Some((y, name.to_owned()))
            })
            .collect();
        found.sort_by(|a, b| a.0.total_cmp(&b.0));
        found.into_iter().map(|(_, name)| name).collect()
    }
}

const FIXED_BOOT: i64 = 1_700_000_000;
const FIXED_NOW: i64 = FIXED_BOOT + 3 * 86_400 + 5 * 3_600;
const MH_MAGIC_64: u32 = 0xfeed_facf;
const FAT_MAGIC: u32 = 0xcafe_babe;
const CPU_ARM64: u32 = 0x0100_000c;
const CPU_X86_64: u32 = 0x0100_0007;

static TEMP_SEQ: AtomicU64 = AtomicU64::new(0);
static SENT_SIGNALS: Mutex<Vec<(i32, i32)>> = Mutex::new(Vec::new());
static TRASHED: Mutex<Vec<PathBuf>> = Mutex::new(Vec::new());
static ACCESS_ASKED: AtomicUsize = AtomicUsize::new(0);

struct TempDir {
    path: PathBuf,
    modes: Vec<PathBuf>,
}

impl TempDir {
    fn new(label: &str) -> Self {
        let seq = TEMP_SEQ.fetch_add(1, Ordering::Relaxed);
        let path = std::env::temp_dir().join(format!(
            "nanokeep_parity_{label}_{}_{seq}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&path);
        std::fs::create_dir_all(&path).expect("create temp dir");
        Self {
            path,
            modes: Vec::new(),
        }
    }

    fn path(&self) -> &Path {
        &self.path
    }

    fn restore_mode(&mut self, path: PathBuf) {
        self.modes.push(path);
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        for p in self.modes.drain(..) {
            chmod(&p, 0o755);
        }
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

struct ChildGuard(Option<Child>);

impl ChildGuard {
    fn pid(&self) -> i32 {
        self.0.as_ref().expect("child running").id() as i32
    }

    fn wait_exit(&mut self, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        loop {
            let Some(child) = self.0.as_mut() else {
                return true;
            };
            match child.try_wait() {
                Ok(Some(_)) => {
                    self.0 = None;
                    return true;
                }
                Ok(None) if Instant::now() < deadline => {
                    std::thread::sleep(Duration::from_millis(20));
                }
                _ => return false,
            }
        }
    }
}

impl Drop for ChildGuard {
    fn drop(&mut self) {
        if let Some(mut child) = self.0.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

fn chmod(path: &Path, mode: libc::mode_t) {
    if let Ok(cpath) = CString::new(path.to_string_lossy().as_bytes()) {
        // SAFETY: `cpath` is NUL-terminated and `mode` is a valid permission bitmask.
        unsafe {
            libc::chmod(cpath.as_ptr(), mode);
        }
    }
}

fn fixed_now() -> i64 {
    FIXED_NOW
}

fn record_signal(pid: i32, sig: i32) -> i32 {
    SENT_SIGNALS
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .push((pid, sig));
    0
}

fn never_terminate(_pid: i32, _bundle: &str) -> bool {
    false
}

fn always_dead(_pid: i32, _start: u64) -> bool {
    false
}

fn record_trash(path: &Path) -> bool {
    TRASHED
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .push(path.to_path_buf());
    true
}

fn with_state(ui: &mut Ui, state: State, f: impl FnOnce(&mut Ui)) {
    let cx = ui.driver.cx();
    let entity = open(cx, state);
    let window = *cx.windows().last().expect("the test window is open");
    {
        let mut sub = Ui {
            driver: cx.driver(window),
            state: entity,
        };
        sub.driver.settle();
        f(&mut sub);
    }
    cx.close_window(window);
}

fn rich_procs() -> Vec<Proc> {
    let mut list = procs();
    for p in &mut list {
        match p.pid {
            245 => {
                p.disk_rate = 120_000.0;
                p.energy = 2.4;
                p.cpu_time_ns = 50 * 1_000_000_000;
                p.threads = 18;
            }
            301 => {
                p.disk_rate = 45_000.0;
                p.energy = 1.8;
                p.cpu_time_ns = 12 * 1_000_000_000;
                p.threads = 6;
            }
            302 => {
                p.disk_rate = 5_000.0;
                p.energy = 0.6;
                p.cpu_time_ns = 4 * 1_000_000_000;
                p.threads = 4;
            }
            400 => {
                p.disk_rate = 500_000.0;
                p.energy = 4.1;
                p.cpu_time_ns = 100 * 1_000_000_000;
                p.threads = 24;
            }
            _ => {
                p.energy = 0.2;
                p.threads = 2;
            }
        }
    }
    list
}

fn populate_machine(m: &mut Machine) {
    *m = Machine {
        name: "MacBook Pro".into(),
        model: "MacBookPro18,3".into(),
        chip: "Apple M1 Pro".into(),
        os: "15.4".into(),
        build: "24E248".into(),
        kernel: "24.4.0".into(),
        host: "dev-mac".into(),
        serial: "C02TESTSERIAL".into(),
        volume: "Macintosh HD".into(),
        format: "APFS".into(),
        device: "disk3s1".into(),
        memory: 32 << 30,
        cores: 4,
        performance: 2,
        efficiency: 2,
        gpu_cores: 16,
        arm: true,
        boot: FIXED_BOOT,
        displays: vec![Display {
            width: 3024,
            height: 1964,
            scale: 2,
            main: true,
        }],
    };
}

fn populate_metrics(m: &mut Metrics) {
    m.cpu.user = 24.0;
    m.cpu.system = 10.5;
    m.cpu.count = 4;
    m.cpu.efficiency = 2;
    m.cpu.cores[0] = 20.0;
    m.cpu.cores[1] = 15.0;
    m.cpu.cores[2] = 65.0;
    m.cpu.cores[3] = 48.0;
    m.cpu.load = [2.4, 1.9, 1.5];

    m.memory = metrics::Memory {
        total: 32 * GB,
        app: 12 * GB,
        wired: 4 * GB,
        compressed: 2 * GB,
        cached: 6 * GB,
        swap_used: 2 * GB,
        swap_total: 4 * GB,
        pressure: 62.0,
        level: Pressure::Elevated,
        pageins: 12.0,
        swapouts: 3.0,
    };

    m.gpu = iokit::Gpu {
        device: 38.0,
        renderer: 31.0,
        tiler: 19.0,
        in_use: 4 * GB,
        allocated: 6 * GB,
        cores: 16,
        found: true,
    };

    m.disk = metrics::Disk {
        read: 25_000_000.0,
        write: 12_000_000.0,
        read_total: 40 * GB,
        written_total: 22 * GB,
    };

    m.net = metrics::Net {
        in_rate: 1_500_000.0,
        out_rate: 250_000.0,
        received: 8 * GB,
        sent: 2 * GB,
    };

    m.temps = iokit::Temps {
        cpu: 54.0,
        cpu_max: 68.0,
        storage: 38.0,
        found: true,
    };

    m.power = iokit::Power {
        adapter: true,
        battery: Some(82),
        charging: true,
        minutes_left: None,
    };

    m.thermal = iokit::Thermal::Nominal;
    m.history = metrics::History::default();
    for i in 0..=60 {
        let t = (i * 60) as f64;
        m.history.push(Sample {
            t,
            cpu_user: 18.0 + (i % 15) as f32,
            cpu_system: 8.0 + (i % 5) as f32,
            mem_app: 0.35,
            mem_wired: 0.12,
            mem_compressed: 0.06,
            mem_cached: 0.18,
            gpu: 20.0 + (i % 25) as f32,
            disk_read: 10_000_000.0 + (i % 10) as f32 * 1_000_000.0,
            disk_write: 5_000_000.0 + (i % 8) as f32 * 500_000.0,
            net_in: 500_000.0 + (i % 12) as f32 * 100_000.0,
            net_out: 150_000.0 + (i % 6) as f32 * 25_000.0,
            power: 8.0 + (i % 7) as f32,
        });
    }
}

fn populate_full_sample(s: &mut State) {
    s.procs = rich_procs();
    s.system = System {
        cpu: 34.5,
        mem_used: 18 * GB,
        mem_total: 32 * GB,
        disk_free: 280 * GB,
        disk_total: 500 * GB,
        power: 11.4,
        threads: 1420,
    };
    populate_machine(&mut s.machine);
    populate_metrics(&mut s.metrics);
    s.interfaces = vec![
        ("en0".into(), "192.168.1.42".into()),
        ("en1".into(), "10.0.0.5".into()),
    ];
    s.awake = vec![
        iokit::Assertion {
            pid: 245,
            name: "Video playback".into(),
            display: true,
        },
        iokit::Assertion {
            pid: 9999,
            name: "Maintenance".into(),
            display: false,
        },
    ];
    s.now_fn = fixed_now;
    s.sync_sampler_procs();
    s.rebuild_everyone();
    s.rebuild();
}

fn write_ifinfo(buf: &mut [u8], flags: i32, in_bytes: u64, out_bytes: u64) {
    buf.fill(0);
    let len = (buf.len() as u16).to_le_bytes();
    buf[0..2].copy_from_slice(&len);
    buf[3] = 0x12; // RTM_IFINFO2
    buf[8..12].copy_from_slice(&flags.to_le_bytes());
    buf[96..104].copy_from_slice(&in_bytes.to_le_bytes());
    buf[104..112].copy_from_slice(&out_bytes.to_le_bytes());
}

fn macho_header_64(cpu: u32) -> [u8; 32] {
    let mut h = [0u8; 32];
    h[0..4].copy_from_slice(&MH_MAGIC_64.to_le_bytes());
    h[4..8].copy_from_slice(&cpu.to_le_bytes());
    h
}

fn fat_header_bytes(cpus: &[u32]) -> [u8; 128] {
    let mut h = [0u8; 128];
    h[0..4].copy_from_slice(&FAT_MAGIC.to_be_bytes());
    h[4..8].copy_from_slice(&(cpus.len() as u32).to_be_bytes());
    for (i, &cpu) in cpus.iter().enumerate() {
        let off = 8 + i * 20;
        h[off..off + 4].copy_from_slice(&cpu.to_be_bytes());
    }
    h
}

fn build_bplist(entries: &[(&str, &str)]) -> Vec<u8> {
    let mut buf = b"bplist00".to_vec();
    let mut offsets = Vec::new();
    let push_len = |out: &mut Vec<u8>, kind: u8, len: usize| {
        if len < 15 {
            out.push((kind << 4) | (len as u8));
        } else {
            out.push((kind << 4) | 0x0f);
            out.push(0x10);
            out.push(len as u8);
        }
    };
    let n = entries.len();
    offsets.push(buf.len());
    push_len(&mut buf, 0x0d, n);
    for i in 0..n {
        buf.push((1 + i) as u8);
    }
    for i in 0..n {
        buf.push((1 + n + i) as u8);
    }
    for &(k, _) in entries {
        offsets.push(buf.len());
        push_len(&mut buf, 0x05, k.len());
        buf.extend_from_slice(k.as_bytes());
    }
    for &(_, v) in entries {
        offsets.push(buf.len());
        push_len(&mut buf, 0x05, v.len());
        buf.extend_from_slice(v.as_bytes());
    }
    let table = buf.len() as u64;
    for off in &offsets {
        buf.extend_from_slice(&(*off as u16).to_be_bytes());
    }
    buf.extend_from_slice(&[0u8; 6]);
    buf.push(2);
    buf.push(1);
    buf.extend_from_slice(&(offsets.len() as u64).to_be_bytes());
    buf.extend_from_slice(&0u64.to_be_bytes());
    buf.extend_from_slice(&table.to_be_bytes());
    buf
}

fn write_fake_app(
    apps_dir: &Path,
    bundle_dir: &str,
    plist_bytes: &[u8],
    exe_name: &str,
    exe_header: &[u8],
    blob_bytes: usize,
    app_store: bool,
) -> PathBuf {
    let app = apps_dir.join(bundle_dir);
    let macos = app.join("Contents/MacOS");
    let resources = app.join("Contents/Resources");
    std::fs::create_dir_all(&macos).expect("create MacOS dir");
    std::fs::create_dir_all(&resources).expect("create Resources dir");
    std::fs::write(app.join("Contents/Info.plist"), plist_bytes).expect("write Info.plist");
    std::fs::write(macos.join(exe_name), exe_header).expect("write exe");
    if blob_bytes > 0 {
        std::fs::write(resources.join("data.bin"), vec![0xa5u8; blob_bytes]).expect("write blob");
    }
    if app_store {
        let receipt = app.join("Contents/_MASReceipt");
        std::fs::create_dir_all(&receipt).expect("create _MASReceipt dir");
        std::fs::write(receipt.join("receipt"), b"receipt").expect("write receipt");
    }
    app
}

fn xml_plist(display: Option<&str>, name: &str, version: &str, exe: &str) -> Vec<u8> {
    let display_entry = display.map_or_else(String::new, |d| {
        format!("<key>CFBundleDisplayName</key><string>{d}</string>")
    });
    format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\
        <plist version=\"1.0\"><dict>\
        {display_entry}\
        <key>CFBundleName</key><string>{name}</string>\
        <key>CFBundleShortVersionString</key><string>{version}</string>\
        <key>CFBundleExecutable</key><string>{exe}</string>\
        </dict></plist>"
    )
    .into_bytes()
}

fn run_git(repo: &Path, args: &[&str]) {
    let status = Command::new(worktree::GIT)
        .arg("-C")
        .arg(repo)
        .args(args)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .expect("run git");
    assert!(status.success(), "git {args:?} failed");
}

fn init_git_repo_with_clean_worktree(
    home: &Path,
    wt_name: &str,
    branch: &str,
) -> (PathBuf, PathBuf) {
    let repo = home.join("devv/repo");
    std::fs::create_dir_all(&repo).expect("create repo dir");
    run_git(&repo, &["init", "-q", "-b", "main"]);
    run_git(
        &repo,
        &[
            "-c",
            "user.email=t@t",
            "-c",
            "user.name=t",
            "commit",
            "-q",
            "--allow-empty",
            "-m",
            "init",
        ],
    );
    let wt_rel = format!("../{wt_name}");
    run_git(&repo, &["worktree", "add", "-q", &wt_rel, "-b", branch]);
    let wt_path = home.join("devv").join(wt_name);
    (repo, wt_path)
}

fn touch_old(paths: &[&Path]) {
    let mut cmd = Command::new("/usr/bin/touch");
    cmd.args(["-t", "202001010000"]);
    for p in paths {
        cmd.arg(p);
    }
    let status = cmd.status().expect("run touch");
    assert!(status.success(), "touch failed");
}

fn overview_shows_cards_and_opens_each_page(ui: &mut Ui) {
    ui.update(|s| {
        populate_full_sample(s);
        s.go(Page::Overview);
    });
    for key in [
        "card-cpu",
        "card-memory",
        "card-gpu",
        "card-disk",
        "card-network",
        "card-energy",
        "overview-clean-btn",
    ] {
        assert!(ui.shown(key), "{key} should be shown on overview");
    }
    let tree = ui.driver.tree(None);
    for text in ["Memory by Type", "Memory by App", "Energy by App"] {
        assert!(
            tree.contains(&format!("\"{text}\"")),
            "missing {text} on overview"
        );
    }
    ui.shot("overview");
    for (card, expected) in [
        ("card-cpu", Page::Cpu),
        ("card-memory", Page::Memory),
        ("card-gpu", Page::Gpu),
        ("card-disk", Page::Disk),
        ("card-network", Page::Network),
        ("card-energy", Page::Energy),
    ] {
        ui.click_scrolled(card);
        assert_eq!(ui.page(), expected, "clicking {card}");
        ui.click("nav-overview");
        assert_eq!(ui.page(), Page::Overview);
    }
}

fn sidebar_buttons_and_shortcuts_switch_pages(ui: &mut Ui) {
    for &page in &Page::ALL {
        let key = format!("nav-{}", page.id());
        assert!(ui.shown(&key), "{key} should be shown");
    }
    for &page in &Page::ALL {
        ui.click(&format!("nav-{}", page.id()));
        assert_eq!(ui.page(), page, "clicking nav-{}", page.id());
    }
    let window = ui.driver.window();
    ui.driver.cx().activate_window(window);
    for (i, &expected) in Page::ALL[..9].iter().enumerate() {
        let chord = format!("cmd-{}", i + 1);
        ui.driver.keyboard().key(&chord);
        ui.driver.settle();
        assert_eq!(ui.page(), expected, "shortcut {chord}");
    }
}

fn cpu_page_shows_cores_load_and_show_all_link(ui: &mut Ui) {
    ui.update(populate_full_sample);
    ui.click("nav-cpu");
    assert!(ui.shown("cpu-chart"));
    assert!(ui.shown("show-all-cpu"));
    let tree = ui.driver.tree(None);
    for text in [
        "Performance Cores",
        "Efficiency Cores",
        "Temperature",
        "Activity",
        "54 °C",
        "hottest 68 °C",
    ] {
        assert!(tree.contains(&format!("\"{text}\"")), "missing {text}");
    }
    ui.shot("cpu");
    ui.click_scrolled("show-all-cpu");
    let (page, show, sort, reversed) = ui
        .state
        .update(ui.driver.cx(), |s, _| (s.page, s.show, s.sort, s.reversed));
    assert_eq!(page, Page::Processes);
    assert_eq!(show, Show::All);
    assert_eq!(sort, Sort::Cpu);
    assert!(!reversed);
}

fn memory_page_shows_pressure_swap_and_treemap(ui: &mut Ui) {
    ui.update(populate_full_sample);
    ui.click("nav-memory");
    assert!(ui.shown("mem-chart"));
    assert!(ui.shown("show-all-memory"));
    let tree = ui.driver.tree(None);
    for text in [
        "Elevated",
        "Memory by Type",
        "Pressure",
        "Swap",
        "Memory by App",
        "Page-ins",
        "Swap-outs",
    ] {
        assert!(tree.contains(&format!("\"{text}\"")), "missing {text}");
    }
    ui.shot("memory");
}

fn gpu_page_shows_engines_and_about(ui: &mut Ui) {
    let probed = iokit::gpu();
    if probed.found {
        assert!(probed.device.is_finite());
    }
    ui.update(populate_full_sample);
    ui.click("nav-gpu");
    assert!(ui.shown("gpu-chart"));
    let tree = ui.driver.tree(None);
    for text in ["Engines", "About", "Renderer", "Tiler", "Memory", "Peak"] {
        assert!(tree.contains(&format!("\"{text}\"")), "missing {text}");
    }
    ui.shot("gpu");
}

fn disk_page_shows_volume_map_and_metadata(ui: &mut Ui) {
    ui.update(populate_full_sample);
    ui.click("nav-disk");
    assert!(ui.shown("disk-chart"));
    assert!(ui.shown("volume-disk-map"));
    assert!(ui.shown("show-all-disk"));
    let tree = ui.driver.tree(None);
    for text in ["Format", "Device", "APFS", "disk3s1"] {
        assert!(tree.contains(&format!("\"{text}\"")), "missing {text}");
    }
    ui.shot("disk");
}

fn network_sums_non_loopback_and_shows_page(ui: &mut Ui) {
    const N: usize = 160;
    const IFF_UP: i32 = 0x1;
    const IFF_LOOPBACK: i32 = 0x8;
    let mut buf = [0u8; 3 * N];
    write_ifinfo(&mut buf[0..N], IFF_UP, 1000, 10);
    write_ifinfo(&mut buf[N..2 * N], IFF_UP | IFF_LOOPBACK, 5000, 50);
    write_ifinfo(&mut buf[2 * N..3 * N], 0, 7000, 70);
    let got = metrics::sum_interfaces(&buf);
    assert_eq!(got.in_bytes, 1000);
    assert_eq!(got.out_bytes, 10);

    ui.update(populate_full_sample);
    ui.click("nav-network");
    assert!(ui.shown("net-chart"));
    let tree = ui.driver.tree(None);
    for text in ["en0", "192.168.1.42", "en1", "10.0.0.5"] {
        assert!(tree.contains(&format!("\"{text}\"")), "missing {text}");
    }
    assert!(!tree.contains("\"lo0\""));
    assert!(!tree.contains("\"127.0.0.1\""));
    ui.shot("network");
}

fn energy_page_shows_temps_awake_and_power(ui: &mut Ui) {
    ui.update(populate_full_sample);
    ui.click("nav-energy");
    assert!(ui.shown("power-chart"));
    assert!(ui.shown("awake-245"));
    let tree = ui.driver.tree(None);
    for text in [
        "Energy by App",
        "Temperatures",
        "Keeping Awake",
        "Power Source",
        "Thermal state",
        "Nominal",
        "Video playback",
        "Display",
        "And 1 system services for a moment.",
        "82% · Charging",
    ] {
        assert!(tree.contains(&format!("\"{text}\"")), "missing {text}");
    }
    ui.shot("energy");
}

fn history_range_switches_axis_and_filters(ui: &mut Ui) {
    assert_eq!(Range::M1.seconds(), 60.0);
    assert_eq!(Range::M5.seconds(), 300.0);
    assert_eq!(Range::M15.seconds(), 900.0);
    assert_eq!(Range::H1.seconds(), 3600.0);

    ui.update(|s| {
        populate_full_sample(s);
        let mut h = metrics::History::default();
        for i in 0..=360 {
            let t = (i * 10) as f64;
            let recent = t >= 3540.0;
            h.push(Sample {
                t,
                cpu_user: if recent { 60.0 } else { 10.0 },
                cpu_system: if recent { 20.0 } else { 5.0 },
                gpu: if recent {
                    20.0
                } else if (t - 1800.0).abs() < 1.0 {
                    95.0
                } else {
                    15.0
                },
                ..Sample::default()
            });
        }
        assert_eq!(h.average(3540.0, |x| x.cpu_user), 60.0);
        assert!(h.average(0.0, |x| x.cpu_user) < 15.0);
        assert_eq!(h.peak(3540.0, |x| x.gpu), 20.0);
        assert_eq!(h.peak(0.0, |x| x.gpu), 95.0);
        s.metrics.history = h;
    });

    ui.click("nav-cpu");
    assert!(ui.driver.anchor("range").is_some());
    // Drive all four segments via `set range N` because headless `click_unseen` calls
    // `-[NSSegmentedControl performClick:nil]` without coordinates.
    for (idx, expected, tick0, tick1) in [
        (0usize, Range::M1, "-60s", "-45s"),
        (1usize, Range::M5, "-5m", "-4m"),
        (2usize, Range::M15, "-15m", "-11m"),
        (3usize, Range::H1, "-60m", "-45m"),
    ] {
        ui.driver.command(&format!("set range {idx}"));
        ui.driver.settle();
        let range = ui.state.update(ui.driver.cx(), |s, _| s.range);
        assert_eq!(range, expected, "range index {idx}");
        let tree = ui.driver.tree(None);
        assert!(tree.contains(&format!("\"{tick0}\"")), "missing {tick0}");
        assert!(tree.contains(&format!("\"{tick1}\"")), "missing {tick1}");
    }

    let mut bg = State::held(Vec::new(), procs::own_uid());
    bg.page = Page::Overview;
    bg.live = true;
    bg.sampler = Sampler::init("/");
    bg.set_hidden(true);
    bg.heartbeat_at(100.0);
    assert_eq!(bg.sampler.samples, 1);
    bg.heartbeat_at(105.0);
    assert_eq!(bg.sampler.samples, 1);
    bg.heartbeat_at(110.0);
    assert_eq!(bg.sampler.samples, 2);
    bg.heartbeat_at(120.0);
    assert_eq!(bg.sampler.samples, 3);
    assert_eq!(bg.metrics.history.len(), 2);
}

fn fuzzy_search_ranks_tolerates_typos_and_learns(ui: &mut Ui) {
    let assert_ranked = |query: &str, items: &[&str]| {
        for pair in items.windows(2) {
            let a = fuzzy::score(query, pair[0]).expect("first should match");
            let b = fuzzy::score(query, pair[1]).expect("second should match");
            assert!(a > b, "{query}: {} ({a}) <= {} ({b})", pair[0], pair[1]);
        }
    };
    assert_ranked(
        "mon",
        &["Monitor", "Activity Monitor", "Mail One", "Lemonade"],
    );
    assert_ranked("act", &["Activity Monitor", "Contacts", "Raycast"]);
    assert_ranked("vsc", &["Visual Studio Code", "Movies Scanner"]);
    assert_ranked(
        "chrome",
        &["Chrome", "Google Chrome", "Google Chrome Helper (Renderer)"],
    );
    assert!(fuzzy::score("SAFARI", "Safari").is_some());
    assert_ranked("wk", &["WebKit", "awkward"]);
    let exact = fuzzy::score("safari", "Safari").expect("exact match");
    let typo = fuzzy::score("safri", "Safari").expect("typo match");
    assert!(typo < exact, "typo {typo} should rank below exact {exact}");
    assert!(fuzzy::score("sfaari", "Safari").is_some());
    assert_ranked("notes", &["Notes", "Nodes"]);
    assert_eq!(fuzzy::score("", "Finder"), Some(0));
    assert_eq!(fuzzy::score("a", ""), None);

    ui.driver.command("set search safri");
    ui.driver.settle();
    assert_eq!(ui.order(), ["Safari"]);

    let tmp = TempDir::new("fuzzy");
    let twin_a = tmp.path().join("Twin A.app");
    let twin_b = tmp.path().join("Twin B.app");
    std::fs::create_dir_all(&twin_a).expect("create Twin A");
    std::fs::create_dir_all(&twin_b).expect("create Twin B");
    let twin_a_s = twin_a.to_string_lossy().into_owned();
    let twin_b_s = twin_b.to_string_lossy().into_owned();

    let items = vec![
        Proc {
            pid: 10,
            uid: ME,
            name: "twin".into(),
            bundle: twin_a_s.clone(),
            memory: 100,
            known: true,
            ..Proc::default()
        },
        Proc {
            pid: 11,
            uid: ME,
            name: "twin".into(),
            bundle: twin_b_s.clone(),
            memory: 90,
            known: true,
            ..Proc::default()
        },
    ];
    let opts = Options {
        show: Show::All,
        sort: Sort::Memory,
        reversed: false,
        query: "twin".into(),
        uid: ME,
    };
    let empty = std::collections::HashSet::new();
    let plain = Table::build(&items, &opts, &empty);
    assert_eq!(
        plain
            .groups
            .iter()
            .map(|g| g.name.as_str())
            .collect::<Vec<_>>(),
        ["Twin A", "Twin B"]
    );

    let mut ledger = Ledger::new(tmp.path());
    ledger.record(&twin_a_s, 10_000);
    ledger.record(&twin_b_s, 10_000);
    ledger.pick(&twin_b_s);
    ledger.pick(&twin_b_s);
    ledger.save().expect("save usage ledger");

    let mut reloaded = Ledger::new(tmp.path());
    reloaded.load();
    assert!(reloaded.boost(&twin_b_s, 10_000) > reloaded.boost(&twin_a_s, 10_000));
    let ranked = Table::build_ranked(&items, &opts, &empty, Some(&reloaded), 10_000);
    assert_eq!(
        ranked
            .groups
            .iter()
            .map(|g| g.name.as_str())
            .collect::<Vec<_>>(),
        ["Twin B", "Twin A"]
    );
}

fn quit_process_refuses_confirms_and_quits_child(ui: &mut Ui) {
    SENT_SIGNALS
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .clear();

    let mut child = ChildGuard(Some(
        Command::new("/bin/sleep")
            .arg("60")
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .expect("spawn sleep"),
    ));
    let child_pid = child.pid();
    let exec_deadline = Instant::now() + Duration::from_secs(2);
    while !procs::path(child_pid).ends_with("/sleep") && Instant::now() < exec_deadline {
        std::thread::sleep(Duration::from_millis(10));
    }
    let my_uid = procs::own_uid();

    let mut sampler = Sampler {
        self_pid: procs::own_pid(),
        uid: my_uid,
        procs: vec![
            Proc {
                pid: procs::own_pid(),
                uid: my_uid,
                ..Proc::default()
            },
            Proc {
                pid: 1,
                uid: my_uid.wrapping_add(1),
                ..Proc::default()
            },
            Proc {
                pid: 200,
                uid: my_uid,
                bundle: "/System/Library/CoreServices/loginwindow.app".into(),
                ..Proc::default()
            },
        ],
        ..Sampler::default()
    };
    assert_eq!(
        sampler.quit(sampler.self_pid, Signal::Quit, record_signal),
        Err(QuitError::Itself)
    );
    assert_eq!(
        sampler.quit(1, Signal::Force, record_signal),
        Err(QuitError::NotYours)
    );
    assert_eq!(
        sampler.quit(200, Signal::Quit, record_signal),
        Err(QuitError::Protected)
    );
    let ru = procs::rusage(child_pid).expect("rusage for spawned sleep");
    sampler.procs.push(Proc {
        pid: child_pid,
        uid: my_uid,
        name: "sleep".into(),
        start: ru.start,
        uuid: ru.uuid,
        known: true,
        ..Proc::default()
    });
    sampler.insert_cache_for_test(
        child_pid,
        ru.start.wrapping_add(1),
        [0u8; 16],
        procs::own_pid(),
    );
    assert_eq!(
        sampler.quit(child_pid, Signal::Quit, record_signal),
        Err(QuitError::Gone)
    );
    assert!(
        SENT_SIGNALS
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .is_empty()
    );

    ui.update(|s| {
        s.send_kill = record_signal;
        s.terminate_app = never_terminate;
        s.alive_fn = always_dead;
    });
    ui.click(&id("Zed"));
    ui.click("quit-btn");
    assert!(ui.shown("dialog-quit"));
    assert!(ui.driver.tree(None).contains("Quit Zed?"));
    assert!(
        SENT_SIGNALS
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .is_empty()
    );
    ui.click("dialog-cancel");
    assert!(!ui.shown("dialog-quit"));
    assert!(
        SENT_SIGNALS
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .is_empty()
    );
    ui.click("force-quit-btn");
    assert!(ui.shown("dialog-quit"));
    assert!(ui.driver.tree(None).contains("Force quit Zed?"));
    ui.click("dialog-ok");
    assert!(!ui.shown("dialog-quit"));
    assert_eq!(
        *SENT_SIGNALS.lock().unwrap_or_else(PoisonError::into_inner),
        vec![(400, libc::SIGKILL)]
    );

    let sleep_proc = Proc {
        pid: child_pid,
        uid: my_uid,
        name: "sleep".into(),
        start: ru.start,
        uuid: ru.uuid,
        known: true,
        ..Proc::default()
    };
    let mut real_state = State::held(vec![sleep_proc], my_uid);
    real_state.send_kill = procs::send_kill;
    real_state.terminate_app = never_terminate;
    real_state.alive_fn = procs::alive;
    real_state
        .sampler
        .insert_cache_for_test(child_pid, ru.start, ru.uuid, procs::own_pid());
    with_state(ui, real_state, |sub| {
        sub.click(&group_id("sleep"));
        sub.click("quit-btn");
        assert!(sub.shown("dialog-quit"));
        sub.click("dialog-ok");
    });
    assert!(
        child.wait_exit(Duration::from_secs(5)),
        "spawned sleep did not exit after quit"
    );
}

fn thread_counts_only_read_on_thread_pages(ui: &mut Ui) {
    let mut state = State::held(Vec::new(), procs::own_uid());
    state.page = Page::Overview;
    state.live = true;
    state.sampler = Sampler::init("/");
    with_state(ui, state, |sub| {
        let own = procs::own_pid();
        sub.update(move |s| {
            s.sample_at(0.0);
            assert!(!s.sampler.count_threads);
            assert_eq!(s.sampler.thread_reads, 0);
            assert_eq!(s.sampler.find(own).expect("own proc").threads, 0);

            s.go(Page::Memory);
            s.sample_at(2.0);
            assert!(!s.sampler.count_threads);
            assert_eq!(s.sampler.thread_reads, 0);

            s.go(Page::Processes);
            s.tick_at(2.5);
            assert!(s.sampler.count_threads);
            assert!(s.sampler.thread_reads > 0);
            assert!(s.sampler.find(own).expect("own proc").threads > 0);

            let before = s.sampler.samples;
            s.go(Page::Cpu);
            assert!(s.shows_threads());
            s.tick_at(2.6);
            assert_eq!(s.sampler.samples, before);
        });
    });
}

fn apps_page_parses_bundles_sorts_and_searches(ui: &mut Ui) {
    let tmp = TempDir::new("apps");
    let apps_dir = tmp.path().join("Apps");
    std::fs::create_dir_all(&apps_dir).expect("create Apps dir");

    let alpha = write_fake_app(
        &apps_dir,
        "Alpha.app",
        &xml_plist(Some("Alpha App"), "AlphaFallback", "1.2.3", "alpha"),
        "alpha",
        &macho_header_64(CPU_ARM64),
        4 * 1024,
        false,
    );
    let bravo = write_fake_app(
        &apps_dir,
        "Bravo.app",
        &build_bplist(&[
            ("CFBundleName", "Bravo App"),
            ("CFBundleShortVersionString", "2.0.0"),
            ("CFBundleExecutable", "bravo"),
        ]),
        "bravo",
        &macho_header_64(CPU_X86_64),
        128 * 1024,
        true,
    );
    write_fake_app(
        &apps_dir,
        "Charlie.app",
        &xml_plist(None, "Charlie App", "0.9.0", "charlie"),
        "charlie",
        &fat_header_bytes(&[CPU_ARM64, CPU_X86_64]),
        32 * 1024,
        false,
    );

    let mut ledger = Ledger::new(tmp.path());
    ledger.record(&alpha.to_string_lossy(), FIXED_NOW - 3 * 86_400);
    ledger.record(&bravo.to_string_lossy(), FIXED_NOW - 60);
    ledger.save().expect("save ledger");

    let mut state = State::held(Vec::new(), ME).with_paths(
        tmp.path().to_path_buf(),
        PathBuf::new(),
        vec![apps_dir],
    );
    state.now_fn = fixed_now;
    state.usage.load();
    state.load_apps_sync();
    assert_eq!(state.apps.len(), 3);
    assert_eq!(state.apps[0].kind, AppKind::Apple);
    assert_eq!(state.apps[1].kind, AppKind::Intel);
    assert!(state.apps[1].app_store);
    assert_eq!(state.apps[2].kind, AppKind::Universal);

    with_state(ui, state, |sub| {
        sub.click("nav-apps");
        let tree = sub.driver.tree(None);
        for text in [
            "Alpha App",
            "Bravo App",
            "Charlie App",
            "Apple silicon",
            "Intel",
            "Universal",
            "App Store",
            "Other",
            "3 days ago",
            "1 min ago",
        ] {
            assert!(tree.contains(&format!("\"{text}\"")), "missing {text}");
        }
        sub.shot("apps");

        let all = ["Alpha App", "Bravo App", "Charlie App"];
        assert_eq!(sub.app_order(&all), all);
        for (sort, expected) in [
            (AppSort::Name, ["Charlie App", "Bravo App", "Alpha App"]),
            (AppSort::Version, ["Charlie App", "Alpha App", "Bravo App"]),
            (AppSort::Size, ["Bravo App", "Charlie App", "Alpha App"]),
            (AppSort::Kind, ["Alpha App", "Bravo App", "Charlie App"]),
            (AppSort::Opened, ["Bravo App", "Alpha App", "Charlie App"]),
            (AppSort::Source, ["Bravo App", "Alpha App", "Charlie App"]),
        ] {
            sub.click(&format!("app-sort-{}", sort.id()));
            assert_eq!(sub.app_order(&all), expected, "sorted by {}", sort.id());
        }
        sub.click("app-sort-source");
        assert_eq!(
            sub.app_order(&all),
            ["Alpha App", "Charlie App", "Bravo App"],
            "source reversed"
        );

        sub.driver.command("set app-search brav");
        sub.driver.settle();
        assert_eq!(sub.app_order(&all), ["Bravo App"]);
    });
}

fn uninstall_confirms_trashes_closed_and_refuses_open(ui: &mut Ui) {
    TRASHED
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .clear();
    let tmp = TempDir::new("uninstall");
    let apps_dir = tmp.path().join("Apps");
    std::fs::create_dir_all(&apps_dir).expect("create Apps dir");

    write_fake_app(
        &apps_dir,
        "ClosedApp.app",
        &xml_plist(None, "ClosedApp", "1.0.0", "fake"),
        "fake",
        &macho_header_64(CPU_ARM64),
        4096,
        false,
    );
    let open_path = write_fake_app(
        &apps_dir,
        "OpenApp.app",
        &xml_plist(None, "OpenApp", "1.0.0", "fake"),
        "fake",
        &macho_header_64(CPU_ARM64),
        4096,
        false,
    );

    let running = vec![Proc {
        pid: 9001,
        uid: ME,
        name: "OpenApp".into(),
        bundle: open_path.to_string_lossy().into_owned(),
        known: true,
        ..Proc::default()
    }];
    let mut state = State::held(running, ME).with_paths(
        tmp.path().to_path_buf(),
        PathBuf::new(),
        vec![apps_dir],
    );
    state.trash_fn = record_trash;
    state.load_apps_sync();

    with_state(ui, state, |sub| {
        sub.click("nav-apps");
        let closed_idx = sub.app_index("ClosedApp");
        sub.click(&format!("app-{closed_idx}"));
        sub.click("apps-uninstall");
        assert!(sub.shown("dialog-uninstall"));
        assert!(
            TRASHED
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .is_empty()
        );
        sub.click("dialog-ok");
        assert!(!sub.shown("dialog-uninstall"));
        {
            let trashed = TRASHED.lock().unwrap_or_else(PoisonError::into_inner);
            assert_eq!(trashed.len(), 1);
            assert!(trashed[0].ends_with("ClosedApp.app"));
        }
        assert!(!sub.driver.tree(None).contains("\"ClosedApp\""));

        let open_idx = sub.app_index("OpenApp");
        sub.click(&format!("app-{open_idx}"));
        sub.click("apps-uninstall");
        assert!(sub.shown("dialog-uninstall"));
        sub.click("dialog-ok");
        {
            let trashed = TRASHED.lock().unwrap_or_else(PoisonError::into_inner);
            assert_eq!(trashed.len(), 1);
        }
        assert!(sub.driver.tree(None).contains("\"OpenApp is open\""));
    });
}

fn cleanup_scan_streams_reuses_cache_and_cancels(ui: &mut Ui) {
    let tmp = TempDir::new("clean_scan");
    let home = tmp.path().join("home");
    let tmpdir = tmp.path().join("tmp");
    let vendor = home.join("Library/Caches/com.vendor.big");
    let apple = home.join("Library/Caches/com.apple.kept");
    let logs = home.join("Library/Logs");
    let downloads = home.join("Downloads");
    for d in [&vendor, &apple, &logs, &downloads, &tmpdir] {
        std::fs::create_dir_all(d).expect("create scan fixture dir");
    }
    std::fs::write(vendor.join("blob"), vec![0xa5u8; 40 * 4096]).expect("write vendor cache");
    std::fs::write(apple.join("blob"), vec![0xa5u8; 4096]).expect("write apple cache");
    std::fs::write(logs.join("app.log"), vec![0xa5u8; 4096]).expect("write log");
    let stale = tmpdir.join("stale.log");
    std::fs::write(&stale, vec![0xa5u8; 4096]).expect("write stale temp");
    touch_old(&[&stale]);
    std::fs::write(tmpdir.join("fresh.log"), vec![0xa5u8; 4096]).expect("write fresh temp");
    std::fs::write(downloads.join("Setup.dmg"), vec![0xa5u8; 4096]).expect("write dmg");
    std::fs::write(downloads.join("notes.txt"), vec![0xa5u8; 4096]).expect("write notes");

    // Verify step-by-step category emission deterministically on the worker.
    let mut probe = Cleaner::new(&home, &tmpdir);
    let (env, stop, old_cache) = probe.prepare_scan();
    let steps = Arc::new(Mutex::new(Vec::new()));
    let steps_cb = Arc::clone(&steps);
    let (_cache, first_listed, cancelled) =
        Cleaner::run_scan_worker(env, old_cache, stop, move |idx, _, _| {
            steps_cb
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .push(idx);
        });
    assert!(!cancelled);
    assert!(first_listed > 0);
    assert_eq!(
        *steps.lock().unwrap_or_else(PoisonError::into_inner),
        vec![0, 1, 2, 3, 4, 5, 6, 7]
    );

    // Verify cancellation stops the worker cleanly with `cancelled == true`.
    let mut cancelling = Cleaner::new(&home, &tmpdir);
    let (env, stop, old_cache) = cancelling.prepare_scan();
    cancelling.cancel();
    let (c_cache, c_listed, c_cancelled) =
        Cleaner::run_scan_worker(env, old_cache, stop, |_, _, _| {});
    assert!(c_cancelled);
    cancelling.finish_scan(c_cache, c_listed, 0, fixed_now(), c_cancelled);
    assert!(cancelling.cancelled);
    assert!(!cancelling.scanned);
    assert_eq!(cancelling.phase, CleanPhase::Idle);

    // Drive the live async channel scan via the UI and repeat via `cmd-r`.
    let state = State::held(Vec::new(), ME).with_paths(home, tmpdir, Vec::new());
    with_state(ui, state, |sub| {
        sub.click("nav-cleanup");
        sub.click("clean-scan");
        let deadline = Instant::now() + Duration::from_secs(10);
        loop {
            sub.driver.settle();
            let done = sub.state.update(sub.driver.cx(), |s, _| {
                s.cleaner.scanned
                    && s.cleaner.phase == CleanPhase::Idle
                    && s.cleaner.cats.iter().all(|c| c.measured)
            });
            if done {
                break;
            }
            assert!(Instant::now() < deadline, "cleanup scan timed out");
            std::thread::sleep(Duration::from_millis(10));
        }
        let listed = sub.state.update(sub.driver.cx(), |s, _| {
            let caches = &s.cleaner.cats[CleanKind::Caches as usize];
            assert_eq!(caches.items().len(), 1);
            assert!(caches.items()[0].path.ends_with("com.vendor.big"));
            let temp = &s.cleaner.cats[CleanKind::Temporary as usize];
            assert_eq!(temp.items().len(), 1);
            assert!(temp.items()[0].path.ends_with("stale.log"));
            let installers = &s.cleaner.cats[CleanKind::Installers as usize];
            assert_eq!(installers.items().len(), 1);
            assert!(installers.items()[0].path.ends_with("Setup.dmg"));
            s.cleaner.listed
        });
        assert!(listed > 0);
        sub.click("cat-toggle-caches");
        assert!(sub.driver.tree(None).contains("\"com.vendor.big\""));
        sub.shot("cleanup");

        sub.update(|s| s.cleaner.listed = u64::MAX);
        let window = sub.driver.window();
        sub.driver.cx().activate_window(window);
        sub.driver.keyboard().key("cmd-r");
        let deadline = Instant::now() + Duration::from_secs(10);
        loop {
            sub.driver.settle();
            let (idle, scanned, listed) = sub.state.update(sub.driver.cx(), |s, _| {
                (
                    s.cleaner.phase == CleanPhase::Idle,
                    s.cleaner.scanned,
                    s.cleaner.listed,
                )
            });
            if idle && scanned && listed != u64::MAX {
                assert_eq!(listed, 0, "repeat scan should reuse walk::Cache");
                break;
            }
            assert!(Instant::now() < deadline, "repeat scan timed out");
            std::thread::sleep(Duration::from_millis(10));
        }
    });
}

fn cleanup_run_rechecks_spares_fresh_and_dirty(ui: &mut Ui) {
    TRASHED
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .clear();
    let tmp = TempDir::new("clean_run");
    let home = tmp.path().join("home");
    let tmpdir = tmp.path().join("tmp");
    let vendor = home.join("Library/Caches/com.vendor.big");
    let old_dir = tmpdir.join("old_dir");
    let inner_dir = old_dir.join("inner");
    let inner_file = inner_dir.join("file");
    std::fs::create_dir_all(&vendor).expect("create vendor cache dir");
    std::fs::create_dir_all(&inner_dir).expect("create old temp dir");
    std::fs::write(vendor.join("blob"), vec![0xa5u8; 40 * 4096]).expect("write cache blob");
    std::fs::write(&inner_file, vec![0xa5u8; 4096]).expect("write old temp file");
    touch_old(&[&inner_file, &inner_dir, &old_dir]);

    let (_repo, clean_wt) = init_git_repo_with_clean_worktree(&home, "spare_wt", "wt-spare");
    std::fs::write(clean_wt.join("tracked.bin"), vec![0xa5u8; 8 * 4096]).expect("write wt file");
    run_git(&clean_wt, &["add", "tracked.bin"]);
    run_git(
        &clean_wt,
        &[
            "-c",
            "user.email=t@t",
            "-c",
            "user.name=t",
            "commit",
            "-q",
            "-m",
            "data",
        ],
    );

    let mut state = State::held(Vec::new(), ME).with_paths(home, tmpdir, Vec::new());
    state.trash_fn = record_trash;
    state.scan_sync();
    state.cleaner.cats[CleanKind::Developer as usize].selected = true;
    assert_eq!(
        state.cleaner.cats[CleanKind::Caches as usize].items().len(),
        1
    );
    assert_eq!(
        state.cleaner.cats[CleanKind::Temporary as usize]
            .items()
            .len(),
        1
    );
    assert_eq!(
        state.cleaner.cats[CleanKind::Developer as usize]
            .items()
            .len(),
        1
    );
    let total_before = state.cleaner.total();

    with_state(ui, state, |sub| {
        sub.click("nav-cleanup");
        sub.click("clean-run");
        assert!(sub.shown("dialog-clean"));
        assert!(
            TRASHED
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .is_empty()
        );
        assert!(clean_wt.exists());

        // Mutate temp dir and worktree after dialog opened so recheck must spare both.
        std::fs::write(&inner_file, b"freshened now").expect("rewrite temp file");
        std::fs::write(clean_wt.join("dirty.txt"), b"untracked").expect("dirty worktree");

        sub.click("dialog-ok");
        let deadline = Instant::now() + Duration::from_secs(10);
        loop {
            sub.driver.settle();
            let done = sub.state.update(sub.driver.cx(), |s, _| {
                !s.toasts.is_empty() && s.cleaner.phase == CleanPhase::Idle && s.cleaner.scanned
            });
            if done {
                break;
            }
            assert!(Instant::now() < deadline, "clean and rescan timed out");
            std::thread::sleep(Duration::from_millis(10));
        }

        let trashed = TRASHED.lock().unwrap_or_else(PoisonError::into_inner);
        assert!(
            trashed.iter().any(|p| p.ends_with("com.vendor.big")),
            "vendor cache should be trashed: {trashed:?}"
        );
        assert!(
            !trashed.iter().any(|p| p.ends_with("old_dir")),
            "freshened temp dir should be spared: {trashed:?}"
        );
        drop(trashed);
        assert!(clean_wt.exists(), "dirty worktree must be spared");

        let (toast_title, temp_left, dev_left, total_after) =
            sub.state.update(sub.driver.cx(), |s, _| {
                (
                    s.toasts[0].title.clone(),
                    s.cleaner.cats[CleanKind::Temporary as usize].items().len(),
                    s.cleaner.cats[CleanKind::Developer as usize].items().len(),
                    s.cleaner.total(),
                )
            });
        assert_eq!(toast_title, "Cleaned, with some left");
        assert_eq!(temp_left, 0);
        assert_eq!(dev_left, 0);
        assert!(total_after < total_before);
    });
}

fn worktrees_finds_only_clean_and_keeps_branch(_ui: &mut Ui) {
    let tmp = TempDir::new("worktrees");
    let (repo, clean) = init_git_repo_with_clean_worktree(tmp.path(), "clean", "wt-clean");
    run_git(
        &repo,
        &["worktree", "add", "-q", "../dirty", "-b", "wt-dirty"],
    );
    std::fs::write(tmp.path().join("devv/dirty/new.txt"), b"x").expect("dirty wt");
    run_git(
        &repo,
        &["worktree", "add", "-q", "../locked", "-b", "wt-locked"],
    );
    run_git(&repo, &["worktree", "lock", "../locked"]);

    let found = worktree::find(tmp.path());
    assert_eq!(found.len(), 1);
    assert!(found[0].path.ends_with("devv/clean"));
    assert!(found[0].repo.ends_with("devv/repo"));
    assert!(worktree::remove(&found[0].repo, &found[0].path));
    assert!(!clean.exists());
    run_git(
        &repo,
        &["rev-parse", "-q", "--verify", "refs/heads/wt-clean"],
    );
}

fn disk_access_checks_tcc_anchor_drag_and_button(ui: &mut Ui) {
    let mut tmp = TempDir::new("fda");
    assert!(!fda::granted(tmp.path()));
    let tcc_dir = tmp.path().join("Library/Application Support/com.apple.TCC");
    std::fs::create_dir_all(&tcc_dir).expect("create TCC dir");
    std::fs::write(tcc_dir.join("TCC.db"), b"x").expect("write TCC.db");
    assert!(fda::granted(tmp.path()));

    let screen = fda::CGRect {
        origin: fda::CGPoint { x: 0.0, y: 25.0 },
        size: fda::CGSize {
            width: 1440.0,
            height: 875.0,
        },
    };
    let settings = fda::CGRect {
        origin: fda::CGPoint { x: 400.0, y: 300.0 },
        size: fda::CGSize {
            width: 700.0,
            height: 500.0,
        },
    };
    let inside = |r: fda::CGRect| {
        assert!(r.origin.x > screen.origin.x && r.origin.y > screen.origin.y);
        assert!(r.origin.x + r.size.width < screen.origin.x + screen.size.width);
        assert!(r.origin.y + r.size.height < screen.origin.y + screen.size.height);
    };
    let under = fda::anchor(Some(settings), screen);
    assert_eq!(
        under.origin.x + under.size.width / 2.0,
        settings.origin.x + settings.size.width / 2.0
    );
    assert!(under.origin.y < settings.origin.y);
    assert!(under.origin.y + under.size.height > settings.origin.y);
    inside(under);

    let alone = fda::anchor(None, screen);
    assert_eq!(
        alone.origin.x + alone.size.width / 2.0,
        screen.origin.x + screen.size.width / 2.0
    );
    assert!(alone.origin.y - screen.origin.y < screen.size.height / 4.0);
    inside(alone);

    let clamped = fda::anchor(
        Some(fda::CGRect {
            origin: fda::CGPoint { x: 1300.0, y: 0.0 },
            size: fda::CGSize {
                width: 300.0,
                height: 60.0,
            },
        }),
        screen,
    );
    inside(clamped);

    let url = fda::dragging_item_url("/Applications/Safari.app");
    assert!(
        url.starts_with("file://") && url.contains("Safari.app"),
        "url: {url}"
    );
    assert_ne!(fda::drag_mask() & 1, 0);

    let home = tmp.path().join("home");
    let downloads = home.join("Downloads");
    std::fs::create_dir_all(&downloads).expect("create Downloads dir");
    tmp.restore_mode(downloads.clone());
    chmod(&downloads, 0o000);

    ACCESS_ASKED.store(0, Ordering::Relaxed);
    let mut state = State::held(Vec::new(), ME).with_paths(home, PathBuf::new(), Vec::new());
    state.access_fn = Some(Box::new(|_| {
        ACCESS_ASKED.fetch_add(1, Ordering::Relaxed);
    }));
    state.scan_sync();
    with_state(ui, state, |sub| {
        sub.click("nav-cleanup");
        assert!(sub.shown("allow-fda-installers"));
        sub.click_scrolled("allow-fda-installers");
        assert_eq!(ACCESS_ASKED.load(Ordering::Relaxed), 1);
    });
}

fn about_page_hides_serial_and_opens_credit(ui: &mut Ui) {
    ui.update(populate_full_sample);
    let _ = ui.driver.opened_urls();
    ui.click("nav-about");
    assert!(!ui.driver.tree(None).contains("C02TESTSERIAL"));
    assert!(ui.shown("show-serial"));
    ui.shot("about");
    ui.click("show-serial");
    assert!(ui.shown("serial-value"));
    assert!(ui.driver.tree(None).contains("C02TESTSERIAL"));
    ui.click_scrolled("coffee-credit");
    assert!(
        ui.driver
            .opened_urls()
            .iter()
            .any(|u| u == "https://instant.coffee")
    );
}

fn hidden_idle_samples_history_without_frames(ui: &mut Ui) {
    let mut state = State::held(Vec::new(), procs::own_uid());
    state.page = Page::Overview;
    state.live = true;
    state.sampler = Sampler::init("/");
    state.set_hidden(true);

    with_state(ui, state, |sub| {
        let frames_before = sub.driver.frames_drawn();
        sub.state.update_if(sub.driver.cx(), |s, _| {
            s.heartbeat_at(100.0);
            assert_eq!(s.sampler.samples, 1);
            s.heartbeat_at(105.0);
            assert_eq!(s.sampler.samples, 1);
            s.heartbeat_at(110.0);
            assert_eq!(s.sampler.samples, 2);
            s.heartbeat_at(120.0);
            assert_eq!(s.sampler.samples, 3);
            assert_eq!(s.metrics.history.len(), 2);
            !s.hidden
        });
        sub.driver.settle();
        assert_eq!(sub.driver.frames_drawn(), frames_before);

        sub.state.update_if(sub.driver.cx(), |s, _| {
            s.heartbeat_at(130.0);
            !s.hidden
        });
        sub.driver.settle();
        assert_eq!(sub.driver.frames_drawn(), frames_before);
        let (samples, hist_len) = sub.state.update(sub.driver.cx(), |s, _| {
            (s.sampler.samples, s.metrics.history.len())
        });
        assert_eq!(samples, 4);
        assert_eq!(hist_len, 3);

        sub.update(|s| {
            s.set_hidden(false);
            s.tick_at(131.0);
            assert_eq!(s.sampler.samples, 4);
            s.tick_at(132.0);
            assert_eq!(s.sampler.samples, 5);
            assert_eq!(s.metrics.history.len(), 4);
        });
    });
}

fn check_list() {
    let cases: BTreeSet<&str> = CASES.iter().map(|(id, _)| *id).collect();
    assert_eq!(cases.len(), CASES.len(), "every case needs its own id");
    for id in TODO {
        assert!(!cases.contains(id), "{id} has a case; remove it from TODO");
    }
    println!("parity {} of {}", CASES.len(), CASES.len() + TODO.len());
    if std::env::var_os("PARITY_STRICT").is_some() {
        assert!(TODO.is_empty(), "still to port: {TODO:?}");
    }
}

fn check(cx: &mut Cx, id: &str, case: Case) {
    let state = open(cx, State::held(procs(), ME));
    let window = *cx.windows().last().expect("the test window is open");
    let mut ui = Ui {
        driver: cx.driver(window),
        state,
    };
    ui.driver.settle();
    case(&mut ui);
    println!("ok {id}");
    drop(ui);
    cx.close_window(window);
}

fn main() {
    check_list();
    coffee::run_test(
        |cx| cx.stay_open_without_windows(),
        |cx| {
            for (id, case) in CASES {
                check(cx, id, case);
            }
        },
    )
}
