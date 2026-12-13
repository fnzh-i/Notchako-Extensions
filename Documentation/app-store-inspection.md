# App Store archive inspection

This report inspects two App Store builds of Notchako, assembled on 13 December
2026 on macOS 27.2.1 with Xcode 27.0 (SDK 27.0) and Swift 6.4. It also re-checks
[app-store-and-ipc-feasibility.md](app-store-and-ipc-feasibility.md) against
what the builds contain now.

Paths are relative to the Notchako repository unless they start with
`Packages/`, `Extensions/` or `Documentation/` (this repository).

Status after the fixes of 13 December 2026 (details under each finding):

| Finding | Status |
|---|---|
| 1. Now playing from a private framework in the variant with companions | Fixed |
| 2. System uptime not declared in the privacy manifest | Fixed |
| 3. File timestamps of another app | Fixed |
| 4. No signed build of the variant with companions | Fixed in the script; not yet run with a real certificate |
| 5. SDK 15.0 recorded in the executable | Not fixed, on purpose |

Sections 1 and 2 describe the builds as they were inspected, before these
fixes. Rows that have changed since carry a note.

## 1. What was built

Nothing was uploaded, signed with a real certificate or launched. Both apps are
signed ad hoc, with the sandbox on.

| Variant | How it was built | Architectures | Executable size |
|---|---|---|---|
| App Store as shipped | `NOTCHAKO_EDITION=appstore swift build -c release --arch arm64 --arch x86_64 -Xswiftc -DAPPSTORE`, then the bundle was put together the same way as `scripts/appstore.sh` does for a local build (executable, `Support/Info.plist`, app icon, `Support/AppStore/PrivacyInfo.xcprivacy`, `PkgInfo`; `codesign --options runtime --entitlements Support/AppStore/Notchako.entitlements --sign -`) | x86_64, arm64 | 8,492,112 bytes |
| App Store with companions | `scripts/appstore-companions.sh --native` and `scripts/appstore-companions.sh` (universal), each with the build folder outside the repository | arm64 / x86_64, arm64 | 6,348,864 / 12,591,376 bytes |
| Reference: commit 75efdb4 | the same command as the first row, on a copy of commit 75efdb4 | x86_64, arm64 | 8,489,304 bytes |

Checked: `scripts/verify-distribution.sh appstore` on the first app and
`scripts/verify-distribution.sh appstore-companions` on both companion builds.
Result: all three pass.

## 2. Results

