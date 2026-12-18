@testable import VirtualMachineDomain
import VirtualMachineTestSupport
import XCTest

enum ManualLibrary {
    static let selected = "/Users/runner/.tart"
    static let qa = "/Volumes/QA/tart-home"
}

@MainActor
extension XCTestCase {
    func makeMachines(
        host: FakeManualHost,
        store: FakeManualStore? = nil,
        admission: FakeManualAdmission? = nil,
        reserved: Set<String> = []
    ) -> ManualMachines {
        ManualMachines(
            host: host, store: store ?? FakeManualStore(), admission: admission ?? FakeManualAdmission(),
            selectedLibrary: { ManualLibrary.selected }, reservedNames: { reserved },
            shutdownTimeout: .milliseconds(20), startTimeout: .milliseconds(20), pollInterval: .milliseconds(1)
        )
    }

    func assertThrows(_ expression: @autoclosure () async throws -> some Any, _ message: String = "", line: UInt = #line) async {
        do {
            _ = try await expression()
            XCTFail("Expected an error \(message)", line: line)
        } catch {}
    }
}

extension ManualMachines {
    func addCopyForTesting(_ name: String) async throws {
        try await adopt(ManualMachineReference(id: ManualMachineID(library: selectedLibrary(), name: name), ownership: .persistentCopy))
    }
}
