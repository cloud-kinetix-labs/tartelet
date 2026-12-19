import Darwin
import ShellData
@testable import VirtualMachineData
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
         9052     1 /opt/homebrew/Cellar/tart/2.41.1/libexec/tart.app/Contents/MacOS/tart run qa-1
         9397     1 /System/Library/Frameworks/Virtualization.framework/Versions/A/XPCServices/com.apple.Virtualization.VirtualMachine.xpc/Contents/MacOS/com.apple.Virtualization.VirtualMachine
        71325     1 /opt/homebrew/bin/tart run --dir=cache:/tmp qa-2
          412   400 /usr/bin/grep tart run
          500   400 /opt/homebrew/bin/tart list
        """
        let result = HostProbeParsing.virtualMachineProcesses(processes)
        XCTAssertEqual(result.tartRunProcessIDs, [9_052, 71_325])
        XCTAssertEqual(result.virtualizationProcessIDs, [9_397])
        XCTAssertEqual(result.otherGuests, [])
        XCTAssertEqual(result.unreadableProcessIDs, [])
    }

    // QEMU guests are found by QEMU's own options, whatever the executable is called.
    func testCountsQEMUGuestsByTheirArgumentsAndNotByExecutableName() {
        let processes = """
          700   650 /Applications/Example VM.app/Contents/MacOS/Example -name guest -machine virt,gic-version=3 -accel hvf -cpu host \
        -smp 6,sockets=1,cores=6,threads=1 -m 8192M -nodefaults -drive if=none,file=/tmp/a.qcow2
          710     1 /opt/homebrew/bin/qemu-system-aarch64 -M virt,accel=hvf -m 4G -smp cpus=2 -nographic
          720     1 /opt/homebrew/bin/qemu-system-aarch64 -machine virt -m size=2048 -nographic
          730     1 /usr/bin/ssh -accel-like-flag host
        """
        let result = HostProbeParsing.virtualMachineProcesses(processes)
        XCTAssertEqual(result.otherGuests, [
            RunningGuest(
                vmDirectory: "process 700", spec: GuestSpec(os: .other, cpuCount: 6, memoryBytes: 8 << 30),
                displayName: "guest", processLineage: [700, 650]
            ),
            RunningGuest(vmDirectory: "process 710", spec: GuestSpec(os: .other, cpuCount: 2, memoryBytes: 4 << 30), processLineage: [710]),
            RunningGuest(vmDirectory: "process 720", spec: GuestSpec(os: .other, cpuCount: 1, memoryBytes: 2 << 30), processLineage: [720])
        ])
        XCTAssertEqual(result.unreadableProcessIDs, [])
    }

    func testReadsEveryQEMUCPUAndMemoryForm() {
        let cpus: [(String, Int?)] = [
            ("6", 6), ("cpus=4", 4), ("6,sockets=1,cores=6,threads=1", 6), ("sockets=2,cores=4,threads=2", 16),
            ("2,maxcpus=8", 8), ("4,sockets=1,dies=1,clusters=1,cores=4,threads=1", 4),
            ("", nil), ("0", nil), ("six", nil), ("4,turbo=on", nil), ("cores=-2", nil)
        ]
        for (value, expected) in cpus {
            XCTAssertEqual(HostProbeParsing.qemuCPUCount(value[...]), expected, "-smp \(value)")
        }
        let memory: [(String, UInt64?)] = [
            ("8192", 8 << 30), ("8192M", 8 << 30), ("8G", 8 << 30), ("8g", 8 << 30), ("size=8G", 8 << 30),
            ("4G,slots=2,maxmem=16G", 16 << 30), ("1.5G", 1_536 << 20), ("1T", 1 << 40), ("524288K", 512 << 20),
            ("", nil), ("0", nil), ("lots", nil), ("8Q", nil), ("8G,shared=on", nil), ("99999999999999999999G", nil)
        ]
        for (value, expected) in memory {
            XCTAssertEqual(HostProbeParsing.qemuMemoryBytes(value[...]), expected, "-m \(value)")
        }
    }

    func testDubiousQEMUOptionsMakeTheGuestUnreadable() {
        let processes = """
          800     1 /opt/homebrew/bin/qemu-system-aarch64 -accel hvf -smp 2
          801     1 /opt/homebrew/bin/qemu-system-aarch64 -accel hvf -m 2G -m 4G
          802     1 /opt/homebrew/bin/qemu-system-aarch64 -accel hvf -m 2G -readconfig /tmp/vm.cfg
          803     1 /opt/homebrew/bin/qemu-system-aarch64 -accel hvf -m 2G -smp lots
          804     1 /opt/homebrew/bin/qemu-system-aarch64 -accel hvf -m
        """
        let result = HostProbeParsing.virtualMachineProcesses(processes)
        XCTAssertEqual(result.otherGuests, [])
        XCTAssertEqual(result.unreadableProcessIDs, [800, 801, 802, 803, 804])
    }

    func testCountsAWrappedQEMUGuestOnce() {
        // A launcher still running as the parent of the QEMU process repeats its arguments.
        let processes = """
          900     1 /usr/bin/sudo /opt/homebrew/bin/qemu-system-aarch64 -accel hvf -smp 2 -m 2G
          901   900 /opt/homebrew/bin/qemu-system-aarch64 -accel hvf -smp 2 -m 2G
        """
        let result = HostProbeParsing.virtualMachineProcesses(processes)
        XCTAssertEqual(result.otherGuests.map(\.vmDirectory), ["process 901"])
    }

    // `ps` joins a process's arguments with single spaces, so a name with a space reaches us as two words.
    func testAQEMUGuestNameWithSpacesIsReadWholeAndStopsAtTheNextOption() {
        let cases: [(String, String?)] = [
            ("-name guest=Example Desk -machine virt -accel hvf", "Example Desk"),
            ("-accel hvf -name guest=Example Desk,process=desk -m 4G", "Example Desk"),
            ("-name Example Desk -accel hvf", "Example Desk"),
            ("-name guest=Example -accel hvf", "Example"),
            ("-name process=desk,debug-threads=on -accel hvf", nil),
            ("-accel hvf -name", nil),
            ("-name -accel hvf", nil),
            ("-name guest=/tmp/Example -accel hvf", nil),
            ("-name foo /tmp/disk.qcow2 -accel hvf", "foo"),
            ("-name guest=foo disk.img -accel hvf", "foo"),
            ("-name guest=Example Desk disk.raw", "Example Desk"),
            ("-name foo disk.vhdx -accel hvf", "foo"),
            ("-name foo DISK.IMG -accel hvf", "foo"),
            ("-name foo disk.QED", "foo")
        ]
        for (arguments, expected) in cases {
            let words = arguments.split(separator: " ")
            XCTAssertEqual(HostProbeParsing.qemuDisplayName(words), expected, arguments)
        }
    }

    func testAQEMUGuestRemembersTheProcessesThatStartedIt() {
        let processes = """
          700     1 /Applications/Example Launcher.app/Contents/MacOS/Example Launcher
          710   700 /bin/bash /tmp/run-guest.sh
          720   710 /tmp/Example.app/Contents/MacOS/Example -name guest=Example Desk -accel hvf -m 8G -smp 4
          730     1 /opt/homebrew/bin/qemu-system-aarch64 -accel hvf -m 2G -smp 2
          740   741 /opt/homebrew/bin/qemu-system-aarch64 -accel hvf -m 2G -smp 2
          741   740 /bin/sh -c loop
        """
        let guests = Dictionary(
            uniqueKeysWithValues: HostProbeParsing.virtualMachineProcesses(processes).otherGuests.map { ($0.vmDirectory, $0) }
        )
        XCTAssertEqual(guests["process 720"]?.processLineage, [720, 710, 700], "its own process, then nearest first, never the system's own process 1")
        XCTAssertEqual(guests["process 720"]?.displayName, "Example Desk")
        XCTAssertEqual(guests["process 730"]?.processLineage, [730])
        XCTAssertEqual(guests["process 740"]?.processLineage, [740, 741], "a loop in the process list ends the walk")
    }

    // Apple's limit of two virtual machines covers macOS guests only; a QEMU or Linux guest never takes one of those seats.
    func testNoQEMUOrLinuxGuestTakesAMacOSSeat() {
        let processes = """
          700     1 /Applications/Example Launcher.app/Contents/MacOS/Example Launcher
          710   700 /bin/bash /tmp/run-guest.sh
          720   710 /tmp/Example.app/Contents/MacOS/Example -name guest=Example Desk -accel hvf -m 16G -smp 8
          730     1 /tmp/Other.app/Contents/MacOS/Other -name guest=Other -machine virt,accel=hvf -m 32G -smp 8
        """
        let qemu = HostProbeParsing.virtualMachineProcesses(processes).otherGuests
        XCTAssertEqual(qemu.count, 2)
        let linux = RunningGuest(vmDirectory: "/a/vms/ci", spec: GuestSpec(os: .linux, cpuCount: 4, memoryBytes: 6 << 30))
        let macOS = RunningGuest(vmDirectory: "/a/vms/qa", spec: GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30))
        func count(_ tart: [RunningGuest]) -> Int? {
            HostProbeParsing.inventory(
                tartGuests: tart, virtualizationProcesses: [], otherGuests: qemu, unreadableProcessIDs: []
            ).macOSGuestCount
        }
        XCTAssertEqual(count([]), 0, "two QEMU guests and no macOS guest leave both seats free")
        XCTAssertEqual(count([linux]), 0)
        XCTAssertEqual(count([linux, macOS]), 1)
        XCTAssertNil(GuestInventory.unknown("a guest could not be read").macOSGuestCount, "an unreadable inventory is not a count of zero")
    }

    func testUnreadableQEMUGuestMakesInventoryUnknownWithoutQuotingArguments() {
        let inventory = HostProbeParsing.inventory(
            tartGuests: [],
            virtualizationProcesses: [],
            otherGuests: [],
            unreadableProcessIDs: [804]
        )
        XCTAssertEqual(inventory, .unknown("the CPU and memory of the QEMU virtual machine in process 804 could not be read"))
    }

    func testQEMUGuestsDoNotHideAnUnmatchedVirtualizationProcess() {
        let tart = RunningGuest(vmDirectory: "/a/vms/qa-1", spec: GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30))
        let qemu = RunningGuest(vmDirectory: "process 700", spec: GuestSpec(os: .other, cpuCount: 6, memoryBytes: 8 << 30))
        XCTAssertEqual(
            HostProbeParsing.inventory(tartGuests: [tart], virtualizationProcesses: [.unidentified(1)], otherGuests: [qemu], unreadableProcessIDs: []),
            .known([tart, qemu])
        )
        XCTAssertEqual(
            HostProbeParsing.inventory(
                tartGuests: [tart],
                virtualizationProcesses: [.unidentified(1), .unidentified(2)],
                otherGuests: [qemu],
                unreadableProcessIDs: []
            ),
            .unknown("the virtual machine in Virtualization process 2 could not be identified")
        )
    }

    func testResolvesGuestDirectoryFromOpenConfigFile() {
        let lsof = "p9052\nf8\nn/Volumes/QA/tart-home/vms/qa-1/config.json\nf9\nn/dev/null\n"
        XCTAssertEqual(HostProbeParsing.virtualMachineDirectory(fromLsof: lsof), "/Volumes/QA/tart-home/vms/qa-1")
        XCTAssertNil(HostProbeParsing.virtualMachineDirectory(fromLsof: "p1\nn/dev/null\n"))
    }

    func testVirtualMachinesOutsideTartMakeInventoryUnknown() {
        let guest = RunningGuest(vmDirectory: "/a/vms/qa-1", spec: GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30))
        XCTAssertEqual(
            HostProbeParsing.inventory(tartGuests: [guest], virtualizationProcesses: [.unidentified(1)], otherGuests: [], unreadableProcessIDs: []),
            .known([guest])
        )
        XCTAssertEqual(
            HostProbeParsing.inventory(
                tartGuests: [guest],
                virtualizationProcesses: [.unidentified(1), .unidentified(2)],
                otherGuests: [],
                unreadableProcessIDs: []
            ),
            .unknown("the virtual machine in Virtualization process 2 could not be identified")
        )
    }

    // A Lume guest (guest-1 on host-a) is counted from its own config.json instead of holding every start.
    func testCountsAnAppleVirtualizationGuestOutsideTartFromItsConfig() {
        let tart = RunningGuest(vmDirectory: "/x/tart-home/vms/qa-1", spec: GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30))
        let lumeSpec = GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)
        let processes = [
            HostProbeParsing.VirtualizationProcess(pid: 9_397, directory: "/x/tart-home/vms/qa-1", spec: nil),
            HostProbeParsing.VirtualizationProcess(pid: 67_580, directory: "/x/lume-vms/guest-1", spec: lumeSpec)
        ]
        XCTAssertEqual(
            HostProbeParsing.inventory(tartGuests: [tart], virtualizationProcesses: processes, otherGuests: [], unreadableProcessIDs: []),
            .known([tart, RunningGuest(vmDirectory: "/x/lume-vms/guest-1", spec: lumeSpec, displayName: "guest-1")])
        )
    }

    func testHoldsNamingTheGuestWhoseSizeCannotBeRead() {
        let processes = [HostProbeParsing.VirtualizationProcess(pid: 67_580, directory: "/x/lume-vms/guest-1", spec: nil)]
        XCTAssertEqual(
            HostProbeParsing.inventory(tartGuests: [], virtualizationProcesses: processes, otherGuests: [], unreadableProcessIDs: []),
            .unknown("the CPU and memory of guest-1 (/x/lume-vms/guest-1, Virtualization process 67580) could not be read")
        )
    }

    func testReadsGuestSizeFromTartAndLumeConfigFiles() {
        let lume = #"{"cpuCount":4,"memorySize":8589934592,"os":"macOS","diskSize":161061273600,"networkMode":"nat"}"#
        let tart = #"{"version":1,"os":"darwin","arch":"arm64","cpuCount":6,"memorySize":17179869184}"#
        let linux = #"{"cpuCount":2,"memorySize":2147483648,"os":"linux"}"#
        XCTAssertEqual(HostProbeParsing.guestSpec(fromVirtualMachineConfig: Data(lume.utf8)), GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30))
        XCTAssertEqual(HostProbeParsing.guestSpec(fromVirtualMachineConfig: Data(tart.utf8)), GuestSpec(os: .macOS, cpuCount: 6, memoryBytes: 16 << 30))
        XCTAssertEqual(HostProbeParsing.guestSpec(fromVirtualMachineConfig: Data(linux.utf8))?.os, .linux)
        XCTAssertNil(HostProbeParsing.guestSpec(fromVirtualMachineConfig: Data(#"{"cpuCount":2,"memorySize":2147483648,"os":"windows"}"#.utf8)))
        XCTAssertNil(HostProbeParsing.guestSpec(fromVirtualMachineConfig: Data(#"{"cpuCount":0,"memorySize":2147483648,"os":"linux"}"#.utf8)))
        XCTAssertNil(HostProbeParsing.guestSpec(fromVirtualMachineConfig: Data(#"{"memorySize":2147483648,"os":"linux"}"#.utf8)))
    }

    func testResolvesAVirtualizationProcessToItsGuestFolder() {
        let lsof = "p67580\nf3\nn/private/var/folders/T/lume-config-guest-1\nf9\nn/Example/lume-vms/guest-1/nvram.bin\n"
            + "f10\nn/Example/lume-vms/guest-1/disk.img\n"
        XCTAssertEqual(HostProbeParsing.virtualizationDirectory(fromLsof: lsof), "/Example/lume-vms/guest-1")
        XCTAssertNil(HostProbeParsing.virtualizationDirectory(fromLsof: "p1\nn/dev/null\n"))
    }

    // Tart clones share the template's blocks, so only bytes the clone has written since cloning count.
    func testMeasuresOnlyBytesAClonedGuestHasWritten() throws {
        let root = FileManager.default.temporaryDirectory.appending(component: "written-\(UUID().uuidString)")
        let template = root.appending(component: "template")
        let clone = root.appending(component: "clone")
        try FileManager.default.createDirectory(at: template, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(repeating: 7, count: 16 << 20).write(to: template.appending(component: "disk.img"))
        try Data(repeating: 1, count: 1 << 20).write(to: template.appending(component: "nvram.bin"))
        XCTAssertEqual(clonefile(template.path(percentEncoded: false), clone.path(percentEncoded: false), 0), 0)
        XCTAssertEqual(HostProbeParsing.writtenBytes(inVirtualMachineDirectory: clone.path(percentEncoded: false)), 0)

        let disk = try FileHandle(forWritingTo: clone.appending(component: "disk.img"))
        try disk.seek(toOffset: 4 << 20)
        try disk.write(contentsOf: Data(repeating: 9, count: 2 << 20))
        try disk.close()
        let written = try XCTUnwrap(HostProbeParsing.writtenBytes(inVirtualMachineDirectory: clone.path(percentEncoded: false)))
        XCTAssertGreaterThanOrEqual(written, 2 << 20)
        XCTAssertLessThan(written, 4 << 20)
        XCTAssertNil(HostProbeParsing.writtenBytes(inVirtualMachineDirectory: root.appending(component: "missing").path()))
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
        let provider = TartHostSnapshotProvider(homeProvider: FixedHome(url: URL(filePath: home)), shell: ProcessShell())
        let snapshot = try await provider.snapshot(template: template)
        print("LIVE snapshot:", snapshot)
        print("LIVE decision:", CapacityPolicy().evaluate(snapshot.host, committed: [], proposed: [snapshot.template]))
        print("LIVE host without a template:", try await provider.hostSnapshot())
    }
}

struct FixedHome: TartHomeProvider {
    let url: URL
    var homeFolderURL: URL? { url }
}

extension HostProbeParsing.VirtualizationProcess {
    static func unidentified(_ pid: Int32) -> Self {
        Self(pid: pid, directory: nil, spec: nil)
    }

    func testDiskImageFoldersComeFromLargeFilesOnNumberedDescriptorsOnly() {
        let gib: UInt64 = 1 << 30
        let lsof = [
            "p1", "fcwd", "s64", "n/",
            "ftxt", "s\(4 * gib)", "n/System/Library/dyld/shared-cache",
            "fmem", "s\(2 * gib)", "n/Example/mapped/big.bin",
            "f3", "s\(1_611 << 20)", "n/Example/vms/one/system.erofs",
            "f4", "s\(100)", "n/Example/vms/one/console.log",
            "f5", "s\(8 * gib)", "n/Example/vms/one/data.img",
            "f6", "s\(20 * gib)", "n/Example/lima/instance/disk",
            "f7", "s\(300 << 20)", "n/Example/vms/small/nvram.bin",
            "f8", "s\(256 * gib)", "n/Example/lume/guest/disk.img"
        ].joined(separator: "\n") + "\n"
        XCTAssertEqual(
            HostProbeParsing.virtualizationDirectories(fromLsof: lsof),
            ["/Example/vms/small", "/Example/lume/guest", "/Example/vms/one", "/Example/lima/instance"],
            "the folders of disk.img and nvram.bin come first, then each large disk image's folder once"
        )
        let twoGiB = "p1\nf5\ns\(2 * gib)\nn/Example/a/disk\n"
        XCTAssertEqual(HostProbeParsing.virtualizationDirectories(fromLsof: twoGiB, minimumDiskBytes: 4 * gib), [])
        XCTAssertEqual(HostProbeParsing.virtualizationDirectories(fromLsof: ""), [])
    }

    func testLimaConfigSizeIsReadFromTheTopLevelOnly() {
        let config = [
            "# comment", "vmType: vz", "cpus: 4", "memory: 6144MiB", "disk: 20GiB",
            "mounts:", "  - location: x", "    cpus: 99"
        ].joined(separator: "\n")
        let spec = HostProbeParsing.guestSpec(fromLimaConfig: config)
        XCTAssertEqual(spec, GuestSpec(os: .linux, cpuCount: 4, memoryBytes: 6 << 30))
        let quoted = HostProbeParsing.guestSpec(fromLimaConfig: "cpus: \"2\"\nmemory: '4GiB'\n")
        XCTAssertEqual(quoted, GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 << 30))
        XCTAssertEqual(HostProbeParsing.guestSpec(fromLimaConfig: "cpus: 2\nmemory: 1.5GiB\n")?.memoryBytes, 3 << 29)
        let unusable = [
            "", "cpus: 4\n", "memory: 4GiB\n", "cpus: 0\nmemory: 4GiB\n",
            "cpus: 4\nmemory: lots\n", "cpus: 4\nmemory: 4\n"
        ]
        for bad in unusable {
            XCTAssertNil(HostProbeParsing.guestSpec(fromLimaConfig: bad), bad.debugDescription)
        }
    }

    func testLaunchDescriptionSizeNeedsBothFields() {
        XCTAssertEqual(
            HostProbeParsing.guestSpec(fromLaunchDescription: Data(#"{"name":"box","cpus":2,"memory_mib":2048}"#.utf8)),
            GuestSpec(os: .other, cpuCount: 2, memoryBytes: 2 << 30)
        )
        for bad in [#"{"cpus":2}"#, #"{"memory_mib":2048}"#, #"{"cpus":0,"memory_mib":2048}"#, "not json"] {
            XCTAssertNil(HostProbeParsing.guestSpec(fromLaunchDescription: Data(bad.utf8)), bad)
        }
    }
}
