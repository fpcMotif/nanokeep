// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Nanokeep",
    platforms: [.macOS("15.0")],
    products: [.executable(name: "Nanokeep", targets: ["Nanokeep"])],
    dependencies: [
        .package(url: "https://github.com/tanvesh01/effect-swiftui.git", revision: "46b051178aeb078e9150c15fcb0e8054c8d3d854")
    ],
    targets: [
        .executableTarget(
            name: "Nanokeep",
            dependencies: [.product(name: "EffectSwiftUI", package: "effect-swiftui")]
        )
    ]
)
