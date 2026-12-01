import * as UiSchema from "@effect/ui/UiSchema"
import { component } from "effect-swiftui"
import * as Schema from "effect/Schema"
import { ago, bytes, split } from "./model"
import { Cleanup, CleanupScanner, RemovalOutcome, type RemovalRequest, Remover } from "./natives"

const specs = [
  { kind: "caches", title: "Caches", desc: "Apps make them again as they need them", note: "Open apps may rebuild some of them right away.", icon: "archivebox", color: "#0a84ff", selected: true },
  { kind: "packages", title: "Package Caches", desc: "Downloads package managers fetch again as they install", note: "The next install downloads these packages again.", icon: "shippingbox", color: "#ff6b00", selected: false },
  { kind: "developer", title: "Developer", desc: "Xcode's builds, and git worktrees with nothing to commit", note: "Xcode builds from scratch the next time. Git removes the worktrees; their branches and commits stay.", icon: "hammer", color: "#ff375f", selected: false },
  { kind: "agents", title: "Agent Sessions", desc: "Claude Code's and Codex's sessions over a month old", note: "You can't resume these conversations after they go.", icon: "bubble.left.and.bubble.right", color: "#5ac8fa", selected: false },
  { kind: "installers", title: "Installers", desc: "Disk images and packages left in Downloads", note: "Download them again to install the apps again.", icon: "opticaldiscdrive", color: "#a2845e", selected: false },
  { kind: "logs", title: "Logs", desc: "Apps' logs and crash reports", note: "Crash reports you have not sent go too.", icon: "doc.text", color: "#ff9f0a", selected: true },
  { kind: "temporary", title: "Temporary Files", desc: "Left by apps, unchanged for three days", note: "Only files nothing changed for three days.", icon: "clock", color: "#30b0c7", selected: true },
  { kind: "trash", title: "Trash", desc: "Deleted for good", note: "What is in the Trash is deleted for good.", icon: "trash", color: "#8e8e93", selected: false }
] as const

const Item = Schema.Struct({
  path: Schema.String, name: Schema.String, bytes: Schema.Number, files: Schema.Number, modified: Schema.Number,
  repo: Schema.optional(Schema.String)
})
const Category = Schema.Struct({ kind: Schema.String, items: Schema.Array(Item) })
type Category = typeof Category.Type
const Scan = Schema.Struct({ generation: Schema.Number, done: Schema.Boolean, doing: Schema.String, categories: Schema.Array(Category) })
const decodeScan = Schema.decodeUnknownSync(Scan)
const decodeOutcome = Schema.decodeUnknownSync(RemovalOutcome)

const Phase = Schema.Literals(["idle", "scanning", "found", "cleaning"])

const total = (c: Category | undefined) => c ? c.items.reduce((sum, i) => sum + i.bytes, 0) : 0

function request(id: number, categories: readonly Category[], selected: readonly string[]): RemovalRequest {
  const chosen = categories.filter(c => selected.includes(c.kind))
  return {
    id,
    items: chosen.flatMap(c => c.items.filter(i => i.repo === undefined).map(i => ({ path: i.path, forever: c.kind === "trash", bytes: i.bytes }))),
    worktrees: chosen.flatMap(c => c.items.flatMap(i => i.repo === undefined ? [] : [{ repo: i.repo, path: i.path, bytes: i.bytes }]))
  }
}

const BodyProps = Schema.Struct({
  visible: Schema.Boolean, generation: Schema.Number, phase: Phase, selected: Schema.Array(Schema.String), expanded: Schema.Array(Schema.String),
  confirm: Schema.Boolean, clean: Schema.NullOr(Schema.Number), scannedAt: Schema.NullOr(Schema.Number), notice: Schema.String
})
const BodyMessage = UiSchema.TaggedEnum({
  Scanned: { scan: Scan },
  Acted: { action: Schema.String, kind: Schema.NullOr(Schema.String) },
  Removed: { outcome: RemovalOutcome }
})
const BodyEvents = UiSchema.TaggedEnum({
  Found: { bytes: Schema.Number },
  Acted: { action: Schema.String, kind: Schema.NullOr(Schema.String) },
  Removed: { outcome: RemovalOutcome }
})

