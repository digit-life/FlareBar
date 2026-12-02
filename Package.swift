// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FlareBar",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FlareCore", targets: ["FlareCore"]),
        .library(name: "FlareWidgetShared", targets: ["FlareWidgetShared"]),
    ],
    targets: [
        .target(
            name: "FlareWidgetShared",
            path: "Sources/FlareWidgetShared",
            resources: [.process("Localizable.xcstrings")]
        ),
        .target(
            name: "FlareCore",
            dependencies: ["FlareWidgetShared"],
            path: "Sources/FlareCore",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "FlareBar",
            dependencies: ["FlareCore", "FlareWidgetShared"],
            path: "Sources/FlareBar",
            // App 图标与本地化只走 Xcode 工程（actool / xcstringstool）；SwiftPM 构建不打包。
            exclude: ["Assets.xcassets", "Localizable.xcstrings"]
        ),
        .testTarget(
            name: "FlareCoreTests",
            dependencies: ["FlareCore", "FlareWidgetShared"],
            path: "Tests/FlareCoreTests",
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "FlareWidgetSharedTests",
            dependencies: ["FlareWidgetShared"],
            path: "Tests/FlareWidgetSharedTests"
        )
    ]
)
