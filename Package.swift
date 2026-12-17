// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "VelymyCapture",
  defaultLocalization: "en",
  platforms: [.iOS("16.4")],
  products: [.library(name: "VelymyCapture", targets: ["VelymyCapture"])],
  targets: [
    .binaryTarget(
      name: "VelymyCaptureCameraCore",
      path: "Frameworks/VelymyCaptureCameraCore.xcframework"
    ),
    .target(
      name: "VelymyCapture",
      dependencies: ["VelymyCaptureCameraCore"],
      path: "capture-swift/Sources/VelymyCapture",
      resources: [.process("Resources")]
    ),
  ]
)
