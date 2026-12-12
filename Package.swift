// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "chuanyanX",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v27)
    ],
    products: [
        .executable(
            name: "chuanyanX",
            targets: ["chuanyanX"]
        ),
        .executable(
            name: "chuanyanxctl",
            targets: ["chuanyanxctl"]
        ),
        .library(
            name: "ChuanyanXCore",
            targets: ["ChuanyanXCore"]
        )
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.0.0"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.11.0")
    ],
    targets: [
        .target(
            name: "ChuanyanXCore",
            dependencies: [
                "Yams",
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "Sources/ChuanyanXCore",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "chuanyanX",
            dependencies: ["ChuanyanXCore"],
            path: "Sources/chuanyanX",
            swiftSettings: [
                // Swift 6.2 默认 MainActor 隔离：app 入口与菜单栏 UI 都在主线程。
                .defaultIsolation(MainActor.self)
            ]
        ),
        .executableTarget(
            name: "chuanyanxctl",
            dependencies: ["ChuanyanXCore"],
            path: "Sources/chuanyanxctl"
        ),
        .testTarget(
            name: "ChuanyanXCoreTests",
            dependencies: [
                "ChuanyanXCore",
                "Yams",
                .product(name: "GRDB", package: "GRDB.swift")
            ],
            path: "Tests/ChuanyanXCoreTests"
        )
    ]
)
