import Foundation
import SSHDomain
import XCTest

// Stands in for a guest: commands run in a local login shell with a temporary home
// (its path contains spaces) and stubbed system tools that record what they were asked to do.
final class GuestFixture {
    enum System {
        case macOS
        case linux

        var shellPath: String {
            switch self {
            case .macOS:
                "/bin/zsh"
            case .linux:
                "/bin/bash"
            }
        }
    }

    enum RunnerInstall {
        case preinstalled
        case archiveOnly
        case download
        case partial
    }

    let system: System
    let rootURL: URL
    let homeURL: URL
    let recordsURL: URL
    var unameSystem: String
    var unameMachine: String
    var environment: [String: String] = [:]

    private let binURL: URL
    private let archiveURL: URL

    init(system: System, unameSystem: String? = nil, unameMachine: String = "arm64") throws {
        self.system = system
        self.unameSystem = unameSystem ?? (system == .macOS ? "Darwin" : "Linux")
        self.unameMachine = unameMachine
        rootURL = FileManager.default.temporaryDirectory
            .appending(component: "tartelet-guest-\(UUID().uuidString)")
        homeURL = rootURL.appending(component: "guest home")
        recordsURL = rootURL.appending(component: "records")
        binURL = rootURL.appending(component: "bin")
        archiveURL = rootURL.appending(component: "fixture-runner.tar.gz")
        for url in [homeURL, recordsURL, binURL] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try writeStubs()
        try verifyStubsShadowHostTools()
    }

    deinit {
        try? FileManager.default.removeItem(at: rootURL)
    }

    func installRunner(_ install: RunnerInstall) throws {
        let runnerURL = homeURL.appending(component: "actions-runner")
        switch install {
        case .preinstalled:
            try writeRunnerScripts(to: runnerURL)
        case .archiveOnly:
            try makeArchive(at: homeURL.appending(component: "actions-runner.tar.gz"))
        case .download:
            try makeArchive(at: archiveURL)
            environment["FIXTURE_ARCHIVE"] = archiveURL.path(percentEncoded: false)
        case .partial:
            try FileManager.default.createDirectory(at: runnerURL, withIntermediateDirectories: true)
            try writeExecutable(at: runnerURL.appending(component: "config.sh"), contents: "#!/bin/sh\nexit 0\n")
        }
    }

    func writeHook(named name: String) throws {
        let hooksURL = homeURL.appending(component: ".tartelet")
        try FileManager.default.createDirectory(at: hooksURL, withIntermediateDirectories: true)
        try writeExecutable(at: hooksURL.appending(component: name), contents: "#!/bin/sh\nexit 0\n")
    }

    func mountSharedFolders(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let path = url.path(percentEncoded: false)
        environment["FIXTURE_VIRTIOFS"] = [environment["FIXTURE_VIRTIOFS"], path].compactMap { $0 }.joined(separator: ":")
    }

    func record(_ name: String) -> String? {
        try? String(contentsOf: recordsURL.appending(component: name), encoding: .utf8)
    }

    func run(_ command: String) throws -> (stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(filePath: system.shellPath)
        process.arguments = ["-c", command]
        process.environment = [
            "HOME": homeURL.path(percentEncoded: false),
            "PATH": binURL.path(percentEncoded: false) + ":/usr/bin:/bin:/usr/sbin:/sbin",
            "FIXTURE_RECORDS": recordsURL.path(percentEncoded: false),
            "FIXTURE_UNAME_S": unameSystem,
            "FIXTURE_UNAME_M": unameMachine,
            "FIXTURE_GUEST": system == .macOS ? "macos" : "linux",
            // A nix-darwin /etc/zshenv resets PATH in every zsh, which would let the scripts
            // reach the host's real open, curl and sudo.
            "__ETC_ZSHENV_SOURCED": "1",
            "ZDOTDIR": rootURL.path(percentEncoded: false)
        ].merging(environment) { $1 }
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        let stdout = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(bytes: stdout, encoding: .utf8) ?? "", String(bytes: stderr, encoding: .utf8) ?? "")
    }
}

