import Foundation

struct LauncherClaim {
    var claim: AdmissionClaim
    var guestsBefore: Int
    var releaseAfter: ContinuousClock.Instant
}

/// VMs another tool starts and stops, driven through the commands saved for each.
extension ManualMachines {
    /// Adds a VM that another tool starts and stops. Nothing is run: the commands are only saved.
    public func addLauncher(_ machine: LauncherMachine) async throws {
        try requireWritableStore()
        guard launcherHost != nil, launcherStore != nil else {
            throw ManualMachineError.unavailable("This build cannot run launcher commands")
        }
        if let problem = machine.problem(existing: Set(launchers.map(\.name)), reserved: reservedNames()) {
            throw ManualMachineError.invalidName(problem)
        }
        launchers.append(machine)
        persistLaunchers()
        await readStates()
    }

    func launcher(_ id: ManualMachineID) -> LauncherMachine? {
        id.isLauncher ? launchers.first { $0.id == id } : nil
    }

    func launcherState(_ launcher: LauncherMachine) async -> ManualMachineState {
        guard let launcherHost else {
            return .unknown("this build cannot run launcher commands")
        }
        return await Self.readState(of: launcher, host: launcherHost, timeout: statusTimeout)
    }

    nonisolated static func readState(
        of launcher: LauncherMachine, host: LauncherHost, timeout: Duration
    ) async -> ManualMachineState {
        do {
            let result = try await host.run(launcher.statusCommand, timeout: timeout)
            return LauncherStatus.state(exitStatus: result.exitStatus, output: result.output)
        } catch LauncherCommandError.timedOut {
            return .unknown("its status command did not answer within \(timeout.components.seconds) s")
        } catch {
            return .unknown(error.localizedDescription)
        }
    }

    func readLauncherStates() async -> [ManualMachineID: ManualMachineState] {
        guard let launcherHost else {
            return [:]
        }
        let timeout = statusTimeout
        return await withTaskGroup(of: (ManualMachineID, ManualMachineState).self) { group in
            for launcher in launchers {
                group.addTask {
                    (launcher.id, await Self.readState(of: launcher, host: launcherHost, timeout: timeout))
                }
            }
            var states: [ManualMachineID: ManualMachineState] = [:]
            for await (id, state) in group {
                states[id] = state
            }
            return states
        }
    }

    /// Frees a launcher start's reservation once its guest is counted by the host's own inventory, or once it has
    /// had time to appear there.
    func settleLauncherClaims(_ states: [ManualMachineID: ManualMachineState]) async {
        guard !launcherClaims.isEmpty else {
            return
        }
        let visible = await host.runningGuests().other
        for (id, entry) in launcherClaims {
            // A VM that names its guest is counted once that guest runs; otherwise once any guest has appeared.
            let appeared: Bool
            if let name = launcher(id)?.guestName {
                appeared = visible.contains { $0.displayName == name }
            } else {
                appeared = visible.count > entry.guestsBefore
            }
            let isCounted = states[id] == .running && appeared
            guard isCounted || ContinuousClock.now >= entry.releaseAfter else {
                continue
            }
            launcherClaims[id] = nil
            await admission.release(entry.claim)
        }
    }

    /// Reserves capacity for the configured size, runs the start command, and waits, bounded, for the status command to
    /// say running. A refusal or a failed command ends with nothing reserved and nothing started by Tartelet.
    func startLauncher(_ launcher: LauncherMachine, abandoned: () -> Bool) async throws {
        let id = launcher.id
        transitions[id] = .starting
        update(id) { $0.state = .starting }
        let claim: AdmissionClaim
        do {
            claim = try await admission.admitNow(slot: launcher.slot, spec: launcher.spec)
            if abandoned() {
                await admission.release(claim)
                throw CancellationError()
            }
        } catch {
            transitions[id] = nil
            await readStates()
            throw error
        }
        let guestsBefore = await host.runningGuests().other.count
        let deadline = ContinuousClock.now + startTimeout
        do {
            let result = try await runLauncherCommand(
                launcher.startCommand, as: "start", for: launcher, timeout: startTimeout
            )
            guard result.exitStatus == 0 else {
                throw ManualMachineError.startFailed(
                    "The start command of \(launcher.name) exited with status \(result.exitStatus)\(result.detail). "
                        + "Nothing was started by Tartelet; Start checks capacity again."
                )
            }
        } catch {
            await admission.release(claim)
            transitions[id] = nil
            await readStates()
            throw error
        }
        launcherClaims[id] = LauncherClaim(
            claim: claim, guestsBefore: guestsBefore, releaseAfter: deadline + launcherSettle
        )
        while true {
            if await launcherState(launcher) == .running {
                transitions[id] = nil
                await readStates()
                return
            }
            guard ContinuousClock.now < deadline else {
                transitions[id] = nil
                await readStates()
                throw ManualMachineError.commandTimedOut(
                    "The start command of \(launcher.name) finished, but its status command has not said "
                        + "running within \(startTimeout.components.seconds) s. Its capacity stays reserved briefly."
                )
            }
            try? await Task.sleep(for: pollInterval)
        }
    }

    /// Runs the stop command and waits until the status command says stopped. The VM's process is never signalled:
    /// when the command fails or the wait ends, the VM keeps running exactly as it was.
    func stopLauncher(_ launcher: LauncherMachine) async throws -> ManualShutdownOutcome {
        let id = launcher.id
        transitions[id] = .stopping
        update(id) { $0.state = .stopping }
        let deadline = ContinuousClock.now + shutdownTimeout
        do {
            let result = try await runLauncherCommand(
                launcher.stopCommand, as: "stop", for: launcher, timeout: shutdownTimeout
            )
            guard result.exitStatus == 0 else {
                throw ManualMachineError.stopFailed(
                    "The stop command of \(launcher.name) exited with status \(result.exitStatus)\(result.detail). "
                        + "Nothing was forced."
                )
            }
        } catch {
            transitions[id] = nil
            await readStates()
            throw error
        }
        var stopped = await launcherState(launcher) == .stopped
        while !stopped, ContinuousClock.now < deadline {
            try? await Task.sleep(for: pollInterval)
            stopped = await launcherState(launcher) == .stopped
        }
        transitions[id] = nil
        await readStates()
        return stopped ? .stopped : .stillRunning
    }

    func runLauncherCommand(
        _ command: String, as role: String, for launcher: LauncherMachine, timeout: Duration
    ) async throws -> LauncherResult {
        guard let launcherHost else {
            throw ManualMachineError.unavailable("This build cannot run launcher commands")
        }
        do {
            return try await launcherHost.run(command, timeout: timeout)
        } catch LauncherCommandError.timedOut {
            throw ManualMachineError.commandTimedOut(
                "The \(role) command of \(launcher.name) did not finish within \(timeout.components.seconds) s and "
                    + "was ended. Tartelet signals only that command, but a launcher that runs the VM as its own child ends "
                    + "the VM with it; check its status."
            )
        } catch {
            throw ManualMachineError.unavailable(
                "The \(role) command of \(launcher.name) could not be run: \(error.localizedDescription)"
            )
        }
    }

    func persistLaunchers() {
        guard storeProblem == nil, let launcherStore else {
            return
        }
        do {
            try launcherStore.save(launchers)
        } catch {
            storeProblem = "The list of launcher VMs could not be saved (\(error.localizedDescription))."
        }
    }
}
