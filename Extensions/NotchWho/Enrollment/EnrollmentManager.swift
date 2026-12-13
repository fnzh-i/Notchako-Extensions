import AVFoundation
import CoreVideo
import Foundation
import NotchWhoContract

/// Guided capture worker: accepts only usable, single-face frames in the requested pose
/// whose passive liveness passes the calibrated threshold, and keeps only their
/// L2-normalised embeddings (never images). Progress is the real accepted count.
/// All state lives on `queue`; `FrameProcessor` keeps at most one frame in flight.
final class EnrollmentCapture: @unchecked Sendable {
    struct Progress: Equatable, Sendable {
        let accepted: Int
        let pose: LookDirection?
    }

    enum Result: Sendable {
        case captured([[Float]])
        case failed(String)
    }

    private let queue = DispatchQueue(label: "dev.fnsh.notchwho.enrollment", qos: .userInitiated)
    private let configuration: NotchWhoConfiguration
    private let catalog: any ModelCatalog
    private let source: any FrameSource
    private let gate: FrameProcessor

    private var analyzer: (any FaceAnalyzing)?
    private var embedder: (any FaceEmbeddingProvider)?
    private var liveness: (any LivenessProvider)?
    private var livenessThreshold: Float = 1
    private var embeddingInput: PreprocessingConfiguration?
    private var livenessInput: PreprocessingConfiguration?
    private var onProgress: (@Sendable (Progress) -> Void)?
    private var onFinish: (@Sendable (Result) -> Void)?
    private var timer: DispatchSourceTimer?
    private var active = false
    private var finished = false
    private var embeddings: [[Float]] = []
    private var poseIndex = 0
    private var poseAccepted = 0
    private var latest: TimeInterval = 0

    init(configuration: NotchWhoConfiguration, catalog: any ModelCatalog, source: any FrameSource,
         analyzer: any FaceAnalyzing, gate: FrameProcessor) {
        self.configuration = configuration
        self.catalog = catalog
        self.source = source
        self.analyzer = analyzer
        self.gate = gate
    }

    func start(onProgress: @escaping @Sendable (Progress) -> Void, onFinish: @escaping @Sendable (Result) -> Void) {
        queue.async { [self] in
            guard !finished, !active else { return }
            self.onProgress = onProgress
            self.onFinish = onFinish
            guard catalog.isReady, let calibration = catalog.calibration,
                  let embedding = catalog.embeddingConfiguration, let live = catalog.livenessConfiguration else {
                return finish(.failed(catalog.statusMessage))
            }
            do {
                embedder = try catalog.embeddingProvider()
                liveness = try catalog.livenessProvider()
            } catch {
                return finish(.failed(String(localized: "The face models could not be loaded.")))
            }
            livenessThreshold = calibration.livenessThreshold
            embeddingInput = embedding.preprocessing
            livenessInput = live.preprocessing
            active = true
            let timeout = DispatchSource.makeTimerSource(queue: queue)
            timeout.schedule(deadline: .now() + configuration.enrollmentCaptureTimeout)
            timeout.setEventHandler { [weak self] in
                self?.finish(.failed(String(localized: "Setup timed out before enough clear views were captured. Try again in even light.")))
            }
            timer = timeout
            timeout.resume()
            onProgress(Progress(accepted: 0, pose: configuration.posePlan.first?.direction))
            source.start(onFrame: { [weak self] buffer, timestamp in
                self?.receive(FrameBox(buffer: buffer), at: timestamp)
            }, onEvent: { [weak self] event in
                guard let self else { return }
                queue.async {
                    if case .unavailable(let reason) = event { self.finish(.failed(reason)) }
                    if event == .interrupted { self.finish(.failed(String(localized: "The camera was interrupted."))) }
                }
            })
        }
    }

