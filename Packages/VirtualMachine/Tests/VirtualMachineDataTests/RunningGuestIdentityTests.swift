import Foundation
@testable import VirtualMachineData
import VirtualMachineDomain
import XCTest

/// What keeps a count right: a program is judged by what it is, a system is never guessed, and no read may prompt.
final class RunningGuestIdentityTests: RunningGuestTestCase {
    /// Every spelling vfkit's parser takes names the same boot loader, and one that tells no system leaves it unknown.
    func testNeverTakesAVfkitMacOSGuestForAnotherSystem() async throws {
        let folder = try write("", to: "vfkit/disk.raw")
        let sized = "--cpus=6 -m 4096 --device virtio-blk,path=\(folder)/disk.raw"
        for option in ["--bootloader=macos,x=/y", "-b macos,x=/y", "-b=macos", "--bootloader macos"] {
            let guests = try await vfkit("\(option) \(sized)", folder: folder)
            XCTAssertEqual(specs(guests), [GuestSpec(os: .macOS, cpuCount: 6, memoryBytes: 4 << 30)], option)
        }
        let linux = try await vfkit("--kernel /k --initrd /i \(sized)", folder: folder)
        XCTAssertEqual(specs(linux), [GuestSpec(os: .linux, cpuCount: 6, memoryBytes: 4 << 30)])
        for option in ["", "--bootloader=novel"] {
            let guests = try await vfkit("\(option) \(sized)", folder: folder)
            assertUnknown(guests, option)
        }
    }

