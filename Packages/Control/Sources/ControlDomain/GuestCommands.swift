import ControlProtocol
import Foundation
import SettingsDomain
import VirtualMachineDomain

/// `tartelet vm ip` and `tartelet vm wait`. Neither starts or resumes a VM, and SSH never prints the guest login.
@MainActor
struct GuestCommands {
    let manualMachines: ManualMachines
    let sshCredentialsStores: [RunnerPool: VirtualMachineSSHCredentialsStore]
    let sshProbe: GuestSSHProbe
    let app: ControlAppInfo

    func ip(_ invocation: ControlInvocation) async -> Data {
        let name = invocation.arguments[0]
        let wait = invocation.counts["--wait"]
        return await run {
            try await address(of: name, wait: wait)
        } success: { address in
            reply(AddressProjection(name: name, address: address))
        }
    }

    func wait(_ invocation: ControlInvocation) async -> Data {
        let name = invocation.arguments[0]
        let timeout = invocation.counts["--timeout"] ?? ControlCommands.defaultWaitTimeout
        let wantsSSH = invocation.switches.contains("--ssh")
        return await run {
            try await ready(name: name, timeout: timeout, ssh: wantsSSH)
        } success: { sshReady in
            reply(WaitProjection(name: name, state: "running", sshReady: sshReady))
        }
    }
}

private extension GuestCommands {
    func address(of name: String, wait: Int?) async throws -> String {
        try await refresh()
        if wait == nil {
            return try await manualMachines.readGuestAddress(of: name)
        }
        let deadline = ContinuousClock.now + .seconds(wait ?? 0)
        while true {
            try Task.checkCancellation()
            try await refresh()
            do {
                return try await manualMachines.readGuestAddress(of: name)
            } catch let error as GuestAccessError where error.code == .noAddress {
                guard ContinuousClock.now < deadline else {
                    throw GuestAccessError(
                        .timedOut, "\(name) had no IP address after \(wait ?? 0) s. The VM was not started."
                    )
                }
                try await Task.sleep(for: manualMachines.pollInterval)
            }
        }
    }

    func ready(name: String, timeout: Int, ssh: Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while true {
            try Task.checkCancellation()
            try await refresh()
            let machine = try manualMachines.listedMachine(named: name)
            if machine.state == .running {
                if !ssh {
                    return false
                }
                if try await sshAnswers(machine) {
                    return true
                }
            }
            guard ContinuousClock.now < deadline else {
                let reason = ssh
                    ? "\(name) was not ready for SSH after \(timeout) s. The VM was not started."
                    : "\(name) was not running after \(timeout) s. The VM was not started."
                throw GuestAccessError(.timedOut, reason)
            }
            try await Task.sleep(for: manualMachines.pollInterval)
        }
    }

    func sshAnswers(_ machine: ManualMachine) async throws -> Bool {
        let target: GuestSSHTarget
        do {
            target = try await manualMachines.readGuestSSHTarget(of: machine.id.name)
        } catch let error as GuestAccessError
            where error.code == .noAddress || error.code == .notRunning || error.code == .noRoute {
            return false
        }
        let pool: RunnerPool = target.os == .linux ? .linux : .macOS
        let store = sshCredentialsStores[pool]
        let username = store?.username ?? ""
        let password = store?.password ?? ""
        guard !username.isEmpty, !password.isEmpty else {
            throw GuestAccessError(
                .missingSSHCredentials,
                "SSH was asked for, but the \(pool.rawValue) guest login is not set. Nothing about the login is printed."
            )
        }
        return await sshProbe.answers(host: target.address, username: username, password: password)
    }

    func refresh() async throws {
        try Task.checkCancellation()
        await manualMachines.refresh()
        try Task.checkCancellation()
        if let problem = manualMachines.storeProblem {
            throw GuestAccessError(.tart, problem)
        }
    }

    func run<Value>(
        _ work: () async throws -> Value, success: (Value) -> Data
    ) async -> Data {
        do {
            return success(try await work())
        } catch is CancellationError {
            return ControlJSON.failure(
                .refused, code: "cancelled",
                message: "The command stopped waiting before this ran, so nothing was changed.",
                app: app
            )
        } catch let error as GuestAccessError {
            return ControlJSON.failure(
                ControlCommands.GuestErrors.exit(for: error.code.rawValue),
                code: error.code.rawValue, message: error.message, app: app
            )
        } catch {
            return ControlJSON.failure(.internalError, code: "internal", message: error.localizedDescription, app: app)
        }
    }

    func reply(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }
}

private struct AddressProjection: Encodable {
    var name: String
    var address: String
}

private struct WaitProjection: Encodable {
    var name: String
    var state: String
    var sshReady: Bool

    enum CodingKeys: String, CodingKey {
        case name
        case state
        case ssh
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(state, forKey: .state)
        if sshReady {
            try container.encode(true, forKey: .ssh)
        }
    }
}
