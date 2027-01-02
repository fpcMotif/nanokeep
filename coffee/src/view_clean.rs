use coffee::*;

use crate::cleaner::{Category, Cleaner, Kind, Phase};
use crate::format::{ago, bytes, split_value_unit};
use crate::state::State;
use crate::view_card::{
    DANGER, MUTED, PANEL, RULE, STRIPE, TEXT, card, disk_map, header, label, modal_dialog,
};

const CHILD_ROWS: usize = 8;
const W_SIZE: f32 = 96.0;
const W_FILES: f32 = 90.0;
const W_MODIFIED: f32 = 120.0;
const ORANGE: u32 = 0xff9f0a;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Hero {
    Idle,
    Scanning,
    Cleaning,
    Found,
}

fn hero_of(cl: &Cleaner) -> Hero {
    match cl.phase {
        Phase::Scanning => Hero::Scanning,
        Phase::Cleaning => Hero::Cleaning,
        Phase::Idle if cl.scanned => Hero::Found,
        Phase::Idle => Hero::Idle,
    }
}

pub fn page(state: &State) -> Node {
    let cl = &state.cleaner;
    let now = state.now_unix();
    let status_node = cl.step().map(|spec| status_strip(spec.doing));

    col().size_full().child(page_header(state, now)).child(
        col()
            .key("clean-scroll")
            .w_full()
            .grow()
            .scroll_y()
            .indicators()
            .pb(20)
            .child(col().w_full().px(20).pt(14).pb(14).child(hero(state)))
            .child(status_node)
            .child(categories(state, now)),
    )
}

fn page_header(state: &State, now: i64) -> Node {
    let cl = &state.cleaner;
    let sub = match hero_of(cl) {
        Hero::Scanning => "Scanning…".to_owned(),
        Hero::Cleaning => "Cleaning…".to_owned(),
        Hero::Found => format!(
            "{} to clean · {}",
            bytes(cl.total()),
            ago(now, cl.scanned_at)
        ),
        Hero::Idle if cl.cancelled => "Scan stopped".to_owned(),
        Hero::Idle => String::new(),
    };
    let pause_label = if state.live { "Pause" } else { "Resume" };

    header("Cleanup", &sub)
        .gap(8)
        .child(
            native::button("Scan Again")
                .key("clean-rescan")
                .label("Scan Again")
                .enabled(cl.phase == Phase::Idle)
                .on_change(|s: &mut State, _, cx| s.start_scan(cx)),
        )
        .child(
            native::button(pause_label)
                .key("pause")
                .label(pause_label)
                .on_change(|s: &mut State, _, _| s.toggle_live()),
        )
}

fn hero(state: &State) -> Node {
    let cl = &state.cleaner;
    let hero_state = hero_of(cl);
    let sy = state.system;

    let heading = match hero_state {
        Hero::Idle => "Free space",
        Hero::Scanning => "Scanning…",
        Hero::Cleaning => "Cleaning…",
        Hero::Found => "Found to clean",
    };
    let amount = match hero_state {
        Hero::Idle => sy.disk_free,
        Hero::Scanning | Hero::Cleaning => cl.found(),
        Hero::Found => cl.total(),
    };
    let formatted = bytes(amount);
    let (num, unit) = split_value_unit(&formatted);
    let sub = match hero_state {
        Hero::Idle => "Scan to see what can be cleaned.".to_owned(),
        Hero::Scanning => "Looking through caches, logs and temporary files…".to_owned(),
        Hero::Cleaning => "Moving what you chose to the Trash…".to_owned(),
        Hero::Found => format!(
            "{} chosen · {} items",
            bytes(cl.selected_bytes()),
            cl.selected_items()
        ),
    };
    let action = match hero_state {
        Hero::Idle => native::default_button("Scan")
            .key("clean-scan")
            .label("Scan")
            .on_change(|s: &mut State, _, cx| s.start_scan(cx)),
        Hero::Scanning => native::button("Cancel")
            .key("clean-cancel")
            .label("Cancel")
            .on_change(|s: &mut State, _, _| s.cancel_scan()),
        Hero::Cleaning => native::spinner().w(20).h(20),
        Hero::Found => {
            let chosen = cl.selected_bytes();
            let title = format!("Clean {}", bytes(chosen));
            native::default_button(&title)
                .key("clean-run")
                .label(&title)
                .enabled(chosen > 0)
                .on_change(|s: &mut State, _, _| s.request_clean())
        }
    };

    card()
        .p(22)
        .gap(18)
        .child(
            row()
                .w_full()
                .gap(16)
                .items_center()
                .child(
                    row()
                        .w(52)
                        .h(52)
                        .shrink(0.0)
                        .items_center()
                        .justify_center()
                        .rounded(13)
                        .bg(rgb(ORANGE).alpha(0.18))
                        .child(symbol("sparkles").size(24).color(rgb(ORANGE))),
                )
                .child(
                    col()
                        .grow()
                        .min_w(0)
                        .gap(3)
                        .child(label(heading, 13.0, MUTED))
                        .child(
                            row()
                                .gap(5)
                                .items_end()
                                .child(label(num, 40.0, TEXT).bold().font(Font::TABULAR))
                                .when(!unit.is_empty(), |n| {
                                    n.child(col().pb(6).child(label(unit, 17.0, MUTED).weight(600)))
                                }),
                        )
                        .child(label(sub, 12.5, MUTED).truncate()),
                )
                .child(action),
        )
        .child(disk_map(state, "disk-map", true))
}

