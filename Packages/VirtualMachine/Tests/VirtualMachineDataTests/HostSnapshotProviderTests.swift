import Foundation
import ShellData
import ShellDomain
@testable import VirtualMachineData
import VirtualMachineDomain
import XCTest

final class HostSnapshotProviderTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appending(component: "host-snapshot-\(UUID().uuidString)")

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root.appending(path: "tart-home/vms"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testCountsAFakeLumeGuestFromItsConfig() async throws {
        let guest = root.appending(path: "lume-vms/guest-1")
        try FileManager.default.createDirectory(at: guest, withIntermediateDirectories: true)
        let config = #"{"cpuCount":4,"memorySize":8589934592,"os":"macOS","diskSize":161061273600}"#
        try Data(config.utf8).write(to: guest.appending(component: "config.json"))
        let directory = guest.path(percentEncoded: false)
        let shell = ScriptedShell { executable, arguments in
            switch executable {
            case "ps":
                return " 500     1 \(Self.virtualizationExecutable)\n"
            case "lsof" where arguments.contains("500"):
                return "p500\nf9\nn\(directory)/disk.img\n"
            default:
                return try Self.answer(executable)
            }
        }
        let snapshot = try await provider(shell).hostSnapshot()
        XCTAssertEqual(
            snapshot.guests,
            .known([RunningGuest(vmDirectory: directory, spec: GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30), displayName: "guest-1")])
        )
    }

    func testSizesVirtualizationGuestsByTheirLargeDiskImageAndTheFileBesideIt() async throws {
        let box = root.appending(path: "launcher-vms/box")
        let lima = root.appending(path: "lima/instance")
        let unsized = root.appending(path: "other-vms/unsized")
        for directory in [box, lima, unsized] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        try Data(#"{"cpus":2,"memory_mib":2048}"#.utf8).write(to: box.appending(component: "vm.json"))
        let limaConfig = "vmType: vz\ncpus: 4\nmemory: 6144MiB\ndisk: 20GiB\n"
        try Data(limaConfig.utf8).write(to: lima.appending(component: "lima.yaml"))
        func lsof(_ directory: URL, _ image: String) -> String {
            let library = "ftxt\ns\(3 << 30)\nn/System/Library/dyld/shared-cache\n"
            let image = "f6\ns\(8 << 30)\nn\(directory.path(percentEncoded: false))/\(image)\n"
            return "p1\nfcwd\ns64\nn/\n" + library + image
        }
        func run(_ directory: URL, _ image: String) async throws -> GuestInventory {
            let shell = ScriptedShell { executable, arguments in
                switch executable {
                case "ps":
                    return " 500     1 \(Self.virtualizationExecutable)\n"
                case "lsof" where arguments.contains("500"):
                    XCTAssertTrue(arguments.contains("-Ffns"), "sizes are needed to tell a disk image from a library")
                    return lsof(directory, image)
                default:
                    return try Self.answer(executable)
                }
            }
            return try await provider(shell).hostSnapshot().guests
        }
        let boxGuests = try await run(box, "data.img")
        let boxSpec = GuestSpec(os: .other, cpuCount: 2, memoryBytes: 2 << 30)
        let boxGuest = RunningGuest(vmDirectory: box.path(percentEncoded: false), spec: boxSpec, displayName: "box")
        XCTAssertEqual(boxGuests, .known([boxGuest]))
        let limaGuests = try await run(lima, "disk")
        let limaSpec = GuestSpec(os: .linux, cpuCount: 4, memoryBytes: 6 << 30)
        let limaDirectory = lima.path(percentEncoded: false)
        let limaGuest = RunningGuest(vmDirectory: limaDirectory, spec: limaSpec, displayName: "instance")
        XCTAssertEqual(limaGuests, .known([limaGuest]))
        guard case let .unknown(reason) = try await run(unsized, "data.img") else {
            return XCTFail("a guest whose size cannot be read must keep the inventory unknown")
        }
        XCTAssertTrue(reason.contains("unsized"), reason)
    }

    // A Tart guest whose Virtualization process has not appeared yet must not hide a Lume guest that is running.
    func testCountsALumeGuestBesideATartGuestStillStarting() async throws {
        let lume = root.appending(path: "lume-vms/guest-1")
        try FileManager.default.createDirectory(at: lume, withIntermediateDirectories: true)
        let config = #"{"cpuCount":4,"memorySize":8589934592,"os":"macOS","diskSize":161061273600}"#
        try Data(config.utf8).write(to: lume.appending(component: "config.json"))
        let lumeDirectory = lume.path(percentEncoded: false)
        let tartDirectory = root.appending(path: "tart-home/vms/fleet-1").path(percentEncoded: false)
        let shell = ScriptedShell { executable, arguments in
            switch executable {
            case "ps":
                return " 400     1 /usr/local/bin/tart run fleet-1\n 500     1 \(Self.virtualizationExecutable)\n"
            case "lsof" where arguments.contains("400"):
                return "p400\nf8\nn\(tartDirectory)/config.json\n"
            case "lsof" where arguments.contains("500"):
                return "p500\nf9\ns\(8 << 30)\nn\(lumeDirectory)/disk.img\n"
            default:
                return try Self.answer(executable)
            }
        }
        let snapshot = try await provider(shell).hostSnapshot()
        guard case let .known(guests) = snapshot.guests else {
            return XCTFail("Expected known guests, got \(snapshot.guests)")
        }
        XCTAssertEqual(guests.map(\.vmDirectory), [tartDirectory, lumeDirectory])
    }

    // Each read is bounded, but a host with many guests reads one lsof per process; their times must not add up.
    func testSlowButFinishingReadsOfManyGuestsDoNotAddUp() async throws {
        let count = 6
        var lumeDirectories: [Int32: String] = [:]
        var tartDirectories: [Int32: String] = [:]
        var processes = ""
        for index in 0 ..< count {
            let lume = root.appending(path: "lume-vms/guest-\(index)")
            try FileManager.default.createDirectory(at: lume, withIntermediateDirectories: true)
            let config = #"{"cpuCount":2,"memorySize":4294967296,"os":"macOS","diskSize":161061273600}"#
            try Data(config.utf8).write(to: lume.appending(component: "config.json"))
            lumeDirectories[Int32(500 + index)] = lume.path(percentEncoded: false)
            tartDirectories[Int32(400 + index)] = root.appending(path: "tart-home/vms/fleet-\(index)").path(percentEncoded: false)
            processes += " \(400 + index)     1 /usr/local/bin/tart run fleet-\(index)\n \(500 + index)     1 \(Self.virtualizationExecutable)\n"
        }
        let lume = lumeDirectories
        let tart = tartDirectories
        let shell = ScriptedShell { executable, arguments in
            switch executable {
            case "ps":
                return processes
            case "lsof":
                try await Task.sleep(for: .milliseconds(200))
                guard let pid = arguments.dropFirst(2).first.flatMap({ Int32($0) }) else {
                    throw FakeShellError.unexpected(arguments.joined(separator: " "))
                }
                if let directory = tart[pid] {
                    return "p\(pid)\nf8\nn\(directory)/config.json\n"
                }
                return "p\(pid)\nf9\ns\(8 << 30)\nn\(lume[pid] ?? "")/disk.img\n"
            default:
                return try Self.answer(executable)
            }
        }
        let started = ContinuousClock.now
        let snapshot = try await provider(shell, readTimeout: .seconds(5)).hostSnapshot()
        let elapsed = ContinuousClock.now - started
        guard case let .known(guests) = snapshot.guests else {
            return XCTFail("Expected known guests, got \(snapshot.guests)")
        }
        XCTAssertEqual(guests.count, 2 * count)
        XCTAssertEqual(guests.prefix(count).map(\.vmDirectory), (0 ..< count).map { tart[Int32(400 + $0)] ?? "" }, "Tart guests keep process order")
        XCTAssertLessThan(elapsed, .milliseconds(1400), "12 reads of 200 ms one after the other take 2.4 s; together about 0.4 s")
    }

    // `tartelet capacity` and the Settings estimate show a hold's reasons, so a stuck read must carry its step's name.
    func testAStuckLsofNamesItsProcessWhereStartsAreHeld() async throws {
        let shell = ScriptedShell { executable, arguments in
            switch executable {
            case "ps":
                return " 500     1 \(Self.virtualizationExecutable)\n"
            case "lsof" where arguments.contains("500"):
                return try await Self.hang()
            default:
                return try Self.answer(executable)
            }
        }
        let snapshot = try await provider(shell).hostSnapshot()
        guard case let .unknown(reason) = snapshot.guests else {
            return XCTFail("Expected unknown guests, got \(snapshot.guests)")
        }
        XCTAssertTrue(reason.contains("lsof for Virtualization process 500 did not finish"), reason)
        let guest = GuestSpec(os: .linux, cpuCount: 1, memoryBytes: 1 << 30)
        guard case let .hold(reasons) = CapacityPolicy().evaluate(snapshot, committed: [], proposed: [guest]) else {
            return XCTFail("unknown guests must hold a start")
        }
        XCTAssertTrue(reasons.map(\.description).joined(separator: "; ").contains("lsof for Virtualization process 500"))
    }

    func testBlockedTemplateReadTimesOutNamingTheStep() async throws {
        let shell = ScriptedShell { executable, _ in
            executable == "tart" ? try await Self.hang() : try Self.answer(executable)
        }
        let started = ContinuousClock.now
        do {
            _ = try await provider(shell).snapshot(template: "linux-template")
            XCTFail("A blocked tart get must time out")
        } catch let error as HostReadTimedOut {
            XCTAssertEqual(error.step, "tart get linux-template")
            XCTAssertTrue(error.localizedDescription.contains("removable volume"), error.localizedDescription)
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
    }

    func testBlockedProcessListMakesGuestsUnknownInsteadOfSpinning() async throws {
        let shell = ScriptedShell { executable, _ in
            executable == "ps" ? try await Self.hang() : try Self.answer(executable)
        }
        let snapshot = try await provider(shell).hostSnapshot()
        guard case let .unknown(reason) = snapshot.guests else {
            return XCTFail("Expected unknown guests, got \(snapshot.guests)")
        }
        XCTAssertTrue(reason.contains("ps"), reason)
        XCTAssertTrue(reason.contains("did not finish"), reason)
    }

    func testBlockedVolumeReadTimesOutNamingTheStep() async throws {
        let shell = ScriptedShell { executable, _ in
            executable == "diskutil" ? try await Self.hang() : try Self.answer(executable)
        }
        do {
            _ = try await provider(shell).hostSnapshot()
            XCTFail("A blocked diskutil must time out")
        } catch let error as HostReadTimedOut {
            XCTAssertTrue(error.step.hasPrefix("diskutil info"), error.step)
        }
    }

    // Pool starts read the host at once, one per slot. Stuck processes must not take the threads their timeouts run on.
    func testMoreStuckReadsThanThreadsAllTimeOut() throws {
        let marker = "62.\(Int.random(in: 1_000 ... 9_999))"
        let stub = root.appending(component: "tart")
        try Data("#!/bin/sh\nexec /bin/sleep \(marker)\n".utf8).write(to: stub)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path(percentEncoded: false))
        defer { _ = try? Process.run(URL(filePath: "/usr/bin/pkill"), arguments: ["-f", "sleep \(marker)"]).waitUntilExit() }
        let provider = TartHostSnapshotProvider(
            homeProvider: FixedHome(url: root.appending(component: "tart-home")),
            shell: ProcessShell(),
            tartPath: stub.path(percentEncoded: false),
            readTimeout: .milliseconds(500)
        )
        let reads = ProcessInfo.processInfo.activeProcessorCount * 2
        let timedOut = expectation(description: "every stuck read times out")
        timedOut.expectedFulfillmentCount = reads
        for _ in 0 ..< reads {
            _ = Task.detached {
                do {
                    _ = try await provider.guestSpec(template: "linux-template")
                } catch is HostReadTimedOut {
                    timedOut.fulfill()
                }
            }
        }
        // Waits on the main thread, so a starved concurrency pool fails here instead of hanging the run.
        wait(for: [timedOut], timeout: 15)
    }

    // A real process that never answers is stopped, so a stuck tart does not outlive the read.
    func testTimedOutProcessIsTerminated() async throws {
        let marker = "61.\(Int.random(in: 1_000 ... 9_999))"
        let stub = root.appending(component: "tart")
        try Data("#!/bin/sh\nexec /bin/sleep \(marker)\n".utf8).write(to: stub)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path(percentEncoded: false))
        let provider = TartHostSnapshotProvider(
            homeProvider: FixedHome(url: root.appending(component: "tart-home")),
            shell: ProcessShell(),
            tartPath: stub.path(percentEncoded: false),
            readTimeout: .milliseconds(500)
        )
        do {
            _ = try await provider.guestSpec(template: "linux-template")
            XCTFail("A blocked tart get must time out")
        } catch is HostReadTimedOut {}
        try await Task.sleep(for: .milliseconds(500))
        let survivors = try await ProcessShell().runExecutable(atPath: "/bin/ps", withArguments: ["-axo", "args="])
        XCTAssertFalse(survivors.contains("sleep \(marker)"))
    }
}

