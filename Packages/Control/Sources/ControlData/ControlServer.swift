import ControlProtocol
import Darwin
import Foundation
import LoggingDomain

/// The app's end of the control socket: one JSON line in, one JSON line out, then the connection closes. A request that
/// reads standard input has the input on the connection after its line, read to its end before the request runs.
/// The user the app runs as may connect and write. Named local users in `control.readOnlyUsers` may connect and read.
/// With no grant the folder is 0700 and the socket 0600; a grant opens the folder to 0711 and the socket to 0666, and
/// each peer's uid is still checked.
public final class ControlServer: @unchecked Sendable {
    public enum StartOutcome: Equatable, Sendable {
        case listening
        /// Another copy of the app answers on the socket; it is left alone.
        case anotherInstanceAnswers
        case failed(String)
    }

    public typealias Handler = @MainActor @Sendable (ControlRequest) async -> Data
    /// Writes NDJSON for a streaming command. Nil when the request is not a stream; otherwise an error envelope, or nil when the stream ended.
    public typealias StreamHandler = @MainActor @Sendable (ControlRequest, @escaping @Sendable (Data) -> Bool) async -> Data?

    private let socketPath: String
    private let logger: Logger
    private let requestTimeout: Duration
    private let replyTimeout: Duration
    private let answerLimit: Duration
    private let inputTimeout: Duration
    private let peerUID: @Sendable (Int32) -> uid_t?
    /// True when this uid is a named local user granted read-only access.
    private let readOnlyAccess: @Sendable (uid_t) -> Bool
    /// True when at least one local user is granted read-only access, so the socket must be reachable.
    private let sharesSocket: @Sendable () -> Bool
    private let handle: Handler
    private let stream: StreamHandler?
    private let queue = DispatchQueue(label: "dk.shape.Tartelet.control")
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?
    private var boundInode: ino_t?

    /// `peerUID` is replaceable so tests can present a connection from another user.
    public init(
        socketPath: String,
        logger: Logger,
        requestTimeout: Duration = .seconds(5),
        replyTimeout: Duration = .seconds(30),
        answerLimit: Duration = .seconds(600),
        inputTimeout: Duration = .seconds(60),
        peerUID: @escaping @Sendable (Int32) -> uid_t? = ControlServer.peerUID,
        readOnlyAccess: @escaping @Sendable (uid_t) -> Bool = { _ in false },
        sharesSocket: @escaping @Sendable () -> Bool = { false },
        stream: StreamHandler? = nil,
        handle: @escaping Handler
    ) {
        self.socketPath = socketPath
        self.logger = logger
        self.requestTimeout = requestTimeout
        self.replyTimeout = replyTimeout
        self.answerLimit = answerLimit
        self.inputTimeout = inputTimeout
        self.peerUID = peerUID
        self.readOnlyAccess = readOnlyAccess
        self.sharesSocket = sharesSocket
        self.handle = handle
        self.stream = stream
    }

    public static let peerUID: @Sendable (Int32) -> uid_t? = UnixSocket.peerUID

    public func start() -> StartOutcome {
        queue.sync {
            guard listener < 0 else {
                return .listening
            }
            let outcome = bind()
            switch outcome {
            case .listening:
                logger.info("Control socket listening at \(socketPath)")
            case .anotherInstanceAnswers:
                logger.info("Control socket not opened: another Tartelet already answers at \(socketPath)")
            case let .failed(reason):
                logger.error("Control socket not opened: \(reason)")
            }
            return outcome
        }
    }

    /// Closes the socket and removes its file, unless another copy of the app has since replaced it.
    public func stop() {
        queue.sync {
            // The cancel handler closes the listener, once the source can no longer read it.
            source?.cancel()
            source = nil
            listener = -1
            var status = stat()
            if let boundInode, lstat(socketPath, &status) == 0, status.st_ino == boundInode {
                unlink(socketPath)
            }
            boundInode = nil
        }
    }
}

