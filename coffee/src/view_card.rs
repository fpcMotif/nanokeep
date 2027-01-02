use coffee::*;

use crate::cleaner;
use crate::format;
use crate::groups::{Group, Show, Sort};
use crate::metrics::{Range, Sample};
use crate::state::{Page, State, ToastKind};

pub const BG: u32 = 0x1e1e20;
pub const PANEL: u32 = 0x252528;
pub const CARD: u32 = 0x26262a;
pub const STRIPE: u32 = 0x232326;
pub const HOVER: u32 = 0x2f2f34;
pub const RULE: u32 = 0x36363b;
pub const BADGE: u32 = 0x3a3a40;
pub const TEXT: u32 = 0xececf0;
pub const MUTED: u32 = 0x9a9aa4;
pub const ACCENT: u32 = 0xf5458f;
pub const WARN: u32 = 0xe5a445;
pub const DANGER: u32 = 0xff453a;
pub const OK: u32 = 0x30d158;

pub const CPU_TINT: u32 = 0x0a84ff;
pub const MEMORY_TINT: u32 = 0x34c759;
pub const GPU_TINT: u32 = 0xff2d55;
pub const DISK_TINT: u32 = 0xff9500;
pub const NETWORK_TINT: u32 = 0x30b0c7;
pub const ENERGY_TINT: u32 = 0xe5a00d;
pub const ABOUT_TINT: u32 = 0x8e8e93;

pub const USER_COLOR: u32 = 0x0a84ff;
pub const SYSTEM_COLOR: u32 = 0xff3b30;
pub const APP_COLOR: u32 = 0x34c759;
pub const WIRED_COLOR: u32 = 0xff9500;
pub const COMPRESSED_COLOR: u32 = 0x32ade6;
pub const CACHED_COLOR: u32 = 0x98989d;
pub const READ_COLOR: u32 = 0x32ade6;
pub const WRITE_COLOR: u32 = 0xff9500;
pub const DOWNLOAD_COLOR: u32 = 0x30b0c7;
pub const UPLOAD_COLOR: u32 = 0xaf52de;

pub const RADIUS: f32 = 14.0;

pub const CARD_SHADOW: Shadow = Shadow {
    x: 0.0,
    y: 4.0,
    blur: 14.0,
    spread: 0.0,
    color: rgba(0x00000033),
};

const SAMPLE_SLACK: f64 = 3.0;
const CHART_BUCKETS: usize = 256;
const MAX_SERIES: usize = 4;
const MAP_ROWS: usize = 13;
const MAP_DOT: f32 = 5.0;
const MAP_GAP: f32 = 3.0;
const MAP_MAX_COLS: usize = 400;

pub fn label(value: impl std::fmt::Display, size: f32, color: u32) -> Node {
    text(value).size(size).color(rgb(color))
}

pub fn mono(value: impl std::fmt::Display, size: f32, color: u32) -> Node {
    text(value).size(size).mono().color(rgb(color))
}

pub fn dot(size: f32, color: Color) -> Node {
    row().w(size).h(size).shrink(0.0).rounded_full().bg(color)
}

pub fn card() -> Node {
    col()
        .w_full()
        .p(16)
        .gap(12)
        .rounded(RADIUS)
        .bg(rgb(CARD))
        .border(1, rgb(RULE))
        .shadow(CARD_SHADOW)
}

pub fn half() -> Node {
    col()
        .grow()
        .min_w(0)
        .p(16)
        .gap(12)
        .rounded(RADIUS)
        .bg(rgb(CARD))
        .border(1, rgb(RULE))
        .shadow(CARD_SHADOW)
}

pub fn pair() -> Node {
    row().w_full().gap(14).items_stretch()
}

pub fn head(icon: &str, tint: u32, title: &str) -> Node {
    let color = rgb(tint);
    row()
        .w_full()
        .gap(8)
        .items_center()
        .child(
            row()
                .w(24)
                .h(24)
                .shrink(0.0)
                .items_center()
                .justify_center()
                .rounded(7)
                .bg(color.alpha(0.16))
                .child(symbol(icon).size(12).color(color)),
        )
        .child(label(title, 14.0, tint).weight(600).truncate())
        .child(spacer())
}

