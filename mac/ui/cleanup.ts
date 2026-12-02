// traits-ignore-file read-time-and-randomness-through-effect: CleanupBody.view formats relative age labels synchronously; update reads time via Clock.
import * as Command from "@effect/ui/Command"
import * as Component from "@effect/ui/Component"
import * as UiSchema from "@effect/ui/UiSchema"
import { component } from "effect-swiftui"
import * as Array from "effect/Array"
import * as Clock from "effect/Clock"
import * as Effect from "effect/Effect"
import { pipe } from "effect/Function"
import * as Match from "effect/Match"
import * as Option from "effect/Option"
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

const CleanupPhase = UiSchema.TaggedEnum({
  Idle: {},
  Scanning: {},
  Found: { scannedAt: Schema.Option(Schema.Number), confirming: Schema.Boolean },
  Cleaning: { cleanId: Schema.Number, scannedAt: Schema.Option(Schema.Number) }
})
type CleanupPhase = typeof CleanupPhase.Type

const total = (maybeCategory: Option.Option<Category>) => Option.match(maybeCategory, {
  onNone: () => 0,
  onSome: c => Array.reduce(c.items, 0, (sum, i) => sum + i.bytes)
})

function request(id: number, categories: readonly Category[], selected: readonly string[]): RemovalRequest {
  const chosen = Array.filter(categories, c => selected.includes(c.kind))
  return {
    id,
    items: chosen.flatMap(c => c.items.filter(i => i.repo === undefined).map(i => ({ path: i.path, forever: c.kind === "trash", bytes: i.bytes }))),
    worktrees: chosen.flatMap(c => c.items.flatMap(i => i.repo === undefined ? [] : [{ repo: i.repo, path: i.path, bytes: i.bytes }]))
  }
}

const BodyProps = Schema.Struct({
  visible: Schema.Boolean, generation: Schema.Number, phase: CleanupPhase, selected: Schema.Array(Schema.String),
  expanded: Schema.Array(Schema.String), notice: Schema.String
})

const BodyMessage = UiSchema.TaggedEnum({
  Scanned: { scan: Scan },
  Acted: { action: Schema.String, kind: Schema.Option(Schema.String) },
  Removed: { outcome: RemovalOutcome }
})

