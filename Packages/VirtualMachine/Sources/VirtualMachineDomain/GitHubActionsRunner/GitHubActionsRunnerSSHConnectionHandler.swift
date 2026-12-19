import Foundation
import GitHubDomain
import LoggingDomain
import SSHDomain

private enum GitHubActionsRunnerSSHConnectionHandlerError: LocalizedError {
    case organizationNameUnavailable
    case invalidRunnerURL
    case launchNotAcknowledged(virtualMachineName: String)
    case guestOutsidePool(virtualMachineName: String, guest: String, pool: String)

    var errorDescription: String? {
        switch self {
        case .organizationNameUnavailable:
            return "The organization name is unavailable"
        case .invalidRunnerURL:
            return "The runner URL is invalid. Ensure the organization name is correct"
        case let .launchNotAcknowledged(virtualMachineName):
            return "The virtual machine named \(virtualMachineName) did not confirm that the runner started"
        case let .guestOutsidePool(virtualMachineName, guest, pool):
            return "The virtual machine named \(virtualMachineName) runs \(guest), so it cannot join the \(pool) pool."
            + " Select a \(pool) template for this pool"
        }
    }
}

public struct GitHubActionsRunnerSSHConnectionHandler: VirtualMachineSSHConnectionHandler {
    private let logger: Logger
    private let client: GitHubClient
    private let credentialsStore: GitHubCredentialsStore
    private let configuration: GitHubActionsRunnerConfiguration
    private let didLaunchRunner: @Sendable (String) -> Void

    /// `didLaunchRunner` receives the virtual machine's name once the guest acknowledges the launch.
    public init(
        logger: Logger,
        client: GitHubClient,
        credentialsStore: GitHubCredentialsStore,
        configuration: GitHubActionsRunnerConfiguration,
        didLaunchRunner: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.logger = logger
        self.client = client
        self.credentialsStore = credentialsStore
        self.configuration = configuration
        self.didLaunchRunner = didLaunchRunner
    }

    public func didConnect(to virtualMachine: VirtualMachine, through connection: SSHConnection) async throws {
        let guest = try await detectGuest(of: virtualMachine, through: connection)
        guard guest.platform == configuration.pool.platform else {
            let error = GitHubActionsRunnerSSHConnectionHandlerError.guestOutsidePool(
                virtualMachineName: virtualMachine.name,
                guest: "\(guest)",
                pool: configuration.pool.title
            )
            logger.error("Not starting a runner: \(error.localizedDescription)")
            throw error
        }
        let startScript = try await makeStartScript(for: guest, on: virtualMachine)
        try await launch(startScript, on: guest, named: virtualMachine.name, through: connection)
        logger.info("Started the runner on the \(guest) guest \(virtualMachine.name)")
        didLaunchRunner(virtualMachine.name)
    }

    private func makeStartScript(for guest: GitHubActionsRunnerGuest, on virtualMachine: VirtualMachine) async throws -> GitHubActionsRunnerStartScript {
        let runnerURL = try await getRunnerURL()
        let appAccessToken = try await client.getAppAccessToken(runnerScope: configuration.runnerScope)
        let runnerDownloadURL = try await client.getRunnerDownloadURL(
            with: appAccessToken,
            runnerScope: configuration.runnerScope,
            platform: guest.platform
        )
        let runnerToken = try await client.getRunnerRegistrationToken(
            with: appAccessToken,
            runnerScope: configuration.runnerScope
        )
        return GitHubActionsRunnerStartScript(
            guest: guest,
            downloadURL: runnerDownloadURL,
            runnerURL: runnerURL,
            runnerName: runnerName(for: virtualMachine),
            labels: configuration.runnerLabels,
            group: configuration.runnerGroup,
            registrationToken: runnerToken.rawValue,
            disableUpdates: configuration.runnerDisableUpdates,
            disableDefaultLabels: configuration.runnerDisableDefaultLabels,
            analyticsHooksEnabled: configuration.analyticsHooksEnabled
        )
    }

    private func launch(
        _ startScript: GitHubActionsRunnerStartScript,
        on guest: GitHubActionsRunnerGuest,
        named name: String,
        through connection: SSHConnection
    ) async throws {
        let output: String
        do {
            output = try await connection.executeCommandReturningOutput(
                startScript.installAndLaunchCommand,
                maximumOutputSize: GitHubActionsRunnerStartScript.maximumLaunchOutputSize
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The SSH client throws when the launch command exits non-zero.
            logger.error("The \(guest) guest \(name) could not start the runner: \(error.localizedDescription)")
            throw GitHubActionsRunnerSSHConnectionHandlerError.launchNotAcknowledged(virtualMachineName: name)
        }
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.last == GitHubActionsRunnerStartScript.launchAcknowledgement else {
            logger.error("The \(guest) guest \(name) did not confirm that the runner started")
            throw GitHubActionsRunnerSSHConnectionHandlerError.launchNotAcknowledged(virtualMachineName: name)
        }
    }

    private func runnerName(for virtualMachine: VirtualMachine) -> String {
        let configuredRunnerName = configuration.runnerName

        // If no custom runner name is configured, use the VM name as-is
        if configuredRunnerName.isEmpty {
            return virtualMachine.name
        }

        // Extract the index suffix from VM names like "baseVM-1", "baseVM-2"
        let vmName = virtualMachine.name
        if let lastDashIndex = vmName.lastIndex(of: "-") {
            let indexString = String(vmName[vmName.index(after: lastDashIndex)...])
            if !indexString.isEmpty, Int(indexString) != nil {
                return "\(configuredRunnerName) \(indexString)"
            }
        }
        // Fallback to just the runner name if we can't extract an index
        return configuredRunnerName
    }
}

private extension GitHubActionsRunnerSSHConnectionHandler {
    private func detectGuest(
        of virtualMachine: VirtualMachine,
        through connection: SSHConnection
    ) async throws -> GitHubActionsRunnerGuest {
        let output = try await connection.executeCommandReturningOutput(
            GitHubActionsRunnerGuest.detectionCommand,
            maximumOutputSize: GitHubActionsRunnerGuest.maximumDetectionOutputSize
        )
        do {
            return try GitHubActionsRunnerGuest(unameOutput: output)
        } catch {
            logger.error("Not starting a runner on \(virtualMachine.name): \(error.localizedDescription)")
            throw error
        }
    }

    private func getRunnerURL() async throws -> URL {
        switch configuration.runnerScope {
        case .organization:
            let organizationName = try await getOrganizationName()
            guard let runnerURL = URL(string: "https://github.com/" + organizationName) else {
                logger.info("Invalid runner URL for organization with name \(organizationName)")
                throw GitHubActionsRunnerSSHConnectionHandlerError.invalidRunnerURL
            }
            return runnerURL
        case .repo:
            guard
                let ownerName = credentialsStore.ownerName,
                let repositoryName = credentialsStore.repositoryName,
                let runnerURL = URL(string: "https://github.com/\(ownerName)/\(repositoryName)")
            else {
                logger.info("Invalid runner URL for repository")
                throw GitHubActionsRunnerSSHConnectionHandlerError.invalidRunnerURL
            }
            return runnerURL
        }
    }

    private func getOrganizationName() async throws -> String {
        guard let organizationName = credentialsStore.organizationName else {
            logger.info("The GitHub organization name is not available")
            throw GitHubActionsRunnerSSHConnectionHandlerError.organizationNameUnavailable
        }
        return organizationName
    }
}
