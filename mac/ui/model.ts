import * as Schema from "effect/Schema"

export const Show = Schema.Literals(["all", "apps", "mine", "system"])
export const Sort = Schema.Literals(["name", "cpu", "memory", "threads", "cpuTime", "pid", "user"])
export const Range = Schema.Literals(["1m", "5m", "15m", "1h"])
export type Range = typeof Range.Type
export type Page = "overview" | "processes" | "cpu" | "memory" | "gpu" | "disk" | "network" | "energy" | "apps" | "cleanup" | "about"

export const rangeSeconds: Record<Range, number> = { "1m": 60, "5m": 300, "15m": 900, "1h": 3600 }

export const Process = Schema.Struct({
  pid: Schema.Number,
  name: Schema.String,
  user: Schema.String,
  mine: Schema.Boolean,
  app: Schema.Boolean,
  cpu: Schema.Number,
  memory: Schema.Number,
  threads: Schema.Number,
  cpuTime: Schema.Number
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
    interfaces: Schema.Array(Schema.String)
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

export type ProcessRow = {
  pid: number; name: string; user: string; cpu: string; memory: string; threads: string; cpuTime: string; heavy: boolean
}

type Filters = { query: string; show: typeof Show.Type; sort: typeof Sort.Type; reversed: boolean }

function compare(sort: typeof Sort.Type): (a: Process, b: Process) => number {
  switch (sort) {
    case "name": return (a, b) => a.name.localeCompare(b.name)
    case "user": return (a, b) => a.user.localeCompare(b.user) || b.memory - a.memory
    case "pid": return (a, b) => a.pid - b.pid
    default: return (a, b) => b[sort] - a[sort]
  }
}

export function processRows(processes: readonly Process[], f: Filters): ProcessRow[] {
  const query = f.query.trim().toLowerCase()
  const order = compare(f.sort)
  return [...processes]
    .filter(p => f.show === "all" || (f.show === "apps" ? p.app : f.show === "mine" ? p.mine : !p.mine))
    .filter(p => query === "" || p.name.toLowerCase().includes(query) || String(p.pid) === query)
    .sort((a, b) => f.reversed ? order(b, a) : order(a, b))
    .map(p => ({
      pid: p.pid, name: p.name, user: p.user,
      cpu: p.cpu.toFixed(1), memory: bytes(p.memory), threads: String(p.threads), cpuTime: clock(p.cpuTime),
      heavy: p.memory >= 1e9
    }))
}

export type SidebarItem = { page: string; title: string; icon: string; tint: string; figure: string; section: string }

export type SidebarFigures = { apps: number | null; cleanup: number | null }

export function sidebar(sample: Machine | null, figures: SidebarFigures): SidebarItem[] {
  const item = (page: Page, title: string, icon: string, tint: string, section: string, figure = ""): SidebarItem =>
    ({ page, title, icon, tint, figure, section })
  const s = sample
  return [
    item("overview", "Overview", "square.grid.2x2", "#636366", ""),
    item("processes", "Processes", "list.bullet", "#8e8e93", "", s ? String(s.processCount) : ""),
    item("cpu", "CPU", "cpu", tint.cpu, "Hardware", s ? percent(s.cpu.user + s.cpu.system) : ""),
    item("memory", "Memory", "memorychip", tint.memory, "Hardware", s && s.memory.total > 0 ? percent(s.memory.used / s.memory.total) : ""),
    item("gpu", "GPU", "cube", tint.gpu, "Hardware", s ? percent(s.gpu.device) : ""),
    item("disk", "Disk", "internaldrive", tint.disk, "Hardware", s ? rate(s.disk.read + s.disk.write) : ""),
    item("network", "Network", "network", tint.network, "Hardware", s ? rate(s.net.down + s.net.up) : ""),
    item("energy", "Energy", "bolt.fill", tint.energy, "Hardware", s ? watts(s.power.apps) : ""),
    item("apps", "Apps", "square.grid.3x3.fill", "#8e8e93", "System", figures.apps === null ? "" : String(figures.apps)),
    item("cleanup", "Cleanup", "sparkles", "#ff2d78", "System", figures.cleanup === null ? "" : bytes(figures.cleanup)),
    item("about", "About This Mac", "laptopcomputer", "#8e8e93", "System")
  ]
}

export const tint = {
  cpu: "#0a84ff", cpuSystem: "#64d2ff",
  memory: "#30d158", wired: "#ffd60a", compressed: "#bf5af2",
  gpu: "#ff375f", disk: "#ff9f0a", diskWrite: "#ff375f",
  network: "#32ade6", netUp: "#bf5af2", energy: "#ffb300", pink: "#ff2d78"
} as const
