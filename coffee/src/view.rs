use coffee::*;

use crate::format::{bytes, duration};
use crate::groups::{Show, Sort};
use crate::state::{Line, State};

const BG: u32 = 0x1e1e20;
const PANEL: u32 = 0x252528;
const STRIPE: u32 = 0x232326;
const HOVER: u32 = 0x2f2f34;
const RULE: u32 = 0x36363b;
const BADGE: u32 = 0x3a3a40;
const TEXT: u32 = 0xececf0;
const MUTED: u32 = 0x9a9aa4;
const WARN: u32 = 0xe5a445;
const ROW_H: f32 = 26.0;
const GIGABYTE: u64 = 1_000_000_000;

const COLUMNS: [(Sort, &str, f32); 8] = [
    (Sort::Name, "Name", 0.0),
    (Sort::Cpu, "% CPU", 64.0),
    (Sort::Memory, "Memory", 84.0),
    (Sort::Threads, "Threads", 64.0),
    (Sort::Disk, "Disk", 84.0),
    (Sort::Time, "CPU Time", 84.0),
    (Sort::Pid, "PID", 60.0),
    (Sort::User, "User", 96.0),
];

impl View for State {
    fn render(&mut self, _: &mut Cx) -> Node {
        col()
            .size_full()
            .bg(rgb(BG))
            .on_key("cmd-f", |_: &mut State, _, cx| cx.focus("search"))
            .on_key("escape", |s: &mut State, _, cx| {
                s.find("");
                cx.blur();
            })
            .child(self.header())
            .child(self.heads())
            .child(if self.table.rows.is_empty() {
                self.empty()
            } else {
                self.rows()
            })
            .child(self.footer())
    }
}

impl State {
    fn header(&self) -> Node {
        let counts = format!(
            "{} shown in {} groups · {} in all",
            self.table.shown,
            self.table.groups.len(),
            self.procs.len()
        );
        let shows = Show::ALL.map(Show::label);
        let chosen = Show::ALL.iter().position(|show| *show == self.show);
        row()
            .key("header")
            .h(60)
            .shrink(0.0)
            .pl(88)
            .pr(20)
            .gap(12)
            .items_center()
            .bg(rgb(PANEL))
            .titlebar_drag()
            .child(
                col()
                    .grow()
                    .min_w(0)
                    .gap(2)
                    .child(label("Processes", 15.0, TEXT).bold().key("title"))
                    .child(label(counts, 11.0, MUTED).key("counts")),
            )
            .child(
                native::search_field(&self.query)
                    .key("search")
                    .label("Search")
                    .w(180)
                    .on_change(|s: &mut State, e, _| s.find(e.text)),
            )
            .child(
                native::segmented(&shows, chosen.unwrap_or_default())
                    .key("show")
                    .label("Show")
                    .on_change(|s: &mut State, e, _| {
                        if let Some(show) = Show::ALL.get(e.value as usize) {
                            s.show_only(*show);
                        }
                    }),
            )
    }

    fn heads(&self) -> Node {
        row()
            .h(26)
            .shrink(0.0)
            .px(20)
            .gap(8)
            .items_center()
            .border_t(1, rgb(RULE))
            .border_b(1, rgb(RULE))
            .children(COLUMNS.map(|(sort, title, width)| {
                let chosen = self.sort == sort;
                let arrow = match (chosen, sort.ascends_first() != self.reversed) {
                    (false, _) => "",
                    (true, true) => " ↑",
                    (true, false) => " ↓",
                };
                let color = if chosen { TEXT } else { MUTED };
                cell(
                    sort,
                    width,
                    label(format!("{title}{arrow}"), 11.0, color).truncate(),
                )
                .key(format!("sort-{}", sort.id()))
                .ax(Role::Button)
                .label(title)
                .cursor(Cursor::Pointer)
                .on_click(move |s: &mut State, _, _| s.sort_by(sort))
            }))
    }

    fn rows(&self) -> Node {
        list(self.table.rows.len())
            .key("processes")
            .grow()
            .indicators()
            .item_height(ROW_H)
            .item(|s: &State, at| match s.line(at) {
                Some(line) => s.row(at, &line),
                None => row().h(ROW_H),
            })
    }

