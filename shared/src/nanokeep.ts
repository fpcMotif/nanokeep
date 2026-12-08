import * as Component from "effect/ui/Component"
import * as UiSchema from "effect/ui/UiSchema"
import * as Option from "effect/Option"
import * as Schema from "effect/Schema"
import { Machine, Range } from "./model"

const pages = ["overview", "processes", "cpu", "memory", "gpu", "disk", "network", "energy", "apps", "cleanup", "about"]

export const NanokeepMessage = UiSchema.TaggedEnum({
  Navigated: { page: Schema.String },
  Sampled: { machine: Machine },
  ChangedLive: { live: Schema.Boolean },
  ChangedRange: { range: Range },
  ToggledSerial: {},
  CountedApps: { count: Schema.Number },
  FoundClean: { bytes: Schema.Number }
})
export type NanokeepMessage = typeof NanokeepMessage.Type

export const NanokeepLogic = Component.define({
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
  message: NanokeepMessage
}).logic({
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
  }
})
