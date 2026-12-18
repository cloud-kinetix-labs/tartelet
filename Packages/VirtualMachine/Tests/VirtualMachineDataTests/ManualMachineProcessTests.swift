import ShellData
@testable import VirtualMachineData
@testable import VirtualMachineDomain
import XCTest

/// Drives the real process boundary — ProcessShell, a detached `tart run`, `ps` and `lsof` matching, the file store —
/// against a compiled stand-in for Tart in a temporary library. No real guest, window or clipboard is touched.
@MainActor
final class ManualMachineProcessTests: XCTestCase {
    private var directory: URL!
    private var fixturePIDs: [Int32] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "tartelet-manual-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory.appending(path: "home/vms/base"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: directory.appending(path: "home/vms/base/config.json"))
        try Data(Self.source.utf8).write(to: directory.appending(path: "fake-tart.c"))
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
        compiler.arguments = ["-o", directory.appending(path: "bin/tart").path(percentEncoded: false), directory.appending(path: "fake-tart.c").path(percentEncoded: false)]
        try FileManager.default.createDirectory(at: directory.appending(path: "bin"), withIntermediateDirectories: true)
        try compiler.run()
        compiler.waitUntilExit()
        try XCTSkipUnless(compiler.terminationStatus == 0, "no C compiler for the Tart fixture")
    }

    override func tearDownWithError() throws {
        for pid in fixturePIDs {
            kill(pid, SIGTERM)
        }
        try? FileManager.default.removeItem(at: directory)
    }

    func testLaunchOpenShutdownReloadAndAnImmediateExitThroughRealProcesses() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let activations = Activations()
        let host = TartManualMachineHost(
            shell: ProcessShell(),
            tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false),
            activate: { activations.append($0); return .requested }
        )
        let storeURL = directory.appending(path: "machines.json")
        let admission = CountingAdmission()
        func make() -> ManualMachines {
            ManualMachines(
                host: host, store: FileManualMachineStore(fileURL: storeURL), admission: admission,
                selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
            )
        }
        let machines = make()
        try await machines.createCopy(of: "base", named: "desk")
        try await machines.createCopy(of: "base", named: "broken")
        try Data().write(to: directory.appending(path: "home/vms/broken/exit-now"))
        let desk = ManualMachineID(library: home, name: "desk")
        let broken = ManualMachineID(library: home, name: "broken")

        do {
            try await machines.start(broken)
            XCTFail("a tart run that exits at once is not a started guest")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("status 3"), error.localizedDescription)
        }
        XCTAssertEqual(machines.machine(broken)?.state, .stopped)
        XCTAssertEqual(admission.held, [])

        try await machines.start(desk)
        XCTAssertEqual(machines.machine(desk)?.state, .running)
        XCTAssertEqual(admission.held, [])
        let running = await host.runningGuests().tart
        XCTAssertEqual(running.filter { $0 == desk }.count, 1, "ps and lsof match the launched guest to its library")

        // The app the operator runs scans the same processes, so a stand-in guest here must never become a saved row there.
        let operatorsLibrary = directory.appending(path: "operator-library")
        try FileManager.default.createDirectory(at: operatorsLibrary, withIntermediateDirectories: true)
        let operatorsApp = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "operator.json")), admission: CountingAdmission(),
            selectedLibrary: { operatorsLibrary.path(percentEncoded: false) }, reservedNames: { [] }
        )
        await operatorsApp.refresh()
        XCTAssertEqual(operatorsApp.machines.map(\.id), [], "a guest in a temporary library is not adopted by another app")
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: "operator.json").path(percentEncoded: false)))

        try await machines.open(desk)
        try await machines.open(desk)
        XCTAssertEqual(activations.values.count, 2)
        XCTAssertEqual(Set(activations.values).count, 1, "repeated Open brings forward the same process")
        fixturePIDs = activations.values

        try installGuestStubs(for: "desk", flags: ["polkit-denies", "sudo-denied"])
        do {
            try await machines.requestShutdown(desk)
            XCTFail("a refused request is reported")
        } catch {
            XCTAssertEqual(error as? ManualMachineError, .shutdownNotAccepted(TartManualMachineHost.ShutdownAnswer.denied.reason))
        }
        XCTAssertEqual(machines.machine(desk)?.state, .running)
        XCTAssertEqual(kill(activations.values[0], 0), 0, "a refused shutdown leaves the process running")

        try FileManager.default.removeItem(at: directory.appending(path: "home/vms/desk/sudo-denied"))
        let outcome = try await machines.requestShutdown(desk)
        XCTAssertEqual(outcome, .stopped)
        try await waitUntil { kill(activations.values[0], 0) != 0 }

        let reloaded = make()
        await reloaded.refresh()
        XCTAssertEqual(Set(reloaded.machines.filter { $0.id.library == ManualMachineID.standardized(home) }.map(\.id.name)), ["desk", "broken"])
        XCTAssertEqual(reloaded.machine(desk)?.state, .stopped)
    }

    /// The trial's Linux guest: the Tart agent runs unprivileged, so polkit refuses `systemctl poweroff`, while the standard
    /// user may shut down through `sudo -n`. The guest request runs in a real /bin/sh whose PATH holds only these stubs, so a
    /// real sudo or systemctl can never run, and every call is logged by the stubs themselves.
    func testLinuxShutdownUsesTheGuestsNoninteractivePermissionAndNeverBypassesInhibitors() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false))
        let cases = [
            GuestExample(flags: ["polkit-denies"], answer: .accepted, calls: ["user systemctl", "root systemctl"]),
            GuestExample(flags: [], answer: .accepted, calls: ["user systemctl"]),
            GuestExample(flags: ["inhibited"], answer: .busy, calls: ["user systemctl"]),
            // systemctl lists inhibitor locks before it asks logind, so a busy guest is never retried through sudo.
            GuestExample(flags: ["polkit-denies", "inhibited"], answer: .busy, calls: ["user systemctl"]),
            GuestExample(flags: ["polkit-denies", "sudo-denied"], answer: .denied, calls: ["user systemctl", "sudo denied"])
        ]
        for (index, example) in cases.enumerated() {
            let name = "guest\(index)"
            try FileManager.default.createDirectory(at: directory.appending(path: "home/vms/\(name)"), withIntermediateDirectories: true)
            try Data("running".utf8).write(to: directory.appending(path: "home/vms/\(name)/state"))
            try installGuestStubs(for: name, flags: example.flags)
            let id = ManualMachineID(library: home, name: name)
            do {
                try await host.requestShutdown(id, os: .linux)
                XCTAssertEqual(example.answer, .accepted, "\(example.flags)")
            } catch {
                XCTAssertEqual(error as? ManualMachineError, .unavailable(example.answer.reason), "\(example.flags)")
            }
            let calls = try String(contentsOf: directory.appending(path: "home/vms/\(name)/calls"), encoding: .utf8)
                .split(separator: "\n").map(String.init)
            XCTAssertEqual(calls.map { $0.components(separatedBy: " ").prefix(2).joined(separator: " ") }, example.calls, "\(example.flags)")
            for call in calls where call.contains("systemctl") {
                XCTAssertTrue(call.hasSuffix("systemctl --no-ask-password --check-inhibitors=yes poweroff"), call)
            }
            let state = try String(contentsOf: directory.appending(path: "home/vms/\(name)/state"), encoding: .utf8)
            XCTAssertEqual(state, example.answer == .accepted ? "stopped" : "running", "\(example.flags)")
        }
    }

    /// The trial's Show Window ran from a session where macOS lists no app for the guest's process. The real AppKit lookup
    /// of a plain process (the Tart stand-in has no window server connection) must say so, not claim the guest has no window.
    func testShowWindowFromAProcessMacOSDoesNotListNamesTheSessionNotAMissingDesktop() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: directory.appending(path: "bin/tart").path(percentEncoded: false))
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        try await machines.start(desk)
        defer { try? Data("stopped".utf8).write(to: directory.appending(path: "home/vms/desk/state")) }
        do {
            try await machines.open(desk)
            XCTFail("a process macOS does not list cannot be brought forward")
        } catch {
            XCTAssertEqual(error as? ManualMachineError, .unavailable(TartManualMachineHost.WindowActivation.notInThisSession.reason(for: "desk")))
        }
        let stillRunning = await host.runningGuests().tart.filter { $0 == desk }
        XCTAssertEqual(stillRunning.count, 1, "the guest keeps running and nothing else is started")
    }

    /// Every outcome of a Show Window request on the one matching process, scripted so no real app is activated.
    func testShowWindowReportsEachOutcomeForTheOneMatchingProcess() async throws {
        let home = directory.appending(path: "home").path(percentEncoded: false)
        let outcomes: [TartManualMachineHost.WindowActivation] = [.requested, .requested, .stillOpening, .withoutWindow, .declined, .notInThisSession]
        let script = ScriptedActivations(outcomes)
        let tartPath = directory.appending(path: "bin/tart").path(percentEncoded: false)
        let host = TartManualMachineHost(shell: ProcessShell(), tartPath: tartPath, activate: script.next)
        let machines = ManualMachines(
            host: host, store: FileManualMachineStore(fileURL: directory.appending(path: "machines.json")), admission: CountingAdmission(),
            selectedLibrary: { home }, reservedNames: { [] }, startTimeout: .seconds(10), pollInterval: .milliseconds(50)
        )
        try await machines.createCopy(of: "base", named: "desk")
        let desk = ManualMachineID(library: home, name: "desk")
        try await machines.start(desk)
        defer { try? Data("stopped".utf8).write(to: directory.appending(path: "home/vms/desk/state")) }
        var errors: [ManualMachineError?] = []
        for _ in outcomes {
            do {
                try await machines.open(desk)
                errors.append(nil)
            } catch {
                errors.append(error as? ManualMachineError)
            }
        }
        XCTAssertEqual(errors, [
            nil, nil,
            .unavailable(TartManualMachineHost.WindowActivation.stillOpening.reason(for: "desk")),
            .unavailable(TartManualMachineHost.WindowActivation.withoutWindow.reason(for: "desk")),
            .refused(TartManualMachineHost.WindowActivation.declined.reason(for: "desk")),
            .unavailable(TartManualMachineHost.WindowActivation.notInThisSession.reason(for: "desk"))
        ])
        XCTAssertEqual(Set(script.pids).count, 1, "every request goes to the same, single tart run process")
        let stillRunning = await host.runningGuests().tart.filter { $0 == desk }
        XCTAssertEqual(stillRunning.count, 1, "no request starts a replacement")
    }

}

