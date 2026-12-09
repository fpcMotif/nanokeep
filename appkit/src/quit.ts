import type { QuitOutcome, QuitRequest } from "nanokeep-shared/contract"

type Outcome = typeof QuitOutcome.Type

type RunningApplication = { localizedName: string | null; terminate(): boolean; forceTerminate(): boolean }

const runningApplication = (pid: number): RunningApplication | null => {
  const appKit: { runningApplicationWithProcessIdentifier?: (pid: number) => RunningApplication | null } | undefined =
    Reflect.get(globalThis, "NSRunningApplication")
  return appKit?.runningApplicationWithProcessIdentifier?.(pid) ?? null
}

export const quit = ({ id, pid, force }: QuitRequest): Outcome => {
  const app = runningApplication(pid)
  if (app !== null) {
    const name = app.localizedName ?? String(pid)
    const sent = force ? app.forceTerminate() : app.terminate()
    return { id, ok: sent, message: sent ? `Asked ${name} to quit` : `${name} did not accept the request` }
  }
  const signal = force ? "SIGKILL" : "SIGTERM"
  try {
    process.kill(pid, signal)
    return { id, ok: true, message: `Sent ${signal} to ${pid}` }
  } catch (error) {
    return { id, ok: false, message: `Cannot signal ${pid}: ${error instanceof Error ? error.message : String(error)}` }
  }
}
