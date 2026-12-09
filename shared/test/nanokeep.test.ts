import { expect, test } from "bun:test"
import * as Story from "effect/ui/testing/Story"
import { NanokeepLogic, NanokeepMessage } from "../src/nanokeep"

test("navigates to a known page and ignores an unknown one", () => {
  const s = Story.start(NanokeepLogic, {}).send(NanokeepMessage.Navigated({ page: "memory" }))
  expect(s.model.page).toBe("memory")
  s.send(NanokeepMessage.Navigated({ page: "settings" }))
  expect(s.model.page).toBe("memory")
})
