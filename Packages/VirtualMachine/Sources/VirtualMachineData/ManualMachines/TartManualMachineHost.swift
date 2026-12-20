import AppKit
import Darwin
import Foundation
import ShellDomain
import VirtualMachineDomain

/// Tart as the manual machines see it. Reading never changes a guest; the only power action is `tart run` of a
/// persistent copy, and shutdown is asked of the guest's own system, so a busy guest can refuse it.
public final class TartManualMachineHost: ManualMachineHost, @unchecked Sendable {
    private let shell: Shell
    private let tartPath: String?
    private let launchProcess: @Sendable (_ executable: String, _ arguments: [String], _ environment: [String: String]) throws -> ManualLaunch
    private let activate: @Sendable (Int32) async -> WindowActivation
    private let readTimeout: Duration
    let copyTimeout: Duration
    private let libraryHasMachines: @Sendable (String) -> Bool
    private let diskIdentity: @Sendable (String) -> String?
    let runGuestCommand: @Sendable (String, [String], [String: String], GuestCommand) async throws -> GuestCommandResult

    /// `tartPath` replaces the located Tart, for fixtures only. Every read of a library's folder is bounded by
    /// `readTimeout`, and the two closures are the file system calls themselves, replaceable so a test can block one.
    /// `guestCommandProcess` is the process `tart exec` runs in, replaceable so no test needs a guest.
    /// `copyTimeout` bounds each process of a file copy and is shortened only so a test need not wait out the default.
    public init(
        shell: Shell,
        tartPath: String? = nil,
        readTimeout: Duration = .seconds(20),
        copyTimeout: Duration? = nil,
        libraryHasMachines: @escaping @Sendable (String) -> Bool = TartManualMachineHost.hasMachinesFolder,
        libraryIdentityOnDisk: @escaping @Sendable (String) -> String? = TartManualMachineHost.identityOnDisk,
        launchProcess: @escaping @Sendable (String, [String], [String: String]) throws -> ManualLaunch = TartManualMachineHost.detach,
        activate: @escaping @Sendable (Int32) async -> WindowActivation = TartManualMachineHost.activateWindow,
        guestCommandProcess: (@Sendable (String, [String], [String: String], GuestCommand) async throws -> GuestCommandResult)? = nil
    ) {
        self.shell = shell
        self.tartPath = tartPath
        self.readTimeout = readTimeout
        self.copyTimeout = copyTimeout ?? GuestCopyProcess.timeout
        self.libraryHasMachines = libraryHasMachines
        self.diskIdentity = libraryIdentityOnDisk
        self.launchProcess = launchProcess
        self.activate = activate
        self.runGuestCommand = guestCommandProcess ?? TartManualMachineHost.runGuestCommand
    }

    public func machines(inLibrary library: String) async throws -> [String: TartMachineState] {
        let hasMachines = libraryHasMachines
        let exists = try await boundedFileRead(
            HostReadTimedOut(step: "Reading the Tart library \(library)", timeout: readTimeout, mayAwaitPermission: true)
        ) { hasMachines(library) }
        guard exists else {
            throw ManualMachineError.libraryUnavailable(library)
        }
        let output = try await tart(["list", "--source", "local", "--format", "json"], library: library)
        guard let machines = ManualMachineParsing.machines(fromTartList: Data(output.utf8)) else {
            throw ManualMachineError.unavailable("Tart's list could not be read")
        }
        return machines
    }

    public func libraryIdentity(of library: String) async -> String? {
        let identity = diskIdentity
        let read = try? await boundedFileRead(
            HostReadTimedOut(step: "Reading the Tart library \(library)", timeout: readTimeout, mayAwaitPermission: true)
        ) { identity(library) }
        return read ?? nil
    }

    public func libraryWasDeleted(_ library: String) async -> Bool {
        let read = try? await boundedFileRead(
            HostReadTimedOut(step: "Reading the Tart library \(library)", timeout: readTimeout, mayAwaitPermission: true)
        ) { Self.folderIsGone(library) }
        return read ?? false
    }

    public func machineWasDeleted(_ id: ManualMachineID) async -> Bool {
        let read = try? await boundedFileRead(
            HostReadTimedOut(step: "Reading the Tart library \(id.library)", timeout: readTimeout, mayAwaitPermission: true)
        ) { Self.machineFolderIsGone(id) }
        return read ?? false
    }

