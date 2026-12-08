import { describe, expect, test } from "bun:test"
import * as Option from "effect/Option"
import * as Story from "effect/ui/testing/Story"
import { CleanupEvents, CleanupMessage, CleanupPageLogic, CleanupPhase, StampScanTime, request } from "../src/cleanup"

const act = (action: string, kind?: string) => CleanupMessage.Acted({ action, kind: Option.fromNullishOr(kind) })

const found = () => Story.start(CleanupPageLogic, { visible: true })
  .send(act("scan"))
  .send(CleanupMessage.Found({ bytes: 10 }))
  .emitted(CleanupEvents.Found({ bytes: 10 }))
  .resolve(StampScanTime, CleanupMessage.StampedScanTime({ scannedAt: 100 }))

describe("CleanupPage", () => {
  test("a finished scan stamps the time it was found", () => {
    const s = Story.start(CleanupPageLogic, { visible: true }).send(act("scan"))
    expect(s.model.phase).toEqual(CleanupPhase.Scanning())
    expect(s.model.generation).toBe(1)
    s.send(CleanupMessage.Found({ bytes: 10 }))
      .emitted(CleanupEvents.Found({ bytes: 10 }))
      .expectExact(StampScanTime.make())
      .resolve(StampScanTime, CleanupMessage.StampedScanTime({ scannedAt: 100 }))
    expect(s.model.phase).toEqual(CleanupPhase.Found({ scannedAt: Option.some(100), confirming: false }))
  })

  test("cleans only after the user asks and then confirms", () => {
    const s = found().send(act("confirm"))
    expect(CleanupPhase.is("Cleaning")(s.model.phase)).toBe(false)
    s.send(act("clean")).send(act("confirm"))
    expect(s.model.phase).toEqual(CleanupPhase.Cleaning({ cleanId: 1, scannedAt: Option.some(100) }))
  })

  test("a clean that removed nothing says so and scans again", () => {
    const s = found().send(act("clean")).send(act("confirm"))
      .send(CleanupMessage.Removed({ outcome: { id: 1, moved: 0, deleted: 0, failed: 0 } }))
    expect(s.model.notice).toBe("Nothing changed.")
    expect(s.model.phase).toEqual(CleanupPhase.Scanning())
    expect(s.model.generation).toBe(2)
  })

  test("ignores the outcome of another clean", () => {
    const s = found().send(act("clean")).send(act("confirm"))
      .send(CleanupMessage.Removed({ outcome: { id: 7, moved: 1, deleted: 0, failed: 0 } }))
    expect(CleanupPhase.is("Cleaning")(s.model.phase)).toBe(true)
  })

  test("toggles a category in and out of the selection", () => {
    const s = Story.start(CleanupPageLogic, { visible: true }).send(act("toggle", "trash"))
    expect(s.model.selected).toContain("trash")
    s.send(act("toggle", "trash"))
    expect(s.model.selected).not.toContain("trash")
  })
})

describe("request", () => {
  const item = (path: string, repo?: string) => ({ path, name: path, bytes: 5, files: 1, modified: 0, ...(repo ? { repo } : {}) })
  const categories = [
    { kind: "trash", items: [item("/t/a")] },
    { kind: "developer", items: [item("/d/build"), item("/d/wt", "/d/repo")] },
    { kind: "logs", items: [item("/l/x")] }
  ]

  test("deletes the Trash for good, sends worktrees to git, and skips unchosen kinds", () => {
    expect(request(3, categories, ["trash", "developer"])).toEqual({
      id: 3,
      items: [{ path: "/t/a", forever: true, bytes: 5 }, { path: "/d/build", forever: false, bytes: 5 }],
      worktrees: [{ repo: "/d/repo", path: "/d/wt", bytes: 5 }]
    })
  })
})
