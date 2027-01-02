use coffee::*;

use crate::format::{bytes, duration};
use crate::groups::{Row, Show, Sort};
use crate::state::{Line, State};
use crate::view_card::{ACCENT, BADGE, HOVER, MUTED, PANEL, RULE, STRIPE, TEXT, WARN, dot, label};

const ROW_H: f32 = 26.0;
const GIGABYTE: u64 = 1_000_000_000;
const CPU_DOT: u32 = 0x0a84ff;
const MEM_DOT: u32 = 0x30d158;

const COLUMNS: [(Sort, &str, f32); 8] = [
    (Sort::Name, "Name", 0.0),
    (Sort::Cpu, "% CPU", 58.0),
    (Sort::Memory, "Memory", 78.0),
    (Sort::Threads, "Threads", 62.0),
    (Sort::Disk, "Disk", 76.0),
    (Sort::Time, "CPU Time", 78.0),
    (Sort::Pid, "PID", 54.0),
    (Sort::User, "User", 82.0),
];

pub fn page(state: &State) -> Node {
    col()
        .size_full()
        .child(page_header(state))
        .child(heads(state))
        .child(if state.table.rows.is_empty() {
            empty(state)
        } else {
            rows(state)
        })
        .child(footer(state))
}

fn page_header(state: &State) -> Node {
    let counts = format!(
        "{} shown in {} groups · {} in all",
        state.table.shown,
        state.table.groups.len(),
        state.procs.len()
    );
    let shows = Show::ALL.map(Show::label);
    let chosen = Show::ALL
        .iter()
        .position(|show| *show == state.show)
        .unwrap_or_default();
    let has_selection = state.selected.is_some();

    row()
        .key("header")
        .h(60)
        .shrink(0.0)
        .pl(20)
        .pr(20)
        .gap(8)
        .items_center()
        .bg(rgb(PANEL))
        .border_b(1, rgb(RULE))
        .titlebar_drag()
        .child(
            col()
                .grow()
                .min_w(0)
                .gap(2)
                .child(label("Processes", 17.0, TEXT).bold().key("title"))
                .child(label(counts, 11.5, MUTED).truncate().key("counts")),
        )
        .child(
            native::search_field(&state.query)
                .key("search")
                .label("Search")
                .w(144)
                .on_change(|s: &mut State, e, _| s.find(e.text)),
        )
        .child(
            native::segmented(&shows, chosen)
                .key("show")
                .label("Show")
                .on_change(|s: &mut State, e, _| {
                    if let Some(show) = Show::ALL.get(e.value as usize) {
                        s.show_only(*show);
                    }
                }),
        )
        .child(
            native::button("Quit")
                .key("quit-btn")
                .label("Quit")
                .enabled(has_selection)
                .on_change(|s: &mut State, _, _| s.request_quit(false)),
        )
        .child(
            native::button("Force Quit")
                .key("force-quit-btn")
                .label("Force Quit")
                .enabled(has_selection)
                .on_change(|s: &mut State, _, _| s.request_quit(true)),
        )
}

fn heads(state: &State) -> Node {
    row()
        .h(26)
        .shrink(0.0)
        .px(20)
        .gap(6)
        .items_center()
        .border_b(1, rgb(RULE))
        .children(COLUMNS.map(|(sort, title, width)| {
            let chosen = state.sort == sort;
            let arrow = match (chosen, sort.ascends_first() != state.reversed) {
                (false, _) => "",
                (true, true) => " ↑",
                (true, false) => " ↓",
            };
            let color = if chosen { TEXT } else { MUTED };
            let head_cell = cell(
                sort,
                width,
                label(format!("{title}{arrow}"), 11.0, color).truncate(),
            );
            let head_cell = if sort == Sort::Name {
                head_cell.pl(20)
            } else {
                head_cell
            };
            head_cell
                .key(format!("sort-{}", sort.id()))
                .ax(Role::Button)
                .label(title)
                .cursor(Cursor::Pointer)
                .on_click(move |s: &mut State, _, _| s.sort_by(sort))
        }))
}

fn rows(state: &State) -> Node {
    list(state.table.rows.len())
        .key("processes")
        .grow()
        .indicators()
        .item_height(ROW_H)
        .item(|s: &State, at| match s.line(at) {
            Some(line) => proc_row(s, at, &line),
            None => row().h(ROW_H),
        })
}