    /// The machine's own folder is the proof, read straight from disk: ENOENT inside a `vms` folder that reads fine.
    static func machineFolderIsGone(_ id: ManualMachineID) -> Bool {
        var status = stat()
        let vms = (id.library as NSString).appendingPathComponent("vms")
        guard lstat(vms, &status) == 0 else {
            return false
        }
        return lstat((vms as NSString).appendingPathComponent(id.name), &status) != 0 && errno == ENOENT
    }

    /// ENOENT is the only answer that means deleted: a denied or slow read says nothing. `lstat`, so a symlink to an
    /// unmounted volume still counts as present. A volume that is not mounted leaves its mount point absent or an empty
    /// stub, so the library's parent folder must still exist and hold something, wherever the volume is mounted.
    static func folderIsGone(_ library: String) -> Bool {
        var status = stat()
        guard lstat(library, &status) != 0, errno == ENOENT, !library.hasPrefix("/Volumes/") else {
            return false
        }
        let parent = (library as NSString).deletingLastPathComponent
        return !((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []).isEmpty
    }

    public static func hasMachinesFolder(_ library: String) -> Bool {
        FileManager.default.fileExists(atPath: (library as NSString).appendingPathComponent("vms"))
    }

    /// The device and inode of the folder itself, which two spellings of it share.
    public static func identityOnDisk(_ library: String) -> String? {
        var status = stat()
        guard stat(library, &status) == 0 else {
            return nil
        }
        return "\(status.st_dev):\(status.st_ino)"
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

    /// The guest address Tart reports. Empty or a Tart failure means the address is not ready yet.
    public func ipAddress(of id: ManualMachineID) async throws -> String {
        do {
            let result = try await tart(["ip", id.name], library: id.library)
            return result.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            throw ManualMachineError.unavailable("Tart has no IP address for \(id.name): \(error.localizedDescription)")
        }
    }

    public func delete(_ id: ManualMachineID) async throws {
        try await tart(["delete", id.name], library: id.library)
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
        let output = try await tart(["exec", id.name] + command, library: id.library)
        guard os == .linux else {
            return
        }
        let answer = ShutdownAnswer(output: output) ?? .unanswered
        guard answer == .accepted else {
            throw ManualMachineError.unavailable(answer.reason)
        }
    }

    public func bringForward(_ id: ManualMachineID) async throws {
        let matches = await runningProcesses().tart.filter { $0.id == id }
        guard matches.count == 1, let match = matches.first else {
            throw ManualMachineError.unavailable(matches.isEmpty
                ? "No running Tart window was found for \(id.name)"
                : "More than one Tart process claims \(id.name), so none is brought forward")
        }
        switch await activate(match.pid) {
        case .requested:
            return
        case .declined:
            throw ManualMachineError.refused(WindowActivation.declined.reason(for: id.name))
        case let outcome:
            throw ManualMachineError.unavailable(outcome.reason(for: id.name))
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

    /// Asks macOS to bring forward the app of exactly this process, and only once Tart has made itself a regular
    /// windowed app (it does so in `applicationDidFinishLaunching`; `--no-graphics` keeps it prohibited). Activation is
    /// cooperative: Tartelet yields its own activation to that app, needing no automation or accessibility permission.
    @MainActor
    public static func activateWindow(processID: Int32) async -> WindowActivation {
        windowActivation(of: NSRunningApplication(processIdentifier: processID)) { app in
            if let application = NSApp {
                application.yieldActivation(to: app)
            }
            return app.activate(from: NSRunningApplication.current, options: [])
        }
    }

    static func windowActivation<App: TartWindowApplication>(of app: App?, request: (App) -> Bool) -> WindowActivation {
        guard let app else {
            return .notInThisSession
        }
        guard app.isFinishedLaunching else {
            return .stillOpening
        }
        guard app.activationPolicy == .regular else {
            return .withoutWindow
        }
        return request(app) ? .requested : .declined
    }
}

/// What macOS lists for a running app. `NSRunningApplication` provides it; tests use a plain value.
protocol TartWindowApplication: AnyObject {
    var isFinishedLaunching: Bool { get }
    var activationPolicy: NSApplication.ActivationPolicy { get }
}

extension NSRunningApplication: TartWindowApplication {}

extension TartManualMachineHost {
    /// The Tart of this host: the fixture's path, or else the first installed one that answers.
    func locateTart() throws -> String {
        if let tartPath {
            return tartPath
        }
        do {
            return try TartLocator(shell: shell).locate()
        } catch {
            throw ManualMachineError.tartMissing
        }
    }
}

public extension TartManualMachineHost {
    enum WindowActivation: Equatable, Sendable {
        /// macOS accepted the request to bring the guest's Tart app forward.
        case requested
        /// macOS lists no app for the process in this login session.
        case notInThisSession
        /// Tart has not finished launching and has no window yet.
        case stillOpening
        /// Tart runs as a background process, as it does with `--no-graphics` or VNC.
        case withoutWindow
        /// macOS declined to bring it forward.
        case declined

        func reason(for name: String) -> String {
            switch self {
            case .requested:
                ""
            case .notInThisSession:
                "macOS lists no app for the Tart process of \(name) in this login session, so its window cannot be shown from here. "
                    + "Show it from the Mac's own desktop session"
            case .stillOpening:
                "Tart is still opening the window of \(name). Try again in a moment"
            case .withoutWindow:
                "\(name) was started without a window (no graphics), so there is no desktop to show"
            case .declined:
                "macOS did not bring \(name) forward. Click Tart in the Dock to show it"
            }
        }
    }

    /// The Linux guest's one-line answer to a shutdown request.
    enum ShutdownAnswer: String, Equatable, Sendable {
        case accepted
        /// An inhibitor lock, such as unsaved work or another logged-in user, held the shutdown off.
        case busy
        /// Neither systemd nor `sudo -n` lets the guest agent's user shut down without a password.
        case denied
        case unanswered

        init?(output: String) {
            let marker = "tartelet-shutdown: "
            guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix(marker) }),
                  let answer = Self(rawValue: String(line.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)),
                  answer != .unanswered else {
                return nil
            }
            self = answer
        }

        var reason: String {
            switch self {
            case .accepted:
                ""
            case .busy:
                "a program in the guest is holding off shutdown, such as unsaved work or another logged-in user. Finish it and try again"
            case .denied:
                "the guest's Tart agent user may not shut down without a password, through systemd or sudo -n. "
                    + "Allow passwordless shutdown for that user in the guest"
            case .unanswered:
                "the guest gave no answer"
            }
        }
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

/// One machine in `tart list --format json`.
private struct TartListEntry: Decodable {
    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case state = "State"
    }

    let name: String
    let state: String
}

enum ManualMachineParsing {
    static func machines(fromTartList data: Data) -> [String: TartMachineState]? {
        guard let entries = try? JSONDecoder().decode([TartListEntry].self, from: data) else {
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

    /// Runs in the guest's /bin/sh. The Tart agent runs unprivileged, so systemd may ask polkit for interactive
    /// authentication; then the same request goes through `sudo -n`, which only uses a permission the guest already
    /// grants and never prompts. `--check-inhibitors=yes` is required: systemd's default skips inhibitor locks for callers
    /// without a terminal, which `tart exec` is. A busy guest is never asked twice.
    static let linuxShutdown = """
    answer() { echo "tartelet-shutdown: $1"; exit 0; }
    reply=$(systemctl --no-ask-password --check-inhibitors=yes poweroff 2>&1) && answer accepted
    case $reply in *nhibit*) answer busy ;; esac
    reply=$(sudo -n systemctl --no-ask-password --check-inhibitors=yes poweroff 2>&1) && answer accepted
    case $reply in *nhibit*) answer busy ;; esac
    answer denied
    """

    /// A request the guest's own system may decline, such as an app with unsaved work refusing to quit.
    static func shutdownRequest(for os: GuestOS?) -> [String]? {
        switch os {
        case .macOS:
            ["osascript", "-e", "tell application \"System Events\" to shut down"]
        case .linux:
            ["sh", "-c", linuxShutdown]
        case .other, nil:
            nil
        }
    }
}
