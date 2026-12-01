import AppKit
import EffectSwiftUI
import SwiftUI

struct SidebarItem: Decodable, Hashable {
    let page: String
    let title: String
    let icon: String
    let tint: String
    let figure: String
    let section: String
}

struct ShellProps: Decodable { let page: String; let items: [SidebarItem]; let machine: String; let footer: String }
struct PageEvent: Encodable { let page: String }
struct SamplerProps: Decodable, Equatable { let live: Bool; let interval: Double }
struct QuitRequest: Decodable, Equatable { let id: Int; let pid: Int32; let name: String; let force: Bool }
struct QuitterProps: Decodable { let request: QuitRequest? }
struct QuitOutcome: Encodable { let id: Int; let ok: Bool; let message: String }
struct NoEvent: Encodable {}
struct SlotProps: Decodable { let visible: Bool }

extension Color {
    init(hex: String) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0x888888
        self.init(red: Double(v >> 16 & 0xff) / 255, green: Double(v >> 8 & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

private func hidden() -> some View { Color.clear.frame(width: 0, height: 0) }

@MainActor
func registrations(sampler: MachineSampler, processes: MachineSampler) -> [NativeViewRegistration] {
    [
        NativeViewRegistration(name: "NanokeepShell") { (props: ShellProps, emit: @escaping @MainActor (PageEvent) -> Void, children: [AnyView]) in
            ShellView(props: props, emit: emit, children: children)
        },
        NativeViewRegistration(name: "PageSlot") { (props: SlotProps, emit: @escaping @MainActor (NoEvent) -> Void, children: [AnyView]) in
            VStack(spacing: 0) { ForEach(children.indices, id: \.self) { children[$0] } }
                .frame(maxWidth: .infinity, maxHeight: props.visible ? .infinity : 0, alignment: .top)
                .opacity(props.visible ? 1 : 0)
                .allowsHitTesting(props.visible)
                .accessibilityHidden(!props.visible)
                .clipped()
        },
        NativeViewRegistration(name: "MachineSampler") { (props: MachineSamplerProps, emit: @escaping @MainActor (MachineSample) -> Void) in
            hidden().task(id: props) {
                while !Task.isCancelled {
                    let sample = await Task.detached(priority: .utility) {
                        sampler.readMachine(range: props.range, showSerial: props.showSerial)
                    }.value
                    if Task.isCancelled { break }
                    emit(sample)
                    guard props.live else { break }
                    try? await Task.sleep(for: .seconds(props.interval))
                }
            }
        },
        NativeViewRegistration(name: "ProcessSampler") { (props: SamplerProps, emit: @escaping @MainActor ([ProcessSample]) -> Void) in
            hidden().task(id: props) {
                guard props.live else { return }
                while !Task.isCancelled {
                    let apps = Set(NSWorkspace.shared.runningApplications
                        .filter { $0.activationPolicy == .regular }.map(\.processIdentifier))
                    let sample = await Task.detached(priority: .utility) { processes.readProcesses(appPids: apps) }.value
                    if Task.isCancelled { break }
                    emit(sample)
                    try? await Task.sleep(for: .seconds(props.interval))
                }
            }
        },
        NativeViewRegistration(name: "Quitter") { (props: QuitterProps, emit: @escaping @MainActor (QuitOutcome) -> Void) in
            hidden().task(id: props.request) {
                guard let request = props.request else { return }
                let result = Quitting.quit(pid: request.pid, force: request.force)
                emit(QuitOutcome(id: request.id, ok: result.ok, message: result.message))
            }
        },
        NativeViewRegistration(name: "Remover") { (props: RemoverProps, emit: @escaping @MainActor (RemovalOutcome) -> Void) in
            hidden().task(id: props.request) {
                guard let request = props.request else { return }
                emit(await Removal.perform(request))
            }
        },
        NativeViewRegistration(name: "AppScanner") { (props: AppScannerProps, emit: @escaping @MainActor (AppScan) -> Void) in
            hidden().task(id: props) {
                let dirs = [URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
                let listed = await Task.detached(priority: .utility) { AppInventory.list(dirs: dirs) }.value
                if Task.isCancelled { return }
                emit(AppScan(generation: props.generation, measured: false, apps: listed))
                let measured = await Task.detached(priority: .utility) { AppInventory.measure(listed) }.value
                if Task.isCancelled { return }
                emit(AppScan(generation: props.generation, measured: true, apps: measured))
            }
        },
        NativeViewRegistration(name: "CleanupScanner") { (props: CleanupScannerProps, emit: @escaping @MainActor (CleanupScan) -> Void) in
            hidden().task(id: props) {
                guard props.generation > 0 else { return }
                let home = FileManager.default.homeDirectoryForCurrentUser
                let (stream, sink) = AsyncStream<CleanupScan>.makeStream()
                let generation = props.generation
                let work = Task.detached(priority: .utility) {
                    let categories = CleanupScanner.scan(home: home) { doing, partial in
                        sink.yield(CleanupScan(generation: generation, done: false, doing: doing, categories: partial))
                    }
                    sink.yield(CleanupScan(generation: generation, done: true, doing: "", categories: categories))
                    sink.finish()
                }
                for await scan in stream {
                    if Task.isCancelled { break }
                    emit(scan)
                }
                work.cancel()
            }
        },
        NativeViewRegistration(name: "Dashboard") { (props: DashboardProps, emit: @escaping @MainActor (ToolbarEvent) -> Void) in
            DashboardView(props: props, emit: emit)
        },
        NativeViewRegistration(name: "PageToolbar") { (props: ToolbarProps, emit: @escaping @MainActor (ToolbarEvent) -> Void) in
            PageToolbarView(props: props, emit: emit)
        },
        NativeViewRegistration(name: "DataTable") { (props: TableProps, emit: @escaping @MainActor (TableEvent) -> Void) in
            DataTableView(props: props, emit: emit)
        },
        NativeViewRegistration(name: "Cleanup") { (props: CleanupProps, emit: @escaping @MainActor (CleanupEvent) -> Void) in
            CleanupView(props: props, emit: emit)
        }
    ]
}