const BodyEvents = UiSchema.TaggedEnum({
  Found: { bytes: Schema.Number },
  Acted: { action: Schema.String, kind: Schema.Option(Schema.String) },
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
      return scan.done ? next.emit(BodyEvents.Found({ bytes: Array.reduce(scan.categories, 0, (sum, c) => sum + total(Option.some(c))) })) : next
    },
    Acted: ($, { action, kind }) => $.emit(BodyEvents.Acted({ action, kind })),
    Removed: ($, { outcome }) => $.emit(BodyEvents.Removed({ outcome }))
  },
  view: (h, model) => {
    const p = h.props
    const byKind = new Map(model.categories.map(c => [c.kind, c]))
    const found = Array.reduce(model.categories, 0, (sum, c) => sum + total(Option.some(c)))
    const chosenBytes = pipe(
      model.categories,
      Array.filter(c => p.selected.includes(c.kind)),
      Array.reduce(0, (sum, c) => sum + total(Option.some(c)))
    )
    const now = Date.now() / 1000
    const [foundValue, foundUnit] = CleanupPhase.is("Idle")(p.phase) ? ["–", ""] : split(bytes(found))
    const chosenNotes = pipe(
      specs,
      Array.filter(s => p.selected.includes(s.kind) && total(Option.fromNullishOr(byKind.get(s.kind))) > 0),
      Array.map(s => s.note)
    )
    const phaseName = CleanupPhase.match(p.phase, {
      Idle: () => "idle",
      Scanning: () => "scanning",
      Found: () => "found",
      Cleaning: () => "cleaning"
    })
    const confirming = CleanupPhase.match(p.phase, {
      Idle: () => false,
      Scanning: () => false,
      Found: f => f.confirming,
      Cleaning: () => false
    })
    const maybeCleanId = CleanupPhase.match(p.phase, {
      Idle: () => Option.none<number>(),
      Scanning: () => Option.none(),
      Found: () => Option.none(),
      Cleaning: c => Option.some(c.cleanId)
    })
    const subtitle = CleanupPhase.match(p.phase, {
      Idle: () => "Cleanup hasn't looked yet",
      Scanning: () => model.doing || "Looking…",
      Cleaning: () => "Cleaning…",
      Found: f => Option.match(f.scannedAt, {
        onNone: () => "",
        onSome: at => `Looked ${ago(at, now).toLowerCase()}`
      })
    })
    return h.stack.children(
      CleanupScanner<typeof BodyMessage.Type>({ generation: p.generation }, scan => BodyMessage.Scanned({ scan: decodeScan(scan) })),
      Remover<typeof BodyMessage.Type>(
        { request: Option.getOrNull(Option.map(maybeCleanId, id => request(id, model.categories, p.selected))) },
        outcome => BodyMessage.Removed({ outcome: decodeOutcome(outcome) })
      ),
      Cleanup<typeof BodyMessage.Type>({
        title: "Cleanup", subtitle, phase: phaseName, found: foundValue, foundUnit,
        chosen: CleanupPhase.is("Idle")(p.phase) ? "Look to see what you can remove" : `${bytes(chosenBytes)} chosen`,
        cleanTitle: chosenBytes > 0 ? `Clean ${bytes(chosenBytes)}` : "Clean",
        canClean: CleanupPhase.is("Found")(p.phase) && chosenBytes > 0,
        legend: specs.flatMap(s => {
          const size = total(Option.fromNullishOr(byKind.get(s.kind)))
          return size > 0 ? [{ label: s.title, value: bytes(size), color: s.color, fraction: size / Math.max(1, found) }] : []
        }),
        rows: specs.map(s => {
          const maybeCategory = Option.fromNullishOr(byKind.get(s.kind))
          const size = total(maybeCategory)
          const empty = Option.match(maybeCategory, { onNone: () => true, onSome: c => Array.isReadonlyArrayEmpty(c.items) })
          return {
            kind: s.kind, title: s.title, desc: s.desc, note: s.note, icon: s.icon, color: s.color,
            size: Option.match(maybeCategory, {
              onNone: () => "–",
              onSome: c => Array.isReadonlyArrayEmpty(c.items) ? "Nothing" : bytes(size)
            }),
            files: Option.match(maybeCategory, {
              onNone: () => "–",
              onSome: c => Array.match(c.items, {
                onEmpty: () => "–",
                onNonEmpty: items => Array.reduce(items, 0, (sum, i) => sum + i.files).toLocaleString("en-US")
              })
            }),
            modified: Option.match(maybeCategory, {
              onNone: () => "–",
              onSome: c => Array.match(c.items, {
                onEmpty: () => "–",
                onNonEmpty: items => ago(Math.max(...items.map(i => i.modified)), now)
              })
            }),
            selected: p.selected.includes(s.kind), expanded: p.expanded.includes(s.kind), empty,
            items: Option.match(maybeCategory, {
              onNone: () => [],
              onSome: c => p.expanded.includes(s.kind) ? c.items.slice(0, 12).map(i => ({ name: i.name, size: bytes(i.bytes) })) : []
            })
          }
        }),
        ...(p.visible && confirming && chosenBytes > 0 ? {
          confirm: { title: `Clean ${bytes(chosenBytes)}?`, message: chosenNotes.join(" "), action: "Clean", destructive: true }
        } : {}),
        notice: p.notice
      }, e => BodyMessage.Acted({ action: e.action, kind: Option.fromNullishOr(e.kind) }))
    )
  }
})

const Message = UiSchema.TaggedEnum({
  Acted: { action: Schema.String, kind: Schema.Option(Schema.String) },
  Found: { bytes: Schema.Number },
  StampedScanTime: { scannedAt: Schema.Number },
  Removed: { outcome: RemovalOutcome }
})
type Message = typeof Message.Type

class StampScanTime extends Command.Service<StampScanTime>()("nanokeep/StampScanTime", { success: Message }) {}

const stampLayer = StampScanTime.toLayer(() =>
  Clock.currentTimeMillis.pipe(Effect.map(millis => Message.StampedScanTime({ scannedAt: millis / 1000 })))
)

const Events = UiSchema.TaggedEnum({ Found: { bytes: Schema.Number } })

