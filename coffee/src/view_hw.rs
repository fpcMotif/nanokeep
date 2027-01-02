use coffee::*;

use crate::cleaner;
use crate::format;
use crate::groups::Sort;
use crate::metrics::{Pressure, Sample};
use crate::state::{Page, State};
use crate::view_card::{
    self as card, ABOUT_TINT, APP_COLOR, CACHED_COLOR, CARD, CARD_SHADOW, COMPRESSED_COLOR,
    CPU_TINT, DISK_TINT, DOWNLOAD_COLOR, ENERGY_TINT, GPU_TINT, HOVER, MEMORY_TINT, MUTED,
    NETWORK_TINT, RADIUS, READ_COLOR, RULE, SYSTEM_COLOR, TEXT, UPLOAD_COLOR, USER_COLOR,
    WIRED_COLOR, WRITE_COLOR,
};

fn cpu_user(s: &Sample) -> f32 {
    s.cpu_user
}
fn cpu_system(s: &Sample) -> f32 {
    s.cpu_system
}
fn mem_wired(s: &Sample) -> f32 {
    s.mem_wired
}
fn mem_compressed(s: &Sample) -> f32 {
    s.mem_compressed
}
fn mem_app(s: &Sample) -> f32 {
    s.mem_app
}
fn gpu_load(s: &Sample) -> f32 {
    s.gpu
}
fn disk_read(s: &Sample) -> f32 {
    s.disk_read
}
fn disk_write(s: &Sample) -> f32 {
    s.disk_write
}
fn net_in(s: &Sample) -> f32 {
    s.net_in
}
fn net_out(s: &Sample) -> f32 {
    s.net_out
}
fn power_draw(s: &Sample) -> f32 {
    s.power
}

pub const CPU_SERIES: &[card::Series] = &[
    card::Series {
        color: SYSTEM_COLOR,
        value: cpu_system,
    },
    card::Series {
        color: USER_COLOR,
        value: cpu_user,
    },
];

pub const MEMORY_SERIES: &[card::Series] = &[
    card::Series {
        color: WIRED_COLOR,
        value: mem_wired,
    },
    card::Series {
        color: COMPRESSED_COLOR,
        value: mem_compressed,
    },
    card::Series {
        color: APP_COLOR,
        value: mem_app,
    },
];

pub const GPU_SERIES: &[card::Series] = &[card::Series {
    color: GPU_TINT,
    value: gpu_load,
}];

pub const DISK_SERIES: &[card::Series] = &[
    card::Series {
        color: READ_COLOR,
        value: disk_read,
    },
    card::Series {
        color: WRITE_COLOR,
        value: disk_write,
    },
];

pub const NET_SERIES: &[card::Series] = &[
    card::Series {
        color: DOWNLOAD_COLOR,
        value: net_in,
    },
    card::Series {
        color: UPLOAD_COLOR,
        value: net_out,
    },
];

pub const POWER_SERIES: &[card::Series] = &[card::Series {
    color: ENERGY_TINT,
    value: power_draw,
}];

fn body() -> Node {
    col()
        .w_full()
        .grow()
        .min_w(0)
        .scroll_y()
        .indicators()
        .px(20)
        .pt(16)
        .pb(20)
        .gap(14)
}

pub fn disk_max(state: &State) -> f32 {
    let since = state.since_t();
    let h = &state.metrics.history;
    let mut m = 1e6f32;
    for i in (0..h.len()).rev() {
        let s = h.get(i);
        if s.t < since {
            break;
        }
        m = m.max(s.disk_read + s.disk_write);
    }
    m * 1.1
}

pub fn net_max(state: &State) -> f32 {
    let since = state.since_t();
    let h = &state.metrics.history;
    let mut m = 100e3f32;
    for i in (0..h.len()).rev() {
        let s = h.get(i);
        if s.t < since {
            break;
        }
        m = m.max(s.net_in + s.net_out);
    }
    m * 1.1
}

pub fn power_max(state: &State) -> f32 {
    let since = state.since_t();
    (state.metrics.history.peak(since, power_draw) * 1.1).max(5.0)
}

pub fn pressure_color(p: Pressure) -> u32 {
    match p {
        Pressure::Normal => MEMORY_TINT,
        Pressure::Elevated => 0xff9500,
        Pressure::Critical => 0xff3b30,
    }
}

pub fn temp_text(t: f32) -> String {
    if t > 0.0 {
        format!("{t:.0} °C")
    } else {
        "–".to_owned()
    }
}

