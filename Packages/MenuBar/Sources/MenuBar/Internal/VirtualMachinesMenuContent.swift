import SettingsDomain
import SwiftUI
import VirtualMachineDomain

struct VirtualMachinesMenuContent: View {
    struct Pool {
        let pool: RunnerPool
        let configurationState: ConfigurationState
        let virtualMachineState: VirtualMachineState
        /// Held starts and refused starts, shown under the pool's control.
        let notes: [String]
    }

    enum Action {
        case startPool(RunnerPool)
        case stopPool(RunnerPool)
        case startEditor
    }

    let pools: [Pool]
    let editorConfigurationState: ConfigurationState
    let editorVirtualMachineState: VirtualMachineState
    let onSelect: (Action) -> Void

    var body: some View {
        ForEach(pools, id: \.pool) { pool in
            Section(pool.pool.title) {
                FleetMenuBarItem(
                    configurationState: pool.configurationState,
                    virtualMachineState: pool.virtualMachineState,
                    heldStartReasons: pool.notes,
                    startFleet: {
                        onSelect(.startPool(pool.pool))
                    },
                    stopFleet: {
                        onSelect(.stopPool(pool.pool))
                    }
                )
            }
        }
        Divider()
        EditorMenuBarItem(
            configurationState: editorConfigurationState,
            virtualMachineState: editorVirtualMachineState
        ) {
            onSelect(.startEditor)
        }
    }
}
