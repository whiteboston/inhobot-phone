import Foundation
import LocalAuthentication
import Observation

/// Holds the `LAContext` that passed the open gate so Keychain reads (which
/// happen inside the Gateway client actor) reuse it instead of prompting again.
final class AuthContextHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var context: LAContext?

    var current: LAContext? {
        lock.lock()
        defer { lock.unlock() }
        return context
    }

    func replace(with newContext: LAContext?) {
        lock.lock()
        let old = context
        context = newContext
        lock.unlock()
        old?.invalidate()
    }
}

/// Face ID / passcode gate shown when the app starts and when it returns from the
/// background after the "Ask for Face ID" window (Settings) has run out.
@MainActor
@Observable
final class BiometricGate {
    private(set) var isLocked = true
    private(set) var isEvaluating = false
    private(set) var lastError: String?

    @ObservationIgnored let contextHolder = AuthContextHolder()

    var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Passcode"
        }
    }

    /// Face ID with passcode fallback (`.deviceOwnerAuthentication`).
    func unlock() async -> Bool {
        guard isLocked, !isEvaluating else { return !isLocked }
        isEvaluating = true
        defer { isEvaluating = false }

        #if DEBUG && targetEnvironment(simulator)
        // For simulator screenshots of mock mode only (no Face ID there):
        // `xcrun simctl launch <device> app.inhobot.phone -SimulatorSkipsLock`.
        // Never compiled into a device or release build, never in live mode.
        if ProcessInfo.processInfo.arguments.contains("-SimulatorSkipsLock"), AppSettings.load().mode == .mock {
            isLocked = false
            return true
        }
        #endif

        let context = LAContext()
        context.localizedCancelTitle = "Cancel"
        var policyError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else {
            lastError = "This iPhone needs a passcode and Face ID to protect the Gateway key. (\(policyError?.localizedDescription ?? "unavailable"))"
            return false
        }
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock InhoBot")
            guard ok else { return false }
            contextHolder.replace(with: context)
            lastError = nil
            isLocked = false
            return true
        } catch let error as LAError where error.code == .userCancel || error.code == .appCancel || error.code == .systemCancel {
            lastError = nil
            return false
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func lock() {
        contextHolder.replace(with: nil)
        isLocked = true
    }
}
