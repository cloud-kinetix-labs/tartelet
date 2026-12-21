import SettingsDomain
import SwiftUI
import VirtualMachineDomain

struct VirtualMachinePicker: View {
    @Binding var selection: SettingsDomain.VirtualMachine
    let pool: RunnerPool
    let templates: RunnerTemplates?
    let isRefreshing: Bool
    let isPickerEnabled: Bool

    private typealias Strings = L10n.Settings.VirtualMachine

    var body: some View {
        let names = templates?.names(for: pool) ?? []
        let stale = selection != .unknown && !names.contains(selection.name)
        VStack(alignment: .leading, spacing: 2) {
            Picker(L10n.Settings.virtualMachine, selection: $selection) {
                Text(names.isEmpty && !stale ? Strings.noVirtualMachinesAvailable(pool.title) : Strings.unknown)
                    .tag(SettingsDomain.VirtualMachine.unknown)
                if stale {
                    Text(selection.name).tag(selection).disabled(true)
                }
                ForEach(names, id: \.self) { name in
                    HStack {
                        Image(systemName: "desktopcomputer")
                        Text(name)
                    }.tag(SettingsDomain.VirtualMachine(named: name))
                }
            }
            .labelsHidden()
            .accessibilityLabel(L10n.Settings.Capacity.Pools.template(pool.title))
            .disabled(!isPickerEnabled || templates == nil || (names.isEmpty && !stale))

            Group {
                if templates == nil, !isRefreshing {
                    Text(Strings.libraryUnavailable)
                }
                if templates != nil, stale {
                    Text(Strings.templateMismatch(pool.title))
                        .foregroundStyle(.orange)
                }
                if let count = templates?.unreadableOSCount, count > 0 {
                    Text(count == 1 ? Strings.unreadableSystem : Strings.unreadableSystems(count))
                }
            }
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct RefreshButton: View {
    let isRefreshing: Bool
    let onRefresh: () -> Void

    var body: some View {
        Button {
            onRefresh()
        } label: {
            ZStack {
                ProgressView()
                    .scaleEffect(0.5)
                    .progressViewStyle(.circular)
                    .frame(width: 15, height: 15)
                    .opacity(isRefreshing ? 1 : 0)
                    .offset(y: 1)
                Image(systemName: "arrow.clockwise")
                    .opacity(isRefreshing ? 0 : 1)
            }
        }
        .buttonStyle(.borderless)
        .allowsHitTesting(!isRefreshing)
        .accessibilityLabel(L10n.Settings.Capacity.Pools.refresh)
    }
}