const toggle = (list: readonly string[], kind: string) => list.includes(kind) ? Array.filter(list, k => k !== kind) : [...list, kind]

export const CleanupPage = component({
  name: "CleanupPage",
  props: Schema.Struct({ visible: Schema.Boolean }),
  model: Schema.Struct({
    generation: Schema.Number, phase: CleanupPhase, selected: Schema.Array(Schema.String),
    expanded: Schema.Array(Schema.String), cleans: Schema.Number, notice: Schema.String
  }),
  message: Message,
  events: Events
}).make({
  init: () => ({
    generation: 0, phase: CleanupPhase.Idle(), selected: specs.filter(s => s.selected).map(s => s.kind),
    expanded: [], cleans: 0, notice: ""
  }),
  update: {
    Acted: ($, { action, kind: maybeKind }) => Match.value(action).pipe(
      Match.when("scan", () =>
        CleanupPhase.is("Scanning")($.model.phase) || CleanupPhase.is("Cleaning")($.model.phase)
          ? $.model
          : $.evolve({ phase: CleanupPhase.Scanning(), generation: $.model.generation + 1, notice: "" })
      ),
      Match.when("toggle", () => Option.match(maybeKind, {
        onNone: () => $.model,
        onSome: kind => $.evolve({ selected: toggle($.model.selected, kind) })
      })),
      Match.when("expand", () => Option.match(maybeKind, {
        onNone: () => $.model,
        onSome: kind => $.evolve({ expanded: toggle($.model.expanded, kind) })
      })),
      Match.when("clean", () => CleanupPhase.is("Found")($.model.phase)
        ? $.evolve({ phase: CleanupPhase.Found({ scannedAt: $.model.phase.scannedAt, confirming: true }) })
        : $.model),
      Match.when("cancel", () => CleanupPhase.is("Found")($.model.phase)
        ? $.evolve({ phase: CleanupPhase.Found({ scannedAt: $.model.phase.scannedAt, confirming: false }) })
        : $.model),
      Match.when("confirm", () => {
        if (!CleanupPhase.is("Found")($.model.phase) || !$.model.phase.confirming) return $.model
        const id = $.model.cleans + 1
        return $.evolve({ phase: CleanupPhase.Cleaning({ cleanId: id, scannedAt: $.model.phase.scannedAt }), cleans: id, notice: "" })
      }),
      Match.orElse(() => $.model)
    ),
    Found: ($, { bytes }) => $.evolve({ phase: CleanupPhase.Found({ scannedAt: Option.none(), confirming: false }) })
      .run(StampScanTime.make())
      .emit(Events.Found({ bytes })),
    StampedScanTime: ($, { scannedAt }) => CleanupPhase.is("Found")($.model.phase)
      ? $.evolve({ phase: CleanupPhase.Found({ scannedAt: Option.some(scannedAt), confirming: $.model.phase.confirming }) })
      : $.model,
    Removed: ($, { outcome }) => {
      if (!CleanupPhase.is("Cleaning")($.model.phase) || $.model.phase.cleanId !== outcome.id) return $.model
      const parts = Array.filter([
        outcome.moved > 0 ? `moved ${bytes(outcome.moved)} to the Trash` : "",
        outcome.deleted > 0 ? `deleted ${bytes(outcome.deleted)}` : "",
        outcome.failed > 0 ? `${outcome.failed} could not go` : ""
      ], s => s !== "")
      const notice = Array.match(parts, {
        onEmpty: () => "Nothing changed.",
        onNonEmpty: nonEmpty => `Cleanup ${nonEmpty.join(", ")}.`
      })
      return $.evolve({ phase: CleanupPhase.Scanning(), generation: $.model.generation + 1, notice })
    }
  },
  view: (h, model) => CleanupBody(h, {
    props: {
      visible: h.props.visible, generation: model.generation, phase: model.phase,
      selected: model.selected, expanded: model.expanded, notice: model.notice
    },
    onEmit: {
      Found: ({ bytes }) => Message.Found({ bytes }),
      Acted: ({ action, kind }) => Message.Acted({ action, kind }),
      Removed: ({ outcome }) => Message.Removed({ outcome })
    }
  })
}).pipe(Component.provide(stampLayer))
