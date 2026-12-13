import CoreVideo
import Foundation
import NotchWhoContract

/// Pixel buffers cross exactly one queue hop and are never retained beyond analysis.
struct FrameBox: @unchecked Sendable { let buffer: CVPixelBuffer }

/// Runs ONE verification session off the main thread:
/// FrameSource → FaceAnalyzer → liveness + embedding providers → evidence →
/// look-direction challenge → fresh confirmation evidence → `VerificationPolicy`.
///
/// Identity is decided only on evidence captured AFTER a passed challenge, and every
/// single-face observation from the last pre-challenge frame to the deciding frame must
/// continue one tracked face (`FaceContinuity`). So the face that matches is the same
/// continuous face that answered the challenge, not a spoof swapped in around it.
///
/// Phases are deduplicated and emitted only on semantic changes, never per frame.
/// `.recognized` / `.welcome` are emitted only after the policy returns `.match`, and at
/// most once per session. Every exit stops the camera and releases the model providers.
/// All mutable state lives on `queue`; `FrameProcessor` keeps at most one frame in flight.
final class NotchWhoEngine: @unchecked Sendable {
    enum Outcome: Equatable, Sendable { case matched, fallback, timeout, poorLighting, cameraUnavailable }

    private enum Mode { case ready, collecting, challenging, confirming, holding, finished }

    private let queue = DispatchQueue(label: "dev.fnsh.notchwho.engine", qos: .userInitiated)
    private let configuration: NotchWhoConfiguration
    private let template: BiometricTemplate
    private let catalog: any ModelCatalog
    private let maxRetries: Int
    private let source: any FrameSource
    private let gate: FrameProcessor
    private let makeChallenge: @Sendable () -> any LivenessChallenging
    private let makePolicy: @Sendable (ModelCalibration, any FaceMatchingProvider, UUID, TimeInterval) -> any VerificationDeciding

    // Session state (queue only).
    private var mode = Mode.ready
    private var analyzer: (any FaceAnalyzing)?
    private var embedder: (any FaceEmbeddingProvider)?
    private var liveness: (any LivenessProvider)?
    private var calibration: ModelCalibration?
    private var embeddingInput: PreprocessingConfiguration?
    private var livenessInput: PreprocessingConfiguration?
    private var onPhase: (@Sendable (NotchWhoPhase) -> Void)?
    private var onFinish: (@Sendable (Outcome) -> Void)?
    private var lastPhase: NotchWhoPhase?
    private var timer: DispatchSourceTimer?
    private var cameraStarted = false
    private var retriesUsed = 0

    // Attempt state (reset for every retry).
    private var attemptID = UUID()
    private var attemptStart: TimeInterval?
    private var latest: TimeInterval = 0
    private var evidence: [VerificationPolicy.Evidence] = []
    private var challenge: (any LivenessChallenging)?
    private var challengeOutcome = ChallengeOutcome.pending
    /// Last single-face sample of the challenge/confirmation chain (nil before the challenge).
    private var track: FaceSample?
    /// Policy window start for the confirmation evidence.
    private var confirmStart: TimeInterval?
    private var frames = 0, darkFrames = 0, darkStreak = 0, missingStreak = 0

    init(configuration: NotchWhoConfiguration, template: BiometricTemplate, catalog: any ModelCatalog,
         maxRetries: Int, source: any FrameSource, analyzer: any FaceAnalyzing, gate: FrameProcessor,
         makeChallenge: @escaping @Sendable () -> any LivenessChallenging,
         makePolicy: @escaping @Sendable (ModelCalibration, any FaceMatchingProvider, UUID, TimeInterval) -> any VerificationDeciding) {
        self.configuration = configuration
        self.template = template
        self.catalog = catalog
        self.maxRetries = max(0, maxRetries)
        self.source = source
        self.analyzer = analyzer
        self.gate = gate
        self.makeChallenge = makeChallenge
        self.makePolicy = makePolicy
    }

