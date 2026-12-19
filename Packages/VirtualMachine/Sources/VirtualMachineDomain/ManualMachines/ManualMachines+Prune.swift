import Foundation

/// An ephemeral runner clone Tartelet created and no longer owns.
public struct OrphanedRunnerClone: Equatable, Sendable {
    public var name: String
    public var pool: RunnerPool
    public var reason: String

    public init(name: String, pool: RunnerPool, reason: String) {
        self.name = name
        self.pool = pool
        self.reason = reason
    }
}

extension ManualMachines {
    /// Why a leftover clone is considered orphaned. Stable so a dry run and a later prune agree.
    public static let orphanedCloneReason = "No running or starting runner owns this clone"

    /// Runner clones in the selected library that no running or starting fleet slot owns, and that are not a
    /// template, manual VM, launcher VM, slots role, persistent copy, protected VM, a machine whose name is not
    /// `<template>-<n>`, or a clone Tart reports running: after an app restart no slot names the clone a job is still using.
    /// A clone is recognised by that name alone, so a machine made by hand under such a name must be protected.
    public func orphanedRunnerClones(
        templates: [RunnerPool: String],
        ownedCloneNames: Set<String>,
        roleNames: Set<String>
    ) async throws -> [OrphanedRunnerClone] {
        let library = selectedLibrary()
        let listed: [String: TartMachineState]
        do {
            listed = try await host.machines(inLibrary: library)
        } catch ManualMachineError.tartMissing {
            throw ManualMachineError.tartMissing
        } catch ManualMachineError.libraryUnavailable {
            throw ManualMachineError.libraryUnavailable(library)
        } catch {
            throw ManualMachineError.unavailable(error.localizedDescription)
        }

        let savedNames = Set(savedReferences.filter { mayBeSelectedLibrary($0.id.library) }.map(\.id.name))
        let launcherNames = Set(launchers.flatMap { [$0.name, $0.tartGuestName] })
        let templateNames = Set(templates.values)
        var orphans: [OrphanedRunnerClone] = []
        for name in listed.keys.sorted() {
            guard let pool = pool(ofClone: name, templates: templates) else {
                continue
            }
            if templateNames.contains(name) { continue }
            if savedNames.contains(name) { continue }
            if launcherNames.contains(name) { continue }
            if roleNames.contains(name) { continue }
            if isProtected(name) { continue }
            if ownedCloneNames.contains(name) { continue }
            if listed[name] == .running { continue }
            orphans.append(OrphanedRunnerClone(name: name, pool: pool, reason: Self.orphanedCloneReason))
        }
        return orphans
    }

    /// Deletes one orphaned clone from the selected library. The caller has already decided the name is safe to remove.
    public func deleteOrphanedClone(named name: String) async throws {
        try await host.delete(ManualMachineID(library: selectedLibrary(), name: name))
    }

    /// The pool whose template names this clone. The longest matching template wins, so `linux-1` is not taken as a clone of `linux`.
    private func pool(ofClone name: String, templates: [RunnerPool: String]) -> RunnerPool? {
        templates
            .filter { ManualMachineName.isClone(name, of: $0.value) }
            .max { $0.value.count < $1.value.count }?
            .key
    }
}
