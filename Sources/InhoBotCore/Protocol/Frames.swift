import Foundation

// Frame shapes from docs/gateway/protocol/transport.md:
//   Request:  {type:"req", id, method, params, traceparent?, expectedProfileId?}
//   Response: {type:"res", id, ok, payload|error}
//   Event:    {type:"event", event, payload, seq?, stateVersion?, recipientProfileId?}

public struct RequestFrame: Encodable, Sendable {
    public let type = "req"
    public let id: String
    public let method: String
    public let params: JSONValue?

    public init(id: String, method: String, params: JSONValue?) {
        self.id = id
        self.method = method
        self.params = params
    }

    private enum CodingKeys: String, CodingKey { case type, id, method, params }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encode(id, forKey: .id)
        try container.encode(method, forKey: .method)
        try container.encodeIfPresent(params, forKey: .params)
    }
}

/// `{ code, message, details?, retryable?, retryAfterMs? }` (`ErrorShapeSchema`).
public struct GatewayErrorShape: Codable, Sendable, Equatable {
    public let code: String
    public let message: String
    public let details: JSONValue?
    public let retryable: Bool?
    public let retryAfterMs: Int?

    public init(code: String, message: String, details: JSONValue? = nil, retryable: Bool? = nil, retryAfterMs: Int? = nil) {
        self.code = code
        self.message = message
        self.details = details
        self.retryable = retryable
        self.retryAfterMs = retryAfterMs
    }

    /// `error.details.code`, e.g. `PAIRING_REQUIRED`, `AUTH_TOKEN_MISMATCH`.
    public var detailCode: String? { details?["code"]?.stringValue }
    /// `error.details.reason`, e.g. `startup-sidecars`.
    public var detailReason: String? { details?["reason"]?.stringValue }
    /// `error.details.recommendedNextStep`.
    public var recommendedNextStep: String? { details?["recommendedNextStep"]?.stringValue }
}

public struct ResponseFrame: Decodable, Sendable {
    public let id: String
    public let ok: Bool
    public let payload: JSONValue?
    public let error: GatewayErrorShape?
}

public struct EventFrame: Decodable, Sendable {
    public let event: String
    public let payload: JSONValue?
    public let seq: Int?
    public let stateVersion: JSONValue?
    public let recipientProfileId: String?
}

/// A decoded inbound frame.
public enum InboundFrame: Sendable {
    case response(ResponseFrame)
    case event(EventFrame)
    case unknown(type: String?)

    private struct TypeProbe: Decodable { let type: String? }

    public static func decode(_ text: String) throws -> InboundFrame {
        let data = Data(text.utf8)
        let decoder = WireCoding.makeDecoder()
        let probe = try decoder.decode(TypeProbe.self, from: data)
        switch probe.type {
        case "res": return .response(try decoder.decode(ResponseFrame.self, from: data))
        case "event": return .event(try decoder.decode(EventFrame.self, from: data))
        default: return .unknown(type: probe.type)
        }
    }
}

/// Server-side view used by the mock Gateway: an inbound request frame.
public struct InboundRequestFrame: Decodable, Sendable {
    public let type: String
    public let id: String
    public let method: String
    public let params: JSONValue?
}
