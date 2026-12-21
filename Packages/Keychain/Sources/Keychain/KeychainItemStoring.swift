import Foundation

/// What a credentials store needs from the Keychain, so a store can be driven by a stand-in that holds its items in memory.
public protocol KeychainItemStoring {
    func setPassword(_ password: Data, forAccount account: String, belongingToService service: String) -> Bool
    func setPassword(_ password: String, forAccount account: String, belongingToService service: String) -> Bool
    func password(forAccount account: String, belongingToService service: String) -> Data?
    func password(forAccount account: String, belongingToService service: String) -> String?
    func removePassword(forAccount account: String, belongingToService service: String)
    func key(withTag tag: String) -> RSAPrivateKey?
    func removeKey(withTag tag: String)
}

extension Keychain: KeychainItemStoring {}
