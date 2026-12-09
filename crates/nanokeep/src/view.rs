use std::borrow::Cow;

use rune::tok::type_;
use rune::{Align, Cx, El, col, row, text};
use rune_kit::{Cell, Divider, Kit, SegmentedControl, Table, TableColumn, TableRowNesting, TextInput};

use crate::groups::{Row, Show, Sort};
use crate::sample::Proc;
use crate::state::State;

const DASH: &str = "–";
const GIGABYTE: u64 = 1_000_000_000;

pub fn view(s: &State, cx: &mut Cx<State>) -> El {
    let k = Kit::neutral(cx.system_dark());
    let page = col().key("page").w_full().h_full().min_h(0.0).fill(k.c.bg_base).child(header(s, &k, cx.titlebar_inset() + 12.0)).child(rule(&k)).child(table(s, &k)).child(rule(&k)).child(footer(s, &k));
    rune_kit::root(page, Vec::new())
}

fn header(s: &State, k: &Kit, inset: f32) -> El {
    let counts = format!("{} shown in {} groups · {} in all", s.table.shown, s.table.groups.len(), s.procs.len());
    let titles = col().gap(2.0).grow(1.0).min_w(0.0).child(text("Processes").key("title").font(type_::TITLE).color(k.c.text_base)).child(text(counts).font(k.ty.small).color(k.c.text_muted));
    let search = TextInput::new(&s.query)
        .label("Search")
        .placeholder("Search")
        .width(Some(160.0))
        .on_edit(|s: &mut State| &mut s.query)
        .on_change(|s: &mut State, _| s.rebuild())
        .build(k)
        .key("search");
    let labels: Vec<&str> = Show::ALL.iter().map(|w| w.label()).collect();
    let show = SegmentedControl::new(&labels, Show::ALL.iter().position(|&w| w == s.show))
        .label("Show")
        .fit()
        .on_pick(|s: &mut State, i, _| s.show_picked(Show::ALL[i]))
        .build(k)
        .key("show");
    row().key("header").w_full().pl(inset.max(20.0)).pr(20.0).py(14.0).gap(10.0).center_y().child(titles).child(search).child(show)
}

fn columns(t: Table<State>) -> Table<State> {
    let numeric = |sort: Sort, title: &str, w: f32| TableColumn::new(sort.id(), title).width(w).min(w).align(Align::End).sortable();
    t.column(TableColumn::new(Sort::Name.id(), "Name").flex(1.0).min(180.0).sortable())
        .column(numeric(Sort::Cpu, "% CPU", 64.0))
        .column(numeric(Sort::Memory, "Memory", 84.0))
        .column(numeric(Sort::Threads, "Threads", 64.0))
        .column(numeric(Sort::Disk, "Disk", 84.0))
        .column(numeric(Sort::Time, "CPU Time", 84.0))
        .column(numeric(Sort::Pid, "PID", 60.0))
        .column(TableColumn::new(Sort::User.id(), "User").width(96.0).min(96.0).sortable())
}

struct Line<'a> {
    name: &'a str,
    count: usize,
    known: bool,
    mine: bool,
    cpu: f32,
    memory: u64,
    threads: u32,
    disk: f32,
    time_ns: u64,
    pid: i32,
    user: &'a str,
}

fn line(s: &State, i: usize) -> Line<'_> {
    match s.table.rows[i] {
        Row::Group(g) => {
            let g = &s.table.groups[g];
            Line { name: &g.name, count: g.members.len(), known: g.known, mine: g.mine, cpu: g.cpu, memory: g.memory, threads: g.threads, disk: g.disk, time_ns: g.time_ns, pid: g.pid, user: &g.user }
        }
        Row::Member { proc, .. } => {
            let p: &Proc = &s.procs[proc];
            Line { name: &p.name, count: 1, known: p.known, mine: p.uid == s.uid, cpu: p.cpu, memory: p.memory, threads: p.threads, disk: p.disk_rate, time_ns: p.cpu_time_ns, pid: p.pid, user: &p.user }
        }
    }
}