    /// Cancels without reporting. Completion runs after the camera stopped.
    func stop(completion: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            onProgress = nil
            onFinish = nil
            finished = true
            release(then: completion)
        }
    }

    /// Test seam: waits until work already queued has run.
    func drain() { queue.sync {} }

    private func receive(_ frame: FrameBox, at timestamp: TimeInterval) {
        switch gate.admit(at: timestamp) {
        case .skip: return
        case .stop:
            queue.async { [self] in finish(.failed(String(localized: "Setup paused because the Mac is too warm."))) }
        case .accept:
            queue.async { [self] in
                defer { gate.complete() }
                autoreleasepool { process(frame.buffer, at: timestamp) }
            }
        }
    }

    private func process(_ buffer: CVPixelBuffer, at timestamp: TimeInterval) {
        guard active, !finished, let analyzer, let embedder, let liveness,
              timestamp.isFinite, timestamp > latest, poseIndex < configuration.posePlan.count else { return }
        latest = timestamp
        let pose = configuration.posePlan[poseIndex]
        do {
            let analysis = try analyzer.analyze(buffer, at: timestamp, embedding: embeddingInput, liveness: livenessInput)
            guard analysis.verdict == .usable, analysis.sample.faceCount == 1,
                  let aligned = analysis.alignedFace, let crop = analysis.livenessCrop,
                  Self.matches(analysis.sample, pose: pose.direction, configuration: configuration) else { return }
            let score = try liveness.score(for: crop, timestamp: timestamp)
            guard score.isFinite, score >= livenessThreshold, score <= 1 else { return }
            let vector = try embedder.embedding(for: aligned)
            guard BiometricTemplate.isUnitNorm(vector) else { return }
            embeddings.append(vector)
        } catch {
            return finish(.failed(String(localized: "Face analysis failed. Nothing was saved.")))
        }
        poseAccepted += 1
        if poseAccepted >= pose.count { poseIndex += 1; poseAccepted = 0 }
        if embeddings.count >= configuration.enrollmentTarget || poseIndex >= configuration.posePlan.count {
            return finish(.captured(embeddings))
        }
        onProgress?(Progress(accepted: embeddings.count, pose: configuration.posePlan[poseIndex].direction))
    }

    /// Straight: near-frontal. Turned: a slight turn the requested way (same sign
    /// convention as `ChallengeManager`). Angles Vision did not report are not held against the user.
    static func matches(_ sample: FaceSample, pose: LookDirection?, configuration: NotchWhoConfiguration) -> Bool {
        let yaw = sample.yaw.map(ChallengeManager.degrees), pitch = sample.pitch.map(ChallengeManager.degrees)
        guard let pose else {
            return abs(yaw ?? 0) <= configuration.straightPoseDegrees && abs(pitch ?? 0) <= configuration.straightPoseDegrees
        }
        guard let yaw, let pitch else { return true }
        let moved = ChallengeManager.displacement(toward: pose, yaw: yaw, pitch: pitch)
        return configuration.turnedPoseDegrees.contains(moved.along) && abs(moved.across) <= configuration.straightPoseDegrees
    }

    private func finish(_ result: Result) {
        guard !finished else { return }
        finished = true
        let report = onFinish
        onProgress = nil
        onFinish = nil
        release { report?(result) }
    }

    private func release(then completion: @escaping @Sendable () -> Void) {
        active = false
        timer?.cancel()
        timer = nil
        analyzer = nil
        embedder = nil
        liveness = nil
        embeddings.removeAll()   // already handed over by value
        source.stop(completion: completion)
    }
}

/// Orchestrates setup and recalibration:
/// native auth → camera permission → guided capture → pruning → independent check on
/// fresh frames → encrypted save. The camera is off before and after every stage.
/// Models missing ⇒ fails immediately without touching the camera or prompting.
@MainActor
final class EnrollmentManager {
    enum Result: Equatable { case completed(BiometricTemplate), failed(String), cancelled }

    var onStep: (EnrollmentStep) -> Void = { _ in }
    var onProgress: (EnrollmentProgress) -> Void = { _ in }
    var onPreview: (AVCaptureSession?) -> Void = { _ in }
    /// Phases of the verification check (so the user sees the look-direction prompt).
    var onPhase: (NotchWhoPhase) -> Void = { _ in }

    private let configuration: NotchWhoConfiguration
    private let dependencies: NotchWhoDependencies
    private var generation = UUID()
    private var pending: CheckedContinuation<Stage, Never>?
    private var capture: EnrollmentCapture?
    private var verifier: NotchWhoEngine?
    /// The vault write, cancelled by `cancel()` so a late approval writes nothing.
    private var saving: Task<Void, Error>?
    private var stops: [Task<Void, Never>] = []
    private(set) var isRunning = false

    private enum Stage { case captured([[Float]]), verified(NotchWhoEngine.Outcome), failed(String), cancelled }

    init(configuration: NotchWhoConfiguration, dependencies: NotchWhoDependencies) {
        self.configuration = configuration
        self.dependencies = dependencies
    }

    var hasActiveResources: Bool { capture != nil || verifier != nil || !stops.isEmpty || pending != nil }

