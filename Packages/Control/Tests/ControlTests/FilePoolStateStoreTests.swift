@testable import ControlDomain
import Foundation
import VirtualMachineDomain
import XCTest

final class FilePoolStateStoreTests: XCTestCase {
    private var root: URL?

    override func tearDownWithError() throws {
        if let root {
            try? FileManager.default.removeItem(at: root)
        }
        try super.tearDownWithError()
    }

    func testSaveWritesPrivateFileInPrivateFolder() throws {
        let fileURL = try makeRoot().appending(path: "PoolState/pool-state.json")

        FilePoolStateStore(fileURL: fileURL).save(PoolIntent(macOS: true, linux: false))

        XCTAssertEqual(try mode(fileURL), 0o600)
        XCTAssertEqual(try mode(fileURL.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(FilePoolStateStore(fileURL: fileURL).load(), PoolIntent(macOS: true, linux: false))
    }

    func testRewriteRestoresPrivateModes() throws {
        let fileURL = try makeRoot().appending(path: "PoolState/pool-state.json")
        let store = FilePoolStateStore(fileURL: fileURL)
        store.save(PoolIntent(macOS: true, linux: false))
        let folder = fileURL.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path(percentEncoded: false))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path(percentEncoded: false))

        store.save(PoolIntent(macOS: true, linux: true))

        XCTAssertEqual(try mode(fileURL), 0o600, "an atomic rewrite must not leave the replacement file world-readable")
        XCTAssertEqual(try mode(folder), 0o700, "a folder an earlier build created with default modes is tightened")
        XCTAssertEqual(FilePoolStateStore(fileURL: fileURL).load(), PoolIntent(macOS: true, linux: true))
    }

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "pool-state-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        root = url
        return url
    }

    private func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))[.posixPermissions] as? Int
    }
}
