import ControlProtocol
import Foundation
import SettingsDomain
import VirtualMachineDomain

extension ControlService {
    /// `layout size`: reads the host, the pools, the machines and the history, proposes, and changes nothing.
    func sizeReply(_ invocation: ControlInvocation, readOnly: Bool = false) async -> Data {
        let needs: VMLayout.HostNeeds?
        switch hostNeeds(invocation, host: HostIdentity.current(), readOnly: readOnly) {
        case let .success(found):
            needs = found
        case let .failure(refusal):
            return refusal.data
        }
        let own = await manualMachines.ownGuestNames()
        return await withLocalImages { images, staleReferences in
            var templates: [RunnerPool: String] = [:]
            for pool in RunnerPool.allCases {
                templates[pool] = settingsStore[pool: pool, \.virtualMachine].templateName
            }
            let reading: HostCapacityReading
            do {
                reading = try await readCapacity(templates)
            } catch {
                return ControlJSON.failure(.refused, code: "unavailable", message: error.localizedDescription, app: app)
            }
            let counts = Dictionary(uniqueKeysWithValues: RunnerPool.allCases.map { ($0, settingsStore[pool: $0, \.numberOfVirtualMachines]) })
            let options = VMSizing.Options(
                targetQueueP90Seconds: invocation.counts["--target-queue-p90"], devShare: ControlCommands.devShare(invocation),
                hostNeeds: needs
            )
            var input = SizingInput.make(
                reading: reading, machines: layoutMachines(images, ownGuests: own), pools: SizingInput.Pools(counts: counts, maximums: maximumCounts, templates: templates),
                history: SizingHistory.make(analyticsCommands().currentSnapshot(), now: now()), options: options,
                isProtected: { manualMachines.isProtected($0) }
            )
            input.staleReferences = staleReferences
            var proposal = VMSizing.recommend(input)
            proposal.dryRun = invocation.switches.contains("--dry-run")
            return ControlJSON.line(ControlReply(app: app, result: proposal))
        }
    }
}
