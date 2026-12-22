import AppKit
import ControlData
import Foundation
import VirtualMachineDomain

/// Tartelet without the menu-bar UI: the same pools, settings, credentials and control socket as the app.
enum DaemonRuntime {
    static func run() {
        Composers.answeringProcess = .daemon
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let delegate = DaemonDelegate()
        application.delegate = delegate
        application.run()
    }
}

final class DaemonDelegate: NSObject, NSApplicationDelegate {
    private var stopping = false
    private var signalSources: [DispatchSourceSignal] = []

    // Without a desktop session AppKit can enter the event loop without sending didFinishLaunching.
    func applicationWillFinishLaunching(_ notification: Notification) {
        observeTerminationSignals()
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
                This daemon will quit and leave it alone.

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
        Composers.keepAwake.start()
        try? LaunchAtLoginInstaller.apply(Composers.settingsStore.launchAtLogin)
        beginObservingLaunchAtLogin()
        let atLogin = CommandLine.arguments.contains("--login")
        Composers.loginRestore.beginRun()
        if atLogin {
            // Restore pools before the slots loop ticks, so role VMs cannot take seats the restored pools need.
            Task { @MainActor in
                await Composers.loginRestore.restore()
                await Composers.slotController.run(every: .seconds(15))
            }
        } else {
            Task { @MainActor in
                await Composers.slotController.run(every: .seconds(15))
            }
            if Composers.settingsStore.startVirtualMachinesOnLaunch && !Composers.settingsStore.runnersServedElsewhere {
                for pool in RunnerPool.allCases {
                    Composers.pools.start(pool, numberOfMachines: Composers.settingsStore[pool: pool, \.numberOfVirtualMachines])
                }
                Composers.loginRestore.recordStarted(RunnerPool.allCases.filter { Composers.pools.fleet($0).isStarted })
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        drainAndRelease()
    }

    func shutdown() {
        guard !stopping else {
            return
        }
        stopping = true
        MainActor.assumeIsolated {
            Composers.loginRestore.freeze()
        }
        Task { @MainActor in
            for pool in RunnerPool.allCases where Composers.pools.fleet(pool).isStarted
                && !Composers.pools.fleet(pool).isStopping {
                Composers.pools.stop(pool)
            }
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            while Composers.pools.isAnyStarted, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            await Composers.telemetryRecorder.stopAndFlush()
            NSApp.terminate(nil)
        }
    }

    private func beginObservingLaunchAtLogin() {
        withObservationTracking {
            _ = Composers.settingsStore.launchAtLogin
        } onChange: {
            DispatchQueue.main.async {
                try? LaunchAtLoginInstaller.apply(Composers.settingsStore.launchAtLogin)
                self.beginObservingLaunchAtLogin()
            }
        }
    }

    private func drainAndRelease() {
        MainActor.assumeIsolated {
            Composers.loginRestore.freeze()
            Composers.telemetryRecorder.stop()
            Composers.keepAwake.release()
            Composers.controlServer.stop()
            Composers.editor.stop()
            for pool in RunnerPool.allCases {
                Composers.pools.stopImmediately(pool)
            }
        }
    }

    private func observeTerminationSignals() {
        for signalNumber in [SIGTERM, SIGINT] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { [weak self] in
                self?.shutdown()
            }
            source.resume()
            signalSources.append(source)
        }
    }
}
