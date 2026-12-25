import Foundation
@testable import VirtualMachineData
import VirtualMachineDomain
import XCTest

// A base class shares its members with the two test classes, so they cannot be private.
// swiftlint:disable test_case_accessibility

/// A temporary folder of tool files and the provider that reads them beside a process list.
class RunningGuestTestCase: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appending(component: "guest-tools-\(UUID().uuidString)")
    var rootPath: String { (root.path(percentEncoded: false) as NSString).standardizingPath + "/" }

    let parallelsApp = "/Applications/Parallels Desktop.app/Contents/MacOS"

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root.appending(path: "tart-home/vms"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }
}

extension RunningGuestTestCase {
    /// Parallels' own processes while no guest runs, as `ps` lists them.
    var parallelsServices: String {
        """
         100 1 \(parallelsApp)/launchd_user_wrapper
         101 100 \(parallelsApp)/Parallels Service start
         102 101 /bin/bash -p -s -- start /Applications/Parallels Desktop.app
         103 102 \(parallelsApp)/Parallels Service.app/Contents/MacOS/prl_disp_service --pidfile /var/run/p.pid --launchd-mode
         104 102 /bin/bash -p \(parallelsApp)/watchdog start 60 20 \(parallelsApp)/prl_naptd start
         105 104 \(parallelsApp)/prl_naptd start
         106 1 /Applications/Parallels Desktop.app/Contents/PlugIns/x.appex/Contents/MacOS/x -BSServiceDomains {}
        """
    }

    /// The first `<Number>` is another device's, as in a real file.
    func parallelsConfig(cpus: Int, memory: Int, osType: Int) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <ParallelsVirtualMachine>
          <Identification><VmName>guest-01</VmName></Identification>
          <Settings><General><OsType>\(osType)</OsType></General></Settings>
          <Hardware>
            <Hdd><Number>99</Number></Hdd>
            <Cpu><Number>\(cpus)</Number></Cpu>
            <Memory><RAM>\(memory)</RAM></Memory>
          </Hardware>
        </ParallelsVirtualMachine>
        """
    }

    /// Writes a file under the temporary folder and returns its folder's path.
    func write(_ text: String, to path: String) throws -> String {
        let url = URL(fileURLWithPath: rootPath + path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return (url.path(percentEncoded: false) as NSString).deletingLastPathComponent
    }

    func assertUnknown(_ inventory: GuestInventory, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case .unknown = inventory else {
            return XCTFail("\(message): \(inventory)", file: file, line: line)
        }
    }

    /// A Virtualization process holding `disk`.
    func virtualization(disk: String) async throws -> GuestInventory {
        try await inventory(
            " 901 1 \(HostSnapshotProviderTests.virtualizationExecutable)", openFiles: [901: "f9\ns\(64 << 30)\nn\(disk)\n"]
        )
    }

    func vfkit(_ options: String, folder: String) async throws -> GuestInventory {
        try await inventory(
            """
             900 1 /opt/podman/bin/vfkit \(options)
             901 1 \(HostSnapshotProviderTests.virtualizationExecutable)
            """,
            openFiles: [901: "f9\ns\(64 << 30)\nn\(folder)/disk.raw\n"]
        )
    }

    /// Writes a UTM Apple bundle and returns its path.
    func writeUTM(_ path: String, system: String, named: Bool = true) throws -> String {
        var configuration: [String: Any] = [
            "Backend": "Apple",
            "System": ["CPUCount": 2, "MemorySize": 4_096, "Boot": ["OperatingSystem": system]]
        ]
        if named {
            configuration["Information"] = ["Name": "guest"]
        }
        let data = try PropertyListSerialization.data(fromPropertyList: configuration, format: .xml, options: 0)
        _ = try write("", to: path + "/Data/disk.img")
        return try write(XCTUnwrap(String(bytes: data, encoding: .utf8)), to: path + "/config.plist")
    }

    /// Without `executables` the system is taken not to say what a process runs, so its command line is judged alone.
    func inventory(
        _ processes: String, openFiles: [Int32: String] = [:], executables: [Int32: String] = [:]
    ) async throws -> GuestInventory {
        let shell = ScriptedShell { executable, arguments in
            switch executable {
            case "ps":
                return processes + "\n"
            case "lsof":
                return arguments.compactMap(Int32.init).first.flatMap { openFiles[$0] } ?? ""
            default:
                return try HostSnapshotProviderTests.answer(executable)
            }
        }
        var provider = TartHostSnapshotProvider(
            homeProvider: FixedHome(url: root.appending(component: "tart-home")),
            shell: shell,
            startupVolumePath: rootPath,
            tartPath: "/usr/local/bin/tart",
            userHomePath: rootPath + "home"
        )
        provider.executableOfProcess = { pid in executables[pid].map { .path($0) } ?? .unknown }
        return try await provider.hostSnapshot().guests
    }

    func specs(_ inventory: GuestInventory) -> [GuestSpec]? {
        guard case let .known(guests) = inventory else {
            XCTFail("unknown: \(inventory)")
            return nil
        }
        return guests.map(\.spec)
    }
}
// swiftlint:enable test_case_accessibility
