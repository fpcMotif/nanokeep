import * as Array from "effect/Array"
import { pipe } from "effect/Function"
import * as Option from "effect/Option"
import * as Record from "effect/Record"
import { type Machine, type Range, bytes, percent, rangeSeconds, rate, split, tint, uptime, watts } from "./model"

export type Stat = { label: string; value: string; note?: string }

export type ChartSeries = { label: string; color: string; values: readonly number[] }

export type BarItem = { label: string; fraction: number; value: string; color: string; note?: string }

export type RowItem = { label: string; value: string; link?: string }

export type ListItem = { name: string; badge?: string; value: string; fraction?: number }

export type Segment = { label: string; value: string; fraction: number; color: string }

export type Block = {
  kind: "hero" | "chart" | "bars" | "rows" | "list" | "segments" | "ring" | "text" | "button"
  caption?: string; value?: string; unit?: string; stats?: Stat[]
  series?: ChartSeries[]; max?: number; axis?: string[]
  groups?: { title?: string; items: BarItem[] }[]; columns?: number
  rows?: RowItem[]; items?: ListItem[]; segments?: Segment[]
  fraction?: number; label?: string; text?: string; action?: string
}

export type Section = {
  id: string; title: string; icon: string; tint: string; span: number
  trailing?: string; link?: string; blocks: Block[]
}

export type Dashboard = { title: string; subtitle: string; range?: string; live?: boolean; sections: Section[] }

export type Context = { range: Range; live: boolean; showSerial: boolean; cleanBytes: Option.Option<number> }

const section = (id: string, title: string, icon: string, color: string, span: number, blocks: Block[], extra: Partial<Section> = {}): Section =>
  ({ id, title, icon, tint: color, span, blocks, ...extra })

const hero = (caption: string, text: string, stats: Stat[]): Block => {
  const [value, unit] = split(text)
  return { kind: "hero", caption, value, unit, stats }
}

const percentHero = (caption: string, fraction: number, stats: Stat[]): Block =>
  ({ kind: "hero", caption, value: String(Math.round(fraction * 100)), unit: "%", stats })

function axis(range: Range): string[] {
  const s = rangeSeconds[range]
  const label = (t: number) => t === 0 ? "now" : t >= 60 ? `${Math.round(t / 60)}m` : `${t}s`
  return [s, (s * 3) / 4, s / 2, s / 4, 0].map(label)
}

function peak(...series: (readonly number[])[]): number {
  const n = Math.max(0, ...series.map(s => s.length))
  return pipe(
    Array.makeBy(n, i => series.reduce((sum, s) => sum + Option.getOrElse(Array.get(s, i), () => 0), 0)),
    Array.reduce(0, (a, b) => Math.max(a, b))
  )
}

const chart = (range: Range, series: ChartSeries[], max: number): Block =>
  ({ kind: "chart", series, max, axis: axis(range) })

const rateChart = (range: Range, series: ChartSeries[]): Block =>
  chart(range, series, Math.max(64 * 1024, peak(...series.map(s => s.values)) * 1.15))

function topList(entries: readonly { name: string; count: number; value: number }[], format: (v: number) => string, limit = 8): Block {
  const max = Math.max(1e-9, ...entries.map(e => e.value))
  return {
    kind: "list",
    items: entries.slice(0, limit).map(e => ({
      name: e.name, value: format(e.value), fraction: e.value / max,
      ...(e.count > 1 ? { badge: `×${e.count}` } : {})
    }))
  }
}

const cpuLoad = (m: Machine) => m.cpu.user + m.cpu.system
const memFraction = (m: Machine) => m.memory.total > 0 ? m.memory.used / m.memory.total : 0

function cpuChart(m: Machine, range: Range): Block {
  return chart(range, [
    { label: "User", color: tint.cpu, values: m.charts.cpuUser },
    { label: "System", color: tint.cpuSystem, values: m.charts.cpuSystem }
  ], 1)
}

function memoryChart(m: Machine, range: Range): Block {
  return chart(range, [
    { label: "App", color: tint.memory, values: m.charts.memApp },
    { label: "Wired", color: tint.wired, values: m.charts.memWired },
    { label: "Compressed", color: tint.compressed, values: m.charts.memCompressed }
  ], 1)
}

