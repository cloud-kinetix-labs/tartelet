import GitHubDomain
import VirtualMachineDomain

struct FakeRunnerConfiguration: GitHubActionsRunnerConfiguration {
    var pool: RunnerPool = .macOS
    var runnerDisableDefaultLabels = true
    var runnerDisableUpdates = true
    var runnerScope: GitHubRunnerScope = .organization
    var runnerLabels = "tartelet-trial,label with space"
    var runnerGroup = "Trial Group"
    var runnerName = "Trial Runner"
    var analyticsHooksEnabled = false
}

struct FakeVirtualMachineName: VirtualMachine {
    let name: String
    let canStart = true

    func start() async throws {}

    func clone(named newName: String) async throws -> VirtualMachine {
        Self(name: newName)
    }

    func delete() async throws {}

    func getIPAddress() async throws -> String {
        "192.0.2.1"
    }
}
