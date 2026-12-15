// swift-tools-version:6.0
import PackageDescription

let package = Package(
  name: "Ballast",
  platforms: [.macOS(.v15)],
  products: [
    .executable(name: "Ballast", targets: ["Ballast"])
  ],
  dependencies: [
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0")
  ],
  targets: [
    .target(name: "BallastCore"),
    .target(name: "BallastUpdates", dependencies: [.product(name: "Sparkle", package: "Sparkle")]),
    .executableTarget(name: "Ballast", dependencies: ["BallastCore", "BallastUpdates"]),
    .testTarget(name: "BallastTests", dependencies: ["Ballast"]),
    .testTarget(
      name: "BallastCoreTests", dependencies: ["BallastCore"], resources: [.copy("Fixtures")]),
    .testTarget(
      name: "BallastUpdateTests",
      dependencies: ["BallastUpdates", .product(name: "Sparkle", package: "Sparkle")]),
  ]
)
