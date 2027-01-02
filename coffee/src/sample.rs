use std::collections::HashMap;
use std::time::Instant;

use crate::procs::{self, Raw};

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Proc {
    pub pid: i32,
    pub uid: u32,
    pub name: String,
    pub bundle: String,
    pub user: String,
    pub known: bool,
    pub cpu: f32,
    pub memory: u64,
    pub threads: u32,
    pub disk_rate: f32,
    pub cpu_time_ns: u64,
}

#[derive(Clone, Copy)]
struct Seen {
    start: u64,
    cpu_time_ns: u64,
    disk_bytes: u64,
}

#[derive(Default)]
pub struct Sampler {
    seen: HashMap<i32, Seen>,
    at: Option<Instant>,
    users: HashMap<u32, String>,
}

impl Sampler {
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
                    uid: r.uid,
                    bundle: outer_bundle(&r.path).to_owned(),
                    name,
                    user,
                    ..Proc::default()
                };
                let Some(u) = r.usage else { return p };
                p.known = true;
                p.memory = u.footprint;
                p.threads = u.threads.max(0) as u32;
                p.cpu_time_ns = u.cpu_time_ns;
                let before = self.seen.get(&r.pid).filter(|b| b.start == u.start);
                if let (Some(b), Some(secs)) = (before, elapsed) {
                    p.cpu = (u.cpu_time_ns.saturating_sub(b.cpu_time_ns) as f64 / 1e9 / secs
                        * 100.0) as f32;
                    p.disk_rate = (u.disk_bytes.saturating_sub(b.disk_bytes) as f64 / secs) as f32;
                }
                seen.insert(
                    r.pid,
                    Seen {
                        start: u.start,
                        cpu_time_ns: u.cpu_time_ns,
                        disk_bytes: u.disk_bytes,
                    },
                );
                p
            })
            .collect();
        self.seen = seen;
        self.at = Some(at);
        procs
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