pub fn legend(color: u32, title: &str) -> Node {
    row()
        .key(title)
        .gap(5)
        .items_center()
        .shrink(0.0)
        .child(dot(6.0, rgb(color)))
        .child(label(title, 11.0, MUTED))
}

pub fn tag(title: &str, color: u32) -> Node {
    let tint = rgb(color);
    row()
        .key(title)
        .px(8)
        .py(3)
        .gap(5)
        .shrink(0.0)
        .items_center()
        .rounded_full()
        .bg(tint.alpha(0.18))
        .child(dot(5.0, tint))
        .child(label(title, 11.0, color).weight(600))
}

pub fn big(lbl: &str, value: &str, unit: &str) -> Node {
    col()
        .gap(2)
        .when(!lbl.is_empty(), |n| {
            n.child(label(lbl, 12.0, MUTED).truncate())
        })
        .child(
            row()
                .gap(4)
                .items_end()
                .child(label(value, 34.0, TEXT).bold())
                .when(!unit.is_empty(), |n| {
                    n.child(col().pb(5).child(label(unit, 15.0, MUTED).weight(600)))
                }),
        )
}

pub fn stat(lbl: &str, value: &str, sub: &str) -> Node {
    col()
        .key(lbl)
        .grow()
        .min_w(0)
        .gap(3)
        .clip()
        .child(label(lbl, 11.5, MUTED).truncate())
        .child(label(value, 13.0, TEXT).weight(600).truncate())
        .when(!sub.is_empty(), |n| {
            n.child(label(sub, 10.5, MUTED).truncate())
        })
}

pub fn kv(lbl: &str, value: &str) -> Node {
    row()
        .key(lbl)
        .w_full()
        .h(22)
        .gap(8)
        .items_center()
        .child(
            row()
                .grow()
                .min_w(0)
                .clip()
                .child(label(lbl, 12.5, MUTED).truncate()),
        )
        .child(label(value, 12.5, TEXT).weight(600).truncate())
}

pub fn bar(frac: f32, color: u32, height: f32) -> Node {
    let f = if frac.is_finite() {
        frac.clamp(0.0, 1.0)
    } else {
        0.0
    };
    let fill = rgb(color);
    canvas(move |cv, bounds| {
        let r = height / 2.0;
        cv.rounded(bounds, r, fill.alpha(0.18));
        if f > 0.0 && bounds.w > 0.0 {
            let w = (bounds.w * f).max(height.min(bounds.w));
            cv.rounded(Rect::new(bounds.x, bounds.y, w, bounds.h), r, fill);
        }
    })
    .w_full()
    .h(height)
}

#[derive(Clone, Copy, Debug)]
pub struct Slice {
    pub color: Color,
    pub value: f32,
}

pub fn stacked(slices: &[Slice], height: f32) -> Node {
    let owned: Vec<Slice> = slices
        .iter()
        .copied()
        .filter(|s| s.value.is_finite() && s.value > 0.0)
        .collect();
    canvas(move |cv, bounds| {
        cv.rounded(bounds, height / 2.0, rgb(RULE).alpha(0.5));
        if owned.is_empty() || bounds.w <= 0.0 {
            return;
        }
        let gap = 2.0;
        let total_gap = gap * owned.len().saturating_sub(1) as f32;
        let avail = (bounds.w - total_gap).max(0.0);
        let sum: f32 = owned.iter().map(|s| s.value).sum();
        if sum <= 0.0 {
            return;
        }
        let mut x = bounds.x;
        for (i, s) in owned.iter().enumerate() {
            let w = if i + 1 == owned.len() {
                (bounds.x + bounds.w - x).max(0.0)
            } else {
                avail * (s.value / sum)
            };
            if w > 0.0 {
                cv.rounded(Rect::new(x, bounds.y, w, bounds.h), 2.0, s.color);
            }
            x += w + gap;
        }
    })
    .w_full()
    .h(height)
    .rounded_full()
    .clip()
}

