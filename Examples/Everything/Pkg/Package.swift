// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Maths", // the "name"
    platforms: [.iOS(.v16), .macOS("13.0")],
    products: [.library(name: "Maths", targets: ["Maths"])],
    targets: [
        .target(name: "CPart"),
        .target(name: "Maths", dependencies: ["CPart"], swiftSettings: [.define("EXTRA"), .unsafeFlags(["-x"], .when(platforms: [.linux]))]),
        .testTarget(name: "MathsTests", dependencies: ["Maths"]),
    ]
)
