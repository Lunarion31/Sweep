// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Sweep",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SweepApp", targets: ["SweepApp"]),
        .executable(name: "sweep", targets: ["sweep"]),
    ],
    dependencies: [.package(path: "Vendor/Vitrum")],
    targets: [
        .target(name: "SweepCore"),
        .testTarget(name: "SweepTests", dependencies: ["SweepCore", "SweepApp"]),
        .executableTarget(name: "SweepApp", dependencies: ["SweepCore", "Vitrum"]),
        .executableTarget(name: "sweep", dependencies: ["SweepCore"]),
    ]
)
