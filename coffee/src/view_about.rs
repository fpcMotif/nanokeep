use coffee::*;

use crate::format::{bytes, installed_gb, started_at, uptime};
use crate::state::State;
use crate::view_card::{
    ABOUT_TINT, CPU_TINT, DISK_TINT, HOVER, MUTED, NETWORK_TINT, TEXT, card, half, head, kv, label,
    mono, page_header, pair,
};

pub fn symbol_for(name: &str) -> &'static str {
    if name.starts_with("MacBook") {
        "laptopcomputer"
    } else if name.starts_with("Mac mini") {
        "macmini"
    } else if name.starts_with("Mac Studio") {
        "macstudio"
    } else if name.starts_with("Mac Pro") {
        "macpro.gen3"
    } else {
        "desktopcomputer"
    }
}

pub fn page(state: &State) -> Node {
    let mc = &state.machine;
    let sy = state.system;
    let up = uptime(state.now_unix().saturating_sub(mc.boot));
    let cpu_cores = if mc.performance > 0 {
        format!(
            "{} ({} Performance, {} Efficiency)",
            mc.cores, mc.performance, mc.efficiency
        )
    } else {
        mc.cores.to_string()
    };

    col()
        .size_full()
        .child(page_header(state, "About This Mac", &mc.name, false))
        .child(
            col()
                .key("about-scroll")
                .w_full()
                .grow()
                .scroll_y()
                .indicators()
                .px(20)
                .pt(14)
                .pb(20)
                .gap(14)
                .child(hero(state, &up))
                .child(
                    pair()
                        .child(
                            half()
                                .child(head("cpu", CPU_TINT, "Hardware"))
                                .child(kv("Model", &mc.name))
                                .child(kv("Model identifier", &mc.model))
                                .child(kv("Chip", &mc.chip))
                                .child(kv("CPU cores", &cpu_cores))
                                .child(kv("GPU cores", &mc.gpu_cores.to_string()))
                                .child(kv("Memory", &installed_gb(mc.memory)))
                                .child(kv(
                                    "Architecture",
                                    if mc.arm { "Apple silicon" } else { "Intel" },
                                ))
                                .child(serial_row(state)),
                        )
                        .child(
                            half()
                                .child(head("apple.logo", ABOUT_TINT, "Software"))
                                .child(kv("System", &format!("macOS {}", mc.os)))
                                .child(kv("Build", &mc.build))
                                .child(kv("Kernel", &format!("Darwin {}", mc.kernel)))
                                .child(kv("Computer name", &mc.host))
                                .child(kv("Started", &started_at(mc.boot)))
                                .child(kv("Uptime", &up))
                                .child(kv("Processes", &state.procs.len().to_string())),
                        ),
                )
                .child(
                    pair()
                        .child(
                            half()
                                .child(head("display", NETWORK_TINT, "Displays"))
                                .when(mc.displays.is_empty(), |n| {
                                    n.child(label("No display detected", 12.5, MUTED))
                                })
                                .children(mc.displays.iter().enumerate().map(|(i, d)| {
                                    let title = if d.main {
                                        "Main display".to_owned()
                                    } else {
                                        format!("Display {}", i + 1)
                                    };
                                    kv(&title, &format!("{} × {} @{}x", d.width, d.height, d.scale))
                                        .key(format!("display-{i}"))
                                })),
                        )
                        .child(
                            half()
                                .child(head("internaldrive", DISK_TINT, "Storage"))
                                .child(kv(
                                    &mc.volume,
                                    &format!(
                                        "{} free of {}",
                                        bytes(sy.disk_free),
                                        bytes(sy.disk_total)
                                    ),
                                )),
                        ),
                )
                .child(credit_row()),
        )
}

fn hero(state: &State, up: &str) -> Node {
    let mc = &state.machine;
    let spec_line = format!(
        "{} · {} · {}-core CPU · {}-core GPU",
        mc.chip,
        installed_gb(mc.memory),
        mc.cores,
        mc.gpu_cores
    );

    card()
        .row_dir()
        .px(28)
        .py(24)
        .gap(24)
        .items_center()
        .child(
            row()
                .w(104)
                .h(104)
                .shrink(0.0)
                .items_center()
                .justify_center()
                .rounded(24)
                .bg(rgb(TEXT).alpha(0.05))
                .child(
                    symbol(symbol_for(&mc.name))
                        .size(54)
                        .color(rgb(TEXT).alpha(0.82)),
                ),
        )
        .child(
            col()
                .grow()
                .min_w(0)
                .gap(4)
                .child(label(&mc.name, 26.0, TEXT).bold().truncate())
                .child(label(spec_line, 13.5, MUTED).truncate())
                .child(
                    row()
                        .gap(8)
                        .pt(10)
                        .items_center()
                        .child(chip_badge(
                            "apple.logo",
                            &format!("macOS {}", mc.os),
                            &mc.build,
                        ))
                        .child(chip_badge("clock", "Up", up)),
                ),
        )
}

fn chip_badge(icon: &str, title: &str, detail: &str) -> Node {
    row()
        .px(10)
        .h(26)
        .gap(6)
        .items_center()
        .rounded_full()
        .bg(rgb(TEXT).alpha(0.06))
        .child(symbol(icon).size(11).color(rgb(MUTED)))
        .child(label(title, 12.0, TEXT).weight(600))
        .child(label(detail, 12.0, MUTED))
}

fn serial_row(state: &State) -> Node {
    row()
        .key("serial")
        .w_full()
        .h(24)
        .gap(8)
        .items_center()
        .child(
            row()
                .grow()
                .min_w(0)
                .child(label("Serial number", 12.5, MUTED)),
        )
        .child(if state.show_serial {
            mono(&state.machine.serial, 12.5, TEXT)
                .weight(600)
                .key("serial-value")
        } else {
            native::button("Show")
                .key("show-serial")
                .label("Show Serial Number")
                .on_change(|s: &mut State, _, _| s.reveal_serial())
        })
}

fn credit_row() -> Node {
    row().w_full().justify_center().pt(4).child(
        row()
            .key("coffee-credit")
            .ax(Role::Button)
            .label("Made with Coffee")
            .cursor(Cursor::Pointer)
            .px(10)
            .py(4)
            .rounded(6)
            .hover(|n| n.bg(rgb(HOVER)))
            .on_click(|_: &mut State, _, cx| cx.open_url("https://instant.coffee"))
            .child(label("Made with Coffee", 11.5, MUTED)),
    )
}
