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
    }

    struct ProjectUnreadable: Error {
        var path: String
    }

    // The needles are split so that this file is not evidence for the traits it looks for.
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
        guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue,
              let walker = FileManager.default.enumerator(
                  at: URL(fileURLWithPath: directory), includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
              ) else {
            throw ProjectUnreadable(path: directory)
        }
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
                break
            }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
                  (values.fileSize ?? 0) <= byteLimit, let text = try? String(contentsOf: url, encoding: .utf8) else {
                continue
            }
            for signal in signals where found[signal.trait] == nil && signal.needles.contains(where: text.contains) {
                found[signal.trait] = relative(url, to: directory)
            }
        }
        let traits = Set(found.keys)
        return Reading(
            traits: traits,
            evidence: VMLayout.Trait.allCases.compactMap { trait in found[trait].map { "\(trait.rawValue): \($0)" } }
        )
    }

    private static func relative(_ url: URL, to directory: String) -> String {
        let root = URL(fileURLWithPath: directory).standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    }
}
