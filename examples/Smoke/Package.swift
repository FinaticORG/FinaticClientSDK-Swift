// swift-tools-version:6.0
// Smoke test against the Prism mock (mock/run.sh client). CI runs it.
import PackageDescription

let package = Package(
    name: "Smoke",
    platforms: [.macOS(.v13)],
    dependencies: [.package(path: "../..")],
    targets: [
        .executableTarget(name: "Smoke", dependencies: [.product(name: "FinaticClient", package: "FinaticClientSDK-Swift")]),
    ]
)
