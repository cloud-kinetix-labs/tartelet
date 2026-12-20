import AppKit
import Foundation
import SettingsUI
import VirtualMachineDomain

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settingsStore = Composers.settingsStore
    private let dock = Dock()

    func applicationWillFinishLaunching(_ notification: Notification) {
        dock.setIconShown(Composers.settingsStore.applicationUIMode.showInDock)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        beginObservingAppIconVisibility()
        Task { @MainActor in
            await Composers.jobHistory.load()
            await Composers.resourceTelemetry.load()
            // After the load, so the first `tartelet history` reads the saved history rather than an empty one.
            switch Composers.controlServer.start() {
            case .listening:
                break
            case .anotherInstanceAnswers:
                FileHandle.standardError.write(Data("""
                Tartelet is already running: another process owns the control socket. \
                This copy will quit and leave it alone.

                """.utf8))
                exit(1)
            case let .failed(reason):
                FileHandle.standardError.write(Data("Tartelet could not open the control socket: \(reason)\n".utf8))
                exit(1)
            }
            Composers.telemetryRecorder.start()
            Composers.controlService.startAutotune()
        }
        Composers.slotController.onRestart = { attempt in
            Composers.controlService.emit("slotsRoleRestart", data: [
                "name": attempt.name,
                "attempt": String(attempt.attempt),
                "limit": String(attempt.limit),
                "outcome": attempt.outcome
            ])
        }
        Task { @MainActor in
            await Composers.slotController.run(every: .seconds(15))
        }
        Composers.keepAwake.start()
        try? LaunchAtLoginInstaller.apply(Composers.settingsStore.launchAtLogin)
        beginObservingLaunchAtLogin()
        Composers.loginRestore.beginRun()
        if Composers.settingsStore.startVirtualMachinesOnLaunch && !Composers.settingsStore.runnersServedElsewhere {
            for pool in RunnerPool.allCases {
                Composers.pools.start(pool, numberOfMachines: Composers.settingsStore[pool: pool, \.numberOfVirtualMachines])
            }
            Composers.loginRestore.recordStarted(RunnerPool.allCases.filter { Composers.pools.fleet($0).isStarted })
        }

        // If Tartelet is launched as a login item, we can keep the window hidden
        if launchedAsLogInItem == false {
            openSettingsWindow()
        }
    }

    // This delegate method let's you perform an action whenever the Finder reactivates an already
    // running application when the app is double-clicked again or clicked on in the dock.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettingsWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        Composers.loginRestore.freeze()
        Composers.telemetryRecorder.stop()
        Composers.keepAwake.release()
        Composers.controlServer.stop()
        Composers.editor.stop()
        for pool in RunnerPool.allCases {
            Composers.pools.stop(pool)
        }
    }
}

private extension AppDelegate {
    private func beginObservingLaunchAtLogin() {
        withObservationTracking {
            _ = settingsStore.launchAtLogin
        } onChange: {
            DispatchQueue.main.async {
                try? LaunchAtLoginInstaller.apply(self.settingsStore.launchAtLogin)
                self.beginObservingLaunchAtLogin()
            }
        }
    }

    private func beginObservingAppIconVisibility() {
        withObservationTracking {
            _ = settingsStore.applicationUIMode
        } onChange: {
            DispatchQueue.main.async {
                self.dock.setIconShown(self.settingsStore.applicationUIMode.showInDock)
                self.beginObservingAppIconVisibility()
            }
        }
    }

    private var launchedAsLogInItem: Bool {
        // source: https://stackoverflow.com/a/19890943/4118208
        guard let event = NSAppleEventManager.shared().currentAppleEvent else {
            return false
        }
        return
            event.eventID == kAEOpenApplication &&
            event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// Opens Tartelet's Settings window
    ///
    /// To open the Settings/Preferences window programmatically in the past, we'd use:
    ///
    /// ```swift
    /// NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    /// ```
    ///
    /// Unfortunately, Apple removed the ability to do that, so we have to do the slightly
    /// hacky alternative of scanning through the app's menu items and activating the
    /// "Settings…" menu item directly. Not ideal, but it works.
    func openSettingsWindow() {
        // Works around an annoyance where the app always comes to the foreground when
        // being previewed in Xcode's SwiftUI Canvas.
        guard
            ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1"
        else {
            return
        }

        guard
            let menu = NSApplication.shared.menu,
            let sensoriumMenu = menu.items.first,
            let sensoriumMenuSubmenu = sensoriumMenu.submenu,
            let settingsMenuItem = sensoriumMenuSubmenu.items[safe: 2],
            let settingsMenuItemAction = settingsMenuItem.action
        else {
            return
        }

        NSApp.sendAction(
            settingsMenuItemAction,
            to: settingsMenuItem.target,
            from: settingsMenuItem
        )
        NSApp.activate(ignoringOtherApps: true)
    }
}

extension Collection {
    /// Checks first if an index exists in an array, and returns `nil` if it does not exist.
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