    fn row(&self, at: usize, line: &Line) -> Node {
        let color = if line.mine { TEXT } else { MUTED };
        let chevron = line.group.map(|id| {
            let name = if self.expanded.contains(id) {
                "chevron.down"
            } else {
                "chevron.right"
            };
            let id = id.to_owned();
            row()
                .key(format!("toggle-{}", line.key))
                .ax(Role::Button)
                .label(format!("Show the processes in {}", line.name))
                .w(14)
                .h(ROW_H)
                .items_center()
                .cursor(Cursor::Pointer)
                .on_click(move |s: &mut State, _, _| s.toggle(&id))
                .child(symbol(name).size(9).color(rgb(MUTED)))
        });
        let name = row()
            .grow()
            .min_w(0)
            .gap(6)
            .items_center()
            .pl(if line.member { 20 } else { 0 })
            .child(chevron.unwrap_or_else(|| row().w(14)))
            .child(label(line.name, 12.0, color).truncate())
            .when(line.count > 1, |n| {
                n.child(
                    row()
                        .px(5)
                        .h(15)
                        .shrink(0.0)
                        .items_center()
                        .rounded(4)
                        .bg(rgb(BADGE))
                        .child(label(line.count, 10.0, MUTED)),
                )
            });
        row()
            .key(line.key.as_str())
            .ax(Role::Row)
            .label(line.name)
            .h(ROW_H)
            .w_full()
            .px(20)
            .gap(8)
            .items_center()
            .when(at % 2 == 1, |n| n.bg(rgb(STRIPE)))
            .hover(|n| n.bg(rgb(HOVER)))
            .child(name)
            .children(COLUMNS[1..].iter().map(|&(sort, _, width)| {
                let (value, color) = value(line, sort);
                cell(sort, width, label(value, 11.5, color).truncate()).key(format!(
                    "{}-{}",
                    sort.id(),
                    line.key
                ))
            }))
    }

    fn empty(&self) -> Node {
        let message = if self.procs.is_empty() {
            "Reading processes"
        } else {
            "No processes match"
        };
        col()
            .key("empty")
            .label(message)
            .grow()
            .items_center()
            .justify_center()
            .child(label(message, 12.0, MUTED))
    }

    fn footer(&self) -> Node {
        let line = format!("{} of {} processes", self.table.shown, self.procs.len());
        row()
            .h(28)
            .shrink(0.0)
            .px(20)
            .items_center()
            .border_t(1, rgb(RULE))
            .child(label(line, 11.0, MUTED).key("footer"))
    }
}

fn value(line: &Line, sort: Sort) -> (String, u32) {
    if !line.known && !matches!(sort, Sort::Pid | Sort::User) {
        return ("–".to_owned(), MUTED);
    }
    match sort {
        Sort::Name => (line.name.to_owned(), TEXT),
        Sort::Cpu => (format!("{:.1}", line.cpu), TEXT),
        Sort::Memory if line.memory > GIGABYTE => (bytes(line.memory), WARN),
        Sort::Memory => (bytes(line.memory), TEXT),
        Sort::Threads => (line.threads.to_string(), TEXT),
        Sort::Disk if line.disk >= 1.0 => (format!("{}/s", bytes(line.disk as u64)), MUTED),
        Sort::Disk => ("0".to_owned(), MUTED),
        Sort::Time => (duration(line.time_ns), TEXT),
        Sort::Pid => (line.pid.to_string(), MUTED),
        Sort::User => (line.user.to_owned(), MUTED),
    }
}

fn cell(sort: Sort, width: f32, content: Node) -> Node {
    let cell = row().items_center();
    let cell = if width > 0.0 {
        cell.w(width).shrink(0.0)
    } else {
        cell.grow().min_w(0)
    };
    let cell = match sort {
        Sort::Name | Sort::User => cell,
        _ => cell.justify_end(),
    };
    cell.child(content)
}

fn label(value: impl std::fmt::Display, size: f32, color: u32) -> Node {
    text(value).size(size).color(rgb(color))
}
