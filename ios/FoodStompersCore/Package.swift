// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FoodStompersCore",
    // macOS is declared only so `swift test` on a Mac gets a deployment
    // target new enough for Combine (`@Published` in FoodLogOutbox);
    // the shipped app is iOS-only.
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "FoodStompersCore", targets: ["FoodStompersCore"]),
    ],
    targets: [
        .target(name: "FoodStompersCore"),
        .testTarget(name: "FoodStompersCoreTests", dependencies: ["FoodStompersCore"]),
    ]
)
