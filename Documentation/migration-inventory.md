# Feature classification and migration inventory

Every feature of the host app was looked at and put in one of four classes:

- **Core**: stays in Notchako.
- **Extension**: moves to a companion in this repository.
- **Shared**: lives in NotchakoExtensionKit and is compiled into both sides.
- **Unresolved**: needs a decision.

Paths are relative to the two repositories (`Notchako/…` and
`Notchako-Extensions/…`). The file-by-file record, with absolute paths, is in
[migration-report.md](migration-report.md).

## State of the two repositories before the work

| | Notchako | Notchako-Extensions |
|---|---|---|
| Branch | `main`, in step with `origin/main` | `main`, one commit |
| Working tree | clean | clean, only `.gitattributes` |
| Remote | `origin` on GitHub | none configured |
| Other branches | `staging` (two commits behind `main`), `feat/app-store`, `feat/notchwho-dual-distribution` | none |
| Build system | Swift Package Manager, tools 6.0, Swift 5 language mode, macOS 15 minimum | empty |
| Targets | `Notchako` (app), `FluidMotion` (library), `NotchWho` (Direct edition only), three test targets | none |
| Editions | GitHub build (default), App Store (`NOTCHAKO_EDITION=appstore`), Direct (`NOTCHAKO_EDITION=direct`) | n/a |
| Xcode | `Notchako.xcodeproj` wrapping the package, schemes `Notchako-AppStore`, `Notchako-Direct` | none |
| Third-party code | `Vendor/mediaremote-adapter` (BSD 3-Clause), used by the GitHub and Direct builds | none |
| Model files | none (no `.mlmodel`, `.mlpackage`, `.onnx`) | none |
| Background processes | the MediaRemote adapter (`/usr/bin/perl`) while "Show now playing" is on, GitHub and Direct builds only | none |
| Signing | App Store: sandbox entitlements in `Support/AppStore`; Direct: Hardened Runtime, `Configuration/Direct.entitlements` | none |

A recovery point for the host was recorded before any change:
`refs/backup/pre-extension-migration` (the same tree as `main` at that moment).

## Inventory

