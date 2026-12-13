import Foundation
import NotchakoExtensionKit
import os

/// Everything the host knows about one approved extension.
public struct ExtensionRecord: Equatable, Sendable, Identifiable {
    public let descriptor: ExtensionDescriptor
    /// The facts. The state shown anywhere is always `lifecycle.state`.
    public var lifecycle: ExtensionLifecycle
    public var location: URL?
    /// Last manifest read from disk or received in a welcome. Display only.
    public var manifest: ExtensionManifest?
    /// Last status report from the companion.
    public var status: ExtensionStatusReport?
    /// Permission states from the last status report.
    public var permissions: [ExtensionPermission: ExtensionPermissionStatus]
    public var lastError: ExtensionError?

    public init(descriptor: ExtensionDescriptor) {
        self.descriptor = descriptor
        lifecycle = ExtensionLifecycle()
        permissions = [:]
    }

    public var id: ExtensionIdentifier { descriptor.id }
    public var state: ExtensionLifecycleState { lifecycle.state }
}

/// The host's thread-safe store of approved extensions and their facts.
///
/// Every mutation names a fact; the state is derived. Observers get a stream
/// of snapshots that always ends on the latest one.
public final class ExtensionRegistry: Sendable {
    /// One change: which extension changed, and all records after it.
    public struct Change: Equatable, Sendable {
        public var changed: ExtensionIdentifier
        public var records: [ExtensionRecord]
    }

    private struct State {
        var order: [ExtensionIdentifier]
        var records: [ExtensionIdentifier: ExtensionRecord]
        var observers: [UUID: AsyncStream<Change>.Continuation] = [:]
    }

    private let state: OSAllocatedUnfairLock<State>

    /// Descriptors with a duplicate identifier are ignored after the first.
    public init(descriptors: [ExtensionDescriptor]) {
        var order: [ExtensionIdentifier] = []
        var records: [ExtensionIdentifier: ExtensionRecord] = [:]
        for descriptor in descriptors where records[descriptor.id] == nil {
            order.append(descriptor.id)
            records[descriptor.id] = ExtensionRecord(descriptor: descriptor)
        }
        state = OSAllocatedUnfairLock(initialState: State(order: order, records: records))
    }

    public var descriptors: [ExtensionDescriptor] { snapshot().map(\.descriptor) }

    public func snapshot() -> [ExtensionRecord] {
        state.withLock { state in state.order.compactMap { state.records[$0] } }
    }

    public func record(for id: ExtensionIdentifier) -> ExtensionRecord? {
        state.withLock { $0.records[id] }
    }

    public func state(of id: ExtensionIdentifier) -> ExtensionLifecycleState? { record(for: id)?.state }

