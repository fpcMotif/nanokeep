import * as Effect from "effect/Effect"
import * as Option from "effect/Option"
import * as Schema from "effect/Schema"
import * as Stream from "effect/Stream"
import * as Subscription from "effect/ui/Subscription"
import * as UiSchema from "effect/ui/UiSchema"
import { Html } from "effect/ui/html"
import { bytes, processRows, Show, type Sort } from "nanokeep-shared/model"
import { ProcessListLogic, ProcessListMessage, ProcessesMessage, ProcessesPageLogic } from "nanokeep-shared/processes"
import { quit } from "./quit"
import { makeProcessReader, processCount } from "./sampler"

const interval = "2 seconds"

const columns: ReadonlyArray<{ key: typeof Sort.Type; title: string; width: string }> = [
  { key: "name", title: "Name", width: "flex-1" },
  { key: "cpu", title: "% CPU", width: "w-18" },
  { key: "memory", title: "Memory", width: "w-22" },
  { key: "threads", title: "Threads", width: "w-18" },
  { key: "disk", title: "Disk", width: "w-22" },
  { key: "cpuTime", title: "CPU Time", width: "w-22" },
  { key: "pid", title: "PID", width: "w-18" },
  { key: "user", title: "User", width: "w-28" }
]

const shows: ReadonlyArray<{ value: typeof Show.Type; title: string }> = [
  { value: "all", title: "All" }, { value: "apps", title: "Apps" }, { value: "mine", title: "Mine" }, { value: "system", title: "System" }
]

const regularApps = (): ReadonlySet<number> => {
  const workspace: { sharedWorkspace?: { runningApplications: { count: number; objectAtIndex(i: number): { activationPolicy: number; processIdentifier: number } } } } | undefined =
    Reflect.get(globalThis, "NSWorkspace")
  const running = workspace?.sharedWorkspace?.runningApplications
  const pids = new Set<number>()
  for (let i = 0; i < (running?.count ?? 0); i++) {
    const app = running?.objectAtIndex(i)
    if (app?.activationPolicy === 0) pids.add(app.processIdentifier)
  }
  return pids
}

const pageSize = 40

const PageMessage = UiSchema.TaggedEnum({ Paged: { first: Schema.Number } })

const ProcessList = Html.component(ProcessListLogic, {
  model: Schema.Struct({ first: Schema.Number }),
  message: PageMessage
}).make({
  init: () => ({ first: 0 }),
  update: { Paged: ($, { first }) => $.evolve({ first }) },
  subscriptions: $ => [
    $.props.live && Subscription.make("processes", [interval], ([every]) => {
      const read = makeProcessReader()
      return Stream.tick(every).pipe(Stream.map(() => ProcessListMessage.Sampled({ processes: read(regularApps()) })))
    })
  ],
  view: (h, model) => {
    const rows = processRows(model.processes, h.props, model.expanded)
    const shown = rows.reduce((n, r) => n + (r.kind === "group" ? r.count : r.member ? 0 : 1), 0)
    const groups = rows.filter(r => r.kind === "group").length
    const cpu = model.processes.reduce((n, p) => n + p.cpu, 0)
    const memory = model.processes.reduce((n, p) => n + p.memory, 0)
    const selected = Option.map(h.props.selected, pid => `p:${pid}`)
    const lastPage = Math.max(0, Math.ceil(rows.length / pageSize) - 1)
    const first = Math.min(model.first, lastPage * pageSize)
    const last = Math.min(rows.length, first + pageSize)
    const pager = (label: string, target: number, enabled: boolean) => h.button
      .attr("type", "button")
      .attr("aria-label", `${label} page`)
      .class(`px-3 py-1 rounded-lg border border-border text-xs ${enabled ? "text-foreground" : "text-muted-foreground"}`)
      .on("click", () => enabled ? PageMessage.Paged({ first: target }) : undefined)
      .children(label)
    return h.div.class("flex flex-col w-full").children(
      h.div.class("flex flex-row w-full px-3 py-1 bg-secondary").children(
        ...columns.map(c => h.button
          .attr("type", "button")
          .attr("aria-label", `Sort by ${c.title}`)
          .class(`${c.width} text-left text-xs font-semibold text-secondary-foreground`)
          .on("click", () =>ProcessListMessage.ClickedSort({ key: c.key }))
          .children(h.props.sort === c.key ? `${c.title} ${h.props.reversed ? "▲" : "▼"}` : c.title))
      ),
      ...rows.slice(first, last).map(r => {
        const cells = [r.name, r.cpu, r.memory, r.threads, r.disk, r.cpuTime, String(r.pid), r.user]
        const lead = r.kind === "group" ? `${r.expanded ? "▾" : "▸"} ${r.name} (${r.count})` : r.member ? `    ${r.name}` : r.name
        const chosen = Option.contains(selected, r.id)
        return h.button
          .attr("type", "button")
          .attr("data-row", r.id)
          .class(`flex flex-row w-full px-3 py-1 text-left ${chosen ? "bg-primary text-primary-foreground" : ""}`)
          .on("click", () =>ProcessListMessage.ClickedRow({ id: r.id }))
          .children(...columns.map((c, i) => h.span
            .class(`${c.width} text-xs ${r.heavy && c.key === "memory" ? "text-brand font-semibold" : ""}`)
            .children(i === 0 ? lead : cells[i] ?? "")))
      }),
      h.div.class("flex flex-row items-center justify-between gap-3 px-3 py-2").children(
        h.span.class("text-xs text-muted-foreground").children(
          `${shown} of ${model.processes.length} processes in ${groups} groups · CPU ${cpu.toFixed(1)}% · Memory ${bytes(memory)}`
        ),
        h.div.class("flex flex-row items-center gap-2").children(
          h.span.class("text-xs text-muted-foreground").children(rows.length === 0 ? "No rows" : `Rows ${first + 1}–${last} of ${rows.length}`),
          pager("Previous", Math.max(0, first - pageSize), first > 0),
          pager("Next", first + pageSize, last < rows.length)
        )
      )
    )
  }
})

