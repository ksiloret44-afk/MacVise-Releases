// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacVise",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MacVise", targets: ["MacVise"])
    ],
    targets: [
        .executableTarget(
            name: "MacVise",
            path: "Sources/MacVise"
        ),
        .testTarget(
            name: "MacViseTests",
            dependencies: ["MacVise"]
        ),
    ]
)