    func run(catalog: any ModelCatalog, replacing: Bool, captureIsAllowed: @escaping () -> Bool) async -> Result {
        guard !isRunning else { return .cancelled }
        isRunning = true
        defer { isRunning = false; onPreview(nil) }
        let token = generation
        let target = configuration.enrollmentTarget
        onProgress(EnrollmentProgress(accepted: 0, target: target))

        guard catalog.isReady, let calibration = catalog.calibration,
              let embedding = catalog.embeddingConfiguration, let live = catalog.livenessConfiguration else {
            return fail(catalog.statusMessage)
        }

        onStep(.authenticating)
        do {
            try await dependencies.authenticate(replacing
                ? String(localized: "Replace your NotchWho face profile.")
                : String(localized: "Set up NotchWho face recognition."))
        } catch {
            guard token == generation else { return .cancelled }
            return fail(String(localized: "Authentication did not complete. Nothing was changed."))
        }
        guard token == generation else { return .cancelled }

        onStep(.requestingCamera)
        let allowed = await dependencies.cameraPermission()
        guard token == generation else { return .cancelled }
        guard allowed else { return fail(String(localized: "Camera access is off. Allow it in System Settings › Privacy & Security › Camera.")) }
        guard captureIsAllowed() else { return fail(String(localized: "Close Notchako's mirror before setting up NotchWho.")) }
        await waitForStops()
        guard token == generation else { return .cancelled }

        // Guided capture.
        onStep(.capturing(configuration.posePlan.first?.direction))
        let captured: [[Float]]
        switch await captureStage(catalog: catalog, token: token) {
        case .captured(let vectors): captured = vectors
        case .failed(let reason): return fail(reason)
        case .cancelled, .verified: return .cancelled
        }
        guard token == generation else { return .cancelled }

        onStep(.processing)
        let pruned = Self.prune(captured, matcher: catalog.matcher, configuration: configuration)
        guard configuration.templateSize.contains(pruned.count),
              let template = try? BiometricTemplate(embeddingModel: embedding.version, livenessModel: live.version,
                                                    calibrationID: calibration.calibrationID,
                                                    matcherID: catalog.matcher.identifier,
                                                    embeddings: pruned, observationCount: captured.count) else {
            return fail(String(localized: "The captured views were not consistent enough. Try again in even light without glasses glare."))
        }

        // Independent check on fresh frames, before anything is written. A failed check
        // leaves any existing profile untouched and needs no extra prompt to undo.
        onStep(.verifying)
        guard captureIsAllowed() else { return fail(String(localized: "Close Notchako's mirror before setting up NotchWho.")) }
        switch await verifyStage(template: template, catalog: catalog, token: token) {
        case .verified(.matched): break
        case .verified(.cameraUnavailable): return fail(String(localized: "The camera became unavailable during the check."))
        case .verified: return fail(String(localized: "The check with fresh camera frames did not match. Your profile was not saved."))
        case .failed(let reason): return fail(reason)
        case .cancelled, .captured: return .cancelled
        }
        guard token == generation else { return .cancelled }

        let vault = dependencies.vault
        let reason = replacing
            ? String(localized: "Replace your NotchWho face profile.")
            : String(localized: "Save your NotchWho face profile.")
        let save = Task { try await vault.save(template, reason: reason) }
        saving = save
        defer { saving = nil }
        do {
            try await save.value
        } catch {
            guard token == generation else { return .cancelled }
            return fail(String(localized: "Your profile could not be saved. Nothing was changed."))
        }
        guard token == generation else { return .cancelled }
        onStep(.completed)
        return .completed(template)
    }

    /// Invalidates the run; any running camera stage is stopped.
    func cancel() {
        generation = UUID()
        saving?.cancel()
        saving = nil
        if let capture { shutDown(capture.stop) }
        if let verifier { shutDown(verifier.stop) }
        capture = nil
        verifier = nil
        onPreview(nil)
        let waiting = pending
        pending = nil
        waiting?.resume(returning: .cancelled)
    }

    /// Returns once every camera this manager started has fully stopped.
    func waitForStops() async {
        while !stops.isEmpty {
            let current = stops
            stops.removeAll()
            for task in current { await task.value }
        }
    }

    // MARK: - Stages

