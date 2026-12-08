// swift-tools-version:6.2
// Test harness for the iPhone remote: a fake "Mac running Timbre" (see Sources/FakeMac/main.swift).
import PackageDescription
let package = Package(name: "FakeMac", platforms: [.macOS(.v26)],
  dependencies: [.package(name: "Timbre", path: "../..")],
  targets: [.executableTarget(name: "FakeMac", dependencies: [.product(name: "TimbreRemoteKit", package: "Timbre")])])
