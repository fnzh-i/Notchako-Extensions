import Foundation
import NotchakoExtensionKit
import NotchWhoContract

// The notch side of a session: one recognition activity per session, its
// phases, its renewals and its end. Without a host nothing is sent; the session
// still runs and the companion's own window shows it.
extension NotchWhoService {
    func phaseChanged(_ phase: NotchWhoPhase) {
        guard !stopped else { return }
        if phase == .idle {
            hostStartedTest = false
            endActivity()
        } else {
            cancelResultHold()
            if server?.isHostConnected == true {
                let isFirst = activity == nil
                let id = activity ?? beginActivity()
                // The first phase must not be merged into an older, unsent one, or
                // it could arrive before its own activity.
                sendEvent(NotchWhoPhaseEvent(activity: id, phase: phase), replaceable: !isFirst)
            }
            // Results stay a moment, then leave the notch even if the engine keeps them.
            if !phase.isActive { scheduleResultHold() }
        }
        publishStatus()
        evaluateLifetime()
    }

    @discardableResult
    private func beginActivity() -> UUID {
        let id = UUID()
        activity = id
        sendEvent(activityRequest(id), replaceable: false)
        let clock = clock
        renewal = Task { @MainActor [weak self] in
            while true {
                do { try await clock.sleep(for: Self.activityRenewalInterval) } catch { return }
                guard let self, !Task.isCancelled, self.activity == id else { return }
                self.sendEvent(self.activityRequest(id), replaceable: false)
            }
        }
        return id
    }

    private func activityRequest(_ id: UUID) -> ExtensionActivityRequest {
        ExtensionActivityRequest(id: id, kind: .recognition, priority: .urgent, timeToLive: Self.activityTimeToLive)
    }

    /// Ends the current activity: the idle phase first, then the end itself.
    func endActivity() {
        cancelResultHold()
        guard let id = activity else { return }
        dropActivity()
        sendEvent(NotchWhoPhaseEvent(activity: id, phase: .idle), replaceable: false)
        sendEvent(ExtensionActivityEnd(id: id), replaceable: false)
    }

    private func scheduleResultHold() {
        resultHoldTimer?.cancel()
        let clock = clock
        resultHoldTimer = Task { @MainActor [weak self] in
            do { try await clock.sleep(for: Self.resultHold) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.resultHoldEnded()
        }
    }

    private func resultHoldEnded() {
        resultHoldTimer = nil
        let phase = engine.phase
        guard phase != .idle, !phase.isActive else { return }
        // The engine is still holding its own result (welcome); look again later.
        if engine.isBusy { return scheduleResultHold() }
        hostStartedTest = false
        endActivity()
        publishStatus()
        evaluateLifetime()
    }
}
