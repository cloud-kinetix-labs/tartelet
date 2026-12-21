import Foundation
import GitHubData
import GitHubDomain
import Keychain
import LoggingDomain
import Security
import XCTest

/// Drives the real Keychain from an unsigned test process, which holds no keychain entitlements, like a build signed
/// without a provisioning profile. Each test has its own service name and its own legacy key tag, and no access group,
/// so it can reach nothing but the items it creates: never an item of the installed app, whatever its group.
final class KeychainGitHubCredentialsStoreTests: XCTestCase {
    private static let privateKeyAccount = "github.credentials.privateKey"

    private let serviceName = "Tartelet GitHub Account Tests \(UUID().uuidString)"
    private let legacyKeyTag = "tartelet.tests.legacy-key.\(UUID().uuidString)"
    private let keychain = Keychain(logger: SilentLogger())
    private lazy var store = makeStore()

    override func setUpWithError() throws {
        try XCTSkipUnless(Self.defaultKeychainIsUnlocked(), "needs an unlocked default keychain")
        addTeardownBlock {
            self.store.setPrivateKey(nil)
            self.store.setAppID(nil)
        }
    }

    func testStoresReadsAndClearsTheAppKey() throws {
        let pem = try PrivateKeyFixture.pem()
        XCTAssertNil(store.privateKey)

        store.setPrivateKey(pem)
        XCTAssertEqual(store.privateKey, pem, "the key that was stored is the key that is read")

        store.setPrivateKey(nil)
        XCTAssertNil(store.privateKey, "clearing leaves no key")
    }

    func testAKeyStoredByOneStoreIsReadByAnother() throws {
        let pem = try PrivateKeyFixture.pem()
        store.setPrivateKey(pem)

        let other = makeStore()

        XCTAssertEqual(other.privateKey, pem)
    }

    func testTheKeyIsAGenericPasswordItemLikeTheOtherSecrets() throws {
        let pem = try PrivateKeyFixture.pem()
        store.setPrivateKey(pem)

        let password: Data? = keychain.password(forAccount: Self.privateKeyAccount, belongingToService: serviceName)

        XCTAssertEqual(password, pem)
    }

    func testTheStoredKeyStillSignsTheAppJWT() throws {
        store.setPrivateKey(try PrivateKeyFixture.pem())

        let key = try XCTUnwrap(store.privateKey)

        XCTAssertNoThrow(try GitHubJWTTokenFactory.makeJWTToken(privateKey: key, appID: "1"))
    }

    func testReplacingTheKeyKeepsOnlyTheNewOne() throws {
        let first = try PrivateKeyFixture.pem()
        var second = try PrivateKeyFixture.pem()
        while second == first {
            second = try PrivateKeyFixture.pem()
        }
        store.setPrivateKey(first)

        store.setPrivateKey(second)

        XCTAssertEqual(store.privateKey, second)
    }

    func testTextThatIsNotAnRSAKeyIsNotStored() {
        store.setPrivateKey(Data("not a key".utf8))

        XCTAssertNil(store.privateKey)
    }

    func testAPKCS8KeyIsStoredLikeAnyOtherFormTheSignerAccepts() throws {
        let pkcs8 = try PrivateKeyFixture.pkcs8PEM()
        XCTAssertTrue(PrivateKeyFixture.signs(pkcs8), "the fixture is a form the JWT signer accepts")

        store.setPrivateKey(pkcs8)

        XCTAssertEqual(store.privateKey, pkcs8)
    }

    func testAKeyTheSignerRefusesLeavesTheStoredKeyAlone() throws {
        let pem = try PrivateKeyFixture.pem()
        let refused = PrivateKeyFixture.crlf(try PrivateKeyFixture.pem())
        XCTAssertFalse(PrivateKeyFixture.signs(refused), "the fixture is a form the JWT signer refuses")
        store.setPrivateKey(pem)

        store.setPrivateKey(refused)
        XCTAssertEqual(store.privateKey, pem, "a PEM the signer refuses")
        store.setPrivateKey(Data("not a key".utf8))
        XCTAssertEqual(store.privateKey, pem, "text that is not a key")
        store.setPrivateKey(Data())
        XCTAssertEqual(store.privateKey, pem, "empty data")
    }

    func testAKeyDoesNotDisturbTheAppID() throws {
        store.setAppID("12345")

        store.setPrivateKey(try PrivateKeyFixture.pem())
        store.setPrivateKey(nil)

        XCTAssertEqual(store.appId, "12345")
    }
}

private extension KeychainGitHubCredentialsStoreTests {
    func makeStore() -> KeychainGitHubCredentialsStore {
        KeychainGitHubCredentialsStore(keychain: keychain, serviceName: serviceName, legacyKeyTag: legacyKeyTag)
    }

    static func defaultKeychainIsUnlocked() -> Bool {
        var status: SecKeychainStatus = 0
        return SecKeychainGetStatus(nil, &status) == errSecSuccess && status & UInt32(kSecUnlockStateStatus) != 0
    }
}

private struct SilentLogger: Logger {
    func info(_ message: String) {}
    func error(_ message: String) {}
}
