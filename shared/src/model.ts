// traits-ignore-file separate-top-level-definitions: Top-level declarations are already blank-line separated with each schema paired only with its derived type.
import * as Option from "effect/Option"
import * as Schema from "effect/Schema"

export const Show = Schema.Literals(["all", "apps", "mine", "system"])

export const Sort = Schema.Literals(["name", "cpu", "memory", "threads", "disk", "cpuTime", "pid", "user"])

export const Range = Schema.Literals(["1m", "5m", "15m", "1h"])
export type Range = typeof Range.Type

export type Page = "overview" | "processes" | "cpu" | "memory" | "gpu" | "disk" | "network" | "energy" | "apps" | "cleanup" | "about"

export const rangeSeconds: globalThis.Record<Range, number> = { "1m": 60, "5m": 300, "15m": 900, "1h": 3600 }

export const Process = Schema.Struct({
  pid: Schema.Number,
  name: Schema.String,
  user: Schema.String,
  mine: Schema.Boolean,
  app: Schema.Boolean,
  cpu: Schema.Number,
  memory: Schema.Number,
  threads: Schema.Number,
  cpuTime: Schema.Number,
  disk: Schema.Number,
  bundle: Schema.String
})
export type Process = typeof Process.Type

const Top = Schema.Array(Schema.Struct({ name: Schema.String, count: Schema.Number, value: Schema.Number }))

const Series = Schema.Array(Schema.Number)

export const Machine = Schema.Struct({
  machine: Schema.String,
  chip: Schema.String,
  uptime: Schema.Number,
  load: Schema.Array(Schema.Number),
  processCount: Schema.Number,
  threads: Schema.Number,
  cpu: Schema.Struct({
    user: Schema.Number, system: Schema.Number,
    cores: Schema.Array(Schema.Struct({ busy: Schema.Number, performance: Schema.Boolean })),
    performanceCores: Schema.Number, efficiencyCores: Schema.Number
  }),
  memory: Schema.Struct({
    total: Schema.Number, used: Schema.Number, app: Schema.Number, wired: Schema.Number, compressed: Schema.Number,
    cached: Schema.Number, free: Schema.Number, swapUsed: Schema.Number, swapTotal: Schema.Number,
    pressure: Schema.Number, pageIns: Schema.Number, swapOuts: Schema.Number
  }),
  gpu: Schema.Struct({
    cores: Schema.Number, device: Schema.Number, renderer: Schema.Number, tiler: Schema.Number,
    inUse: Schema.Number, allocated: Schema.Number
  }),
  disk: Schema.Struct({
    read: Schema.Number, write: Schema.Number, readTotal: Schema.Number, writtenTotal: Schema.Number,
    volume: Schema.Struct({ name: Schema.String, total: Schema.Number, free: Schema.Number, format: Schema.String, device: Schema.String })
  }),
  net: Schema.Struct({
    down: Schema.Number, up: Schema.Number, received: Schema.Number, sent: Schema.Number,
    interfaces: Schema.Array(Schema.Struct({ name: Schema.String, address: Schema.String }))
  }),
  power: Schema.Struct({
    apps: Schema.Number, source: Schema.String, battery: Schema.optional(Schema.Number), charging: Schema.Boolean,
    thermal: Schema.String, awake: Schema.Array(Schema.Struct({ name: Schema.String, reason: Schema.String })),
    cpuTemp: Schema.optional(Schema.Number), cpuTempMax: Schema.optional(Schema.Number), storageTemp: Schema.optional(Schema.Number)
  }),
  tops: Schema.Struct({ cpu: Top, memory: Top, energy: Top, disk: Top }),
  charts: Schema.Struct({
    cpuUser: Series, cpuSystem: Series, memApp: Series, memWired: Series, memCompressed: Series, gpu: Series,
    diskRead: Series, diskWrite: Series, netDown: Series, netUp: Series, power: Series
  }),
  about: Schema.Struct({
    model: Schema.String, modelId: Schema.String, os: Schema.String, build: Schema.String, kernel: Schema.String,
    computer: Schema.String, booted: Schema.Number, serial: Schema.optional(Schema.String),
    displays: Schema.Array(Schema.Struct({ width: Schema.Number, height: Schema.Number, scale: Schema.Number, main: Schema.Boolean }))
  })
})
export type Machine = typeof Machine.Type

