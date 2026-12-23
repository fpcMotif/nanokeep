import { afterAll, beforeAll, describe, expect, test } from "bun:test"
import { chmodSync, linkSync, lstatSync, mkdirSync, mkdtempSync, readdirSync, realpathSync, rmSync, symlinkSync, truncateSync, utimesSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"

const BIN = process.env.NANOKEEP_BIN ?? join(import.meta.dir, "..", "nanokeep")
const DAY = 86400
const NAMES = ["caches", "packages", "developer", "agents", "installers", "logs", "temporary", "trash"]

type Item = { path: string; repo: string | null; bytes: number; files: number; newest: number; complete: boolean }
type Section = { name: string; title: string; preselected: boolean; denied: boolean; bytes: number | null; files: number | null; items: Item[]; skipped: { path: string; why: string }[] }
type Report = { categories: Section[]; bytes: number; files: number }

class Mac {
  readonly root = realpathSync(mkdtempSync(join(tmpdir(), "nanokeep-e2e-")))
  readonly home = join(this.root, "home")
  readonly tmp = join(this.root, "tmp")

  constructor() {
    mkdirSync(this.home)
    mkdirSync(this.tmp)
  }

  put(rel: string, size = 10, base = this.home): string {
    const path = join(base, rel)
    mkdirSync(dirname(path), { recursive: true })
    writeFileSync(path, "x".repeat(size))
    return path
  }

  run(args: string[], env: Record<string, string> = {}) {
    const p = Bun.spawnSync([BIN, ...args], { env: { HOME: this.home, TMPDIR: this.tmp, PATH: "/usr/bin:/bin", ...env }, stdout: "pipe", stderr: "pipe" })
    return { code: p.exitCode, out: p.stdout.toString(), err: p.stderr.toString() }
  }

  scan(args: string[] = [], env: Record<string, string> = {}): Report {
    const r = this.run(["scan", "--json", ...args], env)
    expect(r.err).toBe("")
    expect(r.code).toBe(0)
    return JSON.parse(r.out) as Report
  }

  one(name: string, env: Record<string, string> = {}): Section {
    const found = this.scan(["--only", name], env).categories
    expect(found.map(c => c.name)).toEqual([name])
    return found[0]!
  }

  remove() {
    Bun.spawnSync(["/bin/chmod", "-R", "u+rwx", this.root], { stderr: "ignore" })
    Bun.spawnSync(["/bin/rm", "-rf", this.root])
  }
}

const withMac = (body: (mac: Mac) => void) => () => {
  const mac = new Mac()
  try {
    body(mac)
  } finally {
    mac.remove()
  }
}

const sh = (cmd: string[], cwd?: string, env: Record<string, string> = {}) => {
  const p = Bun.spawnSync(cmd, { cwd, env: { PATH: "/usr/bin:/bin:/usr/sbin:/sbin", ...env }, stdout: "pipe", stderr: "pipe" })
  if (p.exitCode !== 0) throw new Error(cmd.join(" ") + ": " + p.stderr.toString())
  return p.stdout.toString()
}

const age = (path: string, days: number) => {
  const at = Date.now() / 1000 - days * DAY
  utimesSync(path, at, at)
}

const ageAll = (path: string, days: number) => {
  if (lstatSync(path).isDirectory()) for (const name of readdirSync(path)) ageAll(join(path, name), days)
  age(path, days)
}

const paths = (s: Section) => s.items.map(i => i.path).sort()
const du = (path: string) => Number(sh(["/usr/bin/du", "-sk", path]).split("\t")[0]) * 1024
const found = (path: string) => sh(["/usr/bin/find", path, "!", "-type", "d", "-print0"]).split("\0").length - 1

describe("report", () => {
  test("an empty home has eight empty categories", withMac(mac => {
    const r = mac.scan()
    expect(r.categories.map(c => c.name)).toEqual(NAMES)
    expect(r.categories.filter(c => c.preselected).map(c => c.name)).toEqual(["caches", "logs", "temporary"])
    for (const c of r.categories) expect([c.bytes, c.files, c.items.length, c.skipped.length, c.denied]).toEqual([0, 0, 0, 0, false])
  }))

  test("scan is the default command", withMac(mac => {
    mac.put("Library/Caches/app/a")
    expect(mac.run([]).out).toBe(mac.run(["scan"]).out)
    expect(mac.run([]).out).toContain("Nothing was changed.")
  }))

  test("totals add up and the largest item comes first", withMac(mac => {
    mac.put("Library/Caches/small/a", 10)
    mac.put("Library/Caches/large/a", 90000)
    mac.put("Library/Caches/middle/a", 20000)
    mac.put("Library/Logs/app.log", 5000)
    const r = mac.scan()
    const caches = r.categories[0]!
    expect(caches.items.map(i => i.path.split("/").at(-1))).toEqual(["large", "middle", "small"])
    expect(caches.bytes).toBe(caches.items.reduce((n, i) => n + i.bytes, 0))
    expect(r.bytes).toBe(r.categories.reduce((n, c) => n + (c.bytes ?? 0), 0))
    expect(r.files).toBe(4)
  }))

  test("only and skip pick categories", withMac(mac => {
    expect(mac.scan(["--only", "logs,caches"]).categories.map(c => c.name)).toEqual(["caches", "logs"])
    expect(mac.scan(["--skip", "developer", "--skip", "trash"]).categories.map(c => c.name)).toEqual(NAMES.filter(n => n !== "developer" && n !== "trash"))
  }))

  test("mistakes on the command line are usage errors", withMac(mac => {
    for (const args of [["--only", "cache"], ["--skip", "nope"], ["--frob"], ["wipe"]]) {
      const r = mac.run(args)
      expect([args, r.code, r.out]).toEqual([args, 2, ""])
      expect(r.err).not.toBe("")
    }
  }))

  test("a home that is not an absolute path is refused", withMac(mac => {
    expect(mac.run(["scan"], { HOME: "" }).code).toBe(1)
    expect(mac.run(["scan"], { HOME: "home" }).code).toBe(1)
  }))

  test("text output hides control characters and shows the home folder as ~", withMac(mac => {
    mac.put("Library/Caches/odd\x1b[31m\nname/a")
    const out = mac.run(["scan", "--only", "caches"]).out
    expect(out).toContain("~/Library/Caches/odd?[31m?name\n")
    expect(paths(mac.one("caches"))).toEqual([join(mac.home, "Library/Caches/odd\x1b[31m\nname")])
  }))

  test("text output shows five items unless asked for all", withMac(mac => {
    for (let i = 0; i < 8; i++) mac.put("Library/Caches/app" + i + "/a")
    expect(mac.run(["--only", "caches"]).out).toContain("and 3 more")
    const all = mac.run(["--only", "caches", "--all"]).out
    expect(all).not.toContain("more")
    expect(all.match(/Library\/Caches\/app/g)?.length).toBe(8)
  }))
})

describe("sizes", () => {
  test("bytes agree with du and files with find", withMac(mac => {
    for (let d = 0; d < 90; d++) for (let f = 0; f < 5; f++) mac.put("Library/Caches/wide/d" + d + "/e/f" + f, d * 97 + f)
    for (let f = 0; f < 3000; f++) mac.put("Library/Caches/flat/a-rather-long-file-name-number-" + f, f % 7)
    truncateSync(mac.put("Library/Caches/sparse/hole", 1), 50_000_000)
    mac.put("Library/Caches/single", 12345)
    const items = mac.one("caches").items
    expect(items.length).toBe(4)
    for (const i of items) expect([i.path, i.bytes, i.files, i.complete]).toEqual([i.path, du(i.path), found(i.path), true])
  }))

  test("a hard-linked file counts once in an item and once in each item", withMac(mac => {
    const first = mac.put("Library/Caches/a/one", 50000)
    mkdirSync(join(mac.home, "Library/Caches/a/deep"))
    linkSync(first, join(mac.home, "Library/Caches/a/deep/two"))
    linkSync(first, join(mac.home, "Library/Caches/a/three"))
    mac.put("Library/Caches/b/own", 10)
    linkSync(first, join(mac.home, "Library/Caches/b/four"))
    const sizes = new Map(mac.one("caches").items.map(i => [i.path.split("/").at(-1), [i.bytes, i.files]]))
    expect(sizes.get("a")).toEqual([du(join(mac.home, "Library/Caches/a")), 1])
    expect(sizes.get("b")).toEqual([du(join(mac.home, "Library/Caches/b")), 2])
  }))

  test("a link inside an item is counted and never followed", withMac(mac => {
    mac.put("outside/big", 500000)
    mac.put("Library/Caches/app/a", 10)
    symlinkSync(join(mac.home, "outside"), join(mac.home, "Library/Caches/app/link"))
    const [item] = mac.one("caches").items
    expect(item!.files).toBe(2)
    expect(item!.bytes).toBeLessThan(100000)
  }))

  test("folders deeper than the longest path are measured", withMac(mac => {
    const top = join(mac.home, "Library/Caches/deep")
    mkdirSync(top, { recursive: true })
    const bytes = Number(sh(["/usr/bin/perl", "-e", 'my $n = "n" x 120; for (1..20) { mkdir $n or die; chdir $n or die } open(my $f, ">", "leaf") or die; print $f "x" x 9000; close $f; print((stat "leaf")[12] * 512)'], top))
    const [item] = mac.one("caches").items
    expect([item!.bytes, item!.files, item!.complete]).toEqual([bytes, 1, true])
    expect(item!.bytes).toBeGreaterThan(9000)
  }))

  test("newest is the latest change anywhere in the item", withMac(mac => {
    const old = mac.put("Library/Caches/app/x/old")
    const recent = mac.put("Library/Caches/app/x/recent")
    ageAll(join(mac.home, "Library/Caches/app"), 400)
    age(old, 900)
    const at = Math.floor(Date.now() / 1000) - 100 * DAY
    utimesSync(recent, at, at)
    expect(mac.one("caches").items[0]!.newest).toBe(at)
  }))

  test("an item that can only be read in part says so", withMac(mac => {
    mac.put("Library/Caches/app/open", 10)
    mac.put("Library/Caches/app/shut/a", 10)
    chmodSync(join(mac.home, "Library/Caches/app/shut"), 0)
    const [item] = mac.one("caches").items
    expect([item!.files, item!.complete]).toEqual([1, false])
    expect(mac.run(["--only", "caches"]).out).toContain("could not be read")
  }))
})

describe("categories", () => {
  test("Apple's own caches are left out", withMac(mac => {
    mac.put("Library/Caches/com.apple.Safari/a")
    mac.put("Library/Caches/com.example.app/a")
    expect(paths(mac.one("caches"))).toEqual([join(mac.home, "Library/Caches/com.example.app")])
  }))

  test("package caches and Xcode folders list their own children", withMac(mac => {
    const packages = [".npm/_cacache/a", ".bun/install/cache/b", ".cache/uv/c", ".cache/zig/d", ".cargo/registry/cache/e", ".gradle/caches/f"]
    const xcode = ["Library/Developer/Xcode/DerivedData/a", "Library/Developer/Xcode/iOS DeviceSupport/b", "Library/Developer/Xcode/macOS DeviceSupport/c", "Library/Developer/Xcode/UserData/Previews/d", "Library/Developer/CoreSimulator/Caches/e"]
    for (const p of [...packages, ...xcode]) mac.put(p + "/file")
    mac.put(".cache/other/file")
    expect(paths(mac.one("packages"))).toEqual(packages.map(p => join(mac.home, p)).sort())
    expect(paths(mac.one("developer"))).toEqual(xcode.map(p => join(mac.home, p)).sort())
  }))

  test("installers are disk images and packages in Downloads", withMac(mac => {
    for (const n of ["App.dmg", "Tool.pkg", "notes.pdf", "dmg", "sub/Inner.dmg"]) mac.put("Downloads/" + n)
    expect(paths(mac.one("installers"))).toEqual(["App.dmg", "Tool.pkg"].map(n => join(mac.home, "Downloads", n)))
  }))

  test("sessions are offered after thirty days", withMac(mac => {
    const old = [".claude/projects/p/a.jsonl", ".codex/sessions/2026/01/02/b.jsonl", ".codex/archived_sessions/c.jsonl", ".claude/projects/1/2/3/4/edge.jsonl"]
    for (const p of old) age(mac.put(p), 31)
    age(mac.put(".claude/projects/p/recent.jsonl"), 29)
    age(mac.put(".claude/projects/p/notes.md"), 90)
    age(mac.put(".claude/projects/1/2/3/4/5/deep.jsonl"), 90)
    symlinkSync(mac.put("elsewhere/x.jsonl"), join(mac.home, ".claude/projects/p/link.jsonl"))
    expect(paths(mac.one("agents"))).toEqual(old.map(p => join(mac.home, p)).sort())
  }))

  test("temporary files are offered when nothing in them changed for three days", withMac(mac => {
    for (const p of ["old/a/b", "busy/a/b", "com.apple.thing/a", "plain"]) mac.put(p, 10, mac.tmp)
    for (const n of readdirSync(mac.tmp)) ageAll(join(mac.tmp, n), 4)
    age(join(mac.tmp, "busy/a/b"), 1)
    expect(paths(mac.one("temporary"))).toEqual([join(mac.tmp, "old"), join(mac.tmp, "plain")])
  }))

  test("a temporary item whose age cannot be read is kept", withMac(mac => {
    mac.put("locked/inner/a", 10, mac.tmp)
    ageAll(join(mac.tmp, "locked"), 10)
    chmodSync(join(mac.tmp, "locked/inner"), 0)
    const s = mac.one("temporary")
    expect(s.items).toEqual([])
    expect(s.skipped).toEqual([{ path: join(mac.tmp, "locked"), why: "its age could not be read" }])
  }))

  test("a temporary folder that touches the home folder is refused", withMac(mac => {
    ageAll(dirname(mac.put("Documents/old/a")), 400)
    age(join(mac.home, "Documents"), 400)
    mkdirSync(join(mac.home, "tmp"))
    symlinkSync(mac.home, join(mac.root, "alias"))
    for (const bad of [mac.home, mac.home + "/", mac.home + "/.", mac.root, "/", join(mac.home, "tmp"), join(mac.home, "Documents"), join(mac.root, "alias"), join(mac.root, "HOME"), "tmp"]) {
      const s = mac.one("temporary", { TMPDIR: bad })
      expect([bad, s.items.length, s.skipped.length]).toEqual([bad, 0, 1])
    }
  }))

  test("a missing or unset temporary folder is an empty category", withMac(mac => {
    for (const t of ["", join(mac.root, "none")]) {
      const s = mac.one("temporary", { TMPDIR: t })
      expect([s.items.length, s.skipped.length, s.denied]).toEqual([0, 0, false])
    }
  }))

  test("everything in the Trash is measured", withMac(mac => {
    mac.put(".Trash/com.apple.old/a")
    mac.put(".Trash/file.txt")
    symlinkSync("/nowhere", join(mac.home, ".Trash/broken"))
    expect(paths(mac.one("trash"))).toEqual(["broken", "com.apple.old", "file.txt"].map(n => join(mac.home, ".Trash", n)))
  }))
})

describe("guardrails", () => {
  test("a folder that cannot be opened is unknown and not zero", withMac(mac => {
    mac.put("Library/Caches/app/a")
    chmodSync(join(mac.home, "Library/Caches"), 0)
    const s = mac.one("caches")
    expect([s.denied, s.bytes, s.files, s.items.length]).toEqual([true, null, null, 0])
    const text = mac.run(["--only", "caches"])
    expect([text.code, text.out.includes("Full Disk Access")]).toEqual([0, true])
    expect(text.out.split("\n")[0]).toMatch(/^Caches +unknown$/)
  }))

  test("an item whose own details cannot be read is left out", withMac(mac => {
    mac.put("Library/Caches/app/a")
    chmodSync(join(mac.home, "Library/Caches"), 0o400)
    const s = mac.one("caches")
    expect(s.items).toEqual([])
    expect(s.skipped).toEqual([{ path: join(mac.home, "Library/Caches/app"), why: "could not be read" }])
  }))

  test("an item that is a link is left out", withMac(mac => {
    mac.put("Documents/a")
    mkdirSync(join(mac.home, "Library/Caches"), { recursive: true })
    symlinkSync(join(mac.home, "Documents"), join(mac.home, "Library/Caches/link"))
    const s = mac.one("caches")
    expect(s.items).toEqual([])
    expect(s.skipped).toEqual([{ path: join(mac.home, "Library/Caches/link"), why: "is a symbolic link" }])
  }))

  test("a source folder that is a link is left out", withMac(mac => {
    mac.put("Documents/a")
    mkdirSync(join(mac.home, "Library"))
    symlinkSync(join(mac.home, "Documents"), join(mac.home, "Library/Caches"))
    const s = mac.one("caches")
    expect(s.items).toEqual([])
    expect(s.skipped).toEqual([{ path: join(mac.home, "Library/Caches"), why: "is a symbolic link" }])
  }))

  test("a mounted volume is left out and never entered", withMac(mac => {
    const image = join(mac.root, "v.dmg")
    const item = join(mac.home, "Library/Caches/volume")
    const inner = join(mac.home, "Library/Caches/app/volume")
    sh(["/usr/bin/hdiutil", "create", "-quiet", "-size", "2m", "-fs", "HFS+", "-volname", "nanokeep-test", image])
    mac.put("Library/Caches/app/a", 10)
    for (const at of [item, inner]) {
      mkdirSync(at, { recursive: true })
      sh(["/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-mountpoint", at, image])
      try {
        writeFileSync(join(at, "big"), "x".repeat(400000))
        const s = mac.one("caches")
        const app = s.items.find(i => i.path.endsWith("/app"))!
        expect(s.items.length).toBe(1)
        expect(app.bytes).toBeLessThan(100000)
        expect(app.complete).toBe(at === item)
        if (at === item) expect(s.skipped).toEqual([{ path: item, why: "is a mounted volume" }])
      } finally {
        sh(["/usr/bin/hdiutil", "detach", "-quiet", "-force", at])
      }
      rmSync(at, { recursive: true })
    }
  }), 60000)
})

describe("worktrees", () => {
  const mac = new Mac()
  const repo = join(mac.home, "devv/repo")
  const at = (name: string) => join(mac.home, "devv", name)
  const git = (cwd: string, ...args: string[]) =>
    sh(["/usr/bin/git", "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "init.defaultBranch=main", ...args], cwd, { HOME: mac.root, GIT_CONFIG_NOSYSTEM: "1" })
  const branch = (name: string) => {
    git(repo, "worktree", "add", "-q", "-b", "b-" + name.replace("\n", "-"), at(name))
    return at(name)
  }
  const loose = (name: string) => {
    git(repo, "worktree", "add", "-q", "--detach", at(name))
    writeFileSync(join(at(name), name), name)
    git(at(name), "add", ".")
    git(at(name), "commit", "-q", "-m", name)
    return git(at(name), "rev-parse", "HEAD").trim()
  }
  let section: Section
  let before: string[]
  let after: string[]

  const snapshot = (dir: string): string[] =>
    readdirSync(dir, { withFileTypes: true }).flatMap(e => {
      const path = join(dir, e.name)
      const st = lstatSync(path)
      const line = [path, st.ino, st.mode, st.size, st.mtimeMs, st.ctimeMs].join(" ")
      return e.isDirectory() ? [line, ...snapshot(path)] : [line]
    })

  beforeAll(() => {
    mkdirSync(repo, { recursive: true })
    git(repo, "init", "-q")
    writeFileSync(join(repo, "file"), "one")
    writeFileSync(join(repo, ".gitignore"), "ignored\n")
    git(repo, "add", ".")
    git(repo, "commit", "-q", "-m", "first")

    branch("clean")
    writeFileSync(join(branch("with-ignored"), "ignored"), "secret")
    branch("new\nline")
    writeFileSync(join(branch("changed"), "file"), "two")
    writeFileSync(join(branch("staged"), "file"), "two")
    git(at("staged"), "add", ".")
    writeFileSync(join(branch("untracked"), "note.txt"), "keep me")
    git(repo, "worktree", "lock", branch("locked"))
    rmSync(branch("gone"), { recursive: true })
    branch("broken")
    writeFileSync(join(repo, ".git/worktrees/broken/index"), "garbage")
    git(repo, "worktree", "add", "-q", "-b", "b-away", join(mac.home, "far/away"))

    git(repo, "worktree", "add", "-q", "--detach", at("detached-on-branch"))
    git(repo, "update-ref", "refs/tags/v1", loose("tagged"))
    git(repo, "update-ref", "refs/remotes/origin/x", loose("pushed"))
    loose("lost")
    git(repo, "update-ref", "refs/jj/keep/x", loose("jj-only"))
    loose("stashed")
    writeFileSync(join(at("stashed"), "file"), "stash me")
    git(at("stashed"), "stash", "-q")

    git(mac.home, "clone", "-q", "--bare", repo, at("store.git"))
    git(at("store.git"), "worktree", "add", "-q", "-b", "b-bare", at("from-bare"))

    const inner = join(mac.home, "Code/deep/inner")
    mkdirSync(inner, { recursive: true })
    git(inner, "init", "-q")
    git(inner, "commit", "-q", "--allow-empty", "-m", "first")
    git(inner, "worktree", "add", "-q", "-b", "b", join(mac.home, "Code/deep/tree"))
    symlinkSync(join(mac.home, "devv"), join(mac.home, "Projects"))
    git(mac.home, "init", "-q", "devv/alone")

    writeFileSync(join(mac.home, ".gitconfig"), "[core]\n\texcludesFile = " + join(mac.home, "hide") + "\n[status]\n\tshowUntrackedFiles = no\n")
    writeFileSync(join(mac.home, "hide"), "note.txt\n")
    utimesSync(join(at("clean"), "file"), 1700000000, 1700000000)

    before = snapshot(mac.root)
    section = mac.one("developer")
    after = snapshot(mac.root)
  }, 60000)

  afterAll(() => mac.remove())

  test("only worktrees git can remove without losing work are offered", () => {
    const offered = ["clean", "with-ignored", "new\nline", "detached-on-branch", "tagged", "pushed", "from-bare"].map(at)
    offered.push(join(mac.home, "far/away"), join(mac.home, "Code/deep/tree"))
    expect(paths(section)).toEqual(offered.sort())
  })

  test("each worktree names the repository it belongs to", () => {
    const owner = (path: string) => section.items.find(i => i.path === path)?.repo
    expect(owner(at("clean"))).toBe(repo)
    expect(owner(at("from-bare"))).toBe(at("store.git"))
    expect(owner(join(mac.home, "Code/deep/tree"))).toBe(join(mac.home, "Code/deep/inner"))
  })

  test("a worktree git cannot check is kept and reported", () => {
    expect(section.skipped).toEqual([{ path: at("broken"), why: "git could not check it" }])
  })

  test("sizes agree with du", () => {
    for (const i of section.items) expect([i.path, i.bytes, i.files]).toEqual([i.path, du(i.path), found(i.path)])
  })

  test("the scan changes nothing on disk", () => {
    expect(after).toEqual(before)
  })

  test("the text output warns about ignored files", () => {
    expect(mac.run(["--only", "developer"]).out).toContain("ignored files")
  })
})
