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

    func testAFolderThatCannotBeListedIsRefusedNotReadAsEmpty() throws {
        try write("import CoreBluetooth", to: "Sources/Radio.swift")
        let path = folder.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        XCTAssertThrowsError(try ProjectTraits.read(at: path), "an unreadable folder is not a project with no traits")
    }

    func testASubfolderThatCannotBeListedIsSaidSoInTheNotes() throws {
        try write("import CoreBluetooth", to: "Sources/Radio.swift")
        try write("x", to: "Hidden/file.swift")
        let hidden = folder.appending(path: "Hidden").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: hidden)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hidden) }
        let reading = try ProjectTraits.read(at: folder.path(percentEncoded: false))
        XCTAssertEqual(reading.traits, [.bluetooth])
        XCTAssertTrue(reading.notes.contains { $0.contains("could not be read") && $0.contains("--needs") }, "\(reading.notes)")
    }

    func testADeclaredSigningTeamIsSigningWithKeysInTheHostsKeychainButAnAdHocBuildIsNot() throws {
        try write("DEVELOPMENT_TEAM = ABCDE12345\n", to: "xcconfigs/General.xcconfig")
        XCTAssertEqual(try ProjectTraits.read(at: folder.path(percentEncoded: false)).traits, [.keychain])
        XCTAssertEqual(try ProjectTraits.read(at: folder.path(percentEncoded: false)).evidence, ["keychain: xcconfigs/General.xcconfig"])
        try FileManager.default.removeItem(at: folder.appending(path: "xcconfigs"))
        try write("xcodebuild CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= build", to: "scripts/build.sh")
        XCTAssertTrue(try ProjectTraits.read(at: folder.path(percentEncoded: false)).traits.isEmpty, "an ad hoc build needs no keychain")
        try write("settings:\n  DEVELOPMENT_TEAM: ABCDE12345\n", to: "project.yml")
        XCTAssertEqual(try ProjectTraits.read(at: folder.path(percentEncoded: false)).traits, [.keychain])
    }

    func testAQuotedSigningTeamInAProjectFileIsAlsoTheKeychain() throws {
        try write("\t\t\t\tDEVELOPMENT_TEAM = \"ABCDE12345\";\n", to: "App.xcodeproj/project.pbxproj")
        XCTAssertEqual(try ProjectTraits.read(at: folder.path(percentEncoded: false)).traits, [.keychain])
    }
}
