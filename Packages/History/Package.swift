// swift-tools-version: 5.10
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "History",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HistoryData", targets: [
            "HistoryData"
        ]),
        .library(name: "HistoryDomain", targets: [
            "HistoryDomain"
        ]),
        .library(name: "HistoryUI", targets: [
            "HistoryUI"
        ])
    ],
    dependencies: [
        .package(path: "../GitHub"),
        .package(path: "../VirtualMachine")
    ],
    targets: [
        .target(name: "HistoryData", dependencies: [
            "HistoryDomain"
        ]),
        .target(name: "HistoryDomain", dependencies: [
            .product(name: "GitHubDomain", package: "GitHub"),
            .product(name: "VirtualMachineDomain", package: "VirtualMachine")
        ]),
        .target(name: "HistoryUI", dependencies: [
            "HistoryDomain",
            .product(name: "VirtualMachineDomain", package: "VirtualMachine")
        ]),
        .testTarget(name: "HistoryDomainTests", dependencies: [
            "HistoryDomain",
            .product(name: "GitHubDomain", package: "GitHub"),
            .product(name: "VirtualMachineDomain", package: "VirtualMachine")
        ], resources: [
            .copy("Fixtures")
        ]),
        .testTarget(name: "HistoryUITests", dependencies: [
            "HistoryDomain",
            "HistoryUI",
            .product(name: "GitHubDomain", package: "GitHub"),
            .product(name: "VirtualMachineDomain", package: "VirtualMachine")
        ]),
        .testTarget(name: "HistoryDataTests", dependencies: [
            "HistoryData",
            "HistoryDomain",
            .product(name: "VirtualMachineDomain", package: "VirtualMachine")
        ])
    ]
)
