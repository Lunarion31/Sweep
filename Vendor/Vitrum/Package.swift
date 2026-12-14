// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Vitrum",
    platforms: [.macOS(.v14)],
    products: [.library(name: "Vitrum", targets: ["Vitrum"])],
    targets: [.target(name: "Vitrum", resources: [.process("Optics.metal")])]
)