fn cell(l: &Line, column: Sort, k: &Kit) -> Cell {
    let known = |v: String| if l.known { v } else { DASH.to_owned() };
    match column {
        Sort::Name => name_cell(l, k),
        Sort::Cpu => Cell::text(known(format!("{:.1}", l.cpu))).mono(),
        Sort::Memory if l.memory > GIGABYTE => Cell::text(known(bytes(l.memory))).mono().color(k.c.warning.fg),
        Sort::Memory => Cell::text(known(bytes(l.memory))).mono(),
        Sort::Threads => Cell::text(known(l.threads.to_string())).mono(),
        Sort::Disk if l.disk >= 1.0 => Cell::text(known(format!("{}/s", bytes(l.disk as u64)))).mono().muted(),
        Sort::Disk => Cell::text(known("0".to_owned())).mono().muted(),
        Sort::Time => Cell::text(known(duration(l.time_ns))).mono(),
        Sort::Pid => Cell::text(l.pid.to_string()).mono().muted(),
        Sort::User => Cell::text(l.user.to_owned()).muted(),
    }
}

fn name_cell(l: &Line, k: &Kit) -> Cell {
    let color = if l.mine { k.c.text_base } else { k.c.text_muted };
    let name = text(l.name.to_owned()).font(k.ty.ui).color(color).truncate();
    if l.count < 2 {
        return Cell::el(name);
    }
    let badge = row().key("count").px(5.0).h(15.0).center().radius(4.0).fill(k.c.bg_deep).child(text(l.count.to_string()).font(k.ty.small).color(k.c.text_muted));
    Cell::el(row().gap(6.0).center_y().min_w(0.0).child(name.shrink()).child(badge))
}

fn table(s: &State, k: &Kit) -> El {
    let kit = k.clone();
    let grid = Table::new(|s: &State| &s.grid, |s: &mut State| &mut s.grid, |s: &State| s.table.rows.len(), row_id).name("Processes");
    columns(grid)
        .cell(move |s: &State, i, column| Sort::from_id(column).map_or_else(|| Cell::text(""), |c| cell(&line(s, i), c, &kit)))
        .row_nesting(|s: &State, i| match s.table.rows[i] {
            Row::Group(g) => {
                let g = &s.table.groups[g];
                TableRowNesting::new(0, (g.members.len() > 1).then(|| s.expanded.contains(&g.id)))
            }
            Row::Member { .. } => TableRowNesting::new(1, None),
        })
        .tree_column(Sort::Name.id())
        .on_toggle(|s: &mut State, id, open, _| s.toggled(id, open))
        .on_sort(|s: &mut State, column, _, _| {
            if let Some(sort) = Sort::from_id(column) {
                s.sort_clicked(sort);
            }
        })
        .row(|_: &State, _, r| r.no_scroll_anchor())
        .zebra(true)
        .build(s, k)
        .grow(1.0)
        .min_h(0.0)
}

fn row_id(s: &State, i: usize) -> Cow<'_, str> {
    match s.table.rows[i] {
        Row::Group(g) => Cow::Borrowed(s.table.groups[g].id.as_str()),
        Row::Member { proc, .. } => Cow::Owned(format!("p:{}", s.procs[proc].pid)),
    }
}

fn footer(s: &State, k: &Kit) -> El {
    let line = format!("{} of {} processes", s.table.shown, s.procs.len());
    row().key("footer").w_full().h(28.0).px(20.0).center_y().child(text(line).font(k.ty.small).color(k.c.text_muted))
}

fn rule(k: &Kit) -> El {
    Divider::horizontal().build(k)
}

pub fn bytes(n: u64) -> String {
    const UNITS: [&str; 5] = ["B", "KB", "MB", "GB", "TB"];
    let mut v = n as f64;
    let mut u = 0;
    while v >= 1000.0 && u + 1 < UNITS.len() {
        v /= 1000.0;
        u += 1;
    }
    match (u, v >= 100.0) {
        (0, _) => format!("{n} B"),
        (_, true) => format!("{v:.0} {}", UNITS[u]),
        (_, false) => format!("{v:.1} {}", UNITS[u]),
    }
}

pub fn duration(ns: u64) -> String {
    let total_cs = ns / 10_000_000;
    let (cs, secs) = (total_cs % 100, total_cs / 100);
    let (h, m, sec) = (secs / 3600, secs % 3600 / 60, secs % 60);
    if h > 0 { format!("{h}:{m:02}:{sec:02}") } else { format!("{m}:{sec:02}.{cs:02}") }
}