| Check | App Store as shipped | App Store with companions |
|---|---|---|
| Bundle identifier | `dev.fnsh.notchako`, the same as commit 75efdb4 (`Support/Info.plist`), in `Info.plist`, the signature and the `__info_plist` section of both architectures | `dev.fnsh.notchako`, in the same three places |
| App Sandbox | on | on |
| Entitlements | sandbox, camera, audio input, calendars, user-selected read-only, app-scope bookmarks, network client, Apple Events, temporary exception for Apple Events to `com.apple.Music` and `com.spotify.client`. Identical to commit 75efdb4. | The same list without audio input. No application group in this ad hoc build (see finding 4). |
| Usage descriptions | Apple Events, audio capture, calendars (two keys), camera. Each one is used: Music and Spotify control, the live audio bars, the calendar widget, the mirror. | Apple Events, calendars, camera. No audio capture key, in the bundle or embedded in either architecture. |
| URL schemes | none (`CFBundleURLTypes` absent) | none |
| Files in the bundle | `Info.plist`, `PkgInfo`, `MacOS/Notchako`, `Resources/AppIcon.icns`, `Resources/PrivacyInfo.xcprivacy`, `_CodeSignature/CodeResources` | the same six files |
| Mach-O files | only `Contents/MacOS/Notchako` | only `Contents/MacOS/Notchako` |
| Embedded companion, helper, framework or plug-in | none | none |
| Linked libraries | 42 entries per architecture, identical to commit 75efdb4 | no Vision, Core ML, LocalAuthentication, CryptoKit; links Security. Since then: links CryptoKit, because the SDK hashes two files of each companion bundle with SHA-256 |
| MediaRemote | 0 strings, 0 symbols | 0 strings, 0 symbols |
| `AudioHardwareCreateProcessTap`, `CATapDescription` | present (the approved live audio bars; public Core Audio API) | 0 |
| NotchWho and face recognition (`notchwho`, `facialRecognition`, `biometric`, `enroll`, `mascot`, `liveness`, `MobileFaceNet`, `MiniFASNet`, `.mlmodel`, `onnx`) | 0 | 0 |
| Extension SDK (`NotchakoExtensionKit`, `ExtensionHost`, …) | 0 (also checked by the verifier) | present, as intended |
| Download or install code: `URLSession` | one use, as in 75efdb4 (Spotify album art) | the same single use |
| `NSWorkspace` | open URLs and apps chosen by the user, as in 75efdb4 | in addition, opens an approved companion with `NSWorkspace.open(_:withApplicationAt:configuration:)` and watches app launches, sleep and wake |
| `Process`, `NSTask`, `posix_spawn`, `exec*`, `dlopen`, bundle loading | none imported | none imported |
| `dlsym` | imported, as in 75efdb4; no object file built from the sources imports it, so it comes from the toolchain's own link step | the same |
| Login item | `SMAppService.mainApp`, only from the user's switch, as in 75efdb4 | the same |
| Features that can be switched on after review | none found: editions and the companion allow-list are fixed when compiling; no remote setting is read. Three developer options exist on the command line only (`--motion-lab`, `--snapshot`, `--store-screenshots`), as in 75efdb4. | the same; the allow-list is Browser Live Audio only |
| Privacy manifest | present; declares UserDefaults (CA92.1) and file timestamps (C617.1); no tracking, no data collected. Matches the APIs found (`UserDefaults`, `contentModificationDate`). | the same file; does not match the APIs found (findings 2 and 3). Since then: its own file, `Support/AppStore-Companions/PrivacyInfo.xcprivacy`, which matches (finding 2) |
| Minimum macOS | 15.0 in every architecture | 15.0 |
| SDK recorded in the executable | 15.0 (also in the 75efdb4 build); see finding 5 | 15.0 |

### Shipped variant compared with commit 75efdb4

Checked: the shipped variant above against the same build of commit 75efdb4.

- Result: `Support/Info.plist`, `Support/AppStore/Notchako.entitlements` and
  `Support/AppStore/PrivacyInfo.xcprivacy` are byte-identical. Linked libraries
  are identical for both architectures.
- Result: the executables are not byte-identical (8,492,112 vs 8,489,304
  bytes). The symbol differences come from source changes shared with the
  other editions: the music bars now read levels through an `AudioLevelSource`
  protocol, and some settings views (`Card`, `Row`, `LiquidToggle`) are no
  longer private to one file. The other string differences are the build
  folder path and shifted code bytes.
- Result: the source changes compiled into this variant were read
  (`Camera.swift`, `NotchModel.swift`, `NotchView.swift`, `NowPlaying.swift`,
  `SettingsView.swift`, `main.swift`). The App Store paths behave as before:
  the same audio tap, the same Apple Events now-playing source, the same
  settings tabs. The status line in the Music pane no longer includes the
  "Music helper not found" case, which could not happen in this variant
  because its source always reports itself available.

## 3. Findings

### 1. High: the variant with companions shows now-playing data that comes from a private framework

`Sources/Notchako/NowPlaying.swift:139-141` and
`Sources/Notchako/NotchModel.swift:123` make every extension host, including
the App Store variant with companions, take what is playing from Browser Live
Audio while it is connected, and send play, pause and skip to it
(`Sources/Notchako/ExtensionHost/LiveAudio/CompanionNowPlaying.swift:44-50`).
Browser Live Audio gets that data through the bundled MediaRemote adapter
(`Extensions/BrowserLiveAudio/BrowserIntegration/NowPlayingMonitor.swift`).
The Music pane says so: "Live audio bars and browser music come from the
Browser Live Audio extension." (`Sources/Notchako/SettingsView.swift:171`).