    private func captureStage(catalog: any ModelCatalog, token: UUID) async -> Stage {
        let source = dependencies.makeFrameSource(.balanced)
        let worker = EnrollmentCapture(configuration: configuration, catalog: catalog, source: source,
                                       analyzer: dependencies.makeAnalyzer(),
                                       gate: FrameProcessor(mode: .balanced, conditions: dependencies.frameConditions))
        capture = worker
        onPreview(dependencies.previewSession(source))
        let target = configuration.enrollmentTarget
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Stage, Never>) in
            pending = continuation
            worker.start(onProgress: { progress in
                DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in
                    guard let self, token == generation else { return }
                    onProgress(EnrollmentProgress(accepted: progress.accepted, target: target))
                    onStep(.capturing(progress.pose))
                } }
            }, onFinish: { result in
                DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in
                    switch result {
                    case .captured(let vectors): self?.resume(.captured(vectors), token: token)
                    case .failed(let reason): self?.resume(.failed(reason), token: token)
                    }
                } }
            })
        }
        if capture === worker { capture = nil }
        onPreview(nil)
        if case .captured(let vectors) = result { onProgress(EnrollmentProgress(accepted: min(vectors.count, target), target: target)) }
        return result
    }

    private func verifyStage(template: BiometricTemplate, catalog: any ModelCatalog, token: UUID) async -> Stage {
        let source = dependencies.makeFrameSource(.balanced)
        let engine = NotchWhoEngine(configuration: configuration.withoutPresentationHolds, template: template,
                                    catalog: catalog, maxRetries: 0, source: source,
                                    analyzer: dependencies.makeAnalyzer(),
                                    gate: FrameProcessor(mode: .balanced, conditions: dependencies.frameConditions),
                                    makeChallenge: dependencies.makeChallenge, makePolicy: dependencies.makePolicy)
        verifier = engine
        onPreview(dependencies.previewSession(source))
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Stage, Never>) in
            pending = continuation
            engine.start(onPhase: { phase in
                DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in
                    guard let self, token == generation else { return }
                    onPhase(phase)
                } }
            }, onFinish: { outcome in
                DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in
                    self?.resume(.verified(outcome), token: token)
                } }
            })
        }
        if verifier === engine { verifier = nil }
        onPreview(nil)
        onPhase(.idle)
        return result
    }

    private func resume(_ stage: Stage, token: UUID) {
        guard token == generation, let continuation = pending else { return }
        pending = nil
        continuation.resume(returning: stage)
    }

    private func fail(_ reason: String) -> Result {
        onStep(.failed(reason))
        return .failed(reason)
    }

    private func shutDown(_ stop: (@escaping @Sendable () -> Void) -> Void) {
        let (stream, done) = AsyncStream<Void>.makeStream()
        stop { done.finish() }
        stops.append(Task { for await _ in stream {} })
    }

    // MARK: - Pruning

    /// Compacts accepted observations into a small, consistent, diverse template:
    /// 1. medoid = the observation most similar to all others;
    /// 2. drop outliers whose similarity to the medoid is `outlierMargin` below the median;
    /// 3. farthest-point selection from the medoid, skipping near-duplicates, up to the max size.
    nonisolated static func prune(_ embeddings: [[Float]], matcher: any FaceMatchingProvider,
                      configuration: NotchWhoConfiguration) -> [[Float]] {
        let vectors = embeddings.filter(BiometricTemplate.isUnitNorm)
        guard vectors.count >= configuration.templateSize.lowerBound else { return [] }
        let n = vectors.count
        var similarity = [[Float]](repeating: [Float](repeating: 1, count: n), count: n)
        for i in 0..<n { for j in (i + 1)..<n {
            let s = matcher.similarity(vectors[i], vectors[j])
            similarity[i][j] = s; similarity[j][i] = s
        } }
        let medoid = (0..<n).max { similarity[$0].reduce(0, +) < similarity[$1].reduce(0, +) }!
        let toMedoid = similarity[medoid]
        let median = toMedoid.sorted()[(n - 1) / 2]
        let consistent = (0..<n).filter { toMedoid[$0] >= median - configuration.outlierMargin }

        var selected = [medoid]
        var candidates = consistent.filter { $0 != medoid }
        while selected.count < configuration.templateSize.upperBound, !candidates.isEmpty {
            // The candidate least similar to anything already kept adds the most coverage.
            let closeness = candidates.map { c in selected.map { similarity[c][$0] }.max()! }
            let best = closeness.indices.min { closeness[$0] < closeness[$1] }!
            guard closeness[best] < configuration.duplicateSimilarity else { break }   // only duplicates left
            selected.append(candidates.remove(at: best))
        }
        return selected.map { vectors[$0] }
    }
}
