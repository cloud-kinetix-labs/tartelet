import Citadel
import LoggingDomain
import NIO
import SSHDomain

private final class HandshakeHandler: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundIn = ByteBuffer
    private var reading = false

    func flush(context: ChannelHandlerContext) {
        context.flush()
        // A fast server can send its banner before the SSH handlers are installed.
        guard !reading else {
            return
        }
        reading = true
        let channel = context.channel
        channel.setOption(ChannelOptions.autoRead, value: true).whenFailure { _ in
            channel.close(promise: nil)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        // Closing the socket alone leaves the authentication promise pending.
        context.fireErrorCaught(ChannelError.eof)
        context.fireChannelInactive()
    }
}

public final class CitadelSSHClient: SSHDomain.SSHClient {
    private let logger: Logger
    private let port: Int

    public convenience init(logger: Logger) {
        self.init(logger: logger, port: 22)
    }

    init(logger: Logger, port: Int) {
        self.logger = logger
        self.port = port
    }

    public func connect(host: String, username: String, password: String) async throws -> some SSHConnection {
        let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(.seconds(10))
            .channelOption(ChannelOptions.autoRead, value: false)
            .channelInitializer { $0.pipeline.addHandler(HandshakeHandler(), name: "handshake") }
            .connect(host: host, port: port).get()
        do {
            let client = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await Citadel.SSHClient.connect(
                    on: channel,
                    authenticationMethod: .passwordBased(username: username, password: password),
                    hostKeyValidator: .acceptAnything()
                )
            } onCancel: {
                channel.close(promise: nil)
            }
            try await channel.pipeline.removeHandler(name: "handshake").get()
            return CitadelSSHConnection(client: client, logger: logger)
        } catch {
            channel.close(promise: nil)
            switch error {
            case SSHClientError.allAuthenticationOptionsFailed, SSHClientError.unsupportedPasswordAuthentication,
                 is AuthenticationFailed, CitadelError.unauthorized:
                throw SSHAuthenticationError()
            default:
                throw error
            }
        }
    }
}