fn status_strip(doing: &str) -> Node {
    col()
        .w_full()
        .child(row().w_full().h(1).bg(rgb(RULE)))
        .child(
            row()
                .w_full()
                .h(34)
                .px(20)
                .gap(10)
                .items_center()
                .bg(rgb(PANEL))
                .child(native::spinner().w(14).h(14))
                .child(label(doing, 12.5, MUTED).key("scan-status")),
        )
}

fn categories(state: &State, now: i64) -> Node {
    let cl = &state.cleaner;
    let mut order: Vec<usize> = (0..cl.cats.len()).collect();
    if cl.scanned {
        order.sort_by(|&l, &r| cl.cats[r].bytes().cmp(&cl.cats[l].bytes()));
    }

    let head = row()
        .w_full()
        .h(26)
        .px(20)
        .gap(8)
        .items_center()
        .border_t(1, rgb(RULE))
        .border_b(1, rgb(RULE))
        .child(col_cell(0.0, false, label("Name", 11.0, MUTED)))
        .child(col_cell(
            W_SIZE,
            true,
            label("Size", 11.0, if cl.scanned { TEXT } else { MUTED }),
        ))
        .child(col_cell(W_FILES, true, label("Files", 11.0, MUTED)))
        .child(col_cell(W_MODIFIED, true, label("Modified", 11.0, MUTED)));

    col().w_full().child(head).child(
        col().w_full().px(12).pt(4).children(
            order.into_iter().enumerate().map(|(row_idx, cat_idx)| {
                category(state, &cl.cats[cat_idx], cat_idx, row_idx, now)
            }),
        ),
    )
}

fn category(state: &State, cat: &Category, i: usize, row_idx: usize, now: i64) -> Node {
    let spec = cat.spec;
    let cl = &state.cleaner;
    let pending = cl.phase == Phase::Scanning && !cat.measured;
    let measuring = cl.step().is_some_and(|s| s.kind == spec.kind);
    let size = cat.bytes();
    let ready = !pending && size > 0;
    let expanded = state.expanded_cats.get(i).copied().unwrap_or(false);

    let chevron = if ready && !cat.items().is_empty() {
        let icon = if expanded {
            "chevron.down"
        } else {
            "chevron.right"
        };
        row()
            .key(format!("cat-toggle-{}", spec.kind.id()))
            .ax(Role::Button)
            .label(format!("Expand {}", spec.title))
            .w(16)
            .h(24)
            .shrink(0.0)
            .items_center()
            .justify_center()
            .cursor(Cursor::Pointer)
            .on_click(move |s: &mut State, _, _| s.toggle_cat(i))
            .child(symbol(icon).size(9).color(rgb(MUTED)))
    } else {
        row().w(16).shrink(0.0)
    };

    let check = if ready {
        native::checkbox("", cat.selected)
            .key(format!("cat-check-{}", spec.kind.id()))
            .label(format!("Select {}", spec.title))
            .w(18)
            .shrink(0.0)
            .on_change(move |s: &mut State, e, _| {
                let want = e.value > 0.5;
                if s.cleaner.cats.get(i).is_some_and(|c| c.selected != want) {
                    s.toggle_cat_selected(i);
                }
            })
    } else {
        row().w(18).shrink(0.0)
    };

    let main_row = row()
        .w_full()
        .h(34)
        .px(8)
        .gap(8)
        .items_center()
        .child(chevron)
        .child(check)
        .child(
            row()
                .w(20)
                .h(20)
                .shrink(0.0)
                .items_center()
                .justify_center()
                .rounded(5)
                .bg(rgb(spec.color).alpha(0.16))
                .child(symbol(spec.kind.icon()).size(10).color(rgb(spec.color))),
        )
        .child(
            row()
                .grow()
                .min_w(0)
                .gap(7)
                .items_center()
                .child(label(spec.title, 13.0, TEXT).weight(600).shrink(0.0))
                .child(label(spec.desc, 12.0, MUTED).truncate()),
        );

    let main_row = if cat.found.denied && size == 0 && !pending {
        main_row.child(
            native::button("Allow Full Disk Access")
                .key(format!("allow-fda-{}", spec.kind.id()))
                .label("Allow Full Disk Access")
                .on_change(|s: &mut State, _, cx| s.request_access(cx)),
        )
    } else if measuring {
        main_row.child(
            row()
                .w(W_SIZE + W_FILES + W_MODIFIED + 16.0)
                .shrink(0.0)
                .justify_end()
                .items_center()
                .child(label("Measuring…", 11.5, MUTED)),
        )
    } else {
        let has = size > 0;
        main_row
            .child(col_cell(
                W_SIZE,
                true,
                label(
                    if has { bytes(size) } else { "–".to_owned() },
                    11.5,
                    if has { TEXT } else { MUTED },
                )
                .font(Font::TABULAR),
            ))
            .child(col_cell(
                W_FILES,
                true,
                label(
                    if has {
                        cat.files().to_string()
                    } else {
                        "–".to_owned()
                    },
                    11.5,
                    MUTED,
                )
                .font(Font::TABULAR),
            ))
            .child(col_cell(
                W_MODIFIED,
                true,
                label(
                    if has {
                        ago(now, cat.newest())
                    } else {
                        "–".to_owned()
                    },
                    11.5,
                    MUTED,
                )
                .truncate(),
            ))
    };

    let note = (cat.selected && size > 0 && !spec.note.is_empty() && !pending).then(|| {
        let danger = cl.selected_forever() && (spec.forever || spec.kind == Kind::Developer);
        let color = if danger { DANGER } else { MUTED };
        let icon = if danger {
            "exclamationmark.triangle.fill"
        } else {
            "info.circle"
        };
        row()
            .w_full()
            .pl(84)
            .pr(12)
            .pb(8)
            .gap(6)
            .items_center()
            .child(symbol(icon).size(11).color(rgb(color)))
            .child(label(spec.note, 11.5, color).truncate())
    });

    col()
        .key(format!("cat-{}", spec.kind.id()))
        .w_full()
        .rounded(8)
        .when(row_idx % 2 == 1, |n| n.bg(rgb(STRIPE)))
        .child(main_row)
        .child(note)
        .when(expanded && !pending, |n| n.child(children(cat, now)))
}

