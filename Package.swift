// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Netlas",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Netlas", targets: ["Netlas"])
    ],
    targets: [
        .executableTarget(
            name: "Netlas",
            path: "Sources/Netlas"
        )
    ]
)
