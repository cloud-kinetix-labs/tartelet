import ControlProtocol
import Foundation
import VirtualMachineDomain

/// `tartelet daemon stop`: drain the runner pools, then ask this process to quit.
@MainActor
struct DaemonCommands {
    let app: ControlAppInfo
    let answeringProcess: AnsweringProcess
    let pools: VirtualMachinePools
    let requestShutdown: (@MainActor () -> Void)?

    func stop() async -> Data {
        guard answeringProcess == .daemon else {
            return ControlJSON.failure(
                .refused, code: "notDaemon",
                message: "The menu-bar app owns the control socket. `tartelet daemon stop` only stops the headless daemon.",
                app: app
            )
        }
        for pool in RunnerPool.allCases where pools.fleet(pool).isStarted && !pools.fleet(pool).isStopping {
            pools.stop(pool)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while pools.isAnyStarted, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if pools.isAnyStarted {
            for pool in RunnerPool.allCases where pools.fleet(pool).isStarted {
                pools.stopImmediately(pool)
            }
        }
        requestShutdown?()
        return ControlJSON.line(ControlReply(app: app, result: DaemonStopProjection(stopped: true)))
    }
}

struct DaemonStopProjection: Encodable {
    var stopped: Bool
}
