import SSHData
import SSHDomain
import VirtualMachineDomain

/// SSH readiness for `vm wait --ssh`: connect with the guest login Tartelet already has, then close. The login is never logged.
struct AppGuestSSHProbe: GuestSSHProbe {
    let client: CitadelSSHClient

    func answers(host: String, username: String, password: String) async -> Bool {
        do {
            let connection = try await client.connect(host: host, username: username, password: password)
            try? await connection.close()
            return true
        } catch {
            return false
        }
    }
}
