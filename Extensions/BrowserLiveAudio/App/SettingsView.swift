import AppKit
import BrowserLiveAudioEngine
import BrowserLiveAudioService
import SwiftUI

/// Everything the user can see and change in Browser Live Audio.
struct SettingsView: View {
    let service: LiveAudioService
    let focusRequest: WindowFocusRequest

    private static let captureSection = "capture"
    /// Privacy & Security > Screen & System Audio Recording.
    private static let privacySettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
    static let adapterLicenceName = "mediaremote-adapter-LICENSE.txt"

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                notchakoSection
                captureSection
                nowSection
                indicatorSection
                aboutSection
            }
            .formStyle(.grouped)
            .onChange(of: focusRequest.count) {
                guard focusRequest.focus == .consent else { return }
                withAnimation { proxy.scrollTo(Self.captureSection, anchor: .top) }
            }
        }
        .frame(minWidth: 460, minHeight: 520)
    }

    // MARK: Notchako

    private var notchakoSection: some View {
        Section("Notchako") {
            LabeledContent("Connection") {
                Label(service.isHostConnected ? "Connected" : "Not connected",
                      systemImage: service.isHostConnected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(service.isHostConnected ? .green : .secondary)
            }
            if let problem = service.listenProblem {
                Text(Self.describe(problem))
                    .foregroundStyle(.orange)
            }
            Text("Notchako draws the bars and the track in the notch. This app only listens and sends Notchako a few numbers. Notchako starts it when needed and it quits by itself when nothing needs it.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Audio capture

    private var captureSection: some View {
        Section("Audio capture") {
            VStack(alignment: .leading, spacing: 6) {
                Text("What is captured")
                    .font(.headline)
                Text("While Notchako shows live bars, this app listens to the sound your Mac plays and turns it into a few bar heights.")
                Text("What is never kept")
                    .font(.headline)
                    .padding(.top, 4)
                Text("Nothing is recorded, saved or written to disk. Sound is analysed in memory and thrown away; only the bar heights leave this app.")
            }
            .font(.callout)
            .id(Self.captureSection)

            if service.isSynthetic {
                Text("Debug test mode: made-up sound and a made-up track. Nothing is captured.")
                    .foregroundStyle(.orange)
            } else if service.hasCaptureConsent {
                LabeledContent("Your choice") {
                    Text("Allowed")
                }
                Button("Withdraw Consent", role: .destructive) {
                    service.withdrawCaptureConsent()
                }
                Text("Withdrawing stops listening at once. Notchako's bars then stay still.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Button("Allow Audio Capture") {
                    service.grantCaptureConsent()
                }
                .buttonStyle(.borderedProminent)
                Text("Nothing is captured until you allow it here. Then macOS asks once for permission to record system audio, the first time the bars start.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            LabeledContent("macOS permission") {
                Text(permissionText)
            }
            Button("Open Privacy & Security…") {
                NSWorkspace.shared.open(Self.privacySettings)
            }
        }
    }

    private var permissionText: String {
        switch service.systemPermission {
        case .granted: "Allowed"
        case .denied: "Not allowed"
        case .unknown: service.hasCaptureConsent ? "Not known yet" : "Asked after you allow capture"
        }
    }

    // MARK: Now

    private var nowSection: some View {
        Section("Now") {
            LabeledContent("Listening") {
                Text(service.isCapturing ? "Yes, for Notchako's bars" : "No")
            }
            LabeledContent("Playing") {
                Text(playingText)
            }
            if let application = service.playingApplication {
                LabeledContent("Web browser") {
                    Text(application.isBrowser ? "Yes" : "No")
                }
            }
        }
    }

    private var playingText: String {
        guard service.isFollowingNowPlaying else { return "Not followed right now" }
        guard let application = service.playingApplication else { return "Nothing" }
        let name = application.browserName ?? Self.applicationName(application.bundleIdentifier)
        return service.isPlaying ? name : "\(name) (paused)"
    }

    // MARK: Indicator

    private var indicatorSection: some View {
        Section("Menu bar") {
            Toggle("Show an icon in the menu bar while listening", isOn: Binding(
                get: { service.showsCaptureIndicator },
                set: { service.setShowsCaptureIndicator($0) }))
        }
    }

    // MARK: About

    private var aboutSection: some View {
        Section("About") {
            LabeledContent("Version") {
                Text(Self.version)
            }
            Text("What is playing is read with mediaremote-adapter by Jonas van den Berg and contributors, included under the BSD 3-Clause License.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if let licence = Bundle.main.url(forResource: Self.adapterLicenceName, withExtension: nil) {
                Button("Show Licence") {
                    NSWorkspace.shared.open(licence)
                }
            }
        }
    }

    // MARK: Helpers

    private static var version: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return "Development build" }
        if let build = info?["CFBundleVersion"] as? String { return "\(short) (\(build))" }
        return short
    }

    private static func applicationName(_ bundleIdentifier: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            return bundleIdentifier
        }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private static func describe(_ problem: LiveAudioService.ListenProblem) -> String {
        switch problem {
        case .anotherCopyIsRunning:
            "Another copy of Browser Live Audio is already running."
        case .noSocketFolder:
            "Notchako cannot reach this app: the shared folder is not available. Reinstall the app from its disk image."
        case .manifestUnreadable:
            "This copy of the app is damaged. Reinstall it from its disk image."
        case .failed:
            "Notchako cannot reach this app right now. Quit it and try again."
        }
    }
}
