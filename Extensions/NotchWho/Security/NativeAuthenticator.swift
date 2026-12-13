import Foundation
import LocalAuthentication

/// Native authentication authorizes only app operations, never macOS session unlock.
/// No password, biometric sample, or reusable Boolean authorization is exposed.
@MainActor
public final class NativeAuthenticator {
    private let makeContext: () -> LAContext
    private var requestID: UUID?
    private var context: LAContext?
    private var continuation: CheckedContinuation<Void, Error>?

    public init() { makeContext = { LAContext() } }

    /// Test seam is internal; release clients always receive a real LAContext.
    init(contextFactory: @escaping () -> LAContext) { makeContext = contextFactory }

    public func authenticate(reason: String) async throws {
        try await withAuthorization(reason: reason) { _ in () }
    }

    public func invalidate() {
        requestID = nil
        let pending = continuation
        continuation = nil
        context?.invalidate()
        context = nil
        pending?.resume(throwing: CancellationError())
    }

    /// Internal synchronous scope keeps an actual fresh LAContext bound to the
    /// sensitive Keychain operation. Callers cannot pass a forged success flag.
    func withAuthorization<T>(reason: String, perform: (LAContext) throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              reason.utf8.count <= 256 else { throw NativeAuthenticationError.invalidReason }
        invalidate()
        let id = UUID()
        let fresh = makeContext()
        fresh.touchIDAuthenticationAllowableReuseDuration = 0
        var evaluationError: NSError?
        guard fresh.canEvaluatePolicy(.deviceOwnerAuthentication, error: &evaluationError) else {
            fresh.invalidate()
            throw evaluationError ?? NativeAuthenticationError.unavailable
        }
        requestID = id
        context = fresh
        defer {
            fresh.invalidate()
            if requestID == id { requestID = nil; context = nil }
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (pending: CheckedContinuation<Void, Error>) in
                continuation = pending
                fresh.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] success, error in
                    Task { @MainActor [weak self] in
                        guard let self, self.requestID == id, let pending = self.continuation else { return }
                        self.continuation = nil
                        if success { pending.resume() }
                        else { pending.resume(throwing: error ?? NativeAuthenticationError.failed) }
                    }
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                guard self?.requestID == id else { return }
                self?.invalidate()
            }
        }
        try Task.checkCancellation()
        guard requestID == id else { throw CancellationError() }
        // A Keychain policy mismatch fails instead of presenting a second dialog.
        fresh.interactionNotAllowed = true
        return try perform(fresh)
    }
}

public enum NativeAuthenticationError: Error, LocalizedError {
    case unavailable, failed, invalidReason
    public var errorDescription: String? {
        switch self {
        case .unavailable: "Native authentication is unavailable."
        case .failed: "Please authenticate manually."
        case .invalidReason: "An authentication reason is required."
        }
    }
}
