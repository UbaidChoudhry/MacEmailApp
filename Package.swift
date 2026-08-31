// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "MacEmailApp",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "MacEmailApp", targets: ["MacEmailApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/openid/AppAuth-iOS.git", from: "3.0.0")
    ],
    targets: [
        .executableTarget(
            name: "MacEmailApp",
            dependencies: [
                .product(name: "AppAuth", package: "AppAuth-iOS")
            ]
        ),
        .testTarget(
            name: "MacEmailAppTests",
            dependencies: ["MacEmailApp"]
        )
    ]
)