| Feature | Current location | Classification | Dependencies | Permissions | Destination | Migration status | Risk |
|---|---|---|---|---|---|---|---|
| Notch drawing, shape, liquid motion, panel | `Notchako/Sources/Notchako/NotchView.swift`, `NotchShape.swift`, `LiquidNotch.swift`, `NotchPanel.swift`, `NotchModel.swift`, `Sources/FluidMotion` | Core | SwiftUI, AppKit, QuartzCore | none | stays | Retained | none |
| Clock, date, widgets, layouts and profiles | `Widgets.swift`, `Layouts.swift` | Core | SwiftUI | none | stays | Retained | none |
| Battery and charging alerts | `BatteryMonitor.swift` | Core | IOKit | none | stays | Retained | none |
| Mirror (camera preview) | `Camera.swift` | Core | AVFoundation | Camera | stays | Retained | Shares the camera with NotchWho; the host now tells the companion when the mirror is in use |
| Calendar widget | `Widgets.swift` | Core | EventKit | Calendars | stays | Retained | none |
| Notes widget | `Notako.swift` | Core | SwiftUI | none | stays | Retained | none |
| App shortcuts widget | `Widgets.swift` | Core | AppKit | user-selected files | stays | Retained | none |
| Shelf and AirDrop | `Shelf.swift`, `ShelfView.swift`, `AirDrop.swift` | Core | AppKit, QuickLookThumbnailing | security-scoped bookmarks | stays | Retained | none |
| Sounds and haptics | `Sounds.swift` | Core | AVFAudio | none | stays | Retained | none |
| Settings and preferences | `SettingsView.swift`, `Preferences.swift`, `EditionStorage.swift` | Core | SwiftUI | none | stays | Retained; gains an Extensions page in extension-host builds | Existing preference keys are untouched |
| Open at login | `LoginItem.swift` | Core | ServiceManagement | Login item | stays | Retained | none |
| Direct edition launch guard | `DirectEditionLaunch.swift` | Core | AppKit | none | stays | Retained | none |
| Now playing from Apple Music and Spotify | `NowPlayingScripted.swift`, `NowPlaying.swift`, `MusicViews.swift` | Core | Apple Events | Automation | stays | Retained; `NowPlaying.swift` modified to pick the companion source in Direct only. The App Store variant with companions keeps exactly the shipped Apple Events source (owner's decision) | In Direct it is also the fallback when Browser Live Audio is absent. New for Direct users: Direct used the adapter before, so macOS may now ask for Automation of Music or Spotify |
| Music bars drawing, synthetic bars | `AudioVisualizer.swift` (`AudioBars`, `BarsNSView`, `SyntheticLevels`) | Core (host presentation) | SwiftUI, AppKit | none | stays | Retained | none |
| Live audio capture and analysis | `AudioVisualizer.swift` (`AudioLevelTap`); split into `Notchako/Sources/Notchako/AudioLevelTap.swift` | Extension | Core Audio process tap, Accelerate | System audio capture | `Notchako-Extensions/Extensions/BrowserLiveAudio/Capture`, `Processing` | Split and copied into the companion; companion builds and its tests pass. Host copy retained and still compiled by the App Store edition as shipped and the GitHub build; Direct and the App Store variant with companions leave it out | Shipped today inside the App Store app; see "Unresolved" below |
| Now playing from any app, browsers included | `NowPlayingAdapter.swift`, parser in `NowPlaying.swift`, `Vendor/mediaremote-adapter`, `scripts/build-adapter.sh` | Extension | MediaRemote adapter (perl and a private-framework bridge) | none | `Notchako-Extensions/Extensions/BrowserLiveAudio/BrowserIntegration`, `Vendor` | Copied into the companion (adapter byte-identical; build script takes an output folder); companion builds and its tests pass. Host copies retained, unchanged and still used by the GitHub build only (`scripts/bundle.sh`); Direct no longer bundles the adapter | Uses a private framework through the adapter, so it can never be in the App Store app |
| NotchWho engine: camera, Vision, alignment, quality, Core ML providers, matching, liveness, enrollment, encrypted profile, policy, sessions | `Notchako/Sources/NotchWho` except `UI` | Extension | AVFoundation, Vision, Core ML, CryptoKit, LocalAuthentication, Security | Camera | `Notchako-Extensions/Extensions/NotchWho` | Copied into the companion with its own identity (preferences, Keychain service, Application Support folder); companion builds and its tests pass. Host copy deleted after the owner's approval (host commit `c4346dc`). The host-identity data of the earlier Direct edition is not migrated (see [user-migration.md](user-migration.md)) | No licensed, validated models are installed, so recognition stays unavailable (fails closed) |
| NotchWho settings and setup screens | `Notchako/Sources/Notchako/NotchWhoSettings.swift`, `NotchWhoEnrollmentView.swift` | Extension | SwiftUI, AVFoundation preview | Camera | NotchWho companion's own window | Ported into the companion's window (compiled, never opened in checks). Host files deleted after the owner's approval (host commit `c4346dc`). The host's Extensions page now has Test, Stop and Set Up… or Open NotchWho… on NotchWho's card | Enrollment is security-sensitive and stays inside the companion |
| NotchWho mascot and notch activity | `Notchako/Sources/NotchWho/UI` | Core (host presentation) | SwiftUI | none | `Notchako/Sources/Notchako/UI/ExtensionActivities/NotchWho` | Copied into the host app target, Direct only; mascot tests moved to the host and pass. Old copy under `Sources/NotchWho/UI` deleted (host commit `c4346dc`); the mascot is reached through the Test button | Approved corner-bracket geometry restored |
| Face models | none present | Extension dependency | Core ML | none | installed by the user into NotchWho's own folder | Not applicable | Licences and calibration still have to be confirmed before any model ships |
| Communication contracts and runtime | new | Shared | Foundation, Security, CryptoKit (SHA-256 of companion bundle files) | none | `Notchako-Extensions/Packages/NotchakoExtensionKit` | New; builds and its tests pass | Both repositories must pin the same revision for release builds |
| Extension manager, discovery, connection, activity coordinator, Extensions page | new | Core (host infrastructure) | NotchakoExtensionKit, NotchakoExtensionRuntime, AppKit | App Group (extension-host builds) | `Notchako/Sources/Notchako/ExtensionHost`, `Settings/Extensions` | New; Direct and App Store-with-companions builds pass their tests, including the end-to-end suite | none |
| Developer tools (motion lab, store screenshots) | `MotionLab.swift`, `StoreShots.swift` | Core | SwiftUI | none | stays | Retained | none |

## Looked at and kept in the core

"Do not automatically extract every feature." These were considered as possible
companions and deliberately left where they are:

| Feature | Why it stays |
|---|---|
| Mirror | A basic notch utility that already runs only while it is on screen, uses a permission the App Store app is approved for, and would gain nothing from a second process. |
| Calendar, Notes, Shortcuts, Shelf | Small, event-driven, no heavy frameworks, no extra processes. |
| Apple Music and Spotify control | Public API, allowed in the sandbox, and needed as the fallback when no companion is installed. |

No further companions are proposed at this time.

## Unresolved

| Item | What needs deciding |
|---|---|
| Live audio bars in the App Store app | Still open. They are built into the store app today, so `Notchako/Sources/Notchako/AudioLevelTap.swift` stays in the host for it. The companion-aware store variant removes them from the app; the shipped variant keeps them. Which one ships is a product decision (see [app-store-and-ipc-feasibility.md](app-store-and-ipc-feasibility.md)). |
| GitHub build (`scripts/bundle.sh`) | Still open. Unchanged: it keeps its built-in audio tap and adapter, so `NowPlayingAdapter.swift`, `Vendor/mediaremote-adapter` and `scripts/build-adapter.sh` stay in the host for it. Whether it is retired in favour of Direct plus companions is undecided. |
| Old in-process NotchWho sources in the host | Decided: the owner approved deleting `Sources/NotchWho`, `Tests/NotchWhoTests`, `Sources/Notchako/NotchWhoSettings.swift`, `NotchWhoEnrollmentView.swift` and `docs/notchwho-*.md`; they were deleted in host commit `c4346dc`. Each document has a counterpart in `Extensions/NotchWho/Documentation`. |
