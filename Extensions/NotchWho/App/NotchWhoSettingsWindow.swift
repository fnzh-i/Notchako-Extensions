import AppKit
import NotchakoExtensionKit
import NotchWhoEngine
import NotchWhoService
import SwiftUI

/// Shared copy so every screen says exactly the same thing.
enum NotchWhoCopy {
    static let disclaimer = String(localized: "NotchWho is an experimental, on-device facial recognition feature that uses your Mac's standard camera. It is not equivalent to Apple's Face ID. Recognition reliability may vary depending on lighting, camera quality and environmental conditions.")
    static let privacy = String(localized: "Everything happens on this Mac. Camera frames stay in memory and are discarded. Only an encrypted facial template is stored, protected by a key in your Keychain. Nothing is uploaded, and there are no biometric analytics or network requests. NotchWho never unlocks your Mac and never sees or stores your password.")
    static let modelsMissing = String(localized: "Setup and testing stay unavailable until licensed, validated recognition models are installed.")
    static let hostCameraBusy = String(localized: "Notchako is using the camera: only one app can use it at a time.")
}

/// Shared state for every screen of the window.
@MainActor
enum NotchWhoAvailability {
    /// Notchako's mirror owns the camera: NotchWho must not start one.
    static func hostCameraBusy(_ service: NotchWhoService) -> Bool { service.hostCameraBusy }
    static func canEnroll(_ c: NotchWhoController) -> Bool { c.enabled && c.modelsReady && !c.phase.isActive }
    static func canTest(_ c: NotchWhoController) -> Bool { canEnroll(c) && c.hasProfile }
}

/// A native window keeps consent readable and follows the system appearance.
/// Its lifetime never starts camera processing.
struct NotchWhoSettingsWindow: View {
    let controller: NotchWhoController
    let service: NotchWhoService
    let route: NotchWhoWindowRoute
    var startEnrollment: () -> Void = {}
    @State private var consent = false
    @State private var changingEnabled = false
    @State private var confirmDelete = false
    @State private var working = false

