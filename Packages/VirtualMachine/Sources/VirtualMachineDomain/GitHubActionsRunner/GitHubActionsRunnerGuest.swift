import Foundation
import GitHubDomain

enum GitHubActionsRunnerGuestError: LocalizedError {
    case unsupported(system: String, machine: String)

    var errorDescription: String? {
        switch self {
        case let .unsupported(system, machine):
            return "A guest reporting \(system.isEmpty ? "an unknown system" : system)"
            + " on \(machine.isEmpty ? "an unknown architecture" : machine) is not supported."
            + " Use a macOS or Linux guest on ARM64."
        }
    }
}

enum GitHubActionsRunnerGuest {
    case macOS
    case linux

    static let detectionCommand = "uname -s && uname -m"
    static let maximumDetectionOutputSize = 256

    var platform: GitHubRunnerPlatform {
        switch self {
        case .macOS:
            .macOSARM64
        case .linux:
            .linuxARM64
        }
    }

    var shell: String {
        switch self {
        case .macOS:
            "/bin/zsh"
        case .linux:
            "/bin/bash"
        }
    }

    init(unameOutput: String) throws {
        let fields = unameOutput.split(whereSeparator: \.isWhitespace).map(String.init)
        switch (fields.first, fields.dropFirst().first, fields.count) {
        case ("Darwin", "arm64", 2):
            self = .macOS
        case ("Linux", "aarch64", 2), ("Linux", "arm64", 2):
            self = .linux
        default:
            throw GitHubActionsRunnerGuestError.unsupported(
                system: fields.first ?? "",
                machine: fields.dropFirst().joined(separator: " ")
            )
        }
    }

    // GUI jobs on macOS need the runner inside the logged-in user's Terminal session.
    // On Linux a transient user service outlives the SSH session that starts it,
    // provided lingering keeps the user's service manager running after logout.
    func launchCommand(forScriptAt quotedPath: String) -> String {
        switch self {
        case .macOS:
            return "open -a Terminal \(quotedPath)"
        case .linux:
            return """
            { [ "$(loginctl show-user "$(id -un)" --property=Linger --value 2>/dev/null)" = yes ] \
            || { echo "Tartelet: lingering is not enabled for $(id -un), so the runner would stop \
            when SSH disconnects" >&2; false; }; } \
            && systemd-run --user --quiet --collect --service-type=exec \(quotedPath)
            """
        }
    }
}
