import Foundation

struct LauncherClaim {
    var claim: AdmissionClaim
    var guestsBefore: Int
    var releaseAfter: ContinuousClock.Instant
}

/// VMs another tool starts and stops, driven through the commands saved for each.
extension ManualMachines {
    /// Adds a VM that another tool starts and stops. Nothing is run: the commands are only saved.
    public func addLauncher(_ machine: LauncherMachine, dryRun: Bool = false) async throws {
        try requireWritableStore()
        guard launcherHost != nil, launcherStore != nil else {
            throw ManualMachineError.unavailable("This build cannot run launcher commands")
        }
        if let problem = machine.problem(existing: Set(launchers.map(\.name)), reserved: reservedNames()) {
            throw ManualMachineError.invalidName(problem)
        }
        guard !dryRun else {
            return
        }
        launchers.append(machine)
        persistLaunchers()
        await readStates()
    }

    /// Replaces the saved commands and size of a launcher VM already on the list. The name stays the same.
    public func updateLauncher(_ machine: LauncherMachine, dryRun: Bool = false) async throws {
        try requireWritableStore()
        guard launcherHost != nil, launcherStore != nil else {
            throw ManualMachineError.unavailable("This build cannot run launcher commands")
        }
        guard let index = launchers.firstIndex(where: { $0.name == machine.name }) else {
            throw ManualMachineError.unavailable("No launcher VM is named \(machine.name)")
        }
        let others = Set(launchers.map(\.name).filter { $0 != machine.name })
        if let problem = machine.problem(existing: others, reserved: reservedNames()) {
            throw ManualMachineError.invalidName(problem)
        }
        guard !dryRun else {
            return
        }
        launchers[index] = machine
        persistLaunchers()
        await readStates()
    }

    public func launcherNamed(_ name: String) -> LauncherMachine? {
        launchers.first { $0.name == name }
    }

    /// The launcher VM whose guest name, or else its own name, is `name`.
    public func launcherClaiming(_ name: String) -> LauncherMachine? {
        launchers.first { $0.tartGuestName == name || $0.name == name }
    }

    func launcher(_ id: ManualMachineID) -> LauncherMachine? {
        id.isLauncher ? launchers.first { $0.id == id } : nil
    }

    func launcherState(_ launcher: LauncherMachine) async -> ManualMachineState {
        guard let launcherHost else {
            return .unknown("this build cannot run launcher commands")
        }
        return await Self.readState(of: launcher, host: launcherHost, timeout: statusTimeout).state
    }

    /// The state its status command reports and, only while the VM runs, the process that command names as its own.
    nonisolated static func readState(
        of launcher: LauncherMachine, host: LauncherHost, timeout: Duration
    ) async -> (state: ManualMachineState, processID: Int32?) {
        do {
            let result = try await host.run(launcher.statusCommand, timeout: timeout)
            let state = LauncherStatus.state(exitStatus: result.exitStatus, output: result.output)
            return (state, state == .running ? LauncherStatus.processID(output: result.output) : nil)
        } catch LauncherCommandError.timedOut {
            return (.unknown("its status command did not answer within \(timeout.components.seconds) s"), nil)
        } catch {
            return (.unknown(error.localizedDescription), nil)
        }
    }

    func readLauncherStates() async -> [ManualMachineID: ManualMachineState] {
        guard let launcherHost else {
            launcherProcessIDs = [:]
            return [:]
        }
        let timeout = statusTimeout
        let readings = await withTaskGroup(of: (ManualMachineID, (state: ManualMachineState, processID: Int32?)).self) { group in
            for launcher in launchers {
                group.addTask {
                    (launcher.id, await Self.readState(of: launcher, host: launcherHost, timeout: timeout))
                }
            }
            var readings: [ManualMachineID: (state: ManualMachineState, processID: Int32?)] = [:]
            for await (id, reading) in group {
                readings[id] = reading
            }
            return readings
        }
        launcherProcessIDs = readings.compactMapValues(\.processID)
        return readings.mapValues(\.state)
    }

    /// Splits the guests outside Tart into the one each launcher VM runs and the rest, which are unknown to Tartelet.
    /// A guest carrying the exact name a VM declares is that VM's. A VM whose declared name matches nothing, or that
    /// declares none, owns the one still unclaimed guest that is, or was started under, the process its status line
    /// names. With two such guests, none, or a process that more than one VM names, it owns nothing, so a guess
    /// never hides a guest.
    static func claimGuests(
        _ guests: [RunningGuest], by launchers: [LauncherMachine], processIDs: [ManualMachineID: Int32]
    ) -> (own: [ManualMachineID: RunningGuest], unclaimed: [RunningGuest]) {
        let declared = Set(launchers.compactMap(\.guestName))
        var claimed = Set(guests.filter { $0.displayName.map(declared.contains) == true }.map(\.vmDirectory))
        var own: [ManualMachineID: RunningGuest] = [:]
        for launcher in launchers {
            if let name = launcher.guestName, let guest = guests.first(where: { $0.displayName == name }) {
                own[launcher.id] = guest
            }
        }
        let namedBy = Dictionary(grouping: processIDs.values) { $0 }
        // A claim can leave another VM with exactly one candidate, so go on until a pass claims nothing, whatever the order.
        var claimedInPass = true
        while claimedInPass {
            claimedInPass = false
            for launcher in launchers where own[launcher.id] == nil {
                guard let process = processIDs[launcher.id], namedBy[process]?.count == 1 else {
                    continue
                }
                let started = guests.filter { !claimed.contains($0.vmDirectory) && $0.processLineage.contains(process) }
                if started.count == 1, let guest = started.first {
                    own[launcher.id] = guest
                    claimed.insert(guest.vmDirectory)
                    claimedInPass = true
                }
            }
        }
        return (own, guests.filter { !claimed.contains($0.vmDirectory) })
    }

    func claimGuests() {
        (launcherGuests, otherGuests) = Self.claimGuests(runningOtherGuests, by: launchers, processIDs: launcherProcessIDs)
    }

    /// Frees a launcher start's reservation once its guest is counted by the host's own inventory, or once it has
    /// had time to appear there.
    func settleLauncherClaims(_ states: [ManualMachineID: ManualMachineState]) async {
        guard !launcherClaims.isEmpty else {
            return
        }
        let visible = await host.runningGuests().other
        let own = Self.claimGuests(visible, by: launchers, processIDs: launcherProcessIDs).own
        for (id, entry) in launcherClaims {
            // A VM whose own guest is known is counted once that guest runs; one that names its guest waits for that
            // guest; otherwise once any guest has appeared.
            let appeared: Bool
            if own[id] != nil {
                appeared = true
            } else if launcher(id)?.guestName != nil {
                appeared = false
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