pub fn donut(size: f32, slices: Vec<Slice>, center: &str, sub: &str) -> Node {
    let total: f32 = slices
        .iter()
        .map(|s| {
            if s.value.is_finite() {
                s.value.max(0.0)
            } else {
                0.0
            }
        })
        .sum();
    let empty_color = rgb(RULE);
    stack()
        .w(size)
        .h(size)
        .shrink(0.0)
        .child(
            canvas(move |cv, bounds| {
                let cx = bounds.x + bounds.w / 2.0;
                let cy = bounds.y + bounds.h / 2.0;
                let dot_size = (size * 0.055).max(3.0);
                let radius = dot_size / 2.0;
                let denom = total.max(0.0001);
                for ring in 0..3usize {
                    let r = size / 2.0 - radius - ring as f32 * dot_size * 1.35;
                    if r <= 0.0 {
                        continue;
                    }
                    let n = (2.0 * std::f32::consts::PI * r / (dot_size * 1.45)).max(12.0) as usize;
                    for i in 0..n {
                        let at = (i as f32 + 0.5) / n as f32;
                        let a = at * 2.0 * std::f32::consts::PI;
                        let mut color = empty_color;
                        let mut acc = 0.0f32;
                        for s in &slices {
                            let val = if s.value.is_finite() {
                                s.value.max(0.0)
                            } else {
                                0.0
                            };
                            acc += val / denom;
                            if at <= acc {
                                color = s.color;
                                break;
                            }
                        }
                        cv.circle(pt(cx + r * a.sin(), cy - r * a.cos()), radius, color);
                    }
                }
            })
            .size_full(),
        )
        .child(
            col()
                .size_full()
                .items_center()
                .justify_center()
                .child(label(center, size * 0.17, TEXT).bold())
                .when(!sub.is_empty(), |n| {
                    n.child(label(sub, size * 0.085, MUTED))
                }),
        )
}

pub type SeriesFn = fn(&Sample) -> f32;

#[derive(Clone, Copy)]
pub struct Series {
    pub color: u32,
    pub value: SeriesFn,
}

#[derive(Clone, Copy, Debug)]
pub struct ChartOpts {
    pub rows: usize,
    pub dot: f32,
    pub gap: f32,
    pub axis: bool,
    pub max: f32,
    pub pad: f32,
    pub height: f32,
}

impl Default for ChartOpts {
    fn default() -> Self {
        Self {
            rows: 14,
            dot: 4.5,
            gap: 2.5,
            axis: true,
            max: 100.0,
            pad: 10.0,
            height: 0.0,
        }
    }
}

