// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Nanokeep",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Nanokeep", targets: ["Nanokeep"])],
    dependencies: [
        .package(url: "https://github.com/tanvesh01/effect-swiftui.git", revision: "1754f3c0efbf252e3077d73bd05431482bfc1a65")
    ],
    targets: [
        .executableTarget(
            name: "Nanokeep",
            dependencies: [.product(name: "EffectSwiftUI", package: "effect-swiftui")]
        )
    ]
)
