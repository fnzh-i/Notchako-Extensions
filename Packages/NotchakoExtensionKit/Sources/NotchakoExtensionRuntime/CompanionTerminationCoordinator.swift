import Foundation
import NotchakoExtensionKit

/// Coordinates shutdown without entering AppKit's nested termination loop from
/// a Swift MainActor task. An internally requested quit first waits for service
/// cleanup, then invokes the platform termination callback on the main queue.
/// An external AppKit quit can still return terminateLater and receive a reply.
@MainActor
public final class CompanionTerminationCoordinator {
    private enum State: Equatable { case running, preparing, prepared }

    private var state: State = .running
    private var awaitingExternalReply = false
    private let prepare: @MainActor (ExtensionGoodbye.Reason) async -> Void
    private let terminate: @MainActor () -> Void
    private let reply: @MainActor () -> Void

    public init(prepare: @escaping @MainActor (ExtensionGoodbye.Reason) async -> Void,
                terminate: @escaping @MainActor () -> Void,
                reply: @escaping @MainActor () -> Void) {
        self.prepare = prepare
        self.terminate = terminate
        self.reply = reply
    }

    public var isTerminating: Bool { state != .running }

    /// Internal service, signal or UI callback. Returns without invoking
    /// NSApplication.terminate while the current actor job is still executing.
    public func requestQuit(reason: ExtensionGoodbye.Reason = .shutdown) {
        begin(reason: reason)
    }

    /// Called from applicationShouldTerminate. True means all work is done and
    /// the delegate can return terminateNow. Otherwise return terminateLater.
    public func applicationShouldTerminate() -> Bool {
        if state == .prepared { return true }
        awaitingExternalReply = true
        begin(reason: .shutdown)
        return false
    }

    private func begin(reason: ExtensionGoodbye.Reason) {
        guard state == .running else { return }
        state = .preparing
        Task { @MainActor [self] in
            await prepare(reason)
            state = .prepared
            // Leave the Swift async job completely before entering AppKit.
            DispatchQueue.main.async { [self] in
                if awaitingExternalReply {
                    awaitingExternalReply = false
                    reply()
                } else {
                    terminate()
                }
            }
        }
    }
}
