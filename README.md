# Notchako Extensions

**Small notch. Endless possibilities. Install only what you need.**

Optional companion apps for Notchako, the notch app for MacBooks. Notchako stays small and works on its own; each extension adds one
feature, runs as its own app with its own permissions, and is installed,
updated and removed on its own. Installing one never installs or starts another.

## Extensions

| Extension | Identifier | What it adds | Permission it asks for | Status |
| --- | --- | --- | --- | --- |
| [NotchWho](Extensions/NotchWho) | `dev.fnsh.notchwho` | An on-device face check, with a mascot in the notch. It never unlocks your Mac and is not Face ID. No model ships with it, so it recognises nobody until licensed models are installed. Works with Notchako Direct only. | Camera | Experimental, 0.1.0, not released yet |
| [Browser Live Audio](Extensions/BrowserLiveAudio) | `dev.fnsh.notchako.audio` | Music bars that follow the beat. With Notchako Direct it also shows what is playing in any app, browsers included. | System audio recording | 1.0.0, not released yet |

Each folder in `Extensions/` has a `manifest.json` that is the source of truth
for the extension's identifier, version and the oldest Notchako it works with
(`minimumHostVersion`, today `1.0.0` as a placeholder until the first Notchako
Direct with the Extensions page has a version). Each extension also has a
`known-limitations.md`, which goes into its release notes.

## Which Notchako works with extensions

| Notchako edition | Extensions |
| --- | --- |
| Direct (downloaded outside the Mac App Store) | NotchWho and Browser Live Audio. |
| App Store with companions (a separate build, switched off until App Review accepts it) | Browser Live Audio only, for the music bars. Now playing stays Apple Music and Spotify, as in the shipped App Store app. |
| App Store as shipped, and the GitHub build | None. They contain no extension code and keep their built-in features. |

## How the pieces fit

| Piece | Where | What it is |
| --- | --- | --- |
| Notchako | its own repository | The notch app. Draws everything, owns settings, finds and talks to companions. |
| Companions | `Extensions/<Name>` | One small Mac app per extension. Does the work, asks for its own permissions, keeps its own data. |
| NotchakoExtensionKit | `Packages/NotchakoExtensionKit` | A Swift package compiled into Notchako and into each companion. Not an app and not a background service. |
| CompanionHarness | `Tools/CompanionHarness` | Headless stand-ins of both companions for the end-to-end tests. Never shipped. |

Notchako never loads companion code. It starts a companion only while it needs
it, talks to it over a local socket inside a shared App Group folder, and checks
the companion's code signature before trusting it. The companion checks
Notchako's signature the same way. A companion sends small typed messages (a
phase, a few audio levels, track text); it never sends camera frames, audio,
face data or views. Notchako decides what the notch shows.

The full design is in [Documentation/architecture.md](Documentation/architecture.md).

## Quick start

Requirements: macOS 15 or later, Xcode with Swift 6.

```sh
# Clone next to the Notchako repository (see Documentation/development.md).
git clone <repository URL> Notchako-Extensions
cd Notchako-Extensions

# Test the shared kit.
swift test --package-path Packages/NotchakoExtensionKit

# Build, test and package one extension (ad-hoc signed, for this Mac only).
swift test --package-path Extensions/BrowserLiveAudio
Distribution/build-extension.sh BrowserLiveAudio --native
Distribution/package-dmg.sh BrowserLiveAudio --allow-adhoc

# Notchako with both companions, end to end (needs ../Notchako).
NOTCHAKO_BUILD_ROOT=<folder outside the repository> Distribution/e2e.sh

# Repository checks.
python3 Distribution/test_layout.py
```

The repository address is set when the repository is published; until then use
the path of your local copy.

## Where things stand

All test suites of both repositories pass; see
[Documentation/test-results.md](Documentation/test-results.md). Nothing has been
signed with a Developer ID, notarized or released yet, and the GitHub
workflows have not run. What is done, what is left and the steps only the
owner can take are in
[Documentation/deliverables-status.md](Documentation/deliverables-status.md).

## Documentation

For users:

| Document | For |
| --- | --- |
| [Documentation/installation.md](Documentation/installation.md) | Installing, updating and removing an extension. |
| [Documentation/user-migration.md](Documentation/user-migration.md) | What changes for people who already use Notchako, and how to go back. |
| [Extensions/NotchWho/README.md](Extensions/NotchWho/README.md), [known limitations](Extensions/NotchWho/known-limitations.md) | NotchWho. |
| [Extensions/BrowserLiveAudio/README.md](Extensions/BrowserLiveAudio/README.md), [known limitations](Extensions/BrowserLiveAudio/known-limitations.md) | Browser Live Audio. |

For development and release:

| Document | For |
| --- | --- |
| [Documentation/architecture.md](Documentation/architecture.md) | How Notchako and the companions work together. |
| [Documentation/development.md](Documentation/development.md) | Working on both repositories, running tests, adding an extension. |
| [Documentation/end-to-end-testing.md](Documentation/end-to-end-testing.md) | The end-to-end suite and its headless companions. |
| [Documentation/release.md](Documentation/release.md) | Versions, tags, the GitHub `release` environment, the release checklist and verifying a download. |
| [Configuration/README.md](Configuration/README.md) | Every variable the build and release scripts read. |
| [Packages/NotchakoExtensionKit/README.md](Packages/NotchakoExtensionKit/README.md) | The shared kit. |
| [Extensions/NotchWho/Models/README.md](Extensions/NotchWho/Models/README.md) | How face models would be installed for NotchWho. |
| [Extensions/NotchWho/Documentation](Extensions/NotchWho/Documentation) | NotchWho's audit, model format, model selection, security and validation notes. |

Reviews and reports:

| Document | For |
| --- | --- |
| [Documentation/deliverables-status.md](Documentation/deliverables-status.md) | Status of every deliverable, remaining blockers and known limitations, and the owner's steps. |
| [Documentation/test-results.md](Documentation/test-results.md) | Regression and integration test results. |
| [Documentation/migration-inventory.md](Documentation/migration-inventory.md) | Every feature of Notchako and where it went. |
| [Documentation/migration-report.md](Documentation/migration-report.md) | File-by-file record of the move between the two repositories. |
| [Documentation/app-store-and-ipc-feasibility.md](Documentation/app-store-and-ipc-feasibility.md) | App Store rules, how the two sides talk, privacy manifests. |
| [Documentation/app-store-inspection.md](Documentation/app-store-inspection.md) | What the App Store builds contain, and its findings. |
| [Documentation/security-privacy-assessment.md](Documentation/security-privacy-assessment.md) | Security and privacy findings and their status. |
| [Documentation/performance.md](Documentation/performance.md) | Size, cost and speed before and after the split. |

## Licence

MIT, see [LICENSE](LICENSE). Third-party code is listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