Scenario: a reviewer installs Browser Live Audio and sees the App Store app show
and control music playing in Safari or Chrome, something the App Store edition
cannot do with public APIs. This conflicts with the owner's rule "Do not use
companions as sandbox escape mechanisms" and with the last point of
`Documentation/architecture.md` section 12, and the feasibility document does
not mention it.

Fix: in the App Store variant with companions, keep the Apple Events source
only (`ScriptedNowPlaying`) and take only audio levels from Browser Live Audio:
use `CompanionNowPlaying` under `DIRECT_DISTRIBUTION` and change the Music pane
text. If the owner wants browser music in the store app, describe it to App
Review and record the decision in the feasibility document.

Status: fixed. The owner decided that this variant's now playing is exactly the
shipped App Store edition's: Apple Music and Spotify through Apple Events.
`CompanionNowPlaying` and the now-playing parts of the Browser Live Audio client
are compiled only under `DIRECT_DISTRIBUTION`. The host never asks the companion
for now playing in this variant and does not accept its now-playing topics. The
Music pane says "Live audio bars come from the Browser Live Audio extension."
Browser Live Audio also ignores a now-playing request from a host signed or
announced as `dev.fnsh.notchako`. `scripts/verify-distribution.sh` refuses an
App Store executable that contains `CompanionNowPlaying`. Tested:
`NowPlayingEditionTests` and the companion's `NowPlayingGateTests`; end-to-end
suite in this variant (9 passed). Still in the binary: the now-playing message
types and topic names of `BrowserLiveAudioContract`, which is linked whole; no
host code uses them.

### 2. High: the variant with companions reads the system uptime but the privacy manifest does not declare it

`Sources/Notchako/ExtensionHost/ExtensionHost.swift:99` and
`Sources/Notchako/ExtensionHost/LiveAudio/LiveAudioExtensionClient.swift:48`
use `ProcessInfo.processInfo.systemUptime` as their default clock. The string is
in the companions build and absent from the shipped build. `systemUptime` is one
of Apple's required-reason APIs (system boot time category). The bundle reuses
`Support/AppStore/PrivacyInfo.xcprivacy`, which declares only UserDefaults and
file timestamps.

Scenario: App Store Connect reports a missing API declaration when this variant
is uploaded.

Fix: use the kit's monotonic clock (`ContinuousClock`) for these two defaults,
or give the variant its own manifest that adds the system boot time category
with the reason for measuring time between events inside the app. Add a check
to `scripts/verify-distribution.sh` that fails when `systemUptime` or
`mach_absolute_time` is present and the manifest does not declare the category.

Status: fixed. Both uses now read `ExtensionHostClock.now()`
(`Sources/Notchako/ExtensionHost/ExtensionHostClock.swift`), which uses Swift's
`SuspendingClock`. The variant has its own manifest,
`Support/AppStore-Companions/PrivacyInfo.xcprivacy` (UserDefaults CA92.1, file
timestamps C617.1, with a comment listing each use). The verifier checks that
the variant ships that file and that its categories cover what the executable
imports. Result on an arm64 release build: `systemUptime` 0 times,
`mach_absolute_time` not imported, no system boot time entry needed.

### 3. Medium: file timestamps of another app are read, and the declared reason covers only the app's own container

`Packages/NotchakoExtensionKit/Sources/NotchakoExtensionRuntime/ExtensionBundleVerdictCache.swift:23-31`
calls `lstat` on files inside the companion app (for example in
`/Applications`) and keeps their modification and change times as a
fingerprint. The manifest declares C617.1, which its own comment describes as
"inside the app's own container". `lstat` and `fstat` are imported by the
companions build and not by the shipped build.

