import Foundation
import ShellDomain

public struct Tart {
    private let homeProvider: TartHomeProvider
    private let shell: Shell
    private var environment: [String: String]? {
        guard let homeFolderURL = homeProvider.homeFolderURL else {
            return nil
        }
        return ["TART_HOME": homeFolderURL.path(percentEncoded: false)]
    }

    public init(homeProvider: TartHomeProvider, shell: Shell) {
        self.homeProvider = homeProvider
        self.shell = shell
    }

    public func clone(sourceName: String, newName: String) async throws {
        try await executeCommand(withArguments: ["clone", sourceName, newName])
    }

    public func run(name: String) async throws {
        let homeFolderURL = homeProvider.homeFolderURL ??
            FileManager.default.homeDirectoryForCurrentUser.appending(component: ".tart")
        let cacheFolder = homeFolderURL.appendingPathComponent("cache")
        if !FileManager.default.fileExists(atPath: cacheFolder.path) {
            try FileManager.default.createDirectory(atPath: cacheFolder.path, withIntermediateDirectories: true)
        }
        let runHelp = try? await executeCommand(withArguments: ["run", "--help"])
        try await executeCommand(withArguments: Self.runArguments(
            name: name,
            cacheFolder: cacheFolder,
            runHelp: runHelp,
            extraOptions: ProcessInfo.processInfo.environment["TARTELET_RUN_OPTIONS"]
        ))
    }

    /// A runner guest runs workflow code it does not trust, so it never shares the host's clipboard.
    /// Tart shares it by default; a Tart too old to offer `--no-clipboard` gets no option it would reject.
    static func runArguments(name: String, cacheFolder: URL, runHelp: String?, extraOptions: String?) -> [String] {
        var arguments = ["run", "--dir=cache:\(cacheFolder.path())"]
        if runHelp?.contains("--no-clipboard") == true {
            arguments.append("--no-clipboard")
        }
        if let extraOptions {
            arguments.append(extraOptions)
        }
        arguments.append(name)
        return arguments
    }

    public func delete(name: String) async throws {
        try await executeCommand(withArguments: ["delete", name])
    }

    public func list() async throws -> [String] {
        let result = try await executeCommand(withArguments: ["list", "-q", "--source", "local"])
        return result.split(separator: "\n").map(String.init)
    }

    public func getIPAddress(ofVirtualMachineNamed name: String) async throws -> String {
        let result = try await executeCommand(withArguments: ["ip", name])
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension Tart {
    @discardableResult
    private func executeCommand(withArguments arguments: [String]) async throws -> String {
        let locator = TartLocator(shell: shell)
        let filePath = try locator.locate()
        if let environment {
            return try await shell.runExecutable(
                atPath: filePath,
                withArguments: arguments,
                environment: environment
            )
        } else {
            return try await shell.runExecutable(
                atPath: filePath,
                withArguments: arguments
            )
        }
    }
}