private extension ControlServer {
    func bind() -> StartOutcome {
        let folder = (socketPath as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return .failed("its folder could not be created (\(error.localizedDescription))")
        }
        var existing = stat()
        if lstat(socketPath, &existing) == 0 {
            guard existing.st_mode & S_IFMT == S_IFSOCK else {
                return .failed("\(socketPath) exists and is not a socket")
            }
            let probe = UnixSocket.make()
            guard probe >= 0 else {
                return .failed("no socket could be created to probe \(socketPath) (\(String(cString: strerror(errno))))")
            }
            let error = UnixSocket.connect(probe, to: socketPath)
            close(probe)
            switch error {
            case nil:
                return .anotherInstanceAnswers
            case ECONNREFUSED, ENOENT:
                // Nothing answers: a copy of the app that quit without cleaning up left it behind.
                unlink(socketPath)
            case let error?:
                // Any other failure says nothing about whether a copy of the app listens, so its socket stays.
                return .failed("\(socketPath) could not be probed (\(String(cString: strerror(error))))")
            }
        }
        let fd = UnixSocket.make()
        guard fd >= 0 else {
            return .failed("no socket could be created (\(String(cString: strerror(errno))))")
        }
        let bound = UnixSocket.withAddress(socketPath) { Darwin.bind(fd, $0, $1) }
        guard let bound else {
            close(fd)
            return .failed("\(socketPath) is longer than \(ControlSocket.maximumPathBytes) bytes")
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            let code = errno
            let reason = String(cString: strerror(code))
            close(fd)
            if code == EADDRINUSE {
                let probe = UnixSocket.make()
                if probe >= 0 {
                    let error = UnixSocket.connect(probe, to: socketPath)
                    close(probe)
                    if error == nil {
                        return .anotherInstanceAnswers
                    }
                }
            }
            return .failed(reason)
        }
        guard applyPermissions() else {
            let reason = String(cString: strerror(errno))
            close(fd)
            return .failed(reason)
        }
        var status = stat()
        boundInode = lstat(socketPath, &status) == 0 ? status.st_ino : nil
        listener = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.accept()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        self.source = source
        return .listening
    }

