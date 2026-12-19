import Foundation

/// Restarts a role VM that stopped on its own, while the plan still gives it a seat.
extension SlotController {
    /// Records that Tartelet asked this VM to stop, so the stop is not treated as unexpected.
    public func noteStopRequested(_ name: String) {
        requestedStops.insert(name)
    }

    /// The stop was refused, so the VM is still running and a later crash is unexpected again.
    public func noteStopRefused(_ name: String) {
        requestedStops.remove(name)
    }

    func noteRoleStates(_ observation: SlotObservation) {
        let wanted = Set(observation.plan?.vms ?? [])
        let restarting = Set(observation.config.restart)
        for role in observation.inventory.roles {
            let previous = lastRoleStates[role.name]
            if requestedStops.contains(role.name) {
                if role.state == .stopped {
                    requestedStops.remove(role.name)
                    forgetRestarts(role.name)
                }
            } else if observation.isCarriedOut, sawRoleStates, previous?.holdsSeat == true, role.state == .stopped,
                      restarting.contains(role.name), wanted.contains(role.name), restarts[role.name] == nil {
                restarts[role.name] = stateAfterUnexpectedStop(of: role.name)
            }
            if role.state == .running, restarts[role.name] != nil {
                forgetRestarts(role.name)
            }
            if !wanted.contains(role.name) || !restarting.contains(role.name) {
                forgetRestarts(role.name)
            }
            lastRoleStates[role.name] = role.state
        }
        sawRoleStates = true
    }

    /// A stop soon after a restart keeps the attempts already used, so a guest that boots and crashes again reaches the
    /// limit. A role that stayed up for the stable window starts over.
    private func stateAfterUnexpectedStop(of name: String) -> SlotRestartState {
        var attempts = 0
        if let streak = restartStreaks[name], now().timeIntervalSince(streak.startedAt) < restartStableWindow {
            attempts = streak.attempts
        }
        var state = SlotRestartState(attempts: attempts, nextAt: now().addingTimeInterval(restartBackoff))
        if attempts >= restartLimit {
            state.blocked = true
            onRestart?(SlotRestartAttempt(name: name, attempt: attempts, limit: restartLimit, outcome: "blocked"))
        }
        return state
    }

    /// Forgets a role's pending restart and the attempts it used, as when an operator stops it or the plan or setting changes.
    func forgetRestarts(_ name: String) {
        restarts[name] = nil
        restartStreaks[name] = nil
    }

    func overlayRestarts(_ assessment: SlotAssessment, _ observation: SlotObservation) -> SlotAssessment {
        guard observation.isCarriedOut else {
            return assessment
        }
        var assessment = assessment
        let wanted = Set(observation.plan?.vms ?? [])
        for (name, restart) in restarts where wanted.contains(name) {
            guard let role = observation.inventory.roles.first(where: { $0.name == name }), role.state == .stopped else {
                continue
            }
            if restart.blocked {
                assessment.blocked.append(SlotBlock(
                    code: .restartLimit, vm: name,
                    message: restart.reason
                        ?? "\(name) stopped unexpectedly and was not started again after \(restartLimit) attempts."
                ))
                continue
            }
            if let reason = restart.reason {
                assessment.blocked.append(SlotBlock(code: restart.code ?? .startFailed, vm: name, message: reason))
            }
            let ready = now() >= restart.nextAt && seatIsFree(observation)
            let detail: String?
            if now() < restart.nextAt {
                detail = "Restarted at \(restart.nextAt.formatted(.iso8601))."
            } else if !seatIsFree(observation) {
                detail = "It waits for a free seat."
            } else {
                detail = restart.reason
            }
            assessment.steps.append(SlotStep(action: .start, vm: name, ready: ready, detail: detail))
        }
        if !assessment.blocked.isEmpty {
            assessment.state = .blocked
        } else if !assessment.steps.isEmpty {
            assessment.state = .pending
        }
        return assessment
    }

    func restartUnexpectedStops() async {
        guard let observation = try? await observe(), observation.isCarriedOut, let plan = observation.plan else {
            return
        }
        for name in plan.vms {
            guard var restart = restarts[name], !restart.blocked else {
                continue
            }
            guard observation.config.restart.contains(name) else {
                forgetRestarts(name)
                continue
            }
            guard let role = observation.inventory.roles.first(where: { $0.name == name }), role.state == .stopped else {
                continue
            }
            guard now() >= restart.nextAt else {
                continue
            }
            guard seatIsFree(observation) else {
                continue
            }
            guard let id = observation.config.roles.first(where: { $0.name == name }) else {
                continue
            }
            restart.attempts += 1
            do {
                try await manualMachines.start(id)
                onRestart?(SlotRestartAttempt(name: name, attempt: restart.attempts, limit: restartLimit, outcome: "started"))
                restartStreaks[name] = SlotRestartStreak(attempts: restart.attempts, startedAt: now())
                restarts[name] = nil
            } catch let refusal as CapacityRefusal {
                restart.reason = refusal.localizedDescription
                restart.code = .capacity
                restart.nextAt = now().addingTimeInterval(restartBackoff)
                onRestart?(SlotRestartAttempt(name: name, attempt: restart.attempts, limit: restartLimit, outcome: "failed"))
                if restart.attempts >= restartLimit {
                    restart.blocked = true
                    restart.reason = "\(name) stopped unexpectedly and was not started again after \(restartLimit) attempts: "
                        + refusal.localizedDescription
                    onRestart?(SlotRestartAttempt(name: name, attempt: restart.attempts, limit: restartLimit, outcome: "blocked"))
                }
                restarts[name] = restart
            } catch {
                restart.reason = "\(name) did not start: \(error.localizedDescription)"
                restart.code = .startFailed
                restart.nextAt = now().addingTimeInterval(restartBackoff)
                onRestart?(SlotRestartAttempt(name: name, attempt: restart.attempts, limit: restartLimit, outcome: "failed"))
                if restart.attempts >= restartLimit {
                    restart.blocked = true
                    restart.reason = "\(name) stopped unexpectedly and was not started again after \(restartLimit) attempts. "
                        + error.localizedDescription
                    onRestart?(SlotRestartAttempt(name: name, attempt: restart.attempts, limit: restartLimit, outcome: "blocked"))
                }
                restarts[name] = restart
            }
            return
        }
    }

    /// A restart may start only when a macOS seat is free and the host count is known.
    func seatIsFree(_ observation: SlotObservation) -> Bool {
        guard let host = observation.inventory.hostMacOSGuests else {
            return false
        }
        return host < seats
    }
}
