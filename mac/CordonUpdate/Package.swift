// swift-tools-version:6.0
// The update checks of the Mac app (docs/UPDATES.md): reading update.json, which redirects may be
// followed, and what a downloaded release must pass before it is installed. Used by the app and
// again, on its own, by its installer service. No dependency: CryptoKit, Security and Foundation
// only. Tested with `swift test`.
import PackageDescription

let package = Package(
    name: "CordonUpdate",
    platforms: [.macOS(.v14)],
    products: [.library(name: "CordonUpdate", targets: ["CordonUpdate"])],
    targets: [
        .target(name: "CordonUpdate"),
        .testTarget(name: "CordonUpdateTests", dependencies: ["CordonUpdate"]),
    ]
)
