// traits-ignore-file read-time-and-randomness-through-effect: AppList.view formats relative lastOpened age synchronously from Swift AppScanner snapshots.
import * as UiSchema from "@effect/ui/UiSchema"
import { component } from "effect-swiftui"
import * as Array from "effect/Array"
import * as Match from "effect/Match"
import * as Option from "effect/Option"
import * as Schema from "effect/Schema"
import { ago, bytes } from "./model"
import { AppScanner, type Column, DataTable, PageToolbar, RemovalOutcome, RemovalRequest, Remover } from "./natives"

const App = Schema.Struct({
  path: Schema.String, name: Schema.String, version: Schema.String, kind: Schema.String, appStore: Schema.Boolean,
  lastOpened: Schema.optional(Schema.Number), size: Schema.optional(Schema.Number)
})
type App = typeof App.Type

const AppScan = Schema.Struct({ generation: Schema.Number, measured: Schema.Boolean, apps: Schema.Array(App) })

const decodeScan = Schema.decodeUnknownSync(AppScan)

const decodeOutcome = Schema.decodeUnknownSync(RemovalOutcome)

const AppSort = Schema.Literals(["name", "version", "size", "kind", "lastOpened", "source"])
type AppSort = typeof AppSort.Type

const columns: Column[] = [
  { key: "name", title: "Name", numeric: false },
  { key: "version", title: "Version", width: 110, numeric: false },
  { key: "size", title: "Size", width: 90, numeric: true },
  { key: "kind", title: "Kind", width: 110, numeric: false },
  { key: "lastOpened", title: "Last Opened", width: 110, numeric: true },
  { key: "source", title: "Source", width: 90, numeric: false }
]

const source = (a: App) => a.appStore ? "App Store" : "Other"

const byName = (a: App, b: App) => a.name.localeCompare(b.name, undefined, { sensitivity: "base" })

const comparators: globalThis.Record<AppSort, (a: App, b: App) => number> = {
  name: byName,
  version: (a, b) => a.version.localeCompare(b.version, undefined, { numeric: true }) || byName(a, b),
  size: (a, b) => (b.size ?? 0) - (a.size ?? 0) || byName(a, b),
  kind: (a, b) => a.kind.localeCompare(b.kind) || byName(a, b),
  lastOpened: (a, b) => (b.lastOpened ?? 0) - (a.lastOpened ?? 0) || byName(a, b),
  source: (a, b) => source(a).localeCompare(source(b)) || byName(a, b)
}

const ListProps = Schema.Struct({
  generation: Schema.Number, query: Schema.String, sort: AppSort, reversed: Schema.Boolean, selected: Schema.Option(Schema.String)
})

const ListMessage = UiSchema.TaggedEnum({
  Scanned: { scan: AppScan },
  ClickedSort: { key: Schema.String },
  ClickedRow: { path: Schema.String }
})

const ListEvents = UiSchema.TaggedEnum({
  Counted: { count: Schema.Number },
  Sorted: { sort: AppSort },
  Selected: { path: Schema.String, name: Schema.String, bytes: Schema.Number }
})

const AppList = component({
  name: "AppList",
  props: ListProps,
  model: Schema.Struct({ apps: Schema.Array(App), measured: Schema.Boolean }),
  message: ListMessage,
  events: ListEvents
}).make({
  init: () => ({ apps: [], measured: false }),
  update: {
    Scanned: ($, { scan }) => scan.generation !== $.props.generation
      ? $.model
      : $.set({ apps: scan.apps, measured: scan.measured }).emit(ListEvents.Counted({ count: scan.apps.length })),
    ClickedSort: ($, { key }) => Schema.is(AppSort)(key) ? $.emit(ListEvents.Sorted({ sort: key })) : $.model,
    ClickedRow: ($, { path }) => Option.match(Array.findFirst($.model.apps, a => a.path === path), {
      onNone: () => $.model,
      onSome: hit => $.emit(ListEvents.Selected({ path: hit.path, name: hit.name, bytes: hit.size ?? 0 }))
    })
  },
  view: (h, model) => {
    const p = h.props
    const query = p.query.trim().toLowerCase()
    const order = comparators[p.sort]
    const now = Date.now() / 1000
    const shown = Array.filter(model.apps, a => query === "" || a.name.toLowerCase().includes(query))
      .sort((a, b) => p.reversed ? order(b, a) : order(a, b))
    const total = Array.reduce(model.apps, 0, (sum, a) => sum + (a.size ?? 0))
    return h.stack.children(
      AppScanner<typeof ListMessage.Type>({ generation: p.generation }, scan => ListMessage.Scanned({ scan: decodeScan(scan) })),
      DataTable<typeof ListMessage.Type>({
        columns, sort: p.sort, reversed: p.reversed, selected: Option.getOrNull(p.selected),
        rows: shown.map(a => ({
          id: a.path,
          cells: [a.name, a.version || "–", a.size === undefined ? "…" : bytes(a.size), a.kind,
            a.lastOpened === undefined ? "Never" : ago(a.lastOpened, now), source(a)],
          ...(a.size !== undefined && a.size >= 1e9 ? { tone: "size" } : {})
        })),
        footer: Array.isReadonlyArrayEmpty(model.apps)
          ? "Reading apps…"
          : `${shown.length} of ${model.apps.length} apps · ${model.measured ? bytes(total) : "measuring…"}`
      }, e => {
        if (e.action === "sort" && e.key) return ListMessage.ClickedSort({ key: e.key })
        if (e.action === "select" && e.key) return ListMessage.ClickedRow({ path: e.key })
        return undefined
      })
    )
  }
})

