import Citadel
import Foundation
import LoggingDomain
import SSHDomain

extension Citadel.SSHClient.CommandFailed: SSHCommandFailure {}

private enum CitadelSSHConnectionError: LocalizedError {
    case outputTooLarge(maximumOutputSize: Int)

    var errorDescription: String? {
        switch self {
        case let .outputTooLarge(maximumOutputSize):
            return "The command produced more than \(maximumOutputSize) bytes of output"
        }
    }
}

struct CitadelSSHConnection: SSHConnection {
    let client: Citadel.SSHClient
    let logger: Logger

    func executeCommand(_ command: String) async throws {
        let outputs = try await client.executeCommandStream(command, inShell: false)
        for try await output in outputs {
            switch output {
            case let .stdout(buffer):
                let string = String(buffer: buffer)
                logger.info(string)
            case let .stderr(buffer):
                let string = String(buffer: buffer)
                logger.error(string)
            }
        }
    }

    func executeCommandReturningOutput(_ command: String, maximumOutputSize: Int) async throws -> String {
        var stdout = ""
        let outputs = try await client.executeCommandStream(command, inShell: false)
        for try await output in outputs {
            switch output {
            case let .stdout(buffer):
                guard stdout.utf8.count + buffer.readableBytes <= maximumOutputSize else {
                    throw CitadelSSHConnectionError.outputTooLarge(maximumOutputSize: maximumOutputSize)
                }
                stdout += String(buffer: buffer)
            case let .stderr(buffer):
                logger.error(String(buffer: buffer))
            }
        }
        return stdout
    }

    func close() async throws {
        try await client.close()
    }
}
