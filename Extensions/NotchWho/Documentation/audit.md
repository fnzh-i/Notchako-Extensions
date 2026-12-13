# NotchWho codebase audit and implementation architecture

Audited on 12 December 2026 before source changes, at `f6a9eda` (the fetched staging revision). Work branch: `feat/notchwho-dual-distribution`.

At the time, NotchWho was built into Notchako's Direct edition (`Sources/NotchWho`
in the Notchako repository). The engine has since moved into this package as the
`NotchWhoEngine` library of the NotchWho companion app. The first two sections
below are kept as the record of that review of Notchako. The architecture,
storage and identity sections describe NotchWho as it is now.

## Existing application

Notchako is a native Swift Package Manager executable, not an existing Xcode application project. `Package.swift` requires macOS 15 and Swift tools 6, using Swift 5 language mode and size optimization in release. The only shared library is the local `FluidMotion` target. The existing vendor helper supplies non-store Now Playing; there are no external Swift package dependencies.

| Source area | Existing design and integration consequence |
| --- | --- |
| `main.swift` | AppKit accessory lifecycle; owns observable NotchModel, panel, battery service. Startup applies sounds, launches optional music, cleans AirDrop cache; termination stops camera/music/audio. |
| `NotchModel.swift`, `NotchView.swift`, `NotchPanel.swift` | Collapsed/peek/expanded state machine; fixed-size floating NSPanel; event-driven mouse monitoring. Reuse existing peek/morph transitions and reserve the physical cutout when displaying a message. |
| `LiquidNotch.swift`, `NotchShape.swift`, `Sources/FluidMotion` | Animatable shapes, springs, text and number animation; existing Reduce Motion static-shape path. No new rendering engine is needed. |
| `Preferences.swift`, `Layouts.swift`, `SettingsView.swift` | MainActor observable state, injected UserDefaults, persisted scalar settings/layout JSON. Add a Direct-only settings tab with horizontal overflow; keep the existing store tabs and defaults. |
| `Camera.swift` | AVFoundation mirror; serial session work, preview-layer rendering, camera starts only when a mirror view appears. No video-frame output or biometric processing. A pre-existing late permission reply could restart a closed mirror; touched integration now uses generation checks and tested cancellation. |
| `NowPlaying*`, `AudioVisualizer.swift`, `MusicViews.swift` | Shared music model, store Apple Events source with 3-second refresh, non-store streaming Perl/MediaRemote helper, conditional live audio tap. Existing sound/artwork/network behavior is outside NotchWho. |
| `BatteryMonitor.swift`, `Sounds.swift` | Push battery notifications; sound engine releases after idle. Preserve their behavior and distinguish these costs from incremental NotchWho overhead. |
| `Widgets.swift`, `Notako.swift` | Clock, calendar, notes, shortcuts, optional calendar permission. No feature redesign. |
| `Shelf*`, `AirDrop.swift` | Files/bookmarks/thumbnails; existing hardcoded support/cache folder names. Direct receives its own folder names; existing editions retain their paths and bookmark semantics. |
| `LoginItem.swift` | `SMAppService.mainApp`, user-triggered registration; separate bundle identity preserves independent login items. |
| `AppInfo.swift`, `MotionLab.swift`, `StoreShots.swift` | Identity/artwork and developer rendering tools. Existing tools retained. |
| `Tests` | 88 existing test declarations across motion, preferences, geometry, shelf, sounds and music; no existing biometric or camera lifecycle tests. |

The requested floating keyboard and keystroke overlay are absent from this repository. Their tests cannot be marked passed. Existing keyboard behavior is ordinary text-field focus handoff, not a global keystroke overlay.

## Existing distribution and permissions

The Mac App Store identity remains `dev.fnsh.notchako`. `scripts/appstore.sh` already makes a universal sandboxed build using `APPSTORE`; `Support/AppStore/Notchako.entitlements`, the existing Info.plist, privacy manifest, signing settings, build increment and upload options are preserved. The two Swift build invocations now explicitly choose the store graph even if the parent shell selected Direct.

Camera permission/entitlement is already required by Mirror and must remain in store builds. Calendar, audio capture, Apple Events, selected-file/bookmark and artwork-network access belong to existing features. No new store entitlement is added. Existing direct development bundling was ad-hoc, non-sandboxed, native architecture, with the same bundle ID and no updater/notarization workflow.

The new Xcode project contains functional compilation wrappers with shared edition schemes/configurations. It does not replace the authoritative SwiftPM/release scripts or pretend to provide a second signing/archive implementation.

