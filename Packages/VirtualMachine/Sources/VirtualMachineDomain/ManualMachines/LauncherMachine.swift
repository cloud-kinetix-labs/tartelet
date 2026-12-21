import Foundation

/// A VM that another tool starts and stops, driven through three commands the user set up for it.
/// Tartelet runs each command to completion and never touches the VM's process.
public struct LauncherMachine: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    public var startCommand: String
    public var stopCommand: String
    /// Prints `running` or `stopped` as its first word and exits 0; see `LauncherStatus`.
    public var statusCommand: String
    /// The size the capacity check counts before the VM runs; once it runs, its own processes are counted.
    public var cpuCount: Int
    public var memoryBytes: UInt64
    /// The `-name` its running guest carries, such as the QEMU `-name guest=Example`. When set, that guest is this
    /// VM's own: it is shown once, on this VM's row, and not again as a guest outside Tart. An exact match only.
    /// Without a match, a running VM whose status line names its process (`running (pid 4242)`) owns the one guest
    /// started under that process; see `LauncherStatus.processID`.
    public var guestName: String?
    /// The OS the VM runs, when the operator declared it. A VM another tool runs reports `other` until then.
    public var os: GuestOS?

    public init(
        name: String,
        startCommand: String,
        stopCommand: String,
        statusCommand: String,
        cpuCount: Int,
        memoryBytes: UInt64,
        guestName: String? = nil,
        os: GuestOS? = nil
    ) {
        self.name = name
        self.startCommand = startCommand
        self.stopCommand = stopCommand
        self.statusCommand = statusCommand
        self.cpuCount = cpuCount
        self.memoryBytes = memoryBytes
        self.guestName = guestName
        self.os = os
    }

    public var id: ManualMachineID {
        ManualMachineID(launcher: name)
    }

    /// The name of the Tart machine this VM runs, when its start command runs one: `guestName`, or else its own name.
    /// A Tart machine of that name, in any library, is this VM and is never listed again as a second one, so another
    /// Tart machine that shares the name is not listed while this VM exists.
    public var tartGuestName: String {
        guestName.flatMap { $0.isEmpty ? nil : $0 } ?? name
    }

    public var spec: GuestSpec {
        GuestSpec(os: os ?? .other, cpuCount: cpuCount, memoryBytes: memoryBytes)
    }

    /// The reservation's slot, kept apart from runner slots and from a Tart machine of the same name.
    var slot: String {
        "launcher:\(name)"
    }

    /// Nil when the entry is complete; otherwise what the operator has to fix.
    public func problem(existing: Set<String>, reserved: Set<String>) -> String? {
        if let problem = ManualMachineName.problem(name, existing: existing, reserved: reserved) {
            return problem
        }
        let commands = [startCommand, stopCommand, statusCommand]
        guard commands.allSatisfy({ !$0.allSatisfy(\.isWhitespace) }) else {
            return "Enter a start, a stop and a status command"
        }
        guard cpuCount > 0, memoryBytes > 0 else {
            return "Enter how many CPUs and how much memory the VM uses, so a start can be checked against the host"
        }
        return nil
    }
}

public struct LauncherResult: Equatable, Sendable {
    public var exitStatus: Int32
    /// Standard output and error together, as the command printed them.
    public var output: String

    public init(exitStatus: Int32, output: String) {
        self.exitStatus = exitStatus
        self.output = output
    }

    /// The last line the command printed, for a message; a launcher's own explanation is usually its last line.
    public var lastLine: String? {
        output.split(whereSeparator: \.isNewline).last
            .map { String($0.trimmingCharacters(in: .whitespaces).prefix(200)) }
    }

    /// `: <last line>` to append to a sentence, or nothing when the command printed nothing.
    var detail: String {
        lastLine.map { ": \($0)" } ?? ""
    }
}

public enum LauncherCommandError: Error, Equatable, LocalizedError {
    case timedOut
    case couldNotRun(String)

    public var errorDescription: String? {
        switch self {
        case .timedOut:
            "The command did not finish in time"
        case let .couldNotRun(reason):
            "The command could not be run: \(reason)"
        }
    }
}

public protocol LauncherHost: AnyObject, Sendable {
    /// Runs one configured command to completion and returns its exit status and output.
    /// Throws `LauncherCommandError.timedOut` when it outlasts `timeout`, after ending that command.
    func run(_ command: String, timeout: Duration) async throws -> LauncherResult
}

public protocol LauncherMachineStore: Sendable {
    func load() throws -> [LauncherMachine]
    func save(_ machines: [LauncherMachine]) throws
}

/// What a launcher's status command says, read from its first line so a launcher may append details after it.
public enum LauncherStatus {
    /// The process the first line names as the VM's own, as in `running (pid 4242)`; nil when it names none.
    /// A guest started under that process is this VM's, whatever the guest is called.
    public static func processID(output: String) -> Int32? {
        guard let line = output.split(whereSeparator: \.isNewline).first, let marker = line.range(of: "(pid ", options: .caseInsensitive) else {
            return nil
        }
        let rest = line[marker.upperBound...]
        let digits = rest.prefix(while: \.isNumber)
        guard rest.dropFirst(digits.count).first == ")", let pid = Int32(digits), pid > 1 else {
            return nil
        }
        return pid
    }

    public static func state(exitStatus: Int32, output: String) -> ManualMachineState {
        guard exitStatus == 0 else {
            return .unknown("its status command exited with status \(exitStatus)")
        }
        let line = output.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let words = line.lowercased().split { !$0.isLetter }.map(String.init)
        switch words.first {
        case "running":
            return .running
        case "stopped":
            return .stopped
        case "not" where words.dropFirst().first == "running":
            return .stopped
        case "starting":
            return .starting
        case "stopping":
            return .stopping
        default:
            let shown = line.isEmpty ? "nothing" : "\"\(line.prefix(80))\""
            return .unknown("its status command printed \(shown), not running or stopped")
        }
    }
}
