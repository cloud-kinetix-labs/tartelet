import Foundation

/// A machine is its Tart library plus its name in that library; two libraries may hold the same name.
public struct ManualMachineID: Hashable, Codable, Comparable, Sendable {
    public let library: String
    public let name: String

    /// Stands in for the library of a machine another tool starts through its launcher. A real library is always an
    /// absolute path, so it never equals this.
    public static let launcherLibrary = "launcher"

    public init(library: String, name: String) {
        self.library = Self.standardized(library)
        self.name = name
    }

    public init(launcher name: String) {
        self.library = Self.launcherLibrary
        self.name = name
    }

    public var isLauncher: Bool {
        library == Self.launcherLibrary
    }

    public var directory: String {
        (library as NSString).appendingPathComponent("vms/\(name)")
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.name, lhs.library) < (rhs.name, rhs.library)
    }

    static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path(percentEncoded: false)
            .trimmingSuffix("/")
    }
}

public enum ManualMachineOwnership: String, Codable, Sendable {
    /// Started, stopped and configured by its own controller. Tartelet only shows it and brings its window forward.
    case external
    /// A stopped copy Tartelet created. Tartelet starts it and asks it to shut down, and never deletes it.
    case persistentCopy
    /// Run by another tool. Tartelet starts it and asks it to stop only through the commands saved for it.
    case launcher
}

public struct ManualMachineReference: Hashable, Codable, Sendable {
    public var id: ManualMachineID
    public var ownership: ManualMachineOwnership

    public init(id: ManualMachineID, ownership: ManualMachineOwnership) {
        self.id = id
        self.ownership = ownership
    }
}

/// What the app keeps: references only, never the machines themselves.
public struct ManualMachineList: Codable, Equatable, Sendable {
    public var references: [ManualMachineReference]
    /// Discovered machines the user removed, so discovery does not bring them back.
    public var dismissed: [ManualMachineID]

    public init(references: [ManualMachineReference] = [], dismissed: [ManualMachineID] = []) {
        self.references = references
        self.dismissed = dismissed
    }
}

public enum TartMachineState: String, Sendable {
    case running
    case stopped
    case suspended
}

public enum ManualMachineState: Equatable, Sendable {
    case running
    case stopped
    case suspended
    case starting
    case stopping
    case missing
    case libraryUnavailable
    case unknown(String)
}

public enum ManualMachineAction: CaseIterable, Sendable {
    case open
    case start
    case shutDown
}

public struct ManualMachine: Identifiable, Equatable, Sendable {
    public var id: ManualMachineID
    public var ownership: ManualMachineOwnership
    public var state: ManualMachineState
    public var spec: GuestSpec?
    /// True when the machine's library is not the one Tartelet clones runners into.
    public var isInSelectedLibrary: Bool
    /// True when `vm protect` has marked this name, so `vm remove` refuses it.
    public var isProtected: Bool

    public init(
        id: ManualMachineID, ownership: ManualMachineOwnership, state: ManualMachineState, spec: GuestSpec?,
        isInSelectedLibrary: Bool, isProtected: Bool = false
    ) {
        self.id = id
        self.ownership = ownership
        self.state = state
        self.spec = spec
        self.isInSelectedLibrary = isInSelectedLibrary
        self.isProtected = isProtected
    }

    private static let launcherWindowReason = "Its own app shows its window; Tartelet cannot bring it forward"

