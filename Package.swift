// swift-tools-version: 5.9
import PackageDescription

#if os(macOS)
    let package = Package(
        name: "ClipStage",
        platforms: [.macOS(.v14)],
        products: [
            .library(name: "ClipStageCore", targets: ["ClipStageCore"]),
            .library(name: "ClipStageStore", targets: ["ClipStageStore"]),
            .library(name: "ClipStageKit", targets: ["ClipStageKit"]),
            .library(name: "ClipStageUI", targets: ["ClipStageUI"]),
            .executable(name: "ClipStage", targets: ["ClipStage"]),
            .executable(name: "clipstage-checks", targets: ["ClipStageChecks"]),
        ],
        dependencies: [
            .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0")
        ],
        targets: [
            .target(name: "ClipStageCore"),
            .target(
                name: "ClipStageStore",
                dependencies: ["ClipStageCore", .product(name: "GRDB", package: "GRDB.swift")]),
            .target(name: "ClipStageKit", dependencies: ["ClipStageCore", "ClipStageStore"]),
            .target(name: "ClipStageUI", dependencies: ["ClipStageCore", "ClipStageStore", "ClipStageKit"]),
            .executableTarget(name: "ClipStage", dependencies: ["ClipStageUI", "ClipStageKit", "ClipStageStore"]),
            .executableTarget(
                name: "ClipStageChecks",
                dependencies: ["ClipStageCore", "ClipStageStore", "ClipStageKit", .product(name: "GRDB", package: "GRDB.swift")]),
        ]
    )

#else
    // Shared domain model only. Other platforms own their applications in separate packages.
    let package = Package(
        name: "ClipStage",
        products: [.library(name: "ClipStageCore", targets: ["ClipStageCore"])],
        dependencies: [.package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0")],
        targets: [.target(name: "ClipStageCore", dependencies: [.product(name: "Crypto", package: "swift-crypto")])]
    )
#endif
