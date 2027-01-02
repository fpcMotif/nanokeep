use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};
use std::hash::{DefaultHasher, Hash, Hasher};

use crate::fuzzy;
use crate::sample::{Proc, app_name};
use crate::usage::Ledger;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Show {
    All,
    Apps,
    Mine,
    System,
}

impl Show {
    pub const ALL: [Show; 4] = [Show::All, Show::Apps, Show::Mine, Show::System];

    pub fn label(self) -> &'static str {
        match self {
            Show::All => "All",
            Show::Apps => "Apps",
            Show::Mine => "Mine",
            Show::System => "System",
        }
    }

    fn admits(self, p: &Proc, uid: u32) -> bool {
        match self {
            Show::All => true,
            Show::Apps => !p.bundle.is_empty(),
            Show::Mine => p.uid == uid,
            Show::System => p.uid != uid,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Sort {
    Name,
    Cpu,
    Memory,
    Threads,
    Disk,
    Time,
    Pid,
    User,
}

impl Sort {
    pub const ALL: [Sort; 8] = [
        Sort::Name,
        Sort::Cpu,
        Sort::Memory,
        Sort::Threads,
        Sort::Disk,
        Sort::Time,
        Sort::Pid,
        Sort::User,
    ];

    pub fn id(self) -> &'static str {
        match self {
            Sort::Name => "name",
            Sort::Cpu => "cpu",
            Sort::Memory => "memory",
            Sort::Threads => "threads",
            Sort::Disk => "disk",
            Sort::Time => "time",
            Sort::Pid => "pid",
            Sort::User => "user",
        }
    }

    pub fn from_id(id: &str) -> Option<Sort> {
        Sort::ALL.into_iter().find(|s| s.id() == id)
    }

    pub fn ascends_first(self) -> bool {
        matches!(self, Sort::Name | Sort::User | Sort::Pid)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Options {
    pub show: Show,
    pub sort: Sort,
    pub reversed: bool,
    pub query: String,
    pub uid: u32,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Group {
    pub id: String,
    pub name: String,
    pub bundle: String,
    pub user: String,
    pub pid: i32,
    pub members: Vec<usize>,
    pub cpu: f32,
    pub memory: u64,
    pub threads: u32,
    pub disk: f32,
    pub time_ns: u64,
    pub energy: f32,
    pub known: bool,
    pub mine: bool,
    pub rank: i32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Row {
    Group(usize),
    Member { group: usize, proc: usize },
}

#[derive(Default)]
pub struct Table {
    pub groups: Vec<Group>,
    pub rows: Vec<Row>,
    pub shown: usize,
}

fn match_score(p: &Proc, query: &str) -> Option<i32> {
    let by_name = fuzzy::score(query, &p.name);
    let by_app = if p.bundle.is_empty() {
        None
    } else {
        fuzzy::score(query, app_name(&p.bundle))
    };
    match (by_name, by_app) {
        (Some(a), Some(b)) => Some(a.max(b)),
        (a, b) => a.or(b),
    }
}

impl Table {
    pub fn build(procs: &[Proc], o: &Options, expanded: &HashSet<String>) -> Table {
        Self::build_ranked(procs, o, expanded, None, 0)
    }

    pub fn build_ranked(
        procs: &[Proc],
        o: &Options,
        expanded: &HashSet<String>,
        ledger: Option<&Ledger>,
        now: i64,
    ) -> Table {
        let mut groups: Vec<Group> = Vec::new();
        let mut by_key: HashMap<&str, usize> = HashMap::new();
        let mut shown = 0;
        let has_query = !o.query.is_empty();
        for (i, p) in procs.iter().enumerate() {
            if !o.show.admits(p, o.uid) {
                continue;
            }
            let rank = if has_query {
                let Some(score) = match_score(p, &o.query) else {
                    continue;
                };
                score
            } else {
                0
            };
            shown += 1;
            let key = if p.bundle.is_empty() {
                p.name.as_str()
            } else {
                p.bundle.as_str()
            };
            let gi = *by_key.entry(key).or_insert_with(|| {
                let name = if p.bundle.is_empty() {
                    p.name.clone()
                } else {
                    app_name(&p.bundle).to_owned()
                };
                groups.push(Group {
                    id: group_id(key),
                    name,
                    bundle: p.bundle.clone(),
                    user: p.user.clone(),
                    pid: p.pid,
                    rank,
                    ..Group::default()
                });
                groups.len() - 1
            });
            let g = &mut groups[gi];
            g.members.push(i);
            g.cpu += p.cpu;
            g.memory += p.memory;
            g.threads += p.threads;
            g.disk += p.disk_rate;
            g.time_ns += p.cpu_time_ns;
            g.energy += p.energy;
            g.known |= p.known;
            g.mine |= p.uid == o.uid;
            g.pid = g.pid.min(p.pid);
            g.rank = g.rank.max(rank);
        }
        if has_query && let Some(ledger) = ledger {
            for g in &mut groups {
                if !g.bundle.is_empty() {
                    g.rank += ledger.boost(&g.bundle, now);
                }
            }
        }
        for g in &mut groups {
            g.members
                .sort_by(|&a, &b| member_order(&procs[a], &procs[b], o.sort));
        }
        groups.sort_by(|a, b| group_order(a, b, o));
        let mut rows = Vec::with_capacity(groups.len());
        for (gi, g) in groups.iter().enumerate() {
            rows.push(Row::Group(gi));
            if g.members.len() < 2 || !expanded.contains(&g.id) {
                continue;
            }
            rows.extend(
                g.members
                    .iter()
                    .map(|&m| Row::Member { group: gi, proc: m }),
            );
        }
        Table {
            groups,
            rows,
            shown,
        }
    }

    pub fn group(&self, id: &str) -> Option<&Group> {
        self.groups.iter().find(|g| g.id == id)
    }

    pub fn pids_of(&self, g: &Group, procs: &[Proc]) -> Vec<i32> {
        g.members.iter().map(|&m| procs[m].pid).collect()
    }
}

pub fn group_id(key: &str) -> String {
    let mut h = DefaultHasher::new();
    key.hash(&mut h);
    format!("g:{:016x}", h.finish())
}

fn member_order(a: &Proc, b: &Proc, sort: Sort) -> Ordering {
    if sort == Sort::Cpu && a.cpu != b.cpu {
        return b.cpu.total_cmp(&a.cpu);
    }
    b.memory.cmp(&a.memory)
}

fn by_name(a: &str, b: &str) -> Ordering {
    a.bytes()
        .map(|c| c.to_ascii_lowercase())
        .cmp(b.bytes().map(|c| c.to_ascii_lowercase()))
}

fn group_order(a: &Group, b: &Group, o: &Options) -> Ordering {
    if a.rank != b.rank {
        return b.rank.cmp(&a.rank);
    }
    let ord = match o.sort {
        Sort::Name => by_name(&a.name, &b.name),
        Sort::User => by_name(&a.user, &b.user),
        Sort::Cpu => a.cpu.total_cmp(&b.cpu),
        Sort::Memory => a.memory.cmp(&b.memory),
        Sort::Threads => a.threads.cmp(&b.threads),
        Sort::Disk => a.disk.total_cmp(&b.disk),
        Sort::Time => a.time_ns.cmp(&b.time_ns),
        Sort::Pid => a.pid.cmp(&b.pid),
    };
    if ord == Ordering::Equal {
        return by_name(&a.name, &b.name);
    }
    if o.sort.ascends_first() != o.reversed {
        ord
    } else {
        ord.reverse()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn proc(pid: i32, name: &str, bundle: &str, uid: u32, memory: u64, energy: f32) -> Proc {
        Proc {
            pid,
            uid,
            name: name.to_owned(),
            bundle: bundle.to_owned(),
            user: "me".to_owned(),
            known: true,
            memory,
            energy,
            ..Proc::default()
        }
    }

    #[test]
    fn ranked_search_uses_fuzzy_score_and_usage_boost() {
        let procs = vec![
            proc(
                1,
                "Helper",
                "/Applications/Google Chrome.app",
                501,
                100,
                1.5,
            ),
            proc(
                2,
                "Renderer",
                "/Applications/Google Chrome.app",
                501,
                50,
                2.5,
            ),
            proc(3, "Chrome", "/Applications/Chrome.app", 501, 10, 0.5),
            proc(4, "Notes", "/Applications/Notes.app", 501, 9_000, 0.1),
        ];
        let opts = Options {
            show: Show::Mine,
            sort: Sort::Memory,
            reversed: true,
            query: "chrome".to_owned(),
            uid: 501,
        };
        let table = Table::build(&procs, &opts, &HashSet::new());
        let names: Vec<&str> = table.groups.iter().map(|g| g.name.as_str()).collect();
        assert_eq!(names, ["Chrome", "Google Chrome"]);
        assert_eq!(table.shown, 3);
        let chrome_id = group_id("/Applications/Google Chrome.app");
        let g = table.group(&chrome_id).expect("chrome group");
        assert_eq!(g.bundle, "/Applications/Google Chrome.app");
        assert!((g.energy - 4.0).abs() < 1e-6);
        assert_eq!(table.pids_of(g, &procs), [1, 2]);

        let mut ledger = Ledger::new("/nonexistent");
        ledger.record("/Applications/Google Chrome.app", 1_000);
        for _ in 0..5 {
            ledger.pick("/Applications/Google Chrome.app");
        }
        let boosted = Table::build_ranked(&procs, &opts, &HashSet::new(), Some(&ledger), 1_050);
        let names: Vec<&str> = boosted.groups.iter().map(|g| g.name.as_str()).collect();
        assert_eq!(names, ["Google Chrome", "Chrome"]);
    }
}