const Selected = Schema.Struct({ path: Schema.String, name: Schema.String, bytes: Schema.Number })

const Message = UiSchema.TaggedEnum({
  Searched: { query: Schema.String },
  SortedBy: { sort: AppSort },
  SelectedApp: { selected: Selected },
  Counted: { count: Schema.Number },
  RequestedReload: {},
  RequestedRemove: {},
  ConfirmedRemove: {},
  CanceledRemove: {},
  Removed: { outcome: RemovalOutcome }
})
type Message = typeof Message.Type

const Events = UiSchema.TaggedEnum({ Counted: { count: Schema.Number } })

export const AppsPage = component({
  name: "AppsPage",
  props: Schema.Struct({ visible: Schema.Boolean }),
  model: Schema.Struct({
    generation: Schema.Number, query: Schema.String, sort: AppSort, reversed: Schema.Boolean,
    selected: Schema.Option(Selected), count: Schema.Number, confirm: Schema.Boolean,
    removal: Schema.Option(RemovalRequest), removals: Schema.Number, notice: Schema.String
  }),
  message: Message,
  events: Events
}).make({
  init: () => ({
    generation: 1, query: "", sort: "name", reversed: false, selected: Option.none(), count: 0,
    confirm: false, removal: Option.none(), removals: 0, notice: ""
  }),
  update: {
    Searched: ($, { query }) => $.evolve({ query }),
    SortedBy: ($, { sort }) => sort === $.model.sort
      ? $.evolve({ reversed: !$.model.reversed })
      : $.evolve({ sort, reversed: false }),
    SelectedApp: ($, { selected }) => $.evolve({ selected: Option.some(selected), confirm: false }),
    Counted: ($, { count }) => $.evolve({ count }).emit(Events.Counted({ count })),
    RequestedReload: $ => $.evolve({ generation: $.model.generation + 1, selected: Option.none(), notice: "" }),
    RequestedRemove: $ => Option.isSome($.model.selected) && Option.isNone($.model.removal) ? $.evolve({ confirm: true }) : $.model,
    CanceledRemove: $ => $.evolve({ confirm: false }),
    ConfirmedRemove: $ => {
      if (!$.model.confirm || Option.isSome($.model.removal)) return $.evolve({ confirm: false })
      return Option.match($.model.selected, {
        onNone: () => $.evolve({ confirm: false }),
        onSome: selected => {
          const id = $.model.removals + 1
          return $.evolve({
            confirm: false,
            removals: id,
            notice: "",
            removal: Option.some({
              id,
              items: [{ path: selected.path, forever: false, bytes: selected.bytes }],
              worktrees: []
            })
          })
        }
      })
    },
    Removed: ($, { outcome }) => {
      if (!Option.exists($.model.removal, r => r.id === outcome.id)) return $.model
      const name = Option.match($.model.selected, { onNone: () => "the app", onSome: app => app.name })
      return $.evolve({
        removal: Option.none(),
        selected: Option.none(),
        generation: $.model.generation + 1,
        notice: outcome.failed > 0 ? `Could not move ${name} to the Trash.` : `Moved ${name} to the Trash. You can put it back from there.`
      })
    }
  },
  view: (h, model) => {
    const appName = Option.match(model.selected, { onNone: () => "the app", onSome: app => app.name })
    const maybeConfirm = h.props.visible && model.confirm
      ? Option.map(model.selected, app => ({
        title: `Move ${app.name} to the Trash?`,
        message: `${bytes(app.bytes)} goes to the Trash. You can put it back from there.`,
        action: "Move to Trash",
        destructive: true
      }))
      : Option.none()
    return h.stack.children(
      Remover<Message>({ request: Option.getOrNull(model.removal) }, outcome => Message.Removed({ outcome: decodeOutcome(outcome) })),
      PageToolbar<Message>({
        title: "Apps", subtitle: model.count > 0 ? `${model.count} in Applications` : "Reading Applications…",
        query: model.query,
        buttons: [
          { id: "reload", title: "Reload", icon: "arrow.clockwise", destructive: false, enabled: Option.isNone(model.removal) },
          { id: "remove", title: "Move to Trash", icon: "trash", destructive: true, enabled: Option.isSome(model.selected) && Option.isNone(model.removal) }
        ],
        ...(Option.isSome(maybeConfirm) ? { confirm: maybeConfirm.value } : {}),
        notice: Option.match(model.removal, { onNone: () => model.notice, onSome: () => `Moving ${appName} to the Trash…` })
      }, e => Match.value(e.action).pipe(
        Match.when("search", () => Message.Searched({ query: e.value ?? "" })),
        Match.when("button", () => {
          if (e.value === "reload") return Message.RequestedReload()
          if (e.value === "remove") return Message.RequestedRemove()
          return undefined
        }),
        Match.when("confirm", () => Message.ConfirmedRemove()),
        Match.when("cancel", () => Message.CanceledRemove()),
        Match.orElse(() => undefined)
      )),
      AppList(h, {
        props: {
          generation: model.generation, query: model.query, sort: model.sort, reversed: model.reversed,
          selected: Option.map(model.selected, s => s.path)
        },
        onEmit: {
          Counted: ({ count }) => Message.Counted({ count }),
          Sorted: ({ sort }) => Message.SortedBy({ sort }),
          Selected: ({ path, name, bytes: size }) => Message.SelectedApp({ selected: { path, name, bytes: size } })
        }
      })
    )
  }
})
