// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Xphone",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "XphoneCore", targets: ["XphoneCore"])],
    targets: [
        .target(name: "XphoneCore"),
        .executableTarget(name: "xphone", dependencies: ["XphoneCore"]),
        .testTarget(name: "XphoneCoreTests", dependencies: ["XphoneCore"]),
    ]
)
