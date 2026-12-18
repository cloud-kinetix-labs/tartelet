import Foundation
import ShellData
@testable import VirtualMachineData
import VirtualMachineDomain
import XCTest

/// A library on a volume macOS has stopped answering for must cost a timeout, never a thread or the app.
final class ManualMachineLibraryReadTests: XCTestCase {
    func testTwoSpellingsOfOneFolderHaveOneIdentity() throws {
        let real = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path(percentEncoded: false)
        let alias = real + "-alias"
        try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: real)
        defer {
            try? FileManager.default.removeItem(atPath: alias)
            try? FileManager.default.removeItem(atPath: real)
        }
        let identity = try XCTUnwrap(TartManualMachineHost.identityOnDisk(real))
        XCTAssertEqual(TartManualMachineHost.identityOnDisk(alias), identity)
        XCTAssertNil(TartManualMachineHost.identityOnDisk(real + "-missing"))
    }

    func testAStuckFileSystemReadTimesOutNamingTheLibraryInsteadOfWaiting() async throws {
        // Two stuck calls queue on the one file read queue, so two signals free it for the tests after this one.
        let release = DispatchSemaphore(value: 0)
        defer {
            release.signal()
            release.signal()
        }
        let host = TartManualMachineHost(
            shell: ProcessShell(), tartPath: "/usr/local/bin/tart", readTimeout: .milliseconds(200),
            libraryHasMachines: { _ in release.wait()
                return true
            },
            libraryIdentityOnDisk: { _ in release.wait()
                return "1:1"
            }
        )
        let started = ContinuousClock.now
        do {
            _ = try await host.machines(inLibrary: "/Volumes/Stuck/tart-home")
            XCTFail("a library on a stuck volume must time out")
        } catch let error as HostReadTimedOut {
            XCTAssertEqual(error.step, "Reading the Tart library /Volumes/Stuck/tart-home")
            XCTAssertTrue(error.localizedDescription.contains("permission prompt"), error.localizedDescription)
        }
        let identity = await host.libraryIdentity(of: "/Volumes/Stuck/tart-home")
        XCTAssertNil(identity, "an identity that cannot be read in time is unknown, not a wrong answer")
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
    }
}
