import { CString, dlopen, FFIType, type Pointer, ptr, read } from "bun:ffi"
import type { Process } from "nanokeep-shared/model"

const libc = dlopen("/usr/lib/libSystem.B.dylib", {
  proc_listallpids: { args: [FFIType.ptr, FFIType.i32], returns: FFIType.i32 },
  proc_pidinfo: { args: [FFIType.i32, FFIType.i32, FFIType.u64, FFIType.ptr, FFIType.i32], returns: FFIType.i32 },
  proc_pid_rusage: { args: [FFIType.i32, FFIType.i32, FFIType.ptr], returns: FFIType.i32 },
  proc_name: { args: [FFIType.i32, FFIType.ptr, FFIType.u32], returns: FFIType.i32 },
  proc_pidpath: { args: [FFIType.i32, FFIType.ptr, FFIType.u32], returns: FFIType.i32 },
  getpwuid: { args: [FFIType.u32], returns: FFIType.ptr },
  getuid: { args: [], returns: FFIType.u32 },
  mach_timebase_info: { args: [FFIType.ptr], returns: FFIType.i32 }
}).symbols

const PROC_PIDTASKINFO = 4
const PROC_PIDT_SHORTBSDINFO = 13
const RUSAGE_INFO_V4 = 4
const bsdInfo = { size: 64, comm: 16, uid: 36 }
const taskInfo = { size: 96, residentSize: 8, threadnum: 84 }
const rusage = { size: 296, userTime: 16, systemTime: 24, physFootprint: 72, diskRead: 144, diskWritten: 152 }

const seconds = (() => {
  const timebase = new Uint32Array(2)
  libc.mach_timebase_info(ptr(timebase))
  return (timebase[0] ?? 1) / (timebase[1] ?? 1) / 1e9
})()

const text = (bytes: Uint8Array, length = bytes.indexOf(0)) =>
  new TextDecoder().decode(bytes.subarray(0, length < 0 ? bytes.length : length))

const pids = (): Int32Array => {
  const capacity = libc.proc_listallpids(null, 0) + 64
  const buffer = new Int32Array(capacity)
  const count = libc.proc_listallpids(ptr(buffer), capacity * 4)
  return buffer.subarray(0, Math.max(0, count))
}

export const processCount = (): number => pids().length

const bundleName =(pid: number, path: Uint8Array): string => {
  const length = libc.proc_pidpath(pid, ptr(path), path.length)
  if (length <= 0) return ""
  const full = text(path, length)
  const end = full.indexOf(".app/")
  return end < 0 ? "" : full.slice(full.lastIndexOf("/", end) + 1, end)
}

export const makeProcessReader = () => {
  const ownUid = libc.getuid()
  const users = new Map<number, string>()
  const bsd = new Uint8Array(bsdInfo.size)
  const task = new Uint8Array(taskInfo.size)
  const usage = new Uint8Array(rusage.size)
  const name = new Uint8Array(256)
  const path = new Uint8Array(4096)
  const bsdView = new DataView(bsd.buffer)
  const taskView = new DataView(task.buffer)
  const usageView = new DataView(usage.buffer)
  let last = new Map<number, { cpuTime: number; disk: bigint }>()
  let lastAt = 0

  const user = (uid: number): string => {
    const known = users.get(uid)
    if (known !== undefined) return known
    const entry = libc.getpwuid(uid)
    const name = entry === null ? 0 : read.ptr(entry, 0)
    const found = name === 0 ? String(uid) : new CString(name as Pointer).toString()
    users.set(uid, found)
    return found
  }

  return (appPids: ReadonlySet<number>): Process[] => {
    const now = performance.now() / 1000
    const elapsed = lastAt > 0 ? now - lastAt : 0
    lastAt = now
    const seen = new Map<number, { cpuTime: number; disk: bigint }>()
    const out: Process[] = []
    for (const pid of pids()) {
      if (libc.proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0n, ptr(bsd), bsdInfo.size) !== bsdInfo.size) continue
      const hasTask = libc.proc_pidinfo(pid, PROC_PIDTASKINFO, 0n, ptr(task), taskInfo.size) === taskInfo.size
      const hasUsage = libc.proc_pid_rusage(pid, RUSAGE_INFO_V4, ptr(usage)) === 0
      const cpuTime = hasUsage
        ? Number(usageView.getBigUint64(rusage.userTime, true) + usageView.getBigUint64(rusage.systemTime, true)) * seconds
        : 0
      const disk = hasUsage
        ? usageView.getBigUint64(rusage.diskRead, true) + usageView.getBigUint64(rusage.diskWritten, true)
        : 0n
      seen.set(pid, { cpuTime, disk })
      const before = last.get(pid) ?? { cpuTime, disk }
      const uid = bsdView.getUint32(bsdInfo.uid, true)
      const named = libc.proc_name(pid, ptr(name), name.length)
      out.push({
        pid,
        name: named > 0 ? text(name, named) : text(bsd.subarray(bsdInfo.comm, bsdInfo.comm + 16)),
        user: user(uid),
        mine: uid === ownUid,
        app: appPids.has(pid),
        cpu: elapsed > 0 ? Math.max(0, cpuTime - before.cpuTime) / elapsed * 100 : 0,
        memory: hasUsage
          ? Number(usageView.getBigUint64(rusage.physFootprint, true))
          : hasTask ? Number(taskView.getBigUint64(taskInfo.residentSize, true)) : 0,
        threads: hasTask ? taskView.getInt32(taskInfo.threadnum, true) : 0,
        cpuTime,
        disk: elapsed > 0 && disk >= before.disk ? Number(disk - before.disk) / elapsed : 0,
        bundle: bundleName(pid, path)
      })
    }
    last = seen
    return out
  }
}
