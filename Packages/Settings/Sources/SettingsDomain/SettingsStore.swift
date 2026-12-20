import GitHubDomain
import SwiftUI
import VirtualMachineDomain

public protocol SettingsStore: AnyObject {
    var applicationUIMode: ApplicationUIMode { get set }
    var tartHomeFolderURL: URL? { get set }
    var virtualMachine: VirtualMachine { get set }
    var numberOfVirtualMachines: Int { get set }
    var startVirtualMachinesOnLaunch: Bool { get set }
    /// When true, Tartelet's headless daemon starts at login and restores pools and the slots plan.
    var launchAtLogin: Bool { get set }
    /// When true, Tartelet keeps the Mac from idle sleep while a runner pool or slots role VM is running.
    var keepAwake: Bool { get set }
    /// Another tool serves this Mac's runner jobs, so the pools stay stopped here and need no GitHub setup.
    var runnersServedElsewhere: Bool { get set }
    /// The highest memory pressure at which a start is still admitted: normal or warning. Critical always holds one.
    var highestStartPressure: MemoryPressure { get set }
    /// Virtual CPUs that may be promised per physical core, from 1 to 4. One keeps every guest on its own core.
    var cpuOvercommit: Int { get set }
    /// Local user names granted read-only access to the control socket, comma-separated. Empty grants nobody.
    var controlReadOnlyUsers: String { get set }
    /// Repositories whose workflows may submit cache and selective-execution hook reports, comma-separated `owner/name`.
    /// Empty, with `analyticsHookTemplates` also empty, collects nothing.
    var analyticsHookRepositories: String { get set }
    /// Runner templates whose images may submit cache and selective-execution hook reports, comma-separated.
    /// Empty, with `analyticsHookRepositories` also empty, collects nothing.
    var analyticsHookTemplates: String { get set }
    /// The auto-tuning controller's switch and guardrails.
    var autotune: AutotuneSettings { get set }
    var gitHubPrivateKeyName: String? { get set }
    var gitHubRunnerDisableUpdates: Bool { get set }
    var gitHubRunnerLabels: String { get set }
    var gitHubRunnerGroup: String { get set }
    var gitHubRunnerName: String { get set }
    var gitHubRunnerDisableDefaultLabels: Bool { get set }
    var githubRunnerScope: GitHubRunnerScope { get set }
    var linuxVirtualMachine: VirtualMachine { get set }
    var numberOfLinuxVirtualMachines: Int { get set }
    var linuxGitHubRunnerDisableUpdates: Bool { get set }
    var linuxGitHubRunnerLabels: String { get set }
    var linuxGitHubRunnerGroup: String { get set }
    var linuxGitHubRunnerName: String { get set }
    var linuxGitHubRunnerDisableDefaultLabels: Bool { get set }
}
