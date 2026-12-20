import ControlData
import ControlProtocol
import Darwin
import Foundation
import GitHubDomain
import HistoryDomain
import VirtualMachineDomain
import XCTest

struct PeerJob {
    var id: Int
    var repository: String
    var workflow: String
    var name: String
    var labels: [String]
    var runner: String
    var created: Date
    var started: Date
    var completed: Date
}

/// One line of the hosts file, and what the stand-in `ssh` does for its destination.
struct FleetEntry {
    enum Behavior {
        /// Runs the command against `socket`.
        case answer
        /// Sleeps without answering, as a peer that accepts and never replies.
        case hang(seconds: Int)
        /// Answers only after every entry that meets has started, so hosts asked one after another never finish.
        case meet
        /// Answers with an export time long past, as a peer whose clock is wrong.
        case skewed
    }

    var name: String
    var ssh: String
    var socket: String?
    /// The lines `ssh -G` prints for the destination. Nil prints its host alone.
    var config: [String]?
    var behavior = Behavior.answer
}

@MainActor
final class ServedPeer {
    let name: String
    let world: World
    let server: ControlServer
    let socket: String

    init(name: String, world: World, server: ControlServer, socket: String) {
        self.name = name
        self.world = world
        self.server = server
        self.socket = socket
    }

    func stop() {
        world.stopTelemetry()
        world.stopPools()
        server.stop()
        unlink(socket)
    }
}

/// Multi-Mac fleet scenarios: peers served on their own sockets, reached through a stand-in `ssh`.
@MainActor
enum FleetHarness {
    static func seedLocalJob(_ rig: SlotRig, _ job: PeerJob) async throws {
        try await seed(world: rig.world, jobs: [job])
        XCTAssertEqual(rig.world.history.job(id: job.id)?.ranHere, true)
    }

    static func utcHour(_ hour: Int, minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let day = calendar.startOfDay(for: Date())
        return calendar.date(byAdding: .hour, value: hour, to: day)!.addingTimeInterval(Double(minute) * 60)
    }

    static func job(_ id: Int, hour: Int, name: String = "build") -> PeerJob {
        let created = utcHour(hour, minute: 0)
        return PeerJob(
            id: id, repository: "example-org/app", workflow: "CI", name: name, labels: ["tartelet"],
            runner: "mac-template-1", created: created, started: created.addingTimeInterval(10),
            completed: created.addingTimeInterval(40)
        )
    }

    static func configure(
        _ rig: SlotRig, hosts: [String: ServedPeer?], extra: [String: String] = [:], scratch: URL?
    ) throws -> URL {
        var entries = hosts.map { name, peer in
            FleetEntry(name: name, ssh: "fleet-\(name)@127.0.0.1", socket: peer?.socket)
        }
        entries += extra.map { name, destination in FleetEntry(name: name, ssh: destination) }
        return try configure(rig, entries: entries, scratch: scratch)
    }

    static func configure(_ rig: SlotRig, entries: [FleetEntry], scratch: URL?) throws -> URL {
        let folder = scratch ?? FileManager.default.temporaryDirectory.appending(path: "fleet-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var listed: [String: [String: String]] = [:]
        for entry in entries {
            listed[entry.name] = ["ssh": entry.ssh]
        }
        let hostsFile = folder.appending(path: "hosts.json")
        try JSONSerialization.data(withJSONObject: ["hosts": listed], options: [.sortedKeys]).write(to: hostsFile)
        let ssh = folder.appending(path: "ssh")
        try fakeSSH(entries).write(to: ssh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ssh.path)
        try? FileManager.default.removeItem(at: folder.appending(path: "ssh.log"))
        rig.world.fleetHostsURL = hostsFile
        rig.world.fleetSSHExecutable = ssh.path
        return folder
    }

    /// The destinations the stand-in `ssh` was run against, with its flags, one line per run.
    static func sshRuns(in folder: URL) -> [String] {
        let log = try? String(contentsOf: folder.appending(path: "ssh.log"), encoding: .utf8)
        return log?.split(separator: "\n").map(String.init) ?? []
    }

    static func peer(
        name: String, host: String, jobs: [PeerJob], hostSampleAt: Date = Date(), startsTelemetry: Bool = true
    ) async throws -> ServedPeer {
        let world = World(hostName: host)
        world.configurePoolsReady()
        try await seed(world: world, jobs: jobs)
        await world.telemetry.load()
        world.telemetry.record(HostTelemetrySample(
            date: hostSampleAt, host: host, utilizationPercent: 55, idlePercent: 45, queueDepth: 0, jobRunning: false
        ))
        let socket = "/tmp/tt-fp-\(UUID().uuidString.prefix(8)).sock"
        let server = ControlServer(
            socketPath: socket, logger: SilentLogger(),
            stream: { request, write in await world.service.stream(request, write: write) },
            handle: { request in await world.service.handle(request) }
        )
        XCTAssertEqual(server.start(), .listening)
        if startsTelemetry {
            world.startTelemetry()
        }
        return ServedPeer(name: name, world: world, server: server, socket: socket)
    }

    static func hostsByName(_ result: [String: Any]) -> [String: [String: Any]] {
        let hosts = result["hosts"] as? [[String: Any]] ?? []
        return Dictionary(uniqueKeysWithValues: hosts.compactMap { host -> (String, [String: Any])? in
            (host["name"] as? String).map { ($0, host) }
        })
    }

    private static func seed(world: World, jobs: [PeerJob]) async throws {
        world.historyClient.tokenError = nil
        world.historyClient.repositories = Array(Set(jobs.map(\.repository)))
        world.historyClient.jobs = jobs.map { job in
            GitHubWorkflowJob(
                id: job.id, runID: job.id, runAttempt: 1, workflowName: job.workflow,
                status: "completed", conclusion: "success", createdAt: job.created, startedAt: job.started,
                completedAt: job.completed, labels: job.labels, runnerName: job.runner, name: job.name
            )
        }
        let imported = await world.service.handle(ControlRequest(argv: ["history", "import"]))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: imported) as? [String: Any])
        XCTAssertEqual(json["ok"] as? Bool, true, String(bytes: imported, encoding: .utf8) ?? "")
        await world.history.load()
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func marker(_ destination: String) -> String {
        "started-" + destination.map { $0.isLetter || $0.isNumber ? String($0) : "_" }.joined()
    }

