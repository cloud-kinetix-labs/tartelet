import Foundation
@testable import VirtualMachineData
import VirtualMachineDomain
import XCTest

/// One test per virtual machine tool, through the provider: a process list and the files that tool keeps. No tool's
/// command line is stood in for, so asking one fails the read.
final class RunningGuestToolsTests: RunningGuestTestCase {
    func testCountsARunningParallelsGuestAndNoneOfItsServices() async throws {
        let bundle = try write(parallelsConfig(cpus: 6, memory: 12_288, osType: 8), to: "My VMs/guest 01.pvm/config.pvs")
        let guests = try await inventory(parallelsServices + """

         900   870 \(parallelsApp)//Parallels VM.app/Contents/MacOS/prl_vm_app --vm-name guest 01 --uuid {a} --dir-uuid {b} --log-dir \(bundle)
         870     1 /Applications/Parallels Desktop.app/Contents/MacOS/prl_client_app
        """)
        XCTAssertEqual(guests, .known([RunningGuest(
            vmDirectory: bundle, spec: GuestSpec(os: .other, cpuCount: 6, memoryBytes: 12 << 30),
            displayName: "guest-01", processLineage: [900, 870]
        )]))
    }

    func testReadsAParallelsLinuxGuestAsLinux() async throws {
        let bundle = try write(parallelsConfig(cpus: 2, memory: 4_096, osType: 9), to: "linux.pvm/config.pvs")
        let guests = try await inventory(" 900 1 \(parallelsApp)/Parallels VM.app/Contents/MacOS/prl_vm_app --log-dir \(bundle)")
        XCTAssertEqual(specs(guests), [GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 4 << 30)])
    }

    /// Parallels with only a suspended or stopped guest runs its services and no `prl_vm_app`.
    func testCountsNothingForParallelsServicesAlone() async throws {
        let guests = try await inventory(parallelsServices)
        XCTAssertEqual(guests, .known([]))
    }

    func testHoldsForAParallelsGuestWhoseSizeCannotBeRead() async throws {
        let guests = try await inventory(" 900 1 \(parallelsApp)/Parallels VM.app/Contents/MacOS/prl_vm_app --log-dir \(rootPath)gone.pvm")
        XCTAssertEqual(guests, .unknown("the CPU and memory of the Parallels virtual machine in process 900 could not be read"))
    }

    /// A Parallels macOS guest runs on Apple Virtualization: the window process and the Virtualization process are one guest.
    func testCountsAParallelsMacOSGuestOnce() async throws {
        let bundle = try write(parallelsConfig(cpus: 4, memory: 8_192, osType: 7), to: "mac.macvm/config.pvs")
        let guests = try await inventory(
            """
             900 1 \(parallelsApp)/Parallels Mac VM.app/Contents/MacOS/prl_macvm_app --openvm \(bundle) --log-dir \(bundle)
             901 1 \(HostSnapshotProviderTests.virtualizationExecutable)
            """,
            openFiles: [901: "f9\ns\(64 << 30)\nn\(bundle)/disk0.img\n"]
        )
        XCTAssertEqual(specs(guests), [GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)])
        XCTAssertEqual(guests.macOSGuestCount, 1)
    }

    func testCountsAVMwareFusionGuestFromItsVmx() async throws {
        let vmx = """
        displayName = "Ubuntu"
        numvcpus = "3"
        memsize = "6144"
        guestOS = "arm-ubuntu-64"
        """
        let folder = try write(vmx, to: "Virtual Machines.localized/u.vmwarevm/u.vmx")
        let guests = try await inventory(
            #" 900 1 /Applications/VMware Fusion.app/Contents/Library/vmware-vmx -s vmx.stdio.keep=TRUE -# product=64;name=VMware Fusion "#
                + "-@ duplex=3 \(folder)/u.vmx"
        )
        XCTAssertEqual(guests, .known([RunningGuest(
            vmDirectory: folder, spec: GuestSpec(os: .linux, cpuCount: 3, memoryBytes: 6 << 30),
            displayName: "Ubuntu", processLineage: [900]
        )]))
    }

    func testHoldsForAVMwareGuestWithoutAMemorySize() async throws {
        let folder = try write("numvcpus = \"2\"", to: "bare.vmwarevm/bare.vmx")
        let guests = try await inventory(" 900 1 /Applications/VMware Fusion.app/Contents/Library/vmware-vmx \(folder)/bare.vmx")
        XCTAssertEqual(guests, .unknown("the CPU and memory of the VMware Fusion virtual machine in process 900 could not be read"))
    }

    /// The manager window is the same program without `--startvm`, and a snapshot keeps its own hardware.
    func testCountsAVirtualBoxGuestFromItsSettingsFile() async throws {
        let settings = """
        <?xml version="1.0"?>
        <VirtualBox xmlns="http://www.virtualbox.org/">
          <Machine name="box one" OSType="Debian_arm64">
            <Snapshot><Hardware><CPU count="16"/><Memory RAMSize="65536"/></Hardware></Snapshot>
            <Hardware><CPU count="2"/><Memory RAMSize="3072"/></Hardware>
          </Machine>
        </VirtualBox>
        """
        let folder = try write(settings, to: "VirtualBox VMs/box one/box one.vbox")
        let app = "/Applications/VirtualBox.app/Contents/MacOS"
        let guests = try await inventory(
            """
             800 1 \(app)/VirtualBoxVM
             900 1 \(app)/VBoxHeadless --comment box one --startvm 4d1a000a --vrde config
            """,
            openFiles: [900: "f3\nn\(folder)/Logs/VBox.log\n"]
        )
        XCTAssertEqual(guests, .known([RunningGuest(
            vmDirectory: folder, spec: GuestSpec(os: .linux, cpuCount: 2, memoryBytes: 3 << 30),
            displayName: "box one", processLineage: [900]
        )]))
    }

    /// krunkit's arguments do not tell the system.
    func testCountsAKrunkitGuestFromItsArguments() async throws {
        for program in ["krunkit", "/opt/homebrew/bin/krunkit"] {
            let guests = try await inventory(" 900 1 \(program) --cpus 5 --memory 2048 --device virtio-blk,path=/x/disk")
            XCTAssertEqual(specs(guests), [GuestSpec(os: .other, cpuCount: 5, memoryBytes: 2 << 30)], program)
        }
    }

    func testCountsOrbStackOnlyWithBothLimitsSaved() async throws {
        let app = "/Applications/OrbStack.app/Contents/Frameworks"
        let processes = """
         900 1 \(app)/OrbStack Helper.app/Contents/MacOS/OrbStack Helper vmgr -build-id x
         901 900 \(app)/OrbStack Helper.app/Contents/MacOS/OrbStack Helper report-env
         902 900 \(app)/OrbStack Helper (VM).app/Contents/MacOS/OrbStack Helper (VM) ssh-proxy-fdpass
        """
        let unset = try await inventory(processes)
        XCTAssertEqual(unset, .unknown(
            "the CPU and memory of the OrbStack virtual machine in process 900 could not be read; set both limits in OrbStack's settings"
        ))
        _ = try write(#"{"cpu":4,"memory_mib":8192}"#, to: "home/.orbstack/vmconfig.json")
        let guests = try await inventory(processes)
        XCTAssertEqual(specs(guests), [GuestSpec(os: .linux, cpuCount: 4, memoryBytes: 8 << 30)])
    }

    func testHoldsForADockerVMMGuest() async throws {
        let guests = try await inventory(" 900 1 /Applications/Docker.app/Contents/MacOS/com.docker.krun run")
        XCTAssertEqual(guests, .unknown("the CPU and memory of the Docker virtual machine in process 900 could not be read"))
    }

    /// vfkit (Podman's Apple backend) runs on Apple Virtualization, so it sizes that process's guest and adds none.
    func testSizesAVfkitGuestFromVfkitsArguments() async throws {
        let folder = try write("", to: "podman/applehv/disk.raw")
        for (bootloader, os) in [("efi,variable-store=/x", GuestOS.other), ("macos,machineIdentifierPath=/x", .macOS)] {
            let guests = try await inventory(
                """
                 900 1 /opt/podman/bin/vfkit --cpus 6 --memory 4096 --bootloader \(bootloader) --device virtio-blk,path=\(folder)/disk.raw
                 901 1 \(HostSnapshotProviderTests.virtualizationExecutable)
                """,
                openFiles: [901: "f9\ns\(64 << 30)\nn\(folder)/disk.raw\n"]
            )
            XCTAssertEqual(specs(guests), [GuestSpec(os: os, cpuCount: 6, memoryBytes: 4 << 30)])
        }
    }

    func testSizesAUTMAppleGuestFromTheBundleAboveItsDisk() async throws {
        let configuration: [String: Any] = [
            "Backend": "Apple",
            "Information": ["Name": "Mac guest"],
            "System": ["CPUCount": 4, "MemorySize": 10_240, "Boot": ["OperatingSystem": "macOS"]]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: configuration, format: .xml, options: 0)
        let bundle = try write(XCTUnwrap(String(bytes: data, encoding: .utf8)), to: "Mac guest.utm/config.plist")
        _ = try write("", to: "Mac guest.utm/Data/disk.img")
        let guests = try await inventory(
            " 901 1 \(HostSnapshotProviderTests.virtualizationExecutable)",
            openFiles: [901: "f9\ns\(64 << 30)\nn\(bundle)/Data/disk.img\n"]
        )
        XCTAssertEqual(guests, .known([RunningGuest(
            vmDirectory: bundle + "/Data", spec: GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 10 << 30), displayName: "Mac guest"
        )]))
    }

    /// A name from a tool's file is shown only when it is a short plain one; the guest is counted either way.
    func testShowsNoNameThatIsNotPlain() async throws {
        let folder = try write("memsize = \"1024\"\ndisplayName = \"<b>secret</b>\"", to: "odd.vmwarevm/odd.vmx")
        let guests = try await inventory(" 900 1 /Applications/VMware Fusion.app/Contents/Library/vmware-vmx \(folder)/odd.vmx")
        guard case let .known(list) = guests else {
            return XCTFail("unknown: \(guests)")
        }
        XCTAssertEqual(list.map(\.displayName), [nil])
        XCTAssertEqual(specs(guests), [GuestSpec(os: .other, cpuCount: 1, memoryBytes: 1 << 30)])
    }
}
