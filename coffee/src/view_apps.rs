use coffee::*;

use crate::apps::{AppSort, Kind};
use crate::format::{ago, bytes};
use crate::state::State;
use crate::view_card::{ACCENT, HOVER, MUTED, OK, RULE, STRIPE, TEXT, WARN, dot, header, label};

const ROW_H: f32 = 26.0;

const COLUMNS: [(AppSort, &str, f32, bool); 6] = [
    (AppSort::Name, "Name", 0.0, false),
    (AppSort::Version, "Version", 100.0, false),
    (AppSort::Size, "Size", 82.0, true),
    (AppSort::Kind, "Kind", 104.0, false),
    (AppSort::Opened, "Last Opened", 112.0, false),
    (AppSort::Source, "Source", 80.0, false),
];

pub fn page(state: &State) -> Node {
    col()
        .size_full()
        .child(page_header(state))
        .child(heads(state))
        .child(if state.app_rows.is_empty() {
            empty(state)
        } else {
            rows(state)
        })
}

fn page_header(state: &State) -> Node {
    let sub = if state.apps_measuring {
        format!("{} apps · measuring sizes…", state.apps.len())
    } else {
        let total: u64 = state.apps.iter().map(|a| a.size.bytes).sum();
        format!("{} apps · {}", state.apps.len(), bytes(total))
    };
    let has_selection = state.selected_app().is_some();

    header("Apps", &sub)
        .gap(8)
        .child(
            native::search_field(&state.app_query)
                .key("app-search")
                .label("Search Apps")
                .w(150)
                .on_change(|s: &mut State, e, _| s.find_app(e.text)),
        )
        .child(
            native::button("Reload")
                .key("apps-reload")
                .label("Reload")
                .enabled(!state.apps_measuring)
                .on_change(|s: &mut State, _, cx| {
                    s.app_selected = None;
                    s.load_apps(cx);
                }),
        )
        .child(
            native::button("Uninstall")
                .key("apps-uninstall")
                .label("Uninstall")
                .enabled(has_selection)
                .on_change(|s: &mut State, _, _| s.request_uninstall()),
        )
}

fn heads(state: &State) -> Node {
    row()
        .h(26)
        .shrink(0.0)
        .px(20)
        .gap(8)
        .items_center()
        .border_b(1, rgb(RULE))
        .child(row().w(18).shrink(0.0))
        .children(COLUMNS.map(|(sort, title, width, right)| {
            let chosen = state.app_sort == sort;
            let arrow = match (chosen, sort.ascends_first() != state.app_reversed) {
                (false, _) => "",
                (true, true) => " ↑",
                (true, false) => " ↓",
            };
            let color = if chosen { TEXT } else { MUTED };
            cell(
                width,
                right,
                label(format!("{title}{arrow}"), 11.0, color).truncate(),
            )
            .key(format!("app-sort-{}", sort.id()))
            .ax(Role::Button)
            .label(title)
            .cursor(Cursor::Pointer)
            .on_click(move |s: &mut State, _, _| s.sort_apps_by(sort))
        }))
}

fn rows(state: &State) -> Node {
    list(state.app_rows.len())
        .key("apps-list")
        .grow()
        .indicators()
        .item_height(ROW_H)
        .item(|s: &State, at| match s.app_rows.get(at).copied() {
            Some(index) => app_row(s, index, at, s.now_unix()),
            None => row().h(ROW_H),
        })
}

fn app_row(state: &State, index: usize, at: usize, now: i64) -> Node {
    let Some(info) = state.apps.get(index) else {
        return row().h(ROW_H);
    };
    let selected = state.app_selected == Some(index);
    let running = state.app_running(info);
    let version = if info.version.is_empty() {
        "–"
    } else {
        info.version.as_str()
    };
    let size = if info.measured {
        bytes(info.size.bytes)
    } else {
        "…".to_owned()
    };
    let kind_color = if info.kind == Kind::Intel {
        WARN
    } else {
        MUTED
    };
    let opened = ago(now, info.last_opened);
    let source = if info.app_store { "App Store" } else { "Other" };

    row()
        .key(format!("app-{index}"))
        .ax(Role::Row)
        .ax_selected(selected)
        .label(&info.name)
        .h(ROW_H)
        .w_full()
        .px(20)
        .gap(8)
        .items_center()
        .cursor(Cursor::Pointer)
        .when(selected, |n| n.bg(rgb(ACCENT).alpha(0.20)))
        .when(!selected && at % 2 == 1, |n| n.bg(rgb(STRIPE)))
        .when(!selected, |n| n.hover(|h| h.bg(rgb(HOVER))))
        .on_click(move |s: &mut State, _, _| s.select_app(index))
        .child(
            row()
                .w(18)
                .h(18)
                .shrink(0.0)
                .items_center()
                .justify_center()
                .when(running, |n| n.child(dot(6.0, rgb(OK)))),
        )
        .child(cell(0.0, false, label(&info.name, 12.5, TEXT).truncate()))
        .child(cell(
            COLUMNS[1].2,
            false,
            label(version, 12.0, MUTED).truncate(),
        ))
        .child(cell(
            COLUMNS[2].2,
            true,
            label(size, 11.5, TEXT).font(Font::TABULAR).truncate(),
        ))
        .child(cell(
            COLUMNS[3].2,
            false,
            label(info.kind.title(), 12.0, kind_color).truncate(),
        ))
        .child(cell(
            COLUMNS[4].2,
            false,
            label(opened, 12.0, MUTED).truncate(),
        ))
        .child(cell(
            COLUMNS[5].2,
            false,
            label(source, 12.0, MUTED).truncate(),
        ))
}

fn empty(state: &State) -> Node {
    let message = if !state.apps_loaded {
        "Loading apps…"
    } else if state.apps.is_empty() {
        "No apps found"
    } else {
        "No apps match"
    };
    col()
        .key("apps-empty")
        .label(message)
        .grow()
        .items_center()
        .justify_center()
        .child(label(message, 12.0, MUTED))
}

pub fn dialog(state: &State) -> Node {
    let Some(info) = state.selected_app() else {
        return row();
    };
    let open = state.app_running(info);
    let title = format!("Move {} to the Trash?", info.name);
    let desc = if open {
        "It is open now. Quit it first."
    } else {
        "Its settings and data stay. You can put it back from the Trash."
    };
    crate::view_card::modal_dialog(
        "dialog-uninstall",
        &title,
        desc,
        "Move to Trash",
        true,
        |s, _, _| s.uninstall_selected(),
    )
}

fn cell(width: f32, right: bool, content: Node) -> Node {
    let node = row().items_center();
    let node = if width > 0.0 {
        node.w(width).shrink(0.0)
    } else {
        node.grow().min_w(0)
    };
    let node = if right { node.justify_end() } else { node };
    node.child(content)
}
