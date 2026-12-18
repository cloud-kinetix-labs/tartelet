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
            var config = observation.config
            config.settledGeneration = plan.generation
            try? store.saveConfig(config)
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
                await stop(id)
            case .start:
                await start(id)
                return
            case .waitPool:
                continue
            }
        }
    }

    func stop(_ id: ManualMachineID) async {
        do {
            if try await manualMachines.requestShutdown(id) == .stillRunning {
                record(.stop, id, .stopRefused, "\(id.name) was asked to stop but still runs; nothing was forced.")
            } else {
                failures[id.name] = nil
            }
        } catch {
            record(.stop, id, .stopRefused, "\(id.name)'s stop was refused: \(error.localizedDescription)")
        }
    }

    func start(_ id: ManualMachineID) async {
        do {
            try await manualMachines.start(id)
            failures[id.name] = nil
        } catch let refusal as CapacityRefusal {
            record(.start, id, .capacity, refusal.localizedDescription)
        } catch {
            record(.start, id, .startFailed, "\(id.name) did not start: \(error.localizedDescription)")
        }
    }

    func record(_ action: SlotFailure.Action, _ id: ManualMachineID, _ code: SlotBlock.Code, _ message: String) {
        let retryAt = now().addingTimeInterval(retryAfter)
        failures[id.name] = SlotFailure(
            action: action, code: code, message: message + " Retried at \(retryAt.formatted(.iso8601)).", retryAt: retryAt
        )
    }
}
