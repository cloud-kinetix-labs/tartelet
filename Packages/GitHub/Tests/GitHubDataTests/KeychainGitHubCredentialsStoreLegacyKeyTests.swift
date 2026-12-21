import Foundation
import GitHubData
import GitHubDomain
import Keychain
import XCTest

/// The old key item cannot be created without a keychain entitlement, so these drive the store with a Keychain that
/// holds its items in memory.
final class KeychainGitHubCredentialsStoreLegacyKeyTests: XCTestCase {
    private static let service = "Tartelet GitHub Account"
    private static let account = "github.credentials.privateKey"
    private static let tag = "unit-test-legacy-tag"

    private let keychain = InMemoryKeychain()
    private lazy var store = KeychainGitHubCredentialsStore(
        keychain: keychain, serviceName: Self.service, legacyKeyTag: Self.tag
    )

    func testAnOlderBuildsKeyItemIsReadWhenThereIsNoPasswordItem() throws {
        let older = try XCTUnwrap(RSAPrivateKey(try PrivateKeyFixture.pem()))
        keychain.keys[Self.tag] = older

        let key = try XCTUnwrap(store.privateKey)

        XCTAssertEqual(key, older.data)
        XCTAssertTrue(PrivateKeyFixture.signs(key), "the form an older build read back signs, so it needs no conversion")
    }

    func testThePasswordItemWinsOverAnOlderKeyItem() throws {
        let pem = try PrivateKeyFixture.pem()
        keychain.passwords[Self.id] = pem
        keychain.keys[Self.tag] = try XCTUnwrap(RSAPrivateKey(try PrivateKeyFixture.pem()))

        XCTAssertEqual(store.privateKey, pem)
    }

    func testStoringTheKeyRemovesTheOlderKeyItem() throws {
        keychain.keys[Self.tag] = try XCTUnwrap(RSAPrivateKey(try PrivateKeyFixture.pem()))
        let pem = try PrivateKeyFixture.pem()

        store.setPrivateKey(pem)

        XCTAssertEqual(keychain.passwords[Self.id], pem)
        XCTAssertNil(keychain.keys[Self.tag])
        XCTAssertEqual(store.privateKey, pem)
    }

    func testAFailedWriteKeepsWhatWasStoredAndTheOlderKeyItem() throws {
        let stored = try PrivateKeyFixture.pem()
        keychain.passwords[Self.id] = stored
        keychain.keys[Self.tag] = try XCTUnwrap(RSAPrivateKey(try PrivateKeyFixture.pem()))
        keychain.failsPasswordWrites = true

        store.setPrivateKey(try PrivateKeyFixture.pem())

        XCTAssertEqual(keychain.passwords[Self.id], stored)
        XCTAssertNotNil(keychain.keys[Self.tag])
        XCTAssertEqual(store.privateKey, stored)
    }

    func testAKeyTheSignerRefusesLeavesBothItemsAlone() throws {
        let stored = try PrivateKeyFixture.pem()
        keychain.passwords[Self.id] = stored
        keychain.keys[Self.tag] = try XCTUnwrap(RSAPrivateKey(try PrivateKeyFixture.pem()))

        store.setPrivateKey(Data("not a key".utf8))

        XCTAssertEqual(keychain.passwords[Self.id], stored)
        XCTAssertNotNil(keychain.keys[Self.tag])
    }

    func testClearingRemovesBothItems() throws {
        keychain.passwords[Self.id] = try PrivateKeyFixture.pem()
        keychain.keys[Self.tag] = try XCTUnwrap(RSAPrivateKey(try PrivateKeyFixture.pem()))

        store.setPrivateKey(nil)

        XCTAssertNil(keychain.passwords[Self.id])
        XCTAssertNil(keychain.keys[Self.tag])
        XCTAssertNil(store.privateKey)
    }

    func testTheStoreTouchesOnlyTheLegacyTagItWasGiven() throws {
        store.setPrivateKey(try PrivateKeyFixture.pem())
        _ = store.privateKey
        store.setPrivateKey(nil)

        XCTAssertFalse(keychain.touchedKeyTags.isEmpty)
        XCTAssertEqual(Set(keychain.touchedKeyTags), [Self.tag])
    }

    func testTheInstalledAppKeepsTheTagOlderBuildsUsed() {
        let installed = KeychainGitHubCredentialsStore(keychain: keychain, serviceName: Self.service)

        _ = installed.privateKey

        XCTAssertEqual(keychain.touchedKeyTags, ["github.credentials.privateKey"])
    }

    private static let id = "\(service)|\(account)"
}

private final class InMemoryKeychain: KeychainItemStoring {
    var passwords: [String: Data] = [:]
    var keys: [String: RSAPrivateKey] = [:]
    var failsPasswordWrites = false
    private(set) var touchedKeyTags: [String] = []

    func setPassword(_ password: Data, forAccount account: String, belongingToService service: String) -> Bool {
        guard !failsPasswordWrites else {
            return false
        }
        passwords["\(service)|\(account)"] = password
        return true
    }

    func setPassword(_ password: String, forAccount account: String, belongingToService service: String) -> Bool {
        setPassword(Data(password.utf8), forAccount: account, belongingToService: service)
    }

    func password(forAccount account: String, belongingToService service: String) -> Data? {
        passwords["\(service)|\(account)"]
    }

    func password(forAccount account: String, belongingToService service: String) -> String? {
        passwords["\(service)|\(account)"].flatMap { String(data: $0, encoding: .utf8) }
    }

    func removePassword(forAccount account: String, belongingToService service: String) {
        passwords["\(service)|\(account)"] = nil
    }

    func key(withTag tag: String) -> RSAPrivateKey? {
        touchedKeyTags.append(tag)
        return keys[tag]
    }

    func removeKey(withTag tag: String) {
        touchedKeyTags.append(tag)
        keys[tag] = nil
    }
}
