// swift-tools-version:6.2
import PackageDescription
let package = Package(name: "Timbre", platforms: [.macOS(.v26), .iOS(.v26)], products: [
 // For the iPhone remote's Xcode project.
 .library(name: "TimbreRemoteKit", targets: ["TimbreRemoteKit"]),
 .library(name: "TimbreDesign", targets: ["TimbreDesign"]),
], targets: [
 .target(name: "TimbreDesign"),
 .target(name: "TimbreRemoteKit"),
 // Timbre ↔ Timbre for Safari; the extension's handler compiles the same file (Safari/build.command).
 .target(name: "TimbreWebLink"),
 .target(name: "AirPodsKit", linkerSettings: [.linkedFramework("IOBluetooth"), .linkedFramework("CoreBluetooth")]),
 .target(name: "SonyHeadphonesKit", dependencies: ["AirPodsKit"], linkerSettings: [.linkedFramework("IOBluetooth")]),
 .target(name: "SignalsmithBridge",
         cxxSettings: [.headerSearchPath("vendor"), .define("SIGNALSMITH_USE_ACCELERATE")],
         linkerSettings: [.linkedFramework("Accelerate")]),
 .target(name: "TimbreAudio", dependencies: ["SignalsmithBridge"]),
 .executableTarget(name: "TimbreHelper", dependencies: ["TimbreRemoteKit"]),
 .executableTarget(name: "Timbre", dependencies: ["SonyHeadphonesKit", "AirPodsKit", "TimbreAudio", "TimbreDesign", "TimbreRemoteKit", "TimbreWebLink"], resources: [.process("Resources")]),
 .testTarget(name: "ProtocolTests", dependencies: ["SonyHeadphonesKit", "AirPodsKit"]),
 .testTarget(name: "AudioTests", dependencies: ["TimbreAudio"]),
 .testTarget(name: "RemoteTests", dependencies: ["TimbreRemoteKit"]),
 .testTarget(name: "WebLinkTests", dependencies: ["TimbreWebLink"]),
 // The Mac app's own logic: labels, formatting and values from saved settings or other apps.
 .testTarget(name: "AppTests", dependencies: ["Timbre", "SonyHeadphonesKit", "TimbreAudio", "TimbreRemoteKit"])
], cxxLanguageStandard: .cxx17)
