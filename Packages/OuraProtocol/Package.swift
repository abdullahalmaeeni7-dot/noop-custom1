// swift-tools-version: 5.9
import PackageDescription

// NOOP's library target, unmodified. WhoopStore's schema refers to its value types.
let package = Package(
    name: "OuraProtocol",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "OuraProtocol", targets: ["OuraProtocol"])],
    targets: [.target(name: "OuraProtocol")]
)
