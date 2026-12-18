import SettingsDomain
import VirtualMachineData
import VirtualMachineDomain

struct SettingsVirtualMachine<SettingsStoreType: SettingsStore>: VirtualMachineDomain.VirtualMachine {
    var name: String {
        switch settingsStore[pool: pool, \.virtualMachine] {
        case let .virtualMachine(name):
            return name
        case .unknown:
            fatalError("Cannot get name of virtual machine because none has been selected in settings")
        }
    }
    var canStart: Bool {
        switch settingsStore[pool: pool, \.virtualMachine] {
        case .virtualMachine:
            return true
        case .unknown:
            return false
        }
    }

    let tart: Tart
    let settingsStore: SettingsStoreType
    var pool: RunnerPool = .macOS

    private var virtualMachine: VirtualMachineDomain.VirtualMachine {
        TartVirtualMachine(tart: tart, vmName: name)
    }

    func start() async throws {
        try await virtualMachine.start()
    }

    func clone(named newName: String) async throws -> VirtualMachineDomain.VirtualMachine {
        try await virtualMachine.clone(named: newName)
    }

    func delete() async throws {
        try await virtualMachine.delete()
    }

    func getIPAddress() async throws -> String {
        try await virtualMachine.getIPAddress()
    }
}