private extension HostSnapshotProviderTests {
    static let virtualizationExecutable = "/System/Library/Frameworks/Virtualization.framework/Versions/A/XPCServices/"
        + "com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine"

    func provider(_ shell: Shell, readTimeout: Duration = .milliseconds(300)) -> TartHostSnapshotProvider {
        TartHostSnapshotProvider(
            homeProvider: FixedHome(url: root.appending(component: "tart-home")),
            shell: shell,
            startupVolumePath: root.path(percentEncoded: false),
            tartPath: "/usr/local/bin/tart",
            readTimeout: readTimeout
        )
    }

    static func answer(_ executable: String) throws -> String {
        switch executable {
        case "ps":
            return ""
        case "tart":
            return #"{"CPU":2,"Memory":2048,"OS":"linux"}"#
        case "diskutil":
            let plist = ["DeviceIdentifier": "disk9s1", "APFSContainerReference": "disk9", "APFSContainerFree": 1 << 40] as [String: Any]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            return String(bytes: data, encoding: .utf8) ?? ""
        default:
            throw FakeShellError.unexpected(executable)
        }
    }

    /// Ignores cancellation, like a process stuck behind a permission prompt.
    /// A process that ignores the stop for ten seconds. It waits off the concurrency pool: a loop over `try? Task.sleep`
    /// spins once cancelled and holds a pool thread, which on a runner with few cores starves the next read's timer.
    static func hang() async throws -> String {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
                continuation.resume()
            }
        }
        return ""
    }
}

private enum FakeShellError: Error {
    case unexpected(String)
}

private struct ScriptedShell: Shell {
    let respond: (String, [String]) async throws -> String

    func runExecutable(atPath executablePath: String, withArguments arguments: [String], environment: [String: String]) async throws -> String {
        try await respond((executablePath as NSString).lastPathComponent, arguments)
    }
}
