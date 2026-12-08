import * as Command from "effect/ui/Command"
import * as Component from "effect/ui/Component"
import * as UiSchema from "effect/ui/UiSchema"
import * as Array from "effect/Array"
import * as Clock from "effect/Clock"
import * as Effect from "effect/Effect"
import * as Match from "effect/Match"
import * as Option from "effect/Option"
import * as Schema from "effect/Schema"
import { RemovalOutcome, type RemovalRequest } from "./contract"
import { bytes } from "./model"

export const specs = [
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

export const Scan = Schema.Struct({ generation: Schema.Number, done: Schema.Boolean, doing: Schema.String, categories: Schema.Array(Category) })

export const CleanupPhase = UiSchema.TaggedEnum({
  Idle: {},
  Scanning: {},
  Found: { scannedAt: Schema.Option(Schema.Number), confirming: Schema.Boolean },
  Cleaning: { cleanId: Schema.Number, scannedAt: Schema.Option(Schema.Number) }
})

export const total = (maybeCategory: Option.Option<Category>) => Option.match(maybeCategory, {
  onNone: () => 0,
  onSome: c => Array.reduce(c.items, 0, (sum, i) => sum + i.bytes)
})

export function request(id: number, categories: readonly Category[], selected: readonly string[]): RemovalRequest {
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

export const CleanupBodyMessage = UiSchema.TaggedEnum({
  Scanned: { scan: Scan },
  Acted: { action: Schema.String, kind: Schema.Option(Schema.String) },
  Removed: { outcome: RemovalOutcome }
})

const BodyEvents = UiSchema.TaggedEnum({
  Found: { bytes: Schema.Number },
  Acted: { action: Schema.String, kind: Schema.Option(Schema.String) },
  Removed: { outcome: RemovalOutcome }
})

export const CleanupBodyLogic = Component.define({
  name: "CleanupBody",
  props: BodyProps,
  model: Schema.Struct({ categories: Schema.Array(Category), doing: Schema.String }),
  message: CleanupBodyMessage,
  events: BodyEvents
}).logic({
  init: () => ({ categories: [], doing: "" }),
  update: {
    Scanned: ($, { scan }) => {
      if (scan.generation !== $.props.generation) return $.model
      const next = $.set({ categories: scan.categories, doing: scan.doing })
      return scan.done ? next.emit(BodyEvents.Found({ bytes: Array.reduce(scan.categories, 0, (sum, c) => sum + total(Option.some(c))) })) : next
    },
    Acted: ($, { action, kind }) => $.emit(BodyEvents.Acted({ action, kind })),
    Removed: ($, { outcome }) => $.emit(BodyEvents.Removed({ outcome }))
  }
})

export const CleanupMessage = UiSchema.TaggedEnum({
  Acted: { action: Schema.String, kind: Schema.Option(Schema.String) },
  Found: { bytes: Schema.Number },
  StampedScanTime: { scannedAt: Schema.Number },
  Removed: { outcome: RemovalOutcome }
})

export class StampScanTime extends Command.Service<StampScanTime>()("nanokeep/StampScanTime", { success: CleanupMessage }) {}

export const stampLayer = StampScanTime.toLayer(() =>
  Clock.currentTimeMillis.pipe(Effect.map(millis => CleanupMessage.StampedScanTime({ scannedAt: millis / 1000 })))
)

export const CleanupEvents = UiSchema.TaggedEnum({ Found: { bytes: Schema.Number } })

const toggle = (list: readonly string[], kind: string) => list.includes(kind) ? Array.filter(list, k => k !== kind) : [...list, kind]

export const CleanupPageLogic = Component.define({
  name: "CleanupPage",
  props: Schema.Struct({ visible: Schema.Boolean }),
  model: Schema.Struct({
    generation: Schema.Number, phase: CleanupPhase, selected: Schema.Array(Schema.String),
    expanded: Schema.Array(Schema.String), cleans: Schema.Number, notice: Schema.String
  }),
  message: CleanupMessage,
  events: CleanupEvents
}).logic({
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
      .emit(CleanupEvents.Found({ bytes })),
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
  }
})
