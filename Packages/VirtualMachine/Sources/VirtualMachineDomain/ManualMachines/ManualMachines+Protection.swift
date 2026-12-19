import Foundation

extension ManualMachines {
    /// Whether `name` is marked protected. Templates that are not on the manual list can still be marked.
    public func isProtected(_ name: String) -> Bool {
        protectedNames.contains(name)
    }

    /// Marks or clears protection. Turning it on when it is already on, or off when it is already off, changes nothing.
    public func setProtected(_ name: String, _ protected: Bool) throws {
        try requireWritableStore()
        if protected {
            protectedNames.insert(name)
        } else {
            protectedNames.remove(name)
        }
        persistProtection()
        for machine in machines where machine.id.name == name {
            update(machine.id) { $0.isProtected = protected }
        }
    }

    func loadProtection() {
        do {
            protectedNames = try protectionStore?.load() ?? protectedNames
        } catch {
            storeProblem = "The saved VM protection marks could not be read (\(error.localizedDescription)). "
                + "They are left as they are and nothing is saved until they are fixed."
        }
    }

    func persistProtection() {
        guard storeProblem == nil, let protectionStore else {
            return
        }
        do {
            try protectionStore.save(protectedNames)
        } catch {
            storeProblem = "The VM protection marks could not be saved (\(error.localizedDescription))."
        }
    }
}