final class GuestFixtureSSHConnection: SSHConnection {
    private(set) var commands: [String] = []
    private(set) var stderr = ""
    var stdoutOverride: String?
    private let fixture: GuestFixture

    init(fixture: GuestFixture) {
        self.fixture = fixture
    }

    func executeCommand(_ command: String) async throws {
        commands.append(command)
        stderr += try fixture.run(command).stderr
    }

    func executeCommandReturningOutput(_ command: String, maximumOutputSize: Int) async throws -> String {
        commands.append(command)
        let output = try fixture.run(command)
        stderr += output.stderr
        let stdout = command.hasPrefix("uname") ? output.stdout : stdoutOverride ?? output.stdout
        XCTAssertLessThanOrEqual(stdout.utf8.count, maximumOutputSize)
        return stdout
    }

    func close() async throws {}
}

private struct GuestFixtureUnsafeError: LocalizedError {
    let resolution: String

    var errorDescription: String? {
        "Refusing to run: the host's own tools would be used instead of the stubs:\n\(resolution)"
    }
}

private extension GuestFixture {
    static let stubbedTools = ["uname", "curl", "sleep", "sudo", "open", "loginctl", "systemd-run", "df", "mount"]

    // The scripts under test end with `sudo -n shutdown -h now`. Never run them unless every
    // tool they call resolves to a stub, both in `shell -c` and in a script with the guest's shebang.
    func verifyStubsShadowHostTools() throws {
        let probe = "for tool in \(Self.stubbedTools.joined(separator: " ")); do command -v \"$tool\"; done"
        let probeScriptURL = rootURL.appending(component: "probe.sh")
        try writeExecutable(at: probeScriptURL, contents: "#!\(system.shellPath)\n\(probe)\n")
        let quotedProbePath = "'" + probeScriptURL.path(percentEncoded: false) + "'"
        for command in [probe, quotedProbePath] {
            let resolution = try run(command).stdout
            let expected = Self.stubbedTools.map { binURL.appending(component: $0).path(percentEncoded: false) }
            guard resolution.lines == expected else {
                throw GuestFixtureUnsafeError(resolution: resolution)
            }
        }
    }

    func writeStubs() throws {
        try writeStub("uname", """
        case "$1" in
          -s) printf '%s\\n' "$FIXTURE_UNAME_S" ;;
          -m) printf '%s\\n' "$FIXTURE_UNAME_M" ;;
          *) exit 1 ;;
        esac
        """)
        try writeStub("curl", """
        output=""
        while [ $# -gt 0 ]; do
          case "$1" in
            --head) exit "${FIXTURE_CURL_HEAD_STATUS:-0}" ;;
            --output) output="$2"; shift ;;
          esac
          shift
        done
        echo download >> "$FIXTURE_RECORDS/curl"
        [ -n "${FIXTURE_ARCHIVE:-}" ] || exit 22
        cp "$FIXTURE_ARCHIVE" "$output"
        """)
        try writeStub("sleep", "echo \"$*\" >> \"$FIXTURE_RECORDS/sleep\"")
        try writeStub("sudo", "echo \"$*\" >> \"$FIXTURE_RECORDS/sudo\"")
        try writeStub("open", """
        [ "$1" = "-a" ] && [ "$2" = "Terminal" ] && [ $# -eq 3 ] || exit 64
        echo "$3" >> "$FIXTURE_RECORDS/open"
        \(launchStub(script: "$3"))
        """)
        try writeStub("loginctl", "printf '%s\\n' \"${FIXTURE_LINGER:-yes}\"")
        try writeStub("systemd-run", """
        printf '%s\\n' "$@" > "$FIXTURE_RECORDS/systemd-run"
        for last; do :; done
        \(launchStub(script: "$last"))
        """)
        try writeMountStubs()
    }

