// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "FreeRing",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "FreeRingProtocol",
            targets: ["FreeRingProtocol"]
        ),
        .library(
            name: "FreeRingCore",
            targets: ["FreeRingCore"]
        )
    ],
    targets: [
        .target(
            name: "FreeRingProtocol",
            path: "Sources/FreeRingProtocol",
            linkerSettings: [
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "FreeRingCore",
            dependencies: ["FreeRingProtocol"],
            path: "Sources/FreeRingCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedLibrary("z"),
                .linkedFramework("Security")
            ]
        ),
        .testTarget(
            name: "FreeRingTests",
            dependencies: ["FreeRingProtocol", "FreeRingCore"],
            path: "Tests/FreeRingTests",
            exclude: ["Info.plist"]
        )
    ]
)
