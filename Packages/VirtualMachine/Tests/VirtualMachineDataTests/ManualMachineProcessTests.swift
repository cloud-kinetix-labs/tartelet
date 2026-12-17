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
            activate: { activations.append($0); return true }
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

        try await machines.open(desk)
        try await machines.open(desk)
        XCTAssertEqual(activations.values.count, 2)
        XCTAssertEqual(Set(activations.values).count, 1, "repeated Open brings forward the same process")
        fixturePIDs = activations.values

        try Data().write(to: directory.appending(path: "home/vms/desk/refuse-shutdown"))
        do {
            try await machines.requestShutdown(desk)
            XCTFail("a refused request is reported")
        } catch {
            XCTAssertEqual(error as? ManualMachineError, .shutdownNotAccepted("Unexpected termination status: 1"))
        }
        XCTAssertEqual(machines.machine(desk)?.state, .running)
        XCTAssertEqual(kill(activations.values[0], 0), 0, "a refused shutdown leaves the process running")

        try FileManager.default.removeItem(at: directory.appending(path: "home/vms/desk/refuse-shutdown"))
        let outcome = try await machines.requestShutdown(desk)
        XCTAssertEqual(outcome, .stopped)
        try await waitUntil { kill(activations.values[0], 0) != 0 }

        let reloaded = make()
        await reloaded.refresh()
        XCTAssertEqual(Set(reloaded.machines.filter { $0.id.library == ManualMachineID.standardized(home) }.map(\.id.name)), ["desk", "broken"])
        XCTAssertEqual(reloaded.machine(desk)?.state, .stopped)
    }

    private static let source = #"""
// A stand-in for Tart used only by ManualMachineProcessTests. State lives under $TART_HOME/vms/<name>/:
// `state` holds running or stopped, `exit-now` makes `run` exit at once, `refuse-shutdown` makes `exec` fail.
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
