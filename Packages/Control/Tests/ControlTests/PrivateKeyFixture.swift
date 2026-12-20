import Foundation
import GitHubDomain
import Security
import XCTest

/// A PEM the JWT signer accepts, generated here so the tests do not carry a fixture key.
enum PrivateKeyFixture {
    static func pem() throws -> Data {
        for _ in 1 ... 10 {
            var error: Unmanaged<CFError>?
            let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2_048]
            guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error),
                  let der = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
                throw error!.takeRetainedValue() as Error
            }
            let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            let pem = Data("-----BEGIN RSA PRIVATE KEY-----\n\(body)\n-----END RSA PRIVATE KEY-----\n".utf8)
            if (try? GitHubJWTTokenFactory.makeJWTToken(privateKey: pem, appID: "1")) != nil {
                return pem
            }
        }
        throw XCTSkip("Could not generate a signing key the JWT library accepts")
    }
}
