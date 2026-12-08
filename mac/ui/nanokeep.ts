import "effect-swiftui/runtime"
import { component, start } from "effect-swiftui"
import * as Match from "effect/Match"
import * as Option from "effect/Option"
import * as Schema from "effect/Schema"
import { Machine, Process, Range, Show, bytes, processRows, rangeSeconds, sidebar, uptime } from "nanokeep-shared/model"
import { NanokeepLogic, NanokeepMessage as Message } from "nanokeep-shared/nanokeep"
import { dashboard } from "nanokeep-shared/pages"
import { ProcessListLogic, ProcessListMessage, ProcessesMessage, ProcessesPageLogic } from "nanokeep-shared/processes"
import { AppsPage } from "./apps"
import { CleanupPage } from "./cleanup"
import * as Native from "./natives"
import { type Column, DataTable, Dashboard, MachineSampler, PageSlot, PageToolbar, ProcessSampler, Shell } from "./natives"

const decodeMachine = Schema.decodeUnknownSync(Machine)

const decodeProcesses = Schema.decodeUnknownSync(Schema.Array(Process))

const processColumns: Column[] = [
  { key: "name", title: "Name", numeric: false },
  { key: "cpu", title: "% CPU", width: 70, numeric: true },
  { key: "memory", title: "Memory", width: 90, numeric: true },
  { key: "threads", title: "Threads", width: 70, numeric: true },
  { key: "disk", title: "Disk", width: 90, numeric: true },
  { key: "cpuTime", title: "CPU Time", width: 90, numeric: true },
  { key: "pid", title: "PID", width: 70, numeric: true },
  { key: "user", title: "User", width: 110, numeric: false }
]

const ProcessList = component(ProcessListLogic).make({
  view: (h, model) => {
    const rows = processRows(model.processes, h.props, model.expanded)
    const shown = rows.reduce((n, r) => n + (r.kind === "group" ? r.count : r.member ? 0 : 1), 0)
    const groups = rows.filter(r => r.kind === "group").length
    const cpu = model.processes.reduce((n, p) => n + p.cpu, 0)
    const memory = model.processes.reduce((n, p) => n + p.memory, 0)
    return h.stack.children(
      ProcessSampler<typeof ProcessListMessage.Type>({ live: h.props.live, interval: 2 },
        sample => ProcessListMessage.Sampled({ processes: decodeProcesses(sample) })),
      DataTable<typeof ProcessListMessage.Type>({
        columns: processColumns, sort: h.props.sort, reversed: h.props.reversed,
        selected: Option.getOrNull(Option.map(h.props.selected, pid => `p:${pid}`)),
        rows: rows.map(r => ({
          id: r.id, cells: [r.name, r.cpu, r.memory, r.threads, r.disk, r.cpuTime, String(r.pid), r.user],
          ...(r.heavy ? { tone: "memory" } : {}),
          ...(r.kind === "group"
            ? { level: 0, expanded: r.expanded, badge: String(r.count) }
            : { level: r.member ? 1 : 0 })
        })),
        footer: `${shown} of ${model.processes.length} processes in ${groups} groups · CPU ${cpu.toFixed(1)}% · Memory ${bytes(memory)}`
      }, e => {
        if (e.action === "sort" && e.key) return ProcessListMessage.ClickedSort({ key: e.key })
        if (e.action === "select") return ProcessListMessage.ClickedRow({ id: e.key ?? "" })
        return undefined
      })
    )
  }
})

