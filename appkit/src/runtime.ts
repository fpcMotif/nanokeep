import { dirname, join } from "node:path"

const framework = join(dirname(process.execPath), "..", "Frameworks", "NativeScript.framework", "Versions", "A", "NativeScript")

const addon: { exports: { init?: (metadata: string | undefined) => void } } = { exports: {} }
process.dlopen(addon, framework)
addon.exports.init?.(process.env.METADATA_PATH)
