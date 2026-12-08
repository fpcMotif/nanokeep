// traits-ignore-file read-time-and-randomness-through-effect: CleanupBody.view formats relative age labels synchronously; update reads time via Clock.
import * as Component from "effect/ui/Component"
import { component } from "effect-swiftui"
import * as Array from "effect/Array"
import { pipe } from "effect/Function"
import * as Option from "effect/Option"
import * as Schema from "effect/Schema"
import {
  CleanupBodyLogic, CleanupBodyMessage, CleanupMessage as Message, CleanupPageLogic, CleanupPhase, Scan, request, specs, stampLayer, total
} from "nanokeep-shared/cleanup"
import { RemovalOutcome } from "nanokeep-shared/contract"
import { ago, bytes, split } from "nanokeep-shared/model"
import { Cleanup, CleanupScanner, Remover } from "./natives"

const decodeScan = Schema.decodeUnknownSync(Scan)

const decodeOutcome = Schema.decodeUnknownSync(RemovalOutcome)

const CleanupBody = component(CleanupBodyLogic).make({
  view: (h, model) => {
    const p = h.props
    const byKind = new Map(model.categories.map(c => [c.kind, c]))
    const found = Array.reduce(model.categories, 0, (sum, c) => sum + total(Option.some(c)))
    const chosenBytes = pipe(
      model.categories,
      Array.filter(c => p.selected.includes(c.kind)),
      Array.reduce(0, (sum, c) => sum + total(Option.some(c)))
    )
    const now = Date.now() / 1000
    const [foundValue, foundUnit] = CleanupPhase.is("Idle")(p.phase) ? ["–", ""] : split(bytes(found))
    const chosenNotes = pipe(
      specs,
      Array.filter(s => p.selected.includes(s.kind) && total(Option.fromNullishOr(byKind.get(s.kind))) > 0),
      Array.map(s => s.note)
    )
    const phaseName = CleanupPhase.match(p.phase, {
      Idle: () => "idle",
      Scanning: () => "scanning",
      Found: () => "found",
      Cleaning: () => "cleaning"
    })
    const confirming = CleanupPhase.match(p.phase, {
      Idle: () => false,
      Scanning: () => false,
      Found: f => f.confirming,
      Cleaning: () => false
    })
    const maybeCleanId = CleanupPhase.match(p.phase, {
      Idle: () => Option.none<number>(),
      Scanning: () => Option.none(),
      Found: () => Option.none(),
      Cleaning: c => Option.some(c.cleanId)
    })
    const subtitle = CleanupPhase.match(p.phase, {
      Idle: () => "Cleanup hasn't looked yet",
      Scanning: () => model.doing || "Looking…",
      Cleaning: () => "Cleaning…",
      Found: f => Option.match(f.scannedAt, {
        onNone: () => "",
        onSome: at => `Looked ${ago(at, now).toLowerCase()}`
      })
    })
    return h.stack.children(
      CleanupScanner<typeof CleanupBodyMessage.Type>({ generation: p.generation }, scan => CleanupBodyMessage.Scanned({ scan: decodeScan(scan) })),
      Remover<typeof CleanupBodyMessage.Type>(
        { request: Option.getOrNull(Option.map(maybeCleanId, id => request(id, model.categories, p.selected))) },
        outcome => CleanupBodyMessage.Removed({ outcome: decodeOutcome(outcome) })
      ),
      Cleanup<typeof CleanupBodyMessage.Type>({
        title: "Cleanup", subtitle, phase: phaseName, found: foundValue, foundUnit,
        chosen: CleanupPhase.is("Idle")(p.phase) ? "Look to see what you can remove" : `${bytes(chosenBytes)} chosen`,
        cleanTitle: chosenBytes > 0 ? `Clean ${bytes(chosenBytes)}` : "Clean",
        canClean: CleanupPhase.is("Found")(p.phase) && chosenBytes > 0,
        legend: specs.flatMap(s => {
          const size = total(Option.fromNullishOr(byKind.get(s.kind)))
          return size > 0 ? [{ label: s.title, value: bytes(size), color: s.color, fraction: size / Math.max(1, found) }] : []
        }),
        rows: specs.map(s => {
          const maybeCategory = Option.fromNullishOr(byKind.get(s.kind))
          const size = total(maybeCategory)
          const empty = Option.match(maybeCategory, { onNone: () => true, onSome: c => Array.isReadonlyArrayEmpty(c.items) })
          return {
            kind: s.kind, title: s.title, desc: s.desc, note: s.note, icon: s.icon, color: s.color,
            size: Option.match(maybeCategory, {
              onNone: () => "–",
              onSome: c => Array.isReadonlyArrayEmpty(c.items) ? "Nothing" : bytes(size)
            }),
            files: Option.match(maybeCategory, {
              onNone: () => "–",
              onSome: c => Array.match(c.items, {
                onEmpty: () => "–",
                onNonEmpty: items => Array.reduce(items, 0, (sum, i) => sum + i.files).toLocaleString("en-US")
              })
            }),
            modified: Option.match(maybeCategory, {
              onNone: () => "–",
              onSome: c => Array.match(c.items, {
                onEmpty: () => "–",
                onNonEmpty: items => ago(Math.max(...items.map(i => i.modified)), now)
              })
            }),
            selected: p.selected.includes(s.kind), expanded: p.expanded.includes(s.kind), empty,
            items: Option.match(maybeCategory, {
              onNone: () => [],
              onSome: c => p.expanded.includes(s.kind) ? c.items.slice(0, 12).map(i => ({ name: i.name, size: bytes(i.bytes) })) : []
            })
          }
        }),
        ...(p.visible && confirming && chosenBytes > 0 ? {
          confirm: { title: `Clean ${bytes(chosenBytes)}?`, message: chosenNotes.join(" "), action: "Clean", destructive: true }
        } : {}),
        notice: p.notice
      }, e => CleanupBodyMessage.Acted({ action: e.action, kind: Option.fromNullishOr(e.kind) }))
    )
  }
})

export const CleanupPage = component(CleanupPageLogic).make({
  view: (h, model) => CleanupBody(h, {
    props: {
      visible: h.props.visible, generation: model.generation, phase: model.phase,
      selected: model.selected, expanded: model.expanded, notice: model.notice
    },
    onEmit: {
      Found: ({ bytes }) => Message.Found({ bytes }),
      Acted: ({ action, kind }) => Message.Acted({ action, kind }),
      Removed: ({ outcome }) => Message.Removed({ outcome })
    }
  })
}).pipe(Component.provide(stampLayer))
