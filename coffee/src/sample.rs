use std::collections::HashMap;
use std::time::Instant;

use libc::c_int;

use crate::procs::{self, QuitError, Raw, Signal};

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Proc {
    pub pid: i32,
    pub ppid: i32,
    pub uid: u32,
    pub start: u64,
    pub uuid: [u8; 16],
    pub name: String,
    pub bundle: String,
    pub user: String,
    pub known: bool,
    pub cpu: f32,
    pub memory: u64,
    pub threads: u32,
    pub disk_rate: f32,
    pub cpu_time_ns: u64,
    pub energy: f32,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct System {
    pub cpu: f32,
    pub mem_used: u64,
    pub mem_total: u64,
    pub disk_free: u64,
    pub disk_total: u64,
    pub power: f32,
    pub threads: u64,
}

#[derive(Clone, Copy)]
struct Seen {
    start: u64,
    cpu_time_ns: u64,
    disk_bytes: u64,
    energy_nj: u64,
}

#[derive(Clone, Copy)]
struct Prev {
    time_ns: u64,
    disk: u64,
    energy: u64,
}

struct Known {
    start: u64,
    uuid: [u8; 16],
    ppid: i32,
    uid: u32,
    comm: [u8; 16],
    name: String,
    bundle: String,
    user: String,
    prev: Option<Prev>,
    seen: usize,
}

pub struct Sampler {
    pub procs: Vec<Proc>,
    pub system: System,
    pub samples: usize,
    pub lookups: usize,
    pub thread_reads: usize,
    pub count_threads: bool,
    pub uid: u32,
    pub self_pid: i32,
    pub home: String,
    seen: HashMap<i32, Seen>,
    at: Option<Instant>,
    users: HashMap<u32, String>,
    cache: HashMap<i32, Known>,
    pids: Vec<c_int>,
    prev_wall: f64,
    prev_busy: u64,
    prev_all: u64,
}

impl Default for Sampler {
    fn default() -> Self {
        Self {
            procs: Vec::new(),
            system: System::default(),
            samples: 0,
            lookups: 0,
            thread_reads: 0,
            count_threads: true,
            uid: 0,
            self_pid: 0,
            home: "/".to_owned(),
            seen: HashMap::new(),
            at: None,
            users: HashMap::new(),
            cache: HashMap::new(),
            pids: Vec::new(),
            prev_wall: 0.0,
            prev_busy: 0,
            prev_all: 0,
        }
    }
}

impl Sampler {
    pub fn init(home: impl Into<String>) -> Self {
        let mem_total = crate::metrics::sysctl_int("hw.memsize").unwrap_or(0).max(0) as u64;
        Self {
            uid: procs::own_uid(),
            self_pid: procs::own_pid(),
            home: home.into(),
            system: System {
                mem_total,
                ..System::default()
            },
            ..Self::default()
        }
    }

    pub fn next(&mut self, raws: Vec<Raw>, at: Instant) -> Vec<Proc> {
        let elapsed = self
            .at
            .map(|before| at.duration_since(before).as_secs_f64())
            .filter(|&s| s > 0.0);
        let mut seen = HashMap::with_capacity(raws.len());
        let procs = raws
            .into_iter()
            .map(|r| {
                let user = self
                    .users
                    .entry(r.uid)
                    .or_insert_with(|| procs::user_name(r.uid).unwrap_or_else(|| r.uid.to_string()))
                    .clone();
                let name = if r.path.is_empty() {
                    r.comm
                } else {
                    display_name(&r.path).to_owned()
                };
                let mut p = Proc {
                    pid: r.pid,
                    ppid: r.ppid,
                    uid: r.uid,
                    bundle: outer_bundle(&r.path).to_owned(),
                    name,
                    user,
                    ..Proc::default()
                };
                let Some(u) = r.usage else { return p };
                p.known = true;
                p.start = u.start;
                p.uuid = u.uuid;
                p.memory = u.footprint;
                p.threads = u.threads.max(0) as u32;
                p.cpu_time_ns = u.cpu_time_ns;
                let before = self.seen.get(&r.pid).filter(|b| b.start == u.start);
                if let (Some(b), Some(secs)) = (before, elapsed) {
                    let wall_ns = secs * 1e9;
                    p.cpu = (u.cpu_time_ns.saturating_sub(b.cpu_time_ns) as f64 / wall_ns * 100.0)
                        as f32;
                    p.disk_rate = (u.disk_bytes.saturating_sub(b.disk_bytes) as f64 / secs) as f32;
                    p.energy = (u.energy_nj.saturating_sub(b.energy_nj) as f64 / wall_ns) as f32;
                }
                seen.insert(
                    r.pid,
                    Seen {
                        start: u.start,
                        cpu_time_ns: u.cpu_time_ns,
                        disk_bytes: u.disk_bytes,
                        energy_nj: u.energy_nj,
                    },
                );
                p
            })
            .collect();
        self.seen = seen;
        self.at = Some(at);
        procs
    }

    pub fn sample(&mut self, now: f64) {
        let mut pids = std::mem::take(&mut self.pids);
        let n = procs::list_pids(&mut pids);
        self.procs.clear();
        self.procs.reserve(n);
        let wall = now - self.prev_wall;
        let generation = self.samples + 1;
        self.system.power = 0.0;
        self.system.threads = 0;

        for &pid in &pids[..n] {
            if pid <= 0 {
                continue;
            }
            let ru = procs::rusage(pid);
            let (start, uuid) = ru.map_or((0, [0; 16]), |r| (r.start, r.uuid));
            if !self.refresh_cache(pid, start, uuid) {
                continue;
            }
            let Some(k) = self.cache.get_mut(&pid) else {
                continue;
            };
            k.seen = generation;
            let mut p = Proc {
                pid,
                ppid: k.ppid,
                uid: k.uid,
                start: k.start,
                uuid: k.uuid,
                name: k.name.clone(),
                bundle: k.bundle.clone(),
                user: k.user.clone(),
                ..Proc::default()
            };
            if let Some(ru) = ru {
                p.memory = ru.footprint;
                p.cpu_time_ns = ru.cpu_time_ns;
                p.known = true;
                if self.count_threads {
                    self.thread_reads += 1;
                    p.threads = procs::threads(pid).max(0) as u32;
                }
                if let Some(before) = k.prev.filter(|_| self.samples > 0 && wall > 0.0) {
                    let wall_ns = wall * 1e9;
                    p.cpu = (ru.cpu_time_ns.saturating_sub(before.time_ns) as f64 / wall_ns * 100.0)
                        as f32;
                    p.disk_rate = (ru.disk_bytes.saturating_sub(before.disk) as f64 / wall) as f32;
                    p.energy = (ru.energy_nj.saturating_sub(before.energy) as f64 / wall_ns) as f32;
                    self.system.power += p.energy;
                }
                k.prev = Some(Prev {
                    time_ns: ru.cpu_time_ns,
                    disk: ru.disk_bytes,
                    energy: ru.energy_nj,
                });
            }
            self.system.threads += u64::from(p.threads);
            self.procs.push(p);
        }

        self.pids = pids;
        self.cache.retain(|_, k| k.seen == generation);
        self.prev_wall = now;
        let sys = procs::read_system(
            &self.home,
            &mut self.prev_busy,
            &mut self.prev_all,
            self.samples > 0,
        );
        if let Some(cpu) = sys.cpu {
            self.system.cpu = cpu;
        }
        if let Some(mem_used) = sys.mem_used {
            self.system.mem_used = mem_used;
        }
        if let Some(mem_total) = sys.mem_total {
            self.system.mem_total = mem_total;
        }
        if let Some(disk_free) = sys.disk_free {
            self.system.disk_free = disk_free;
        }
        if let Some(disk_total) = sys.disk_total {
            self.system.disk_total = disk_total;
        }
        self.samples += 1;
    }

    pub fn find(&self, pid: i32) -> Option<&Proc> {
        self.procs.iter().find(|p| p.pid == pid)
    }

    pub fn start_of(&self, pid: i32) -> u64 {
        self.cache.get(&pid).map_or(0, |k| k.start)
    }

    pub fn parent_of(&self, pid: i32) -> i32 {
        self.cache.get(&pid).map_or(0, |k| k.ppid)
    }

    pub fn running(&self, bundle: &str) -> bool {
        self.procs.iter().any(|p| p.bundle == bundle)
    }

    pub fn may_quit(&self, pid: i32) -> Result<(), QuitError> {
        if pid == self.self_pid {
            return Err(QuitError::Itself);
        }
        let p = self.find(pid).ok_or(QuitError::Gone)?;
        if p.uid != self.uid {
            return Err(QuitError::NotYours);
        }
        if procs::ends_session(p.pid, &p.bundle) {
            return Err(QuitError::Protected);
        }
        if self
            .cache
            .get(&pid)
            .is_some_and(|k| k.start != 0 && !procs::same_process(pid, k.start, k.uuid))
        {
            return Err(QuitError::Gone);
        }
        Ok(())
    }

    pub fn quit(&self, pid: i32, sig: Signal, send: fn(i32, i32) -> i32) -> Result<(), QuitError> {
        self.may_quit(pid)?;
        if send(pid, sig as i32) != 0 {
            return Err(QuitError::Failed);
        }
        Ok(())
    }

    pub fn insert_cache_for_test(&mut self, pid: i32, start: u64, uuid: [u8; 16], ppid: i32) {
        if let Some(k) = self.cache.get_mut(&pid) {
            k.start = start;
            k.uuid = uuid;
            k.ppid = ppid;
        } else {
            self.cache.insert(
                pid,
                Known {
                    start,
                    uuid,
                    ppid,
                    uid: self.uid,
                    comm: [0; 16],
                    name: String::new(),
                    bundle: String::new(),
                    user: String::new(),
                    prev: None,
                    seen: self.samples,
                },
            );
        }
    }

    fn refresh_cache(&mut self, pid: i32, start: u64, uuid: [u8; 16]) -> bool {
        if self
            .cache
            .get(&pid)
            .is_some_and(|k| start != 0 && k.start == start && k.uuid == uuid)
        {
            return true;
        }
        let Some(info) = procs::short_info(pid) else {
            return false;
        };
        let ppid = info.ppid as i32;
        if self.cache.get(&pid).is_some_and(|k| {
            start == 0 && k.start == 0 && k.uid == info.uid && k.ppid == ppid && k.comm == info.comm
        }) {
            return true;
        }
        let full = procs::path(pid);
        self.lookups += 1;
        let path = if full.is_empty() {
            procs::c_string(&info.comm)
        } else {
            full
        };
        let name = display_name(&path).to_owned();
        let bundle = outer_bundle(&path).to_owned();
        let user = self.user_name(info.uid);
        self.cache.insert(
            pid,
            Known {
                start,
                uuid,
                ppid,
                uid: info.uid,
                comm: info.comm,
                name,
                bundle,
                user,
                prev: None,
                seen: 0,
            },
        );
        true
    }

    fn user_name(&mut self, uid: u32) -> String {
        self.users
            .entry(uid)
            .or_insert_with(|| procs::user_name(uid).unwrap_or_else(|| uid.to_string()))
            .clone()
    }
}

pub fn display_name(path: &str) -> &str {
    match path.rfind(".app/") {
        Some(end) => {
            let start = path[..end].rfind('/').map_or(0, |i| i + 1);
            &path[start..end]
        }
        None => path.rsplit('/').next().unwrap_or(path),
    }
}

pub fn outer_bundle(path: &str) -> &str {
    path.find(".app/").map_or("", |end| &path[..end + 4])
}

pub fn app_name(bundle: &str) -> &str {
    let base = bundle.rsplit('/').next().unwrap_or(bundle);
    base.strip_suffix(".app").unwrap_or(base)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ok_send(_: i32, _: i32) -> i32 {
        0
    }

    fn err_send(_: i32, _: i32) -> i32 {
        -1
    }

    #[test]
    fn quit_refuses_self_other_users_and_protected() {
        let mut s = Sampler {
            self_pid: 100,
            uid: 501,
            procs: vec![
                Proc {
                    pid: 100,
                    uid: 501,
                    ..Proc::default()
                },
                Proc {
                    pid: 1,
                    uid: 0,
                    ..Proc::default()
                },
                Proc {
                    pid: 200,
                    uid: 501,
                    name: "loginwindow".into(),
                    bundle: "/System/Library/CoreServices/loginwindow.app".into(),
                    ..Proc::default()
                },
                Proc {
                    pid: 201,
                    uid: 501,
                    name: "loginwindow".into(),
                    bundle: "/Users/me/Applications/loginwindow.app".into(),
                    ..Proc::default()
                },
            ],
            ..Sampler::default()
        };
        assert_eq!(s.quit(100, Signal::Quit, ok_send), Err(QuitError::Itself));
        assert_eq!(s.quit(1, Signal::Force, ok_send), Err(QuitError::NotYours));
        assert_eq!(
            s.quit(200, Signal::Quit, ok_send),
            Err(QuitError::Protected)
        );
        assert_eq!(s.quit(201, Signal::Quit, ok_send), Ok(()));
        assert_eq!(s.quit(201, Signal::Quit, err_send), Err(QuitError::Failed));
        assert_eq!(s.quit(999, Signal::Quit, ok_send), Err(QuitError::Gone));
        s.insert_cache_for_test(201, 12345, [1; 16], 1);
        assert_eq!(s.start_of(201), 12345);
        assert_eq!(s.parent_of(201), 1);
    }

    #[test]
    fn display_outer_and_app_name() {
        let p = "/Applications/Safari.app/Contents/MacOS/Safari";
        assert_eq!(display_name(p), "Safari");
        assert_eq!(outer_bundle(p), "/Applications/Safari.app");
        assert_eq!(app_name("/Applications/Safari.app"), "Safari");
        assert_eq!(display_name("/usr/bin/env"), "env");
        assert_eq!(outer_bundle("/usr/bin/env"), "");
    }
}
