// swift-tools-version:6.0
import PackageDescription

let package = Package(
  name: "Ballast",
  platforms: [.macOS(.v15)],
  products: [
    .executable(name: "Ballast", targets: ["Ballast"])
  ],
  targets: [
    .target(name: "BallastCore"),
    .executableTarget(name: "Ballast", dependencies: ["BallastCore"]),
    .testTarget(
      name: "BallastCoreTests", dependencies: ["BallastCore"], resources: [.copy("Fixtures")]),
  ]
)