    /// Snapshots after every change, starting with the current one. Only the
    /// newest snapshot is kept for a slow observer, so memory stays flat.
    public func changes() -> AsyncStream<Change> {
        let (stream, continuation) = AsyncStream<Change>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let key = UUID()
        state.withLock { state in
            state.observers[key] = continuation
            if let first = state.order.first {
                continuation.yield(Change(changed: first, records: state.order.compactMap { state.records[$0] }))
            }
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.observers.removeValue(forKey: key) }
        }
        return stream
    }

    // MARK: Mutations

    /// Applies any change to one record. Unknown identifiers are ignored.
    public func update(_ id: ExtensionIdentifier, _ body: @Sendable (inout ExtensionRecord) -> Void) {
        state.withLock { state in
            guard var record = state.records[id] else { return }
            let before = record
            body(&record)
            guard record != before else { return }
            state.records[id] = record
            let change = Change(changed: id, records: state.order.compactMap { state.records[$0] })
            for observer in state.observers.values { observer.yield(change) }
        }
    }

    /// Discovery found the app and trusted it.
    public func setDiscovered(_ id: ExtensionIdentifier, _ discovery: ExtensionDiscoveryRecord) {
        update(id) { record in
            // A different build replaced the old one: its old report no longer applies.
            if record.manifest?.version != discovery.manifest.version || record.location != discovery.location {
                record.lifecycle.report = nil
                record.status = nil
                record.permissions = [:]
            }
            record.lifecycle.installation = .present
            record.lifecycle.compatibility = discovery.compatibility
            record.location = discovery.location
            record.manifest = discovery.manifest
            // A process in the app's place on its socket is not about the app on
            // disk; that failure stays until a connection succeeds.
            if record.lastError == .notInstalled
                || (record.lastError?.isTrustFailure == true && record.lastError != .untrusted(.unexpectedPeer)) {
                record.lastError = nil
            }
        }
    }

    /// Nothing with the approved bundle identifier is installed.
    public func setNotInstalled(_ id: ExtensionIdentifier) {
        update(id) { record in
            record.lifecycle = ExtensionLifecycle(preference: record.lifecycle.preference)
            record.location = nil
            record.manifest = nil
            record.status = nil
            record.permissions = [:]
            record.lastError = nil
        }
    }

    /// The app was found but its signature was not accepted.
    public func setUntrusted(_ id: ExtensionIdentifier, _ failure: ExtensionError.TrustFailure, location: URL? = nil) {
        update(id) { record in
            record.lifecycle.installation = .untrusted
            record.lifecycle.link = .idle
            if let location { record.location = location }
            record.lastError = .untrusted(failure)
        }
    }

    /// Records the outcome of a discovery run, whichever way it went.
    public func applyDiscovery(_ id: ExtensionIdentifier, _ result: Result<ExtensionDiscoveryRecord, ExtensionError>) {
        switch result {
        case .success(let discovery): setDiscovered(id, discovery)
        case .failure(.notInstalled): setNotInstalled(id)
        case .failure(.untrusted(let failure)): setUntrusted(id, failure)
        case .failure(let error): setFailure(id, error)
        }
    }

    public func setCompatibility(_ id: ExtensionIdentifier, _ compatibility: ExtensionCompatibility) {
        update(id) { $0.lifecycle.compatibility = compatibility }
    }

    public func setPreference(_ id: ExtensionIdentifier, _ preference: ExtensionLifecycle.Preference) {
        update(id) { $0.lifecycle.preference = preference }
    }

    public func setLink(_ id: ExtensionIdentifier, _ link: ExtensionLifecycle.Link) {
        update(id) { $0.lifecycle.link = link }
    }

    /// A status report from the companion (welcome or `kit.status`).
    public func setStatus(_ id: ExtensionIdentifier, _ report: ExtensionStatusReport) {
        update(id) { record in
            record.status = report
            record.lifecycle.report = report.state
            var permissions: [ExtensionPermission: ExtensionPermissionStatus] = [:]
            for (name, status) in report.permissions { permissions[ExtensionPermission(rawValue: name)] = status }
            record.permissions = permissions
        }
    }

    /// The manifest from a welcome. Display only.
    public func setManifest(_ id: ExtensionIdentifier, _ manifest: ExtensionManifest) {
        update(id) { $0.manifest = manifest }
    }

    /// A host-side failure (launch, handshake, timeout) that needs attention.
    public func setFailure(_ id: ExtensionIdentifier, _ error: ExtensionError) {
        update(id) { record in
            record.lifecycle.hasFailure = true
            record.lastError = error
        }
    }

    /// Remembers an error for the troubleshooting line without marking a failure.
    public func setLastError(_ id: ExtensionIdentifier, _ error: ExtensionError?) {
        update(id) { $0.lastError = error }
    }

    public func clearFailure(_ id: ExtensionIdentifier) {
        update(id) { record in
            record.lifecycle.hasFailure = false
            record.lastError = nil
        }
    }
}

extension ExtensionError {
    var isTrustFailure: Bool {
        if case .untrusted = self { return true }
        return false
    }
}
