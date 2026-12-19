import ControlProtocol
import Foundation

extension ControlClient {
    /// `completion SHELL` prints a script. `completion candidates` is what that script asks for the current line.
    func completion(_ argv: [String]) -> ControlClientResult {
        if argv.count >= 2, argv[1] == "candidates" {
            return completionCandidates(argv)
        }
        do {
            let invocation = try ControlCommands.parse(argv)
            let shell = invocation.arguments[0]
            guard let script = ControlCompletion.script(for: shell) else {
                return failure(.usage, code: "usage", message: "Unknown shell: \(shell). Use zsh, bash or fish.")
            }
            let text = script.hasSuffix("\n") ? script : script + "\n"
            return ControlClientResult(exit: 0, stdout: text, stderr: "")
        } catch let error as ControlUsageError {
            return failure(.usage, code: "usage", message: error.message)
        } catch {
            return failure(.internalError, code: "internal", message: error.localizedDescription)
        }
    }

    private func completionCandidates(_ argv: [String]) -> ControlClientResult {
        guard argv.count >= 4, argv[3] == "--", let cword = Int(argv[2]), cword >= 0 else {
            return failure(
                .usage, code: "usage",
                message: "completion candidates needs CWORD -- and the words of the current line"
            )
        }
        let words = Array(argv.dropFirst(4))
        var names = ControlCompletion.Names()
        if ControlCompletion.needsNames(compWords: words, cword: cword) {
            names = completionNames()
        }
        let lines = ControlCompletion.candidates(compWords: words, cword: cword, names: names)
        let stdout = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        return ControlClientResult(exit: 0, stdout: stdout, stderr: "")
    }

    /// Manual VM, role and preset names from the app, and --host names from the hosts file. Missing sources stay empty.
    private func completionNames() -> ControlCompletion.Names {
        var names = ControlCompletion.Names()
        if let machines = result(of: ["vm", "list"])?["machines"] as? [[String: Any]] {
            names.machines = machines.compactMap { $0["name"] as? String }
        }
        if let roles = result(of: ["slots", "roles"])?["roles"] as? [[String: Any]] {
            names.roles = roles.compactMap { $0["name"] as? String }
        }
        if let presets = result(of: ["slots", "preset", "list"])?["presets"] as? [[String: Any]] {
            names.presets = presets.compactMap { $0["name"] as? String }
        }
        if let hosts = try? ControlHosts(contentsOf: hostsFile) {
            names.hosts = hosts.hosts.keys.sorted()
        }
        return names
    }

    private func result(of argv: [String]) -> [String: Any]? {
        let reply = run(argv)
        guard reply.exit == 0,
              let json = try? JSONSerialization.jsonObject(with: Data(reply.stdout.utf8)) as? [String: Any],
              json["ok"] as? Bool == true else {
            return nil
        }
        return json["result"] as? [String: Any]
    }
}
