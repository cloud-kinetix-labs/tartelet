import LoggingDomain
import NIO
@testable import SSHData
import XCTest

final class CitadelSSHClientTests: XCTestCase {
    func testCancellingASilentHandshakeClosesTheSocket() async throws {
        let banner = expectation(description: "Received the client's SSH banner")
        let closed = expectation(description: "Peer saw the client disconnect")
        let listener = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.closeFuture.whenComplete { _ in closed.fulfill() }
                return channel.pipeline.addHandler(SilentPeer(banner: banner))
            }
            .bind(host: "127.0.0.1", port: 0).get()
        defer { listener.close(promise: nil) }
        let port = try XCTUnwrap(listener.localAddress?.port)
        let client = CitadelSSHClient(logger: SilentLogger(), port: port)
        let finished = expectation(description: "Handshake ended")
        let task = Task {
            do {
                _ = try await client.connect(host: "127.0.0.1", username: "guest", password: UUID().uuidString)
                XCTFail("Unexpected handshake with a silent peer")
            } catch {
                finished.fulfill()
            }
        }
        await fulfillment(of: [banner], timeout: 3)
        task.cancel()
        await fulfillment(of: [closed, finished], timeout: 3)
    }
}

private final class SilentPeer: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    private var banner: XCTestExpectation?

    init(banner: XCTestExpectation) {
        self.banner = banner
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        banner?.fulfill()
        banner = nil
    }
}

private struct SilentLogger: Logger {
    func info(_ message: String) {}
    func error(_ message: String) {}
}