    /// Callbacks arrive on the engine queue. `onFinish` runs after the camera has stopped.
    func start(onPhase: @escaping @Sendable (NotchWhoPhase) -> Void, onFinish: @escaping @Sendable (Outcome) -> Void) {
        queue.async { [self] in
            guard mode == .ready else { return }
            self.onPhase = onPhase
            self.onFinish = onFinish
            // Fail closed before any camera use when models or calibration are missing.
            guard catalog.isReady, let calibration = catalog.calibration,
                  let embedding = catalog.embeddingConfiguration, let live = catalog.livenessConfiguration else {
                return finish(.authenticationFallback, .fallback)
            }
            emit(.initializing)
            do {
                // Lazily loads the Core ML models, off the main thread.
                embedder = try catalog.embeddingProvider()
                liveness = try catalog.livenessProvider()
            } catch {
                return finish(.authenticationFallback, .fallback)
            }
            self.calibration = calibration
            embeddingInput = embedding.preprocessing
            livenessInput = live.preprocessing
            beginAttempt()
            cameraStarted = true
            source.start(onFrame: { [weak self] buffer, timestamp in
                self?.receive(FrameBox(buffer: buffer), at: timestamp)
            }, onEvent: { [weak self] event in
                guard let self else { return }
                queue.async { self.handle(event) }
            })
        }
    }

