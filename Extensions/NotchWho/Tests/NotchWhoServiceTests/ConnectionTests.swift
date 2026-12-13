import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import NotchWhoContract
import Testing
@testable import NotchWhoService

@MainActor
struct ConnectionTests {
    @Test func connectSendsStatusEventAndReport() async throws {
        let harness = Harness { $0.hasProfile = false }
        let host = try await harness.connect()
        // The welcome carries the report; the camera status is the real one.
        #expect(host.initialStatus.state == .ready)
        #expect(host.initialStatus.status(of: .camera) == .granted)
        #expect(host.manifest.id == NotchWhoExtension.identifier)

        #expect(await eventually { !harness.statuses().isEmpty && !harness.reports().isEmpty })
        #expect(harness.statuses().last == NotchWhoStatusEvent(recognitionEnabled: true, modelsReady: true,
                                                               hasProfile: false, busy: false))
        #expect(harness.reports().last?.detail == "noProfile")
        await harness.tearDown()
    }

    @Test func changesAreSentAgain() async throws {
        let harness = Harness()
        try await harness.connect()
        #expect(await eventually { harness.statuses().count == 1 })

        harness.engine.hasProfile = false
        #expect(await eventually { harness.statuses().last?.hasProfile == false })
        harness.engine.modelsReady = false
        #expect(await eventually { harness.statuses().last?.modelsReady == false })
        harness.engine.enabled = false
        #expect(await eventually { harness.statuses().last?.recognitionEnabled == false })
        harness.engine.isBusy = true
        #expect(await eventually { harness.statuses().last?.busy == true })
        harness.engine.isBusy = false
        harness.engine.enabled = true
        #expect(await eventually { harness.statuses().last == NotchWhoStatusEvent(
            recognitionEnabled: true, modelsReady: false, hasProfile: false, busy: false) })

        // The camera permission has no notification; the app refreshes when it becomes active.
        harness.camera.set(.denied)
        harness.service.refreshStatus()
        #expect(await eventually { harness.reports().last?.state == .permissionRequired })
        #expect(harness.reports().last?.status(of: .camera) == .denied)
        #expect(harness.service.cameraPermission == .denied)

        // Nothing changed: nothing is sent.
        let count = harness.received.events.count
        harness.service.refreshStatus()
        await settle()
        #expect(harness.received.events.count == count)
        await harness.tearDown()
    }

    @Test func statusMessagesAreReplaceable() async throws {
        // Many changes in a row never overload the connection: older status messages are replaced.
        let harness = Harness()
        let host = try await harness.connect()
        for index in 0..<300 { harness.engine.hasProfile = index.isMultiple(of: 2) }
        await settle(100)
        #expect(host.currentEnd == nil)
        await harness.tearDown()
    }

    @Test func reportStates() {
        func facts(enabled: Bool = true, session: Bool = false, suspended: Bool = false,
                   camera: ExtensionPermissionStatus = .granted) -> NotchWhoStatusFacts {
            NotchWhoStatusFacts(recognitionEnabled: enabled, modelsReady: true, hasProfile: true, busy: session,
                                sessionRunning: session, suspended: suspended, camera: camera)
        }
        #expect(facts().report.state == .ready)
        #expect(facts(session: true).report.state == .active)
        #expect(facts(suspended: true).report.state == .suspended)
        #expect(facts(camera: .denied).report.state == .permissionRequired)
        #expect(facts(camera: .restricted).report.state == .permissionRequired)
        // Recognition off: a refused camera does not block anything yet.
        #expect(facts(enabled: false, camera: .denied).report.state == .ready)
        #expect(facts(camera: .notDetermined).report.state == .ready)
        for camera in ExtensionPermissionStatus.allCases {
            #expect(facts(camera: camera).report.status(of: .camera) == camera)
            #expect((try? facts(camera: camera).report.validate()) != nil)
        }
    }

    @Test func overARealSocket() async throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = FakeEngine()
        let delegate = RecordingDelegate()
        let service = NotchWhoService(engine: engine, camera: FakeCamera(), manifest: { try packageManifest() },
                                      validator: trustingValidator, socketDirectory: { _ in directory },
                                      clock: ManualClock())
        service.delegate = delegate
        service.start()
        #expect(delegate.problems.isEmpty)
        let socket = try ExtensionSocketDirectory.socketPath(in: directory, socketName: "nw")
        #expect(FileManager.default.fileExists(atPath: socket))

        let transport = try ExtensionSocketTransport.connect(directory: directory, socketName: "nw")
        let host = try await ExtensionHostConnection.open(
            transport: transport, descriptor: NotchWhoExtension.descriptor, host: testHost,
            validator: trustingValidator, acceptedEventTopics: notchWhoEventTopics)
        let log = EventLog()
        let reader = Task { for await event in host.events { log.append(event) } }
        #expect(await eventually { log.count(NotchWhoStatusEvent.topic) >= 1 })

        try host.send(ExtensionCommand(NotchWhoCommand(action: .startTest)))
        #expect(await eventually { log.count(NotchWhoPhaseEvent.topic) >= 1 })
        #expect(engine.cameraStarts == 1)

        // A second copy finds the live socket and reports it once.
        let second = NotchWhoService(engine: FakeEngine(), camera: FakeCamera(), manifest: { try packageManifest() },
                                     validator: trustingValidator, socketDirectory: { _ in directory },
                                     clock: ManualClock())
        let secondDelegate = RecordingDelegate()
        second.delegate = secondDelegate
        second.start()
        #expect(secondDelegate.problems == [.anotherCopyRunning])

        // Quitting says goodbye with `shutdown` and removes the socket file.
        await service.stop()
        #expect(await host.end == .goodbye(.shutdown, fromPeer: true))
        #expect(!FileManager.default.fileExists(atPath: socket))
        reader.cancel()
        await second.stop()
    }

    @Test func listenProblemsAreReportedOnce() async {
        let noFolder = NotchWhoService(engine: FakeEngine(), camera: FakeCamera(), manifest: { try packageManifest() },
                                       validator: trustingValidator,
                                       socketDirectory: { _ in throw ExtensionError.unavailable("no team") },
                                       clock: ManualClock())
        let delegate = RecordingDelegate()
        noFolder.delegate = delegate
        noFolder.start()
        noFolder.start()
        #expect(delegate.problems == [.noSocketFolder])
        #expect(noFolder.listenProblem == .noSocketFolder)
        await noFolder.stop()

        let noManifest = NotchWhoService(engine: FakeEngine(), camera: FakeCamera(),
                                         manifest: { throw ExtensionError.invalidManifest("missing") },
                                         validator: trustingValidator, socketDirectory: { _ in URL(fileURLWithPath: ".") },
                                         clock: ManualClock())
        let other = RecordingDelegate()
        noManifest.delegate = other
        noManifest.start()
        #expect(other.problems == [.manifestUnavailable])
        await noManifest.stop()
    }

    @Test func manifestAndInfoPlistAgree() throws {
        let manifest = try packageManifest()
        #expect(manifest.id == NotchWhoExtension.identifier)
        #expect(manifest.permissions == [.camera])
        let data = try Data(contentsOf: packageDirectory.appendingPathComponent("Resources/Info.plist"))
        let info = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(info["CFBundleIdentifier"] as? String == NotchWhoExtension.descriptor.bundleIdentifier)
        #expect(info["CFBundleShortVersionString"] as? String == manifest.version.description)
        #expect(info["CFBundleExecutable"] as? String == "NotchWho")
        #expect(info["LSUIElement"] as? Bool == true)
        let types = try #require(info["CFBundleURLTypes"] as? [[String: Any]])
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        #expect(schemes == [NotchWhoExtension.descriptor.urlScheme])
    }
}