export function bytes(n: number): string {
  const units = ["B", "KB", "MB", "GB", "TB"]
  let value = n, unit = 0
  while (value >= 1000 && unit < units.length - 1) { value /= 1000; unit++ }
  return `${unit === 0 || value >= 100 ? Math.round(value) : value.toFixed(1)} ${units[unit]}`
}

export function split(text: string): [string, string] {
  const [value = text, unit = ""] = text.split(" ")
  return [value, unit]
}

export function rate(n: number): string {
  return `${bytes(n)}/s`
}

export function percent(fraction: number): string {
  return `${Math.round(fraction * 100)}%`
}

export function watts(n: number): string {
  return n >= 10 ? `${Math.round(n)} W` : `${n.toFixed(1)} W`
}

export function clock(seconds: number): string {
  const h = Math.floor(seconds / 3600), m = Math.floor(seconds / 60) % 60, s = seconds % 60
  return h > 0 ? `${h}:${String(m).padStart(2, "0")}:${String(Math.floor(s)).padStart(2, "0")}` : `${m}:${s.toFixed(2).padStart(5, "0")}`
}

export function uptime(seconds: number): string {
  const d = Math.floor(seconds / 86400), h = Math.floor(seconds / 3600) % 24, m = Math.floor(seconds / 60) % 60
  return d > 0 ? `Up ${d}d ${h}h` : `Up ${h}h ${m}m`
}

export function ago(epochSeconds: number, now: number): string {
  const s = Math.max(0, now - epochSeconds)
  if (s < 60) return "Just now"
  if (s < 3600) return `${Math.floor(s / 60)} min ago`
  if (s < 86400) return `${Math.floor(s / 3600)} h ago`
  const days = Math.floor(s / 86400)
  if (days < 30) return days === 1 ? "Yesterday" : `${days} days ago`
  if (days < 365) return `${Math.floor(days / 30)} mo ago`
  return `${Math.floor(days / 365)} yr ago`
}

type ProcessFigures = {
  pid: number; name: string; user: string; cpu: string; memory: string; threads: string; disk: string; cpuTime: string; heavy: boolean
}

export type ProcessRow =
  | ({ kind: "group"; id: string; count: number; expanded: boolean } & ProcessFigures)
  | ({ kind: "process"; id: string; member: boolean } & ProcessFigures)

type Filters = { query: string; show: typeof Show.Type; sort: typeof Sort.Type; reversed: boolean }

const comparators: globalThis.Record<typeof Sort.Type, (a: Process, b: Process) => number> = {
  name: (a, b) => a.name.localeCompare(b.name),
  cpu: (a, b) => b.cpu - a.cpu,
  memory: (a, b) => b.memory - a.memory,
  threads: (a, b) => b.threads - a.threads,
  disk: (a, b) => b.disk - a.disk,
  cpuTime: (a, b) => b.cpuTime - a.cpuTime,
  pid: (a, b) => a.pid - b.pid,
  user: (a, b) => a.user.localeCompare(b.user) || b.memory - a.memory
}

const showPredicates: globalThis.Record<typeof Show.Type, (p: Process) => boolean> = {
  all: () => true,
  apps: p => p.app,
  mine: p => p.mine,
  system: p => !p.mine
}

const groupKey =(p: Process): string => p.bundle || p.name

const figures = (p: Process): ProcessFigures => ({
  pid: p.pid, name: p.name, user: p.user,
  cpu: p.cpu.toFixed(1), memory: bytes(p.memory), threads: String(p.threads),
  disk: p.disk >= 1 ? rate(p.disk) : "0", cpuTime: clock(p.cpuTime),
  heavy: p.memory >= 1e9
})

const sumGroup = (key: string, members: readonly [Process, ...Process[]]): Process => ({
  ...members[0],
  name: key,
  cpu: members.reduce((n, p) => n + p.cpu, 0),
  memory: members.reduce((n, p) => n + p.memory, 0),
  threads: members.reduce((n, p) => n + p.threads, 0),
  disk: members.reduce((n, p) => n + p.disk, 0),
  cpuTime: members.reduce((n, p) => n + p.cpuTime, 0)
})

