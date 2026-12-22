import Foundation
import XCTest
@testable import InhoBotCore

/// Writes a signed connect fixture for `Scripts/verify-signature-against-openclaw.mjs`,
/// which checks it with the pinned OpenClaw release's own verifier code.
/// Skipped unless `INHOBOT_SIGNATURE_FIXTURE` names an output file.
final class SignatureFixtureTests: XCTestCase {
    func testEmitFixtureForExternalVerification() throws {
        guard let path = ProcessInfo.processInfo.environment["INHOBOT_SIGNATURE_FIXTURE"], !path.isEmpty else {
            throw XCTSkip("set INHOBOT_SIGNATURE_FIXTURE=<file> to emit the fixture")
        }
        let identity = DeviceIdentity.generate()
        let token = randomSecret()
        let fields = DeviceAuthFields(
            deviceId: identity.deviceId,
            clientId: GatewayClientID.iosApp.rawValue,
            clientMode: GatewayClientMode.ui.rawValue,
            role: "operator",
            scopes: OperatorScope.phase1,
            signedAtMs: 1_766_000_000_123,
            token: token,
            nonce: UUID().uuidString.lowercased(),
            platform: "ios",
            deviceFamily: "iPhone"
        )
        let proof = try identity.proof(for: fields)
        let fixture: [String: Any] = [
            "fields": [
                "deviceId": fields.deviceId,
                "clientId": fields.clientId,
                "clientMode": fields.clientMode,
                "role": fields.role,
                "scopes": fields.scopes,
                "signedAtMs": fields.signedAtMs,
                "token": token,
                "nonce": fields.nonce,
                "platform": fields.platform ?? "",
                "deviceFamily": fields.deviceFamily ?? "",
            ],
            "swiftPayload": DeviceAuthPayload.v3(fields),
            "device": [
                "id": proof.id,
                "publicKey": proof.publicKey,
                "signature": proof.signature,
                "signedAt": proof.signedAt,
                "nonce": proof.nonce,
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: fixture, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: path))
    }
}