    /// Parallels runs only macOS guests on Apple Virtualization, whatever the folder is called.
    func testNeverTakesAParallelsMacOSGuestForAnotherSystem() async throws {
        for (name, osType) in [("in-a-pvm.pvm", 7), ("in-a-folder", 7)] {
            let bundle = try write(parallelsConfig(cpus: 4, memory: 8_192, osType: osType), to: "\(name)/config.pvs")
            let guests = try await virtualization(disk: bundle + "/disk0.img")
            XCTAssertEqual(specs(guests), [GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)], name)
        }
        for osType in [8, 0] {
            let bundle = try write(parallelsConfig(cpus: 4, memory: 8_192, osType: osType), to: "type\(osType).pvm/config.pvs")
            let guests = try await virtualization(disk: bundle + "/disk0.img")
            assertUnknown(guests, "\(osType)")
        }
    }

    func testReadsTheSystemALimaConfigNames() async throws {
        let lines: [(String, GuestOS)] = [
            ("", .linux), ("os: null", .linux), ("os: ~", .linux), ("os:", .linux), ("os: ", .linux), ("os: \"\"", .linux),
            ("os: default", .linux), ("os: # unset", .linux), ("os: null # unset", .linux), ("os: \"Linux\"", .linux),
            ("os: Darwin", .macOS), ("os: Darwin # a Mac", .macOS), ("os: \"Darwin\"\t# a Mac", .macOS),
            ("os: FreeBSD", .other), ("os: Windows", .other)
        ]
        for (index, (line, os)) in lines.enumerated() {
            let folder = try write("\(line)\ncpus: 4\nmemory: 8GiB\n", to: "lima-\(index)/lima.yaml")
            let guests = try await virtualization(disk: folder + "/disk.img")
            XCTAssertEqual(specs(guests), [GuestSpec(os: os, cpuCount: 4, memoryBytes: 8 << 30)], line)
        }
    }

    func testALimaSystemLineAloneNeverLeavesTheSizeUnknown() async throws {
        let lines = [
            "os: !!str Linux", "os: &a Linux", "os: SomethingNew", "os: !!str SomethingNew", "os: Darwin#14",
            "os: Not Darwin", "os: [Darwin]", "os: !!str", "os: &a", "os: *a"
        ]
        for (index, line) in lines.enumerated() {
            let folder = try write("\(line)\ncpus: 4\nmemory: 8GiB\n", to: "lima-unknown-\(index)/lima.yaml")
            let guests = try await virtualization(disk: folder + "/disk.img")
            XCTAssertEqual(specs(guests), [GuestSpec(os: .linux, cpuCount: 4, memoryBytes: 8 << 30)], line)
        }
    }

    func testAMacOSLimaGuestKeepsItsSeatInEveryFormLimaAccepts() async throws {
        let lines = [
            "os: Darwin", "os: \"Darwin\"", "os: 'Darwin' # a Mac", "os: \"Darwin\"# a Mac", "os:\tDarwin",
            "os: !!str Darwin", "os: &a Darwin", "os: !!str &a \"Darwin\"", "os: &a !!str 'Darwin' # a Mac",
            "os: ! Darwin", "os: !custom Darwin", "os: !<tag:yaml.org,2002:str> Darwin"
        ]
        for (index, line) in lines.enumerated() {
            let folder = try write("\(line)\ncpus: 4\nmemory: 8GiB\n", to: "lima-mac-\(index)/lima.yaml")
            let guests = try await virtualization(disk: folder + "/disk.img")
            XCTAssertEqual(specs(guests), [GuestSpec(os: .macOS, cpuCount: 4, memoryBytes: 8 << 30)], line)
        }
    }

    func testCountsAProgramThatStaysTheParentOfItsCopyOnce() async throws {
        let arguments = "/opt/homebrew/bin/krunkit --cpus 5 --memory 2048"
        let copied = try await inventory(" 900 1 \(arguments)\n 901 900 \(arguments)")
        XCTAssertEqual(specs(copied)?.count, 1)
        let separate = try await inventory(" 900 1 \(arguments)\n 901 1 \(arguments)")
        XCTAssertEqual(specs(separate)?.count, 2)
    }

    func testReadsAMacOSGuestTypeFromVMwareAndVirtualBox() async throws {
        let vmx = try write("memsize = \"4096\"\nguestOS = \"darwin23-64\"", to: "m.vmwarevm/m.vmx")
        let vmware = try await inventory(" 900 1 /Applications/VMware Fusion.app/Contents/Library/vmware-vmx \(vmx)/m.vmx")
        XCTAssertEqual(specs(vmware)?.map(\.os), [.macOS])
        let settings = "<VirtualBox><Machine name=\"m\" OSType=\"MacOS_64\"><Hardware><Memory RAMSize=\"4096\"/></Hardware></Machine></VirtualBox>"
        let vbox = try write(settings, to: "m/m.vbox")
        let virtualBox = try await inventory(" 900 1 /x/VBoxHeadless --startvm m", openFiles: [900: "n\(vbox)/Logs/VBox.log\n"])
        XCTAssertEqual(specs(virtualBox)?.map(\.os), [.macOS])
    }

    func testDoesNotGuessTheSystemOfAUTMGuest() async throws {
        let bundle = try writeUTM("odd.utm", system: "SomethingNew")
        let guests = try await virtualization(disk: bundle + "/Data/disk.img")
        assertUnknown(guests, "SomethingNew")
    }

    /// The system's answer about what a process runs decides, not the words of its command.
    func testACommandThatOnlyNamesAProgramIsNotAGuest() async throws {
        let commands: [(command: String, runs: String)] = [
            ("/usr/bin/tail logs/vmware-vmx", "/usr/bin/tail"),
            ("/bin/cat ./krunkit", "/bin/cat"),
            ("/usr/bin/vim docs/prl_vm_app", "/usr/bin/vim"),
            ("/usr/bin/git show HEAD:dir/com.docker.krun", "/usr/bin/git"),
            ("/usr/bin/cat dir/OrbStack Helper vmgr", "/usr/bin/cat")
        ]
        for (command, runs) in commands {
            let guests = try await inventory(" 900 1 \(command)", executables: [900: runs])
            XCTAssertEqual(guests, .known([]), command)
        }
    }

    /// A real process, judged by what the system says it runs: `cat` waiting on a file that carries a tool's name.
    func testARealProcessThatReadsAFileNamedLikeAToolHoldsNothing() async throws {
        let logs = root.appending(path: "logs")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        XCTAssertEqual(mkfifo(logs.appending(component: "vmware-vmx").path(percentEncoded: false), 0o600), 0)
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/bin/cat")
        reader.arguments = ["logs/vmware-vmx"]
        reader.currentDirectoryURL = root
        try reader.run()
        // Not `terminate` and `waitUntilExit`: waiting on a child from an async test can stall.
        defer { kill(reader.processIdentifier, SIGKILL) }
        let list = " \(reader.processIdentifier) 1 /bin/cat logs/vmware-vmx\n"
        let shell = ScriptedShell { executable, _ in
            executable == "ps" ? list : try HostSnapshotProviderTests.answer(executable)
        }
        let provider = TartHostSnapshotProvider(
            homeProvider: FixedHome(url: root.appending(component: "tart-home")), shell: shell,
            startupVolumePath: rootPath, tartPath: "/usr/local/bin/tart"
        )
        let guests = try await provider.hostSnapshot().guests
        XCTAssertEqual(guests, .known([]))
    }

    /// A real tool is counted through a link to it, and on a path that reads like an option.
    func testCountsAProgramTheSystemNames() async throws {
        let target = try write("", to: "cellar/krunkit-1.0")
        let link = rootPath + "bin - tools/krunkit"
        try FileManager.default.createDirectory(atPath: rootPath + "bin - tools", withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: target + "/krunkit-1.0")
        let resolved = try XCTUnwrap(HostProbeParsing.resolvedPath(link))
        let guests = try await inventory(" 900 1 \(link) --cpus 2 --memory 1024", executables: [900: resolved])
        XCTAssertEqual(specs(guests)?.map(\.cpuCount), [2])
    }

    func testNoticesEveryWayVirtualBoxStartsAGuest() async throws {
        for option in ["--startvm x", "--startvm=x", "-startvm x", "-s x"] {
            let guests = try await inventory(" 900 1 /x/VBoxHeadless \(option)")
            assertUnknown(guests, option)
        }
    }

    func testReadsAParallelsFolderFollowedByAnotherOption() async throws {
        for name in ["plain.pvm", "My -beta - work.pvm"] {
            let bundle = try write(parallelsConfig(cpus: 2, memory: 4_096, osType: 9), to: "\(name)/config.pvs")
            let guests = try await inventory(" 900 1 \(parallelsApp)/Parallels VM.app/Contents/MacOS/prl_vm_app --log-dir \(bundle) -psn_0_12345")
            XCTAssertEqual(specs(guests)?.map(\.cpuCount), [2], name)
        }
    }

    /// Reading in another app's container or a guarded folder can raise a privacy prompt, so the guest is held unread.
    func testReadsNoSettingsWhereAReadCanRaiseAPrompt() async throws {
        let utm = try writeUTM("home/Library/Containers/com.utmapp.UTM/Data/Documents/x.utm", system: "Linux")
        assertUnknown(try await virtualization(disk: utm + "/Data/disk.img"), "UTM's container")
        let config = #"{"cpuCount":4,"memorySize":8589934592,"os":"linux"}"#
        let other = try write(config, to: "home/Library/Containers/com.docker.docker/Data/vms/0/config.json")
        assertUnknown(try await virtualization(disk: other + "/disk.img"), "a config.json in another app's container")
        let vmx = try write("memsize = \"4096\"", to: "home/Documents/Virtual Machines.localized/v.vmwarevm/v.vmx")
        assertUnknown(
            try await inventory(" 900 1 /Applications/VMware Fusion.app/Contents/Library/vmware-vmx \(vmx)/v.vmx"), "Documents"
        )
    }

    func testReadsTheSameSettingsAnywhereElse() async throws {
        let utm = try writeUTM("home/VMs/x.utm", system: "Linux")
        let guests = try await virtualization(disk: utm + "/Data/disk.img")
        XCTAssertEqual(specs(guests)?.map(\.os), [.linux])
        let vmx = try write("memsize = \"4096\"", to: "home/Virtual Machines.localized/v.vmwarevm/v.vmx")
        let vmware = try await inventory(" 900 1 /Applications/VMware Fusion.app/Contents/Library/vmware-vmx \(vmx)/v.vmx")
        XCTAssertEqual(specs(vmware)?.map(\.memoryBytes), [4 << 30])
    }

    func testShowsNoUTMBundleNameThatIsNotPlain() async throws {
        let bundle = try writeUTM("<odd>.utm", system: "Linux", named: false)
        let guests = try await virtualization(disk: bundle + "/Data/disk.img")
        guard case let .known(list) = guests else {
            return XCTFail("unknown: \(guests)")
        }
        XCTAssertEqual(list.map(\.displayName), ["Data"])
    }

    func testLoadsNoExternalEntity() async throws {
        let secret = try write("4096", to: "secret/value") + "/value"
        let config = """
        <?xml version="1.0"?>
        <!DOCTYPE ParallelsVirtualMachine [<!ENTITY ram SYSTEM "file://\(secret)">]>
        <ParallelsVirtualMachine><Hardware><Cpu><Number>2</Number></Cpu><Memory><RAM>&ram;</RAM></Memory></Hardware></ParallelsVirtualMachine>
        """
        let bundle = try write(config, to: "entity.pvm/config.pvs")
        let guests = try await inventory(" 900 1 \(parallelsApp)/Parallels VM.app/Contents/MacOS/prl_vm_app --log-dir \(bundle)")
        assertUnknown(guests, "external entity")
    }

    /// A program's name inside another command's arguments is not that program.
    func testDoesNotTakeACommandThatOnlyNamesAProgramForAGuest() async throws {
        let guests = try await inventory("""
         900 1 /usr/bin/grep /Applications/Parallels Desktop.app/Contents/MacOS/Parallels VM.app/Contents/MacOS/prl_vm_app
         901 1 /usr/bin/tail -f /tmp/logs/vmware-vmx
         902 1 /usr/bin/pgrep krunkit
         903 1 /usr/local/bin/krunkit-helper --cpus 2 --memory 512
        """)
        XCTAssertEqual(guests, .known([]))
    }
}
