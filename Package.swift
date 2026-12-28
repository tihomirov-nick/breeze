// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Breeze",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Breeze", targets: ["Breeze"]),
        .executable(name: "BreezeHelper", targets: ["BreezeHelper"]),
    ],
    targets: [
        // The SMC, the fans and the temperatures, the request Breeze gives its root helper and the helper's guard
        .target(
            name: "BreezeHelperCore",
            path: "Sources/BreezeHelperCore"
        ),
        // The helper itself, kept running by launchd as root once installed (Contents/Helpers/BreezeHelper in the app)
        .executableTarget(
            name: "BreezeHelper",
            dependencies: ["BreezeHelperCore"],
            path: "Sources/BreezeHelper"
        ),
        // Presets, curves and conditions, the engine that turns them into targets, the helper's installer,
        // localization and the interface language (InterfaceLanguage.swift is the family's shared file)
        .target(
            name: "BreezeCore",
            dependencies: ["BreezeHelperCore"],
            path: "Sources/BreezeCore"
        ),
        // The menu bar app: the icon, its menu and panel, Settings, the editor, updates, sounds
        .executableTarget(
            name: "Breeze",
            dependencies: ["BreezeCore", "BreezeHelperCore"],
            path: "Sources/Breeze"
        ),
        .testTarget(
            name: "BreezeTests",
            dependencies: ["Breeze", "BreezeCore", "BreezeHelperCore"],
            path: "Tests/BreezeTests"
        ),
    ]
)
