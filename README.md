# Notchako Extensions

**Small notch. Endless possibilities. Install only what you need.**

Optional companion apps for Notchako, the notch app for MacBooks. Notchako stays small and works on its own; each extension adds one
feature, runs as its own app with its own permissions, and is installed,
updated and removed on its own. Installing one never installs or starts another.

## Extensions

| Extension | Identifier | What it adds | Permission it asks for | Status |
| --- | --- | --- | --- | --- |
| [NotchWho](Extensions/NotchWho) | `dev.fnsh.notchwho` | An on-device face check, with a mascot in the notch. It never unlocks your Mac and is not Face ID. No model ships with it. | Camera | Experimental, 0.1.0 |
| [Browser Live Audio](Extensions/BrowserLiveAudio) | `dev.fnsh.notchako.audio` | What is playing in any app, browsers included, and music bars that follow the beat. | System audio recording | 1.0.0 |

Each folder in `Extensions/` has a `manifest.json` that is the source of truth
for the extension's identifier and version.

## How the pieces fit

| Piece | Where | What it is |
| --- | --- | --- |
| Notchako | its own repository | The notch app. Draws everything, owns settings, finds and talks to companions. |
| Companions | `Extensions/<Name>` | One small Mac app per extension. Does the work, asks for its own permissions, keeps its own data. |
| NotchakoExtensionKit | `Packages/NotchakoExtensionKit` | A Swift package compiled into Notchako and into each companion. Not an app and not a background service. |

Notchako never loads companion code. It starts a companion only while it needs
it, talks to it over a local socket inside a shared App Group folder, and checks
the companion's code signature before trusting it. A companion sends small typed
messages (a phase, a few audio levels, track text); it never sends camera frames,
audio, face data or views. Notchako decides what the notch shows.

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

# Repository checks.
python3 Distribution/test_layout.py
```

The repository address is set when the repository is published; until then use
the path of your local copy.

## Documentation

| Document | For |
| --- | --- |
| [Documentation/installation.md](Documentation/installation.md) | Installing, updating and removing an extension. |
| [Documentation/development.md](Documentation/development.md) | Working on both repositories, running tests, adding an extension. |
| [Documentation/release.md](Documentation/release.md) | Versions, tags, the release checklist and verifying a download. |
| [Documentation/architecture.md](Documentation/architecture.md) | How Notchako and the companions work together. |
| [Configuration/README.md](Configuration/README.md) | Every variable the build and release scripts read. |

## Licence

MIT, see [LICENSE](LICENSE). Third-party code is listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
