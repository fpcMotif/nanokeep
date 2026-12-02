import "effect-swiftui/runtime"
import * as UiSchema from "@effect/ui/UiSchema"
import { component, start } from "effect-swiftui"
import * as Array from "effect/Array"
import * as Match from "effect/Match"
import * as Option from "effect/Option"
import * as Schema from "effect/Schema"
import { AppsPage } from "./apps"
import { CleanupPage } from "./cleanup"
import { Machine, Process, Range, Show, Sort, processRows, rangeSeconds, sidebar, uptime } from "./model"
import * as Native from "./natives"
import { type Column, DataTable, Dashboard, MachineSampler, PageSlot, PageToolbar, ProcessSampler, Shell } from "./natives"
import { dashboard } from "./pages"

const decodeMachine = Schema.decodeUnknownSync(Machine)

const decodeProcesses = Schema.decodeUnknownSync(Schema.Array(Process))

const processColumns: Column[] = [
  { key: "name", title: "Name", numeric: false },
  { key: "cpu", title: "% CPU", width: 70, numeric: true },
  { key: "memory", title: "Memory", width: 90, numeric: true },
  { key: "threads", title: "Threads", width: 70, numeric: true },
  { key: "cpuTime", title: "CPU Time", width: 90, numeric: true },
  { key: "pid", title: "PID", width: 70, numeric: true },
  { key: "user", title: "User", width: 110, numeric: false }
]

const Filters = Schema.Struct({
  query: Schema.String, show: Show, sort: Sort, reversed: Schema.Boolean,
  selected: Schema.Option(Schema.Number), live: Schema.Boolean
})

const ProcessListMessage = UiSchema.TaggedEnum({
  Sampled: { processes: Schema.Array(Process) },
  ClickedSort: { key: Schema.String },
  ClickedRow: { pid: Schema.Option(Schema.Number) }
})

const ProcessListEvents = UiSchema.TaggedEnum({
  Sorted: { sort: Sort },
  Selected: { pid: Schema.Number, name: Schema.String },
  Deselected: {}
})

const ProcessList = component({
  name: "ProcessList",
  props: Filters,
  model: Schema.Struct({ processes: Schema.Array(Process) }),
  message: ProcessListMessage,
  events: ProcessListEvents
}).make({
  init: () => ({ processes: [] }),
  update: {
    Sampled: ($, { processes }) => {
      const gone = Option.exists($.props.selected, selectedPid => !processes.some(p => p.pid === selectedPid))
      const next = $.set({ processes })
      return gone ? next.emit(ProcessListEvents.Deselected()) : next
    },
    ClickedSort: ($, { key }) => Schema.is(Sort)(key) ? $.emit(ProcessListEvents.Sorted({ sort: key })) : $.model,
    ClickedRow: ($, { pid: maybePid }) => {
      const maybeHit = Option.flatMap(maybePid, pid => Array.findFirst($.model.processes, p => p.pid === pid))
      return $.emit(Option.match(maybeHit, {
        onNone: () => ProcessListEvents.Deselected(),
        onSome: hit => ProcessListEvents.Selected({ pid: hit.pid, name: hit.name })
      }))
    }
  },
  view: (h, model) => {
    const rows = processRows(model.processes, h.props)
    return h.stack.children(
      ProcessSampler<typeof ProcessListMessage.Type>({ live: h.props.live, interval: 2 },
        sample => ProcessListMessage.Sampled({ processes: decodeProcesses(sample) })),
      DataTable<typeof ProcessListMessage.Type>({
        columns: processColumns, sort: h.props.sort, reversed: h.props.reversed,
        selected: Option.getOrNull(Option.map(h.props.selected, String)),
        rows: rows.map(r => ({
          id: String(r.pid), cells: [r.name, r.cpu, r.memory, r.threads, r.cpuTime, String(r.pid), r.user],
          ...(r.heavy ? { tone: "memory" } : {})
        })),
        footer: `${rows.length} of ${model.processes.length} processes`
      }, e => {
        if (e.action === "sort" && e.key) return ProcessListMessage.ClickedSort({ key: e.key })
        if (e.action === "select") return ProcessListMessage.ClickedRow({ pid: e.key ? Option.some(Number(e.key)) : Option.none() })
        return undefined
      })
    )
  }
})

