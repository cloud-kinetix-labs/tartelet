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

    /// A report is collected when its repository is opted in, or its template is, or the stored job ran on an opted-in template.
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
        if let template, temps.contains(template) {
            return true
        }
        if let runner = job?.runnerName {
            for name in temps where runner == name || runner.hasPrefix(name + "-") || runner.hasPrefix(name + " ") {
                return true
            }
        }
        return false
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

    public static func directory(tartHome: URL) -> URL {
        tartHome.appending(path: "cache").appending(path: folderName)
    }

    static func reports(in directory: URL) -> [(url: URL, data: Data)] {
        let manager = FileManager.default
        guard let items = try? manager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var found: [(URL, Data)] = []
        for url in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).prefix(maximumFiles) {
            let name = url.lastPathComponent
            guard isSafeName(name) else {
                continue
            }
            let resolved = url.resolvingSymlinksInPath().standardizedFileURL
            let root = directory.resolvingSymlinksInPath().standardizedFileURL
            guard resolved.path.hasPrefix(root.path + "/") || resolved.path == root.path else {
                continue
            }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize, size > 0, size <= HookReportParser.maximumBytes,
                  let data = try? Data(contentsOf: url) else {
                continue
            }
            found.append((url, data))
        }
        return found
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    static func isSafeName(_ name: String) -> Bool {
        guard name.hasSuffix(".json"), !name.contains("/"), !name.contains("..") else {
            return false
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}
