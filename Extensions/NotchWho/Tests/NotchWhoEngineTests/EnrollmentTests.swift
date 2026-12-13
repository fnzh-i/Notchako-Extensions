import Foundation
import NotchWhoContract
import Testing
@testable import NotchWhoEngine

struct EnrollmentCaptureTests {
    /// Frame script: index → (verdict, yaw degrees, liveness score).
    private static let script: [(QualityVerdict, Float, Float)] = [
        (.usable, 0, 0.9),    // accepted (straight 1)
        (.tooDark, 0, 0.9),   // rejected: dark
        (.usable, 0, 0.2),    // rejected: passive liveness below calibration
        (.blurred, 0, 0.9),   // rejected: unusable
        (.usable, 20, 0.9),   // rejected: not straight
        (.usable, 0, 0.9),    // accepted (straight 2) → next pose: left
        (.usable, 0, 0.9),    // rejected: not turned left
        (.usable, 15, 0.9),   // rejected: turned the wrong way
        (.usable, -15, 0.9),  // accepted (left 1) → done
    ]

    @Test func progressCountsOnlyAcceptedFrames() async {
        var configuration = NotchWhoConfiguration.fast
        configuration.posePlan = [.init(direction: nil, count: 2), .init(direction: .left, count: 1)]
        let analyzer = FakeAnalyzer { index, time in
            let (verdict, yaw, _) = Self.script[min(index, Self.script.count - 1)]
            return Fixtures.analysis(time, verdict, yaw: yaw)
        }
        // Liveness looks up the score by frame time (frames are 150 ms apart from t = 100).
        let catalog = FakeCatalog(liveness: FakeLiveness { time in
            let index = Int(((time - 100) / 0.15).rounded()) - 1
            return Self.script[max(0, min(index, Self.script.count - 1))].2
        })
        let source = FakeFrameSource()
        let worker = EnrollmentCapture(configuration: configuration, catalog: catalog, source: source, analyzer: analyzer,
                                       gate: FrameProcessor(mode: .balanced, conditions: nominalConditions))
        let progress = Locked<[EnrollmentCapture.Progress]>([])
        let result = Locked<EnrollmentCapture.Result?>(nil)
        worker.start(onProgress: { p in progress.update { $0.append(p) } }, onFinish: { result.set($0) })
        worker.drain()
        for _ in Self.script { source.send(); worker.drain() }
        #expect(progress.get() == [.init(accepted: 0, pose: nil), .init(accepted: 1, pose: nil), .init(accepted: 2, pose: .left)])
        guard case .captured(let vectors) = result.get() else {
            Issue.record("capture did not finish")
            return
        }
        #expect(vectors.count == 3)
        #expect(analyzer.calls.get() == Self.script.count)
        #expect(!source.isRunning)
    }

    @Test func modelsMissingFailsWithoutCamera() {
        let source = FakeFrameSource()
        let worker = EnrollmentCapture(configuration: .fast, catalog: FakeCatalog(ready: false), source: source,
                                       analyzer: FakeAnalyzer(),
                                       gate: FrameProcessor(mode: .balanced, conditions: nominalConditions))
        let result = Locked<EnrollmentCapture.Result?>(nil)
        worker.start(onProgress: { _ in }, onFinish: { result.set($0) })
        worker.drain()
        guard case .failed = result.get() else { Issue.record("expected failure"); return }
        #expect(source.starts == 0)
    }
}

struct PruningTests {
    @Test func prunesTwentyObservationsToACompactConsistentTemplate() {
        var observations = (0..<18).map { Fixtures.vector($0) }
        // Two outliers pointing elsewhere (e.g. a different face slipped in).
        for axis in [40, 50] {
            var v = [Float](repeating: 0, count: 64); v[axis] = 1
            observations.append(v)
        }
        let pruned = EnrollmentManager.prune(observations, matcher: CosineMatcher(), configuration: .standard)
        #expect(observations.count == 20)
        #expect((3...12).contains(pruned.count))
        #expect(pruned.allSatisfy(BiometricTemplate.isUnitNorm))
        #expect(!pruned.contains { $0[40] == 1 || $0[50] == 1 })
    }

