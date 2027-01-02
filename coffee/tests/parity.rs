use std::collections::BTreeSet;
use std::time::{Duration, Instant};

use coffee::{Cx, Driver, Entity};
use nanokeep_coffee::{groups::group_id, open, sample::Proc, state::State};

const ME: u32 = 501;
const GB: u64 = 1_000_000_000;
const NAMES: [&str; 4] = ["Safari", "canary", "Zed", "launchd"];

type Case = fn(&mut Ui);

const CASES: [(&str, Case); 7] = [
    ("my-processes", the_page_starts_with_my_processes_by_memory),
    ("sort", every_column_sorts_and_a_second_click_reverses),
    ("groups", the_chevron_shows_a_group_s_members),
    ("show-filter", all_adds_other_users_processes),
    ("search", the_search_narrows_the_rows),
    ("long-list", a_long_list_builds_only_visible_rows),
    ("live-sample", a_live_sample_reads_this_process),
];

const TODO: [&str; 20] = [
    "overview-page",
    "sidebar",
    "cpu-page",
    "memory-page",
    "gpu-page",
    "disk-page",
    "network-page",
    "energy-page",
    "history-range",
    "fuzzy-search",
    "quit-process",
    "thread-demand",
    "apps-page",
    "uninstall",
    "cleanup-scan",
    "cleanup-run",
    "worktrees",
    "disk-access",
    "about-page",
    "hidden-idle",
];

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
