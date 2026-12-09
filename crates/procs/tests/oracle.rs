use std::collections::HashMap;
use std::io::Write;
use std::path::Path;
use std::process::{Command, Stdio};

use nanokeep_procs::{Raw, read};

#[derive(Clone, PartialEq, Eq, Debug)]
struct PsRow {
    ppid: i32,
    uid: u32,
    ucomm: String,
}

fn ps_snapshot() -> HashMap<i32, PsRow> {
    let out = Command::new("/bin/ps").args(["-axo", "pid=,ppid=,uid=,ucomm="]).output().expect("run /bin/ps");
    assert!(out.status.success(), "ps failed");
    let mut rows = HashMap::new();
    for line in String::from_utf8_lossy(&out.stdout).lines() {
        let f: Vec<&str> = line.split_whitespace().collect();
        if f.len() < 4 {
            continue;
        }
        let (Ok(pid), Ok(ppid), Ok(uid)) = (f[0].parse(), f[1].parse(), f[2].parse()) else { continue };
        rows.insert(pid, PsRow { ppid, uid, ucomm: f[3..].join(" ") });
    }
    rows
}

fn read_by_pid() -> HashMap<i32, Raw> {
    read().expect("read processes").into_iter().map(|r| (r.pid, r)).collect()
}

#[test]
fn read_matches_ps() {
    let before = ps_snapshot();
    let rows = read_by_pid();
    let after = ps_snapshot();

    let me = rows.get(&(std::process::id() as i32));
    let complete = me.is_some_and(|r| !r.path.is_empty() && r.usage.is_some_and(|u| u.footprint > 0 && u.threads > 0));
    assert!(complete, "own process row is missing or incomplete: {me:?}");

    let mut compared = 0;
    let mut wrong = Vec::new();
    for (pid, r) in &rows {
        let (Some(b), Some(a)) = (before.get(pid), after.get(pid)) else { continue };
        if a != b {
            continue;
        }
        compared += 1;
        if r.ppid != b.ppid || r.uid != b.uid {
            wrong.push(format!("pid {pid}: ppid {} uid {}, ps says ppid {} uid {}", r.ppid, r.uid, b.ppid, b.uid));
        }
        if !b.ucomm.starts_with(&r.comm) && !r.comm.starts_with(&b.ucomm) {
            wrong.push(format!("pid {pid}: comm {:?}, ps says {:?}", r.comm, b.ucomm));
        }
    }
    assert!(wrong.is_empty(), "{} rows differ from ps:\n{}", wrong.len(), wrong.join("\n"));
    assert!(compared >= 100, "compared {compared} processes with ps, want at least 100");
}

#[derive(Debug)]
struct RefRow {
    footprint: u64,
    cpu_ns: u64,
    threads: i32,
}

fn run_reference(pids: &[i32]) -> Option<HashMap<i32, RefRow>> {
    let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/sampler_ref.swift");
    let bin = std::env::temp_dir().join(format!("nanokeep-sampler-ref-{}", std::process::id()));
    let built = match Command::new("swiftc").arg("-O").arg("-o").arg(&bin).arg(&source).output() {
        Ok(out) => out,
        Err(_) => {
            eprintln!("swiftc not found, skipping");
            return None;
        }
    };
    assert!(built.status.success(), "swiftc: {}", String::from_utf8_lossy(&built.stderr));
    let mut child = Command::new(&bin).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn().expect("run reference");
    let input: String = pids.iter().map(|p| format!("{p}\n")).collect();
    child.stdin.take().expect("stdin").write_all(input.as_bytes()).expect("write pids");
    let out = child.wait_with_output().expect("reference output");
    let _ = std::fs::remove_file(&bin);
    let mut rows = HashMap::new();
    for line in String::from_utf8_lossy(&out.stdout).lines() {
        let f: Vec<&str> = line.split('\t').collect();
        let parsed = (f.len() == 4).then(|| (f[0].parse(), f[1].parse(), f[2].parse(), f[3].parse()));
        let Some((Ok(pid), Ok(footprint), Ok(cpu_ns), Ok(threads))) = parsed else { panic!("reference line {line:?}") };
        rows.insert(pid, RefRow { footprint, cpu_ns, threads });
    }
    Some(rows)
}

fn within(v: u64, lo: u64, hi: u64, slack: f64) -> bool {
    let (lo, hi) = (lo.min(hi), lo.max(hi));
    v as f64 >= lo as f64 * (1.0 - slack) && v as f64 <= hi as f64 * (1.0 + slack)
}

#[test]
fn read_matches_swift_sampler() {
    const SLACK: f64 = 0.01;
    let first = read_by_pid();
    let pids: Vec<i32> = first.values().filter(|r| r.usage.is_some()).map(|r| r.pid).collect();
    let Some(reference) = run_reference(&pids) else { return };
    let second = read_by_pid();

    let mut compared = 0;
    let mut wrong = Vec::new();
    for (pid, want) in &reference {
        let a = first.get(pid).and_then(|r| r.usage);
        let b = second.get(pid).and_then(|r| r.usage);
        let (Some(a), Some(b)) = (a, b) else { continue };
        if a.start != b.start {
            continue;
        }
        compared += 1;
        if !within(want.cpu_ns, a.cpu_time_ns, b.cpu_time_ns, SLACK) {
            wrong.push(format!("pid {pid}: Swift cpu {} ns, Rust read {} then {}", want.cpu_ns, a.cpu_time_ns, b.cpu_time_ns));
        }
        if within(a.footprint, b.footprint, b.footprint, SLACK) && !within(want.footprint, a.footprint, b.footprint, SLACK) {
            wrong.push(format!("pid {pid}: Swift footprint {}, Rust read {} then {}", want.footprint, a.footprint, b.footprint));
        }
        if a.threads == b.threads && want.threads != a.threads {
            wrong.push(format!("pid {pid}: Swift threads {}, Rust read {} twice", want.threads, a.threads));
        }
    }
    assert!(wrong.is_empty(), "{} rows differ from the Swift sampler:\n{}", wrong.len(), wrong.join("\n"));
    assert!(compared >= 100, "compared {compared} processes with the Swift sampler, want at least 100");
}
