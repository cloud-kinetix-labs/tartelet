// swift-tools-version: 5.10
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "SSH",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "SSHData", targets: [
            "SSHData"
        ]),
        .library(name: "SSHDomain", targets: [
            "SSHDomain"
        ])
    ],
    dependencies: [
        .package(path: "../Logging"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.64.0"),
        .package(url: "https://github.com/orlandos-nl/Citadel", .upToNextMinor(from: "0.7.5"))
    ],
    targets: [
        .target(name: "SSHData", dependencies: [
            "SSHDomain",
            "Citadel",
            .product(name: "NIO", package: "swift-nio"),
            .product(name: "LoggingDomain", package: "Logging")
        ]),
        .target(name: "SSHDomain"),
        .testTarget(name: "SSHDataTests", dependencies: [
            "SSHData",
            .product(name: "NIO", package: "swift-nio"),
            .product(name: "LoggingDomain", package: "Logging")
        ])
    ]
)
