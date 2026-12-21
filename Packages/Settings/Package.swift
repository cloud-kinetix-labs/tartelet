// swift-tools-version: 5.10
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "Settings",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SettingsTestSupport", targets: ["SettingsTestSupport"]),
        .library(name: "SettingsData", targets: [
            "SettingsData"
        ]),
        .library(name: "SettingsDomain", targets: [
            "SettingsDomain"
        ]),
        .library(name: "SettingsUI", targets: [
            "SettingsUI"
        ])
    ],
    dependencies: [
        .package(path: "../GitHub"),
        .package(path: "../History"),
        .package(path: "../Logging"),
        .package(path: "../VirtualMachine")
    ],
    targets: [
        .target(name: "SettingsTestSupport"),
        .target(name: "SettingsData", dependencies: [
            "SettingsDomain",
            .product(name: "GitHubDomain", package: "GitHub")
        ]),
        .target(name: "SettingsDomain", dependencies: [
            .product(name: "GitHubDomain", package: "GitHub"),
            .product(name: "VirtualMachineDomain", package: "VirtualMachine")
        ], resources: [
            .process("Internal/Localizable.strings")
        ]),
        .target(name: "SettingsUI", dependencies: [
            "SettingsDomain",
            .product(name: "GitHubDomain", package: "GitHub"),
            .product(name: "HistoryDomain", package: "History"),
            .product(name: "HistoryUI", package: "History"),
            .product(name: "LoggingDomain", package: "Logging"),
            .product(name: "VirtualMachineDomain", package: "VirtualMachine")
        ], resources: [
            .process("Internal/Localizable.strings")
        ]),
        .testTarget(name: "SettingsUITests", dependencies: [
            "SettingsTestSupport",
            "SettingsData",
            "SettingsUI",
            .product(name: "VirtualMachineTestSupport", package: "VirtualMachine"),
            .product(name: "GitHubDomain", package: "GitHub"),
            .product(name: "HistoryDomain", package: "History"),
            .product(name: "LoggingDomain", package: "Logging"),
            .product(name: "VirtualMachineDomain", package: "VirtualMachine")
        ]),
        .testTarget(name: "SettingsDataTests", dependencies: [
            "SettingsTestSupport",
            "SettingsData",
            "SettingsDomain",
            .product(name: "VirtualMachineDomain", package: "VirtualMachine")
        ])
    ]
)
