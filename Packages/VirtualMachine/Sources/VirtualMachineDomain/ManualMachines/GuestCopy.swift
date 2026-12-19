import Foundation

/// A file or folder copied between the host and a guest through Tart's guest agent.
public struct GuestCopyRequest: Equatable, Sendable {
    public enum Direction: String, Equatable, Sendable {
        case toGuest
        case fromGuest
    }

    public var direction: Direction
    public var hostPath: String
    public var guestPath: String
    public var overwrite: Bool

    public init(direction: Direction, hostPath: String, guestPath: String, overwrite: Bool) {
        self.direction = direction
        self.hostPath = hostPath
        self.guestPath = guestPath
        self.overwrite = overwrite
    }

    public var destination: String {
        direction == .toGuest ? guestPath : hostPath
    }
}

public struct GuestCopyResult: Equatable, Sendable {
    public var destination: String
    public var bytesCopied: Int64

    public init(destination: String, bytesCopied: Int64) {
        self.destination = destination
        self.bytesCopied = bytesCopied
    }
}

/// Why a copy did not run. Routing refusals reuse the same codes as `vm exec`.
public struct GuestCopyError: LocalizedError, Equatable {
    public enum Code: String, CaseIterable, Sendable {
        case notFound
        case ambiguous
        case notRunning
        case missing
        case libraryUnavailable
        case noRoute
        case poolGuest
        case missingSource
        case destinationExists
        case guestAgent
        case tart
        case copyFailed
        case cancelled
    }

    public var code: Code
    public var message: String

    public init(_ code: Code, _ message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? {
        message
    }

    public static func from(_ error: GuestCommandError) -> GuestCopyError {
        GuestCopyError(Code(rawValue: error.code.rawValue) ?? .tart, error.message)
    }
}

/// Byte counts and existence checks for a host file or folder.
public enum GuestCopyItems {
    public static func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    public static func bytes(at path: String) throws -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw GuestCopyError(.missingSource, "No file or folder is at \(path). Nothing was copied.")
        }
        if !isDirectory.boolValue {
            let values = try FileManager.default.attributesOfItem(atPath: path)
            return (values[.size] as? NSNumber)?.int64Value ?? 0
        }
        guard let enumerator = FileManager.default.enumerator(atPath: path) else {
            return 0
        }
        var total: Int64 = 0
        for case let relative as String in enumerator {
            let item = (path as NSString).appendingPathComponent(relative)
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: item, isDirectory: &directory), !directory.boolValue else {
                continue
            }
            let values = try FileManager.default.attributesOfItem(atPath: item)
            total += (values[.size] as? NSNumber)?.int64Value ?? 0
        }
        return total
    }

    public static func removeIfPresent(_ path: String) throws {
        if FileManager.default.fileExists(atPath: path) {
            try FileManager.default.removeItem(atPath: path)
        }
    }
}