const CleanupBody = component({
  name: "CleanupBody",
  props: BodyProps,
  model: Schema.Struct({ categories: Schema.Array(Category), doing: Schema.String }),
  message: BodyMessage,
  events: BodyEvents
}).make({
  init: () => ({ categories: [], doing: "" }),
  update: {
    Scanned: ($, { scan }) => {
      if (scan.generation !== $.props.generation) return $.model
      const next = $.set({ categories: scan.categories, doing: scan.doing })
      return scan.done ? next.emit(BodyEvents.Found({ bytes: scan.categories.reduce((sum, c) => sum + total(c), 0) })) : next
    },
    Acted: ($, { action, kind }) => $.emit(BodyEvents.Acted({ action, kind })),
    Removed: ($, { outcome }) => $.emit(BodyEvents.Removed({ outcome }))
  },
  view: (h, model) => {
    const p = h.props
    const byKind = new Map(model.categories.map(c => [c.kind, c]))
    const found = model.categories.reduce((sum, c) => sum + total(c), 0)
    const chosenBytes = model.categories.filter(c => p.selected.includes(c.kind)).reduce((sum, c) => sum + total(c), 0)
    const now = Date.now() / 1000
    const [foundValue, foundUnit] = p.phase === "idle" ? ["–", ""] : split(bytes(found))
    const chosenNotes = specs.filter(s => p.selected.includes(s.kind) && total(byKind.get(s.kind)) > 0).map(s => s.note)
    const subtitle = p.phase === "scanning" ? (model.doing || "Looking…")
      : p.phase === "cleaning" ? "Cleaning…"
      : p.phase === "idle" ? "Cleanup hasn't looked yet"
      : p.scannedAt === null ? "" : `Looked ${ago(p.scannedAt, now).toLowerCase()}`
    return h.stack.children(
      CleanupScanner<typeof BodyMessage.Type>({ generation: p.generation }, scan => BodyMessage.Scanned({ scan: decodeScan(scan) })),
      Remover<typeof BodyMessage.Type>({ request: p.clean === null ? null : request(p.clean, model.categories, p.selected) },
        outcome => BodyMessage.Removed({ outcome: decodeOutcome(outcome) })),
      Cleanup<typeof BodyMessage.Type>({
        title: "Cleanup", subtitle, phase: p.phase, found: foundValue, foundUnit,
        chosen: p.phase === "idle" ? "Look to see what you can remove" : `${bytes(chosenBytes)} chosen`,
        cleanTitle: chosenBytes > 0 ? `Clean ${bytes(chosenBytes)}` : "Clean",
        canClean: p.phase === "found" && chosenBytes > 0,
        legend: specs.flatMap(s => {
          const size = total(byKind.get(s.kind))
          return size > 0 ? [{ label: s.title, value: bytes(size), color: s.color, fraction: size / Math.max(1, found) }] : []
        }),
        rows: specs.map(s => {
          const c = byKind.get(s.kind)
          const size = total(c)
          const empty = c === undefined || c.items.length === 0
          return {
            kind: s.kind, title: s.title, desc: s.desc, note: s.note, icon: s.icon, color: s.color,
            size: c === undefined ? "–" : empty ? "Nothing" : bytes(size),
            files: empty ? "–" : c.items.reduce((sum, i) => sum + i.files, 0).toLocaleString("en-US"),
            modified: empty ? "–" : ago(Math.max(...c.items.map(i => i.modified)), now),
            selected: p.selected.includes(s.kind), expanded: p.expanded.includes(s.kind), empty,
            items: c && p.expanded.includes(s.kind) ? c.items.slice(0, 12).map(i => ({ name: i.name, size: bytes(i.bytes) })) : []
          }
        }),
        ...(p.visible && p.confirm && chosenBytes > 0 ? {
          confirm: { title: `Clean ${bytes(chosenBytes)}?`, message: chosenNotes.join(" "), action: "Clean", destructive: true }
        } : {}),
        notice: p.notice
      }, e => BodyMessage.Acted({ action: e.action, kind: e.kind ?? null }))
    )
  }
})

