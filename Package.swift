// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "WHOOPCore",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [
        .library(name: "WHOOPCore", targets: ["WHOOPCore"]),
        // The strap connection, history sync, storage and scoring. Linked by the app only:
        // the Live Activity extension must not carry the database.
        .library(name: "WHOOPTracker", targets: ["WHOOPTracker"])
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20"),
        .package(path: "Packages/WhoopProtocol"),
        .package(path: "Packages/WhoopStore"),
        .package(path: "Packages/StrandAnalytics")
    ],
    targets: [
        .target(name: "WHOOPCore", dependencies: [.product(name: "ZIPFoundation", package: "ZIPFoundation")], path: "Core", resources: [.process("Resources")]),
        .target(name: "WHOOPTracker", dependencies: ["WhoopProtocol", "WhoopStore", "StrandAnalytics"], path: "Tracker"),
        .testTarget(name: "WHOOPCoreTests", dependencies: ["WHOOPCore", .product(name: "ZIPFoundation", package: "ZIPFoundation")], path: "Tests/WHOOPCoreTests", resources: [.copy("Fixtures")]),
        .testTarget(name: "WHOOPTrackerTests", dependencies: ["WHOOPTracker", "WhoopProtocol", "WhoopStore", "StrandAnalytics"], path: "Tests/WHOOPTrackerTests")
    ],
    swiftLanguageModes: [.v5]
)