pub fn chart(
    state: &State,
    key: &str,
    tint: u32,
    series: &'static [Series],
    opts: ChartOpts,
) -> Node {
    let color = rgb(tint);
    let h = &state.metrics.history;
    let now = h.last().map_or(0.0, |s| s.t);
    let span = state.range.seconds();
    let max_val = opts.max.max(0.0001);
    let n_series = series.len().min(MAX_SERIES);
    let mut colors = [Color::TRANSPARENT; MAX_SERIES];
    for (k, s) in series.iter().take(n_series).enumerate() {
        colors[k] = rgb(s.color);
    }

    // Resample history into a compact fixed-size bucket array so we never clone the
    // full ring buffer into the canvas closure.
    let mut buckets: Vec<Option<[f32; MAX_SERIES]>> = Vec::with_capacity(CHART_BUCKETS);
    for i in 0..CHART_BUCKETS {
        let sample = h.column(now, span, CHART_BUCKETS, i, SAMPLE_SLACK);
        let entry = sample.map(|s| {
            let mut acc = 0.0f32;
            let mut ratios = [0.0f32; MAX_SERIES];
            for k in 0..n_series {
                let v = (series[k].value)(&s);
                if v.is_finite() {
                    acc += v.max(0.0) / max_val;
                }
                ratios[k] = acc;
            }
            ratios
        });
        buckets.push(entry);
    }

    let rows = opts.rows.max(1);
    let dot_sz = opts.dot;
    let gap = opts.gap;
    let grid_h = if opts.height > 0.0 {
        opts.height
    } else {
        rows as f32 * dot_sz + rows.saturating_sub(1) as f32 * gap
    };
    let empty = color.alpha(0.2);

    let plot = canvas(move |cv, bounds| {
        if bounds.w <= 0.0 || bounds.h <= 0.0 {
            return;
        }
        let step = (dot_sz + gap).max(1.0);
        let shown = ((bounds.w + gap) / step)
            .floor()
            .clamp(8.0, CHART_BUCKETS as f32) as usize;
        let radius = dot_sz / 2.0;
        let dx = if shown > 1 {
            (bounds.w - dot_sz).max(0.0) / (shown - 1) as f32
        } else {
            0.0
        };
        let dy = if rows > 1 {
            (bounds.h - dot_sz).max(0.0) / (rows - 1) as f32
        } else {
            0.0
        };
        let rows_f = rows as f32;
        for i in 0..shown {
            let bi = if shown > 1 {
                i * (CHART_BUCKETS - 1) / (shown - 1)
            } else {
                CHART_BUCKETS - 1
            };
            let mut heights = [0usize; MAX_SERIES];
            if let Some(ratios) = buckets[bi] {
                for k in 0..n_series {
                    heights[k] = (ratios[k].clamp(0.0, 1.0) * rows_f).round() as usize;
                    heights[k] = heights[k].min(rows);
                }
                if n_series > 0 && heights[n_series - 1] == 0 && ratios[n_series - 1] > 0.002 {
                    heights[n_series - 1] = 1;
                }
            }
            let cx = bounds.x + radius + i as f32 * dx;
            for r in 0..rows {
                let level = rows - 1 - r;
                let mut fill = empty;
                for k in 0..n_series {
                    if level < heights[k] {
                        fill = colors[k];
                        break;
                    }
                }
                let cy = bounds.y + radius + r as f32 * dy;
                cv.circle(pt(cx, cy), radius, fill);
            }
        }
    })
    .w_full()
    .h(grid_h);

    let axis_node = opts.axis.then(|| {
        let minutes = span / 60.0;
        row()
            .w_full()
            .justify_between()
            .children((0..5usize).map(|i| {
                let text = if i == 4 {
                    "now".to_owned()
                } else if minutes >= 4.0 {
                    format!("-{:.0}m", minutes * (4 - i) as f64 / 4.0)
                } else {
                    format!("-{:.0}s", span * (4 - i) as f64 / 4.0)
                };
                label(text, 10.0, MUTED).key(format!("axis-{key}-{i}"))
            }))
    });

    col()
        .key(key)
        .w_full()
        .p(opts.pad)
        .gap(6)
        .rounded(10)
        .bg(color.alpha(0.09))
        .child(plot)
        .child(axis_node)
}

fn split_hash(x: u64) -> u64 {
    let mut z = x.wrapping_add(0x9e37_79b9_7f4a_7c15);
    z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    z ^ (z >> 31)
}

