// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "VentraCore",
  platforms: [.macOS(.v14)],
  products: [
    .library(name: "VentraCore", targets: ["VentraCore"]),
    .executable(name: "ventra-cli", targets: ["ventra-cli"]),
  ],
  targets: [
    .target(name: "VentraCore", linkerSettings: [.linkedFramework("IOKit")]),
    .executableTarget(name: "ventra-cli", dependencies: ["VentraCore"]),
    .testTarget(name: "VentraCoreTests", dependencies: ["VentraCore"]),
  ],
  swiftLanguageModes: [.v6]
)
