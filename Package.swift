// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NotchBot",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "NotchBot", targets: ["NotchBot"]),
        .executable(name: "notchbot-resource", targets: ["ResourceCLI"])
    ],
    targets: [
        .target(name: "ResourceCore", path: "ResourceCore"),
        .executableTarget(
            name: "NotchBot",
            dependencies: ["ResourceCore"],
            path: "NotchBot",
            exclude: ["Info.plist", "Resources"]
        ),
        .executableTarget(name: "ResourceCLI", dependencies: ["ResourceCore"], path: "ResourceCLI"),
        .testTarget(name: "UpdateTests", dependencies: ["NotchBot", "ResourceCore"], path: "Tests/UpdateTests"),
        .testTarget(name: "ResourceCoreTests", dependencies: ["ResourceCore"], path: "Tests/ResourceCoreTests")
    ]
)