function diskChart(m: Machine, range: Range): Block {
  return rateChart(range, [
    { label: "Read", color: tint.disk, values: m.charts.diskRead },
    { label: "Write", color: tint.diskWrite, values: m.charts.diskWrite }
  ])
}

function netChart(m: Machine, range: Range): Block {
  return rateChart(range, [
    { label: "Down", color: tint.network, values: m.charts.netDown },
    { label: "Up", color: tint.netUp, values: m.charts.netUp }
  ])
}

function powerChart(m: Machine, range: Range): Block {
  return chart(range, [{ label: "Apps", color: tint.energy, values: m.charts.power }], Math.max(5, peak(m.charts.power) * 1.15))
}

function overview(m: Machine, c: Context): Section[] {
  const out: Section[] = [
    section("cpu", "CPU", "cpu", tint.cpu, 3, [
      percentHero("Now", cpuLoad(m), [
        { label: "User", value: percent(m.cpu.user) },
        { label: "System", value: percent(m.cpu.system) },
        { label: "Load", value: m.load.map(l => l.toFixed(1)).join(" ") }
      ]),
      cpuChart(m, c.range)
    ], { link: "cpu" }),
    section("memory", "Memory", "memorychip", tint.memory, 3, [
      hero(`In use of ${bytes(m.memory.total)}`, bytes(m.memory.used), [
        { label: "App", value: bytes(m.memory.app) },
        { label: "Wired", value: bytes(m.memory.wired) },
        { label: "Compressed", value: bytes(m.memory.compressed) }
      ]),
      memoryChart(m, c.range)
    ], { link: "memory" }),
    section("gpu", "GPU", "cube", tint.gpu, 2, [
      percentHero(`${m.gpu.cores} cores`, m.gpu.device, [{ label: "Memory", value: bytes(m.gpu.inUse) }]),
      chart(c.range, [{ label: "Device", color: tint.gpu, values: m.charts.gpu }], 1)
    ], { link: "gpu" }),
    section("disk", "Disk", "internaldrive", tint.disk, 2, [
      hero("Read and write", rate(m.disk.read + m.disk.write), [
        { label: "Free", value: bytes(m.disk.volume.free) }
      ]),
      diskChart(m, c.range)
    ], { link: "disk" }),
    section("network", "Network", "network", tint.network, 2, [
      hero("Down and up", rate(m.net.down + m.net.up), [
        { label: "Down", value: rate(m.net.down) },
        { label: "Up", value: rate(m.net.up) }
      ]),
      netChart(m, c.range)
    ], { link: "network" })
  ]
  out.push(section("energy", "Energy", "bolt.fill", tint.energy, Option.isNone(c.cleanBytes) ? 6 : 3, [
    hero("Apps use now", watts(m.power.apps), [
      { label: "Source", value: m.power.source },
      ...(m.power.battery === undefined ? [] : [{ label: "Battery", value: `${m.power.battery}%` }]),
      { label: "Thermal", value: m.power.thermal }
    ]),
    powerChart(m, c.range)
  ], { link: "energy" }))
  out.push(Option.match(c.cleanBytes, {
    onNone: () => section("cleanup", "Cleanup", "sparkles", tint.pink, 6, [{
      kind: "button", caption: "Cleanup hasn't looked yet", text: "Find caches, logs and leftovers you can remove.",
      label: "Look now", action: "cleanup"
    }]),
    onSome: cleanBytes => section("cleanup", "Cleanup", "sparkles", tint.pink, 3, [
      hero("Found to clean", bytes(cleanBytes), []),
      { kind: "button", text: "Review what Cleanup found.", label: "Open Cleanup", action: "cleanup" }
    ], { link: "cleanup" })
  }))
  return out
}

