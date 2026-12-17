import AppKit
import SwiftUI
import VirtualMachineDomain

/// Add VM: Manual VM is chosen independently of GitHub. It either references an existing VM in any Tart library
/// or creates one stopped persistent copy of a template in the selected library.
struct AddManualMachineSheet: View {
    enum Purpose: Hashable {
        case manual
        case runner
    }

    enum Source: Hashable {
        case reference
        case copy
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
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.Settings.Manual.sheetTitle)
                .font(.headline)
                .padding([.top, .horizontal])
            Form {
                Picker(L10n.Settings.Manual.purpose, selection: $purpose) {
                    Text(L10n.Settings.Manual.purposeManual).tag(Purpose.manual)
                    Text(L10n.Settings.Manual.purposeRunner).tag(Purpose.runner)
                }
                .pickerStyle(.segmented)
                if purpose == .runner {
                    Text(L10n.Settings.Manual.runnerHint)
                        .foregroundStyle(.secondary)
                } else {
                    Picker(L10n.Settings.Manual.method, selection: $source) {
                        Text(L10n.Settings.Manual.reference).tag(Source.reference)
                        Text(L10n.Settings.Manual.copy).tag(Source.copy)
                    }
                    .pickerStyle(.segmented)
                    if source == .reference {
                        referenceFields
                    } else {
                        copyFields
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
                Button(L10n.Settings.Manual.cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(source == .copy ? L10n.Settings.Manual.create : L10n.Settings.Manual.addButton) {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(purpose == .runner || isWorking || (source == .reference ? machine.isEmpty : template.isEmpty || name.isEmpty))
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
        LabeledContent(L10n.Settings.Manual.library) {
            HStack {
                Text(ManualMachineText.library(library))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(library)
                Button(L10n.Settings.Manual.choose, action: chooseLibrary)
            }
        }
        Picker(L10n.Settings.Manual.machine, selection: $machine) {
            if libraryMachines.isEmpty {
                Text(L10n.Settings.Manual.noMachines).tag("")
            }
            ForEach(libraryMachines, id: \.self) { Text($0).tag($0) }
        }
        Text(L10n.Settings.Manual.referenceFooter)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var copyFields: some View {
        Picker(L10n.Settings.Manual.template, selection: $template) {
            if templates.isEmpty {
                Text(L10n.Settings.Manual.noMachines).tag("")
            }
            ForEach(templates, id: \.self) { Text($0).tag($0) }
        }
        TextField(L10n.Settings.Manual.name, text: $name)
        Text(L10n.Settings.Manual.copyFooter)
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
                if source == .reference {
                    try await manualMachines.addReference(library: library, name: machine)
                } else {
                    try await manualMachines.createCopy(of: template, named: name)
                }
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