const ProcessesMessage = UiSchema.TaggedEnum({
  Searched: { query: Schema.String },
  ChoseShow: { show: Show },
  SortedBy: { sort: Sort },
  SelectedProcess: { pid: Schema.Number, name: Schema.String },
  DeselectedProcess: {},
  RequestedQuit: { force: Schema.Boolean },
  ConfirmedQuit: {},
  CanceledQuit: {},
  QuitFinished: { outcome: Native.QuitOutcome }
})
type ProcessesMessage = typeof ProcessesMessage.Type

const ProcessesPage = component({
  name: "ProcessesPage",
  props: Schema.Struct({ live: Schema.Boolean, visible: Schema.Boolean, total: Schema.Number }),
  model: Schema.Struct({
    query: Schema.String, show: Show, sort: Sort, reversed: Schema.Boolean,
    selected: Schema.Option(Schema.Struct({ pid: Schema.Number, name: Schema.String })),
    confirm: Schema.Option(Schema.Struct({ force: Schema.Boolean })),
    quit: Schema.Option(Native.QuitRequest), quits: Schema.Number, notice: Schema.String
  }),
  message: ProcessesMessage
}).make({
  init: () => ({
    query: "", show: "mine", sort: "memory", reversed: false,
    selected: Option.none(), confirm: Option.none(), quit: Option.none(), quits: 0, notice: ""
  }),
  update: {
    Searched: ($, { query }) => $.evolve({ query }),
    ChoseShow: ($, { show }) => $.evolve({ show }),
    SortedBy: ($, { sort }) => sort === $.model.sort
      ? $.evolve({ reversed: !$.model.reversed })
      : $.evolve({ sort, reversed: false }),
    SelectedProcess: ($, { pid, name }) => $.evolve({ selected: Option.some({ pid, name }), confirm: Option.none() }),
    DeselectedProcess: $ => $.evolve({ selected: Option.none(), confirm: Option.none() }),
    RequestedQuit: ($, { force }) => Option.isSome($.model.selected) && Option.isNone($.model.quit)
      ? $.evolve({ confirm: Option.some({ force }) })
      : $.model,
    CanceledQuit: $ => $.evolve({ confirm: Option.none() }),
    ConfirmedQuit: $ => {
      if (Option.isSome($.model.quit)) return $.evolve({ confirm: Option.none() })
      return Option.match(Option.all([$.model.selected, $.model.confirm]), {
        onNone: () => $.evolve({ confirm: Option.none() }),
        onSome: ([selected, confirm]) => {
          const id = $.model.quits + 1
          return $.evolve({
            confirm: Option.none(),
            quits: id,
            notice: "",
            quit: Option.some({ id, ...selected, force: confirm.force })
          })
        }
      })
    },
    QuitFinished: ($, { outcome }) => Option.exists($.model.quit, q => q.id === outcome.id)
      ? $.evolve({ quit: Option.none(), notice: outcome.message })
      : $.model
  },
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

const pages = ["overview", "processes", "cpu", "memory", "gpu", "disk", "network", "energy", "apps", "cleanup", "about"]

const Message = UiSchema.TaggedEnum({
  Navigated: { page: Schema.String },
  Sampled: { machine: Machine },
  ChangedLive: { live: Schema.Boolean },
  ChangedRange: { range: Range },
  ToggledSerial: {},
  CountedApps: { count: Schema.Number },
  FoundClean: { bytes: Schema.Number }
})
type Message = typeof Message.Type

export const Nanokeep = component({
  name: "Nanokeep",
  model: Schema.Struct({
    page: Schema.String,
    live: Schema.Boolean,
    range: Range,
    showSerial: Schema.Boolean,
    machine: Schema.Option(Machine),
    appsCount: Schema.Option(Schema.Number),
    cleanBytes: Schema.Option(Schema.Number)
  }),
  message: Message
}).make({
  init: () => ({
    page: "overview", live: true, range: "1m", showSerial: false,
    machine: Option.none(), appsCount: Option.none(), cleanBytes: Option.none()
  }),
  update: {
    Navigated: ($, { page }) => pages.includes(page) ? $.evolve({ page }) : $.model,
    ChangedLive: ($, { live }) => $.evolve({ live }),
    ChangedRange: ($, { range }) => $.evolve({ range }),
    ToggledSerial: $ => $.evolve({ showSerial: !$.model.showSerial }),
    Sampled: ($, { machine }) => $.evolve({ machine: Option.some(machine) }),
    CountedApps: ($, { count }) => $.evolve({ appsCount: Option.some(count) }),
    FoundClean: ($, { bytes }) => $.evolve({ cleanBytes: Option.some(bytes) })
  },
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
