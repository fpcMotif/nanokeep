import type { MacosNode } from "@nstudio/nativescript-effect-ui/macos"

type Ready = {
  readonly window: { displayIfNeeded(): void }
  readonly macos: { readonly rootContainer: MacosNode }
  readonly capture: (path: string) => void
  readonly exit: () => void
}

const find = (node: MacosNode, test: (n: MacosNode) => boolean): MacosNode | undefined => {
  if (test(node)) return node
  for (const child of node.children) {
    const hit = find(child, test)
    if (hit !== undefined) return hit
  }
  return undefined
}

const until = (ready: () => boolean, timeoutMs: number): Promise<boolean> =>
  new Promise(resolve => {
    const deadline = performance.now() + timeoutMs
    const check = () => {
      if (ready()) return resolve(true)
      if (performance.now() > deadline) return resolve(false)
      setTimeout(check, 1)
    }
    check()
  })

const header = (root: MacosNode, title: string) => find(root, n => n.attrs["aria-label"] === `Sort by ${title}`)

const fire = (node: MacosNode | undefined, event: string, payload: unknown = {}) => {
  const handler = node?.handlers[event]
  if (handler !== undefined) node?.dispatch?.(event, handler, payload)
}

const sortedBy = (root: MacosNode, title: string) =>
  /[▲▼]$/.test(header(root, title)?.layoutNode?.text ?? "")

const labeled = (root: MacosNode, label: string) => find(root, n => n.attrs["aria-label"] === label)

const shows = (root: MacosNode, text: string) => find(root, n => n.layoutNode?.text?.startsWith(text) === true) !== undefined

const row = (root: MacosNode, id?: string) => find(root, n => id === undefined ? n.attrs["data-row"] !== undefined : n.attrs["data-row"] === id)

export const drive = (argv: readonly string[]) => {
  const flag = (name: string) => argv.find(a => a.startsWith(`--${name}=`))?.slice(name.length + 3)
  const benchSort = argv.includes("--bench-sort") ? Number(argv[argv.indexOf("--bench-sort") + 1]) : undefined
  const capture = flag("capture")
  const quitPid = flag("quit-pid")
  if (benchSort === undefined && capture === undefined) return undefined
  return async ({ window, macos, capture: snap, exit }: Ready) => {
    const root = macos.rootContainer
    if (!(await until(() => row(root) !== undefined, 15_000))) return exit()
    if (capture !== undefined) {
      await new Promise(resolve => setTimeout(resolve, 4_500))
      snap(`${capture}-loaded.png`)
      fire(header(root, "% CPU"), "click")
      await until(() => sortedBy(root, "% CPU"), 5_000)
      snap(`${capture}-cpu.png`)
      fire(header(root, "% CPU"), "click")
      await until(() => /▲$/.test(header(root, "% CPU")?.layoutNode?.text ?? ""), 5_000)
      snap(`${capture}-cpu-reversed.png`)
      if (quitPid !== undefined) {
        fire(labeled(root, "Search processes"), "input", { value: quitPid })
        await until(() => row(root, `p:${quitPid}`) !== undefined, 5_000)
        fire(row(root, `p:${quitPid}`), "click")
        await until(() => labeled(root, "Quit")?.attrs["data-active"] === "true", 5_000)
        fire(labeled(root, "Quit"), "click")
        await until(() => labeled(root, "Confirm quit") !== undefined, 5_000)
        snap(`${capture}-confirm.png`)
        fire(labeled(root, "Confirm quit"), "click")
        await until(() => shows(root, `Sent SIGTERM to ${quitPid}`), 5_000)
        snap(`${capture}-quit.png`)
      }
    }
    for (let i = 0; i < (benchSort ?? 0); i++) {
      const title = i % 2 === 0 ? "% CPU" : "Memory"
      const target = header(root, title)
      if (target === undefined) break
      const start = performance.now()
      fire(target, "click")
      if (!(await until(() => sortedBy(root, title), 5_000))) break
      window.displayIfNeeded()
      console.log(`sort_ms=${(performance.now() - start).toFixed(2)}`)
    }
    exit()
  }
}
