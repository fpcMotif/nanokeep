import { expect, test } from "bun:test"
import { userInfo } from "node:os"
import { makeProcessReader, processCount } from "../src/sampler"

const ps = (pid: number) => {
  const out = Bun.spawnSync(["/bin/ps", "-o", "user=,rss=", "-p", String(pid)]).stdout.toString().trim().split(/\s+/)
  return { user: out[0] ?? "", rssBytes: Number(out[1]) * 1024 }
}

test("reads this process the way ps sees it", () => {
  const read = makeProcessReader()
  const self = read(new Set()).find(p => p.pid === process.pid)
  const seen = ps(process.pid)
  expect(self).toBeDefined()
  expect(self?.name).toBe("bun")
  expect(self?.user).toBe(seen.user)
  expect(self?.mine).toBe(true)
  expect(self?.app).toBe(false)
  expect(self?.threads).toBeGreaterThan(1)
  expect(self?.memory).toBeGreaterThan(seen.rssBytes / 4)
  expect(self?.cpuTime).toBeGreaterThan(0)
})

test("lists processes of other users", () => {
  const launchd = makeProcessReader()(new Set()).find(p => p.pid === 1)
  expect(launchd?.name).toBe("launchd")
  expect(launchd?.user).toBe("root")
  expect(launchd?.mine).toBe(userInfo().uid === 0)
})

test("marks app pids and reports CPU on the second read", () => {
  const read = makeProcessReader()
  read(new Set())
  const end = performance.now() + 200
  while (performance.now() < end) Math.sqrt(Math.random())
  const self = read(new Set([process.pid])).find(p => p.pid === process.pid)
  expect(self?.app).toBe(true)
  expect(self?.cpu).toBeGreaterThan(20)
})

test("counts every process ps lists", () => {
  const listed = Bun.spawnSync(["/bin/ps", "-A", "-o", "pid="]).stdout.toString().trim().split("\n").length
  expect(Math.abs(processCount() - listed)).toBeLessThan(10)
})

test("names the app bundle of a process inside one", () => {
  const finder = makeProcessReader()(new Set()).find(p => p.name === "Finder")
  expect(finder?.bundle).toBe("Finder")
})