    private static let script = """
        #!/bin/bash
        dir="$(cd "$(dirname "$0")" && pwd)"
        printf '%s\\n' "$*" >> "$dir/ssh.log"
        dest=""
        cmd=""
        resolve=""
        while [ $# -gt 0 ]; do
          case "$1" in
            -G) resolve=1; shift ;;
            --) shift; dest="$1"; shift; cmd="$*"; break ;;
            -o|-i|-F|-E|-e|-p|-l|-b|-c|-D|-J|-L|-R|-W|-w|-S) shift; shift ;;
            -*) shift ;;
            *) dest="$1"; shift; cmd="$*"; break ;;
          esac
        done
        if [ -n "$resolve" ]; then
          case "$dest" in
        @RESOLVED@
          *) echo "hostname ${dest#*@}" ;;
          esac
          exit 0
        fi
        socket=""
        meet=""
        skewed=""
        case "$dest" in
        @RUNS@
        esac
        if [ -n "$meet" ]; then
          touch "$dir/started-${dest//[^A-Za-z0-9]/_}"
          for _ in $(seq 1 50); do
            ready=1
            for name in @MEETING@; do
              [ -e "$dir/$name" ] || ready=""
            done
            [ -n "$ready" ] && break
            sleep 0.1
          done
          if [ -z "$ready" ]; then
            echo "ssh: the other hosts were never asked while this one waited" >&2
            exit 255
          fi
        fi
        if [ -z "$socket" ]; then
          echo "ssh: connect to host $dest port 22: Connection refused" >&2
          exit 255
        fi
        export TARTELET_CONTROL_SOCKET="$socket"
        if [ -n "$skewed" ]; then
          eval "$cmd" | sed -E 's/"exportedAt":"[^"]*"/"exportedAt":"2020-01-01T00:00:00Z"/'
          exit 0
        fi
        eval "exec $cmd"
        """

    private static func fakeSSH(_ entries: [FleetEntry]) -> String {
        let resolved = entries.compactMap { entry in
            entry.config.map { lines in
                "  \(quoted(entry.ssh))) printf '%s\\n' \(lines.map(quoted).joined(separator: " ")) ;;"
            }
        }.joined(separator: "\n")
        let runs = entries.map { entry -> String in
            switch entry.behavior {
            case .answer:
                return "  \(quoted(entry.ssh))) socket=\(quoted(entry.socket ?? "")) ;;"
            case let .hang(seconds):
                return "  \(quoted(entry.ssh))) sleep \(seconds); exit 0 ;;"
            case .meet:
                return "  \(quoted(entry.ssh))) socket=\(quoted(entry.socket ?? "")); meet=1 ;;"
            case .skewed:
                return "  \(quoted(entry.ssh))) socket=\(quoted(entry.socket ?? "")); skewed=1 ;;"
            }
        }.joined(separator: "\n")
        let meeting = entries.compactMap { entry -> String? in
            if case .meet = entry.behavior { quoted(marker(entry.ssh)) } else { nil }
        }.joined(separator: " ")
        return script
            .replacingOccurrences(of: "@RESOLVED@", with: resolved)
            .replacingOccurrences(of: "@RUNS@", with: runs)
            .replacingOccurrences(of: "@MEETING@", with: meeting)
    }
}
