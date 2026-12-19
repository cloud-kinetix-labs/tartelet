import Foundation
import HistoryDomain
import SettingsDomain

/// Which repositories and runner templates may submit hook reports. Empty lists collect nothing.
enum HookOptIn {
    static func tokens(in raw: String) -> [String] {
        var seen: Set<String> = []
        var values: [String] = []
        for token in raw.split(separator: ",", omittingEmptySubsequences: false) {
            let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, seen.insert(value).inserted else {
                continue
            }
            values.append(value)
        }
        return values
    }

    static func storedRepositories(_ raw: String) -> String {
        tokens(in: raw).compactMap(HookReportParser.repository).joined(separator: ",")
    }

    static func storedTemplates(_ raw: String) -> String {
        tokens(in: raw).joined(separator: ",")
    }

    static func repositories(in store: some SettingsStore) -> Set<String> {
        Set(tokens(in: store.analyticsHookRepositories).compactMap(HookReportParser.repository))
    }

    static func templates(in store: some SettingsStore) -> Set<String> {
        Set(tokens(in: store.analyticsHookTemplates))
    }

    static func isEnabled(store: some SettingsStore) -> Bool {
        !repositories(in: store).isEmpty || !templates(in: store).isEmpty
    }

    /// A report is collected when its repository is opted in, or the stored job ran on an opted-in template.
    /// A claimed template is used only when no stored job has that ID, so a report cannot name a template the job did not run on.
    static func accepts(
        repository: String,
        template: String?,
        job: JobRecord?,
        store: some SettingsStore
    ) -> Bool {
        let repos = repositories(in: store)
        let temps = templates(in: store)
        if repos.isEmpty && temps.isEmpty {
            return false
        }
        if repos.contains(repository) {
            return true
        }
        if let job {
            return runnerMatches(job.runnerName, templates: temps)
        }
        if let template, temps.contains(template) {
            return true
        }
        return false
    }

    static func runnerMatches(_ runner: String?, templates: Set<String>) -> Bool {
        guard let runner else {
            return false
        }
        return templates.contains { name in
            runner == name || runner.hasPrefix(name + "-") || runner.hasPrefix(name + " ")
        }
    }

    static func templateEnabled(_ name: String?, store: some SettingsStore) -> Bool {
        guard let name, !name.isEmpty else {
            return false
        }
        return templates(in: store).contains(name)
    }
}

/// Reads JSON reports dropped on the cache share. Never executes a file and never writes outside the analytics store.
public enum HookInbox {
    public static let folderName = "tartelet-hooks"
    static let maximumFiles = 200
    static let maximumEntries = 5_000

    public static func directory(tartHome: URL) -> URL {
        tartHome.appending(path: "cache").appending(path: folderName)
    }

    /// Hands each report in the inbox to `receive`, then deletes the file. The share belongs to a guest that runs
    /// untrusted code, so the folder is opened without following a link, and every file is opened, measured and
    /// deleted relative to that handle: a link swapped in afterwards cannot point a read or a delete at the host.
    /// Links, oversized files and unsafe names are deleted unread. Empty files stay, because a guest may still be
    /// writing them, and folders stay. Neither counts toward the `maximumFiles` read in one pass.
    static func drain(_ directory: URL, receive: (Data) -> Void) {
        let folder = open(directory.path(percentEncoded: false), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard folder >= 0 else {
            return
        }
        defer { close(folder) }
        var read = 0
        for name in entries(of: folder) where !name.hasPrefix(".") {
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT != S_IFDIR else {
                continue
            }
            guard info.st_mode & S_IFMT == S_IFREG, isSafeName(name), info.st_size <= HookReportParser.maximumBytes else {
                unlinkat(folder, name, 0)
                continue
            }
            guard info.st_size > 0, read < maximumFiles else {
                continue
            }
            read += 1
            if let data = contents(of: name, in: folder) {
                receive(data)
            }
            unlinkat(folder, name, 0)
        }
    }

    private static func entries(of folder: Int32) -> [String] {
        guard let stream = fdopendir(dup(folder)) else {
            return []
        }
        defer { closedir(stream) }
        var names: [String] = []
        while names.count < maximumEntries, let entry = readdir(stream) {
            names.append(withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            })
        }
        return names.sorted()
    }

    private static func contents(of name: String, in folder: Int32) -> Data? {
        let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else {
            return nil
        }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let data = try? handle.read(upToCount: HookReportParser.maximumBytes + 1),
              data.count <= HookReportParser.maximumBytes else {
            return nil
        }
        return data
    }

    static func isSafeName(_ name: String) -> Bool {
        guard name.hasSuffix(".json"), !name.contains("/"), !name.contains("..") else {
            return false
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}
