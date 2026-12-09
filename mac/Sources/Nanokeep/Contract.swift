import Foundation

struct CoreLoad: Encodable, Sendable { let busy: Double; let performance: Bool }
struct CpuSample: Encodable, Sendable {
    let user: Double
    let system: Double
    let cores: [CoreLoad]
    let performanceCores: Int
    let efficiencyCores: Int
}
struct MemorySample: Encodable, Sendable {
    let total: UInt64
    let used: UInt64
    let app: UInt64
    let wired: UInt64
    let compressed: UInt64
    let cached: UInt64
    let free: UInt64
    let swapUsed: UInt64
    let swapTotal: UInt64
    let pressure: Double
    let pageIns: Double
    let swapOuts: Double
}
struct GpuSample: Encodable, Sendable {
    let cores: Int
    let device: Double
    let renderer: Double
    let tiler: Double
    let inUse: UInt64
    let allocated: UInt64
}
struct VolumeSample: Encodable, Sendable {
    let name: String
    let total: UInt64
    let free: UInt64
    let format: String
    let device: String
}
struct DiskSample: Encodable, Sendable {
    let read: Double
    let write: Double
    let readTotal: UInt64
    let writtenTotal: UInt64
    let volume: VolumeSample
}
struct NetSample: Encodable, Sendable {
    let down: Double
    let up: Double
    let received: UInt64
    let sent: UInt64
    let interfaces: [InterfaceSample]
}
struct InterfaceSample: Encodable, Sendable { let name: String; let address: String }
struct Assertion: Encodable, Sendable { let name: String; let reason: String }
struct PowerSample: Encodable, Sendable {
    let apps: Double
    let source: String
    let battery: Int?
    let charging: Bool
    let thermal: String
    let awake: [Assertion]
    let cpuTemp: Double?
    let cpuTempMax: Double?
    let storageTemp: Double?
}
struct TopEntry: Encodable, Sendable { let name: String; let count: Int; let value: Double }
struct Tops: Encodable, Sendable {
    let cpu: [TopEntry]
    let memory: [TopEntry]
    let energy: [TopEntry]
    let disk: [TopEntry]
}
struct Charts: Encodable, Sendable {
    let cpuUser: [Double]
    let cpuSystem: [Double]
    let memApp: [Double]
    let memWired: [Double]
    let memCompressed: [Double]
    let gpu: [Double]
    let diskRead: [Double]
    let diskWrite: [Double]
    let netDown: [Double]
    let netUp: [Double]
    let power: [Double]
}
struct DisplaySample: Encodable, Sendable { let width: Int; let height: Int; let scale: Int; let main: Bool }
struct AboutSample: Encodable, Sendable {
    let model: String
    let modelId: String
    let os: String
    let build: String
    let kernel: String
    let computer: String
    let booted: Double
    let serial: String?
    let displays: [DisplaySample]
}
struct MachineSample: Encodable, Sendable {
    let machine: String
    let chip: String
    let uptime: Double
    let load: [Double]
    let processCount: Int
    let threads: Int
    let cpu: CpuSample
    let memory: MemorySample
    let gpu: GpuSample
    let disk: DiskSample
    let net: NetSample
    let power: PowerSample
    let tops: Tops
    let charts: Charts
    let about: AboutSample
}
struct MachineSamplerProps: Decodable, Equatable, Sendable {
    let live: Bool
    let interval: Double
    let range: Double
    let showSerial: Bool
}

struct Stat: Decodable, Hashable { let label: String; let value: String; let note: String? }
struct ChartSeries: Decodable, Hashable { let label: String; let color: String; let values: [Double] }
struct BarItem: Decodable, Hashable { let label: String; let fraction: Double; let value: String; let color: String; let note: String? }
struct BarGroup: Decodable, Hashable { let title: String?; let items: [BarItem] }
struct RowItem: Decodable, Hashable { let label: String; let value: String; let link: String? }
struct ListItem: Decodable, Hashable { let name: String; let badge: String?; let value: String; let fraction: Double? }
struct Segment: Decodable, Hashable { let label: String; let value: String; let fraction: Double; let color: String }

