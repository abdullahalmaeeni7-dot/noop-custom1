// swift-tools-version: 5.9
import PackageDescription

// NOOP's library target, unmodified. Its tests are not vendored.
let package = Package(
    name: "WhoopStore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "WhoopStore", targets: ["WhoopStore"])],
    dependencies: [
        .package(path: "../WhoopProtocol"),
        .package(path: "../OuraProtocol"),
        // Pinned exactly so a clean resolve cannot pull a newer release.
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "6.29.3")
    ],
    targets: [
        .target(name: "WhoopStore", dependencies: [
            "WhoopProtocol", "OuraProtocol", .product(name: "GRDB", package: "GRDB.swift")
        ])
    ]
)