export function processRows(processes: readonly Process[], f: Filters, expanded: readonly string[]): ProcessRow[] {
  const query = f.query.trim().toLowerCase()
  const order = comparators[f.sort]
  const compare = (a: Process, b: Process) => f.reversed ? order(b, a) : order(a, b)
  const matchesShow = showPredicates[f.show]
  const matchesQuery = (p: Process) =>
    query === "" || p.name.toLowerCase().includes(query) || p.bundle.toLowerCase().includes(query) || String(p.pid) === query
  const byKey = new Map<string, Process[]>()
  for (const p of processes) {
    if (!matchesShow(p) || !matchesQuery(p)) continue
    const key = groupKey(p)
    const members = byKey.get(key)
    if (members) members.push(p)
    else byKey.set(key, [p])
  }
  const groups = [...byKey].map(([key, members]) => {
    const sorted = members.sort(compare) as [Process, ...Process[]]
    return { key, members: sorted, total: sumGroup(key, sorted) }
  })
  return groups.sort((a, b) => compare(a.total, b.total)).flatMap(({ key, members, total }): ProcessRow[] => {
    const process = (p: Process, member: boolean): ProcessRow => ({ kind: "process", id: `p:${p.pid}`, member, ...figures(p) })
    if (members.length === 1) return [process(members[0], false)]
    const open = expanded.includes(key)
    const head: ProcessRow = { kind: "group", id: `g:${key}`, count: members.length, expanded: open, ...figures(total) }
    return open ? [head, ...members.map(p => process(p, true))] : [head]
  })
}

export type SidebarItem = { page: string; title: string; icon: string; tint: string; figure: string; section: string }

export type SidebarFigures = { apps: Option.Option<number>; cleanup: Option.Option<number> }

export function sidebar(maybeSample: Option.Option<Machine>, figures: SidebarFigures): SidebarItem[] {
  const item = (page: Page, title: string, icon: string, color: string, section: string, figure = ""): SidebarItem =>
    ({ page, title, icon, tint: color, figure, section })
  const reading = (format: (m: Machine) => string) =>
    Option.match(maybeSample, { onNone: () => "", onSome: format })
  return [
    item("overview", "Overview", "square.grid.2x2", "#636366", ""),
    item("processes", "Processes", "list.bullet", "#8e8e93", "", reading(s => String(s.processCount))),
    item("cpu", "CPU", "cpu", tint.cpu, "Hardware", reading(s => percent(s.cpu.user + s.cpu.system))),
    item("memory", "Memory", "memorychip", tint.memory, "Hardware", reading(s => s.memory.total > 0 ? percent(s.memory.used / s.memory.total) : "")),
    item("gpu", "GPU", "cube", tint.gpu, "Hardware", reading(s => percent(s.gpu.device))),
    item("disk", "Disk", "internaldrive", tint.disk, "Hardware", reading(s => rate(s.disk.read + s.disk.write))),
    item("network", "Network", "network", tint.network, "Hardware", reading(s => rate(s.net.down + s.net.up))),
    item("energy", "Energy", "bolt.fill", tint.energy, "Hardware", reading(s => watts(s.power.apps))),
    item("apps", "Apps", "square.grid.3x3.fill", "#8e8e93", "System", Option.match(figures.apps, { onNone: () => "", onSome: String })),
    item("cleanup", "Cleanup", "sparkles", "#ff2d78", "System", Option.match(figures.cleanup, { onNone: () => "", onSome: bytes })),
    item("about", "About This Mac", "laptopcomputer", "#8e8e93", "System")
  ]
}

export const tint = {
  cpu: "#0a84ff", cpuSystem: "#64d2ff",
  memory: "#30d158", wired: "#ffd60a", compressed: "#bf5af2",
  gpu: "#ff375f", disk: "#ff9f0a", diskWrite: "#ff375f",
  network: "#32ade6", netUp: "#bf5af2", energy: "#ffb300", pink: "#ff2d78"
} as const
