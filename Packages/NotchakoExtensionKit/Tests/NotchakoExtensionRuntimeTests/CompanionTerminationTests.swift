import Foundation
import NotchakoExtensionKit
@testable import NotchakoExtensionRuntime
import XCTest

@MainActor
final class CompanionTerminationTests: XCTestCase {
    private final class Recorder {
        var reason: ExtensionGoodbye.Reason?
        var events: [String] = []
        var finish: CheckedContinuation<Void, Never>?

        @MainActor
        func prepare(_ reason: ExtensionGoodbye.Reason) async {
            self.reason = reason
            events.append("prepare")
            await withCheckedContinuation { finish = $0 }
            events.append("prepared")
        }
    }

    private func coordinator(_ recorder: Recorder) -> CompanionTerminationCoordinator {
        CompanionTerminationCoordinator(prepare: { await recorder.prepare($0) },
                                        terminate: { recorder.events.append("terminate") },
                                        reply: { recorder.events.append("reply") })
    }

    private func eventually(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for termination coordination", file: file, line: line)
    }

    func testAutomaticQuitDoesNotEnterAppKitBeforeCleanup() async {
        let recorder = Recorder()
        let coordinator = coordinator(recorder)
        coordinator.requestQuit(reason: .idle)
        coordinator.requestQuit(reason: .idle)
        XCTAssertTrue(coordinator.isTerminating)
        XCTAssertTrue(recorder.events.isEmpty, "the triggering actor job must be allowed to finish")

        await eventually { recorder.finish != nil }
        XCTAssertEqual(recorder.events, ["prepare"])
        XCTAssertEqual(recorder.reason, .idle)
        recorder.finish?.resume()
        recorder.finish = nil
        await eventually { recorder.events.count == 3 }
        XCTAssertEqual(recorder.events, ["prepare", "prepared", "terminate"])
        XCTAssertTrue(coordinator.applicationShouldTerminate(), "the subsequent AppKit call is preapproved")
    }

    func testExternalQuitRepliesOnlyAfterCleanup() async {
        let recorder = Recorder()
        let coordinator = coordinator(recorder)
        XCTAssertFalse(coordinator.applicationShouldTerminate())
        XCTAssertFalse(coordinator.applicationShouldTerminate())
        await eventually { recorder.finish != nil }
        XCTAssertEqual(recorder.reason, .shutdown)
        XCTAssertEqual(recorder.events, ["prepare"])
        recorder.finish?.resume()
        recorder.finish = nil
        await eventually { recorder.events.count == 3 }
        XCTAssertEqual(recorder.events, ["prepare", "prepared", "reply"])
    }

    func testExternalQuitDuringAutomaticCleanupCoalescesAndReplies() async {
        let recorder = Recorder()
        let coordinator = coordinator(recorder)
        coordinator.requestQuit(reason: .idle)
        await eventually { recorder.finish != nil }
        // A second request must not launch a second cleanup or enter a nested wait.
        XCTAssertFalse(coordinator.applicationShouldTerminate())
        coordinator.requestQuit()
        recorder.finish?.resume()
        recorder.finish = nil
        await eventually { recorder.events.count == 3 }
        XCTAssertEqual(recorder.events, ["prepare", "prepared", "reply"])
        XCTAssertEqual(recorder.reason, .idle)
    }
}
