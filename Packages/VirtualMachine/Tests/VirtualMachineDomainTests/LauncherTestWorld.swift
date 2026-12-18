@testable import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

@MainActor
struct LauncherWorld {
    let host = FakeManualHost()
    let store = FakeManualStore()
    let launcherStore = FakeLauncherStore()
    let admission: FakeManualAdmission
    let launcher = FakeLauncherHost()
    let machines: ManualMachines
    let vm: FakeLauncherHost.Machine

    init(
        status: String = "stopped",
        refusal: [CapacityHoldReason]? = nil,
        admissionDelay: Duration? = nil,
        settle: Duration = .milliseconds(10),
        reserved: Set<String> = []
    ) {
        admission = FakeManualAdmission(refusal: refusal)
        admission.delay = admissionDelay
        vm = launcher.add(.example(), status: status)
        machines = ManualMachines(
            host: host, store: store, admission: admission,
            selectedLibrary: { "/Example/tart-home" }, reservedNames: { reserved },
            shutdownTimeout: .milliseconds(30), startTimeout: .milliseconds(30), pollInterval: .milliseconds(1),
            launcherHost: launcher, launcherStore: launcherStore,
            statusTimeout: .milliseconds(30), launcherSettle: settle
        )
    }
}

func expectFailure(
    _ expression: @autoclosure () async throws -> some Any, _ message: String = "", line: UInt = #line
) async {
    do {
        _ = try await expression()
        XCTFail("Expected an error \(message)", line: line)
    } catch {}
}
