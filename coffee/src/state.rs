use std::collections::HashSet;
use std::time::{Duration, Instant};

use coffee::{Cx, Timer};

use crate::groups::{Options, Row, Show, Sort, Table};
use crate::procs;
use crate::sample::{Proc, Sampler};

const SAMPLE_EVERY: Duration = Duration::from_secs(2);

pub struct State {
    pub procs: Vec<Proc>,
    pub table: Table,
    pub show: Show,
    pub sort: Sort,
    pub reversed: bool,
    pub query: String,
    pub expanded: HashSet<String>,
    pub uid: u32,
    pub samples: u64,
    sampler: Option<Sampler>,
    next_read: Option<Timer>,
}

impl State {
    pub fn live() -> State {
        State::new(Vec::new(), procs::own_uid(), Some(Sampler::default()))
    }

    pub fn held(procs: Vec<Proc>, uid: u32) -> State {
        State::new(procs, uid, None)
    }

    fn new(procs: Vec<Proc>, uid: u32, sampler: Option<Sampler>) -> State {
        let mut state = State {
            procs,
            table: Table::default(),
            show: Show::Mine,
            sort: Sort::Memory,
            reversed: false,
            query: String::new(),
            expanded: HashSet::new(),
            uid,
            samples: 0,
            sampler,
            next_read: None,
        };
        state.rebuild();
        state
    }

    pub fn tick(&mut self, cx: &mut Cx) {
        let Some(mut sampler) = self.sampler.take() else {
            return;
        };
        cx.spawn(
            &cx.entity(),
            move || {
                let read = procs::read().map(|raws| sampler.next(raws, Instant::now()));
                (sampler, read)
            },
            |s: &mut State, (sampler, read), cx| {
                s.sampler = Some(sampler);
                if let Ok(procs) = read {
                    s.procs = procs;
                    s.samples += 1;
                    s.rebuild();
                }
                s.next_read =
                    Some(cx.after(SAMPLE_EVERY, &cx.entity(), |s: &mut State, cx| s.tick(cx)));
            },
        );
    }

    pub fn rebuild(&mut self) {
        let options = Options {
            show: self.show,
            sort: self.sort,
            reversed: self.reversed,
            query: self.query.trim().to_owned(),
            uid: self.uid,
        };
        self.table = Table::build(&self.procs, &options, &self.expanded);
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

    pub fn line(&self, row: usize) -> Option<Line<'_>> {
        Some(match *self.table.rows.get(row)? {
            Row::Group(at) => {
                let g = self.table.groups.get(at)?;
                Line {
                    key: g.id.clone(),
                    member: false,
                    group: (g.members.len() > 1).then_some(g.id.as_str()),
                    name: &g.name,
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
