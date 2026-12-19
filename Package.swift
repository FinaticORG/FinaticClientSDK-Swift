// swift-tools-version:6.0

import PackageDescription

let package = Package(
    name: "FinaticClient",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
        .tvOS(.v16),
        .watchOS(.v9),
    ],
    products: [
        .library(name: "FinaticClient", targets: ["FinaticClient"]),
    ],
    targets: [
        .target(name: "FinaticClient", path: "Sources/FinaticClient"),
        .testTarget(name: "FinaticClientTests", dependencies: ["FinaticClient"], path: "Tests/FinaticClientTests", exclude: ["conformance"]),
    ],
    swiftLanguageModes: [.v6]
)
