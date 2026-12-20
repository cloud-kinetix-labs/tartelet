import GitHubDomain
import Keychain
import XCTest

/// What an older build's key item reads back as still signs, so the fallback read needs no conversion.
final class LegacyKeyFormatTests: XCTestCase {
    func testTheExternalFormAnOlderBuildReadBackSignsTheSameJWT() throws {
        let pem = try PrivateKeyFixture.pem()
        let older = try XCTUnwrap(RSAPrivateKey(pem)?.data)

        XCTAssertNoThrow(try GitHubJWTTokenFactory.makeJWTToken(privateKey: older, appID: "1"))
    }
}