function cpu(m: Machine, c: Context): Section[] {
  const group = (performance: boolean, title: string) => ({
    title,
    items: m.cpu.cores.map((core, i) => ({ core, i })).filter(({ core }) => core.performance === performance)
      .map(({ core, i }) => ({ label: `Core ${i + 1}`, fraction: core.busy, value: percent(core.busy), color: performance ? tint.cpu : tint.cpuSystem }))
  })
  return [
    section("load", "CPU", "cpu", tint.cpu, 6, [
      percentHero("Total load", cpuLoad(m), [
        { label: "User", value: percent(m.cpu.user) },
        { label: "System", value: percent(m.cpu.system) },
        { label: "Load average", value: m.load.map(l => l.toFixed(2)).join("  "), note: "1, 5, 15 min" },
        { label: "Processes", value: String(m.processCount) },
        { label: "Threads", value: String(m.threads) }
      ]),
      cpuChart(m, c.range)
    ], { trailing: m.chip }),
    section("cores", "Cores", "square.grid.3x3", tint.cpu, 3, [{
      kind: "bars", columns: 2,
      groups: pipe(
        [group(true, `Performance · ${m.cpu.performanceCores}`), group(false, `Efficiency · ${m.cpu.efficiencyCores}`)],
        Array.filter(g => Array.isReadonlyArrayNonEmpty(g.items))
      )
    }], { trailing: `${m.cpu.cores.length} cores` }),
    section("top", "Top Processes", "list.bullet", tint.cpu, 3, [topList(m.tops.cpu, v => `${v.toFixed(1)}%`)], { link: "processes" })
  ]
}

function pressureColorFor(pressure: number): string {
  if (pressure < 0.5) {
    return tint.memory
  } else if (pressure < 0.8) {
    return tint.wired
  } else {
    return tint.gpu
  }
}

function memory(m: Machine, c: Context): Section[] {
  const t = Math.max(1, m.memory.total)
  const pressureColor = pressureColorFor(m.memory.pressure)
  return [
    section("used", "Memory", "memorychip", tint.memory, 6, [
      hero(`In use of ${bytes(m.memory.total)}`, bytes(m.memory.used), [
        { label: "App", value: bytes(m.memory.app) },
        { label: "Wired", value: bytes(m.memory.wired) },
        { label: "Compressed", value: bytes(m.memory.compressed) },
        { label: "Cached", value: bytes(m.memory.cached) },
        { label: "Swap", value: bytes(m.memory.swapUsed), note: `of ${bytes(m.memory.swapTotal)}` }
      ]),
      { kind: "segments", segments: [
        { label: "App", value: bytes(m.memory.app), fraction: m.memory.app / t, color: tint.memory },
        { label: "Wired", value: bytes(m.memory.wired), fraction: m.memory.wired / t, color: tint.wired },
        { label: "Compressed", value: bytes(m.memory.compressed), fraction: m.memory.compressed / t, color: tint.compressed },
        { label: "Cached", value: bytes(m.memory.cached), fraction: m.memory.cached / t, color: "#8e8e93" },
        { label: "Free", value: bytes(m.memory.free), fraction: m.memory.free / t, color: "#d1d1d6" }
      ] },
      memoryChart(m, c.range)
    ]),
    section("breakdown", "Breakdown", "chart.pie", tint.memory, 3, [{
      kind: "ring", label: percent(memFraction(m)), text: "used",
      segments: [
        { label: "App", value: bytes(m.memory.app), fraction: m.memory.app / t, color: tint.memory },
        { label: "Wired", value: bytes(m.memory.wired), fraction: m.memory.wired / t, color: tint.wired },
        { label: "Compressed", value: bytes(m.memory.compressed), fraction: m.memory.compressed / t, color: tint.compressed },
        { label: "Cached", value: bytes(m.memory.cached), fraction: m.memory.cached / t, color: "#8e8e93" }
      ]
    }]),
    section("pressure", "Pressure", "gauge.with.dots.needle.50percent", pressureColor, 3, [
      { kind: "segments", segments: [{ label: "Pressure", value: percent(m.memory.pressure), fraction: m.memory.pressure, color: pressureColor }] },
      { kind: "rows", rows: [
        { label: "Pressure", value: percent(m.memory.pressure) },
        { label: "Free", value: bytes(m.memory.free) },
        { label: "Page-ins", value: `${Math.round(m.memory.pageIns)}/s` },
        { label: "Swap-outs", value: `${Math.round(m.memory.swapOuts)}/s` }
      ] }
    ]),
    section("top", "Top Processes", "list.bullet", tint.memory, 6, [topList(m.tops.memory, bytes, 10)], { link: "processes" })
  ]
}