    /// Cancels without reporting an outcome. Completion runs after the camera stopped.
    func stop(completion: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            mode = .finished
            onPhase = nil
            onFinish = nil
            release(then: completion)
        }
    }

    /// Test seam: waits until work already queued on the engine has run.
    func drain() { queue.sync {} }

    // MARK: - Frames

    /// Called on the source's queue. Drops frames while one is in flight or too soon.
    private func receive(_ frame: FrameBox, at timestamp: TimeInterval) {
        switch gate.admit(at: timestamp) {
        case .skip: return
        case .stop: queue.async { [self] in finish(.cameraUnavailable, .cameraUnavailable) }
        case .accept:
            queue.async { [self] in
                defer { gate.complete() }
                autoreleasepool { process(frame.buffer, at: timestamp) }
            }
        }
    }

    private func process(_ buffer: CVPixelBuffer, at timestamp: TimeInterval) {
        guard mode == .collecting || mode == .challenging || mode == .confirming, let analyzer, let embedder, let liveness,
              timestamp.isFinite, timestamp > latest else { return }
        latest = timestamp
        if attemptStart == nil { attemptStart = timestamp }
        frames += 1
        let analysis: FaceAnalysis
        do {
            // Crops only for the models in use; the challenge needs pose, not crops.
            let challenging = mode == .challenging
            analysis = try analyzer.analyze(buffer, at: timestamp,
                                            embedding: challenging ? nil : embeddingInput,
                                            liveness: challenging ? nil : livenessInput)
        } catch {
            return finish(.authenticationFallback, .fallback)
        }
        if mode == .challenging || mode == .confirming, !continuesTrack(analysis.sample) {
            // Broken chain: a different or swapped face. Never decide across it.
            return mode == .challenging ? concludeChallenge(.failed) : attemptFailed()
        }
        if mode == .challenging { return observeChallenge(analysis.sample) }

        switch analysis.verdict {
        case .noFace:
            darkStreak = 0
            missingStreak += 1
            if evidence.isEmpty || missingStreak >= configuration.lostFaceFrames { emit(.searching) }
        case .tooDark:
            missingStreak = 0
            darkFrames += 1
            darkStreak += 1
            if darkStreak >= configuration.poorLightingFrames { emit(.poorLighting) }
        case .usable:
            darkStreak = 0
            missingStreak = 0
            guard let aligned = analysis.alignedFace, let crop = analysis.livenessCrop else {
                if evidence.isEmpty { emit(.faceDetected) }
                return
            }
            do {
                let score = try liveness.score(for: crop, timestamp: timestamp)
                let vector = try embedder.embedding(for: aligned)
                collect(.init(sessionID: attemptID, embedding: vector, livenessScore: score,
                              timestamp: timestamp, sample: analysis.sample))
            } catch {
                return finish(.authenticationFallback, .fallback)
            }
        default:
            // A face, but not usable (angle, blur, size, occlusion, extra faces).
            darkStreak = 0
            missingStreak = 0
            if evidence.isEmpty { emit(.faceDetected) }
        }
    }

    private func collect(_ frame: VerificationPolicy.Evidence) {
        // Liveness checks continuity between consecutive evidence: keep one unbroken run.
        if let last = evidence.last, frame.timestamp - last.timestamp > FaceContinuity.maximumGap { evidence.removeAll() }
        evidence.append(frame)
        if evidence.count > configuration.maximumEvidence { evidence.removeFirst(evidence.count - configuration.maximumEvidence) }
        emit(evidence.count == 1 && mode == .collecting ? .faceDetected : .verifying)
        guard evidence.count >= configuration.minimumEvidence else { return }
        switch decide() {
        case .match: succeed()
        case .noMatch: attemptFailed()
        case .nativeFallback: finish(.authenticationFallback, .fallback)
        case .insufficientEvidence:
            if challenge == nil, evidence.count >= configuration.challengeAfterEvidence { beginChallenge() }
        }
    }

    private func decide() -> VerificationPolicy.Decision {
        guard let calibration, let start = confirmStart ?? attemptStart else { return .nativeFallback }
        let policy = makePolicy(calibration, catalog.matcher, attemptID, start)
        return policy.decide(template: template, evidence: evidence, challenge: challengeOutcome, evaluatedAt: latest)
    }

    // MARK: - Challenge

    private func beginChallenge() {
        // Anchor the chain on the newest evidence frame; the challenge checks continuity from it.
        guard let anchor = evidence.last?.sample else { return attemptFailed() }
        track = anchor
        var next = makeChallenge()
        let direction = next.begin(at: latest, anchor: anchor)
        challenge = next
        challengeOutcome = .pending
        mode = .challenging
        // The challenge replaces the remaining attempt window (policy allows 5 s + 3.5 s).
        schedule(configuration.challengeTimeout) { [weak self] in self?.challengeExpired() }
        emit(.livenessChallenge(direction))
    }

    private func observeChallenge(_ sample: FaceSample) {
        guard var current = challenge else { return }
        var outcome = current.observe(sample)
        challenge = current
        if outcome == .pending, sample.timestamp > current.deadline { outcome = .failed }
        guard outcome != .pending else { return }
        concludeChallenge(outcome)
    }

    private func challengeExpired() {
        guard mode == .challenging else { return }
        concludeChallenge(.failed)
    }

    private func concludeChallenge(_ outcome: ChallengeOutcome) {
        challengeOutcome = outcome
        emit(.verifying)
        if outcome == .passed { return beginConfirmation() }
        mode = .collecting
        switch decide() {
        case .match: succeed()
        case .nativeFallback: finish(.authenticationFallback, .fallback)
        case .noMatch, .insufficientEvidence: attemptFailed()
        }
    }

    /// After a passed challenge, identity and passive liveness are re-collected from scratch
    /// on frames continuous with the challenge; pre-challenge evidence is discarded.
    private func beginConfirmation() {
        mode = .confirming
        evidence.removeAll()
        confirmStart = latest
        schedule(configuration.confirmTimeout) { [weak self] in self?.attemptTimedOut() }
    }

    /// True when `sample` has no face (the gap is judged at the next face) or continues
    /// the tracked face; false for extra faces, jumps, or long gaps.
    private func continuesTrack(_ sample: FaceSample) -> Bool {
        guard sample.faceCount > 0 else { return true }
        guard sample.faceCount == 1, let track, FaceContinuity.isPlausible(from: track, to: sample) else { return false }
        self.track = sample
        return true
    }

    // MARK: - Attempts and outcomes

    private func beginAttempt() {
        attemptID = UUID()
        attemptStart = nil
        evidence.removeAll()
        challenge = nil
        challengeOutcome = .pending
        track = nil
        confirmStart = nil
        frames = 0; darkFrames = 0; darkStreak = 0; missingStreak = 0
        mode = .collecting
        emit(.searching)
        schedule(configuration.verifyTimeout) { [weak self] in self?.attemptTimedOut() }
    }

    private func attemptTimedOut() {
        guard mode == .collecting || mode == .challenging || mode == .confirming else { return }
        if !evidence.isEmpty || mode == .confirming { return attemptFailed() }   // someone was there: count it as a miss
        let dark = darkFrames > 0 && darkFrames * 2 >= frames
        finish(dark ? .poorLighting : .timeout, dark ? .poorLighting : .timeout)
    }

    private func attemptFailed() {
        guard retriesUsed < maxRetries else {
            mode = .holding
            emit(.unrecognized)
            releaseCamera()
            return schedule(configuration.unrecognizedHold) { [weak self] in
                self?.finish(.authenticationFallback, .fallback)
            }
        }
        retriesUsed += 1
        mode = .holding
        emit(.unrecognized)
        schedule(configuration.unrecognizedHold) { [weak self] in
            guard let self, mode == .holding else { return }
            emit(.retry)
            schedule(configuration.retryHold) { [weak self] in
                guard let self, mode == .holding else { return }
                beginAttempt()
            }
        }
    }

    /// The success sequence runs once: recognized → welcome, camera already off.
    private func succeed() {
        mode = .holding
        emit(.recognized)
        releaseCamera()
        schedule(configuration.recognizedHold) { [weak self] in
            guard let self, mode == .holding else { return }
            emit(.welcome)
            schedule(configuration.welcomeHold) { [weak self] in self?.finish(nil, .matched) }
        }
    }

    /// Terminal: emits `phase` (if any), releases everything, then reports `outcome`.
    private func finish(_ phase: NotchWhoPhase?, _ outcome: Outcome) {
        guard mode != .finished else { return }
        mode = .finished
        if let phase { emit(phase) }
        let report = onFinish
        onPhase = nil
        onFinish = nil
        release { report?(outcome) }
    }

    // MARK: - Resources

    private func emit(_ phase: NotchWhoPhase) {
        guard phase != lastPhase else { return }
        lastPhase = phase
        onPhase?(phase)
    }

    private func schedule(_ delay: TimeInterval, _ work: @escaping () -> Void) {
        timer?.cancel()
        let next = DispatchSource.makeTimerSource(queue: queue)
        next.schedule(deadline: .now() + max(0, delay))
        next.setEventHandler(handler: work)
        timer = next
        next.resume()
    }

    private func handle(_ event: CameraEvent) {
        guard mode != .finished, mode != .ready else { return }
        switch event {
        case .started: break
        case .unavailable, .interrupted:
            // After a match the camera is already off; an interruption changes nothing.
            if lastPhase == .recognized || lastPhase == .welcome { return }
            finish(.cameraUnavailable, .cameraUnavailable)
        }
    }

    /// Stops the camera and drops the models; the session may keep presenting.
    private func releaseCamera() {
        dropModels()
        guard cameraStarted else { return }
        cameraStarted = false
        source.stop {}
    }

    private func release(then completion: @escaping @Sendable () -> Void) {
        timer?.cancel()
        timer = nil
        dropModels()
        cameraStarted = false
        // Stops are serial on the source's queue, so this completes only after any
        // earlier stop has finished tearing the session down.
        source.stop(completion: completion)
    }

    private func dropModels() {
        embedder = nil
        liveness = nil
        analyzer = nil
        challenge = nil
        track = nil
        evidence.removeAll()
    }
}
