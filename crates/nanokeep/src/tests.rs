use rune::{Env, Key, KeyEvent, Mods, Runtime};

use crate::groups::group_id;
use crate::sample::Proc;
use crate::state::State;
use crate::view;

const ME: u32 = 501;
const GB: u64 = 1_000_000_000;

fn proc(pid: i32, name: &str, bundle: &str, uid: u32, cpu: f32, memory: u64) -> Proc {
    Proc { pid, uid, name: name.into(), bundle: bundle.into(), user: if uid == 0 { "root".into() } else { "me".into() }, known: true, cpu, memory, threads: 4, ..Proc::default() }
}

fn runtime() -> Runtime<State> {
    let procs = vec![
        proc(245, "Safari", "/Applications/Safari.app", ME, 3.0, 9 * GB / 10),
        proc(301, "canary", "", ME, 12.0, GB / 5),
        proc(302, "canary", "", ME, 1.0, GB / 10),
        proc(400, "Zed", "/Applications/Zed.app", ME, 0.5, 3 * GB / 2),
        proc(1, "launchd", "", 0, 0.1, GB / 50),
    ];
    let mut rt = Runtime::new(State::with_procs(procs, ME, None), view::view, (1100.0, 720.0), Env::new(false, 1.0));
    rt.frame(0.0);
    rt
}

fn id(name: &str) -> String {
    match name {
        "Safari" => group_id("/Applications/Safari.app"),
        "Zed" => group_id("/Applications/Zed.app"),
        other => group_id(other),
    }
}

fn shown_order(rt: &mut Runtime<State>) -> Vec<&'static str> {
    rt.settle_all();
    rt.frame(1.0 / 60.0);
    let mut found: Vec<(f32, &'static str)> = ["Safari", "canary", "Zed", "launchd"].into_iter().filter_map(|n| rt.find(&id(n)).map(|(_, y)| (y, n))).collect();
    found.sort_by(|a, b| a.0.total_cmp(&b.0));
    found.into_iter().map(|(_, n)| n).collect()
}

#[test]
fn the_page_starts_with_my_processes_by_memory() {
    let mut rt = runtime();
    assert_eq!(shown_order(&mut rt), ["Zed", "Safari", "canary"]);
}

#[test]
fn the_first_sample_shows_the_top_of_the_list() {
    let procs: Vec<Proc> = (0..400).map(|i| proc(1000 + i, &format!("p{i:03}"), "", ME, 0.0, (400 - i as u64) * 1_000_000)).collect();
    let mut rt = Runtime::new(State::with_procs(Vec::new(), ME, None), view::view, (1100.0, 720.0), Env::new(false, 1.0));
    rt.frame(0.0);
    rt.update(move |s, _| {
        s.procs = procs;
        s.rebuild();
    });
    rt.settle_all();
    rt.frame(1.0 / 60.0);
    rt.update(|s, _| {
        for p in &mut s.procs {
            p.memory = (p.pid as u64 - 999) * 1_000_000;
        }
        s.rebuild();
    });
    rt.settle_all();
    rt.frame(2.0 / 60.0);
    let (_, y) = rt.find(&group_id("p399")).expect("the new biggest process is on screen");
    assert!(y < 200.0, "first row at y {y}");
}

#[test]
fn the_title_clears_the_traffic_lights() {
    let mut rt = runtime();
    let lights_end = rune::Chrome::DEFAULT.titlebar_inset();
    rt.set_titlebar_inset(lights_end);
    rt.settle_all();
    rt.frame(1.0 / 60.0);
    let ([x, ..], _) = rt.presented("title").expect("title");
    assert!(x >= lights_end, "title starts at x {x}, traffic lights end at {lights_end}");
}

#[test]
fn a_column_head_sorts_and_a_second_click_reverses() {
    let mut rt = runtime();
    rt.click("header/cpu");
    assert_eq!(shown_order(&mut rt), ["canary", "Safari", "Zed"]);
    rt.click("header/cpu");
    assert_eq!(shown_order(&mut rt), ["Zed", "Safari", "canary"]);
    rt.click("header/name");
    assert_eq!(shown_order(&mut rt), ["canary", "Safari", "Zed"]);
    rt.click("header/pid");
    assert_eq!(shown_order(&mut rt), ["Safari", "canary", "Zed"]);
}

#[test]
fn every_column_head_sorts_by_its_own_value() {
    let mut rt = runtime();
    rt.update(|s, _| {
        for p in &mut s.procs {
            let (threads, disk, secs, user) = match p.pid {
                245 => (20, 100.0, 50, "bob"),
                301 => (4, 9000.0, 10, "alice"),
                302 => (4, 0.0, 5, "alice"),
                _ => (2, 5000.0, 100, "aaron"),
            };
            (p.threads, p.disk_rate, p.cpu_time_ns, p.user) = (threads, disk, secs * 1_000_000_000, user.into());
        }
        s.rebuild();
    });
    let expected = [
        ("name", ["canary", "Safari", "Zed"]),
        ("cpu", ["canary", "Safari", "Zed"]),
        ("memory", ["Zed", "Safari", "canary"]),
        ("threads", ["Safari", "canary", "Zed"]),
        ("disk", ["canary", "Zed", "Safari"]),
        ("time", ["Zed", "Safari", "canary"]),
        ("pid", ["Safari", "canary", "Zed"]),
        ("user", ["Zed", "canary", "Safari"]),
    ];
    for (column, order) in expected {
        rt.click(&format!("header/{column}"));
        assert_eq!(shown_order(&mut rt), order, "sorted by {column}");
    }
}

#[test]
fn the_chevron_shows_a_group_s_members() {
    let mut rt = runtime();
    assert!(rt.find("p:301").is_none());
    assert!(rt.find(&format!("{}/name/chevron/glyph", id("Safari"))).is_none(), "a group of one has no chevron");
    rt.click(&format!("{}/name/chevron", id("canary")));
    rt.settle_all();
    rt.frame(1.0 / 60.0);
    assert!(rt.find("p:301").is_some() && rt.find("p:302").is_some());
}

#[test]
fn all_adds_other_users_processes() {
    let mut rt = runtime();
    assert!(rt.find(&id("launchd")).is_none());
    rt.click("show/segment0");
    assert!(rt.find(&id("launchd")).is_some());
}

#[test]
fn the_search_narrows_the_rows() {
    let mut rt = runtime();
    rt.click("search");
    rt.key(KeyEvent { key: Key::Text("saf".into()), mods: Mods::default() });
    rt.frame(0.1);
    assert_eq!(shown_order(&mut rt), ["Safari"]);
}