private struct GuestExample {
    let flags: [String]
    let answer: TartManualMachineHost.ShutdownAnswer
    let calls: [String]
}

private extension ManualMachineProcessTests {
    func installGuestStubs(for name: String, flags: [String]) throws {
        let guest = directory.appending(path: "home/vms/\(name)")
        let bin = guest.appending(path: "guest-bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for flag in ["polkit-denies", "sudo-denied", "inhibited"] {
            try? FileManager.default.removeItem(at: guest.appending(path: flag))
        }
        for flag in flags {
            try Data().write(to: guest.appending(path: flag))
        }
        for (stub, body) in [("systemctl", Self.systemctlStub), ("sudo", Self.sudoStub)] {
            let url = bin.appending(path: stub)
            try Data(body.utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
        }
    }

    // Shell builtins only: PATH holds nothing but these two stubs.
    static let systemctlStub = #"""
    #!/bin/sh
    printf '%s systemctl %s\n' "${PRIVILEGED:-user}" "$*" >> "$GUEST/calls"
    if [ -e "$GUEST/inhibited" ]; then
        echo 'Operation inhibited by "editor" (PID 7 "editor", user dev), reason is "Unsaved work".' >&2
        echo 'Please retry operation after closing inhibitors and logging out other users.' >&2
        exit 1
    fi
    if [ -z "$PRIVILEGED" ] && [ -e "$GUEST/polkit-denies" ]; then
        echo 'Call to PowerOff failed: Interactive authentication required.' >&2
        exit 1
    fi
    printf stopped > "$GUEST/state"
    """#

    static let sudoStub = #"""
    #!/bin/sh
    [ "$1" = -n ] || exit 98
    shift
    if [ -e "$GUEST/sudo-denied" ]; then
        printf 'sudo denied %s\n' "$*" >> "$GUEST/calls"
        echo 'sudo: a password is required' >&2
        exit 1
    fi
    PRIVILEGED=root exec "$@"
    """#

    static let source = #"""
// A stand-in for Tart used only by ManualMachineProcessTests. State lives under $TART_HOME/vms/<name>/:
// `state` holds running or stopped, `exit-now` makes `run` exit at once, `refuse-shutdown` makes a macOS `exec` fail.
// A Linux request (`exec <name> sh -c ...`) runs in /bin/sh with PATH set to the machine's `guest-bin` stubs only.
#include <dirent.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static char path[4096];

static const char *vm(const char *name, const char *file) {
    snprintf(path, sizeof path, "%s/vms/%s%s%s", getenv("TART_HOME"), name, file ? "/" : "", file ? file : "");
    return path;
}

static void write_state(const char *name, const char *state) {
    FILE *f = fopen(vm(name, "state"), "w");
    if (f) { fputs(state, f); fclose(f); }
}

static int is_running(const char *name) {
    char buffer[16] = {0};
    FILE *f = fopen(vm(name, "state"), "r");
    if (!f) return 0;
    fgets(buffer, sizeof buffer, f);
    fclose(f);
    return strcmp(buffer, "running") == 0;
}

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    const char *command = argv[1];
    if (strcmp(command, "run") == 0 && argc > 2 && strcmp(argv[2], "--help") == 0) {
        puts("  --no-clipboard          Disable clipboard sharing between host and guest.");
        return 0;
    }
    if (strcmp(command, "run") == 0) {
        const char *name = argv[argc - 1];
        if (access(vm(name, "exit-now"), F_OK) == 0) return 3;
        int config = open(vm(name, "config.json"), O_RDONLY);
        write_state(name, "running");
        while (is_running(name)) usleep(50000);
        close(config);
        return 0;
    }
    if (strcmp(command, "exec") == 0 && argc > 3 && strcmp(argv[3], "sh") == 0) {
        static char guest[4096];
        snprintf(guest, sizeof guest, "%s", vm(argv[2], NULL));
        setenv("GUEST", guest, 1);
        setenv("PATH", vm(argv[2], "guest-bin"), 1);
        unsetenv("ENV");
        unsetenv("BASH_ENV");
        execv("/bin/sh", argv + 3);
        return 127;
    }
    if (strcmp(command, "exec") == 0 && argc > 2) {
        if (access(vm(argv[2], "refuse-shutdown"), F_OK) == 0) return 1;
        write_state(argv[2], "stopped");
        return 0;
    }
    if (strcmp(command, "clone") == 0 && argc > 3) {
        mkdir(vm(argv[3], NULL), 0755);
        FILE *f = fopen(vm(argv[3], "config.json"), "w");
        if (f) { fputs("{}", f); fclose(f); }
        return 0;
    }
    if (strcmp(command, "get") == 0) {
        puts("{\"OS\":\"linux\",\"CPU\":2,\"Memory\":2048}");
        return 0;
    }
    if (strcmp(command, "list") == 0) {
        DIR *dir = opendir(vm("", NULL));
        if (!dir) return 1;
        struct dirent *entry;
        int first = 1;
        printf("[");
        while ((entry = readdir(dir))) {
            if (entry->d_name[0] == '.') continue;
            printf("%s{\"Name\":\"%s\",\"State\":\"%s\"}", first ? "" : ",", entry->d_name, is_running(entry->d_name) ? "running" : "stopped");
            first = 0;
        }
        printf("]\n");
        closedir(dir);
        return 0;
    }
    return 2;
}
"""#
}

private final class ScriptedActivations: @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes: [TartManualMachineHost.WindowActivation]
    private var stored: [Int32] = []

    init(_ outcomes: [TartManualMachineHost.WindowActivation]) {
        self.outcomes = outcomes
    }

    var pids: [Int32] { lock.withLock { stored } }

    func next(_ pid: Int32) -> TartManualMachineHost.WindowActivation {
        lock.withLock {
            stored.append(pid)
            return outcomes.removeFirst()
        }
    }
}

private final class Activations: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Int32] = []
    var values: [Int32] { lock.withLock { stored } }
    func append(_ pid: Int32) { lock.withLock { stored.append(pid) } }
}

@MainActor
private final class CountingAdmission: ManualMachineAdmission {
    var held: [String] = []

    func admitNow(slot: String, template: String) async throws -> AdmissionClaim {
        held.append(slot)
        return AdmissionClaim(slot: slot)
    }

    func admitNow(slot: String, spec: GuestSpec) async throws -> AdmissionClaim {
        try await admitNow(slot: slot, template: slot)
    }

    func release(_ claim: AdmissionClaim) async {
        held.removeAll { $0 == claim.slot }
    }
}

private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else {
            throw ManualMachineError.unavailable("timed out")
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}