const Message = UiSchema.TaggedEnum({
  Acted: { action: Schema.String, kind: Schema.NullOr(Schema.String) },
  Found: { bytes: Schema.Number },
  Removed: { outcome: RemovalOutcome }
})
type Message = typeof Message.Type
const Events = UiSchema.TaggedEnum({ Found: { bytes: Schema.Number } })

const toggle = (list: readonly string[], kind: string) => list.includes(kind) ? list.filter(k => k !== kind) : [...list, kind]

export const CleanupPage = component({
  name: "CleanupPage",
  props: Schema.Struct({ visible: Schema.Boolean }),
  model: Schema.Struct({
    generation: Schema.Number, phase: Phase, selected: Schema.Array(Schema.String), expanded: Schema.Array(Schema.String),
    confirm: Schema.Boolean, clean: Schema.NullOr(Schema.Number), cleans: Schema.Number,
    scannedAt: Schema.NullOr(Schema.Number), notice: Schema.String
  }),
  message: Message,
  events: Events
}).make({
  init: () => ({
    generation: 0, phase: "idle", selected: specs.filter(s => s.selected).map(s => s.kind), expanded: [],
    confirm: false, clean: null, cleans: 0, scannedAt: null, notice: ""
  }),
  update: {
    Acted: ({ model }, { action, kind }) => {
      switch (action) {
        case "scan": return model.phase === "scanning" || model.phase === "cleaning" ? model
          : { ...model, phase: "scanning", generation: model.generation + 1, confirm: false, notice: "" }
        case "toggle": return kind === null ? model : { ...model, selected: toggle(model.selected, kind) }
        case "expand": return kind === null ? model : { ...model, expanded: toggle(model.expanded, kind) }
        case "clean": return model.phase === "found" ? { ...model, confirm: true } : model
        case "cancel": return { ...model, confirm: false }
        case "confirm": {
          if (!model.confirm || model.phase !== "found") return { ...model, confirm: false }
          const id = model.cleans + 1
          return { ...model, confirm: false, phase: "cleaning", clean: id, cleans: id, notice: "" }
        }
        default: return model
      }
    },
    Found: ($, { bytes }) => $.set({ ...$.model, phase: "found", scannedAt: Date.now() / 1000 }).emit(Events.Found({ bytes })),
    Removed: ({ model }, { outcome }) => {
      if (model.clean !== outcome.id) return model
      const parts = [
        outcome.moved > 0 ? `moved ${bytes(outcome.moved)} to the Trash` : "",
        outcome.deleted > 0 ? `deleted ${bytes(outcome.deleted)}` : "",
        outcome.failed > 0 ? `${outcome.failed} could not go` : ""
      ].filter(s => s !== "")
      const notice = parts.length === 0 ? "Nothing changed." : `Cleanup ${parts.join(", ")}.`
      return { ...model, clean: null, phase: "scanning", generation: model.generation + 1, notice }
    }
  },
  view: (h, model) => CleanupBody(h, {
    props: {
      visible: h.props.visible, generation: model.generation, phase: model.phase, selected: model.selected, expanded: model.expanded,
      confirm: model.confirm, clean: model.clean, scannedAt: model.scannedAt, notice: model.notice
    },
    onEmit: {
      Found: ({ bytes }) => Message.Found({ bytes }),
      Acted: ({ action, kind }) => Message.Acted({ action, kind }),
      Removed: ({ outcome }) => Message.Removed({ outcome })
    }
  })
})
