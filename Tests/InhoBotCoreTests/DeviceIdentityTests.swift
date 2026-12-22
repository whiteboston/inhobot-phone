import CryptoKit
import Foundation
import XCTest
@testable import InhoBotCore

final class DeviceIdentityTests: XCTestCase {
    /// Same field order and separators as `buildDeviceAuthPayloadV3` in
    /// OpenClaw 2026.12.11 (`v3|deviceId|clientId|clientMode|role|scopes|signedAtMs|token|nonce|platform|deviceFamily`).
    func testV3PayloadMatchesGatewayFormat() {
        let fields = DeviceAuthFields(
            deviceId: "abc123",
            clientId: "openclaw-ios",
            clientMode: "ui",
            role: "operator",
            scopes: ["operator.read", "operator.write"],
            signedAtMs: 1_737_264_000_000,
            token: nil,
            nonce: "nonce-1",
            platform: " iOS ",
            deviceFamily: "iPhone"
        )
        XCTAssertEqual(
            DeviceAuthPayload.v3(fields),
            "v3|abc123|openclaw-ios|ui|operator|operator.read,operator.write|1737264000000||nonce-1|ios|iphone"
        )

        var withToken = fields
        withToken.token = "tok"
        XCTAssertEqual(
            DeviceAuthPayload.v3(withToken),
            "v3|abc123|openclaw-ios|ui|operator|operator.read,operator.write|1737264000000|tok|nonce-1|ios|iphone"
        )
    }

    func testMetadataNormalizationLowercasesASCIIOnly() {
        XCTAssertEqual(DeviceAuthPayload.normalizeMetadata("  iPhone\n"), "iphone")
        XCTAssertEqual(DeviceAuthPayload.normalizeMetadata("ÄBc"), "Äbc")
        XCTAssertEqual(DeviceAuthPayload.normalizeMetadata(nil), "")
    }

    /// RFC 8032 test vector 1: our verify path accepts a known-good Ed25519
    /// signature and the device id is SHA-256 of the raw public key.
    func testRFC8032VectorVerifiesAndDeviceIdIsSha256() throws {
        let secret = Data(hex: "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
        let expectedPublic = Data(hex: "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")
        let signature = Data(hex: "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")

        let identity = try DeviceIdentity(rawPrivateKey: secret)
        XCTAssertEqual(identity.rawPublicKey, expectedPublic)
        XCTAssertTrue(DeviceIdentity.verify(
            signatureBase64URL: Base64URL.encode(signature),
            payload: "",
            publicKeyBase64URL: identity.publicKeyBase64URL
        ))
        let expectedId = SHA256.hash(data: expectedPublic).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(identity.deviceId, expectedId)
        XCTAssertEqual(identity.deviceId.count, 64)
        XCTAssertNil(identity.deviceId.range(of: "[^0-9a-f]", options: .regularExpression))
    }

    func testSignatureRoundTripAndBase64URLAlphabet() throws {
        let identity = DeviceIdentity.generate()
        let payload = "v3|x|y|z"
        let signature = try identity.sign(payload)
        XCTAssertTrue(DeviceIdentity.verify(signatureBase64URL: signature, payload: payload, publicKeyBase64URL: identity.publicKeyBase64URL))
        XCTAssertFalse(DeviceIdentity.verify(signatureBase64URL: signature, payload: payload + "!", publicKeyBase64URL: identity.publicKeyBase64URL))
        for encoded in [signature, identity.publicKeyBase64URL] {
            XCTAssertNil(encoded.firstIndex(where: { $0 == "+" || $0 == "/" || $0 == "=" }), "base64url without padding")
        }
        XCTAssertEqual(Base64URL.decode(identity.publicKeyBase64URL), identity.rawPublicKey)
    }

    func testProofBindsChallengeNonceAndTimestamp() throws {
        let identity = DeviceIdentity.generate()
        let fields = DeviceAuthFields(
            deviceId: identity.deviceId, clientId: "openclaw-ios", clientMode: "ui", role: "operator",
            scopes: ["operator.read"], signedAtMs: 42, token: nil, nonce: "n-1", platform: "ios", deviceFamily: "iPhone"
        )
        let proof = try identity.proof(for: fields)
        XCTAssertEqual(proof.signedAt, 42)
        XCTAssertEqual(proof.nonce, "n-1")
        XCTAssertEqual(proof.id, identity.deviceId)
        XCTAssertTrue(DeviceIdentity.verify(signatureBase64URL: proof.signature, payload: DeviceAuthPayload.v3(fields), publicKeyBase64URL: proof.publicKey))
    }

    func testIdentityPersistsThroughCredentialStore() async throws {
        let store = InMemoryCredentialStore()
        let first = try await store.loadOrCreateDeviceIdentity()
        let second = try await store.loadOrCreateDeviceIdentity()
        XCTAssertEqual(first.deviceId, second.deviceId)
    }

    func testEndpointValidation() throws {
        XCTAssertThrowsError(try GatewayEndpoint(string: "ws://mac.tailnet.ts.net")) { error in
            XCTAssertEqual(error as? GatewayEndpoint.ValidationError, .cleartextToRemoteHost("mac.tailnet.ts.net"))
        }
        XCTAssertThrowsError(try GatewayEndpoint(string: "https://mac.tailnet.ts.net"))
        XCTAssertNoThrow(try GatewayEndpoint(string: "ws://127.0.0.1:9"))
        let endpoint = try GatewayEndpoint(string: "wss://Mac.Tailnet.ts.net/")
        XCTAssertEqual(endpoint.origin, "wss://mac.tailnet.ts.net")
        XCTAssertTrue(endpoint.isTLS)
    }
}

extension Data {
    init(hex: String) {
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self = data
    }
}
