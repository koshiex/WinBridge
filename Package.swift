// swift-tools-version: 5.10
import PackageDescription

let package = Package(
  name: "WinBridge",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "winbridge", targets: ["winbridge"]),
    .executable(name: "WinBridgeApp", targets: ["WinBridgeApp"]),
  ],
  targets: [
    .target(name: "WinBridgeCore"),
    .executableTarget(name: "winbridge", dependencies: ["WinBridgeCore"]),
    .executableTarget(name: "WinBridgeApp", dependencies: ["WinBridgeCore"]),
    .testTarget(name: "WinBridgeCoreTests", dependencies: ["WinBridgeCore"]),
  ]
)
