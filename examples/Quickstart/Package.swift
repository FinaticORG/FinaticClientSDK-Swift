// swift-tools-version:6.0
// iOS consumer example: SwiftUI view that starts a session with a token from
// your backend and opens Connect in ASWebAuthenticationSession. CI builds it
// for the iOS Simulator.
import PackageDescription

let package = Package(
    name: "Quickstart",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "Quickstart", targets: ["Quickstart"])],
    dependencies: [.package(path: "../..")],
    targets: [
        .target(name: "Quickstart", dependencies: [.product(name: "FinaticClient", package: "FinaticClientSDK-Swift")]),
    ]
)
