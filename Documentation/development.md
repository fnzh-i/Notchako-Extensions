# Development

## Two repositories, side by side

Notchako and this repository are separate. Clone them into the same folder:

```
<work folder>/
├── Notchako/
└── Notchako-Extensions/
```

```sh
git clone <Notchako repository URL> Notchako
git clone <Notchako-Extensions repository URL> Notchako-Extensions
```

The addresses are set when the repositories are published; until then use your
local copies.

## How Notchako finds the kit

Only Notchako builds that host extensions (the Direct edition, and the App Store
variant built with `NOTCHAKO_APPSTORE_COMPANIONS=1`) depend on
NotchakoExtensionKit. Notchako's `Package.swift` picks it up in one of three ways:

| Variables set | Notchako uses |
| --- | --- |
| none | The sibling checkout, `../Notchako-Extensions/Packages/NotchakoExtensionKit`. This is the normal setup for local work. |
| `NOTCHAKO_EXTENSIONKIT_PATH` | The kit at that path, for a checkout somewhere else. Relative paths are read from the Notchako folder. |
| `NOTCHAKO_EXTENSIONKIT_URL` and `NOTCHAKO_EXTENSIONKIT_REVISION` | One exact commit of this repository, fetched by Swift Package Manager. Use this for reproducible release and CI builds. Set both or neither. |

A pinned build reads this repository's root `Package.swift`, which exposes the
same libraries from the same sources as `Packages/NotchakoExtensionKit`; it
copies nothing. `Distribution/test_layout.py` checks that the two stay in step.

```sh
cd Notchako
NOTCHAKO_EDITION=direct swift build                     # uses ../Notchako-Extensions

NOTCHAKO_EDITION=direct \
NOTCHAKO_EXTENSIONKIT_URL=<Notchako-Extensions repository URL> \
NOTCHAKO_EXTENSIONKIT_REVISION=<full commit hash> \
swift build                                             # uses that one commit
```

Pin a full commit hash, ideally one tagged `extensionkit-v<version>`, never a
branch.

## Layout

```
Packages/NotchakoExtensionKit/   the shared kit (its own Package.swift and tests)
Extensions/<Name>/               one companion app per folder
  Package.swift                  executable product <Name>, plus its tests
  manifest.json                  identifier and version: the source of truth
  Resources/Info.plist           CFBundleIdentifier and CFBundleShortVersionString match manifest.json
  Resources/<Name>.entitlements  only what the extension needs; never the app group
  Resources/AppIcon.icns         optional
  Scripts/bundle-extras.sh       optional, adds resources or frameworks to the app
Distribution/                    build, verify, package and notarize scripts, layout checks
Configuration/                   variables the scripts read, Xcode settings
.github/workflows/               one workflow per extension, one for the kit
```

## Build and test

Everything below runs from the repository root.

```sh
# The kit.
swift test --package-path Packages/NotchakoExtensionKit

# One extension.
swift build --package-path Extensions/NotchWho
swift test --package-path Extensions/NotchWho

# The app bundle: release build, universal, ad-hoc signed, then verified.
Distribution/build-extension.sh NotchWho
Distribution/build-extension.sh NotchWho --native     # this Mac's architecture only, faster

# Inspect an app without changing it.
Distribution/verify-extension.sh NotchWho build/NotchWho/NotchWho.app

# Repository checks.
python3 Distribution/test_layout.py
```

Tests use stand-ins for the camera, audio, models and the Keychain, so running
them opens no camera, captures no audio and shows no system prompt.

Use `--scratch-path` to keep build output somewhere else, for example
`swift test --package-path Packages/NotchakoExtensionKit --scratch-path /tmp/kit`.

The end-to-end suite runs Notchako's real extension backend against headless
stand-ins of both companions over a real socket:
`NOTCHAKO_BUILD_ROOT=<folder> Distribution/e2e.sh` (see
[end-to-end-testing.md](end-to-end-testing.md)). The latest results of every
suite are in [test-results.md](test-results.md).

