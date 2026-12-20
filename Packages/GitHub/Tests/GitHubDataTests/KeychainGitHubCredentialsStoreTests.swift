import Foundation
import GitHubData
import GitHubDomain
import Keychain
import LoggingDomain
import Security
import XCTest

/// Drives the real Keychain from an unsigned test process, which holds no keychain entitlements, like a build signed
/// without a provisioning profile. Each test uses its own service name, so nothing else in the keychain is touched.
final class KeychainGitHubCredentialsStoreTests: XCTestCase {
    private static let accessGroup = "566MC7D8D4.dk.shape.Tartelet"
    private static let privateKeyAccount = "github.credentials.privateKey"

    private let serviceName = "Tartelet GitHub Account Tests \(UUID().uuidString)"
    private let keychain = Keychain(logger: SilentLogger(), accessGroup: KeychainGitHubCredentialsStoreTests.accessGroup)
    private lazy var store = KeychainGitHubCredentialsStore(keychain: keychain, serviceName: serviceName)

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

        let other = KeychainGitHubCredentialsStore(keychain: keychain, serviceName: serviceName)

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

    func testAKeyDoesNotDisturbTheAppID() throws {
        store.setAppID("12345")

        store.setPrivateKey(try PrivateKeyFixture.pem())
        store.setPrivateKey(nil)

        XCTAssertEqual(store.appId, "12345")
    }
}

private extension KeychainGitHubCredentialsStoreTests {
    static func defaultKeychainIsUnlocked() -> Bool {
        var status: SecKeychainStatus = 0
        return SecKeychainGetStatus(nil, &status) == errSecSuccess && status & UInt32(kSecUnlockStateStatus) != 0
    }
}

private struct SilentLogger: Logger {
    func info(_ message: String) {}
    func error(_ message: String) {}
}
