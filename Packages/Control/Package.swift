// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "Control",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ControlProtocol", targets: [
            "ControlProtocol"
        ]),
        .library(name: "ControlClient", targets: [
            "ControlClient"
        ]),
        .library(name: "ControlData", targets: [
            "ControlData"
        ]),
        .library(name: "ControlDomain", targets: [
            "ControlDomain"
        ])
    ],
    dependencies: [
        .package(path: "../GitHub"),
        .package(path: "../History"),
        .package(path: "../Logging"),
        .package(path: "../Settings"),
        .package(path: "../VirtualMachine")
    ],
    targets: [
        .target(name: "ControlProtocol"),
        .target(name: "ControlClient", dependencies: [
            "ControlProtocol"
        ]),
        .target(name: "ControlData", dependencies: [
            "ControlProtocol",
            .product(name: "LoggingDomain", package: "Logging")
        ]),
        .target(name: "ControlDomain", dependencies: [
            "ControlProtocol",
            .product(name: "GitHubDomain", package: "GitHub"),
            .product(name: "HistoryDomain", package: "History"),
            .product(name: "SettingsDomain", package: "Settings"),
            .product(name: "VirtualMachineDomain", package: "VirtualMachine")
        ]),
        .testTarget(name: "ControlTests", dependencies: [
            "ControlClient",
            "ControlData",
            "ControlDomain",
            "ControlProtocol",
            .product(name: "GitHubDomain", package: "GitHub"),
            .product(name: "HistoryData", package: "History"),
            .product(name: "HistoryDomain", package: "History"),
            .product(name: "LoggingDomain", package: "Logging"),
            .product(name: "SettingsData", package: "Settings"),
            .product(name: "SettingsTestSupport", package: "Settings"),
            .product(name: "SettingsDomain", package: "Settings"),
            .product(name: "VirtualMachineData", package: "VirtualMachine"),
            .product(name: "VirtualMachineDomain", package: "VirtualMachine"),
            .product(name: "VirtualMachineTestSupport", package: "VirtualMachine")
        ])
    ]
)
