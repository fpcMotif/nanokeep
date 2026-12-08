import * as Component from "effect/ui/Component"
import * as UiSchema from "effect/ui/UiSchema"
import * as Array from "effect/Array"
import * as Option from "effect/Option"
import * as Schema from "effect/Schema"
import { RemovalOutcome, RemovalRequest } from "./contract"

export const App = Schema.Struct({
  path: Schema.String, name: Schema.String, version: Schema.String, kind: Schema.String, appStore: Schema.Boolean,
  lastOpened: Schema.optional(Schema.Number), size: Schema.optional(Schema.Number)
})
export type App = typeof App.Type

export const AppScan = Schema.Struct({ generation: Schema.Number, measured: Schema.Boolean, apps: Schema.Array(App) })

export const AppSort = Schema.Literals(["name", "version", "size", "kind", "lastOpened", "source"])
export type AppSort = typeof AppSort.Type

export const source = (a: App) => a.appStore ? "App Store" : "Other"

const byName = (a: App, b: App) => a.name.localeCompare(b.name, undefined, { sensitivity: "base" })

const comparators: globalThis.Record<AppSort, (a: App, b: App) => number> = {
  name: byName,
  version: (a, b) => a.version.localeCompare(b.version, undefined, { numeric: true }) || byName(a, b),
  size: (a, b) => (b.size ?? 0) - (a.size ?? 0) || byName(a, b),
  kind: (a, b) => a.kind.localeCompare(b.kind) || byName(a, b),
  lastOpened: (a, b) => (b.lastOpened ?? 0) - (a.lastOpened ?? 0) || byName(a, b),
  source: (a, b) => source(a).localeCompare(source(b)) || byName(a, b)
}

export function shownApps(apps: readonly App[], f: { query: string; sort: AppSort; reversed: boolean }): App[] {
  const query = f.query.trim().toLowerCase()
  const order = comparators[f.sort]
  return Array.filter(apps, a => query === "" || a.name.toLowerCase().includes(query))
    .sort((a, b) => f.reversed ? order(b, a) : order(a, b))
}

const ListProps = Schema.Struct({
  generation: Schema.Number, query: Schema.String, sort: AppSort, reversed: Schema.Boolean, selected: Schema.Option(Schema.String)
})

export const AppListMessage = UiSchema.TaggedEnum({
  Scanned: { scan: AppScan },
  ClickedSort: { key: Schema.String },
  ClickedRow: { path: Schema.String }
})

const AppListEvents = UiSchema.TaggedEnum({
  Counted: { count: Schema.Number },
  Sorted: { sort: AppSort },
  Selected: { path: Schema.String, name: Schema.String, bytes: Schema.Number }
})

export const AppListLogic = Component.define({
  name: "AppList",
  props: ListProps,
  model: Schema.Struct({ apps: Schema.Array(App), measured: Schema.Boolean }),
  message: AppListMessage,
  events: AppListEvents
}).logic({
  init: () => ({ apps: [], measured: false }),
  update: {
    Scanned: ($, { scan }) => scan.generation !== $.props.generation
      ? $.model
      : $.set({ apps: scan.apps, measured: scan.measured }).emit(AppListEvents.Counted({ count: scan.apps.length })),
    ClickedSort: ($, { key }) => Schema.is(AppSort)(key) ? $.emit(AppListEvents.Sorted({ sort: key })) : $.model,
    ClickedRow: ($, { path }) => Option.match(Array.findFirst($.model.apps, a => a.path === path), {
      onNone: () => $.model,
      onSome: hit => $.emit(AppListEvents.Selected({ path: hit.path, name: hit.name, bytes: hit.size ?? 0 }))
    })
  }
})

const Selected = Schema.Struct({ path: Schema.String, name: Schema.String, bytes: Schema.Number })

export const AppsMessage = UiSchema.TaggedEnum({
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
export type AppsMessage = typeof AppsMessage.Type

const AppsEvents = UiSchema.TaggedEnum({ Counted: { count: Schema.Number } })

export const AppsPageLogic = Component.define({
  name: "AppsPage",
  props: Schema.Struct({ visible: Schema.Boolean }),
  model: Schema.Struct({
    generation: Schema.Number, query: Schema.String, sort: AppSort, reversed: Schema.Boolean,
    selected: Schema.Option(Selected), count: Schema.Number, confirm: Schema.Boolean,
    removal: Schema.Option(RemovalRequest), removals: Schema.Number, notice: Schema.String
  }),
  message: AppsMessage,
  events: AppsEvents
}).logic({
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
    Counted: ($, { count }) => $.evolve({ count }).emit(AppsEvents.Counted({ count })),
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
  }
})