function gpu(m: Machine, c: Context): Section[] {
  return [
    section("use", "GPU", "cube", tint.gpu, 6, [
      percentHero("Device utilization", m.gpu.device, [
        { label: "Renderer", value: percent(m.gpu.renderer) },
        { label: "Tiler", value: percent(m.gpu.tiler) },
        { label: "Cores", value: String(m.gpu.cores) },
        { label: "Memory in use", value: bytes(m.gpu.inUse) }
      ]),
      chart(c.range, [{ label: "Device", color: tint.gpu, values: m.charts.gpu }], 1)
    ], { trailing: m.chip }),
    section("units", "Utilization", "chart.bar", tint.gpu, 3, [{
      kind: "bars", columns: 1, groups: [{ items: [
        { label: "Device", fraction: m.gpu.device, value: percent(m.gpu.device), color: tint.gpu },
        { label: "Renderer", fraction: m.gpu.renderer, value: percent(m.gpu.renderer), color: tint.gpu },
        { label: "Tiler", fraction: m.gpu.tiler, value: percent(m.gpu.tiler), color: tint.gpu }
      ] }]
    }]),
    section("memory", "Memory", "memorychip", tint.gpu, 3, [{ kind: "rows", rows: [
      { label: "In use", value: bytes(m.gpu.inUse) },
      { label: "Allocated", value: bytes(m.gpu.allocated) },
      { label: "Shared with", value: bytes(m.memory.total) }
    ] }])
  ]
}

function disk(m: Machine, c: Context): Section[] {
  const v = m.disk.volume
  const used = Math.max(0, v.total - v.free)
  const total = Math.max(1, v.total)
  return [
    section("io", "Disk", "internaldrive", tint.disk, 6, [
      hero("Read and write", rate(m.disk.read + m.disk.write), [
        { label: "Read", value: rate(m.disk.read) },
        { label: "Write", value: rate(m.disk.write) },
        { label: "Read since boot", value: bytes(m.disk.readTotal) },
        { label: "Written since boot", value: bytes(m.disk.writtenTotal) }
      ]),
      diskChart(m, c.range)
    ]),
    section("volume", v.name || "Volume", "externaldrive", tint.disk, 3, [
      { kind: "ring", label: percent(used / total), text: "used", segments: [
        { label: "Used", value: bytes(used), fraction: used / total, color: tint.disk },
        { label: "Free", value: bytes(v.free), fraction: v.free / total, color: "#d1d1d6" }
      ] },
      { kind: "rows", rows: [
        { label: "Capacity", value: bytes(v.total) },
        { label: "Format", value: v.format },
        { label: "Device", value: v.device }
      ] }
    ]),
    section("top", "Top Processes", "list.bullet", tint.disk, 3, [topList(m.tops.disk, rate)], { link: "processes" })
  ]
}

function network(m: Machine, c: Context): Section[] {
  return [
    section("traffic", "Network", "network", tint.network, 6, [
      hero("Down and up", rate(m.net.down + m.net.up), [
        { label: "Down", value: rate(m.net.down) },
        { label: "Up", value: rate(m.net.up) },
        { label: "Received since boot", value: bytes(m.net.received) },
        { label: "Sent since boot", value: bytes(m.net.sent) }
      ]),
      netChart(m, c.range)
    ]),
    section("interfaces", "Interfaces", "point.3.connected.trianglepath.dotted", tint.network, 6, [
      Array.match(m.net.interfaces, {
        onEmpty: () => ({ kind: "text" as const, text: "No interface is connected." }),
        onNonEmpty: items => ({ kind: "rows" as const, rows: items.map(i => ({ label: i.name, value: i.address })) })
      })
    ])
  ]
}

function energy(m: Machine, c: Context): Section[] {
  const temp = (t: number | undefined) => t === undefined ? "–" : `${Math.round(t)}°C`
  return [
    section("power", "Energy", "bolt.fill", tint.energy, 6, [
      hero("Apps use now", watts(m.power.apps), [
        { label: "Source", value: m.power.source },
        { label: "Battery", value: m.power.battery === undefined ? "None" : `${m.power.battery}%`, ...(m.power.charging ? { note: "Charging" } : {}) },
        { label: "Thermal", value: m.power.thermal },
        { label: "CPU", value: temp(m.power.cpuTemp) }
      ]),
      powerChart(m, c.range)
    ]),
    section("heat", "Temperature", "thermometer.medium", tint.energy, 3, [{ kind: "rows", rows: [
      { label: "CPU average", value: temp(m.power.cpuTemp) },
      { label: "CPU hottest", value: temp(m.power.cpuTempMax) },
      { label: "Storage", value: temp(m.power.storageTemp) },
      { label: "Thermal state", value: m.power.thermal }
    ] }]),
    section("awake", "Keeping Awake", "cup.and.saucer", tint.energy, 3, [
      Array.match(m.power.awake, {
        onEmpty: () => ({ kind: "text" as const, text: "Nothing keeps the Mac awake." }),
        onNonEmpty: items => ({ kind: "list" as const, items: items.slice(0, 8).map(a => ({ name: a.name, value: a.reason })) })
      })
    ], { trailing: String(m.power.awake.length) }),
    section("top", "Top Processes", "list.bullet", tint.energy, 6, [topList(m.tops.energy, watts)], { link: "processes" })
  ]
}

