// traits-ignore-file read-time-and-randomness-through-effect: AppList.view formats relative lastOpened age synchronously from Swift AppScanner snapshots.
import { component } from "effect-swiftui"
import * as Array from "effect/Array"
import * as Match from "effect/Match"
import * as Option from "effect/Option"
import * as Schema from "effect/Schema"
import { AppListLogic, AppListMessage, AppScan, AppsMessage as Message, AppsPageLogic, shownApps, source } from "nanokeep-shared/apps"
import { RemovalOutcome } from "nanokeep-shared/contract"
import { ago, bytes } from "nanokeep-shared/model"
import { AppScanner, type Column, DataTable, PageToolbar, Remover } from "./natives"

const decodeScan = Schema.decodeUnknownSync(AppScan)

const decodeOutcome = Schema.decodeUnknownSync(RemovalOutcome)

const columns: Column[] = [
  { key: "name", title: "Name", numeric: false },
  { key: "version", title: "Version", width: 110, numeric: false },
  { key: "size", title: "Size", width: 90, numeric: true },
  { key: "kind", title: "Kind", width: 110, numeric: false },
  { key: "lastOpened", title: "Last Opened", width: 110, numeric: true },
  { key: "source", title: "Source", width: 90, numeric: false }
]

const AppList = component(AppListLogic).make({
  view: (h, model) => {
    const p = h.props
    const now = Date.now() / 1000
    const shown = shownApps(model.apps, p)
    const total = Array.reduce(model.apps, 0, (sum, a) => sum + (a.size ?? 0))
    return h.stack.children(
      AppScanner<typeof AppListMessage.Type>({ generation: p.generation }, scan => AppListMessage.Scanned({ scan: decodeScan(scan) })),
      DataTable<typeof AppListMessage.Type>({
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
        if (e.action === "sort" && e.key) return AppListMessage.ClickedSort({ key: e.key })
        if (e.action === "select" && e.key) return AppListMessage.ClickedRow({ path: e.key })
        return undefined
      })
    )
  }
})

export const AppsPage = component(AppsPageLogic).make({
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
