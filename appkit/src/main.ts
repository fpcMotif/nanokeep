import { MacosHost } from "@nstudio/nativescript-effect-ui/macos"
import { drive } from "./drive"
import { Nanokeep } from "./processes"

const onReady = drive(process.argv)

await MacosHost.run(Nanokeep, {}, {
  title: "nanokeep", width: 1000, height: 720, appearance: "system",
  ...(onReady === undefined ? {} : { onReady: ctx => void onReady(ctx) })
})