function about(m: Machine, c: Context): Section[] {
  const a = m.about
  const date = new Date(a.booted * 1000).toLocaleString("en-US", { dateStyle: "medium", timeStyle: "short" })
  const v = m.disk.volume
  return [
    section("mac", a.model, "laptopcomputer", "#8e8e93", 3, [{ kind: "rows", rows: [
      { label: "Name", value: a.computer },
      { label: "Model", value: a.modelId },
      { label: "Chip", value: m.chip },
      { label: "Cores", value: `${m.cpu.cores.length} CPU · ${m.gpu.cores} GPU` },
      { label: "Memory", value: bytes(m.memory.total) },
      c.showSerial && a.serial !== undefined
        ? { label: "Serial number", value: a.serial, link: "serial" }
        : { label: "Serial number", value: "Show", link: "serial" }
    ] }]),
    section("software", a.os, "apple.logo", "#8e8e93", 3, [{ kind: "rows", rows: [
      { label: "Build", value: a.build },
      { label: "Kernel", value: a.kernel },
      { label: "Booted", value: date },
      { label: "Uptime", value: uptime(m.uptime).replace("Up ", "") }
    ] }]),
    section("displays", "Displays", "display", "#8e8e93", 3, [{ kind: "rows", rows: a.displays.map((d, i) => ({
      label: d.main ? "Main display" : `Display ${i + 1}`,
      value: `${d.width} × ${d.height}${d.scale > 1 ? ` @${d.scale}x` : ""}`
    })) }]),
    section("storage", "Storage", "internaldrive", "#8e8e93", 3, [
      { kind: "segments", segments: [{ label: "Used", value: bytes(v.total - v.free), fraction: (v.total - v.free) / Math.max(1, v.total), color: tint.disk }] },
      { kind: "rows", rows: [
        { label: v.name || "Volume", value: `${bytes(v.free)} free of ${bytes(v.total)}` },
        { label: "Format", value: v.format }
      ] }
    ])
  ]
}

export function dashboard(page: string, maybeMachine: Option.Option<Machine>, c: Context): Option.Option<Dashboard> {
  const build = (title: string, subtitle: (m: Machine) => string, sections: (m: Machine, c: Context) => Section[], timed = true): Dashboard => {
    const sub = Option.match(maybeMachine, { onNone: () => "", onSome: subtitle })
    const list = Option.match(maybeMachine, { onNone: () => [] as Section[], onSome: m => sections(m, c) })
    return timed
      ? { title, subtitle: sub, range: c.range, live: c.live, sections: list }
      : { title, subtitle: sub, live: c.live, sections: list }
  }
  const pages: globalThis.Record<string, () => Dashboard> = {
    overview: () => build("Overview", m => `${m.machine} · ${m.chip}`, overview),
    cpu: () => build("CPU", m => `${m.cpu.performanceCores} performance and ${m.cpu.efficiencyCores} efficiency cores`, cpu),
    memory: () => build("Memory", m => `${bytes(m.memory.total)} unified memory`, memory),
    gpu: () => build("GPU", m => `${m.gpu.cores}-core GPU`, gpu),
    disk: () => build("Disk", m => `${m.disk.volume.name} · ${m.disk.volume.format}`, disk),
    network: () => build("Network", m => m.net.interfaces.map(i => i.name).join(", "), network),
    energy: () => build("Energy", m => `On ${m.power.source}`, energy),
    about: () => build("About This Mac", m => `${m.about.os} · ${m.about.build}`, about, false)
  }
  return Option.map(Record.get(pages, page), render => render())
}
