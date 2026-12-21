import Foundation
import GitHubDomain
import VirtualMachineDomain

/// Replaces known secret values wherever they appear in exported text or event payloads.
struct SecretRedactor {
    let secrets: [String]

    init(ssh: [RunnerPool: VirtualMachineSSHCredentialsStore], gitHub: GitHubCredentialsStore) {
        var values: [String] = []
        for store in ssh.values {
            if let password = store.password, !password.isEmpty {
                values.append(password)
            }
        }
        if let key = gitHub.privateKey, let text = String(data: key, encoding: .utf8) {
            values += [text, text.trimmingCharacters(in: .whitespacesAndNewlines)].filter { !$0.isEmpty }
        }
        secrets = values.sorted { $0.count > $1.count }
    }

    func redact(_ text: String) -> String {
        var redacted = text
        for secret in secrets where !secret.isEmpty {
            redacted = redacted.replacingOccurrences(of: secret, with: "[redacted]")
        }
        return redacted
    }

    func redact(_ data: [String: String]) -> [String: String] {
        Dictionary(uniqueKeysWithValues: data.map { ($0.key, redact($0.value)) })
    }

    func redact(_ values: [String]) -> [String] {
        values.map(redact)
    }
}
