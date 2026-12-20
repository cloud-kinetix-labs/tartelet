import Foundation
import GitHubDomain
import Security
import XCTest

/// Throwaway RSA keys in the PEM forms a GitHub App key can arrive in, so the app's JWT can be signed without any
/// real credential. The JWT library rejects a rare generated key, so keep only one it has signed with.
enum PrivateKeyFixture {
    /// PKCS#1, `BEGIN RSA PRIVATE KEY`, LF line ends: what GitHub hands out.
    static func pem() throws -> Data {
        pem(try pkcs1DER(), label: "RSA PRIVATE KEY")
    }

    /// The same kind of key wrapped as PKCS#8, `BEGIN PRIVATE KEY`.
    static func pkcs8PEM() throws -> Data {
        pem(pkcs8(try pkcs1DER()), label: "PRIVATE KEY")
    }

    static func crlf(_ pem: Data) -> Data {
        Data((String(bytes: pem, encoding: .utf8) ?? "").replacingOccurrences(of: "\n", with: "\r\n").utf8)
    }

    static func signs(_ key: Data) -> Bool {
        (try? GitHubJWTTokenFactory.makeJWTToken(privateKey: key, appID: "1")) != nil
    }

    private static func pkcs1DER() throws -> Data {
        for _ in 1 ... 10 {
            var error: Unmanaged<CFError>?
            let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2_048]
            guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error),
                  let der = SecKeyCopyExternalRepresentation(key, &error) as Data? else {
                throw error!.takeRetainedValue() as Error
            }
            if signs(pem(der, label: "RSA PRIVATE KEY")) {
                return der
            }
        }
        throw XCTSkip("Could not generate a signing key the JWT library accepts")
    }

    private static func pem(_ der: Data, label: String) -> Data {
        let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return Data("-----BEGIN \(label)-----\n\(body)\n-----END \(label)-----\n".utf8)
    }

    /// `SEQUENCE { INTEGER 0, SEQUENCE { rsaEncryption OID, NULL }, OCTET STRING { pkcs1 } }`.
    private static func pkcs8(_ pkcs1: Data) -> Data {
        let version = Data([0x02, 0x01, 0x00])
        let algorithm = Data([0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00])
        return tlv(0x30, version + algorithm + tlv(0x04, pkcs1))
    }

    private static func tlv(_ tag: UInt8, _ value: Data) -> Data {
        var length = Data()
        if value.count < 0x80 {
            length.append(UInt8(value.count))
        } else {
            var bytes: [UInt8] = []
            var remaining = value.count
            while remaining > 0 {
                bytes.insert(UInt8(remaining & 0xFF), at: 0)
                remaining >>= 8
            }
            length.append(0x80 | UInt8(bytes.count))
            length.append(contentsOf: bytes)
        }
        return Data([tag]) + length + value
    }
}
