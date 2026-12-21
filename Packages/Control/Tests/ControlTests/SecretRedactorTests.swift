@testable import ControlDomain
import Foundation
import XCTest

final class SecretRedactorTests: XCTestCase {
    func testAKeyIsRedactedWithAndWithoutTheNewlineItWasStoredWith() {
        let gitHub = MemoryGitHubCredentials()
        gitHub.privateKey = Data("-----BEGIN KEY abc-----\nbody\n-----END KEY abc-----\n".utf8)
        let redactor = SecretRedactor(ssh: [:], gitHub: gitHub)

        XCTAssertEqual(redactor.redact("key: -----BEGIN KEY abc-----\nbody\n-----END KEY abc-----\n!"), "key: [redacted]!")
        XCTAssertEqual(redactor.redact("key: -----BEGIN KEY abc-----\nbody\n-----END KEY abc----- (trimmed)"), "key: [redacted] (trimmed)")
    }

    func testNothingIsRedactedWithoutAKey() {
        let redactor = SecretRedactor(ssh: [:], gitHub: MemoryGitHubCredentials())

        XCTAssertEqual(redactor.redact("nothing to hide\n"), "nothing to hide\n")
    }
}
