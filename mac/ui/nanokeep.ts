import "effect-swiftui/runtime"
import * as UiSchema from "@effect/ui/UiSchema"
import { component, start } from "effect-swiftui"
import * as Schema from "effect/Schema"
import { AppsPage } from "./apps"
import { CleanupPage } from "./cleanup"
import { Machine, Process, Range, Show, Sort, processRows, rangeSeconds, sidebar, uptime } from "./model"
import * as Native from "./natives"
import { type Column, DataTable, Dashboard, MachineSampler, PageSlot, PageToolbar,ProcessSampler, Shell } from "./natives"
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
  selected: Schema.NullOr(Schema.Number), live: Schema.Boolean
})

const ProcessListMessage = UiSchema.TaggedEnum({
  Sampled: { processes: Schema.Array(Process) },
  ClickedSort: { key: Schema.String },
  ClickedRow: { pid: Schema.NullOr(Schema.Number) }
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
      const gone = $.props.selected !== null && !processes.some(p => p.pid === $.props.selected)
      const next = $.set({ processes })
      return gone ? next.emit(ProcessListEvents.Deselected()) : next
    },
    ClickedSort: ($, { key }) => Schema.is(Sort)(key) ? $.emit(ProcessListEvents.Sorted({ sort: key })) : $.model,
    ClickedRow: ($, { pid }) => {
      const hit = pid === null ? undefined : $.model.processes.find(p => p.pid === pid)
      return $.emit(hit ? ProcessListEvents.Selected({ pid: hit.pid, name: hit.name }) : ProcessListEvents.Deselected())
    }
  },
  view: (h, model) => {
    const rows = processRows(model.processes, h.props)
    return h.stack.children(
      ProcessSampler<typeof ProcessListMessage.Type>({ live: h.props.live, interval: 2 },
        sample => ProcessListMessage.Sampled({ processes: decodeProcesses(sample) })),
      DataTable<typeof ProcessListMessage.Type>({
        columns: processColumns, sort: h.props.sort, reversed: h.props.reversed,
        selected: h.props.selected === null ? null : String(h.props.selected),
        rows: rows.map(r => ({
          id: String(r.pid), cells: [r.name, r.cpu, r.memory, r.threads, r.cpuTime, String(r.pid), r.user],
          ...(r.heavy ? { tone: "memory" } : {})
        })),
        footer: `${rows.length} of ${model.processes.length} processes`
      }, e => e.action === "sort" && e.key ? ProcessListMessage.ClickedSort({ key: e.key })
        : e.action === "select" ? ProcessListMessage.ClickedRow({ pid: e.key ? Number(e.key) : null }) : undefined)
    )
  }
})

const ProcessesMessage = UiSchema.TaggedEnum({
  Search: { query: Schema.String },
  ChooseShow: { show: Show },
  SortBy: { sort: Sort },
  Select: { pid: Schema.Number, name: Schema.String },
  Deselect: {},
  AskQuit: { force: Schema.Boolean },
  ConfirmQuit: {},
  CancelQuit: {},
  QuitFinished: { outcome: Native.QuitOutcome }
})
type ProcessesMessage = typeof ProcessesMessage.Type

const ProcessesPage = component({
  name: "ProcessesPage",
  props: Schema.Struct({ live: Schema.Boolean, visible: Schema.Boolean, total: Schema.Number }),
  model: Schema.Struct({
    query: Schema.String, show: Show, sort: Sort, reversed: Schema.Boolean,
    selected: Schema.NullOr(Schema.Struct({ pid: Schema.Number, name: Schema.String })),
    confirm: Schema.NullOr(Schema.Struct({ force: Schema.Boolean })),
    quit: Schema.NullOr(Native.QuitRequest), quits: Schema.Number, notice: Schema.String
  }),
  message: ProcessesMessage
}).make({
  init: () => ({ query: "", show: "mine", sort: "memory", reversed: false, selected: null, confirm: null, quit: null, quits: 0, notice: "" }),
  update: {
    Search: ({ model }, { query }) => ({ ...model, query }),
    ChooseShow: ({ model }, { show }) => ({ ...model, show }),
    SortBy: ({ model }, { sort }) => sort === model.sort ? { ...model, reversed: !model.reversed } : { ...model, sort, reversed: false },
    Select: ({ model }, { pid, name }) => ({ ...model, selected: { pid, name }, confirm: null }),
    Deselect: ({ model }) => ({ ...model, selected: null, confirm: null }),
    AskQuit: ({ model }, { force }) => model.selected && model.quit === null ? { ...model, confirm: { force } } : model,
    CancelQuit: ({ model }) => ({ ...model, confirm: null }),
    ConfirmQuit: ({ model }) => {
      if (!model.selected || !model.confirm || model.quit !== null) return { ...model, confirm: null }
      const id = model.quits + 1
      return { ...model, confirm: null, quits: id, notice: "", quit: { id, ...model.selected, force: model.confirm.force } }
    },
    QuitFinished: ({ model }, { outcome }) => model.quit?.id !== outcome.id ? model : { ...model, quit: null, notice: outcome.message }
  },
  view: (h, model) => {
    const canQuit = model.selected !== null && model.quit === null
    const force = model.confirm?.force === true
    return h.stack.children(
      Native.Quitter<ProcessesMessage>({ request: model.quit }, outcome => ProcessesMessage.QuitFinished({ outcome: Native.decodeOutcome(outcome) })),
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
        ...(h.props.visible && model.confirm && model.selected ? {
          confirm: {
            title: force ? `Force quit ${model.selected.name}?` : `Quit ${model.selected.name}?`,
            message: force ? "Unsaved changes in this process will be lost." : "The process can ask to save first.",
            action: force ? "Force Quit" : "Quit", destructive: true
          }
        } : {}),
        notice: model.quit ? `Quitting ${model.quit.name}…` : model.notice
      }, e => {
        switch (e.action) {
          case "search": return ProcessesMessage.Search({ query: e.value ?? "" })
          case "segment": return Schema.is(Show)(e.value) ? ProcessesMessage.ChooseShow({ show: e.value }) : undefined
          case "button": return e.value === "quit" || e.value === "forceQuit" ? ProcessesMessage.AskQuit({ force: e.value === "forceQuit" }) : undefined
          case "confirm": return ProcessesMessage.ConfirmQuit()
          case "cancel": return ProcessesMessage.CancelQuit()
        }
      }),
      ProcessList(h, {
        props: {
          query: model.query, show: model.show, sort: model.sort, reversed: model.reversed,
          selected: model.selected?.pid ?? null, live: h.props.live
        },
        onEmit: {
          Sorted: ({ sort }) => ProcessesMessage.SortBy({ sort }),
          Selected: ({ pid, name }) => ProcessesMessage.Select({ pid, name }),
          Deselected: () => ProcessesMessage.Deselect()
        }
      })
    )
  }
})

