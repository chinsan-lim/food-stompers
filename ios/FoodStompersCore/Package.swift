// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FoodStompersCore",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "FoodStompersCore", targets: ["FoodStompersCore"]),
    ],
    targets: [
        .target(name: "FoodStompersCore"),
        .testTarget(name: "FoodStompersCoreTests", dependencies: ["FoodStompersCore"]),
    ]
)
