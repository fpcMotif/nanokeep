import { expect, test } from "bun:test"

const allowed = (specifier: string) =>
  specifier === "effect" || specifier.startsWith("effect/") || specifier === "bun:test" || specifier.startsWith("./") || specifier === "../src" || specifier.startsWith("../src/")

test("shared imports only effect and its own files", async () => {
  const sources = Array.from(new Bun.Glob("{src,test}/**/*.ts").scanSync({ cwd: `${import.meta.dir}/..`, absolute: true }))
  expect(sources.length).toBeGreaterThan(0)
  const outside = await Promise.all(sources.map(async path => {
    const text = await Bun.file(path).text()
    const specifiers = Array.from(text.matchAll(/(?:from|import)\s*\(?\s*"([^"]+)"/g), m => m[1] ?? "")
    return specifiers.filter(s => !allowed(s)).map(s => `${path}: ${s}`)
  }))
  expect(outside.flat()).toEqual([])
})