Scenario: the declared reason does not describe this use. The owner should
confirm against Apple's current list of reasons whether any reason fits.

Fix: build the fingerprint without timestamps (for example device, inode, size
and the code directory hash), or, if a reason fits, declare it in a manifest for
this variant.

Status: fixed. The fingerprint now uses URL resource values (file identity,
size and type) and a SHA-256 of `Info.plist` and `_CodeSignature/CodeResources`;
no date is read. Discovery reads `manifest.json` the same way. The only `lstat`
calls left in the SDK are on the socket and its folder in the app group
container (type, owner and mode). Tested:
`testNewDatesAloneKeepTheVerdict` (failed on the old code, passes now). Whether
`C617.1` covers the socket checks is an open point in the feasibility document,
section 8.

### 4. Medium: there is no way yet to produce a signed build of the variant with companions

`Configuration/AppStore-Companions.entitlements` has no application group; its
comment says the group is added when signing. `scripts/appstore-companions.sh`
signs ad hoc only, the Xcode schemes only compile
(`CODE_SIGNING_ALLOWED = NO`), and `scripts/appstore.sh` builds only the shipped
variant. `scripts/verify-distribution.sh appstore-companions` accepts a
team-signed build without the group.

Scenario: a release build of this variant made with today's scripts has no
group entitlement, so the sandbox keeps it out of the shared group container
where the companions' sockets are, and no companion can ever connect.

Fix: before this variant is ever submitted, add a signing path (Team ID,
distribution identity, provisioning profile) that adds
`com.apple.security.application-groups` with `<Team ID>.dev.fnsh.notchako`,
`com.apple.application-identifier` and `com.apple.developer.team-identifier`,
and make the verifier require the group on a team-signed build of this variant.

Status: fixed in the script, not yet run with a real certificate.
`scripts/appstore-companions.sh` signs with `APPSTORE_COMPANIONS_SIGN_IDENTITY`
(an Apple Distribution, 3rd Party Mac Developer Application or Apple
Development certificate) and `TEAM_ID`, adds `<TEAM_ID>.dev.fnsh.notchako` to a
temporary copy of the entitlements, and refuses a signature whose team differs.
The verifier refuses a team-signed build of either extension host without its
team's group. Tested: the script's option tests (`Distribution/test_scripts.py`,
37 OK) and a copy re-signed with another group (refused). Still to do: a
provisioning profile and a real signed build (owner).

### 5. Medium, existing before this work: the executable records SDK 15.0

`vtool -show-build` reports `minos 15.0, sdk 15.0` for every architecture of
both variants and of the 75efdb4 build, while the installed SDK is 27.0.

Scenario: if App Store Connect requires a newer SDK at upload, the upload is
refused. Whether it does cannot be checked here.

Fix: confirm at upload validation (see section 5). If it is refused, link with
the current SDK version (for example by passing the SDK version to the linker's
`-platform_version`) and test again.

Status: not fixed, on purpose. A fix was tried in `scripts/direct.sh` and
`scripts/appstore-companions.sh` and then taken out again by the owner's
decision. The SDK version an app records decides which newer system behaviours
macOS applies, so a newer value could change how the app looks. Every edition
keeps recording `sdk 15.0`, like the shipped app. `Distribution/README.md` in
Notchako ("SDK version in the executable") explains how to change it in all
scripts at once if upload validation requires it.

### 6. Information

- Both variants keep three developer options on the command line and the Music
  pane link "Download from GitHub" (shipped variant only). Both existed in
  75efdb4.
- Release executables are not stripped and contain the build machine's source
  path of `StoreShots.swift`, as in 75efdb4. Since then,
  `scripts/appstore-companions.sh` strips local symbols (`strip -x`); the
  source path is still there.
