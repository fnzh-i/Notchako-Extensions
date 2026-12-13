import Foundation
import Testing
@testable import NotchWhoService

struct LaunchRequestTests {
    @Test func arguments() {
        #expect(NotchWhoLaunchRequest(arguments: ["NotchWho"]) == .user)
        #expect(NotchWhoLaunchRequest(arguments: ["NotchWho", "--background"]) == .background)
        #expect(NotchWhoLaunchRequest(arguments: ["NotchWho", "--settings"]) == .settings)
        // Asking for the window wins.
        #expect(NotchWhoLaunchRequest(arguments: ["NotchWho", "--background", "--settings"]) == .settings)
        // The executable's own path never counts as a flag.
        #expect(NotchWhoLaunchRequest(arguments: ["--background"]) == .user)
        #expect(NotchWhoLaunchRequest(arguments: ["NotchWho", "-NSDocumentRevisionsDebugMode", "YES"]) == .user)
    }

    @Test func urls() throws {
        #expect(NotchWhoLaunchRequest(url: try #require(URL(string: "notchako-notchwho://background"))) == .background)
        #expect(NotchWhoLaunchRequest(url: try #require(URL(string: "notchako-notchwho://settings"))) == .settings)
        #expect(NotchWhoLaunchRequest(url: try #require(URL(string: "NOTCHAKO-NOTCHWHO://Settings"))) == .settings)
        #expect(NotchWhoLaunchRequest(url: try #require(URL(string: "notchako-notchwho://enroll"))) == nil)
        #expect(NotchWhoLaunchRequest(url: try #require(URL(string: "notchako-liveaudio://background"))) == nil)
        #expect(NotchWhoLaunchRequest(url: try #require(URL(string: "https://example.com/settings"))) == nil)
    }

    @Test func onlyBackgroundStaysWindowless() {
        #expect(!NotchWhoLaunchRequest.background.showsWindow)
        #expect(NotchWhoLaunchRequest.settings.showsWindow)
        #expect(NotchWhoLaunchRequest.user.showsWindow)
    }
}
