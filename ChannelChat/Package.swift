// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChannelChat",
    platforms: [.iOS("18.0"), .macOS(.v14)],
    products: [.library(name: "ChatCore", targets: ["ChatCore"])],
    targets: [.target(name: "ChatCore"), .testTarget(name: "ChatCoreTests", dependencies: ["ChatCore"])]
)
