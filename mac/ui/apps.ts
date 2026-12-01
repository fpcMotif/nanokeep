import * as UiSchema from "@effect/ui/UiSchema"
import { component } from "effect-swiftui"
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

function compare(sort: AppSort): (a: App, b: App) => number {
  const byName = (a: App, b: App) => a.name.localeCompare(b.name, undefined, { sensitivity: "base" })
  switch (sort) {
    case "name": return byName
    case "version": return (a, b) => a.version.localeCompare(b.version, undefined, { numeric: true }) || byName(a, b)
    case "size": return (a, b) => (b.size ?? 0) - (a.size ?? 0) || byName(a, b)
    case "kind": return (a, b) => a.kind.localeCompare(b.kind) || byName(a, b)
    case "lastOpened": return (a, b) => (b.lastOpened ?? 0) - (a.lastOpened ?? 0) || byName(a, b)
    case "source": return (a, b) => source(a).localeCompare(source(b)) || byName(a, b)
  }
}

const ListProps = Schema.Struct({
  generation: Schema.Number, query: Schema.String, sort: AppSort, reversed: Schema.Boolean, selected: Schema.NullOr(Schema.String)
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
    ClickedRow: ($, { path }) => {
      const hit = $.model.apps.find(a => a.path === path)
      return hit ? $.emit(ListEvents.Selected({ path: hit.path, name: hit.name, bytes: hit.size ?? 0 })) : $.model
    }
  },
  view: (h, model) => {
    const p = h.props
    const query = p.query.trim().toLowerCase()
    const order = compare(p.sort)
    const now = Date.now() / 1000
    const shown = model.apps
      .filter(a => query === "" || a.name.toLowerCase().includes(query))
      .sort((a, b) => p.reversed ? order(b, a) : order(a, b))
    const total = model.apps.reduce((sum, a) => sum + (a.size ?? 0), 0)
    return h.stack.children(
      AppScanner<typeof ListMessage.Type>({ generation: p.generation }, scan => ListMessage.Scanned({ scan: decodeScan(scan) })),
      DataTable<typeof ListMessage.Type>({
        columns, sort: p.sort, reversed: p.reversed, selected: p.selected,
        rows: shown.map(a => ({
          id: a.path,
          cells: [a.name, a.version || "–", a.size === undefined ? "…" : bytes(a.size), a.kind,
            a.lastOpened === undefined ? "Never" : ago(a.lastOpened, now), source(a)],
          ...(a.size !== undefined && a.size >= 1e9 ? { tone: "size" } : {})
        })),
        footer: model.apps.length === 0 ? "Reading apps…"
          : `${shown.length} of ${model.apps.length} apps · ${model.measured ? bytes(total) : "measuring…"}`
      }, e => e.action === "sort" && e.key ? ListMessage.ClickedSort({ key: e.key })
        : e.action === "select" && e.key ? ListMessage.ClickedRow({ path: e.key }) : undefined)
    )
  }
})

const Selected = Schema.Struct({ path: Schema.String, name: Schema.String, bytes: Schema.Number })

const Message = UiSchema.TaggedEnum({
  Search: { query: Schema.String },
  SortBy: { sort: AppSort },
  Select: { selected: Selected },
  Counted: { count: Schema.Number },
  Reload: {},
  AskRemove: {},
  ConfirmRemove: {},
  CancelRemove: {},
  Removed: { outcome: RemovalOutcome }
})
type Message = typeof Message.Type
const Events = UiSchema.TaggedEnum({ Counted: { count: Schema.Number } })

export const AppsPage = component({
  name: "AppsPage",
  props: Schema.Struct({ visible: Schema.Boolean }),
  model: Schema.Struct({
    generation: Schema.Number, query: Schema.String, sort: AppSort, reversed: Schema.Boolean,
    selected: Schema.NullOr(Selected), count: Schema.Number, confirm: Schema.Boolean,
    removal: Schema.NullOr(RemovalRequest), removals: Schema.Number, notice: Schema.String
  }),
  message: Message,
  events: Events
}).make({
  init: () => ({
    generation: 1, query: "", sort: "name", reversed: false, selected: null, count: 0,
    confirm: false, removal: null, removals: 0, notice: ""
  }),
  update: {
    Search: ({ model }, { query }) => ({ ...model, query }),
    SortBy: ({ model }, { sort }) => sort === model.sort ? { ...model, reversed: !model.reversed } : { ...model, sort, reversed: false },
    Select: ({ model }, { selected }) => ({ ...model, selected, confirm: false }),
    Counted: ($, { count }) => $.set({ ...$.model, count }).emit(Events.Counted({ count })),
    Reload: ({ model }) => ({ ...model, generation: model.generation + 1, selected: null, notice: "" }),
    AskRemove: ({ model }) => model.selected && model.removal === null ? { ...model, confirm: true } : model,
    CancelRemove: ({ model }) => ({ ...model, confirm: false }),
    ConfirmRemove: ({ model }) => {
      if (!model.selected || !model.confirm || model.removal !== null) return { ...model, confirm: false }
      const id = model.removals + 1
      return {
        ...model, confirm: false, removals: id, notice: "",
        removal: { id, items: [{ path: model.selected.path, forever: false, bytes: model.selected.bytes }], worktrees: [] }
      }
    },
    Removed: ({ model }, { outcome }) => {
      if (model.removal?.id !== outcome.id) return model
      const name = model.selected?.name ?? "the app"
      return {
        ...model, removal: null, selected: null, generation: model.generation + 1,
        notice: outcome.failed > 0 ? `Could not move ${name} to the Trash.` : `Moved ${name} to the Trash. You can put it back from there.`
      }
    }
  },
  view: (h, model) => h.stack.children(
    Remover<Message>({ request: model.removal }, outcome => Message.Removed({ outcome: decodeOutcome(outcome) })),
    PageToolbar<Message>({
      title: "Apps", subtitle: model.count > 0 ? `${model.count} in Applications` : "Reading Applications…",
      query: model.query,
      buttons: [
        { id: "reload", title: "Reload", icon: "arrow.clockwise", destructive: false, enabled: model.removal === null },
        { id: "remove", title: "Move to Trash", icon: "trash", destructive: true, enabled: model.selected !== null && model.removal === null }
      ],
      ...(h.props.visible && model.confirm && model.selected ? {
        confirm: {
          title: `Move ${model.selected.name} to the Trash?`,
          message: `${bytes(model.selected.bytes)} goes to the Trash. You can put it back from there.`,
          action: "Move to Trash", destructive: true
        }
      } : {}),
      notice: model.removal ? `Moving ${model.selected?.name ?? "the app"} to the Trash…` : model.notice
    }, e => {
      switch (e.action) {
        case "search": return Message.Search({ query: e.value ?? "" })
        case "button": return e.value === "reload" ? Message.Reload() : e.value === "remove" ? Message.AskRemove() : undefined
        case "confirm": return Message.ConfirmRemove()
        case "cancel": return Message.CancelRemove()
      }
    }),
    AppList(h, {
      props: {
        generation: model.generation, query: model.query, sort: model.sort, reversed: model.reversed,
        selected: model.selected?.path ?? null
      },
      onEmit: {
        Counted: ({ count }) => Message.Counted({ count }),
        Sorted: ({ sort }) => Message.SortBy({ sort }),
        Selected: ({ path, name, bytes }) => Message.Select({ selected: { path, name, bytes } })
      }
    })
  )
})
