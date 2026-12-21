import ControlClient
import ControlData
import ControlProtocol
import Darwin
import Foundation
import VirtualMachineData
import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

/// A Mac with slots, served end to end: the real server on a temporary socket, the real `tartelet` command, the app's
/// objects over fakes, and a simulated external pool that writes its report the way the file contract says. No Tart.
///
/// Its VMs: `ci-mac`, a macOS persistent copy; `linux-1`, a Linux persistent copy; `qa-1`, a launcher VM whose system
/// Tartelet cannot read; `lab-2`, a running guest of another library that its own controller runs.
@MainActor
final class SlotRig {
    struct Reply {
        var exit: Int32
        var json: [String: Any]

        var result: [String: Any] {
            json["result"] as? [String: Any] ?? [:]
        }

        var code: String? {
            (json["error"] as? [String: Any])?["code"] as? String
        }

        var reasons: [String] {
            (json["error"] as? [String: Any])?["reasons"] as? [String] ?? []
        }

        var state: String? {
            result["state"] as? String
        }

        var plan: [String: Any]? {
            result["plan"] as? [String: Any]
        }

        var generation: Int? {
            plan?["generation"] as? Int
        }

        var message: String {
            (json["error"] as? [String: Any])?["message"] as? String ?? ""
        }
    }

    static let lab = "/Volumes/Lab/tart-home"

    let world = World()
    let socket: String
    let qa: FakeLauncherHost.Machine
    private var server: ControlServer?
    /// What each command reads on its standard input; the real command's is a pipe or a terminal.
    var input: @Sendable () throws -> Data? = { Data() }
    /// Raised by every command that read its standard input.
    let inputRead = ReadFlag()
    /// The simulated pool's macOS guests; the host counts them with every running role.
    var poolRunning = 0
    var outsideGuests = 0

