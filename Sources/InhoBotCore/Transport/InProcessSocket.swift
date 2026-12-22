import Foundation

/// Ordered single-consumer queue of text frames with close semantics.
/// Buffered frames are still delivered after close, then `receive` throws.
actor FrameMailbox {
    private var buffer: [String] = []
    private var waiter: CheckedContinuation<String, Error>?
    private var closedWith: GatewaySocketClosed?

    var isClosed: Bool { closedWith != nil }

    func push(_ frame: String) {
        guard closedWith == nil else { return }
        if let waiter {
            self.waiter = nil
            waiter.resume(returning: frame)
        } else {
            buffer.append(frame)
        }
    }

    func close(_ closed: GatewaySocketClosed) {
        guard closedWith == nil else { return }
        closedWith = closed
        if let waiter, buffer.isEmpty {
            self.waiter = nil
            waiter.resume(throwing: closed)
        }
    }

    func next() async throws -> String {
        if !buffer.isEmpty { return buffer.removeFirst() }
        if let closedWith { throw closedWith }
        return try await withCheckedThrowingContinuation { continuation in
            if self.waiter != nil {
                continuation.resume(throwing: GatewaySocketClosed(code: 1011, reason: "concurrent receive"))
                return
            }
            self.waiter = continuation
        }
    }
}

/// A connected pair of in-memory sockets (no network at all).
public final class InProcessSocketPair: Sendable {
    let clientInbox = FrameMailbox()
    let serverInbox = FrameMailbox()

    public let client: InProcessSocket
    public let server: InProcessSocket

    public init() {
        client = InProcessSocket(inbox: clientInbox, outbox: serverInbox)
        server = InProcessSocket(inbox: serverInbox, outbox: clientInbox)
    }
}

public final class InProcessSocket: GatewaySocket, Sendable {
    private let inbox: FrameMailbox
    private let outbox: FrameMailbox

    init(inbox: FrameMailbox, outbox: FrameMailbox) {
        self.inbox = inbox
        self.outbox = outbox
    }

    public func send(_ text: String) async throws {
        if await outbox.isClosed { throw GatewaySocketClosed(code: 1006, reason: "peer closed") }
        await outbox.push(text)
    }

    public func receive() async throws -> String {
        try await inbox.next()
    }

    public func close(code: Int, reason: String) async {
        let closed = GatewaySocketClosed(code: code, reason: reason)
        await inbox.close(closed)
        await outbox.close(closed)
    }
}
