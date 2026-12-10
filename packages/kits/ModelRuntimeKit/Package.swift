// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "ModelRuntimeKit",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "ModelRuntimeKit", targets: ["ModelRuntimeKit"]),
        .library(name: "ModelRuntimeKitProviders", targets: ["ModelRuntimeKitProviders"]),
    ],
    dependencies: [.package(path: "../../libs/ContextDistillLib")],
    targets: [
        .target(name: "ModelRuntimeKit", path: "Sources/ModelRuntimeKit"),
        .target(name: "ModelRuntimeKitProviders", dependencies: ["ModelRuntimeKit", .product(name: "ContextDistillLib", package: "ContextDistillLib")], path: "Sources/ModelRuntimeKitProviders"),
        .testTarget(name: "ModelRuntimeKitTests", dependencies: ["ModelRuntimeKit", "ModelRuntimeKitProviders"], path: "Tests/ModelRuntimeKitTests"),
        .testTarget(name: "ModelRuntimeKitIntegrationTests", dependencies: ["ModelRuntimeKit", "ModelRuntimeKitProviders"], path: "Tests/Integration/ModelRuntimeKitIntegrationTests"),
    ])