    func writeMountStubs() throws {
        // What `df -P` and `mount` print for a shared folder differs by guest: a Linux guest names the
        // file system `com.apple.virtio-fs.automount`, a macOS guest shows `/dev/disk0` and the type `AppleVirtIOFS`.
        try writeStub("df", """
        [ "$1" = "-P" ] || exit 64
        if [ "$FIXTURE_GUEST" = macos ]; then
          filesystem=/dev/disk3s5
          mount_point=/System/Volumes/Data
        else
          filesystem=/dev/vda1
          mount_point=/
        fi
        IFS=:
        for mount in $FIXTURE_VIRTIOFS; do
          case "$2" in
            "$mount" | "$mount"/*)
              mount_point=$mount
              if [ "$FIXTURE_GUEST" = macos ]; then filesystem=/dev/disk0; else filesystem=com.apple.virtio-fs.automount; fi
              ;;
          esac
        done
        printf '%s\\n' "Filesystem 512-blocks Used Available Capacity Mounted on"
        printf '%s\\n' "$filesystem 100 1 99 1% $mount_point"
        """)
        try writeStub("mount", """
        if [ "$FIXTURE_GUEST" = macos ]; then
          printf '%s\\n' "/dev/disk3s1s1 on / (apfs, sealed, local, read-only, journaled)"
          printf '%s\\n' "/dev/disk3s5 on /System/Volumes/Data (apfs, local, journaled, nobrowse, protect, root data)"
        else
          printf '%s\\n' "/dev/vda1 on / type ext4 (rw,relatime)"
        fi
        IFS=:
        for mount in $FIXTURE_VIRTIOFS; do
          if [ "$FIXTURE_GUEST" = macos ]; then
            printf '%s\\n' "/dev/disk0 on $mount (AppleVirtIOFS, local, nodev, nosuid, automounted)"
          else
            printf '%s\\n' "com.apple.virtio-fs.automount on $mount type virtiofs (rw,relatime)"
          fi
        done
        """)
    }

    func launchStub(script: String) -> String {
        """
        script="\(script)"
        printf '%s\\n' "$script" > "$FIXTURE_RECORDS/script-path"
        ls -ld "${script%/*}" | cut -c1-10 > "$FIXTURE_RECORDS/directory-mode"
        ls -l "$script" | cut -c1-10 > "$FIXTURE_RECORDS/script-mode"
        if [ -n "$FIXTURE_LAUNCH_STATUS" ]; then exit "$FIXTURE_LAUNCH_STATUS"; fi
        "$script" > "$FIXTURE_RECORDS/script-output" 2>&1
        echo "$?" > "$FIXTURE_RECORDS/script-status"
        """
    }

    func writeStub(_ name: String, _ body: String) throws {
        try writeExecutable(at: binURL.appending(component: name), contents: "#!/bin/sh\n\(body)\n")
    }

    func writeRunnerScripts(to directoryURL: URL) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try writeExecutable(at: directoryURL.appending(component: "config.sh"), contents: """
        #!/bin/sh
        printf '%s\\n' "$@" > "$FIXTURE_RECORDS/config-args"
        exit "${FIXTURE_CONFIG_STATUS:-0}"

        """)
        try writeExecutable(at: directoryURL.appending(component: "run.sh"), contents: """
        #!/bin/sh
        pwd > "$FIXTURE_RECORDS/run-directory"
        cat .env > "$FIXTURE_RECORDS/run-env" 2>/dev/null
        exit "${FIXTURE_RUN_STATUS:-0}"

        """)
    }

    func makeArchive(at url: URL) throws {
        let stagingURL = rootURL.appending(component: "archive-staging")
        try writeRunnerScripts(to: stagingURL)
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/tar")
        process.arguments = ["-czf", url.path(percentEncoded: false), "-C", stagingURL.path(percentEncoded: false), "."]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        try FileManager.default.removeItem(at: stagingURL)
    }

    func writeExecutable(at url: URL, contents: String) throws {
        try contents.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path(percentEncoded: false))
    }
}