pub fn disk_map(state: &State, key: &str, show_scanning: bool) -> Node {
    const N: usize = cleaner::SPECS.len();
    let cl = &state.cleaner;
    let sy = state.system;
    let scanning = show_scanning && cl.phase == cleaner::Phase::Scanning;

    let mut slice_colors = [Color::TRANSPARENT; N + 2];
    let mut slice_bytes = [0u64; N + 2];
    let mut found = 0u64;

    for (i, cat) in cl.cats.iter().enumerate().take(N) {
        let b = cat.bytes();
        let alpha = if cat.selected || !cl.scanned {
            1.0
        } else {
            0.38
        };
        slice_colors[i] = rgb(cat.spec.color).alpha(alpha);
        slice_bytes[i] = b;
        found = found.saturating_add(b);
    }

    let step_color = cl.step().map_or(rgb(ACCENT), |spec| rgb(spec.color));
    if scanning && let Some(spec) = cl.step() {
        let live = cl.found().saturating_sub(found);
        let k = (spec.kind as usize).min(N - 1);
        slice_bytes[k] = slice_bytes[k].saturating_add(live);
        found = found.saturating_add(live);
    }

    let used = sy.disk_total.saturating_sub(sy.disk_free);
    slice_colors[N] = rgb(MUTED).alpha(0.5);
    slice_bytes[N] = used.saturating_sub(found);
    slice_colors[N + 1] = rgb(MUTED).alpha(0.18);
    slice_bytes[N + 1] = sy.disk_free;

    let disk_total = sy.disk_total.max(1);
    let seed = cl.found() ^ cl.listed.wrapping_mul(31);
    let height = MAP_ROWS as f32 * MAP_DOT + (MAP_ROWS - 1) as f32 * MAP_GAP;

    let map = canvas(move |cv, bounds| {
        if bounds.w <= 0.0 || bounds.h <= 0.0 {
            return;
        }
        let cols = (((bounds.w + MAP_GAP) / (MAP_DOT + MAP_GAP))
            .floor()
            .max(16.0) as usize)
            .min(MAP_MAX_COLS);
        let cells = cols * MAP_ROWS;
        let mut dots = [0usize; N + 2];
        cleaner::allocate(&mut dots, &slice_bytes, disk_total, cells);
        let found_dots: usize = dots[..N].iter().sum();
        let sparkle_span = found_dots + dots[N];

        let radius = MAP_DOT / 2.0;
        let dx = if cols > 1 {
            (bounds.w - MAP_DOT).max(0.0) / (cols - 1) as f32
        } else {
            0.0
        };
        let dy = MAP_DOT + MAP_GAP;

        let mut slice = 0usize;
        let mut left = dots[0];
        let mut cell = 0usize;
        for c in 0..cols {
            let cx = bounds.x + radius + c as f32 * dx;
            for r in 0..MAP_ROWS {
                while left == 0 && slice + 1 < slice_colors.len() {
                    slice += 1;
                    left = dots[slice];
                }
                left = left.saturating_sub(1);
                let mut color = slice_colors[slice];
                if scanning && sparkle_span > 0 {
                    if cell == found_dots {
                        color = step_color.alpha(0.9);
                    } else if slice == N {
                        for k in 0..7u64 {
                            let pick = (split_hash(seed.wrapping_add(k)) as usize) % sparkle_span;
                            if pick == cell {
                                color = step_color.alpha(0.75);
                                break;
                            }
                        }
                    }
                }
                let cy = bounds.y + radius + r as f32 * dy;
                cv.circle(pt(cx, cy), radius, color);
                cell += 1;
            }
        }
    })
    .w_full()
    .h(height);

    let free_label = format!("Free {}", format::bytes(sy.disk_free));
    let legend_row = row()
        .w_full()
        .gap(14)
        .wrap()
        .items_center()
        .children(cl.cats.iter().map(|cat| {
            let size = (cat.measured || cat.bytes() > 0).then(|| format::bytes(cat.bytes()));
            map_legend(rgb(cat.spec.color), cat.spec.title, size.as_deref())
        }))
        .child(map_legend(rgb(MUTED).alpha(0.5), "Other files", None))
        .child(map_legend(rgb(MUTED).alpha(0.25), &free_label, None));

    col().key(key).w_full().gap(10).child(map).child(legend_row)
}

