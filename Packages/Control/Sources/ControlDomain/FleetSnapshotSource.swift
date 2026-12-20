import ControlProtocol
import Foundation
import HistoryDomain

/// A Mac named in the local hosts file.
public struct FleetHost: Equatable, Sendable {
    public var name: String
    public var ssh: String
    public var tartelet: String

    public init(name: String, ssh: String, tartelet: String) {
        self.name = name
        self.ssh = ssh
        self.tartelet = tartelet
    }
}

public enum FleetFetch: Error, Equatable, Sendable {
    case snapshot(AnalyticsSnapshot)
    case unreachable(String)
    case nonLocal
    case hostsFile(String)
}

/// Reads configured hosts and fetches each one's analytics snapshot on the local network.
public protocol FleetSnapshotSource: Sendable {
    func configuredHosts() async -> Result<[FleetHost], FleetFetch>
    func fetchSnapshot(from host: FleetHost) async -> FleetFetch
}

/// Hosts file plus ssh, the same path `--host` uses. Destinations outside the local network are refused unasked.
public final class SSHFleetSnapshotSource: FleetSnapshotSource, @unchecked Sendable {
    public var hostsFile: () -> URL
    public var sshExecutable: () -> String
    public var tarteletCommand: String
    /// Seconds one host may take to answer before its ssh is stopped and the host is reported unreachable.
    public var deadline: TimeInterval

    public init(
        hostsFile: @escaping () -> URL,
        sshExecutable: @escaping () -> String = { "/usr/bin/ssh" },
        tarteletCommand: String = "tartelet",
        deadline: TimeInterval = 30
    ) {
        self.hostsFile = hostsFile
        self.sshExecutable = sshExecutable
        self.tarteletCommand = tarteletCommand
        self.deadline = deadline
    }

    public func configuredHosts() async -> Result<[FleetHost], FleetFetch> {
        let url = hostsFile()
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return .success([])
        }
        do {
            let decoded = try JSONDecoder().decode(HostsFile.self, from: Data(contentsOf: url))
            guard decoded.hosts[FleetLedger.thisMac] == nil else {
                return .failure(.hostsFile(
                    "The hosts file at \(url.path) names a Mac \"\(FleetLedger.thisMac)\", which is the name of this Mac in the fleet. Give it another name."
                ))
            }
            let hosts = decoded.hosts.keys.sorted().map { name in
                let entry = decoded.hosts[name]!
                return FleetHost(name: name, ssh: entry.ssh, tartelet: entry.tartelet ?? tarteletCommand)
            }
            return .success(hosts)
        } catch {
            return .failure(.hostsFile("The hosts file at \(url.path) could not be read: \(error.localizedDescription)"))
        }
    }

    public func fetchSnapshot(from host: FleetHost) async -> FleetFetch {
        guard await LocalNetwork.isLocalSSHDestination(host.ssh, ssh: sshExecutable()) else {
            return .nonLocal
        }
        let command = "\(host.tartelet) analytics snapshot"
        let outcome = await BoundedProcess.run(
            sshExecutable(),
            [
                "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15",
                "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2", "--", host.ssh, command
            ],
            deadline: deadline
        )
        if outcome.timedOut {
            return .unreachable("no answer within \(Int(deadline)) seconds")
        }
        if outcome.truncated {
            return .unreachable("the snapshot was too large")
        }
        let lastLine = String(bytes: outcome.stdout, encoding: .utf8)?.split(separator: "\n").last
        guard let line = lastLine,
              let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              object["ok"] as? Bool == true,
              let result = object["result"]
        else {
            let said = String(bytes: outcome.stderr, encoding: .utf8)?.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            return .unreachable(said.isEmpty ? "ssh exit \(outcome.exit)" : said)
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: result)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let snapshot = try decoder.decode(AnalyticsSnapshot.self, from: data)
            guard snapshot.schema == FleetRetention.snapshotSchema else {
                return .unreachable("snapshot schema \(snapshot.schema) is not supported")
            }
            return .snapshot(snapshot)
        } catch {
            return .unreachable("the snapshot could not be read: \(error.localizedDescription)")
        }
    }
}

private struct HostsFile: Decodable {
    var hosts: [String: Entry]

    struct Entry: Decodable {
        var ssh: String
        var tartelet: String?
    }
}

/// No other Macs: fleet analytics uses only this host.
public struct LocalOnlyFleetSource: FleetSnapshotSource {
    public init() {}
    public func configuredHosts() async -> Result<[FleetHost], FleetFetch> { .success([]) }
    public func fetchSnapshot(from host: FleetHost) async -> FleetFetch { .unreachable("no fleet hosts are configured") }
}
