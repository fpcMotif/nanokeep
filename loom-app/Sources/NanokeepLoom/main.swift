import AppKit
import LoomCompiler
import LoomCore
import LoomUI

let arguments = CommandLine.arguments
let measureSeconds = arguments.firstIndex(of: "--measure").flatMap { arguments.indices.contains($0 + 1) ? Int(arguments[$0 + 1]) : nil }
let windowSize = NSSize(width: 1100, height: 720)

func bytes(_ count: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .memory)
}

func rows(_ samples: [ProcessSample], ownUID: UInt32) -> Value {
    let sorted = samples.sorted { $0.memory > $1.memory }
    let most = Double(max(1, sorted.first?.memory ?? 1))
    let dash = "–"
    return .list(sorted.map { sample in
        [
            "id": .int(Int(sample.pid)),
            "pid": .int(Int(sample.pid)),
            "name": .string(sample.name),
            "user": .string(sample.user),
            "mine": .bool(sample.uid == ownUID),
            "cpu": .string(sample.known ? String(format: "%.1f", sample.cpu) : dash),
            "idle": .bool(sample.cpu < 0.05),
            "memory": .string(sample.known ? bytes(sample.memory) : dash),
            "meter": .double(48 * Double(sample.memory) / most),
            "threads": .string(sample.known ? "\(sample.threads)" : dash),
        ]
    })
}

guard let url = Bundle.module.url(forResource: "Processes", withExtension: "loom"),
      let source = try? String(contentsOf: url, encoding: .utf8)
else {
    FileHandle.standardError.write(Data("nanokeep-loom: Processes.loom is missing\n".utf8))
    exit(1)
}

let app = NSApplication.shared
app.setActivationPolicy(measureSeconds == nil ? .regular : .accessory)
let beforeWindow = ownFootprint()
let document = try LoomCompiler.compile(source)
let origin = measureSeconds == nil ? NSPoint(x: 200, y: 200) : NSPoint(x: -12000, y: -12000)
let window = NSWindow(contentRect: NSRect(origin: origin, size: windowSize), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
window.title = "nanokeep (Loom)"
window.isReleasedWhenClosed = false
let view = LoomView(document: document, theme: .light, frame: NSRect(origin: .zero, size: windowSize))
window.contentView = view
window.orderFrontRegardless()

let sampler = Sampler()
let ownUID = getuid()
let queue = DispatchQueue(label: "nanokeep.sampler", qos: .utility)
var steady: [UInt64] = []
var tick = 0

func publish(_ samples: [ProcessSample]) {
    view.publish("procs", rows(samples, ownUID: ownUID))
    view.publish("total", .int(samples.count))
    view.publish("cpu", .string(String(format: "%.1f%%", samples.reduce(0) { $0 + $1.cpu })))
    view.publish("memory", .string(bytes(samples.reduce(0) { $0 + $1.memory })))
    view.updateNow()
}

func sample() {
    queue.async {
        let samples = sampler.read()
        DispatchQueue.main.async {
            publish(samples)
            tick += 1
            guard let seconds = measureSeconds else { return }
            if tick > 3 { steady.append(ownFootprint().now) }
            if tick >= seconds {
                let end = ownFootprint()
                let floor = steady.min() ?? end.now
                let mean = steady.isEmpty ? Double(end.now) : Double(steady.reduce(0, +)) / Double(steady.count)
                print(String(format: "{\"before_window_mb\": %.2f, \"idle_mb\": %.2f, \"idle_mean_mb\": %.2f, \"peak_mb\": %.2f, \"processes\": %d}",
                             Double(beforeWindow.now) / 1_048_576, Double(floor) / 1_048_576, mean / 1_048_576, Double(end.peak) / 1_048_576, samples.count))
                exit(0)
            }
        }
    }
}

if let index = arguments.firstIndex(of: "--shot"), arguments.indices.contains(index + 1) {
    let path = arguments[index + 1]
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l\(window.windowNumber)", path]
        try? capture.run()
        capture.waitUntilExit()
        exit(capture.terminationStatus)
    }
}

sample()
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in sample() }
app.run()
