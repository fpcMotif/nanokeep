// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "NanokeepLoom",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/TelegramMessenger/Loom", revision: "92e6c6c"),
    ],
    targets: [
        .executableTarget(
            name: "NanokeepLoom",
            dependencies: [
                .product(name: "LoomCompiler", package: "Loom"),
                .product(name: "LoomCore", package: "Loom"),
                .product(name: "LoomUI", package: "Loom"),
            ],
            exclude: ["Nanokeep.test.loom", "Nanokeep.mock.json"],
            resources: [.copy("Nanokeep.loom")]
        ),
    ]
)
