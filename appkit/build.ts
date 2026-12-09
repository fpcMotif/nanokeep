import { $ } from "bun"
import { mkdir, rm } from "node:fs/promises"
import { dirname, join } from "node:path"

const root = import.meta.dir
const app = join(root, "dist", "nanokeep.app")
const contents = join(app, "Contents")
const host = dirname(Bun.resolveSync("@nstudio/nativescript-effect-ui/package.json", root))
const nativeScript = join(
  dirname(Bun.resolveSync("@nativescript/macos-node-api/package.json", root)),
  "build", "RelWithDebInfo", "NativeScript.apple.node", "macos-arm64", "NativeScript.framework"
)
const effect = dirname(Bun.resolveSync("effect/package.json", root))

await rm(app, { recursive: true, force: true })
await mkdir(join(contents, "MacOS"), { recursive: true })
await mkdir(join(contents, "Frameworks"), { recursive: true })

const built = await Bun.build({
  entrypoints: [join(root, "src", "main.ts")],
  target: "bun",
  minify: true,
  compile: { outfile: join(contents, "MacOS", "nanokeep") },
  plugins: [{
    name: "one-effect",
    setup(build) {
      build.onResolve({ filter: /^@effect\/ui(\/.*)?$/ }, args => ({
        path: Bun.resolveSync(args.path.replace(/^@effect\/ui/, "effect/ui"), effect)
      }))
      build.onResolve({ filter: /^@nstudio\/nativescript-effect-ui\/macos$/ }, () => ({
        path: join(host, "packages", "effect-ui", "src", "macos", "index.ts")
      }))
      build.onResolve({ filter: /^@nativescript\/macos-node-api$/ }, () => ({
        path: join(root, "src", "runtime.ts")
      }))
    }
  }]
})
if (!built.success) {
  for (const log of built.logs) console.error(log)
  process.exit(1)
}

const framework = join(contents, "Frameworks", "NativeScript.framework")
await $`cp -R ${nativeScript} ${join(contents, "Frameworks")}/`
await $`ln -s A ${framework}/Versions/Current && ln -s Versions/Current/NativeScript ${framework}/NativeScript && ln -s Versions/Current/Resources ${framework}/Resources`
await Bun.write(join(contents, "Info.plist"), `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>nanokeep</string>
<key>CFBundleIdentifier</key><string>dev.fpcmotif.nanokeep.appkit</string>
<key>CFBundleName</key><string>nanokeep</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
`)
await $`/usr/bin/codesign --force --deep --sign - ${app}`.quiet()
console.log(app)