In Xcode, open `Notchako-Extensions.xcodeproj` and pick a scheme:
`NotchWho-Release`, `BrowserLiveAudio-Release` or `NotchakoExtensionKit-Tests`.
The schemes call `Distribution/xcode-build.sh`, which compiles (or, for the
tests scheme, runs the kit's tests) with output in `build/Xcode/<target>`.
Packaging and signing stay in the scripts.

## Trying a companion with Notchako

Release builds only trust apps signed by the same Apple team, so an ad-hoc
release build of a companion cannot connect to Notchako. To try the two together
without a certificate, use debug builds of both: they accept unsigned peers
from the same user and use a private socket folder. See section 11 of
[architecture.md](architecture.md).

## What build-extension.sh does

1. Checks `manifest.json`, and that `Info.plist` has the same identifier and
   version and `CFBundleExecutable` is `<Name>`.
2. Builds the `<Name>` product in release mode (arm64 and x86_64 unless
   `--native`), into `build/<Name>/swiftpm`. It embeds `Info.plist` into the
   executable (`__TEXT,__info_plist`) unless the extension's `Package.swift`
   already does.
3. Assembles `<Name>.app` in a temporary folder outside synced folders:
   the executable with local symbols stripped, `Info.plist`,
   `Resources/manifest.json`, the icon, then runs `Scripts/bundle-extras.sh <app>`.
4. Signs nested code first, then the app, with Hardened Runtime. Ad-hoc unless
   `SIGN_IDENTITY` is set; with a Developer ID it adds a secure timestamp. With
   `TEAM_ID` set it adds the app group `<TEAM_ID>.dev.fnsh.notchako`.
5. Runs `verify-extension.sh` and copies the app to `build/<Name>/<Name>.app`.

It never notarizes, uploads or launches anything. The variables are listed in
[Configuration/README.md](../Configuration/README.md).

## What verify-extension.sh checks

- `manifest.json` has every required key with the right type and a reverse-DNS id;
  the copy inside the app is identical to the source.
- Bundle identifier and version match the manifest, in `Info.plist` and in the
  copy embedded in every architecture of the executable.
- `LSUIElement` is true and `LSMinimumSystemVersion` is set.
- The signature is valid. A Developer ID signature also has Hardened Runtime, a
  secure timestamp, the app group of its own team, and nested code from the same team.
- No `get-task-allow`, no `disable-library-validation`, and no entitlement
  outside the extension's allow-list.
- Each permission in the manifest has its usage description, and there is no
  usage description the manifest does not need.
- No model weights (`.mlmodel`, `.mlmodelc`, `.mlpackage`, `.onnx`).
- Nothing from another extension: for example NotchWho has no MediaRemote adapter
  and no audio tap symbols, and Browser Live Audio links neither Vision nor Core ML.
- No development-only strings in a release app, for example the adapter's
  `Vendor/` search path, `NOTCHWHO_MANIFEST` or `NOTCHAKO_EXTENSION_IPC_DIR`.

The tables behind the last checks are at the top of the script: which
entitlement and usage description each permission brings, which permissions the
known extensions declare, and the markers that belong to one extension only.

## Adding an extension

The scripts and the layout checks find extensions by folder, so a new one needs
no script changes. For an extension called `Example`:

1. Create `Extensions/Example/manifest.json` with every required key: `id`,
   `name`, `version`, `apiVersion`, `publisher`, `executionMode`,
   `capabilities`, `permissions`, `experimental`, `minimumHostVersion` (the
   oldest Notchako it works with; `test_layout.py` and `release-notes.sh`
   require it), and optionally `summary`. The `id` is the app's bundle
   identifier.
2. Create `Extensions/Example/Package.swift` with an executable product named
   `Example`. Depend on the kit by relative path,
   `.package(path: "../../Packages/NotchakoExtensionKit")`, and use only the
   products it needs.
3. Add `Resources/Info.plist` (identifier and version as in the manifest,
   `CFBundleExecutable` `Example`, `LSUIElement` true, `LSMinimumSystemVersion`
   15.0, the usage descriptions its permissions need) and
   `Resources/Example.entitlements` (only what it needs; no app group, no
   sandbox, no debugging entitlements).
4. If it needs a permission that is not in the `PERMISSIONS` table of
   `Distribution/verify-extension.sh`, add a row there. Add a `DECLARED` row and
   any `MARKERS` that belong to it only, so other extensions are checked against it.
5. Add its descriptor to the kit and the host's approved list (see
   [architecture.md](architecture.md), sections 5 and 10).
6. Copy `.github/workflows/notchwho.yml` to `.github/workflows/example.yml` and
   change every NotchWho name, path and the tag prefix (`example-v`) to the new
   extension's. A workflow must name its own extension only.
7. If it ships third-party code, add a section named after the extension to
   `THIRD_PARTY_NOTICES.md`.
8. Run `python3 Distribution/test_layout.py` and
   `Distribution/build-extension.sh Example --native`.