    func accept() {
        let connection = Darwin.accept(listener, nil, nil)
        guard connection >= 0 else {
            return
        }
        var on: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        UnixSocket.limitWrites(connection, to: replyTimeout)
        applyPermissions()
        let caller = peerUID(connection)
        let access: Access
        if caller == getuid() {
            access = .owner
        } else if let caller, readOnlyAccess(caller) {
            access = .readOnly
        } else {
            logger.error("Control socket refused a connection from another user")
            _ = UnixSocket.writeAll(
                connection,
                ControlJSON.failure(.forbidden, code: "forbidden", message: "Only the user Tartelet runs as may use its control socket")
            )
            close(connection)
            return
        }
        let deadline = ContinuousClock.now.advanced(by: requestTimeout)
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            serve(connection, until: deadline, access: access)
        }
    }

    func serve(_ connection: Int32, until deadline: ContinuousClock.Instant, access: Access) {
        // A settings write can open or close the socket to other users; apply that before the next connect.
        defer { applyPermissions() }
        let reply: (Data) -> Void = { data in
            _ = UnixSocket.writeAll(connection, data)
            close(connection)
        }
        let end = UnixSocket.read(connection, until: deadline, limit: ControlRequest.maximumBytes) { $0.contains(UInt8(ascii: "\n")) }
        switch end {
        case let .complete(data):
            // Input that arrived with the line, in the same read, is the request's and not lost with the line.
            let parts = data.split(separator: UInt8(ascii: "\n"), maxSplits: 1, omittingEmptySubsequences: false)
            let line = parts.first ?? Data()
            let arrived = parts.count > 1 ? parts[1] : Data()
            guard line.count <= ControlRequest.maximumBytes else {
                return reply(ControlJSON.failure(.usage, code: "usage", message: "The request is larger than \(ControlRequest.maximumBytes) bytes"))
            }
            guard var request = try? JSONDecoder().decode(ControlRequest.self, from: line) else {
                return reply(ControlJSON.failure(.usage, code: "usage", message: "The request is not a control request line"))
            }
            request.callerMayWrite = access != .readOnly
            guard request.protocol == ControlRequest.currentProtocol else {
                return reply(ControlJSON.failure(
                    .usage,
                    code: "protocol",
                    message: "This app speaks control protocol \(ControlRequest.currentProtocol), not \(request.protocol)"
                ))
            }
            guard request.readsStandardInput else {
                if request.argv.first == "events", stream != nil {
                    return respondStreaming(to: request, on: connection, access: access)
                }
                return respond(to: request, on: connection, access: access)
            }
            guard let withInput = input(behind: request, arrived: arrived, on: connection, reply: reply) else {
                return
            }
            respond(to: withInput, on: connection, access: access)
        case .timedOut:
            reply(ControlJSON.failure(.usage, code: "usage", message: "No complete request arrived within \(requestTimeout.components.seconds) s"))
        case .tooLarge:
            reply(ControlJSON.failure(.usage, code: "usage", message: "The request is larger than \(ControlRequest.maximumBytes) bytes"))
        case .failed:
            close(connection)
        }
    }

    /// The request with the standard input that follows its line, `arrived` bytes of which came with the line. Nil once
    /// the connection is answered or closed and nothing more may run on it. The input ends when the command closes its
    /// sending side, which is also how a command that went away looks: only one of the two may have its request run.
    /// The command sends its whole input at once, so the limit here is for a slow connection, not a slow input.
    func input(behind read: ControlRequest, arrived: Data, on connection: Int32, reply: (Data) -> Void) -> ControlRequest? {
        var request = read
        let limit = ControlRequest.maximumStandardInputBytes
        switch UnixSocket.read(connection, until: ContinuousClock.now.advanced(by: inputTimeout), limit: limit - arrived.count) {
        case let .complete(input) where !UnixSocket.peerClosed(connection):
            request.standardInput = arrived + input
            return request
        case .complete:
            close(connection)
            return nil
        case .timedOut:
            reply(ControlJSON.failure(
                .timedOut, code: "stdinTimeout",
                message: "Standard input sent to the app did not end within \(inputTimeout.components.seconds) s, so the request was not run"
            ))
            return nil
        case .tooLarge:
            reply(ControlJSON.failure(
                .refused, code: "stdinTooLarge",
                message: "The command's standard input is larger than \(limit) bytes, so the request was not run"
            ))
            return nil
        case .failed:
            close(connection)
            return nil
        }
    }

    /// Streams NDJSON until the handler ends or the client disconnects. A usage or transport error is one envelope line.
    func respondStreaming(to request: ControlRequest, on connection: Int32, access: Access) {
        if access == .readOnly, ControlCommands.match(request.argv)?.command.writes == true {
            _ = UnixSocket.writeAll(
                connection,
                ControlJSON.failure(
                    .forbidden, code: "readOnly",
                    message: "The caller is granted read-only access and asked for a write. Nothing was changed."
                )
            )
            close(connection)
            return
        }
        guard let stream else {
            return respond(to: request, on: connection, access: access)
        }
        let write: @Sendable (Data) -> Bool = { data in
            UnixSocket.writeAll(connection, data)
        }
        let answer = Answer()
        let task = Task { @MainActor in
            answer.set(await stream(request, write) ?? Data())
        }
        while !task.isCancelled {
            if UnixSocket.peerClosed(connection) {
                task.cancel()
                break
            }
            if answer.isSet {
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        if let failure = answer.takeIfPresent(), !failure.isEmpty {
            _ = UnixSocket.writeAll(connection, failure)
        }
        close(connection)
    }

    /// Runs the handler and answers when it returns. A command that went away, because it timed out or was interrupted,
    /// closes its end of the socket; the handler's task is then cancelled, and a request still waiting for the main
    /// actor is dropped when it gets there, so nothing a command stopped waiting for happens later.
    func respond(to request: ControlRequest, on connection: Int32, access: Access) {
        if access == .readOnly, ControlCommands.match(request.argv)?.command.writes == true {
            _ = UnixSocket.writeAll(
                connection,
                ControlJSON.failure(
                    .forbidden, code: "readOnly",
                    message: "The caller is granted read-only access and asked for a write. Nothing was changed."
                )
            )
            close(connection)
            return
        }
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else {
            _ = UnixSocket.writeAll(
                connection,
                ControlJSON.failure(.internalError, code: "internal", message: "No pipe could be created (\(String(cString: strerror(errno))))")
            )
            close(connection)
            return
        }
        let (readEnd, writeEnd) = (ends[0], ends[1])
        defer { close(readEnd) }
        _ = fcntl(writeEnd, F_SETNOSIGPIPE, 1)
        let answer = Answer()
        let handle = handle
        let task = Task { @MainActor in
            defer {
                var byte: UInt8 = 0
                _ = write(writeEnd, &byte, 1)
                close(writeEnd)
            }
            guard !Task.isCancelled else {
                return
            }
            answer.set(await handle(request))
        }
        switch UnixSocket.wait(for: readEnd, orHangupOf: connection, until: ContinuousClock.now.advanced(by: answerLimit)) {
        case .answered:
            _ = UnixSocket.writeAll(connection, answer.take())
        case .hungUp:
            task.cancel()
        case .timedOut:
            task.cancel()
            _ = UnixSocket.writeAll(
                connection,
                ControlJSON.failure(.timedOut, code: "timedOut", message: "The app did not answer within \(answerLimit.components.seconds) s")
            )
        }
        close(connection)
    }

    /// Owner-only while no user is granted; reachable, still checked by uid, once a grant is saved.
    @discardableResult
    func applyPermissions() -> Bool {
        let shared = sharesSocket()
        guard chmod(socketPath, shared ? 0o666 : 0o600) == 0 else {
            return false
        }
        let folder = (socketPath as NSString).deletingLastPathComponent
        var status = stat()
        guard lstat(folder, &status) == 0, status.st_uid == getuid() else {
            return true
        }
        return chmod(folder, shared ? 0o711 : 0o700) == 0
    }
}

private enum Access {
    case owner
    case readOnly
}

private final class Answer: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?

    func set(_ data: Data) {
        lock.withLock { self.data = data }
    }

    func take() -> Data {
        lock.withLock { data } ?? ControlJSON.failure(.internalError, code: "internal", message: "The app did not produce an answer")
    }

    var isSet: Bool {
        lock.withLock { data != nil }
    }

    func takeIfPresent() -> Data? {
        lock.withLock { data }
    }
}