fn proc_row(state: &State, at: usize, line: &Line<'_>) -> Node {
    let (group_id, member_pid) = match state.table.rows.get(at).copied() {
        Some(Row::Group(gi)) => (
            state
                .table
                .groups
                .get(gi)
                .map(|g| g.id.clone())
                .unwrap_or_default(),
            None,
        ),
        Some(Row::Member { group, proc }) => (
            state
                .table
                .groups
                .get(group)
                .map(|g| g.id.clone())
                .unwrap_or_default(),
            state.procs.get(proc).map(|p| p.pid),
        ),
        None => (String::new(), None),
    };
    let selected = !group_id.is_empty() && state.is_selected(&group_id, member_pid);
    let toggle_id = line.group.map(str::to_owned);
    let color = if line.mine { TEXT } else { MUTED };

    let chevron = line.group.map(|id| {
        let icon = if state.expanded.contains(id) {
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
            .shrink(0.0)
            .items_center()
            .cursor(Cursor::Pointer)
            .on_click(move |s: &mut State, _, _| s.toggle(&id))
            .child(symbol(icon).size(9).color(rgb(MUTED)))
    });

    let name = row()
        .grow()
        .min_w(0)
        .gap(6)
        .items_center()
        .pl(if line.member { 18 } else { 0 })
        .child(chevron.unwrap_or_else(|| row().w(14).shrink(0.0)))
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
        .ax_selected(selected)
        .label(line.name)
        .h(ROW_H)
        .w_full()
        .px(20)
        .gap(6)
        .items_center()
        .cursor(Cursor::Pointer)
        .when(selected, |n| n.bg(rgb(ACCENT).alpha(0.20)))
        .when(!selected && at % 2 == 1, |n| n.bg(rgb(STRIPE)))
        .when(!selected, |n| n.hover(|h| h.bg(rgb(HOVER))))
        .on_click(move |s: &mut State, e, _| {
            if e.clicks >= 2
                && let Some(gid) = toggle_id.as_deref()
            {
                s.toggle(gid);
            } else if !group_id.is_empty() {
                s.select_row(&group_id, member_pid);
            }
        })
        .child(name)
        .children(COLUMNS[1..].iter().map(|&(sort, _, width)| {
            let (val, col_hex) = value(line, sort);
            // Keep child keys prefixed with sort id so `#g:` matches only the row itself.
            cell(sort, width, label(val, 11.5, col_hex).truncate()).key(format!(
                "{}-{}",
                sort.id(),
                line.key
            ))
        }))
}

fn empty(state: &State) -> Node {
    let message = if state.procs.is_empty() {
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

fn footer(state: &State) -> Node {
    let line = format!("{} of {} processes", state.table.shown, state.procs.len());
    row()
        .h(28)
        .shrink(0.0)
        .px(20)
        .gap(14)
        .items_center()
        .border_t(1, rgb(RULE))
        .child(label(line, 11.0, MUTED).key("footer"))
        .child(spacer())
        .child(
            row()
                .gap(6)
                .items_center()
                .child(dot(7.0, rgb(CPU_DOT)))
                .child(
                    label(format!("CPU {:.1}%", state.system.cpu), 11.0, TEXT).font(Font::TABULAR),
                ),
        )
        .child(
            row()
                .gap(6)
                .items_center()
                .child(dot(7.0, rgb(MEM_DOT)))
                .child(
                    label(
                        format!("Memory {}", bytes(state.system.mem_used)),
                        11.0,
                        TEXT,
                    )
                    .font(Font::TABULAR),
                ),
        )
}

pub fn dialog(state: &State) -> Node {
    let pids = state.quit_targets();
    let name = state.selection_name();
    let many = pids.len() > 1;
    let title = match (state.force, many) {
        (true, true) => format!("Force quit {name} ({} processes)?", pids.len()),
        (true, false) => format!("Force quit {name}?"),
        (false, true) => format!("Quit {name} ({} processes)?", pids.len()),
        (false, false) => format!("Quit {name}?"),
    };
    let desc = if state.force {
        "It stops at once. Unsaved changes are lost."
    } else {
        "An app is asked to quit, as Quit in its menu does. Other processes get a terminate signal and can lose unsaved work."
    };
    let ok_label = if state.force { "Force Quit" } else { "Quit" };
    crate::view_card::modal_dialog(
        "dialog-quit",
        &title,
        desc,
        ok_label,
        state.force,
        |s, _, _| s.quit_selected(),
    )
}

fn value(line: &Line<'_>, sort: Sort) -> (String, u32) {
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
