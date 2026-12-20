@testable import ControlDomain
import Foundation
import XCTest

/// The local-network check, against what the real `ssh -G` prints for a configuration.
final class LocalNetworkTests: XCTestCase {
    private var folder: URL?

    override func tearDown() async throws {
        if let folder {
            try? FileManager.default.removeItem(at: folder)
        }
        folder = nil
        try await super.tearDown()
    }

    /// An `ssh` that reads a configuration file of its own, so the real `ssh -G` resolves destinations from it.
    private func ssh(configuration: String) throws -> String {
        let folder = FileManager.default.temporaryDirectory.appending(path: "local-network-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        let config = folder.appending(path: "config")
        try configuration.write(to: config, atomically: true, encoding: .utf8)
        let wrapper = folder.appending(path: "ssh")
        try "#!/bin/sh\nexec /usr/bin/ssh -F '\(config.path)' \"$@\"\n".write(to: wrapper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
        return wrapper.path
    }

    func testADestinationIsLocalWhenSSHConnectsToThisMacOrTheLocalNetwork() async throws {
        let ssh = try ssh(configuration: """
        Host lab-mac
          HostName 192.168.1.5
        Host alias-out
          HostName 203.0.113.9
        Host via-jump
          HostName studio.local
          ProxyJump gw.example.com
        Host via-command
          HostName studio.local
          ProxyCommand nc %h %p
        Host overlay
          HostName 100.64.0.9
        """)
        let expectations: [(String, Bool)] = [
            ("lab-mac", true),
            ("admin@studio.local", true),
            ("localhost", true),
            ("127.0.0.1", true),
            ("alias-out", false),
            ("via-jump", false),
            ("via-command", false),
            ("overlay", false),
            ("8.8.8.8", false)
        ]
        for (destination, local) in expectations {
            let answer = await LocalNetwork.isLocalSSHDestination(destination, ssh: ssh)
            XCTAssertEqual(answer, local, destination)
        }
    }

    func testADestinationIsRefusedWhenSSHCannotBeAsked() async {
        let missing = await LocalNetwork.isLocalSSHDestination("lab-mac", ssh: "/nonexistent/ssh")
        XCTAssertFalse(missing)
    }
}
