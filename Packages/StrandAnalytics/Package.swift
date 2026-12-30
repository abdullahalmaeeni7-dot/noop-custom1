// swift-tools-version: 5.9
import PackageDescription

// NOOP's library target, unmodified. Its tests are not vendored.
let package = Package(
    name: "StrandAnalytics",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "StrandAnalytics", targets: ["StrandAnalytics"])],
    dependencies: [.package(path: "../WhoopProtocol"), .package(path: "../WhoopStore")],
    targets: [.target(name: "StrandAnalytics", dependencies: ["WhoopProtocol", "WhoopStore"])]
)