    @Test func dropsNearDuplicates() {
        let same = Fixtures.vector(1)
        let pruned = EnrollmentManager.prune(Array(repeating: same, count: 20) + [Fixtures.vector(2), Fixtures.vector(3)],
                                             matcher: CosineMatcher(), configuration: .standard)
        #expect(pruned.count == 3)
    }

    @Test func tooFewDistinctViewsProduceNoTemplate() {
        let pruned = EnrollmentManager.prune(Array(repeating: Fixtures.vector(1), count: 20),
                                             matcher: CosineMatcher(), configuration: .standard)
        #expect(pruned.count < 3)
    }
}

@MainActor
struct EnrollmentFlowTests {
    private var quick: NotchWhoConfiguration {
        var configuration = NotchWhoConfiguration.fast
        configuration.posePlan = [.init(direction: nil, count: 6)]
        return configuration
    }

    @Test func failsClosedWhenModelsMissing() async {
        let world = World()
        world.catalog.ready = false
        let controller = world.controller(quick)
        await controller.startEnrollment()
        #expect(controller.enrollmentStep == .failed("Models are not installed."))
        #expect(world.prompts.isEmpty)
        #expect(world.sources.isEmpty)
        #expect(!controller.hasActiveResources)
    }

    @Test func completesOnlyAfterFreshVerificationThenSaves() async {
        let world = World()
        let controller = world.controller(quick)
        var steps: [EnrollmentStep] = []
        let task = Task { await controller.startEnrollment() }
        #expect(await world.pump {
            if steps.last != controller.enrollmentStep { steps.append(controller.enrollmentStep) }
            return controller.enrollmentStep == .completed
        })
        await task.value
        #expect(world.prompts.count == 1)                 // native auth before the camera
        #expect(world.vault.saves == 1)
        #expect(controller.hasProfile)
        #expect(world.sources.count == 2)                 // capture camera, then a fresh one for the check
        #expect(world.sources.allSatisfy { !$0.isRunning })
        #expect(controller.enrollmentProgress == EnrollmentProgress(accepted: 6, target: 6))
        #expect(controller.enrollmentPreviewSession == nil)
        #expect(steps.contains(.verifying) && steps.contains(.capturing(nil)))
        #expect(!controller.hasActiveResources)
    }

    @Test func failedVerificationDoesNotSave() async {
        let world = World()
        world.policy = FakePolicy { count, _ in count >= 3 ? .noMatch : .insufficientEvidence }
        let controller = world.controller(quick)
        let task = Task { await controller.startEnrollment() }
        #expect(await world.pump { if case .failed = controller.enrollmentStep { true } else { false } })
        await task.value
        #expect(world.vault.saves == 0)
        #expect(!controller.hasProfile)
        #expect(world.sources.allSatisfy { !$0.isRunning })
    }

    @Test func failedAuthenticationNeverStartsCamera() async {
        let world = World()
        world.authenticationSucceeds = false
        let controller = world.controller(quick)
        await controller.startEnrollment()
        guard case .failed = controller.enrollmentStep else { Issue.record("expected failure"); return }
        #expect(world.sources.isEmpty)
    }

    @Test func cancelStopsCaptureCamera() async {
        let world = World()
        let controller = world.controller(quick)
        let task = Task { await controller.startEnrollment() }
        #expect(await eventually { world.sources.first?.isRunning == true })
        controller.cancelEnrollment()
        await task.value
        await controller.stopAndWait()
        #expect(controller.enrollmentStep == .cancelled)
        #expect(world.sources.allSatisfy { !$0.isRunning })
        #expect(world.vault.saves == 0)
        #expect(!controller.hasActiveResources)
    }
}
