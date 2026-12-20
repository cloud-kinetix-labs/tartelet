import GitHubDomain

public protocol GitHubActionsRunnerConfiguration {
    /// The pool whose guests this configuration registers; a guest of another platform is refused.
    var pool: RunnerPool { get }
    var runnerDisableDefaultLabels: Bool { get }
    var runnerDisableUpdates: Bool { get }
    var runnerScope: GitHubRunnerScope { get }
    var runnerLabels: String { get }
    var runnerGroup: String { get }
    var runnerName: String { get }
    /// When true, the guest is told where to drop cache and selective-execution hook reports.
    var analyticsHooksEnabled: Bool { get }
}

public extension GitHubActionsRunnerConfiguration {
    var analyticsHooksEnabled: Bool { false }
}