## Architecture now (NotchWho companion)

```text
Extensions/NotchWho (its own Swift package and app)
  NotchWhoEngine library
    Core/NotchWhoController                 @MainActor public surface; generation tokens
    Core/NotchWhoDependencies.live()        the ONLY production wiring
    Core/NotchWhoEngine                     one verification session, off the main thread
    Enrollment/EnrollmentManager            auth → camera → guided capture → prune → fresh-frame check → vault
    Camera/CameraManager, FrameProcessor    explicit-session camera, ≤1 frame in flight
    Camera/QualityCapture                   camera setup check (lighting/framing, never identity)
    Vision/FaceAnalyzer (+Detector, Alignment, QualityEvaluator)
    Recognition/InstalledModelCatalog       manifest + checksums; not ready ⇒ fail closed
    Recognition/CoreML*Provider, CosineMatcher, VerificationPolicy
    Liveness/ChallengeManager, LivenessAssessor (FaceContinuity)
    Security/BiometricVault, NativeAuthenticator
    Lifecycle/SessionCoordinator            sleep, screen sleep, screen lock, session switch,
                                            memory pressure, critical thermal, quit

NotchWhoContract (in Packages/NotchakoExtensionKit)
    NotchWhoPhase, LookDirection, and the phase, status and command messages

Notchako (host, Direct edition)
    the mascot and the notch activity row, drawn from NotchWhoPhase only
```

The companion sends Notchako only the phase of a session and a few booleans. How
each phase looks in the notch is decided by Notchako; the engine has no notion of
mascot expressions.

**Verification session.** FrameSource → FaceAnalyzer → passive liveness + embedding →
evidence → look-direction challenge → fresh confirmation evidence → `VerificationPolicy`.
The challenge starts from the newest evidence frame. From that frame to the deciding
frame, every single-face observation must continue the same tracked face
(`FaceContinuity`: time gap, box travel, scale and angular speed). Pre-challenge
evidence is thrown away once the challenge passes. Identity and passive liveness are then
decided only on new frames that continue the challenge. If the chain breaks (a second
face, a jump, or a long gap), the attempt fails. `.recognized`/`.welcome` are emitted
only after the policy returns `.match`.

**Fail closed.** `InstalledModelCatalog` is ready only with a licensed, checksummed embedding
model, liveness model and a calibration bound to both models and to `cosine-v1`. No model is
installed, so the controller, engine and enrollment all stop before the camera starts or any
prompt appears, and Set Up and Test stay disabled. No fake or mock provider can be
reached from the engine's sources; they live in `Tests/` only.

**Storage.** The template is sealed with AES-GCM, using its header as AAD. The file lives
in NotchWho's own `Application Support/NotchWho` with 0600/0700 permissions and is
excluded from backup. The random key is stored in the Data Protection Keychain
(`WhenUnlockedThisDeviceOnly`, not synchronised). If the signature lacks the
provisioning-profile entitlement that keychain needs, the key goes to the login keychain
instead, under the same NotchWho service. Reads and deletes cover both keychains. Save
and delete use the same cancellable native authenticator as every other prompt, and run
in tasks that `cancel()` cancels. A cancelled run therefore dismisses the dialog and
writes or deletes nothing, even if approval arrives late.

**Resources.** A disabled or idle controller has no camera, timers, observers or model.
The model manifest is read once when NotchWho is enabled at launch, and again when a
Settings view appears. Each session builds a new catalog, which re-hashes any installed
model files. Every timer, observer and memory-pressure source exists only inside an
active session. Notchako's mirror uses the same camera: while Notchako says it has the
camera, `captureIsAllowed` returns false and nothing starts, and `stopAndWait()` returns
only once every NotchWho camera has stopped.

**Presentation.** The mascot is drawn by Notchako, not by this package. It uses two side
arcs and dot eyes, and deliberately avoids four square corners with dash eyes, because
that would read as Apple's Face ID glyph. Left and right challenges are worded ("Look a
little to your left.") and the mascot's eyes point the same way. NotchWho never claims a
macOS unlock and is never presented as Face ID.

**Identity.** NotchWho is its own app with its own identity: its own defaults domain
(`UserDefaults.standard` of the companion), its own `Application Support/NotchWho` folder
and the Keychain service `dev.fnsh.notchwho.vault.v1`. It never reads, imports or migrates
anything Notchako stored, including a profile an earlier Direct build of Notchako may have
saved.

See [security and feasibility](security.md), [performance and validation](validation.md), and [how companions and Notchako work together](../../../Documentation/architecture.md).
