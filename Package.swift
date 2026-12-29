// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "MarkerPlayer",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "MarkerPlayer", targets: ["MarkerPlayer"]),
        .executable(name: "MarkerCoreChecks", targets: ["MarkerCoreChecks"])
    ],
    targets: [
        .target(name: "MarkerCore"),
        .executableTarget(name: "MarkerPlayer", dependencies: ["MarkerCore"]),
        .executableTarget(name: "MarkerCoreChecks", dependencies: ["MarkerCore"])
    ],
    swiftLanguageModes: [.v5]
)
