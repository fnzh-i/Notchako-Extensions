import BrowserLiveAudioContract
import BrowserLiveAudioEngine
@testable import BrowserLiveAudioService
import Foundation
import NotchakoExtensionKit
import NotchakoExtensionRuntime
import XCTest

/// The same service over a real Unix domain socket, with the kit's own host
/// connection on the other end.
@MainActor
final class SocketTests: XCTestCase {
    private var harness: Harness!

    override func tearDown() async throws {
        await harness?.finish()
        harness = nil
    }

    func testNotchakoConnectsOverTheSocketAndReceivesLevels() async throws {
        harness = try Harness()
        harness.service.start()
        XCTAssertTrue(harness.service.isListening)
        let socket = harness.directory.appendingPathComponent("la.sock").path
        var info = stat()
        XCTAssertEqual(lstat(socket, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600, "only this user may open the socket")

        let transport = try ExtensionSocketTransport.connect(directory: harness.directory,
                                                             socketName: BrowserLiveAudioExtension.descriptor.socketName)
        let connection = try await ExtensionHostConnection.open(
            transport: transport, descriptor: BrowserLiveAudioExtension.descriptor,
            host: ExtensionHostIdentity(bundleIdentifier: "dev.fnsh.notchako.direct", version: ExtensionVersion(2, 0, 0)),
            validator: trustingValidator,
            acceptedEventTopics: ExtensionKitTopics.events.union([AudioLevelsEvent.topic, NowPlayingEvent.topic,
                                                                  NowPlayingArtworkEvent.topic]))
        XCTAssertEqual(connection.manifest.id, BrowserLiveAudioExtension.identifier)
        XCTAssertEqual(connection.initialStatus.state, .ready)
        await expect { self.harness.service.isHostConnected }

        try connection.send(ExtensionCommand(AudioCaptureCommand(enabled: true, bandCount: 4, maximumRate: 30)))
        await expect { self.harness.levels.isRunning }
        harness.levels.emit([0.8, 0.6, 0.4, 0.2])

        let received = Task { () -> [ExtensionEvent] in
            var events: [ExtensionEvent] = []
            for await event in connection.events {
                events.append(event)
                if event.topic == AudioLevelsEvent.topic { break }
            }
            return events
        }
        let events = await received.value
        let levels = try XCTUnwrap(events.last?.decode(AudioLevelsEvent.self))
        XCTAssertEqual(levels, AudioLevelsEvent(levels: [0.8, 0.6, 0.4, 0.2], signal: true))
        XCTAssertTrue(events.contains { $0.topic == ExtensionActivityRequest.topic })

        await connection.close(.hostQuit)
        await expect { !self.harness.levels.isRunning }
        await expect { self.harness.delegate.quitRequests == 1 }
    }
}
