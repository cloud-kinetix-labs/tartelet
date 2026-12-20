import AppKit
import SwiftUI
import VirtualMachineDomain

/// Add VM: Manual VM is chosen independently of GitHub. It references an existing VM in any Tart library, creates one
/// stopped persistent copy of a template in the selected library, or saves the commands that start, stop and read
/// a VM another tool runs.
struct AddManualMachineSheet: View {
    enum Purpose: Hashable {
        case manual
        case runner
    }

    enum Source: Hashable {
        case reference
        case copy
        case launcher
    }

    let manualMachines: ManualMachines

    @Environment(\.dismiss) private var dismiss
    @State private var purpose = Purpose.manual
    @State private var source = Source.reference
    @State private var library = ""
    @State private var libraryMachines: [String] = []
    @State private var machine = ""
    @State private var templates: [String] = []
    @State private var template = ""
    @State private var name = ""
    @State private var startCommand = ""
    @State private var stopCommand = ""
    @State private var statusCommand = ""
    @State private var guestName = ""
    @State private var cpuCount = 4
    @State private var memoryGiB = 8
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.Settings.Manual.Sheet.title)
                .font(.headline)
                .padding([.top, .horizontal])
            Form {
                Picker(L10n.Settings.Manual.Sheet.purpose, selection: $purpose) {
                    Text(L10n.Settings.Manual.Sheet.purposeManual).tag(Purpose.manual)
                    Text(L10n.Settings.Manual.Sheet.purposeRunner).tag(Purpose.runner)
                }
                .pickerStyle(.segmented)
                if purpose == .runner {
                    Text(L10n.Settings.Manual.Sheet.runnerHint)
                        .foregroundStyle(.secondary)
                } else {
                    Picker(L10n.Settings.Manual.Sheet.method, selection: $source) {
                        Text(L10n.Settings.Manual.Sheet.reference).tag(Source.reference)
                        Text(L10n.Settings.Manual.Sheet.copy).tag(Source.copy)
                        Text(L10n.Settings.Manual.Sheet.launcher).tag(Source.launcher)
                    }
                    .pickerStyle(.segmented)
                    switch source {
                    case .reference:
                        referenceFields
                    case .copy:
                        copyFields
                    case .launcher:
                        launcherFields
                    }
                }
                if let error {
                    Text(error)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button(L10n.Settings.Manual.Sheet.cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(source == .copy ? L10n.Settings.Manual.Sheet.create : L10n.Settings.Manual.Sheet.add) {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(purpose == .runner || isWorking || isIncomplete)
            }
            .padding()
        }
        .frame(width: 460)
        .task {
            library = manualMachines.selectedLibrary()
            await loadLibrary()
            templates = await manualMachines.copySources()
            template = templates.first ?? ""
        }
    }

    @ViewBuilder
    private var referenceFields: some View {
        LabeledContent(L10n.Settings.Manual.Sheet.library) {
            HStack {
                Text(ManualMachineText.library(library))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(library)
                Button(L10n.Settings.Manual.Sheet.choose, action: chooseLibrary)
            }
        }
        Picker(L10n.Settings.Manual.Sheet.machine, selection: $machine) {
            if libraryMachines.isEmpty {
                Text(L10n.Settings.Manual.Sheet.noMachines).tag("")
            }
            ForEach(libraryMachines, id: \.self) { Text($0).tag($0) }
        }
        Text(L10n.Settings.Manual.Sheet.referenceFooter)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private var trimmedGuestName: String? {
        let trimmed = guestName.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var isIncomplete: Bool {
        switch source {
        case .reference:
            machine.isEmpty
        case .copy:
            template.isEmpty || name.isEmpty
        case .launcher:
            [name, startCommand, stopCommand, statusCommand].contains { $0.allSatisfy(\.isWhitespace) }
        }
    }

    @ViewBuilder
    private var launcherFields: some View {
        TextField(L10n.Settings.Manual.Sheet.name, text: $name)
        TextField(L10n.Settings.Manual.Sheet.launcherStart, text: $startCommand)
        TextField(L10n.Settings.Manual.Sheet.launcherStop, text: $stopCommand)
        TextField(L10n.Settings.Manual.Sheet.launcherStatus, text: $statusCommand)
        TextField(L10n.Settings.Manual.Sheet.launcherGuestName, text: $guestName)
        Stepper(value: $cpuCount, in: 1 ... 128) {
            LabeledContent(L10n.Settings.Manual.Sheet.launcherCpus, value: "\(cpuCount)")
        }
        Stepper(value: $memoryGiB, in: 1 ... 1_024) {
            LabeledContent(L10n.Settings.Manual.Sheet.launcherMemory, value: "\(memoryGiB)")
        }
        Text(L10n.Settings.Manual.Sheet.launcherFooter)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var copyFields: some View {
        Picker(L10n.Settings.Manual.Sheet.template, selection: $template) {
            if templates.isEmpty {
                Text(L10n.Settings.Manual.Sheet.noMachines).tag("")
            }
            ForEach(templates, id: \.self) { Text($0).tag($0) }
        }
        TextField(L10n.Settings.Manual.Sheet.name, text: $name)
        Text(L10n.Settings.Manual.Sheet.copyFooter)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: library)
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        library = url.path(percentEncoded: false)
        Task {
            await loadLibrary()
        }
    }

    private func loadLibrary() async {
        do {
            libraryMachines = try await manualMachines.machines(inLibrary: library).keys.sorted()
            error = nil
        } catch {
            libraryMachines = []
            self.error = error.localizedDescription
        }
        machine = libraryMachines.first ?? ""
    }

    private func submit() {
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                switch source {
                case .reference:
                    try await manualMachines.addReference(library: library, name: machine)
                case .copy:
                    try await manualMachines.createCopy(of: template, named: name)
                case .launcher:
                    try await manualMachines.addLauncher(LauncherMachine(
                        name: name.trimmingCharacters(in: .whitespaces),
                        startCommand: startCommand.trimmingCharacters(in: .whitespaces),
                        stopCommand: stopCommand.trimmingCharacters(in: .whitespaces),
                        statusCommand: statusCommand.trimmingCharacters(in: .whitespaces),
                        cpuCount: cpuCount,
                        memoryBytes: UInt64(memoryGiB) << 30,
                        guestName: trimmedGuestName
                    ))
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