fn children(cat: &Category, now: i64) -> Node {
    let items = cat.items();
    let shown = items.len().min(CHILD_ROWS);
    let rest_node = (items.len() > CHILD_ROWS).then(|| {
        let rest_bytes: u64 = items[CHILD_ROWS..].iter().map(|it| it.size.bytes).sum();
        row()
            .w_full()
            .h(26)
            .pl(84)
            .pr(8)
            .items_center()
            .child(label(
                format!(
                    "and {} more · {}",
                    items.len() - CHILD_ROWS,
                    bytes(rest_bytes)
                ),
                11.5,
                MUTED,
            ))
    });

    col()
        .w_full()
        .children(items[..shown].iter().enumerate().map(|(n, it)| {
            let base = it
                .path
                .file_name()
                .map(|s| s.to_string_lossy().into_owned())
                .unwrap_or_default();
            let repo_name = it
                .repo
                .as_ref()
                .and_then(|r| r.file_name().map(|s| s.to_string_lossy().into_owned()));
            row()
                .key(format!("cat-{}-item-{n}", cat.spec.kind.id()))
                .w_full()
                .h(26)
                .pl(84)
                .pr(8)
                .gap(8)
                .items_center()
                .child(
                    row()
                        .grow()
                        .min_w(0)
                        .gap(6)
                        .items_center()
                        .when(repo_name.is_some(), |r| {
                            r.child(symbol("arrow.triangle.branch").size(10).color(rgb(MUTED)))
                        })
                        .child(label(base, 12.0, TEXT).truncate())
                        .child(repo_name.map(|repo| label(repo, 11.0, MUTED).truncate())),
                )
                .child(col_cell(
                    W_SIZE,
                    true,
                    label(bytes(it.size.bytes), 11.5, TEXT).font(Font::TABULAR),
                ))
                .child(col_cell(
                    W_FILES,
                    true,
                    label(it.size.files, 11.5, MUTED).font(Font::TABULAR),
                ))
                .child(col_cell(
                    W_MODIFIED,
                    true,
                    label(ago(now, it.size.newest), 11.5, MUTED).truncate(),
                ))
        }))
        .child(rest_node)
}

pub fn dialog(state: &State) -> Node {
    let cl = &state.cleaner;
    let forever = cl.selected_forever();
    let title = format!("Clean {}?", bytes(cl.selected_bytes()));
    let desc = if forever {
        "Caches, logs and other files move to the Trash. Git removes clean worktrees, and what is already in the Trash is deleted for good."
    } else {
        "The files move to the Trash. Apps make their caches again as they need them."
    };
    modal_dialog(
        "dialog-clean",
        &title,
        desc,
        "Clean",
        forever,
        |s, _, cx| s.run_clean(cx),
    )
}

fn col_cell(width: f32, right: bool, content: Node) -> Node {
    let node = row().items_center();
    let node = if width > 0.0 {
        node.w(width).shrink(0.0)
    } else {
        node.grow().min_w(0)
    };
    let node = if right { node.justify_end() } else { node };
    node.child(content)
}
