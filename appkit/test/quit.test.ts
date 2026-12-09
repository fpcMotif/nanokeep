import "@nativescript/macos-node-api"
import { expect, test } from "bun:test"
import { quit } from "../src/quit"

test("signals a process that is not an app", async () => {
  const child = Bun.spawn(["/bin/sleep", "60"])
  const outcome = quit({ id: 7, pid: child.pid, name: "sleep", force: false })
  expect(outcome).toEqual({ id: 7, ok: true, message: `Sent SIGTERM to ${child.pid}` })
  expect(await child.exited).not.toBe(0)
  expect(child.signalCode).toBe("SIGTERM")
})

test("force quit sends SIGKILL", async () => {
  const child = Bun.spawn(["/bin/sleep", "60"])
  const outcome = quit({ id: 8, pid: child.pid, name: "sleep", force: true })
  expect(outcome.message).toBe(`Sent SIGKILL to ${child.pid}`)
  await child.exited
  expect(child.signalCode).toBe("SIGKILL")
})

test("reports a pid it cannot signal", () => {
  const outcome = quit({ id: 9, pid: 1, name: "launchd", force: false })
  expect(outcome.ok).toBe(false)
  expect(outcome.message).toStartWith("Cannot signal 1:")
})
