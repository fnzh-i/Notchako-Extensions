import AVFoundation
import NotchWhoEngine
import NotchWhoService
import SwiftUI

/// Facial profile setup and recalibration. Start → native authentication → camera.
/// Progress only counts observations the controller actually accepted. Leaving this
/// view (Cancel, Done, or closing the window) cancels enrollment and frees the camera.
struct NotchWhoEnrollmentView: View {
    let controller: NotchWhoController
    let service: NotchWhoService
    var onClose: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let step = controller.enrollmentStep
        VStack(spacing: 18) {
            Text(controller.hasProfile ? "Recalibrate Facial Profile" : "Set Up Facial Profile")
                .font(.system(size: 22, weight: .semibold, design: .rounded))

            if Self.showsScanner(step) {
                scanner
                NotchWhoSegmentedProgress(progress: controller.enrollmentProgress)
            } else {
                Image(systemName: Self.symbol(for: step))
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 110, height: 110)
                    .background(Circle().fill(.black))
                    .accessibilityHidden(true)
            }

            Text(Self.instruction(for: step))
                .font(.title3.weight(.medium))
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.updatesFrequently)
                .id(Self.instruction(for: step))
                .transition(.opacity)

            if step == .notStarted || step == .cancelled {
                privacy
            }
            Spacer(minLength: 0)
            buttons
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: step)
        .onDisappear {
            if Self.isInProgress(controller.enrollmentStep) { controller.cancelEnrollment() }
        }
    }

    // MARK: Pieces

    private var scanner: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 32, style: .continuous).fill(.black)
            if let session = controller.enrollmentPreviewSession {
                // Mirrored like a selfie camera. Shown only while enrollment runs.
                CameraPreview(session: session, isRunning: true)
                    .scaleEffect(x: -1, y: 1)
                    .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
                    .accessibilityLabel("Camera preview")
            }
            ScanCorners().stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .padding(18)
                .accessibilityHidden(true)
            // A small guide in the corner, out of the way of your face.
            Image(systemName: Self.symbol(for: controller.enrollmentStep))
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .padding(10)
                .background(Circle().fill(.black.opacity(0.6)))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(10)
                .accessibilityHidden(true)
        }
        .frame(width: 260, height: 260)
    }

    private var privacy: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("macOS asks you to authenticate before the camera starts.", systemImage: "lock.shield")
            Label("Look at the camera and follow the short prompts. It takes a few seconds.", systemImage: "camera")
            Label("Only an encrypted template is kept on this Mac. No photos are stored or uploaded.", systemImage: "internaldrive")
            if !controller.modelsReady {
                Label(controller.modelStatus, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if service.hostCameraBusy {
                Label(NotchWhoCopy.hostCameraBusy, systemImage: "video.slash")
            }
            Text(NotchWhoCopy.disclaimer).font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
        .frame(maxWidth: 440, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var buttons: some View {
        let step = controller.enrollmentStep
        let cameraBusy = NotchWhoAvailability.hostCameraBusy(service)
        HStack {
            switch step {
            case .notStarted, .cancelled:
                Button("Back") { onClose() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Start") { Task { await controller.startEnrollment() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!NotchWhoAvailability.canEnroll(controller) || cameraBusy)
            case .completed:
                Spacer()
                Button("Done") { onClose() }.keyboardShortcut(.defaultAction)
            case .failed:
                Button("Close") { controller.cancelEnrollment(); onClose() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Retry") { Task { await controller.startEnrollment() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!NotchWhoAvailability.canEnroll(controller) || cameraBusy)
            default:
                Spacer()
                Button("Cancel") { controller.cancelEnrollment(); onClose() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    // MARK: Mapping

    static func isInProgress(_ step: EnrollmentStep) -> Bool {
        switch step {
        case .authenticating, .requestingCamera, .capturing, .processing, .verifying: true
        default: false
        }
    }

    static func showsScanner(_ step: EnrollmentStep) -> Bool {
        switch step {
        case .requestingCamera, .capturing, .processing, .verifying: true
        default: false
        }
    }

    static func instruction(for step: EnrollmentStep) -> String {
        switch step {
        case .notStarted, .cancelled: String(localized: "Your facial profile stays on this Mac.")
        case .authenticating: String(localized: "Authenticate with macOS to continue.")
        case .requestingCamera: String(localized: "Starting the camera…")
        case .capturing(nil): String(localized: "Look straight at the camera.")
        case .capturing(.left): String(localized: "Turn slightly left.")
        case .capturing(.right): String(localized: "Turn slightly right.")
        case .capturing(.up): String(localized: "Tilt your head up slightly.")
        case .capturing(.down): String(localized: "Tilt your head down slightly.")
        case .processing: String(localized: "Building your profile…")
        case .verifying: String(localized: "Checking it's really you…")
        case .completed: String(localized: "All set. Your facial profile is saved.")
        case .failed(let reason): reason.isEmpty ? String(localized: "Setup didn't finish.") : reason
        }
    }

    /// SF Symbols stand in for the mascot, which only Notchako draws.
    static func symbol(for step: EnrollmentStep) -> String {
        switch step {
        case .notStarted, .authenticating: "face.smiling"
        case .requestingCamera, .cancelled: "moon.zzz"
        case .capturing(nil): "eye"
        case .capturing: "viewfinder"
        case .processing, .verifying: "ellipsis.circle"
        case .completed: "checkmark.circle"
        case .failed: "questionmark.circle"
        }
    }
}

/// One segment per accepted observation the controller needs.
struct NotchWhoSegmentedProgress: View {
    let progress: EnrollmentProgress

    var body: some View {
        let target = max(progress.target, 1)
        Group {
            if target <= 30 {
                HStack(spacing: 3) {
                    ForEach(0..<target, id: \.self) { index in
                        Capsule()
                            .fill(index < progress.accepted ? Color.accentColor : Color.secondary.opacity(0.25))
                            .frame(height: 6)
                    }
                }
            } else {
                ProgressView(value: progress.fraction)
            }
        }
        .frame(width: 260)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Enrollment progress")
        .accessibilityValue(String(localized: "\(progress.accepted) of \(progress.target)"))
    }
}

/// Four corner brackets: a minimal scanning frame.
private struct ScanCorners: Shape {
    func path(in rect: CGRect) -> Path {
        let l = min(rect.width, rect.height) * 0.16
        var p = Path()
        for (corner, dx, dy) in [(CGPoint(x: rect.minX, y: rect.minY), 1.0, 1.0),
                                 (CGPoint(x: rect.maxX, y: rect.minY), -1.0, 1.0),
                                 (CGPoint(x: rect.minX, y: rect.maxY), 1.0, -1.0),
                                 (CGPoint(x: rect.maxX, y: rect.maxY), -1.0, -1.0)] {
            p.move(to: CGPoint(x: corner.x, y: corner.y + dy * l))
            p.addLine(to: corner)
            p.addLine(to: CGPoint(x: corner.x + dx * l, y: corner.y))
        }
        return p
    }
}