struct Block: Decodable, Hashable {
    let kind: String
    let caption: String?
    let value: String?
    let unit: String?
    let stats: [Stat]?
    let series: [ChartSeries]?
    let max: Double?
    let axis: [String]?
    let groups: [BarGroup]?
    let columns: Int?
    let rows: [RowItem]?
    let items: [ListItem]?
    let segments: [Segment]?
    let fraction: Double?
    let label: String?
    let text: String?
    let action: String?
}
struct Section: Decodable, Hashable {
    let id: String
    let title: String
    let icon: String
    let tint: String
    let span: Int
    let trailing: String?
    let link: String?
    let blocks: [Block]
}
struct DashboardProps: Decodable {
    let title: String
    let subtitle: String
    let range: String?
    let live: Bool?
    let sections: [Section]
}

struct ToolbarButton: Decodable, Hashable { let id: String; let title: String; let icon: String?; let destructive: Bool; let enabled: Bool }
struct ToolbarOption: Decodable, Hashable { let value: String; let title: String }
struct ToolbarSegments: Decodable, Hashable { let value: String; let options: [ToolbarOption] }
struct ConfirmDialog: Decodable, Equatable { let title: String; let message: String; let action: String; let destructive: Bool }
struct ToolbarProps: Decodable {
    let title: String
    let subtitle: String
    let query: String?
    let segments: ToolbarSegments?
    let buttons: [ToolbarButton]
    let confirm: ConfirmDialog?
    let notice: String
}
struct ToolbarEvent: Encodable { let action: String; let value: String? }

struct TableColumnSpec: Decodable, Hashable { let key: String; let title: String; let width: Double?; let numeric: Bool }
struct TableRow: Decodable, Hashable, Identifiable {
    let id: String; let cells: [String]; let tone: String?
    let level: Int?; let expanded: Bool?; let badge: String?
}
struct TableProps: Decodable {
    let columns: [TableColumnSpec]
    let rows: [TableRow]
    let sort: String
    let reversed: Bool
    let selected: String?
    let footer: String
}
struct TableEvent: Encodable { let action: String; let key: String? }

struct RemovalItem: Codable, Equatable, Sendable { let path: String; let forever: Bool; let bytes: UInt64 }
struct RemovalRequest: Decodable, Equatable, Sendable { let id: Int; let items: [RemovalItem]; let worktrees: [Worktree] }
struct Worktree: Codable, Equatable, Sendable { let repo: String; let path: String; let bytes: UInt64 }
struct RemoverProps: Decodable { let request: RemovalRequest? }
struct RemovalOutcome: Encodable, Sendable { let id: Int; let moved: UInt64; let deleted: UInt64; let failed: Int }

struct AppEntry: Codable, Sendable {
    let path: String
    let name: String
    let version: String
    let kind: String
    let appStore: Bool
    let lastOpened: Double?
    let size: UInt64?
}
struct AppScannerProps: Decodable, Equatable { let generation: Int }
struct AppScan: Encodable, Sendable { let generation: Int; let measured: Bool; let apps: [AppEntry] }

struct CleanupItem: Codable, Sendable { let path: String; let name: String; let bytes: UInt64; let files: Int; let modified: Double; let repo: String? }
struct CleanupCategory: Encodable, Sendable { let kind: String; let items: [CleanupItem] }
struct CleanupScannerProps: Decodable, Equatable { let generation: Int }
struct CleanupScan: Encodable, Sendable { let generation: Int; let done: Bool; let doing: String; let categories: [CleanupCategory] }

struct CleanupRowItem: Decodable, Hashable { let name: String; let size: String }
struct CleanupRow: Decodable, Hashable {
    let kind: String
    let title: String
    let desc: String
    let note: String
    let icon: String
    let color: String
    let size: String
    let files: String
    let modified: String
    let selected: Bool
    let expanded: Bool
    let empty: Bool
    let items: [CleanupRowItem]
}
struct CleanupLegend: Decodable, Hashable { let label: String; let value: String; let color: String; let fraction: Double }
struct CleanupProps: Decodable {
    let title: String
    let subtitle: String
    let phase: String
    let found: String
    let foundUnit: String
    let chosen: String
    let cleanTitle: String
    let canClean: Bool
    let legend: [CleanupLegend]
    let rows: [CleanupRow]
    let confirm: ConfirmDialog?
    let notice: String
}
struct CleanupEvent: Encodable { let action: String; let kind: String? }