    /// Nil when the action is available; otherwise why it is not, in words the operator can act on.
    public func unavailableReason(_ action: ManualMachineAction) -> String? {
        if ownership == .launcher, action == .open {
            return Self.launcherWindowReason
        }
        switch state {
        case .libraryUnavailable:
            return "Its Tart library is not available"
        case .missing:
            return "Tart no longer lists this machine in its library"
        case let .unknown(reason):
            return "Its state could not be read: \(reason)"
        case .starting:
            return action == .open ? nil : "It is starting"
        case .stopping:
            return "A shutdown was requested"
        case .running, .stopped, .suspended:
            break
        }
        switch (action, ownership) {
        case (.open, .launcher):
            return Self.launcherWindowReason
        case (.start, .launcher):
            return state == .stopped ? nil : "It is already running"
        case (.shutDown, .launcher):
            return state == .running ? nil : "It is not running"
        case (.open, _):
            return state == .running ? nil : ownership == .external
                ? "Its own controller starts it; there is no desktop to open"
                : "Start it to open its desktop"
        case (.start, .external), (.shutDown, .external):
            return "Its own controller starts and stops it"
        case (.start, .persistentCopy):
            if state != .stopped {
                return state == .running ? "It is already running" : "Resume it with Tart first"
            }
            return isInSelectedLibrary ? nil : "Select its Tart library to start it with capacity checks"
        case (.shutDown, .persistentCopy):
            return state == .running ? nil : "It is not running"
        }
    }
}

public enum ManualMachineError: LocalizedError, Equatable {
    case libraryUnavailable(String)
    case invalidName(String)
    case unqualifiedSource(String)
    case unavailable(String)
    /// macOS or the guest declined a request that was delivered; nothing else was tried.
    case refused(String)
    case shutdownNotAccepted(String)
    case startFailed(String)
    /// A launcher's stop command exited non-zero; nothing else was tried.
    case stopFailed(String)
    /// A launcher command outlasted its wait and was ended; the VM itself was left alone.
    case commandTimedOut(String)
    /// A start or shutdown of this machine is already running, so a second one would act twice.
    case inProgress(String)
    case clipboardCannotBeDisabled
    /// Tart is not installed, or no candidate binary answers.
    case tartMissing

    public var errorDescription: String? {
        switch self {
        case .libraryUnavailable:
            "The Tart library is not available"
        case .tartMissing:
            "Tart could not be found"
        case let .invalidName(reason), let .unqualifiedSource(reason), let .unavailable(reason), let .refused(reason),
             let .startFailed(reason), let .stopFailed(reason), let .commandTimedOut(reason), let .inProgress(reason):
            reason
        case .clipboardCannotBeDisabled:
            "Not started: this Tart cannot be told to keep the clipboard private (no --no-clipboard). Update Tart to 2.x or later."
        case let .shutdownNotAccepted(reason):
            "The guest did not accept the shutdown request (\(reason)). Nothing was forced; shut it down from its desktop."
        }
    }
}

public struct CapacityRefusal: LocalizedError, Equatable {
    public var reasons: [CapacityHoldReason]

    public init(reasons: [CapacityHoldReason]) {
        self.reasons = reasons
    }

    public var errorDescription: String? {
        "Not started: " + reasons.map(\.description).joined(separator: "; ")
    }
}

public enum ManualMachineName {
    /// Tart names become directory names, so only a plain, portable name is accepted.
    public static func problem(_ name: String, existing: Set<String>, reserved: Set<String>) -> String? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard !name.isEmpty else {
            return "Enter a name"
        }
        guard name.count <= 64, name.unicodeScalars.allSatisfy(allowed.contains),
              name.first.map({ $0.isLetter || $0.isNumber }) == true else {
            return "Use up to 64 letters, digits, dots, dashes or underscores, starting with a letter or digit"
        }
        guard !existing.contains(name) else {
            return "A machine named \(name) already exists in this library"
        }
        let isRunnerName = reserved.contains { template in
            name == template || isClone(name, of: template)
        }
        guard !isRunnerName else {
            return "\(name) is a runner template or runner clone name"
        }
        return nil
    }

    /// A fleet clone is named `<template>-<n>`.
    public static func isClone(_ name: String, of template: String) -> Bool {
        name.hasPrefix(template + "-") && Int(name.dropFirst(template.count + 1)) != nil
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        var value = self
        while value.count > 1, value.hasSuffix(suffix) {
            value.removeLast(suffix.count)
        }
        return value
    }
}