fn memory_slices(state: &State) -> [card::Slice; 5] {
    let m = &state.metrics.memory;
    [
        card::Slice {
            color: rgb(APP_COLOR),
            value: m.app as f32,
        },
        card::Slice {
            color: rgb(WIRED_COLOR),
            value: m.wired as f32,
        },
        card::Slice {
            color: rgb(COMPRESSED_COLOR),
            value: m.compressed as f32,
        },
        card::Slice {
            color: rgb(CACHED_COLOR),
            value: m.cached as f32,
        },
        card::Slice {
            color: rgb(RULE),
            value: m.free() as f32,
        },
    ]
}

fn memory_by_type(state: &State) -> Node {
    let m = &state.metrics.memory;
    let slices = memory_slices(state);
    let used_frac = m.used() as f32 / m.total.max(1) as f32;
    let rows = [
        ("App", m.app, slices[0].color),
        ("Wired", m.wired, slices[1].color),
        ("Compressed", m.compressed, slices[2].color),
        ("Cached", m.cached, slices[3].color),
        ("Free", m.free(), slices[4].color),
    ];

    card::half()
        .child(card::head("memorychip", MEMORY_TINT, "Memory by Type"))
        .child(
            row()
                .w_full()
                .gap(18)
                .items_center()
                .child(card::donut(
                    104.0,
                    slices.to_vec(),
                    &format!("{:.0}%", used_frac * 100.0),
                    "in use",
                ))
                .child(col().grow().min_w(0).gap(1).children(rows.into_iter().map(
                    |(name, value, color)| {
                        row()
                            .key(name)
                            .w_full()
                            .h(20)
                            .gap(7)
                            .items_center()
                            .child(card::dot(7.0, color))
                            .child(
                                row()
                                    .grow()
                                    .min_w(0)
                                    .child(card::label(name, 12.0, TEXT).truncate()),
                            )
                            .child(card::label(format::bytes(value), 12.0, MUTED))
                    },
                ))),
        )
}

