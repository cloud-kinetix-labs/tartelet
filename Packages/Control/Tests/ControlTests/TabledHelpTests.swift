@testable import ControlClient
import ControlProtocol
import Foundation
import XCTest

/// Help on a command that prints a table is still help, on a terminal and with `--text`.
final class TabledHelpTests: XCTestCase {
    private let tabled = ControlCommands.all.map(\.words).filter { ControlText.supports($0) }

    private func client() -> ControlClient {
        let socket = FileManager.default.temporaryDirectory.appending(path: "tabled-help-\(UUID().uuidString).sock").path
        return ControlClient(environment: [ControlSocket.environmentKey: socket])
    }

    func testHelpFlagOnATabledCommandPrintsHelpOnATerminal() throws {
        XCTAssertGreaterThanOrEqual(tabled.count, 5)
        for words in tabled {
            for flag in ["--help", "-h"] {
                let plain = client().run(words + [flag])
                for options in [[], ["--text"]] {
                    let argv = words + [flag] + options
                    let result = client().run(argv, terminal: true)
                    XCTAssertEqual(result.exit, 0, argv.joined(separator: " "))
                    XCTAssertEqual(result.stdout, plain.stdout, "\(argv.joined(separator: " ")) must print help, not a table")
                    let json = try JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [String: Any]
                    XCTAssertEqual(json?["ok"] as? Bool, true, argv.joined(separator: " "))
                }
            }
        }
    }

    func testHelpTopicBeforeATabledCommandIsHelpOnATerminal() throws {
        for words in tabled {
            let argv = ["help"] + words
            XCTAssertEqual(client().run(argv, terminal: true).stdout, client().run(argv).stdout, argv.joined(separator: " "))
        }
    }
}
