// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Scuttle",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "ScuttleCore",
            targets: ["ScuttleCore"]
        ),
        .executable(
            name: "Scuttle",
            targets: ["ScuttleApp"]
        )
    ],
    targets: [
        .target(
            name: "ScuttleCore",
            path: "Sources/ScuttleCore",
            linkerSettings: [
                .linkedLibrary("proc")
            ]
        ),
        .executableTarget(
            name: "ScuttleApp",
            dependencies: ["ScuttleCore"],
            path: "Sources/ScuttleApp"
        ),
        .testTarget(
            name: "ScuttleCoreTests",
            dependencies: ["ScuttleCore"],
            path: "Tests/ScuttleCoreTests"
        )
    ]
)
