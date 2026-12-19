/// Asks whether SSH answers in a guest. The login is used only to connect; it is never returned.
public protocol GuestSSHProbe: Sendable {
    func answers(host: String, username: String, password: String) async -> Bool
}
