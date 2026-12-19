import Foundation

/// Completion scripts and candidates, generated from `ControlCommands.all`.
public enum ControlCompletion {
    public static let shells = ["bash", "fish", "zsh"]

    /// Names the running app (or the hosts file) can supply. Empty when that source is not available.
    public struct Names: Equatable, Sendable {
        public var machines: [String]
        public var roles: [String]
        public var presets: [String]
        public var hosts: [String]

        public init(machines: [String] = [], roles: [String] = [], presets: [String] = [], hosts: [String] = []) {
            self.machines = machines
            self.roles = roles
            self.presets = presets
            self.hosts = hosts
        }
    }

    public static func script(for shell: String) -> String? {
        switch shell {
        case "bash":
            return bashScript
        case "zsh":
            return zshScript
        case "fish":
            return fishScript
        default:
            return nil
        }
    }

    /// Candidates for `compWords[cword]`. `compWords` is the shell's words, including the binary as word 0.
    public static func candidates(compWords: [String], cword: Int, names: Names) -> [String] {
        guard cword >= 1 else {
            return []
        }
        let current = cword < compWords.count ? compWords[cword] : ""
        let preceding = Array(compWords.dropFirst().prefix(max(0, cword - 1)))
        if preceding.contains("--") {
            return []
        }
        var offered: [String] = []
        if preceding.isEmpty {
            offered += topLevelWords
        } else if preceding.first == "help" {
            offered += nextCommandWords(after: Array(preceding.dropFirst()))
            if preceding.count == 1 {
                offered += topLevelWords
            }
        } else {
            offered += nextCommandWords(after: preceding)
            if let command = matchedCommand(preceding) {
                offered += commandOffers(command, preceding: preceding, names: names)
            }
        }
        if let previous = preceding.last, previous.hasPrefix("--") {
            offered += flagValues(previous, names: names)
        }
        return uniqued(offered.filter { current.isEmpty || $0.hasPrefix(current) }).sorted()
    }

    /// True when the word being completed is a name that only the app (or the hosts file) knows.
    public static func needsNames(compWords: [String], cword: Int) -> Bool {
        guard cword >= 1 else {
            return false
        }
        let preceding = Array(compWords.dropFirst().prefix(max(0, cword - 1)))
        if preceding.contains("--") {
            return false
        }
        if let previous = preceding.last, ["--vm", "--host"].contains(previous) {
            return true
        }
        guard let command = matchedCommand(preceding) else {
            return false
        }
        let rest = Array(preceding.dropFirst(command.words.count))
        let positionals = rest.filter { !$0.hasPrefix("--") && !isFlagValue(preceding: preceding, word: $0) }
        return positionals.count < command.arguments.count
    }

    static var topLevelWords: [String] {
        uniqued(ControlCommands.all.compactMap(\.words.first)).sorted()
    }

    static var allWords: [String] {
        uniqued(ControlCommands.all.flatMap(\.words)).sorted()
    }

    static var allFlags: [String] {
        uniqued(ControlCommands.all.flatMap { $0.flags.map(\.name) }).sorted()
    }

    static var tableComment: String {
        """
        # commands: \(topLevelWords.joined(separator: " "))
        # words: \(allWords.joined(separator: " "))
        # flags: \(allFlags.joined(separator: " "))
        # shells: \(shells.joined(separator: " "))
        """
    }
}

private extension ControlCompletion {
    static func nextCommandWords(after preceding: [String]) -> [String] {
        uniqued(ControlCommands.all.compactMap { command -> String? in
            guard command.words.count > preceding.count, Array(command.words.prefix(preceding.count)) == preceding else {
                return nil
            }
            return command.words[preceding.count]
        }).sorted()
    }

    static func matchedCommand(_ preceding: [String]) -> ControlCommand? {
        guard let (command, _) = ControlCommands.match(preceding), preceding.starts(with: command.words) else {
            return nil
        }
        return command
    }

    static func commandOffers(_ command: ControlCommand, preceding: [String], names: Names) -> [String] {
        var offered: [String] = []
        let rest = Array(preceding.dropFirst(command.words.count))
        if let previous = rest.last, previous.hasPrefix("--") {
            return []
        }
        let used = Set(rest.filter { $0.hasPrefix("--") })
        let positionals = positionalValues(command, rest: rest)
        if positionals.count < command.arguments.count {
            offered += argumentNames(command.arguments[positionals.count], command: command, names: names)
        } else {
            offered += command.flags.compactMap { flag in
                flag.repeatable || !used.contains(flag.name) ? flag.name : nil
            }
        }
        return offered
    }

