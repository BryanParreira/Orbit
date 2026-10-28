import Foundation
import LocalAuthentication

/// Asks macOS to confirm it is the Mac's owner (Touch ID, Apple Watch or password) before
/// something sensitive happens. Orbit never sees the fingerprint or password.
enum DeviceAuthentication {
    struct Unavailable: LocalizedError {
        var errorDescription: String? {
            "This Mac has no password or Touch ID set up, so Orbit can't ask for authentication. Set one in System Settings, or turn off “Require authentication to start” for this machine."
        }
    }

    /// Returns when the user is confirmed. Throws `CancellationError` when they decline.
    @MainActor
    static func authenticate(reason: String) async throws {
        let context = LAContext()
        var availability: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &availability) else {
            // fail closed: a machine that asks for a lock never starts without one
            throw Unavailable()
        }
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else {
                throw CancellationError()
            }
        } catch let error as LAError where [.userCancel, .systemCancel, .appCancel, .authenticationFailed].contains(error.code) {
            throw CancellationError()
        }
    }
}
