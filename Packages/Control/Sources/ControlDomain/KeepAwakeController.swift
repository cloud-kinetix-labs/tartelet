import Foundation
import IOKit.pwr_mgt
import SettingsDomain
import VirtualMachineDomain

/// Keeps the Mac from idle sleep while `keepAwake` is on and a runner pool or slots role VM is running.
@MainActor
public final class KeepAwakeController {
    /// The name `pmset -g assertions` shows for this hold.
    public static let assertionName = "Tartelet keep-awake"

    private let settings: any SettingsStore
    private let pools: VirtualMachinePools
    private let manualMachines: ManualMachines
    private let slots: SlotController?
    /// True while this process holds the idle-sleep assertion.
    public private(set) var isHolding = false
    private var assertionID = IOPMAssertionID(0)
    private var loop: Task<Void, Never>?

    public init(
        settings: any SettingsStore,
        pools: VirtualMachinePools,
        manualMachines: ManualMachines,
        slots: SlotController?
    ) {
        self.settings = settings
        self.pools = pools
        self.manualMachines = manualMachines
        self.slots = slots
    }

    deinit {
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
        }
    }

    /// Rechecks the setting, pools and role VMs, then takes or releases the hold.
    /// Role state is read from the list Tartelet already keeps; this does not run discovery.
    public func refresh() async {
        if shouldHold {
            acquire()
        } else {
            dropHold()
        }
    }

    /// Starts the background recheck. A second call replaces the previous loop.
    public func start(every interval: Duration = .seconds(1)) {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: interval)
            }
        }
        Task { await refresh() }
    }

    /// Drops the hold and stops the background recheck, as quitting Tartelet does.
    public func release() {
        loop?.cancel()
        loop = nil
        dropHold()
    }

    private var shouldHold: Bool {
        settings.keepAwake && (pools.isAnyStarted || roleVMIsActive)
    }

    private var roleVMIsActive: Bool {
        let roles = (try? slots?.taggedRoles()) ?? []
        return roles.contains { id in
            guard let machine = manualMachines.machine(id) else {
                return false
            }
            switch machine.state {
            case .running, .starting, .stopping:
                return true
            case .stopped, .suspended, .missing, .libraryUnavailable, .unknown:
                return false
            }
        }
    }

    private func acquire() {
        guard !isHolding else {
            return
        }
        var identifier = IOPMAssertionID(0)
        let created = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            Self.assertionName as CFString,
            &identifier
        )
        guard created == kIOReturnSuccess else {
            return
        }
        assertionID = identifier
        isHolding = true
    }

    private func dropHold() {
        guard isHolding else {
            return
        }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        isHolding = false
    }
}
