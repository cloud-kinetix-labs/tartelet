import SwiftUI
import VirtualMachineDomain

/// Persistent VMs below the runner pools. Works without any GitHub setup; actions a machine cannot take are disabled
/// with the reason shown. An external machine is never started or stopped from here, except a launcher VM, which
/// is started and stopped only through the commands saved for it.
struct ManualMachinesSection: View {
    let manualMachines: ManualMachines

    @State private var isAdding = false
    @State private var messages: [ManualMachineID: String] = [:]
    @State private var busy: Set<ManualMachineID> = []

    var body: some View {
        Section {
            if let problem = manualMachines.storeProblem {
                Text(problem)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if manualMachines.machines.isEmpty && manualMachines.otherGuests.isEmpty {
                Text(L10n.Settings.Manual.empty)
                    .foregroundStyle(.secondary)
            }
            ForEach(manualMachines.machines) { machine in
                ManualMachineRow(
                    machine: machine,
                    message: messages[machine.id],
                    isBusy: busy.contains(machine.id),
                    perform: { perform($0, on: machine.id) },
                    remove: {
                        if machine.isProtected {
                            messages[machine.id] = "\(machine.id.name) is protected. Clear protection before removing it."
                        } else {
                            manualMachines.remove(machine.id)
                        }
                    }
                )
            }
            ForEach(manualMachines.otherGuests, id: \.vmDirectory) { guest in
                OtherGuestRow(guest: guest)
            }
        } header: {
            HStack {
                Text(L10n.Settings.Manual.title)
                Spacer()
                Button(L10n.Settings.Manual.add) {
                    isAdding = true
                }
                .controlSize(.small)
            }
        } footer: {
            Text(L10n.Settings.Manual.footer)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .sheet(isPresented: $isAdding) {
            AddManualMachineSheet(manualMachines: manualMachines)
        }
        .task {
            while !Task.isCancelled {
                await manualMachines.refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func perform(_ action: ManualMachineAction, on id: ManualMachineID) {
        busy.insert(id)
        messages[id] = nil
        Task {
            defer { busy.remove(id) }
            do {
                switch action {
                case .open:
                    try await manualMachines.open(id)
                case .start:
                    try await manualMachines.start(id)
                case .shutDown:
                    if try await manualMachines.requestShutdown(id) == .stillRunning {
                        messages[id] = L10n.Settings.Manual.stillRunning(id.name)
                    }
                }
            } catch {
                messages[id] = error.localizedDescription
            }
        }
    }
}

private struct ManualMachineRow: View {
    let machine: ManualMachine
    let message: String?
    let isBusy: Bool
    let perform: (ManualMachineAction) -> Void
    let remove: () -> Void

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                StateBadge(state: machine.state)
                if machine.ownership != .external {
                    if machine.state == .running || machine.state == .stopping {
                        actionButton(.shutDown, L10n.Settings.Manual.shutDown)
                    } else {
                        actionButton(.start, L10n.Settings.Manual.start, help: L10n.Settings.Manual.startHelp)
                    }
                }
                if machine.ownership != .launcher {
                    actionButton(.open, L10n.Settings.Manual.open, help: L10n.Settings.Manual.openHelp)
                }
                Menu {
                    Button(L10n.Settings.Manual.remove, role: .destructive, action: remove)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(L10n.Settings.Manual.more)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(machine.id.name)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let note = message ?? primaryReason {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(message == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var details: String {
        var parts: [String] = []
        if let spec = machine.spec {
            parts.append(ManualMachineText.spec(spec))
        }
        switch machine.ownership {
        case .external:
            parts.append(L10n.Settings.Manual.external)
        case .persistentCopy:
            parts.append(L10n.Settings.Manual.persistent)
        case .launcher:
            parts.append(L10n.Settings.Manual.launcher)
        }
        if !machine.id.isLauncher {
            parts.append(ManualMachineText.library(machine.id.library))
        }
        return parts.joined(separator: " · ")
    }

    /// The reason behind the action the operator most likely wants, so a disabled button is never unexplained.
    private var primaryReason: String? {
        let action: ManualMachineAction = switch machine.ownership {
        case .persistentCopy:
            machine.state == .stopped ? .start : .open
        case .launcher:
            machine.state == .stopped ? .start : .shutDown
        case .external:
            .open
        }
        return machine.unavailableReason(action)
    }

    private func actionButton(_ action: ManualMachineAction, _ title: String, help: String? = nil) -> some View {
        let reason = machine.unavailableReason(action)
        return Button(title) {
            perform(action)
        }
        .controlSize(.small)
        .disabled(reason != nil || isBusy)
        .help(reason ?? help ?? title)
    }
}

private struct OtherGuestRow: View {
    let guest: RunningGuest

    var body: some View {
        LabeledContent {
            StateBadge(state: .running)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(guest.displayName ?? L10n.Settings.Manual.State.unknown)
                Text([ManualMachineText.spec(guest.spec), L10n.Settings.Manual.outsideTart].joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct StateBadge: View {
    let state: ManualMachineState

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        switch state {
        case .running: L10n.Settings.Manual.State.running
        case .stopped: L10n.Settings.Manual.State.stopped
        case .suspended: L10n.Settings.Manual.State.suspended
        case .starting: L10n.Settings.Manual.State.starting
        case .stopping: L10n.Settings.Manual.State.stopping
        case .missing: L10n.Settings.Manual.State.missing
        case .libraryUnavailable: L10n.Settings.Manual.State.libraryUnavailable
        case .unknown: L10n.Settings.Manual.State.unknown
        }
    }

    private var color: Color {
        switch state {
        case .running: .green
        case .starting, .stopping: .yellow
        case .stopped, .suspended: .secondary
        case .missing, .libraryUnavailable, .unknown: .orange
        }
    }
}

enum ManualMachineText {
    static func spec(_ spec: GuestSpec) -> String {
        let os = switch spec.os {
        case .macOS: "macOS"
        case .linux: "Linux"
        case .other: "VM"
        }
        let memory = ByteCountFormatter.string(fromByteCount: Int64(spec.memoryBytes), countStyle: .memory)
        return "\(os) · \(spec.cpuCount) CPU · \(memory)"
    }

    /// The library's last two folders: enough to tell libraries apart without a full path.
    static func library(_ path: String) -> String {
        path.split(separator: "/").suffix(2).joined(separator: "/")
    }
}
