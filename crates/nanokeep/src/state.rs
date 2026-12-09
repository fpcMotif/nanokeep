use std::collections::HashSet;
use std::time::Instant;

use rune::{Latest, PresentedOutcome, TextEdit, Tx, Waker};
use rune_kit::{SortDir, TableState};

use crate::groups::{Options, Show, Sort, Table};
use crate::sample::{Proc, Sampler};

const SAMPLE_INTERVAL_S: f64 = 2.0;

type Read = (Sampler, Option<Vec<Proc>>);

pub struct Bench {
    left: usize,
    done: usize,
    started: bool,
}

pub struct State {
    pub procs: Vec<Proc>,
    pub table: Table,
    pub grid: TableState,
    pub show: Show,
    pub sort: Sort,
    pub reversed: bool,
    pub query: TextEdit,
    pub expanded: HashSet<String>,
    pub uid: u32,
    reads: Latest<Read>,
    sampler: Option<Sampler>,
    next_read: f64,
    bench: Option<Bench>,
}

impl State {
    pub fn new() -> State {
        State::with_procs(Vec::new(), nanokeep_procs::own_uid(), Some(Sampler::default()))
    }

    pub fn with_procs(procs: Vec<Proc>, uid: u32, sampler: Option<Sampler>) -> State {
        let mut s = State {
            procs,
            table: Table::default(),
            grid: TableState::new().key("processes"),
            show: Show::Mine,
            sort: Sort::Memory,
            reversed: false,
            query: TextEdit::new(""),
            expanded: HashSet::new(),
            uid,
            reads: Latest::default(),
            sampler,
            next_read: 0.0,
            bench: None,
        };
        s.sync_grid_sort();
        s.rebuild();
        s
    }

    pub fn bench_sorts(mut self, count: usize) -> State {
        self.bench = Some(Bench { left: count, done: 0, started: false });
        self
    }

    pub fn wire(&mut self, waker: Waker) {
        self.reads.set_waker(waker);
    }

    pub fn rebuild(&mut self) {
        let o = Options { show: self.show, sort: self.sort, reversed: self.reversed, query: self.query.text.clone(), uid: self.uid };
        self.table = Table::build(&self.procs, &o, &self.expanded);
    }

    pub fn sort_clicked(&mut self, sort: Sort) {
        self.reversed = self.sort == sort && !self.reversed;
        self.sort = sort;
        self.sync_grid_sort();
        self.rebuild();
    }

    pub fn show_picked(&mut self, show: Show) {
        self.show = show;
        self.rebuild();
    }

    pub fn toggled(&mut self, id: &str, open: bool) {
        if open {
            self.expanded.insert(id.to_owned());
        } else {
            self.expanded.remove(id);
        }
        self.rebuild();
    }

    fn sync_grid_sort(&mut self) {
        let dir = if self.sort.ascends_first() != self.reversed { SortDir::Ascending } else { SortDir::Descending };
        self.grid.set_sort(self.sort.id(), dir);
    }

    fn bench_step(&mut self, tx: &mut Tx) {
        let Some(b) = &mut self.bench else { return };
        if b.left == 0 {
            std::process::exit(0);
        }
        let sort = Sort::ALL[b.done % Sort::ALL.len()];
        b.done += 1;
        let at = rune::time::now();
        self.sort_clicked(sort);
        tx.after_presented(move |s: &mut State, outcome, tx| {
            if let PresentedOutcome::Presented(scanout) = outcome {
                let end = scanout.unwrap_or_else(rune::time::now);
                println!("sort_ms={:.3}", end.saturating_duration_since(at).as_secs_f64() * 1e3);
                if let Some(b) = &mut s.bench {
                    b.left -= 1;
                }
            }
            s.bench_step(tx);
        });
    }
}

pub fn poll(s: &mut State, clock: f64, tx: &mut Tx) -> bool {
    let mut changed = false;
    if let Some((sampler, procs)) = s.reads.take() {
        s.sampler = Some(sampler);
        if let Some(procs) = procs {
            s.procs = procs;
            s.rebuild();
            changed = true;
        }
        if let Some(b) = &mut s.bench
            && !b.started
        {
            b.started = true;
            s.bench_step(tx);
        }
    }
    if clock >= s.next_read
        && let Some(sampler) = s.sampler.take()
    {
        s.next_read = clock + SAMPLE_INTERVAL_S;
        s.reads.request(sampler, |mut sampler| {
            let procs = nanokeep_procs::read().ok().map(|raws| sampler.next(raws, Instant::now()));
            (sampler, procs)
        });
        tx.wake_at(s.next_read);
    }
    changed
}
