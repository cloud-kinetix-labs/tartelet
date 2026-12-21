import ControlProtocol
import Foundation

/// What a project needs from the Mac, read from the files it carries. The signals are deliberately few and literal: an
/// entitlement, a usage string Info.plist must declare, a framework import, a tool a release script runs. `layout check --needs`
/// states a trait the files do not show.
enum ProjectTraits {
    struct Reading: Equatable {
        var traits: Set<VMLayout.Trait>
        /// `trait: path` for the first file that showed each trait.
        var evidence: [String]
        /// What was not read: folders that could not be listed and a stop at the file limit. A trait in them is not shown.
        var notes: [String] = []
    }

    private final class Unreadable {
        var count = 0
    }

    struct ProjectUnreadable: Error {
        var path: String
    }

    // The needles are split so that this file is not evidence for the traits it looks for.
    /// Patterns, for a signal a plain string cannot say: a declared signing team (an ad hoc build, `CODE_SIGN_IDENTITY=-` with no
    /// team, is not one). A repo that names a team signs its release with that team's certificate, held in a keychain.
    private static let patterns: [(trait: VMLayout.Trait, expression: String)] = [
        (.keychain, "DEVELOPMENT_" + "TEAM *= *[\"']?[A-Z0-9]{10}"),
        (.keychain, "DEVELOPMENT_" + "TEAM: *[\"']?[A-Z0-9]{10}")
    ]

    private static let signals: [(trait: VMLayout.Trait, needles: [String])] = [
        (.hypervisor, ["import " + "Virtualization", "import " + "Hypervisor", "VZVirtual" + "Machine", "security." + "virtualization", "vm." + "hypervisor", "tart " + "run", "tart " + "clone", "qemu-" + "system"]),
        (.usb, ["import " + "IOUSBHost", "device." + "usb", "idevice" + "id", "device" + "ctl"]),
        (.keychain, ["notary" + "tool", "Developer ID " + "Application", "find-" + "identity", "alt" + "ool"]),
        (.gpu, ["import " + "Metal", "import " + "MLX", "import " + "CoreML"]),
        (.systemExtension, ["import " + "SystemExtensions", "system-extension." + "install", "NSSystemExtensionUsage" + "Description"]),
        (.privacy, ["NSAccessibilityUsage" + "Description", "AXIsProcess" + "Trusted", "kTCCService" + "SystemPolicyAllFiles", "CGEvent" + "Tap"]),
        (.bluetooth, ["import " + "CoreBluetooth", "NSBluetoothAlwaysUsage" + "Description", "device." + "bluetooth"]),
        (.camera, ["NSCameraUsage" + "Description", "device." + "camera"]),
        (.microphone, ["NSMicrophoneUsage" + "Description", "device." + "audio-input"])
    ]

    private static let extensions: Set<String> = [
        "swift", "m", "mm", "h", "plist", "entitlements", "xcconfig", "yml", "yaml", "sh", "rb", "pbxproj"
    ]
    private static let skipped: Set<String> = [
        ".git", ".build", "build", "DerivedData", "node_modules", "Pods", "Carthage", "graft", "Tests", "tests", "Fixtures", "fixtures"
    ]
    private static let fileLimit = 6_000
    private static let byteLimit = 1 << 20

    static func read(at directory: String) throws -> Reading {
        var isDirectory: ObjCBool = false
        let unreadable = Unreadable()
        guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue,
              (try? FileManager.default.contentsOfDirectory(atPath: directory)) != nil,
              let walker = FileManager.default.enumerator(
                  at: URL(fileURLWithPath: directory), includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [],
                  errorHandler: { _, _ in
                      unreadable.count += 1
                      return true
                  }
              ) else {
            throw ProjectUnreadable(path: directory)
        }
        var truncated = false
        var found: [VMLayout.Trait: String] = [:]
        var visited = 0
        for case let url as URL in walker {
            if skipped.contains(url.lastPathComponent) {
                walker.skipDescendants()
                continue
            }
            guard extensions.contains(url.pathExtension) else {
                continue
            }
            visited += 1
            if visited > fileLimit {
                truncated = true
                break
            }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
                  (values.fileSize ?? 0) <= byteLimit, let text = try? String(contentsOf: url, encoding: .utf8) else {
                continue
            }
            for signal in signals where found[signal.trait] == nil && signal.needles.contains(where: text.contains) {
                found[signal.trait] = relative(url, to: directory)
            }
            for pattern in patterns where found[pattern.trait] == nil && text.range(of: pattern.expression, options: .regularExpression) != nil {
                found[pattern.trait] = relative(url, to: directory)
            }
        }
        var notes: [String] = []
        if unreadable.count > 0 { // swiftlint:disable:this empty_count
            notes.append("\(unreadable.count) folder(s) could not be read, so a trait only they show is missing; add it with --needs.")
        }
        if truncated {
            notes.append("Stopped after \(fileLimit) files, so a trait only later files show is missing; add it with --needs.")
        }
        return Reading(
            traits: Set(found.keys),
            evidence: VMLayout.Trait.allCases.compactMap { trait in found[trait].map { "\(trait.rawValue): \($0)" } },
            notes: notes
        )
    }

    private static func relative(_ url: URL, to directory: String) -> String {
        let root = URL(fileURLWithPath: directory).standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    }
}