fn map_legend(color: Color, title: &str, size: Option<&str>) -> Node {
    row()
        .key(title)
        .gap(5)
        .items_center()
        .shrink(0.0)
        .child(dot(6.0, color))
        .child(label(title, 11.0, MUTED))
        .child(size.map(|s| label(s, 11.0, TEXT).weight(500)))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Metric {
    Cpu,
    Memory,
    Disk,
    Energy,
}

fn metric_of(g: &Group, m: Metric) -> f64 {
    match m {
        Metric::Cpu => f64::from(g.cpu),
        Metric::Memory => g.memory as f64,
        Metric::Disk => f64::from(g.disk),
        Metric::Energy => f64::from(g.energy),
    }
}

pub fn top(state: &State, m: Metric, max: usize) -> Vec<usize> {
    let list = &state.everyone.groups;
    let mut ranked: Vec<(usize, f64)> = list
        .iter()
        .enumerate()
        .filter_map(|(i, g)| {
            let v = metric_of(g, m);
            (v > 0.0).then_some((i, v))
        })
        .collect();
    ranked.sort_by(|a, b| b.1.total_cmp(&a.1));
    ranked.truncate(max);
    ranked.into_iter().map(|(i, _)| i).collect()
}

fn value_text(g: &Group, m: Metric) -> String {
    match m {
        Metric::Cpu => format!("{:.1}%", g.cpu),
        Metric::Memory => format::bytes(g.memory),
        Metric::Disk => format::rate(g.disk),
        Metric::Energy => format::watts(g.energy),
    }
}

fn app_glyph(g: &Group, size: f32) -> Node {
    row()
        .w(size)
        .h(size)
        .shrink(0.0)
        .items_center()
        .justify_center()
        .rounded(size * 0.26)
        .bg(rgb(MUTED).alpha(0.18))
        .child(
            symbol(if g.bundle.is_empty() {
                "terminal"
            } else {
                "app.fill"
            })
            .size(size * 0.55)
            .color(rgb(MUTED)),
        )
}

pub fn top_list(state: &State, title: &str, icon: &str, tint: u32, m: Metric, sort: Sort) -> Node {
    let idx = top(state, m, 10);
    let groups = &state.everyone.groups;

    let show_all = row()
        .key(format!("show-all-{}", sort.id()))
        .ax(Role::Button)
        .label(format!("Show All {title}"))
        .gap(3)
        .items_center()
        .cursor(Cursor::Pointer)
        .on_click(move |s: &mut State, _, cx| {
            s.show = Show::All;
            s.sort = sort;
            s.reversed = false;
            s.rebuild();
            s.switch_page(Page::Processes, cx);
        })
        .child(label("Show All", 12.0, tint).weight(600))
        .child(symbol("chevron.right").size(9).color(rgb(tint)));

    let columns = (0..2usize).map(|col_i| {
        let mut rows_vec = Vec::new();
        let mut i = col_i;
        while i < idx.len() {
            let g = &groups[idx[i]];
            let count = g.members.len();
            rows_vec.push(
                row()
                    .key(format!("top-{}", g.id))
                    .w_full()
                    .h(30)
                    .gap(8)
                    .items_center()
                    .child(app_glyph(g, 18.0))
                    .child(
                        row()
                            .grow()
                            .min_w(0)
                            .gap(6)
                            .items_center()
                            .clip()
                            .child(label(&g.name, 12.5, TEXT).truncate())
                            .when(count > 1, |n| n.child(label(count, 10.5, MUTED))),
                    )
                    .child(label(value_text(g, m), 12.5, TEXT).weight(600)),
            );
            i += 2;
        }
        col()
            .key(format!("col-{col_i}"))
            .grow()
            .min_w(0)
            .gap(2)
            .children(rows_vec)
    });

    card()
        .child(head(icon, tint, title).child(show_all))
        .child(row().w_full().gap(24).children(columns))
}

pub fn treemap(state: &State, height: f32) -> Node {
    let idx = top(state, Metric::Memory, 9);
    let list = &state.everyone.groups;
    if idx.is_empty() {
        return row()
            .w_full()
            .h(height)
            .items_center()
            .justify_center()
            .rounded(9)
            .bg(rgb(PANEL))
            .child(label("Measuring…", 12.0, MUTED));
    }

    let lead = idx.len().min(4);
    let total: f32 = idx
        .iter()
        .map(|&gi| list[gi].memory as f32)
        .sum::<f32>()
        .max(1.0);
    let has_rest = idx.len() > lead;

    let mut outer = row().w_full().h(height).clip();
    for (pos, &gi) in idx[..lead].iter().enumerate() {
        let g = &list[gi];
        let frac = (g.memory as f32 / total).max(0.0);
        let pad_r = if has_rest || pos + 1 < lead { 6.0 } else { 0.0 };
        outer = outer.child(
            row()
                .w_frac(frac)
                .min_w(0)
                .h_full()
                .pr(pad_r)
                .child(treemap_tile(g, true)),
        );
    }

    if has_rest {
        let rest_idx = &idx[lead..];
        let rest_sum: f32 = rest_idx
            .iter()
            .map(|&gi| list[gi].memory as f32)
            .sum::<f32>()
            .max(1.0);
        let mut right = col().w_frac((rest_sum / total).max(0.0)).min_w(0).h_full();
        let mut k = 0usize;
        while k < rest_idx.len() {
            let end = (k + 2).min(rest_idx.len());
            let pair_slice = &rest_idx[k..end];
            let pair_sum: f32 = pair_slice
                .iter()
                .map(|&gi| list[gi].memory as f32)
                .sum::<f32>()
                .max(1.0);
            let pad_b = if end < rest_idx.len() { 6.0 } else { 0.0 };
            let mut r = row()
                .key(format!("pair-{k}"))
                .w_full()
                .h_frac((pair_sum / rest_sum).max(0.0))
                .pb(pad_b);
            for (j, &gi) in pair_slice.iter().enumerate() {
                let g = &list[gi];
                let pad_r = if j + 1 < pair_slice.len() { 6.0 } else { 0.0 };
                r = r.child(
                    row()
                        .w_frac((g.memory as f32 / pair_sum).max(0.0))
                        .min_w(0)
                        .h_full()
                        .pr(pad_r)
                        .child(treemap_tile(g, false)),
                );
            }
            right = right.child(r);
            k = end;
        }
        outer = outer.child(right);
    }

    outer
}

fn treemap_tile(g: &Group, tall: bool) -> Node {
    col()
        .key(format!("tile-{}", g.id))
        .w_full()
        .h_full()
        .min_w(0)
        .p(8)
        .gap(2)
        .rounded(9)
        .bg(rgb(PANEL))
        .border(1, rgb(RULE))
        .clip()
        .child(app_glyph(g, 16.0))
        .child(spacer())
        .when(tall, |n| {
            n.child(label(&g.name, 11.5, TEXT).weight(600).truncate())
                .child(label(format::bytes(g.memory), 10.5, MUTED).truncate())
        })
}

pub fn energy_rows(state: &State, count: usize) -> Node {
    let idx = top(state, Metric::Energy, count.min(10));
    let list = &state.everyone.groups;
    let most = idx.first().map_or(1.0, |&gi| list[gi].energy).max(0.001);

    if idx.is_empty() {
        return label("Measuring…", 12.0, MUTED);
    }

    col().w_full().gap(10).children(idx.into_iter().map(|gi| {
        let g = &list[gi];
        row()
            .key(format!("en-{}", g.id))
            .w_full()
            .gap(10)
            .items_center()
            .child(app_glyph(g, 18.0))
            .child(
                col()
                    .grow()
                    .min_w(0)
                    .gap(4)
                    .child(
                        row()
                            .w_full()
                            .gap(8)
                            .items_center()
                            .child(
                                row()
                                    .grow()
                                    .min_w(0)
                                    .clip()
                                    .child(label(&g.name, 12.0, TEXT).truncate()),
                            )
                            .child(label(format::watts(g.energy), 11.5, MUTED)),
                    )
                    .child(bar(g.energy / most, ENERGY_TINT, 4.0)),
            )
    }))
}

pub fn header(title: &str, sub: &str) -> Node {
    row()
        .key("header")
        .h(60)
        .shrink(0.0)
        .pl(20)
        .pr(20)
        .gap(12)
        .items_center()
        .bg(rgb(PANEL))
        .border_b(1, rgb(RULE))
        .titlebar_drag()
        .child(
            col()
                .grow()
                .min_w(0)
                .gap(2)
                .child(label(title, 17.0, TEXT).bold().key("title"))
                .when(!sub.is_empty(), |n| {
                    n.child(label(sub, 11.5, MUTED).truncate())
                }),
        )
}

pub fn page_header(state: &State, title: &str, sub: &str, ranged: bool) -> Node {
    let titles = Range::ALL.map(Range::title);
    let chosen = Range::ALL
        .iter()
        .position(|&r| r == state.range)
        .unwrap_or(Range::ALL.len() - 1);
    let pause_title = if state.live { "Pause" } else { "Resume" };
    let pause_label = if state.live {
        "Pause Updates"
    } else {
        "Resume Updates"
    };

    header(title, sub)
        .when(ranged, |n| {
            n.child(
                native::segmented(&titles, chosen)
                    .key("range")
                    .label("Time range")
                    .on_change(|s: &mut State, e, _| {
                        if let Some(&r) = Range::ALL.get(e.value as usize) {
                            s.set_range(r);
                        }
                    }),
            )
        })
        .child(
            native::button(pause_title)
                .key("pause")
                .label(pause_label)
                .tooltip(pause_label)
                .on_change(|s: &mut State, _, _| s.toggle_live()),
        )
}

pub fn modal_dialog(
    key: &str,
    title: &str,
    desc: &str,
    ok_label: &str,
    danger: bool,
    on_ok: impl Fn(&mut State, &Event, &mut Cx) + 'static,
) -> Node {
    let accent_border = if danger {
        rgb(DANGER).alpha(0.5)
    } else {
        rgb(RULE)
    };
    let card_body = col()
        .w_full()
        .p(22)
        .gap(14)
        .above_native()
        .child(
            row()
                .w_full()
                .gap(10)
                .items_center()
                .when(danger, |n| {
                    n.child(
                        row()
                            .w(28)
                            .h(28)
                            .shrink(0.0)
                            .items_center()
                            .justify_center()
                            .rounded(8)
                            .bg(rgb(DANGER).alpha(0.18))
                            .child(
                                symbol("exclamationmark.triangle.fill")
                                    .size(14)
                                    .color(rgb(DANGER)),
                            ),
                    )
                })
                .child(label(title, 15.0, TEXT).bold().grow().min_w(0)),
        )
        .when(!desc.is_empty(), |n| {
            n.child(label(desc, 12.5, MUTED).line_height(1.35))
        })
        .child(
            row()
                .w_full()
                .pt(4)
                .gap(8)
                .justify_end()
                .items_center()
                .child(
                    native::button("Cancel")
                        .key("dialog-cancel")
                        .on_change(|s: &mut State, _, _| s.close_dialog()),
                )
                .child(
                    native::default_button(ok_label)
                        .key("dialog-ok")
                        .on_change(on_ok),
                ),
        );

    let dialog_card = stack()
        .key(key)
        .w(400)
        .rounded(16)
        .bg(rgb(CARD).alpha(0.78))
        .border(1, accent_border)
        .shadow(Shadow::FLOAT)
        .opaque()
        .clip()
        .child(native::glass(16).absolute().inset(0))
        .child(card_body);

    stack()
        .size_full()
        .child(
            row()
                .size_full()
                .bg(Color::BLACK.alpha(0.45))
                .opaque()
                .on_click(|s: &mut State, _, _| s.close_dialog()),
        )
        .child(
            col()
                .size_full()
                .items_center()
                .justify_center()
                .passthrough()
                .child(dialog_card),
        )
}

pub fn toasts(state: &State) -> Node {
    if state.toasts.is_empty() {
        return row().w(0).h(0).passthrough();
    }
    col()
        .absolute()
        .right(20)
        .bottom(20)
        .gap(8)
        .items_end()
        .passthrough()
        .above_native()
        .children(state.toasts.iter().map(|t| {
            let (tint, icon) = match t.kind {
                ToastKind::Success => (OK, "checkmark.circle.fill"),
                ToastKind::Warning => (WARN, "exclamationmark.triangle.fill"),
                ToastKind::Danger => (DANGER, "xmark.circle.fill"),
            };
            let id = t.id;
            row()
                .key(format!("toast-{id}"))
                .ax(Role::Button)
                .label(format!("{}: {}", t.title, t.message))
                .cursor(Cursor::Pointer)
                .max_w(340)
                .px(14)
                .py(10)
                .gap(10)
                .items_center()
                .rounded(12)
                .bg(rgb(CARD))
                .border(1, rgb(tint).alpha(0.45))
                .shadow(Shadow::FLOAT)
                .on_click(move |s: &mut State, _, _| s.dismiss_toast(id))
                .child(symbol(icon).size(15).color(rgb(tint)))
                .child(
                    col()
                        .grow()
                        .min_w(0)
                        .gap(2)
                        .child(label(&t.title, 12.5, TEXT).weight(600).truncate())
                        .when(!t.message.is_empty(), |n| {
                            n.child(label(&t.message, 11.5, MUTED).lines(2))
                        }),
                )
                .child(symbol("xmark").size(10).color(rgb(MUTED)))
        }))
}

pub fn now_unix_from_state(state: &State) -> i64 {
    state.now_unix()
}
