import Foundation

/// Thrown by `GatewaySocket.receive()` once the socket is closed.
public struct GatewaySocketClosed: Error, Sendable, Equatable {
    public let code: Int
    public let reason: String

    public init(code: Int, reason: String) {
        self.code = code
        self.reason = reason
    }
}

/// One WebSocket connection carrying JSON text frames.
public protocol GatewaySocket: Sendable {
    func send(_ text: String) async throws
    /// Next text frame. Throws `GatewaySocketClosed` (or a transport error) when closed.
    func receive() async throws -> String
    func close(code: Int, reason: String) async
}

/// Opens sockets. Swappable so tests and the mock mode never touch the network.
public protocol GatewayTransport: Sendable {
    func open(url: URL) async throws -> any GatewaySocket
}

// MARK: - URLSession

/// Production transport on `URLSessionWebSocketTask`.
public final class URLSessionGatewayTransport: GatewayTransport, @unchecked Sendable {
    private let session: URLSession
    private let maximumMessageSize: Int

    /// - Parameter maximumMessageSize: URLSession's default is 1 MiB, far below
    ///   the Gateway's 25 MiB frame policy, so raise it.
    public init(session: URLSession = URLSession(configuration: .default), maximumMessageSize: Int = 32 * 1024 * 1024) {
        self.session = session
        self.maximumMessageSize = maximumMessageSize
    }

    public func open(url: URL) async throws -> any GatewaySocket {
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = maximumMessageSize
        task.resume()
        return URLSessionGatewaySocket(task: task)
    }
}

final class URLSessionGatewaySocket: GatewaySocket, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    func send(_ text: String) async throws {
        try await task.send(.string(text))
    }

    func receive() async throws -> String {
        do {
            switch try await task.receive() {
            case .string(let text):
                return text
            case .data(let data):
                return String(decoding: data, as: UTF8.self)
            @unknown default:
                throw GatewaySocketClosed(code: 1003, reason: "unsupported frame")
            }
        } catch let closed as GatewaySocketClosed {
            throw closed
        } catch {
            let code = task.closeCode.rawValue
            let reason = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? error.localizedDescription
            throw GatewaySocketClosed(code: code == 0 ? 1006 : code, reason: reason)
        }
    }

    func close(code: Int, reason: String) async {
        // URLSession only accepts registered close codes; app-range codes such
        // as 4000 fall back to a normal closure.
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        task.cancel(with: closeCode, reason: reason.data(using: .utf8))
    }
}
