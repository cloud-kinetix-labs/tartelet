import AppKit
import Foundation
import ShellDomain
import VirtualMachineDomain

/// Tart as the manual machines see it. Reading never changes a guest; the only power action is `tart run` of a
/// persistent copy, and shutdown is asked of the guest's own system, so a busy guest can refuse it.
public final class TartManualMachineHost: ManualMachineHost, @unchecked Sendable {
    private let shell: Shell
    private let tartPath: String?
    private let launchProcess: @Sendable (_ executable: String, _ arguments: [String], _ environment: [String: String]) throws -> ManualLaunch
    private let activate: @Sendable (Int32) async -> Bool

    /// `tartPath` replaces the located Tart, for fixtures only.
    public init(
        shell: Shell,
        tartPath: String? = nil,
        launchProcess: @escaping @Sendable (String, [String], [String: String]) throws -> ManualLaunch = TartManualMachineHost.detach,
        activate: @escaping @Sendable (Int32) async -> Bool = TartManualMachineHost.activateWindow
    ) {
        self.shell = shell
        self.tartPath = tartPath
        self.launchProcess = launchProcess
        self.activate = activate
    }

    public func machines(inLibrary library: String) async throws -> [String: TartMachineState] {
        guard FileManager.default.fileExists(atPath: (library as NSString).appendingPathComponent("vms")) else {
            throw ManualMachineError.libraryUnavailable(library)
        }
        let output = try await tart(["list", "--source", "local", "--format", "json"], library: library)
        guard let machines = ManualMachineParsing.machines(fromTartList: Data(output.utf8)) else {
            throw ManualMachineError.unavailable("Tart's list could not be read")
        }
        return machines
    }

    public func spec(of id: ManualMachineID) async throws -> GuestSpec {
        let output = try await tart(["get", id.name, "--format", "json"], library: id.library)
        guard let spec = HostProbeParsing.guestSpec(fromTartGet: Data(output.utf8)) else {
            throw ManualMachineError.unavailable("Tart could not describe \(id.name)")
        }
        return spec
    }

    public func runningGuests() async -> (tart: [ManualMachineID], other: [RunningGuest]) {
        let processes = await runningProcesses()
        return (processes.tart.map(\.id), processes.other)
    }

    public func clone(_ source: String, as id: ManualMachineID) async throws {
        try await tart(["clone", source, id.name], library: id.library)
    }

    /// Refuses rather than share the operator's clipboard when Tart cannot be shown to support turning it off.
    public func launch(_ id: ManualMachineID) async throws -> ManualLaunch {
        let runHelp = try? await tart(["run", "--help"], library: id.library)
        guard runHelp?.contains("--no-clipboard") == true else {
            throw ManualMachineError.clipboardCannotBeDisabled
        }
        return try launchProcess(try locateTart(), ["run", "--no-clipboard", id.name], ["TART_HOME": id.library])
    }

    public func requestShutdown(_ id: ManualMachineID, os: GuestOS?) async throws {
        guard let command = ManualMachineParsing.shutdownRequest(for: os) else {
            throw ManualMachineError.unavailable("Tartelet only asks macOS and Linux guests to shut down")
        }
        try await tart(["exec", id.name] + command, library: id.library)
    }

    public func bringForward(_ id: ManualMachineID) async throws {
        let matches = await runningProcesses().tart.filter { $0.id == id }
        guard matches.count == 1, let match = matches.first else {
            throw ManualMachineError.unavailable(matches.isEmpty
                ? "No running Tart window was found for \(id.name)"
                : "More than one Tart process claims \(id.name), so none is brought forward")
        }
        guard await activate(match.pid) else {
            throw ManualMachineError.unavailable("\(id.name) runs without a window to bring forward")
        }
    }

    /// Starts Tart detached so the guest outlives a restart of Tartelet; its output is discarded.
    public static func detach(executable: String, arguments: [String], environment: [String: String]) throws -> ManualLaunch {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = nil
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return ProcessLaunch(process)
    }

    /// Activates an app only when it is a regular windowed app; a background process is never touched.
    @MainActor
    public static func activateWindow(processID: Int32) async -> Bool {
        guard let app = NSRunningApplication(processIdentifier: processID), app.activationPolicy == .regular else {
            return false
        }
        return app.activate()
    }
}

private extension TartManualMachineHost {
    struct TartProcess {
        var pid: Int32
        var id: ManualMachineID
    }

    func runningProcesses() async -> (tart: [TartProcess], other: [RunningGuest]) {
        guard let list = try? await shell.runExecutable(atPath: "/bin/ps", withArguments: ["-axo", "pid=,ppid=,args="]) else {
            return ([], [])
        }
        let processes = HostProbeParsing.virtualMachineProcesses(list)
        var tart: [TartProcess] = []
        for pid in processes.tartRunProcessIDs {
            let files = try? await shell.runExecutable(atPath: "/usr/sbin/lsof", withArguments: ["-a", "-p", "\(pid)", "-Fn"])
            if let directory = files.flatMap(HostProbeParsing.virtualMachineDirectory) {
                let library = ((directory as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
                tart.append(TartProcess(pid: pid, id: ManualMachineID(library: library, name: (directory as NSString).lastPathComponent)))
            }
        }
        return (tart, processes.otherGuests)
    }

    func locateTart() throws -> String {
        try tartPath ?? TartLocator(shell: shell).locate()
    }

    @discardableResult
    func tart(_ arguments: [String], library: String) async throws -> String {
        try await shell.runExecutable(
            atPath: try locateTart(),
            withArguments: arguments,
            environment: ["TART_HOME": library]
        )
    }
}

/// A detached `tart run`. Only its exit is observed; Tartelet never signals it.
final class ProcessLaunch: ManualLaunch, @unchecked Sendable {
    private let process: Process

    init(_ process: Process) {
        self.process = process
    }

    var exitStatus: Int32? {
        process.isRunning ? nil : process.terminationStatus
    }
}

enum ManualMachineParsing {
    static func machines(fromTartList data: Data) -> [String: TartMachineState]? {
        struct Entry: Decodable {
            enum CodingKeys: String, CodingKey {
                case name = "Name"
                case state = "State"
            }

            let name: String
            let state: String
        }
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            return nil
        }
        var machines: [String: TartMachineState] = [:]
        for entry in entries {
            guard let state = TartMachineState(rawValue: entry.state.lowercased()) else {
                return nil
            }
            machines[entry.name] = state
        }
        return machines
    }

    /// A request the guest's own system may decline, such as an app with unsaved work refusing to quit.
    static func shutdownRequest(for os: GuestOS?) -> [String]? {
        switch os {
        case .macOS:
            ["osascript", "-e", "tell application \"System Events\" to shut down"]
        case .linux:
            ["systemctl", "poweroff"]
        case .other, nil:
            nil
        }
    }
}
