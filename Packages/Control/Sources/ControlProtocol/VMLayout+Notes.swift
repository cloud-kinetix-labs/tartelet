import Foundation

extension VMLayout {
    static func planNotes(machines: [Machine], projected: [Machine], seats: Seats, report: Report) -> [String] {
        var templates: [(name: String, role: Role, system: System)] = []
        for machine in projected {
            guard let effective = effectiveRole(machine), !effective.copy,
                  let system = machine.guest.system ?? parse(machine.name)?.system else {
                continue
            }
            templates.append((machine.name, effective.role, system))
        }
        var notes: [String] = []
        let devs = templates.filter { $0.role == .dev }.map(\.name)
        if devs.count > 1 {
            notes.append(
                "The minimal layout has one dev VM; this Mac would have \(devs.count) (\(devs.joined(separator: ", "))). "
                    + "Keep one and retire or repurpose the rest."
            )
        }
        for system in System.allCases {
            let cis = templates.filter { $0.role == .ci && $0.system == system }.map(\.name)
            if cis.count > 1 {
                notes.append(
                    "The minimal layout has one \(system.rawValue) ci template; this Mac would have \(cis.count) (\(cis.joined(separator: ", ")))."
                )
            }
        }
        if seats.overLimit {
            notes.append(
                "macOS: \(seats.seats) VMs expect a seat (\(seats.holders.joined(separator: ", "))), "
                    + "and a Mac runs \(macOSGuestLimit) macOS guests at most. Move the extra ones to Linux or retire them."
            )
        }
        let assumed = report.nonConforming.filter { $0.assumedSystem == true }.map(\.name)
        if !assumed.isEmpty {
            notes.append(
                "The OS of \(assumed.joined(separator: ", ")) is not declared, so its row is named for Linux. "
                    + "`tartelet vm launcher NAME --os linux` or `--os macos` states it."
            )
        }
        let unnamed = report.nonConforming.filter { $0.suggestion == nil }.map(\.name)
        if !unnamed.isEmpty {
            notes.append(
                "No name is suggested for \(unnamed.joined(separator: ", ")): its system is not known, or nothing uses it and its "
                    + "name says nothing about a role. Add a row with `--guest-name` for it (and `--os` for a launcher VM) if it should follow the convention."
            )
        }
        if let reason = report.guestsUnknownReason {
            notes.append("The running guests could not all be read (\(reason)), so a guest of another tool may be missing.")
        }
        let foreign = report.places.filter { $0.status == "unmanaged" }.map(\.name)
        if !foreign.isEmpty {
            notes.append(
                "\(foreign.joined(separator: ", ")) \(foreign.count == 1 ? "is" : "are") not managed by Tartelet: "
                    + "\(foreign.count == 1 ? "it belongs" : "they belong") to another Tart library or another tool. "
                    + "\(foreign.count == 1 ? "It is" : "They are") counted for macOS seats and memory while running, "
                    + "and never named, planned or sized as a role."
            )
        }
        return notes
    }
}