    var body: some View {
        @Bindable var controller = controller
        let cameraBusy = NotchWhoAvailability.hostCameraBusy(service)
        Form {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    // The mascot belongs to Notchako's notch; the window uses a plain symbol.
                    Image(systemName: controller.hasProfile ? "face.smiling" : "moon.zzz")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.black))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("NotchWho").font(.system(size: 22, weight: .semibold, design: .rounded))
                            Text("Experimental").font(.caption.weight(.bold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Capsule().fill(.orange.opacity(0.25)))
                        }
                        Text(NotchWhoCopy.disclaimer).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }

            if route.explainsCamera || service.cameraPermission == .denied || service.cameraPermission == .restricted {
                CameraAccessSection(permission: service.cameraPermission)
            }

            Section {
                Toggle("Enable NotchWho", isOn: Binding(
                    get: { controller.enabled },
                    set: { on in
                        changingEnabled = true
                        Task { @MainActor in
                            await controller.setEnabled(on)
                            changingEnabled = false
                        }
                    }))
                .toggleStyle(.switch)
                .disabled(changingEnabled)
                .accessibilityHint("Requires authentication with macOS.")
                if controller.verifyOnWakeSupported {
                    Toggle("Verify on Wake", isOn: $controller.verifyOnWake)
                        .toggleStyle(.switch)
                        .disabled(!controller.enabled)
                }
                Picker("Recognition Performance Mode", selection: $controller.performanceMode) {
                    Text("Balanced").tag(RecognitionPerformanceMode.balanced)
                    Text("Efficient").tag(RecognitionPerformanceMode.efficient)
                }
            } footer: {
                Text("Off by default. Turning it on requires macOS authentication and does not start the camera or any background monitoring. Efficient mode analyses fewer frames to save energy.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Facial Profile") {
                LabeledContent("Status") {
                    Text(controller.hasProfile ? String(localized: "Saved on this Mac") : String(localized: "Not set up"))
                }
                if !controller.modelsReady {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(controller.modelStatus)
                            Text(NotchWhoCopy.modelsMissing).font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                HStack {
                    Button(controller.hasProfile ? String(localized: "Recalibrate…") : String(localized: "Set Up Facial Profile…")) {
                        startEnrollment()
                    }
                    .disabled(!NotchWhoAvailability.canEnroll(controller) || cameraBusy)
                    Button("Test Facial Recognition") {
                        Task { await controller.testRecognition() }
                    }
                    .disabled(!NotchWhoAvailability.canTest(controller) || cameraBusy)
                }
                if controller.hasProfile {
                    Button("Delete Facial Profile…", role: .destructive) { confirmDelete = true }
                        .disabled(working)
                        .confirmationDialog("Delete your facial profile?", isPresented: $confirmDelete) {
                            Button("Delete", role: .destructive) {
                                working = true
                                Task { @MainActor in
                                    await controller.deleteProfile()
                                    working = false
                                }
                            }
                        } message: {
                            Text("Your encrypted facial template is removed from this Mac. macOS will ask you to authenticate first.")
                        }
                }
                if !controller.enabled {
                    Text("Turn on NotchWho to set up or test a facial profile.").font(.caption).foregroundStyle(.secondary)
                } else if cameraBusy {
                    Text(NotchWhoCopy.hostCameraBusy).font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                Toggle("I consent to this local camera check", isOn: $consent)
                    .disabled(controller.phase.isActive)
                HStack {
                    Button("Check Camera Setup") {
                        Task {
                            guard !NotchWhoAvailability.hostCameraBusy(service) else { return }
                            await controller.checkCamera(consent: consent)
                        }
                    }
                    .disabled(!controller.enabled || !consent || controller.phase.isActive
                              || controller.isCheckingCamera || cameraBusy)
                    Button("Stop") { controller.cancel() }
                        .disabled(!controller.phase.isActive && !controller.isCheckingCamera)
                }
                if !controller.phase.message.isEmpty {
                    Text(controller.phase.message).font(.headline)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                Text(controller.cameraCheckSummary).font(.caption).foregroundStyle(.secondary)
            } header: {
                Text("Camera Setup")
            } footer: {
                Text("Checks lighting, framing and that one face is visible. It never identifies you. Frames stay in memory and are discarded.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Button("Authenticate with macOS…") { Task { await controller.authenticateNatively() } }
                    .disabled(!controller.enabled)
            } header: {
                Text("Manual Authentication")
            } footer: {
                Text("Uses Touch ID, Apple Watch or your Mac password through macOS. It authenticates this app operation only; it does not unlock your Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            NotchakoSection(service: service)

            Section("Privacy") {
                Text(NotchWhoCopy.privacy).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // No cancel-on-disappear: switching to enrollment must not cancel it.
        // Closing the window cancels everything (see SettingsWindowPresenter).
        .formStyle(.grouped)
        .task { await controller.refreshModelStatus() }
    }
}

/// Whether Notchako is connected, and what it does with NotchWho.
private struct NotchakoSection: View {
    let service: NotchWhoService

    var body: some View {
        Section {
            LabeledContent("Status") {
                Text(service.isHostConnected ? String(localized: "Connected") : String(localized: "Not connected"))
            }
            if let problem = service.listenProblem {
                Label(Self.text(for: problem), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Notchako")
        } footer: {
            Text("A check started from Notchako's Extensions page shows the recognition animation in the notch. Notchako only learns the phase of a check, never an image or a face profile.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    static func text(for problem: NotchWhoListenProblem) -> String {
        switch problem {
        case .manifestUnavailable:
            String(localized: "This copy of NotchWho is incomplete, so Notchako cannot connect. Install it again.")
        case .noSocketFolder:
            String(localized: "This copy of NotchWho is not signed, so Notchako cannot connect. The window still works on its own.")
        case .anotherCopyRunning:
            String(localized: "Another copy of NotchWho is already running.")
        case .failed:
            String(localized: "NotchWho could not get ready for Notchako. Quit NotchWho and open it again.")
        }
    }
}

/// How to allow the camera once macOS has an answer. Only System Settings can change it.
private struct CameraAccessSection: View {
    let permission: ExtensionPermissionStatus

    var body: some View {
        Section("Camera Access") {
            switch permission {
            case .granted:
                Label("NotchWho can use the camera. It only does so during a setup, test or camera check you start.",
                      systemImage: "checkmark.circle")
            case .notDetermined:
                Label("macOS asks for camera access the first time you set up a facial profile or check the camera.",
                      systemImage: "camera")
            case .denied, .restricted, .unknown:
                Label("NotchWho does not have camera access. Turn it on in System Settings › Privacy & Security › Camera.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Button("Open Privacy Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
    }
}
