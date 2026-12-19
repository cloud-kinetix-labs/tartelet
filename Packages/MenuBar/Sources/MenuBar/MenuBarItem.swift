import GitHubDomain
import Observation
import SettingsDomain
import SwiftUI
import VirtualMachineDomain

public struct MenuBarItem<SettingsStoreType: SettingsStore & Observable>: Scene {
    @State private var isInserted: Bool
    private let settingsStore: SettingsStoreType
    private let pools: VirtualMachinePools
    private let editor: VirtualMachineEditor
    private let configurationStates: [RunnerPool: ConfigurationState]
    private let poolIntentChanged: (RunnerPool, Bool) -> Void
    private var virtualMachinesMenuTitle: String {
        let total = RunnerPool.allCases.reduce(0) { $0 + settingsStore[pool: $1, \.numberOfVirtualMachines] }
        return total == 1 ? L10n.Menu.VirtualMachines.singularis : L10n.Menu.VirtualMachines.pluralis
    }

    public init(
        settingsStore: SettingsStoreType,
        pools: VirtualMachinePools,
        editor: VirtualMachineEditor,
        configurationStates: [RunnerPool: ConfigurationState],
        poolIntentChanged: @escaping (RunnerPool, Bool) -> Void = { _, _ in }
    ) {
        self.settingsStore = settingsStore
        self.pools = pools
        self.editor = editor
        self.configurationStates = configurationStates
        self.poolIntentChanged = poolIntentChanged
        self.isInserted = settingsStore.applicationUIMode.showInMenuBar
    }

    public var body: some Scene {
        MenuBarExtra(isInserted: $isInserted) {
            makeVirtualMachinesMenuContent()
            Divider()
            Button {
                if let url = URL(string: "https://github.com/shapehq/tartelet/wiki") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Text(L10n.MenuBarItem.documentation)
            }
            Divider()
            SettingsLink {
                Text(L10n.MenuBarItem.settings)
            }.keyboardShortcut(",", modifiers: .command)
            Button {
                presentAbout()
            } label: {
                Text(L10n.MenuBarItem.about)
            }
            Divider()
            Button {
                quitApp()
            } label: {
                Text(L10n.MenuBarItem.quit)
            }
        } label: {
            Image(systemName: "desktopcomputer")
        }
        .onChange(of: settingsStore.applicationUIMode) { _, newValue in
            isInserted = newValue.showInMenuBar
        }
        .commands {
            CommandMenu(virtualMachinesMenuTitle) {
                makeVirtualMachinesMenuContent()
            }
        }
    }
}

private extension MenuBarItem {
    private func presentAbout() {
        NSApplication.shared.orderFrontStandardAboutPanel()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    @ViewBuilder
    private func makeVirtualMachinesMenuContent() -> some View {
        VirtualMachinesMenuContent(
            pools: RunnerPool.allCases.map { pool in
                let fleet = pools.fleet(pool)
                return VirtualMachinesMenuContent.Pool(
                    pool: pool,
                    configurationState: configurationStates[pool] ?? .missingVirtualMachine,
                    virtualMachineState: VirtualMachineState(fleet: fleet, editor: editor),
                    notes: Set(fleet.heldStarts.values.joined().map(\.description)).sorted()
                        + [pools.startRefusals[pool]].compactMap { $0 }
                )
            },
            editorConfigurationState: configurationStates[.macOS] ?? .missingVirtualMachine,
            editorVirtualMachineState: VirtualMachineState(fleet: pools.fleet(.macOS), editor: editor)
        ) { action in
            switch action {
            case let .startPool(pool):
                pools.start(pool, numberOfMachines: settingsStore[pool: pool, \.numberOfVirtualMachines])
                poolIntentChanged(pool, true)
            case let .stopPool(pool):
                pools.stop(pool)
                poolIntentChanged(pool, false)
            case .startEditor:
                editor.start()
            }
        }
    }
}
