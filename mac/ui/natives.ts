import { defineNativeContainer, defineNativeView } from "effect-swiftui"
import * as Schema from "effect/Schema"
import { QuitOutcome, type QuitRequest, type RemovalRequest } from "nanokeep-shared/contract"
import type { SidebarItem } from "nanokeep-shared/model"
import type { Dashboard as DashboardProps } from "nanokeep-shared/pages"

export type ToolbarEvent = { action: string; value?: string }

export type TableEvent = { action: string; key?: string }

export type Confirm = { title: string; message: string; action: string; destructive: boolean }

export type Column = { key: string; title: string; width?: number; numeric: boolean }

export type Row = { id: string; cells: string[]; tone?: string; level?: number; expanded?: boolean; badge?: string }

export const decodeOutcome = Schema.decodeUnknownSync(QuitOutcome)

export const Quitter = defineNativeView<{ request: QuitRequest | null }, unknown>("Quitter")

export const PageSlot = defineNativeContainer<{ visible: boolean }>("PageSlot")

export const Shell = defineNativeContainer<{ page: string; items: SidebarItem[]; machine: string; footer: string }, { page: string }>("NanokeepShell")

export const MachineSampler = defineNativeView<{ live: boolean; interval: number; range: number; showSerial: boolean }, unknown>("MachineSampler")

export const ProcessSampler = defineNativeView<{ live: boolean; interval: number }, unknown>("ProcessSampler")

export const AppScanner = defineNativeView<{ generation: number }, unknown>("AppScanner")

export const CleanupScanner = defineNativeView<{ generation: number }, unknown>("CleanupScanner")

export const Remover = defineNativeView<{ request: RemovalRequest | null }, unknown>("Remover")

export const Dashboard = defineNativeView<DashboardProps, ToolbarEvent>("Dashboard")

export const PageToolbar = defineNativeView<{
  title: string; subtitle: string; query?: string
  segments?: { value: string; options: { value: string; title: string }[] }
  buttons: { id: string; title: string; icon?: string; destructive: boolean; enabled: boolean }[]
  confirm?: Confirm; notice: string
}, ToolbarEvent>("PageToolbar")

export const DataTable = defineNativeView<{
  columns: Column[]; rows: Row[]; sort: string; reversed: boolean; selected: string | null; footer: string
}, TableEvent>("DataTable")

export const Cleanup = defineNativeView<{
  title: string; subtitle: string; phase: string; found: string; foundUnit: string; chosen: string
  cleanTitle: string; canClean: boolean
  legend: { label: string; value: string; color: string; fraction: number }[]
  rows: {
    kind: string; title: string; desc: string; note: string; icon: string; color: string
    size: string; files: string; modified: string; selected: boolean; expanded: boolean; empty: boolean
    items: { name: string; size: string }[]
  }[]
  confirm?: Confirm; notice: string
}, { action: string; kind?: string }>("Cleanup")