struct TileSpec<'a> {
    key: &'a str,
    chart_key: &'a str,
    page: Page,
    icon: &'a str,
    tint: u32,
    title: &'a str,
    lbl: String,
    value: String,
    unit: String,
    stats: [(&'a str, String); 3],
    series: &'static [card::Series],
    max: f32,
    tag: Option<(&'a str, u32)>,
}

fn hw_tile(state: &State, t: TileSpec<'_>) -> Node {
    let page = t.page;
    let tag_node = t.tag.map(|(text, color)| card::tag(text, color));
    col()
        .key(t.key)
        .ax(Role::Button)
        .label(format!("Open {}", t.title))
        .cursor(Cursor::Pointer)
        .grow()
        .min_w(0)
        .p(16)
        .gap(10)
        .rounded(RADIUS)
        .bg(rgb(CARD))
        .border(1, rgb(RULE))
        .shadow(CARD_SHADOW)
        .hover(|n| n.bg(rgb(HOVER)))
        .on_click(move |s: &mut State, _, cx| s.switch_page(page, cx))
        .child(
            card::head(t.icon, t.tint, t.title)
                .child(tag_node)
                .child(symbol("chevron.right").size(10).color(rgb(MUTED))),
        )
        .child(card::big(&t.lbl, &t.value, &t.unit))
        .child(
            row()
                .w_full()
                .gap(10)
                .children(t.stats.iter().map(|(l, v)| card::stat(l, v, ""))),
        )
        .child(card::chart(
            state,
            t.chart_key,
            t.tint,
            t.series,
            card::ChartOpts {
                rows: 6,
                dot: 4.0,
                gap: 2.5,
                axis: false,
                max: t.max,
                pad: 8.0,
                height: 0.0,
            },
        ))
}

fn cleanup_banner(state: &State) -> Node {
    const CLEAN_ORANGE: u32 = 0xff9f0a;
    let cl = &state.cleaner;
    let title = match cl.phase {
        cleaner::Phase::Scanning => "Looking through caches, logs and temporary files…".to_owned(),
        cleaner::Phase::Cleaning => "Cleaning…".to_owned(),
        cleaner::Phase::Idle if cl.scanned => {
            format!("{} found to clean", format::bytes(cl.total()))
        }
        cleaner::Phase::Idle => "Cleanup hasn't looked yet".to_owned(),
    };
    let btn_label = if cl.scanned { "Review" } else { "Scan" };
    let scanned = cl.scanned;

    row()
        .w_full()
        .p(16)
        .gap(12)
        .items_center()
        .rounded(RADIUS)
        .bg(rgb(CARD))
        .border(1, rgb(RULE))
        .shadow(CARD_SHADOW)
        .child(
            row()
                .w(36)
                .h(36)
                .shrink(0.0)
                .items_center()
                .justify_center()
                .rounded(10)
                .bg(rgb(CLEAN_ORANGE).alpha(0.16))
                .child(symbol("sparkles").size(17).color(rgb(CLEAN_ORANGE))),
        )
        .child(
            col()
                .grow()
                .min_w(0)
                .gap(2)
                .child(card::label(title, 14.0, TEXT).weight(600).truncate())
                .child(
                    card::label(
                        "Caches, logs, package caches, developer data, temporary files, installers and the Trash",
                        12.0,
                        MUTED,
                    )
                    .truncate(),
                ),
        )
        .child(
            native::default_button(btn_label)
                .key("overview-clean-btn")
                .label(btn_label)
                .on_change(move |s: &mut State, _, cx| {
                    if !scanned && s.cleaner.phase == cleaner::Phase::Idle {
                        s.start_scan(cx);
                    }
                    s.switch_page(Page::Cleanup, cx);
                }),
        )
}

pub fn overview_page(state: &State) -> Node {
    let m = &state.metrics;
    let sy = state.system;
    let start = state.since_t();

    let mem_used_str = format::bytes(m.memory.used());
    let (mem_val, mem_unit) = format::split_value_unit(&mem_used_str);
    let mem_tag = (m.memory.level != Pressure::Normal)
        .then(|| (m.memory.level.title(), pressure_color(m.memory.level)));

    let disk_free_str = format::bytes(sy.disk_free);
    let (disk_val, disk_unit) = format::split_value_unit(&disk_free_str);

    let net_down_str = format::rate(m.net.in_rate);
    let (net_val, net_unit) = format::split_value_unit(&net_down_str);

    let power_str = format::watts(sy.power);
    let (power_val, power_unit) = format::split_value_unit(&power_str);

    let app_mem_total: u64 = state.everyone.groups.iter().map(|g| g.memory).sum();

    let row1 = card::pair()
        .child(hw_tile(
            state,
            TileSpec {
                key: "card-cpu",
                chart_key: "mini-cpu",
                page: Page::Cpu,
                icon: "cpu",
                tint: CPU_TINT,
                title: "CPU",
                lbl: "Now".to_owned(),
                value: format!("{:.0}", m.cpu.busy()),
                unit: "%".to_owned(),
                stats: [
                    ("User", format!("{:.0}%", m.cpu.user)),
                    ("System", format!("{:.0}%", m.cpu.system)),
                    ("Temperature", temp_text(m.temps.cpu)),
                ],
                series: CPU_SERIES,
                max: 100.0,
                tag: None,
            },
        ))
        .child(hw_tile(
            state,
            TileSpec {
                key: "card-memory",
                chart_key: "mini-memory",
                page: Page::Memory,
                icon: "memorychip",
                tint: MEMORY_TINT,
                title: "Memory",
                lbl: format!("In use of {}", format::bytes(m.memory.total)),
                value: mem_val.to_owned(),
                unit: mem_unit.to_owned(),
                stats: [
                    ("App", format::bytes(m.memory.app)),
                    ("Wired", format::bytes(m.memory.wired)),
                    ("Compressed", format::bytes(m.memory.compressed)),
                ],
                series: MEMORY_SERIES,
                max: 1.0,
                tag: mem_tag,
            },
        ))
        .child(hw_tile(
            state,
            TileSpec {
                key: "card-gpu",
                chart_key: "mini-gpu",
                page: Page::Gpu,
                icon: "cube",
                tint: GPU_TINT,
                title: "GPU",
                lbl: state.machine.chip.clone(),
                value: format!("{:.1}", m.gpu.device),
                unit: "%".to_owned(),
                stats: [
                    ("Memory", format::bytes(m.gpu.in_use)),
                    (
                        "Average",
                        format!("{:.0}%", m.history.average(start, gpu_load)),
                    ),
                    ("Peak", format!("{:.0}%", m.history.peak(start, gpu_load))),
                ],
                series: GPU_SERIES,
                max: 100.0,
                tag: None,
            },
        ));

    let row2 = card::pair()
        .child(hw_tile(
            state,
            TileSpec {
                key: "card-disk",
                chart_key: "mini-disk",
                page: Page::Disk,
                icon: "internaldrive",
                tint: DISK_TINT,
                title: "Disk",
                lbl: format!("Free of {}", format::bytes(sy.disk_total)),
                value: disk_val.to_owned(),
                unit: disk_unit.to_owned(),
                stats: [
                    ("Reading", format::rate(m.disk.read)),
                    ("Writing", format::rate(m.disk.write)),
                    ("Written", format::bytes(m.disk.written_total)),
                ],
                series: DISK_SERIES,
                max: disk_max(state),
                tag: None,
            },
        ))
        .child(hw_tile(
            state,
            TileSpec {
                key: "card-network",
                chart_key: "mini-network",
                page: Page::Network,
                icon: "network",
                tint: NETWORK_TINT,
                title: "Network",
                lbl: "Downloading".to_owned(),
                value: net_val.to_owned(),
                unit: net_unit.to_owned(),
                stats: [
                    ("Uploading", format::rate(m.net.out_rate)),
                    ("Received", format::bytes(m.net.received)),
                    ("Sent", format::bytes(m.net.sent)),
                ],
                series: NET_SERIES,
                max: net_max(state),
                tag: None,
            },
        ))
        .child(hw_tile(
            state,
            TileSpec {
                key: "card-energy",
                chart_key: "mini-energy",
                page: Page::Energy,
                icon: "bolt.fill",
                tint: ENERGY_TINT,
                title: "Power",
                lbl: "Apps drawing".to_owned(),
                value: power_val.to_owned(),
                unit: power_unit.to_owned(),
                stats: [
                    (
                        "Average",
                        format::watts(m.history.average(start, power_draw)),
                    ),
                    ("Processor", temp_text(m.temps.cpu)),
                    ("Thermal", m.thermal.title().to_owned()),
                ],
                series: POWER_SERIES,
                max: power_max(state),
                tag: None,
            },
        ));

    let row3 =
        card::pair()
            .child(memory_by_type(state))
            .child(
                card::half()
                    .child(
                        card::head("square.grid.2x2", MEMORY_TINT, "Memory by App").child(
                            card::label(
                                format!("{} in all", format::bytes(app_mem_total)),
                                11.5,
                                MUTED,
                            ),
                        ),
                    )
                    .child(card::treemap(state, 104.0)),
            )
            .child(
                card::half()
                    .child(card::head("bolt.fill", ENERGY_TINT, "Energy by App").child(
                        card::label(format!("{} in all", format::watts(sy.power)), 11.5, MUTED),
                    ))
                    .child(card::energy_rows(state, 4)),
            );

    col()
        .size_full()
        .child(card::page_header(
            state,
            "Overview",
            &state.machine.name,
            true,
        ))
        .child(
            body()
                .child(row1)
                .child(row2)
                .child(row3)
                .child(cleanup_banner(state)),
        )
}

pub fn cpu_page(state: &State) -> Node {
    let m = &state.metrics;
    let mc = &state.machine;
    let since = state.since_t();
    let sub = format!(
        "{} · {} Performance + {} Efficiency cores",
        mc.chip, mc.performance, mc.efficiency
    );
    let hottest = if m.temps.cpu_max > 0.0 {
        format!("hottest {:.0} °C", m.temps.cpu_max)
    } else {
        String::new()
    };
    let avg = m.history.average(since, cpu_user) + m.history.average(since, cpu_system);

    let eff = m.cpu.efficiency.min(m.cpu.count);
    let perf_slice = &m.cpu.cores[eff..m.cpu.count];
    let eff_slice = &m.cpu.cores[..eff];

    let load = m.cpu.load;
    let saturated = load[0] > m.cpu.count.max(1) as f64;
    let load_1m = if saturated {
        format!("{:.1} · Saturated", load[0])
    } else {
        format!("{:.1}", load[0])
    };
    let uptime = format::uptime(state.now_unix().saturating_sub(mc.boot));

    let load_card = card::card()
        .child(
            card::head("cpu", CPU_TINT, "Processor Load")
                .child(card::legend(USER_COLOR, "User"))
                .child(card::legend(SYSTEM_COLOR, "System")),
        )
        .child(
            row()
                .w_full()
                .gap(16)
                .items_start()
                .child(col().w(150).shrink(0.0).child(card::big(
                    "Now",
                    &format!("{:.0}", m.cpu.busy()),
                    "%",
                )))
                .child(card::stat("User", &format!("{:.0}%", m.cpu.user), ""))
                .child(card::stat("System", &format!("{:.0}%", m.cpu.system), ""))
                .child(card::stat("Temperature", &temp_text(m.temps.cpu), &hottest))
                .child(card::stat("Average", &format!("{avg:.0}%"), "")),
        )
        .child(card::chart(
            state,
            "cpu-chart",
            CPU_TINT,
            CPU_SERIES,
            card::ChartOpts {
                rows: 16,
                ..card::ChartOpts::default()
            },
        ));

    let cores_card = card::half()
        .child(
            card::head("square.grid.3x3", CPU_TINT, "Cores").child(card::label(
                format!("{} logical processors", m.cpu.count),
                11.5,
                MUTED,
            )),
        )
        .child(core_group("Performance Cores", perf_slice, eff, CPU_TINT))
        .when(eff > 0, |n| {
            n.child(core_group("Efficiency Cores", eff_slice, 0, 0xd4920a))
        });

    let activity_card = card::half()
        .child(card::head("waveform.path.ecg", ABOUT_TINT, "Activity"))
        .child(card::kv("Load, last minute", &load_1m))
        .child(card::kv("Load, 5 minutes", &format!("{:.1}", load[1])))
        .child(card::kv("Load, 15 minutes", &format!("{:.1}", load[2])))
        .child(card::kv("Processes", &state.procs.len().to_string()))
        .child(card::kv("Threads", &state.system.threads.to_string()))
        .child(card::kv("Uptime", &uptime));

    col()
        .size_full()
        .child(card::page_header(state, "CPU", &sub, true))
        .child(
            body()
                .child(load_card)
                .child(card::pair().child(cores_card).child(activity_card))
                .child(card::top_list(
                    state,
                    "Using the Most CPU",
                    "cpu",
                    CPU_TINT,
                    card::Metric::Cpu,
                    Sort::Cpu,
                )),
        )
}

fn core_group(title: &str, loads: &[f32], first: usize, color: u32) -> Node {
    let mut grid = col()
        .key(title)
        .w_full()
        .gap(6)
        .child(card::label(title, 11.5, MUTED).weight(600));
    let mut i = 0usize;
    while i < loads.len() {
        let mut r = row().key(format!("core-{}", first + i)).w_full().gap(16);
        for k in 0..2usize {
            let at = i + k;
            let cell = if let Some(&pct) = loads.get(at) {
                row()
                    .key(format!("c{k}"))
                    .grow()
                    .min_w(0)
                    .gap(8)
                    .items_center()
                    .child(row().w(52).shrink(0.0).child(card::label(
                        format!("Core {}", first + at + 1),
                        11.5,
                        TEXT,
                    )))
                    .child(
                        row()
                            .grow()
                            .min_w(0)
                            .child(card::bar(pct / 100.0, color, 5.0)),
                    )
                    .child(
                        row()
                            .w(38)
                            .shrink(0.0)
                            .justify_end()
                            .child(card::label(format!("{pct:.0}%"), 11.5, TEXT).weight(600)),
                    )
            } else {
                row().key(format!("c{k}")).grow().min_w(0)
            };
            r = r.child(cell);
        }
        grid = grid.child(r);
        i += 2;
    }
    grid
}

pub fn memory_page(state: &State) -> Node {
    let m = &state.metrics.memory;
    let total_str = format::bytes(m.total);
    let used_str = format::bytes(m.used());
    let (used_val, used_unit) = format::split_value_unit(&used_str);
    let swap_str = format::bytes(m.swap_used);
    let (swap_val, swap_unit) = format::split_value_unit(&swap_str);
    let slices = memory_slices(state);
    let p_color = pressure_color(m.level);
    let pressure_tag = (m.level != Pressure::Normal).then(|| card::tag(m.level.title(), p_color));
    let pressure_tag_2 = (m.level != Pressure::Normal).then(|| card::tag(m.level.title(), p_color));
    let app_mem_total: u64 = state.everyone.groups.iter().map(|g| g.memory).sum();
    let swap_frac = if m.swap_total > 0 {
        m.swap_used as f32 / m.swap_total as f32
    } else {
        0.0
    };

    let main_card = card::card()
        .child(
            card::head("memorychip", MEMORY_TINT, "Memory")
                .child(card::legend(APP_COLOR, "App"))
                .child(card::legend(COMPRESSED_COLOR, "Compressed"))
                .child(card::legend(WIRED_COLOR, "Wired"))
                .child(pressure_tag),
        )
        .child(
            row()
                .w_full()
                .gap(16)
                .items_start()
                .child(col().w(150).shrink(0.0).child(card::big(
                    &format!("In use of {total_str}"),
                    used_val,
                    used_unit,
                )))
                .child(card::stat("App", &format::bytes(m.app), ""))
                .child(card::stat("Wired", &format::bytes(m.wired), ""))
                .child(card::stat("Compressed", &format::bytes(m.compressed), ""))
                .child(card::stat("Cached", &format::bytes(m.cached), "")),
        )
        .child(card::stacked(&slices, 7.0))
        .child(card::chart(
            state,
            "mem-chart",
            MEMORY_TINT,
            MEMORY_SERIES,
            card::ChartOpts {
                rows: 16,
                max: 1.0,
                ..card::ChartOpts::default()
            },
        ));

    let pressure_card = card::half()
        .child(
            card::head("gauge.with.dots.needle.33percent", 0xff9500, "Pressure")
                .child(pressure_tag_2),
        )
        .child(row().w_full().justify_center().child(card::donut(
            104.0,
            vec![
                card::Slice {
                    color: rgb(p_color),
                    value: m.pressure,
                },
                card::Slice {
                    color: rgb(p_color).alpha(0.2),
                    value: (100.0 - m.pressure).max(0.0),
                },
            ],
            &format!("{:.0}%", m.pressure),
            "pressure",
        )))
        .child(card::kv("Page-ins", &format!("{:.0} /s", m.pageins)))
        .child(card::kv("Swap-outs", &format!("{:.0} /s", m.swapouts)));

    let swap_card = card::half()
        .child(card::head("externaldrive", COMPRESSED_COLOR, "Swap"))
        .child(card::big("Written to disk", swap_val, swap_unit))
        .child(card::bar(swap_frac, COMPRESSED_COLOR, 6.0))
        .child(card::kv("Swap size", &format::bytes(m.swap_total)))
        .child(card::kv("Compressed", &format::bytes(m.compressed)));

    let treemap_card = card::card()
        .child(
            card::head("square.grid.2x2", MEMORY_TINT, "Memory by App").child(card::label(
                format!("{} in all", format::bytes(app_mem_total)),
                11.5,
                MUTED,
            )),
        )
        .child(card::treemap(state, 130.0));

    col()
        .size_full()
        .child(card::page_header(
            state,
            "Memory",
            &format!("{total_str} unified memory"),
            true,
        ))
        .child(
            body()
                .child(main_card)
                .child(
                    card::pair()
                        .child(memory_by_type(state))
                        .child(pressure_card)
                        .child(swap_card),
                )
                .child(treemap_card)
                .child(card::top_list(
                    state,
                    "Using the Most Memory",
                    "memorychip",
                    MEMORY_TINT,
                    card::Metric::Memory,
                    Sort::Memory,
                )),
        )
}

pub fn gpu_page(state: &State) -> Node {
    let g = &state.metrics.gpu;
    let mc = &state.machine;
    let since = state.since_t();

    let main_card = card::card()
        .child(card::head("cube", GPU_TINT, "Graphics"))
        .child(
            row()
                .w_full()
                .gap(16)
                .items_start()
                .child(col().w(150).shrink(0.0).child(card::big(
                    &mc.chip,
                    &format!("{:.0}", g.device),
                    "%",
                )))
                .child(card::stat("Renderer", &format!("{:.0}%", g.renderer), ""))
                .child(card::stat("Tiler", &format!("{:.0}%", g.tiler), ""))
                .child(card::stat("Memory", &format::bytes(g.in_use), ""))
                .child(card::stat(
                    "Peak",
                    &format!("{:.0}%", state.metrics.history.peak(since, gpu_load)),
                    "",
                )),
        )
        .child(card::chart(
            state,
            "gpu-chart",
            GPU_TINT,
            GPU_SERIES,
            card::ChartOpts {
                rows: 16,
                ..card::ChartOpts::default()
            },
        ));

    let about_card = card::half()
        .child(card::head("info.circle", GPU_TINT, "About"))
        .child(card::kv("Model", &mc.chip))
        .child(card::kv("Cores", &mc.gpu_cores.to_string()))
        .child(card::kv("Memory in use", &format::bytes(g.in_use)))
        .child(card::kv("Memory allocated", &format::bytes(g.allocated)))
        .child(card::kv("Unified memory", &format::bytes(mc.memory)));

    let engines_card = card::half()
        .child(card::head("waveform.path.ecg", GPU_TINT, "Engines"))
        .child(engine_row("Device", g.device))
        .child(engine_row("Renderer", g.renderer))
        .child(engine_row("Tiler", g.tiler));

    col()
        .size_full()
        .child(card::page_header(
            state,
            "GPU",
            &format!("{} · {} cores", mc.chip, mc.gpu_cores),
            true,
        ))
        .child(
            body()
                .child(main_card)
                .child(card::pair().child(about_card).child(engines_card)),
        )
}

fn engine_row(title: &str, v: f32) -> Node {
    row()
        .key(title)
        .w_full()
        .h(22)
        .gap(12)
        .items_center()
        .child(
            row()
                .w(90)
                .shrink(0.0)
                .child(card::label(title, 12.5, MUTED)),
        )
        .child(
            row()
                .grow()
                .min_w(0)
                .child(card::bar(v / 100.0, GPU_TINT, 5.0)),
        )
        .child(
            row()
                .w(44)
                .shrink(0.0)
                .justify_end()
                .child(card::label(format!("{v:.0}%"), 12.5, TEXT).weight(600)),
        )
}

pub fn disk_page(state: &State) -> Node {
    let d = &state.metrics.disk;
    let sy = state.system;
    let both = format::rate(d.read + d.write);
    let (both_val, both_unit) = format::split_value_unit(&both);
    let free = format::bytes(sy.disk_free);
    let (free_val, free_unit) = format::split_value_unit(&free);
    let used = sy.disk_total.saturating_sub(sy.disk_free);
    let used_frac = used as f32 / sy.disk_total.max(1) as f32;

    let activity_card = card::card()
        .child(
            card::head("internaldrive", DISK_TINT, "Disk Activity")
                .child(card::legend(WRITE_COLOR, "Write"))
                .child(card::legend(READ_COLOR, "Read")),
        )
        .child(
            row()
                .w_full()
                .gap(16)
                .items_start()
                .child(col().w(170).shrink(0.0).child(card::big(
                    "Reading and writing",
                    both_val,
                    both_unit,
                )))
                .child(card::stat("Reading", &format::rate(d.read), ""))
                .child(card::stat("Writing", &format::rate(d.write), ""))
                .child(card::stat(
                    "Read",
                    &format::bytes(d.read_total),
                    "since startup",
                ))
                .child(card::stat(
                    "Written",
                    &format::bytes(d.written_total),
                    "since startup",
                )),
        )
        .child(card::chart(
            state,
            "disk-chart",
            DISK_TINT,
            DISK_SERIES,
            card::ChartOpts {
                rows: 16,
                max: disk_max(state),
                ..card::ChartOpts::default()
            },
        ));

    let volume_card = card::card()
        .child(card::head(
            "internaldrive",
            DISK_TINT,
            &state.machine.volume,
        ))
        .child(card::big(
            &format!("Free of {}", format::bytes(sy.disk_total)),
            free_val,
            free_unit,
        ))
        .child(card::disk_map(state, "volume-disk-map", false))
        .child(card::bar(used_frac, DISK_TINT, 6.0))
        .child(
            row()
                .w_full()
                .gap(16)
                .child(card::stat("Used", &format::bytes(used), ""))
                .child(card::stat("Format", &state.machine.format, ""))
                .child(card::stat("Device", &state.machine.device, "")),
        );

    col()
        .size_full()
        .child(card::page_header(state, "Disk", "1 volume", true))
        .child(
            body()
                .child(activity_card)
                .child(volume_card)
                .child(card::top_list(
                    state,
                    "Reading and Writing the Most",
                    "internaldrive",
                    DISK_TINT,
                    card::Metric::Disk,
                    Sort::Disk,
                )),
        )
}

pub fn network_page(state: &State) -> Node {
    let n = &state.metrics.net;
    let down = format::rate(n.in_rate);
    let (down_val, down_unit) = format::split_value_unit(&down);

    let activity_card = card::card()
        .child(
            card::head("network", NETWORK_TINT, "Network Activity")
                .child(card::legend(UPLOAD_COLOR, "Upload"))
                .child(card::legend(DOWNLOAD_COLOR, "Download")),
        )
        .child(
            row()
                .w_full()
                .gap(16)
                .items_start()
                .child(col().w(170).shrink(0.0).child(card::big(
                    "Downloading",
                    down_val,
                    down_unit,
                )))
                .child(card::stat("Uploading", &format::rate(n.out_rate), ""))
                .child(card::stat(
                    "Received",
                    &format::bytes(n.received),
                    "since startup",
                ))
                .child(card::stat("Sent", &format::bytes(n.sent), "since startup")),
        )
        .child(card::chart(
            state,
            "net-chart",
            NETWORK_TINT,
            NET_SERIES,
            card::ChartOpts {
                rows: 16,
                max: net_max(state),
                ..card::ChartOpts::default()
            },
        ));

    let interfaces_card = card::card()
        .child(card::head(
            "point.3.connected.trianglepath.dotted",
            NETWORK_TINT,
            "Interfaces",
        ))
        .when(state.interfaces.is_empty(), |n| {
            n.child(card::label("No interface is connected.", 12.0, MUTED))
        })
        .children(state.interfaces.iter().map(|(name, ip)| card::kv(name, ip)));

    col()
        .size_full()
        .child(card::page_header(state, "Network", "All interfaces", true))
        .child(body().child(activity_card).child(interfaces_card))
}

pub fn energy_page(state: &State) -> Node {
    let m = &state.metrics;

    let app_energy_card = card::half()
        .child(
            card::head("bolt.fill", ENERGY_TINT, "Energy by App").child(card::label(
                format!("{} in all", format::watts(state.system.power)),
                11.5,
                MUTED,
            )),
        )
        .child(card::energy_rows(state, 6));

    let cpu_sub = if m.temps.cpu_max > 0.0 {
        format!("hottest {:.0} °C", m.temps.cpu_max)
    } else {
        String::new()
    };
    let temps_card = card::half()
        .child(card::head(
            "thermometer.medium",
            ENERGY_TINT,
            "Temperatures",
        ))
        .when(!m.temps.found, |n| {
            n.child(card::label(
                "This Mac doesn't share its sensors.",
                12.0,
                MUTED,
            ))
        })
        .when(m.temps.cpu > 0.0, |n| {
            n.child(thermo_row("Processor", &cpu_sub, m.temps.cpu, 0xff9500))
        })
        .when(m.temps.storage > 0.0, |n| {
            n.child(thermo_row("Storage", "", m.temps.storage, MEMORY_TINT))
        });

    let awake_card = card::half()
        .child(card::head(
            "cup.and.saucer.fill",
            ENERGY_TINT,
            "Keeping Awake",
        ))
        .child(awake_list(state));

    let source_card = card::half()
        .child(card::head("powerplug.fill", ENERGY_TINT, "Power Source"))
        .child(card::kv(
            "Drawing from",
            if m.power.adapter {
                "Power Adapter"
            } else {
                "Battery"
            },
        ))
        .when(m.power.battery.is_some(), |n| {
            let pct = m.power.battery.unwrap_or(0);
            let charging = if m.power.charging { " · Charging" } else { "" };
            n.child(card::kv("Battery", &format!("{pct}%{charging}")))
        })
        .when(m.power.minutes_left.is_some(), |n| {
            let mins = m.power.minutes_left.unwrap_or(0);
            n.child(card::kv(
                "Time left",
                &format!("{}h {}m", mins / 60, mins % 60),
            ))
        })
        .child(card::kv("Thermal state", m.thermal.title()))
        .child(card::kv(
            "Apps together",
            &format::watts(state.system.power),
        ));

    let chart_card = card::card()
        .child(card::head("bolt.fill", ENERGY_TINT, "Energy Over Time"))
        .child(card::chart(
            state,
            "power-chart",
            ENERGY_TINT,
            POWER_SERIES,
            card::ChartOpts {
                rows: 12,
                max: power_max(state),
                ..card::ChartOpts::default()
            },
        ));

    col()
        .size_full()
        .child(card::page_header(state, "Energy", "Power", true))
        .child(
            body()
                .child(card::pair().child(app_energy_card).child(temps_card))
                .child(card::pair().child(awake_card).child(source_card))
                .child(chart_card),
        )
}

fn thermo_row(title: &str, sub: &str, t: f32, color: u32) -> Node {
    row()
        .key(title)
        .w_full()
        .gap(12)
        .items_center()
        .child(
            col()
                .w(96)
                .shrink(0.0)
                .gap(1)
                .child(card::label(title, 12.5, TEXT))
                .when(!sub.is_empty(), |n| n.child(card::label(sub, 10.5, MUTED))),
        )
        .child(
            row()
                .grow()
                .min_w(0)
                .child(card::bar(t / 110.0, color, 5.0)),
        )
        .child(
            row()
                .w(52)
                .shrink(0.0)
                .justify_end()
                .child(card::label(format!("{t:.0} °C"), 12.5, TEXT).weight(600)),
        )
}

fn awake_list(state: &State) -> Node {
    let mut services = 0usize;
    let mut rows_vec = Vec::new();
    for assertion in &state.awake {
        let Some(p) = state.procs.iter().find(|p| p.pid == assertion.pid) else {
            services += 1;
            continue;
        };
        if p.bundle.is_empty() {
            services += 1;
            continue;
        }
        let detail = assertion.label();
        rows_vec.push(
            row()
                .key(format!("awake-{}", assertion.pid))
                .w_full()
                .gap(8)
                .items_center()
                .child(
                    row()
                        .w(18)
                        .h(18)
                        .shrink(0.0)
                        .items_center()
                        .justify_center()
                        .rounded(5)
                        .bg(rgb(MUTED).alpha(0.18))
                        .child(symbol("app.fill").size(10).color(rgb(MUTED))),
                )
                .child(
                    col()
                        .grow()
                        .min_w(0)
                        .clip()
                        .child(card::label(&p.name, 12.5, TEXT).truncate())
                        .when(!detail.is_empty(), |n| {
                            n.child(card::label(detail, 10.5, MUTED).truncate())
                        }),
                )
                .child(card::tag(
                    if assertion.display {
                        "Display"
                    } else {
                        "System"
                    },
                    ENERGY_TINT,
                )),
        );
    }

    let shown = rows_vec.len();
    col()
        .w_full()
        .gap(8)
        .children(rows_vec)
        .when(shown == 0, |n| {
            n.child(card::label(
                "No app is keeping this Mac awake.",
                12.0,
                MUTED,
            ))
        })
        .when(services > 0, |n| {
            n.child(card::label(
                format!("And {services} system services for a moment."),
                11.5,
                MUTED,
            ))
        })
}
