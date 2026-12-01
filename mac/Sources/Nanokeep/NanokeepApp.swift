import EffectSwiftUI
import Foundation
import SwiftUI

@main
struct NanokeepApp: App {
    private let script = Result {
        let env = ProcessInfo.processInfo.environment["NANOKEEP_SCRIPT"]
        guard let url = env.map(URL.init(fileURLWithPath:)) ?? Bundle.main.url(forResource: "nanokeep", withExtension: "js") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }
    private let views = registrations(sampler: MachineSampler(), processes: MachineSampler())

    var body: some Scene {
        WindowGroup("nanokeep") {
            Group {
                switch script {
                case .success(let source): EffectSwiftUISurface(script: source, registrations: views)
                case .failure(let error): Text("Cannot load nanokeep.js: \(error.localizedDescription)")
                }
            }
            .frame(minWidth: 860, minHeight: 520)
        }
        .defaultSize(width: 1100, height: 720)
    }
}
