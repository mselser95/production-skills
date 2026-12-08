// swift-tools-version: 6.2
// The package of the iOS template. ZERO third-party packages: `dependencies` stays empty (the module check refuses the first one).
// Swift 6 language mode (strict concurrency is the default there), every warning an error, in every target.
import PackageDescription

let strict: [SwiftSetting] = [
  .treatAllWarnings(as: .error),
  .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
  name: "MobileSwift",
  platforms: [.iOS(.v17), .macOS(.v14)],
  products: [
    .library(name: "App", targets: ["App"])
  ],
  dependencies: [],
  targets: [
    .target(name: "Core", swiftSettings: strict),
    .target(name: "DesignTokens", swiftSettings: strict),
    .target(name: "Data", dependencies: ["Core"], swiftSettings: strict),
    .target(
      name: "Presentation", dependencies: ["Core", "Data", "DesignTokens"], swiftSettings: strict),
    .target(name: "App", dependencies: ["Presentation", "DesignTokens"], swiftSettings: strict),
    .testTarget(name: "CoreTests", dependencies: ["Core"], swiftSettings: strict),
    .testTarget(name: "DataTests", dependencies: ["Data", "Core"], swiftSettings: strict),
    .testTarget(
      name: "PresentationTests", dependencies: ["Presentation", "Core", "DesignTokens"],
      swiftSettings: strict),
    .testTarget(name: "DesignTokensTests", dependencies: ["DesignTokens"], swiftSettings: strict),
    .testTarget(name: "GuardTests", swiftSettings: strict),
  ],
  swiftLanguageModes: [.v6]
)
