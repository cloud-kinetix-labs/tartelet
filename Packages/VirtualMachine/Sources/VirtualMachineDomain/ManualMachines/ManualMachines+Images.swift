import Foundation

public struct RunnerTemplates {
    let bySystem: [GuestOS: [String]]

    public var unreadableOSCount: Int {
        bySystem[.other]?.count ?? 0
    }

    public func names(for pool: RunnerPool) -> [String] {
        bySystem[pool.guestOS] ?? []
    }
}

extension ManualMachines {
    public func runnerTemplates(named names: [String]) async -> RunnerTemplates {
        let library = selectedLibrary()
        let copies = copyNamesInSelectedLibrary
        var bySystem: [GuestOS: [String]] = [:]
        for name in names where !copies.contains(name) {
            if Task.isCancelled {
                break
            }
            let system = await templateOS(of: ManualMachineID(library: library, name: name))
            bySystem[system, default: []].append(name)
        }
        return RunnerTemplates(bySystem: bySystem)
    }

    public func templateOS(of id: ManualMachineID) async -> GuestOS {
        (try? await host.spec(of: id).os) ?? .other
    }

    /// Local Tart machines in the selected library and in libraries already saved on the manual list.
    /// Read-only: it does not discover guests, save references, or change Tart.
    public func localImages(templates: Set<String>, roles: [ManualMachineID]) async throws -> [LocalImage] {
        try await imageInventory(templates: templates, roles: roles).images
    }

    public func imageInventory(
        templates: Set<String>, roles: [ManualMachineID]
    ) async throws -> (images: [LocalImage], staleReferences: [ManualMachineID]) {
        let context = ImageListContext(
            selected: ManualMachineID.standardized(selectedLibrary()),
            templates: templates,
            roles: roles,
            saved: Dictionary(savedReferences.map { ($0.id, $0.ownership) }) { first, _ in first },
            claimed: Set(launchers.map(\.tartGuestName))
        )
        let libraries = librariesInUse().filter { $0 != ManualMachineID.launcherLibrary }.sorted()
        var claimedSpecs: [String: GuestSpec?] = [:]
        var images: [LocalImage] = []
        var staleReferences: [ManualMachineID] = []

        for library in libraries {
            do {
                let listed = try await listedImages(in: library, context: context)
                images += listed.images
                claimedSpecs.merge(listed.claimedSpecs) { _, new in new }
            } catch ManualMachineError.libraryUnavailable where library != context.selected {
                let saved = context.saved.keys.filter { $0.library == library }
                guard !saved.isEmpty else {
                    throw ManualMachineError.libraryUnavailable(library)
                }
                // A launcher hides its external guest. Removing that name would forget the launcher.
                staleReferences += saved.filter { context.saved[$0] != .external || !context.claimed.contains($0.name) }
            }
        }

        for launcher in launchers {
            images.append(LocalImage(
                name: launcher.name,
                library: nil,
                spec: claimedSpecs[launcher.tartGuestName] ?? launcher.spec,
                state: await launcherState(launcher),
                use: roles.contains { $0.name == launcher.name } ? .slotsRole : .manualVM
            ))
        }

        images.sort { ($0.name, $0.library ?? "") < ($1.name, $1.library ?? "") }
        return (images, staleReferences.sorted())
    }

    /// The guest each running launcher VM really runs, by the VM's name: the one its saved guest name or its status line's
    /// process claims. Read-only: it saves nothing and discovers nothing.
    public func ownGuestNames() async -> [String: String] {
        guard let launcherHost else {
            return [:]
        }
        let timeout = statusTimeout
        var processes: [ManualMachineID: Int32] = [:]
        for launcher in launchers {
            if let process = await Self.readState(of: launcher, host: launcherHost, timeout: timeout).processID {
                processes[launcher.id] = process
            }
        }
        let running = await host.runningGuests().other
        let own = Self.claimGuests(running, by: launchers, processIDs: processes).own
        return Dictionary(uniqueKeysWithValues: launchers.compactMap { launcher in
            own[launcher.id]?.displayName.map { (launcher.name, $0) }
        })
    }

    private func listedImages(
        in library: String, context: ImageListContext
    ) async throws -> (images: [LocalImage], claimedSpecs: [String: GuestSpec?]) {
        let states = try await readLibrary(library)
        var images: [LocalImage] = []
        var claimedSpecs: [String: GuestSpec?] = [:]
        for (name, tartState) in states {
            let id = ManualMachineID(library: library, name: name)
            let spec = try await readSpec(of: id)
            if context.claimed.contains(name) {
                // Keep a failed read distinct from a launcher with no matching Tart guest.
                claimedSpecs.updateValue(spec, forKey: name)
                continue
            }
            images.append(LocalImage(
                name: name,
                library: library,
                spec: spec,
                state: ManualMachineState(tartState),
                use: use(
                    of: id, context: context,
                    inSelectedLibrary: ManualMachineID.standardized(library) == context.selected
                )
            ))
        }
        return (images, claimedSpecs)
    }

    private func readLibrary(_ library: String) async throws -> [String: TartMachineState] {
        do {
            return try await host.machines(inLibrary: library)
        } catch ManualMachineError.tartMissing {
            throw ManualMachineError.tartMissing
        } catch ManualMachineError.libraryUnavailable {
            throw ManualMachineError.libraryUnavailable(library)
        } catch {
            throw ManualMachineError.unavailable(error.localizedDescription)
        }
    }

    private func readSpec(of id: ManualMachineID) async throws -> GuestSpec? {
        do {
            return try await host.spec(of: id)
        } catch ManualMachineError.tartMissing {
            throw ManualMachineError.tartMissing
        } catch ManualMachineError.libraryUnavailable {
            throw ManualMachineError.libraryUnavailable(id.library)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private func use(of id: ManualMachineID, context: ImageListContext, inSelectedLibrary: Bool) -> ImageUse {
        if inSelectedLibrary, context.templates.contains(id.name) {
            return .poolTemplate
        }
        if inSelectedLibrary, context.templates.contains(where: { ManualMachineName.isClone(id.name, of: $0) }) {
            return .runnerClone
        }
        if context.roles.contains(where: { $0.name == id.name }) {
            return .slotsRole
        }
        if context.saved[id] != nil {
            return .manualVM
        }
        return .unused
    }
}

private struct ImageListContext {
    var selected: String
    var templates: Set<String>
    var roles: [ManualMachineID]
    var saved: [ManualMachineID: ManualMachineOwnership]
    var claimed: Set<String>
}
