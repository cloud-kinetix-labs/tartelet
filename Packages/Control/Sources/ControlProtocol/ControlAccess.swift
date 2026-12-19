import Darwin
import Foundation

/// Local users named by `control.readOnlyUsers`, and the uid each name maps to.
public enum ControlAccess {
    public static let settingKey = "control.readOnlyUsers"

    /// The saved grant list. `suiteName` nil reads the process defaults the app stores settings in.
    public static func savedNames(suiteName: String? = nil) -> String {
        let defaults = suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        return defaults.string(forKey: settingKey) ?? ""
    }

    /// Comma-separated local user names, trimmed, empty tokens dropped, first spelling kept.
    public static func names(in raw: String) -> [String] {
        var seen: Set<String> = []
        var names: [String] = []
        for token in raw.split(separator: ",", omittingEmptySubsequences: false) {
            let name = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(name).inserted else {
                continue
            }
            names.append(name)
        }
        return names
    }

    public static func stored(_ raw: String) -> String {
        names(in: raw).joined(separator: ",")
    }

    public static func username(for uid: uid_t) -> String? {
        passwdValue(uid: uid, name: nil)?.name
    }

    public static func uid(for name: String) -> uid_t? {
        passwdValue(uid: nil, name: name)?.uid
    }

    public static func isGranted(_ uid: uid_t, names raw: String) -> Bool {
        guard let name = username(for: uid) else {
            return false
        }
        return names(in: raw).contains(name)
    }

    public static func unknownName(in raw: String) -> String? {
        names(in: raw).first { uid(for: $0) == nil }
    }

    /// Copies the passwd fields out while the lookup buffer is still alive.
    private static func passwdValue(uid: uid_t?, name: String?) -> PasswdCopy? {
        var size = Int(sysconf(_SC_GETPW_R_SIZE_MAX))
        if size <= 0 {
            size = 1_024
        }
        for _ in 0 ..< 4 {
            var buffer = [CChar](repeating: 0, count: size)
            var pwd = passwd()
            var result: UnsafeMutablePointer<passwd>?
            let status: Int32 = buffer.withUnsafeMutableBufferPointer { pointer in
                guard let base = pointer.baseAddress else {
                    return EINVAL
                }
                if let uid {
                    return getpwuid_r(uid, &pwd, base, pointer.count, &result)
                }
                return (name ?? "").withCString { cName in
                    getpwnam_r(cName, &pwd, base, pointer.count, &result)
                }
            }
            if status == ERANGE {
                size *= 2
                continue
            }
            guard status == 0, result != nil else {
                return nil
            }
            return PasswdCopy(uid: pwd.pw_uid, name: pwd.pw_name.map { String(cString: $0) })
        }
        return nil
    }
}

private struct PasswdCopy {
    var uid: uid_t
    var name: String?
}