    static func positionalValues(_ command: ControlCommand, rest: [String]) -> [String] {
        var values: [String] = []
        var remaining = rest[...]
        while values.count < command.arguments.count, let value = remaining.first, !value.hasPrefix("--") {
            values.append(value)
            remaining = remaining.dropFirst()
        }
        return values
    }

    static func isFlagValue(preceding: [String], word: String) -> Bool {
        guard let index = preceding.lastIndex(of: word), index > 0 else {
            return false
        }
        return preceding[index - 1].hasPrefix("--")
    }

    static func argumentNames(_ argument: String, command: ControlCommand, names: Names) -> [String] {
        switch argument {
        case "SHELL":
            return shells
        case "PRESET":
            return names.presets
        case "FROM", "TO":
            return ["off", "pool"] + names.roles
        case "NAME":
            switch command.words {
            case ["slots", "role", "remove"]:
                return names.roles
            case ["slots", "preset", "save"], ["slots", "preset", "remove"]:
                return names.presets
            default:
                return names.machines
            }
        default:
            return []
        }
    }

    static func flagValues(_ flag: String, names: Names) -> [String] {
        switch flag {
        case "--vm":
            return names.roles
        case "--host":
            return names.hosts
        default:
            return []
        }
    }

    static func uniqued(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { seen.insert($0).inserted }
    }

    static var bashScript: String {
        """
        # bash completion for tartelet, generated from the command table.
        \(tableComment)
        _tartelet() {
          local cur cmd reply candidate
          COMPREPLY=()
          cur="${COMP_WORDS[COMP_CWORD]}"
          cmd="${COMP_WORDS[0]}"
          reply=$("$cmd" completion candidates "$COMP_CWORD" -- "${COMP_WORDS[@]}" 2>/dev/null) || true
          while IFS= read -r candidate; do
            [ -n "$candidate" ] || continue
            case "$candidate" in
              "$cur"*) COMPREPLY[${#COMPREPLY[@]}]="$candidate" ;;
            esac
          done <<< "$reply"
        }
        complete -F _tartelet tartelet

        """
    }

    static var zshScript: String {
        """
        #compdef tartelet
        # zsh completion for tartelet, generated from the command table.
        \(tableComment)
        _tartelet() {
          local -a candidates
          candidates=("${(@f)$($words[1] completion candidates $((CURRENT - 1)) -- $words 2>/dev/null)}")
          candidates=(${candidates:#})
          compadd -a candidates
        }
        if whence -w compdef >/dev/null 2>&1; then
          compdef _tartelet tartelet
        fi

        """
    }

    static var fishScript: String {
        let top = topLevelWords.joined(separator: " ")
        var lines = [
            "# fish completion for tartelet, generated from the command table.",
            tableComment,
            "complete -c tartelet -f",
            "complete -c tartelet -n '__fish_use_subcommand' -a '\(top)'"
        ]
        for command in ControlCommands.all {
            if command.words.count > 1 {
                let parent = command.words.dropLast().joined(separator: " ")
                let seen = command.words.dropLast().map { "__fish_seen_subcommand_from \($0)" }.joined(separator: "; and ")
                let next = command.words.last ?? ""
                lines.append("complete -c tartelet -n '\(seen)' -a '\(next)'  # \(parent) \(next)")
            }
            let seen = command.words.map { "__fish_seen_subcommand_from \($0)" }.joined(separator: "; and ")
            for flag in command.flags {
                let long = String(flag.name.dropFirst(2))
                let summary = flag.summary.replacingOccurrences(of: "'", with: "")
                lines.append("complete -c tartelet -n '\(seen)' -l \(long) -d '\(summary)'  # \(flag.name)")
            }
        }
        lines.append("complete -c tartelet -n '__fish_seen_subcommand_from completion' -a '\(shells.joined(separator: " "))'")
        lines.append("function __tartelet_candidates")
        lines.append("  set -l words (commandline -opc)")
        lines.append("  set -l current (commandline -ct)")
        lines.append("  command $words[1] completion candidates (count $words) -- $words $current 2>/dev/null")
        lines.append("end")
        lines.append("complete -c tartelet -a '(__tartelet_candidates)'")
        return lines.joined(separator: "\n") + "\n"
    }
}
