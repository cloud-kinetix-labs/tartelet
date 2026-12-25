import Darwin
import Foundation
import VirtualMachineDomain

// Tools that run guests without Apple Virtualization, so no Virtualization process shows them and each needs its own
// entry. A tool built on Apple Virtualization needs none: its guest already shows as a Virtualization process, and at
// most needs a description reader, or it would be counted twice.
extension HostProbeParsing {
    enum Tool: String, CaseIterable {
        case parallels = "Parallels"
        case vmwareFusion = "VMware Fusion"
        case virtualBox = "VirtualBox"
        case krunkit
        case orbStack = "OrbStack"
        case dockerVMM = "Docker"

        /// The program that runs one guest, never the tool's service, helper or manager window.
        var programs: [String] {
            switch self {
            case .parallels:
                ["prl_vm_app"]
            case .vmwareFusion:
                ["vmware-vmx"]
            case .virtualBox:
                ["VirtualBoxVM", "VBoxHeadless"]
            case .krunkit:
                ["krunkit"]
            case .orbStack:
                ["OrbStack Helper"]
            case .dockerVMM:
                ["com.docker.krun"]
            }
        }

        /// What tells the program's guest apart from its other jobs.
        func runsGuest(_ arguments: Substring) -> Bool {
            switch self {
            case .virtualBox:
                // Without one of these `VirtualBoxVM` is the manager window. `VBoxHeadless` also takes `-s`, and a value
                // after `=`.
                arguments.split(separator: " ").contains { word in
                    word == "-s" || ["--startvm", "-startvm"].contains(word.prefix { $0 != "=" && $0 != ":" })
                }
            case .orbStack:
                arguments == " vmgr" || arguments.hasPrefix(" vmgr ")
            case .parallels, .vmwareFusion, .krunkit, .dockerVMM:
                true
            }
        }
    }

    struct ToolProcess: Equatable {
        var pid: Int32
        var tool: Tool
        /// Everything after the program. Parsed only, never logged or returned.
        var arguments: String
        var processLineage: [Int32] = []
    }

    /// A guest read from a tool's own files or arguments.
    struct ToolGuest: Equatable {
        var spec: GuestSpec
        var name: String?

        /// A name from a tool's file is held to the same rule as QEMU's before it is ever shown.
        init(spec: GuestSpec, name: String? = nil) {
            self.spec = spec
            self.name = name.flatMap(HostProbeParsing.plainName)
        }
    }

    /// What the system says a process runs.
    enum Executable: Equatable {
        case path(String)
        /// The process has exited since it was listed.
        case gone
        /// The system would not say, so the command line is judged alone.
        case unknown
    }

    static func executable(of pid: Int32) -> Executable {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        if proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 {
            return .path(String(cString: buffer))
        }
        return errno == ESRCH ? .gone : .unknown
    }

    /// The arguments after `program` when the process is that program. Naming it is not enough: a command that reads
    /// `logs/vmware-vmx` is not a guest. `ps` joins arguments unquoted and a path may hold spaces, so the real executable
    /// decides. It is the program when it carries the program's name, or when the command starts with a link to it.
    static func arguments(of command: Substring, program: String, executable: Executable) -> Substring? {
        switch executable {
        case .gone:
            return nil
        case .unknown:
            return arguments(of: command, program: program)
        case let .path(path):
            var start = command.startIndex
            while let found = command.range(of: program, options: .literal, range: start ..< command.endIndex) {
                let rest = command[found.upperBound...]
                if rest.isEmpty || rest.first == " ", found.lowerBound == command.startIndex || command[command.index(before: found.lowerBound)] == "/" {
                    if (path as NSString).lastPathComponent == program {
                        return rest
                    }
                    let started = String(command[..<found.upperBound])
                    if started.hasPrefix("/"), resolvedPath(started) == path {
                        return rest
                    }
                }
                start = found.upperBound
            }
            return nil
        }
    }

    /// The path with its links resolved, spelled as the system reports a process's executable.
    static func resolvedPath(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        return realpath(path, &buffer).map { String(cString: $0) }
    }

    /// Without the real executable: the program is whatever ends in its name with no option and no second path before it.
    static func arguments(of command: Substring, program: String) -> Substring? {
        if command == program || command.hasPrefix(program + " ") {
            return command.dropFirst(program.count)
        }
        guard command.hasPrefix("/") else {
            return nil
        }
        var start = command.startIndex
        // Literal: a search by character costs tens of milliseconds over a whole process list.
        while let found = command.range(of: "/" + program, options: .literal, range: start ..< command.endIndex) {
            let rest = command[found.upperBound...]
            let before = command[..<found.lowerBound]
            if rest.isEmpty || rest.first == " ", !before.contains(" -"), !before.contains(" /") {
                return rest
            }
            start = found.upperBound
        }
        return nil
    }

    /// The programs named anywhere in the list: a Mac runs few of these tools, so most lines need no search at all.
    static func programs(namedIn processList: String) -> Set<String> {
        let all = Tool.allCases.flatMap(\.programs) + ["vfkit"]
        // `strstr`, not a `String` search, which costs milliseconds per name over a whole process list.
        return Set(all.filter { program in processList.withCString { strstr($0, program) != nil } })
    }

    static func toolProcess(
        pid: Int32, command: Substring, among named: Set<String>, executable: (Int32) -> Executable
    ) -> ToolProcess? {
        for tool in Tool.allCases {
            for program in tool.programs where named.contains(program) && command.range(of: program, options: .literal) != nil {
                if let rest = arguments(of: command, program: program, executable: executable(pid)), tool.runsGuest(rest) {
                    return ToolProcess(pid: pid, tool: tool, arguments: String(rest))
                }
            }
        }
        return nil
    }
}
