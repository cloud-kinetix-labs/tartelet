import Foundation

/// Carrying a plan out: stops and starts of role VMs only, each refusal recorded and retried, never forced.
extension SlotController {
    func carryOut() async {
        // Reading the host and every library is skipped while there is nothing to carry out.
        guard let pending = try? store.loadPlan(), let config = try? store.loadConfig(), pending.generation > config.settledGeneration else {
            return
        }
        guard let observation = try? await observe(), let plan = observation.plan, !observation.isCarriedOut,
              let assessment = observation.assessment else {
            return
        }
        if assessment.state == .settled {
            try? updateConfig(dryRun: false) { $0.settledGeneration = max($0.settledGeneration, plan.generation) }
            return
        }
        for step in assessment.steps where step.ready {
            // A newer plan saved during a long stop is carried out by the next pass, not by this one.
            guard (try? store.loadPlan())?.generation == plan.generation,
                  let name = step.vm, let id = observation.config.roles.first(where: { $0.name == name }) else {
                return
            }
            switch step.action {
            case .stop:
                await stop(id, generation: plan.generation)
            case .start:
                await start(id, generation: plan.generation)
                return
            case .waitPool:
                continue
            }
        }
    }

    func stop(_ id: ManualMachineID, generation: Int) async {
        do {
            if try await manualMachines.requestShutdown(id) == .stillRunning {
                record(.stop, id, .stopRefused, "\(id.name) was asked to stop but still runs; nothing was forced.", generation: generation)
            } else {
                failures[id.name] = nil
            }
        } catch {
            record(.stop, id, .stopRefused, "\(id.name)'s stop was refused: \(error.localizedDescription)", generation: generation)
        }
    }

    func start(_ id: ManualMachineID, generation: Int) async {
        do {
            try await manualMachines.start(id)
            failures[id.name] = nil
        } catch let refusal as CapacityRefusal {
            record(.start, id, .capacity, refusal.localizedDescription, generation: generation)
        } catch {
            record(.start, id, .startFailed, "\(id.name) did not start: \(error.localizedDescription)", generation: generation)
        }
    }

    /// A stop or start that began under an older generation and ends after a newer one was saved says nothing about it.
    func record(_ action: SlotFailure.Action, _ id: ManualMachineID, _ code: SlotBlock.Code, _ message: String, generation: Int) {
        guard generation == failuresGeneration else {
            return
        }
        let retryAt = now().addingTimeInterval(retryAfter)
        failures[id.name] = SlotFailure(
            action: action, code: code, message: message + " Retried at \(retryAt.formatted(.iso8601)).", retryAt: retryAt
        )
    }
}

extension SlotController {
    /// Reads the roles and presets again and saves `change` to them with no suspension in between, so two writes to the
    /// folder never undo each other's change.
    @discardableResult
    func updateConfig(dryRun: Bool, _ change: (inout SlotsConfig) throws -> Void) throws -> SlotsConfig {
        var config: SlotsConfig
        do {
            config = try store.loadConfig()
        } catch {
            throw SlotError(.storeUnreadable, "The roles and presets in \(store.directory) cannot be read (\(error.localizedDescription)).")
        }
        try change(&config)
        guard !dryRun else {
            return config
        }
        do {
            try store.saveConfig(config)
        } catch {
            throw SlotError(.planUnwritable, "The roles and presets could not be written to \(store.directory) (\(error.localizedDescription)).")
        }
        return config
    }
}
