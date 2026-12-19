import Foundation

/// A Mac that `--host` may name: the destination `ssh` takes and, unless the command is on that Mac's path over ssh,
/// how it is run there.
public struct ControlHost: Decodable, Equatable, Sendable {
    /// The destination as `ssh` takes it, such as `user@host`.
    public var ssh: String
    /// The `tartelet` command as the other Mac's shell reads it; `tartelet` when not given.
    public var tartelet: String

    enum CodingKeys: String, CodingKey {
        case ssh
        case tartelet
    }

    public init(ssh: String, tartelet: String = "tartelet") {
        self.ssh = ssh
        self.tartelet = tartelet
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ssh = try container.decode(String.self, forKey: .ssh)
        tartelet = try container.decodeIfPresent(String.self, forKey: .tartelet) ?? "tartelet"
        guard !ssh.isEmpty, !tartelet.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "a Mac needs an \"ssh\" destination"))
        }
    }
}

/// The Macs `--host` may name, by name.
public struct ControlHosts: Decodable, Equatable, Sendable {
    public var hosts: [String: ControlHost]

    public init(hosts: [String: ControlHost]) {
        self.hosts = hosts
    }

    /// A file that does not exist names no Mac.
    public init(contentsOf url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            hosts = [:]
            return
        }
        self = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }
}