const ProcessesPage = Html.component(ProcessesPageLogic).make({
  subscriptions: $ => [
    Option.match($.model.quit, {
      onNone: () => null,
      onSome: request => Subscription.make("quit", [request.id, request.pid, request.name, request.force], ([id, pid, name, force]) =>
        Stream.fromEffect(Effect.sync(() => ProcessesMessage.QuitFinished({ outcome: quit({ id, pid, name, force }) }))))
    })
  ],
  view: (h, model) => {
    const canQuit = Option.isSome(model.selected) && Option.isNone(model.quit)
    const confirm = Option.all([model.confirm, model.selected])
    const notice = Option.match(model.quit, { onNone: () => model.notice, onSome: q => `Quitting ${q.name}…` })
    const button = (label: string, enabled: boolean, message: ProcessesMessage, name = label) => h.button
      .attr("type", "button")
      .attr("aria-label", name)
      .attr("data-active", String(enabled))
      .class(`px-3 py-1 rounded-lg border border-border text-sm ${enabled ? "text-foreground" : "text-muted-foreground"}`)
      .on("click", () =>enabled ? message : undefined)
      .children(label)
    return h.main.class("flex flex-col w-full bg-background text-foreground").children(
      h.div.class("flex flex-row items-center justify-between gap-3 px-3 py-3").children(
        h.div.class("flex flex-col flex-1").children(
          h.h1.class("text-lg font-bold").children("Processes"),
          h.span.class("text-xs text-muted-foreground").children(`${h.props.total} in all`)
        ),
        h.input
          .attr("placeholder", "Search")
          .attr("aria-label", "Search processes")
          .class("w-56 px-2 py-1 rounded-lg border border-border text-sm")
          .value(model.query)
          .on("input", ({ value }) => ProcessesMessage.Searched({ query: value })),
        h.div.class("flex flex-row gap-1").children(
          ...shows.map(s => h.button
            .attr("type", "button")
            .attr("data-active", String(model.show === s.value))
            .class("ep-filter-btn px-3 py-1 rounded-lg text-sm")
            .on("click", () =>ProcessesMessage.ChoseShow({ show: s.value }))
            .children(s.title))
        ),
        h.div.class("flex flex-row gap-2").children(
          button("Quit", canQuit, ProcessesMessage.RequestedQuit({ force: false })),
          button("Force Quit", canQuit, ProcessesMessage.RequestedQuit({ force: true }))
        )
      ),
      ...Option.match(h.props.visible ? confirm : Option.none(), {
        onNone: () => [],
        onSome: ([{ force }, selected]) => [
          h.div.class("flex flex-row items-center justify-between gap-3 mx-3 px-3 py-2 rounded-lg bg-card border border-border").children(
            h.div.class("flex flex-col flex-1").children(
              h.span.class("text-sm font-semibold").children(force ? `Force quit ${selected.name}?` : `Quit ${selected.name}?`),
              h.span.class("text-xs text-muted-foreground").children(
                force ? "Unsaved changes in this process will be lost." : "The process can ask to save first.")
            ),
            h.div.class("flex flex-row gap-2").children(
              button("Cancel", true, ProcessesMessage.CanceledQuit(), "Cancel quit"),
              button(force ? "Force Quit" : "Quit", true, ProcessesMessage.ConfirmedQuit(), "Confirm quit")
            )
          )
        ]
      }),
      ...(notice === "" ? [] : [h.span.class("px-3 py-1 text-xs text-muted-foreground").children(notice)]),
      ProcessList(h, {
        props: {
          query: model.query, show: model.show, sort: model.sort, reversed: model.reversed,
          selected: Option.map(model.selected, s => s.pid), live: h.props.live
        },
        onEmit: {
          Sorted: ({ sort }) => ProcessesMessage.SortedBy({ sort }),
          Selected: ({ pid, name }) => ProcessesMessage.SelectedProcess({ pid, name }),
          Deselected: () => ProcessesMessage.DeselectedProcess()
        }
      })
    )
  }
})

const WindowMessage = UiSchema.TaggedEnum({ Counted: { total: Schema.Number } })

export const Nanokeep = Html.component({
  name: "NanokeepAppKit",
  model: Schema.Struct({ total: Schema.Number }),
  message: WindowMessage
}).make({
  init: () => ({ total: 0 }),
  update: { Counted: ($, { total }) => $.evolve({ total }) },
  subscriptions: () => [
    Subscription.make("count", [interval], ([every]) =>
      Stream.tick(every).pipe(Stream.map(() => WindowMessage.Counted({ total: processCount() }))))
  ],
  view: (h, model) => ProcessesPage(h, { props: { live: true, visible: true, total: model.total } })
})