const pages = ["overview", "processes", "cpu", "memory", "gpu", "disk", "network", "energy", "apps", "cleanup", "about"]

const Message = UiSchema.TaggedEnum({
  Navigate: { page: Schema.String },
  Sampled: { machine: Machine },
  SetLive: { live: Schema.Boolean },
  SetRange: { range: Range },
  ToggleSerial: {},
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
    machine: Schema.NullOr(Machine),
    appsCount: Schema.NullOr(Schema.Number),
    cleanBytes: Schema.NullOr(Schema.Number)
  }),
  message: Message
}).make({
  init: () => ({ page: "overview", live: true, range: "1m", showSerial: false, machine: null, appsCount: null, cleanBytes: null }),
  update: {
    Navigate: ({ model }, { page }) => pages.includes(page) ? { ...model, page } : model,
    SetLive: ({ model }, { live }) => ({ ...model, live }),
    SetRange: ({ model }, { range }) => ({ ...model, range }),
    ToggleSerial: ({ model }) => ({ ...model, showSerial: !model.showSerial }),
    Sampled: ({ model }, { machine }) => ({ ...model, machine }),
    CountedApps: ({ model }, { count }) => ({ ...model, appsCount: count }),
    FoundClean: ({ model }, { bytes }) => ({ ...model, cleanBytes: bytes })
  },
  view: (h, model) => {
    const m = model.machine
    const onDashboard = (e: { action: string; value?: string }): Message | undefined => {
      switch (e.action) {
        case "range": return Schema.is(Range)(e.value) ? Message.SetRange({ range: e.value }) : undefined
        case "live": return Message.SetLive({ live: e.value === "true" })
        case "open": return e.value === "serial" ? Message.ToggleSerial() : e.value ? Message.Navigate({ page: e.value }) : undefined
      }
    }
    const board = dashboard(model.page, m, {
      range: model.range, live: model.live, showSerial: model.showSerial, cleanBytes: model.cleanBytes, now: Date.now() / 1000
    })
    const slot = (page: string) => PageSlot<Message>({ visible: model.page === page })
    const slots = [
      slot("processes").children(
        ProcessesPage(h, {
          key: "processes",
          props: { live: model.live && model.page === "processes", visible: model.page === "processes", total: m?.processCount ?? 0 }
        })),
      slot("apps").children(
        AppsPage(h, { key: "apps", props: { visible: model.page === "apps" }, onEmit: { Counted: ({ count }) => Message.CountedApps({ count }) } })),
      slot("cleanup").children(
        CleanupPage(h, { key: "cleanup", props: { visible: model.page === "cleanup" }, onEmit: { Found: ({ bytes }) => Message.FoundClean({ bytes }) } }))
    ]
    return Shell<Message>(
      {
        page: model.page,
        items: sidebar(m, { apps: model.appsCount, cleanup: model.cleanBytes }),
        machine: m?.machine ?? "Mac",
        footer: m ? `${uptime(m.uptime)} · ${m.processCount} processes` : ""
      },
      e => Message.Navigate({ page: e.page })
    ).children(
      MachineSampler<Message>(
        { live: model.live, interval: 2, range: rangeSeconds[model.range], showSerial: model.showSerial },
        machine => Message.Sampled({ machine: decodeMachine(machine) })
      ),
      ...slots,
      ...(board ? [Dashboard<Message>(board, onDashboard)] : [])
    )
  }
})

start(Nanokeep, {})
