@testable import ControlDomain
import ControlProtocol
import Foundation
import XCTest

/// The traits a project folder shows, read from its files and nothing else.
final class ProjectTraitsTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "project-traits-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String, to path: String) throws {
        let url = folder.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func testEntitlementsUsageStringsImportsAndReleaseToolsEachShowTheirTrait() throws {
        try write("<key>com.apple.security.virtualization</key>", to: "App/App.entitlements")
        try write("import CoreBluetooth\nimport Metal", to: "Sources/Radio.swift")
        try write("<key>NSCameraUsageDescription</key><key>NSMicrophoneUsageDescription</key>", to: "App/Info.plist")
        try write("xcrun notarytool submit build.zip", to: "scripts/release.sh")
        let reading = try ProjectTraits.read(at: folder.path(percentEncoded: false))
        XCTAssertEqual(reading.traits, [.hypervisor, .bluetooth, .gpu, .camera, .microphone, .keychain])
        XCTAssertEqual(reading.evidence.first, "hypervisor: App/App.entitlements", "the first file that showed each trait, in a fixed order")
        XCTAssertEqual(reading.evidence.count, 6)
    }

    func testAFolderWithNothingToShowHasNoTraits() throws {
        try write("print(\"hello\")", to: "Sources/main.swift")
        XCTAssertEqual(try ProjectTraits.read(at: folder.path(percentEncoded: false)), ProjectTraits.Reading(traits: [], evidence: []))
    }

    func testTestsAndBuildFoldersAreNotEvidence() throws {
        try write("import CoreBluetooth", to: "Tests/RadioTests.swift")
        try write("import CoreBluetooth", to: ".build/Radio.swift")
        try write("import CoreBluetooth", to: "node_modules/pkg/Radio.swift")
        XCTAssertTrue(try ProjectTraits.read(at: folder.path(percentEncoded: false)).traits.isEmpty)
    }

    func testAMissingFolderOrAFileIsRefused() throws {
        XCTAssertThrowsError(try ProjectTraits.read(at: folder.appending(path: "nope").path(percentEncoded: false)))
        try write("x", to: "file.swift")
        XCTAssertThrowsError(try ProjectTraits.read(at: folder.appending(path: "file.swift").path(percentEncoded: false)))
    }
}
