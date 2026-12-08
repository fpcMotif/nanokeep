import { describe, expect, test } from "bun:test"
import * as Option from "effect/Option"
import * as Story from "effect/ui/testing/Story"
import { type Process, processRows } from "../src/model"
import { ProcessListEvents, ProcessListLogic, ProcessListMessage, ProcessesMessage, ProcessesPageLogic } from "../src/processes"

const process = (pid: number, over: Partial<Process> = {}): Process => ({
  pid, name: `p${pid}`, user: "me", mine: true, app: false, cpu: 0, memory: 0, threads: 1, cpuTime: 0, disk: 0, bundle: "", ...over
})

describe("ProcessesPage", () => {
  const props = { live: true, visible: true, total: 0 }

  test("asks before quitting and sends one quit request after confirm", () => {
    const s = Story.start(ProcessesPageLogic, props)
      .send(ProcessesMessage.SelectedProcess({ pid: 42, name: "Safari" }))
      .send(ProcessesMessage.RequestedQuit({ force: true }))
    expect(Option.isNone(s.model.quit)).toBe(true)
    s.send(ProcessesMessage.ConfirmedQuit())
    expect(s.model.quit).toEqual(Option.some({ id: 1, pid: 42, name: "Safari", force: true }))
    expect(Option.isNone(s.model.confirm)).toBe(true)
  })

  test("ignores a quit request with nothing selected", () => {
    const s = Story.start(ProcessesPageLogic, props)
      .send(ProcessesMessage.RequestedQuit({ force: false }))
      .send(ProcessesMessage.ConfirmedQuit())
    expect(Option.isNone(s.model.quit)).toBe(true)
  })

  test("finishes only the quit whose id the outcome names", () => {
    const s = Story.start(ProcessesPageLogic, props)
      .send(ProcessesMessage.SelectedProcess({ pid: 42, name: "Safari" }))
      .send(ProcessesMessage.RequestedQuit({ force: false }))
      .send(ProcessesMessage.ConfirmedQuit())
      .send(ProcessesMessage.QuitFinished({ outcome: { id: 9, ok: true, message: "stale" } }))
    expect(Option.isSome(s.model.quit)).toBe(true)
    s.send(ProcessesMessage.QuitFinished({ outcome: { id: 1, ok: true, message: "Safari quit." } }))
    expect(Option.isNone(s.model.quit)).toBe(true)
    expect(s.model.notice).toBe("Safari quit.")
  })
})

describe("ProcessList", () => {
  const props = { query: "", show: "all" as const, sort: "memory" as const, reversed: false, selected: Option.some(7), live: true }

  test("deselects when the selected process exits", () => {
    Story.start(ProcessListLogic, props)
      .send(ProcessListMessage.Sampled({ processes: [process(8)] }))
      .emitted(ProcessListEvents.Deselected())
  })

  test("keeps the selection while the process runs", () => {
    const s = Story.start(ProcessListLogic, props).send(ProcessListMessage.Sampled({ processes: [process(7)] }))
    expect(s.model.processes.map(p => p.pid)).toEqual([7])
  })

  const chrome = [process(7, { name: "Chrome", bundle: "Chrome" }), process(9, { name: "Chrome Helper", bundle: "Chrome" })]

  test("opens a group on its row and closes it on a second click", () => {
    const s = Story.start(ProcessListLogic, props)
      .send(ProcessListMessage.Sampled({ processes: chrome }))
      .send(ProcessListMessage.ClickedRow({ id: "g:Chrome" }))
    expect(s.model.expanded).toEqual(["Chrome"])
    s.send(ProcessListMessage.ClickedRow({ id: "g:Chrome" }))
    expect(s.model.expanded).toEqual([])
  })

  test("selects a member process by its row", () => {
    Story.start(ProcessListLogic, props)
      .send(ProcessListMessage.Sampled({ processes: chrome }))
      .send(ProcessListMessage.ClickedRow({ id: "p:9" }))
      .emitted(ProcessListEvents.Selected({ pid: 9, name: "Chrome Helper" }))
  })

  test("deselects on a row it cannot name", () => {
    Story.start(ProcessListLogic, props)
      .send(ProcessListMessage.Sampled({ processes: chrome }))
      .send(ProcessListMessage.ClickedRow({ id: "" }))
      .emitted(ProcessListEvents.Deselected())
  })
})

describe("processRows", () => {
  const processes = [
    process(1, { name: "kernel_task", mine: false, memory: 2e9 }),
    process(2, { name: "Safari", app: true, memory: 5e8 }),
    process(3, { name: "zsh", memory: 1e8 })
  ]
  const none: readonly string[] = []

  test("shows my processes by memory, largest first", () => {
    const rows = processRows(processes, { query: "", show: "mine", sort: "memory", reversed: false }, none)
    expect(rows.map(r => r.name)).toEqual(["Safari", "zsh"])
  })

  test("finds a process by its exact pid", () => {
    const rows = processRows(processes, { query: "3", show: "all", sort: "name", reversed: false }, none)
    expect(rows.map(r => r.pid)).toEqual([3])
  })

  test("marks a process over 1 GB as heavy", () => {
    const rows = processRows(processes, { query: "", show: "system", sort: "pid", reversed: false }, none)
    expect(rows.map(r => [r.name, r.heavy])).toEqual([["kernel_task", true]])
  })

  const chrome = [
    process(10, { name: "Google Chrome", bundle: "Google Chrome", memory: 4e8, disk: 1000 }),
    process(11, { name: "Google Chrome Helper", bundle: "Google Chrome", memory: 7e8, disk: 500 }),
    process(12, { name: "zsh", memory: 1e9 })
  ]

  test("folds the processes of one app into a group row with their sums", () => {
    const rows = processRows(chrome, { query: "", show: "all", sort: "memory", reversed: false }, none)
    expect(rows.map(r => [r.id, r.name, r.memory, r.disk])).toEqual([
      ["g:Google Chrome", "Google Chrome", "1.1 GB", "1.5 KB/s"],
      ["p:12", "zsh", "1.0 GB", "0"]
    ])
    expect(rows[0]).toMatchObject({ kind: "group", count: 2, expanded: false })
  })

  test("lists the members of an open group under it, sorted the same way", () => {
    const rows = processRows(chrome, { query: "", show: "all", sort: "memory", reversed: false }, ["Google Chrome"])
    expect(rows.map(r => r.id)).toEqual(["g:Google Chrome", "p:11", "p:10", "p:12"])
    expect(rows.slice(1, 3).every(r => r.kind === "process" && r.member)).toBe(true)
  })

  test("finds a member through its app name", () => {
    const rows = processRows(chrome, { query: "google", show: "all", sort: "memory", reversed: false }, none)
    expect(rows.map(r => r.id)).toEqual(["g:Google Chrome"])
  })

  test("sorts by disk rate", () => {
    const rows = processRows(chrome, { query: "", show: "all", sort: "disk", reversed: false }, none)
    expect(rows.map(r => r.id)).toEqual(["g:Google Chrome", "p:12"])
  })
})