    init(socket: String = "\(testDirectory.path)/tt-slots-\(UUID().uuidString.prefix(8)).sock", retryAfter: TimeInterval = 60) async throws {
        self.socket = socket
        world.slotRetryAfter = retryAfter
        let world = world
        world.host.libraries = [world.selectedLibrary: ["base": .stopped], Self.lab: ["lab-2": .running]]
        world.host.running = [ManualMachineID(library: Self.lab, name: "lab-2")]
        world.host.specs = ["linux-1": GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 << 30)]
        world.host.stopOnShutdown = true
        try await world.manualMachines.createCopy(of: "base", named: "ci-mac")
        try await world.manualMachines.createCopy(of: "base", named: "linux-1")
        qa = world.launcher.add(.example("qa-1"))
        try await world.manualMachines.addLauncher(.example("qa-1"))
        world.macOSGuests = { [weak self] in self?.hostMacOSGuests }
    }

    var hostMacOSGuests: Int {
        syncLauncherGuest()
        let roles = (qa.status.hasPrefix("running") ? 1 : 0) + (world.host.libraries[world.selectedLibrary]?["ci-mac"] == .running ? 1 : 0)
        return poolRunning + roles + outsideGuests
    }

    /// A running launcher VM shows up as a guest outside Tart, so its start claim can settle the way it does on a Mac.
    func syncLauncherGuest() {
        world.host.otherGuests.removeAll { $0.vmDirectory == "qa-1" }
        guard qa.status.hasPrefix("running") else {
            return
        }
        world.host.otherGuests.append(RunningGuest(
            vmDirectory: "qa-1", spec: GuestSpec(os: .macOS, cpuCount: 2, memoryBytes: 8 << 30),
            displayName: "qa-1", processLineage: [1]
        ))
    }

    /// Captures control-server log lines so a test can assert a secret never reached them.
    let logs = CapturingLogger()

    func startServer(atLogin: Bool = false) {
        let world = world
        let logs = logs
        let suiteName = world.suiteName
        world.loginRestore.beginRun()
        let server = ControlServer(
            socketPath: socket, logger: logs,
            readOnlyAccess: { uid in
                ControlAccess.isGranted(uid, names: ControlAccess.savedNames(suiteName: suiteName))
            },
            sharesSocket: {
                !ControlAccess.names(in: ControlAccess.savedNames(suiteName: suiteName)).isEmpty
            },
            stream: { request, write in
                await world.service.stream(request, write: write)
            }
        ) { request in
            await world.service.handle(request)
        }
        XCTAssertEqual(server.start(), .listening)
        self.server = server
        world.keepAwake.start()
        world.startTelemetry()
        if atLogin {
            Task { @MainActor in
                await world.loginRestore.restore()
            }
        }
    }

    func stopServer() {
        world.stopTelemetry()
        world.keepAwake.release()
        server?.stop()
        server = nil
        unlink(socket)
    }

    /// Runs `tartelet` as an operator would. The command blocks while it waits, as its own process does, so it runs on a
    /// GCD thread: on the concurrency pool it would starve the app's reads on a runner with few cores.
    nonisolated static func blocking(_ client: ControlClient, _ argv: [String]) async -> ControlClientResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: client.run(argv))
            }
        }
    }
    func run(_ argv: String..., pollInterval: Duration = .milliseconds(20)) async throws -> Reply {
        try await run(argv, pollInterval: pollInterval)
    }

    func run(_ argv: [String], pollInterval: Duration = .milliseconds(20)) async throws -> Reply {
        var client = ControlClient(socketPath: socket, version: .init(version: "1.0", build: "7"), timeout: .seconds(10))
        client.pollInterval = pollInterval
        let input = self.input
        let read = inputRead
        client.standardInput = {
            read.raise()
            return try input()
        }
        let result = await Self.blocking(client, argv)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any], result.stdout)
        XCTAssertEqual(json["exit"] as? Int, Int(result.exit), "the JSON's exit is the command's exit")
        return Reply(exit: result.exit, json: json)
    }

    /// The simulated pool's report, as it writes it: atomically, `age` seconds old by the app's clock.
    func report(applied: Int, running: Int, starting: Int = 0, age: TimeInterval = 5) throws {
        poolRunning = running
        let report = ExternalPoolReport(
            appliedGeneration: applied, macOS: .init(running: running, starting: starting, busy: running),
            notes: ["pool cap \(running)"], updatedAt: world.clock - age
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: world.slotsFolder, withIntermediateDirectories: true)
        try encoder.encode(report).write(to: world.slotsFolder.appending(path: FileSlotStore.reportFile), options: .atomic)
    }

    /// The pool applies whatever plan is saved, keeping `running` guests.
    func poolApplies(running: Int) throws {
        let plan = try FileSlotStore(directory: world.slotsFolder).loadPlan()
        try report(applied: plan?.generation ?? 0, running: running)
    }

    /// One step of a pool that obeys the plan: a job above the plan finishes, or a free pool seat fills.
    func poolFollowsThePlan() throws {
        let plan = try FileSlotStore(directory: world.slotsFolder).loadPlan()
        let cap = plan?.externalPool.macOS ?? 0
        let room = max(0, 2 - (hostMacOSGuests - poolRunning))
        let running = poolRunning > cap ? poolRunning - 1 : min(cap, room, poolRunning + 1)
        try report(applied: plan?.generation ?? 0, running: running)
    }

    func file(_ name: String) -> Data? {
        try? Data(contentsOf: world.slotsFolder.appending(path: name))
    }

    /// Two roles, two presets and a settled two-runner plan: the starting point of most scenarios.
    func standardSetup() async throws {
        for argv in [
            ["slots", "role", "add", "qa-1", "--macos"], ["slots", "role", "add", "ci-mac"],
            ["slots", "preset", "save", "two-runners", "--pool", "2"],
            ["slots", "preset", "save", "runner-plus-qa", "--pool", "1", "--vm", "qa-1"], ["slots", "use", "two-runners"]
        ] {
            let reply = try await run(argv)
            XCTAssertEqual(reply.exit, 0, argv.joined(separator: " "))
        }
        try poolApplies(running: 2)
        await world.slots.tick()
        let status = try await run("slots")
        XCTAssertEqual(status.state, "settled")
    }
}

final class ReadFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    var isRaised: Bool {
        lock.withLock { raised }
    }

    func raise() {
        lock.withLock { raised = true }
    }
}