- The variant with companions says "Extensions are separate apps. Install one,
  and it shows up here." with no link. The review notes must tell App Review
  where to get Browser Live Audio.
- Both repositories had a `.build` folder from before this inspection
  (Notchako: 12 December 22:50; Notchako-Extensions: 13 December 04:00). Both
  were ignored by Git and have since been deleted.

## 4. Feasibility document: what is out of date

Re-checked: [app-store-and-ipc-feasibility.md](app-store-and-ipc-feasibility.md).
Since this inspection the feasibility document was brought up to date: section
7 now records the now-playing decision and the app group at signing time,
section 8 covers the privacy manifest per edition, section 9 covers guideline
2.5.1, and section 10 the SDK version. The table below is what was found
before that update.

| Section | Statement | Status now |
|---|---|---|
| 5, 2.5.2 row | "The host loads no external code." | Still true (no `dlopen`, no bundle loading, no process spawning). |
| 5, 2.4.5(ii) row | Only a socket file created by the companion is written to the group container. | Still true: the host only checks the folder; the companion creates it (`ExtensionSocket.swift`). |
| 5, 2.4.5(iii) row | A started companion quits when Notchako quits or turns it off. | Still true, plus: a companion quits by itself 20 seconds after it has no host and no window (`Documentation/architecture.md`). |
| 5, 2.4.5(iv) and (vii) rows | No download, install or updater. | Still true in both binaries. |
| 5 | Nothing about 2.5.1 (public APIs) | Out of date: finding 1. The variant with companions shows data that Browser Live Audio reads through a private framework. |
| 7 | The variant with companions "adds the app group entitlement". | Incomplete: finding 4. Nothing adds it yet. |
| 7 | The shipped variant is unchanged. | True for bundle identifier, entitlements, Info.plist, privacy manifest, linked libraries and features. The executable is rebuilt from refactored shared sources (section 2). |
| none | Privacy manifest | Missing: findings 2 and 3 should be added to the conditions for submitting the variant. |
| 3, 4 | Checks done on a Mac and open items | Still accurate. Item 5 (companion outside Applications) is handled by `ExtensionTroubleshooting.isOutsideApplicationsFolder`. |

Guideline text: only the passages quoted in the feasibility document were used
here (2.4.5(ii), (iii), (iv), (vii), 2.5.2, 2.3.1(a)). It names 2.5.13, 2.5.14 and
4.2.3 without quoting them and does not mention 4.7. The owner should confirm
their current wording, and 2.5.1, before deciding whether to submit the
variant with companions.

## 5. What needs the owner

These cannot be checked without the owner's certificates, Apple account or
App Store Connect:

1. The Xcode project only compiles, so Xcode Organizer cannot archive it. The
   release path is `scripts/appstore.sh` with `TEAM_ID`, `APP_IDENTITY`,
   `INSTALLER_IDENTITY` and `PROFILE` set. It produces
   `build/AppStore/Notchako.pkg`. Validate it in Transporter, or with
   `xcrun altool --validate-app build/AppStore/Notchako.pkg --api-key … --api-issuer …`,
   and record any warning about the SDK version (finding 5) or missing privacy
   declarations.
2. Upload, then install from TestFlight. Check that the bundle identifier is
   `dev.fnsh.notchako`, that the mirror, calendar, music controls and live audio
   bars work, and that macOS asks for no permission the released version does
   not ask for.
3. For the variant with companions (findings 1 to 4 are now fixed), only when
   the owner decides to submit: sign it with the distribution certificate and the
   application group, install a Developer ID signed and notarized Browser Live
   Audio, and confirm that the two connect with no system prompt about the
   group container. Repeat with the host installed from TestFlight: the
   signature rule that the companion applies to the host accepts App Store,
   Developer ID and Apple development or distribution certificates, and a
   TestFlight-signed host has not been tried.
4. Write the App Review notes for that variant (what companions do, where to
   download Browser Live Audio, that the store app works without it).
