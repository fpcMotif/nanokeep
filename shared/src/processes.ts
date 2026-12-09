import * as Component from "effect/ui/Component"
import * as UiSchema from "effect/ui/UiSchema"
import * as Array from "effect/Array"
import * as Option from "effect/Option"
import * as Schema from "effect/Schema"
import { QuitOutcome, QuitRequest } from "./contract"
import { Process, Show, Sort } from "./model"

export const Filters = Schema.Struct({
  query: Schema.String, show: Show, sort: Sort, reversed: Schema.Boolean,
  selected: Schema.Option(Schema.Number), live: Schema.Boolean
})

export const ProcessListMessage = UiSchema.TaggedEnum({
  Sampled: { processes: Schema.Array(Process) },
  ClickedSort: { key: Schema.String },
  ClickedRow: { id: Schema.String }
})

export const ProcessListEvents = UiSchema.TaggedEnum({
  Sorted: { sort: Sort },
  Selected: { pid: Schema.Number, name: Schema.String },
  Deselected: {}
})

export const ProcessListLogic = Component.define({
  name: "ProcessList",
  props: Filters,
  model: Schema.Struct({ processes: Schema.Array(Process), expanded: Schema.Array(Schema.String) }),
  message: ProcessListMessage,
  events: ProcessListEvents
}).logic({
  init: () => ({ processes: [], expanded: [] }),
  update: {
    Sampled: ($, { processes }) => {
      const gone = Option.exists($.props.selected, selectedPid => !processes.some(p => p.pid === selectedPid))
      const next = $.set({ ...$.model, processes })
      return gone ? next.emit(ProcessListEvents.Deselected()) : next
    },
    ClickedSort: ($, { key }) => Schema.is(Sort)(key) ? $.emit(ProcessListEvents.Sorted({ sort: key })) : $.model,
    ClickedRow: ($, { id }) => {
      if (id.startsWith("g:")) {
        const key = id.slice(2)
        const expanded = $.model.expanded.includes(key)
          ? $.model.expanded.filter(k => k !== key)
          : [...$.model.expanded, key]
        return $.evolve({ expanded })
      }
      const maybeHit = id.startsWith("p:")
        ? Array.findFirst($.model.processes, p => String(p.pid) === id.slice(2))
        : Option.none()
      return $.emit(Option.match(maybeHit, {
        onNone: () => ProcessListEvents.Deselected(),
        onSome: hit => ProcessListEvents.Selected({ pid: hit.pid, name: hit.name })
      }))
    }
  }
})

export const ProcessesMessage = UiSchema.TaggedEnum({
  Searched: { query: Schema.String },
  ChoseShow: { show: Show },
  SortedBy: { sort: Sort },
  SelectedProcess: { pid: Schema.Number, name: Schema.String },
  DeselectedProcess: {},
  RequestedQuit: { force: Schema.Boolean },
  ConfirmedQuit: {},
  CanceledQuit: {},
  QuitFinished: { outcome: QuitOutcome }
})
export type ProcessesMessage = typeof ProcessesMessage.Type

export const ProcessesPageLogic = Component.define({
  name: "ProcessesPage",
  props: Schema.Struct({ live: Schema.Boolean, visible: Schema.Boolean, total: Schema.Number }),
  model: Schema.Struct({
    query: Schema.String, show: Show, sort: Sort, reversed: Schema.Boolean,
    selected: Schema.Option(Schema.Struct({ pid: Schema.Number, name: Schema.String })),
    confirm: Schema.Option(Schema.Struct({ force: Schema.Boolean })),
    quit: Schema.Option(QuitRequest), quits: Schema.Number, notice: Schema.String
  }),
  message: ProcessesMessage
}).logic({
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
  }
})