const ProcessesPage = component(ProcessesPageLogic).make({
  view: (h, model) => {
    const canQuit = Option.isSome(model.selected) && Option.isNone(model.quit)
    const maybeConfirm = h.props.visible
      ? Option.all([model.confirm, model.selected]).pipe(
        Option.map(([{ force }, selected]) => ({
          title: force ? `Force quit ${selected.name}?` : `Quit ${selected.name}?`,
          message: force ? "Unsaved changes in this process will be lost." : "The process can ask to save first.",
          action: force ? "Force Quit" : "Quit",
          destructive: true
        }))
      )
      : Option.none()
    return h.stack.children(
      Native.Quitter<ProcessesMessage>({ request: Option.getOrNull(model.quit) }, outcome => ProcessesMessage.QuitFinished({ outcome: Native.decodeOutcome(outcome) })),
      PageToolbar<ProcessesMessage>({
        title: "Processes", subtitle: `${h.props.total} in all`, query: model.query,
        segments: { value: model.show, options: [
          { value: "all", title: "All" }, { value: "apps", title: "Apps" },
          { value: "mine", title: "Mine" }, { value: "system", title: "System" }
        ] },
        buttons: [
          { id: "quit", title: "Quit", destructive: false, enabled: canQuit },
          { id: "forceQuit", title: "Force Quit", destructive: true, enabled: canQuit }
        ],
        ...(Option.isSome(maybeConfirm) ? { confirm: maybeConfirm.value } : {}),
        notice: Option.match(model.quit, { onNone: () => model.notice, onSome: q => `Quitting ${q.name}…` })
      }, e => Match.value(e.action).pipe(
        Match.when("search", () => ProcessesMessage.Searched({ query: e.value ?? "" })),
        Match.when("segment", () => Schema.is(Show)(e.value) ? ProcessesMessage.ChoseShow({ show: e.value }) : undefined),
        Match.when("button", () => e.value === "quit" || e.value === "forceQuit"
          ? ProcessesMessage.RequestedQuit({ force: e.value === "forceQuit" })
          : undefined),
        Match.when("confirm", () => ProcessesMessage.ConfirmedQuit()),
        Match.when("cancel", () => ProcessesMessage.CanceledQuit()),
        Match.orElse(() => undefined)
      )),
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

export const Nanokeep = component(NanokeepLogic).make({
  view: (h, model) => {
    const maybeMachine = model.machine
    const onDashboard = (e: { action: string; value?: string }): Message | undefined => Match.value(e.action).pipe(
      Match.when("range", () => Schema.is(Range)(e.value) ? Message.ChangedRange({ range: e.value }) : undefined),
      Match.when("live", () => Message.ChangedLive({ live: e.value === "true" })),
      Match.when("open", () => {
        if (e.value === "serial") return Message.ToggledSerial()
        return e.value ? Message.Navigated({ page: e.value }) : undefined
      }),
      Match.orElse(() => undefined)
    )
    const maybeBoard = dashboard(model.page, maybeMachine, {
      range: model.range, live: model.live, showSerial: model.showSerial, cleanBytes: model.cleanBytes
    })
    const slot = (page: string) => PageSlot<Message>({ visible: model.page === page })
    const slots = [
      slot("processes").children(
        ProcessesPage(h, {
          key: "processes",
          props: {
            live: model.live && model.page === "processes",
            visible: model.page === "processes",
            total: Option.match(maybeMachine, { onNone: () => 0, onSome: m => m.processCount })
          }
        })),
      slot("apps").children(
        AppsPage(h, { key: "apps", props: { visible: model.page === "apps" }, onEmit: { Counted: ({ count }) => Message.CountedApps({ count }) } })),
      slot("cleanup").children(
        CleanupPage(h, { key: "cleanup", props: { visible: model.page === "cleanup" }, onEmit: { Found: ({ bytes }) => Message.FoundClean({ bytes }) } }))
    ]
    return Shell<Message>(
      {
        page: model.page,
        items: sidebar(maybeMachine, { apps: model.appsCount, cleanup: model.cleanBytes }),
        machine: Option.match(maybeMachine, { onNone: () => "Mac", onSome: m => m.machine }),
        footer: Option.match(maybeMachine, { onNone: () => "", onSome: m => `${uptime(m.uptime)} · ${m.processCount} processes` })
      },
      e => Message.Navigated({ page: e.page })
    ).children(
      MachineSampler<Message>(
        { live: model.live, interval: 2, range: rangeSeconds[model.range], showSerial: model.showSerial },
        machine => Message.Sampled({ machine: decodeMachine(machine) })
      ),
      ...slots,
      ...Option.match(maybeBoard, { onNone: () => [], onSome: board => [Dashboard<Message>(board, onDashboard)] })
    )
  }
})

start(Nanokeep, {})
