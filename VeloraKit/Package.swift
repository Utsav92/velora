// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "VeloraKit",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "VeloraUI", targets: ["VeloraUI"])],
    targets: [
        .target(name: "VeloraCore"),
        .target(name: "VeloraEngine", dependencies: ["VeloraCore"], resources: [.copy("Shaders")]),
        .target(name: "VeloraUI", dependencies: ["VeloraCore", "VeloraEngine"]),
        .testTarget(name: "VeloraCoreTests", dependencies: ["VeloraCore"]),
        .testTarget(name: "VeloraEngineTests", dependencies: ["VeloraEngine"]),
    ]
)
