import ControlProtocol
import Foundation
import SettingsDomain
import VirtualMachineDomain

/// What the layout commands and the listings that name where work runs read from the app's own objects.
extension ControlService {
    /// The host, then each pool's template as a VM: where a pool's jobs run.
    func statusPlaces() -> [VMLayout.Listed] {
        var places = [VMLayout.Listed.host(HostIdentity.current())]
        for pool in RunnerPool.allCases {
            guard let template = settingsStore[pool: pool, \.virtualMachine].templateName else {
                continue
            }
            places.append(VMLayout.Listed(
                where: "vm", name: template, system: pool == .macOS ? "darwin" : "linux",
                state: pools.fleet(pool).isStarted ? "running" : "stopped", detail: "template of the \(pool.rawValue) pool"
            ))
        }
        return places
    }

    /// Every machine name on this Mac a new VM's name must not collide with: the manual VM list and every local image.
    func layoutTakenNames() async -> Set<String> {
        var names = Set(manualMachines.machines.map(\.id.name))
        let templates = Set(RunnerPool.allCases.compactMap { settingsStore[pool: $0, \.virtualMachine].templateName })
        let roles = (try? slots?.taggedRoles()) ?? []
        if let inventory = try? await manualMachines.imageInventory(templates: templates, roles: roles) {
            names.formUnion(inventory.images.map(\.name))
            names.formUnion(inventory.staleReferences.map(\.name))
        }
        return names
    }

    /// `layout check` and `layout plan`: the same machines `images list` reads, judged against the VM layout convention.
    func layoutReply(_ invocation: ControlInvocation, readOnly: Bool = false) async -> Data {
        let host = HostIdentity.current()
        let needs: VMLayout.HostNeeds?
        switch hostNeeds(invocation, host: host, readOnly: readOnly) {
        case let .success(found):
            needs = found
        case let .failure(refusal):
            return refusal.data
        }
        let own = await manualMachines.ownGuestNames()
        let running = await runningGuests()
        return await withLocalImages { images, staleReferences in
            let listed = layoutMachines(images, ownGuests: own)
            let elsewhere = VMLayout.Machine.unlisted(running.guests, images: images, machines: listed) { launcher in
                [own[launcher], manualMachines.launcherNamed(launcher)?.tartGuestName].compactMap { $0 }
            }
            let machines = listed + elsewhere
            return invocation.command.words == ["layout", "plan"]
                ? json(VMLayout.plan(
                    machines, host: host, needs: needs, staleReferences: staleReferences, guestsUnknownReason: running.unknownReason
                ))
                : json(VMLayout.check(
                    machines, host: host, needs: needs, staleReferences: staleReferences, guestsUnknownReason: running.unknownReason
                ))
        }
    }

    /// Every guest running now, whichever tool runs it, as the capacity check counts them.
    private func runningGuests() async -> (guests: [RunningGuest], unknownReason: String?) {
        do {
            switch try await readCapacity([:]).snapshot.guests {
            case let .known(guests):
                return (guests, nil)
            case let .unknown(reason):
                return ([], reason)
            }
        } catch {
            return ([], error.localizedDescription)
        }
    }

    struct Refusal: Error {
        var data: Data
    }

    /// The stages that need the host, from `--needs` and `--project`; nil when neither was given. A read-only caller may name
    /// traits but not a folder: reading one would show it the owner's files.
    func hostNeeds(_ invocation: ControlInvocation, host: VMLayout.HostPlace, readOnly: Bool) -> Result<VMLayout.HostNeeds?, Refusal> {
        var traits = ControlCommands.needsTraits(invocation) ?? []
        var evidence: [String] = []
        var notes: [String] = []
        var asked = invocation.strings["--needs"] != nil
        if let project = invocation.strings["--project"]?.first {
            if readOnly {
                return .failure(Refusal(data: ControlJSON.failure(
                    .forbidden, code: "readOnly",
                    message: "A read-only caller may not use --project, which reads a folder as the app's owner. Use --needs.", app: app
                )))
            }
            do {
                let reading = try ProjectTraits.read(at: project)
                traits.formUnion(reading.traits)
                evidence = reading.evidence
                notes = reading.notes
                asked = true
            } catch {
                return .failure(Refusal(data: ControlJSON.failure(
                    .refused, code: "projectUnreadable", message: "\(project) is not a folder Tartelet can read.", app: app
                )))
            }
        }
        return .success(asked ? VMLayout.needs(traits: traits, evidence: evidence, notes: notes, host: host) : nil)
    }

    /// The machines `images list` reads, with what the layout also needs: protection, the pool a template serves, the library,
    /// and the guest a launcher VM really runs.
    func layoutMachines(_ images: [LocalImage], ownGuests: [String: String] = [:]) -> [VMLayout.Machine] {
        let selected = ManualMachineID(library: manualMachines.selectedLibrary(), name: "").library
        var pools: [String: VMLayout.Pool] = [:]
        for pool in RunnerPool.allCases {
            if let name = settingsStore[pool: pool, \.virtualMachine].templateName, let layoutPool = VMLayout.Pool(rawValue: pool.rawValue) {
                pools[name] = layoutPool
            }
        }
        return images.map { image in
            VMLayout.Machine(
                image, selectedLibrary: selected, isProtected: manualMachines.isProtected(image.name),
                pool: pools[image.name], guestName: ownGuests[image.name]
            )
        }
    }

    private func json(_ result: some Encodable) -> Data {
        ControlJSON.line(ControlReply(app: app, result: result))
    }
}
