@testable import VirtualMachineData
import ShellData
import VirtualMachineDomain
import XCTest

final class HostProbeParsingTests: XCTestCase {
    func testMapsKernelMemoryPressureLevels() throws {
        XCTAssertEqual(try HostProbeParsing.memoryPressure(level: 1), .normal)
        XCTAssertEqual(try HostProbeParsing.memoryPressure(level: 2), .warning)
        XCTAssertEqual(try HostProbeParsing.memoryPressure(level: 4), .critical)
        XCTAssertThrowsError(try HostProbeParsing.memoryPressure(level: 0))
    }

    func testReadsGuestSizeFromTartGet() {
        let json = #"{"CPU":4,"Memory":8192,"OS":"darwin","Disk":160,"State":"running"}"#
        XCTAssertEqual(
            HostProbeParsing.guestSpec(fromTartGet: Data(json.utf8)),
            GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)
        )
        XCTAssertEqual(HostProbeParsing.guestSpec(fromTartGet: Data(#"{"CPU":2,"Memory":4096,"OS":"linux"}"#.utf8))?.os, .linux)
        XCTAssertNil(HostProbeParsing.guestSpec(fromTartGet: Data(#"{"CPU":2,"Memory":4096,"OS":"windows"}"#.utf8)))
    }

    func testFindsTartGuestsAndVirtualizationProcesses() {
        let processes = """
         9052 /opt/homebrew/Cellar/tart/2.41.1/libexec/tart.app/Contents/MacOS/tart run qa-1
         9397 /System/Library/Frameworks/Virtualization.framework/Versions/A/XPCServices/com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine
        71325 /opt/homebrew/bin/tart run --dir=cache:/tmp qa-2
          412 /usr/bin/grep tart run
          500 /opt/homebrew/bin/tart list
        """
        let result = HostProbeParsing.virtualMachineProcesses(processes)
        XCTAssertEqual(result.tartRunProcessIDs, [9052, 71325])
        XCTAssertEqual(result.virtualizationProcessCount, 1)
    }

    func testResolvesGuestDirectoryFromOpenConfigFile() {
        let lsof = "p9052\nf8\nn/Volumes/QA/tart-home/vms/qa-1/config.json\nf9\nn/dev/null\n"
        XCTAssertEqual(HostProbeParsing.virtualMachineDirectory(fromLsof: lsof), "/Volumes/QA/tart-home/vms/qa-1")
        XCTAssertNil(HostProbeParsing.virtualMachineDirectory(fromLsof: "p1\nn/dev/null\n"))
    }

    func testVirtualMachinesOutsideTartMakeInventoryUnknown() {
        let guest = RunningGuest(vmDirectory: "/a/vms/qa-1", spec: GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30))
        XCTAssertEqual(HostProbeParsing.inventory(guests: [guest], virtualizationProcessCount: 1), .known([guest]))
        XCTAssertEqual(
            HostProbeParsing.inventory(guests: [guest], virtualizationProcessCount: 2),
            .unknown("1 virtual machine(s) are running outside Tart")
        )
    }

    func testResolvesSharedContainerAndQuota() throws {
        let plist: [String: Any] = [
            "DeviceIdentifier": "disk3s6",
            "APFSContainerReference": "disk3",
            "APFSContainerFree": 64_968_355_840
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        XCTAssertEqual(
            HostProbeParsing.storageLocation(diskutilInfo: data, volumeAvailableBytes: 64_968_355_840),
            StorageLocation(volume: "disk3s6", container: "disk3", containerFreeBytes: 64_968_355_840, volumeAvailableBytes: 64_968_355_840)
        )
        XCTAssertEqual(
            HostProbeParsing.storageLocation(diskutilInfo: data, volumeAvailableBytes: 10 << 30)?.volumeAvailableBytes,
            10 << 30
        )
    }

    func testNonAPFSVolumeIsItsOwnContainer() throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["DeviceIdentifier": "disk7s1"], format: .xml, options: 0)
        XCTAssertEqual(
            HostProbeParsing.storageLocation(diskutilInfo: data, volumeAvailableBytes: 5 << 30),
            StorageLocation(volume: "disk7s1", container: "disk7s1", containerFreeBytes: 5 << 30, volumeAvailableBytes: 5 << 30)
        )
    }

    /// Read-only probe of the real host. Set TARTELET_LIVE_PROBE_HOME and TARTELET_LIVE_PROBE_TEMPLATE to run.
    func testLiveHostSnapshotIsReadOnlyAndExplainsDecision() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let home = environment["TARTELET_LIVE_PROBE_HOME"], let template = environment["TARTELET_LIVE_PROBE_TEMPLATE"] else {
            throw XCTSkip("Live probe not requested")
        }
        let provider = TartHostSnapshotProvider(homeProvider: FixedHome(url: URL(filePath: home)), shell: ProcessShell(), templateName: { template })
        let snapshot = try await provider.snapshot()
        print("LIVE snapshot:", snapshot)
        print("LIVE decision:", CapacityPolicy().evaluate(snapshot, committed: [], proposed: [snapshot.template]))
    }
}

private struct FixedHome: TartHomeProvider {
    let url: URL
    var homeFolderURL: URL? { url }
}
