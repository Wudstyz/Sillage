// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Sillage",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .executable(name: "Sillage", targets: ["SillageApp"]),
        .library(name: "SillageCore", targets: ["SillageCore"]),
    ],
    targets: [
        // Cœur sans interface : modèle, calculs de la journée, stockage.
        .target(name: "SillageCore"),
        // Application SwiftUI.
        .executableTarget(name: "SillageApp", dependencies: ["SillageCore"]),
        .testTarget(name: "SillageCoreTests", dependencies: ["SillageCore"]),
    ]
)
