# Deliverables status

This page reports each deliverable of the brief (section 24) as completed,
partially completed, blocked or not applicable, with the evidence and what
remains. State: 13 December 2026, after the last round of fixes and the final
test run ([test-results.md](test-results.md)).

Paths start with the repository they are in: `Notchako/…` (the host) or
`Notchako-Extensions/…` (this repository). Short paths without a prefix are in
this repository.

## Summary

| Status | Deliverables |
|---|---|
| Completed | 2, 3, 4, 5, 10, 11, 12, 14, 15, 19, 20, 21 |
| Partially completed | 1, 6, 7, 8, 13, 16, 17, 18 |
| Blocked | none on its own; the open parts of 6, 7, 8, 13, 16 and 18 need a signed build, the owner's accounts or a running app |
| Not applicable | 9 |

## 1. The 21 deliverables

| # | Deliverable | Status | Evidence | What remains |
|---|---|---|---|---|
| 1 | Complete audit of both repositories | Partially completed | `Documentation/migration-inventory.md` ("State of the two repositories before the work"); `Documentation/performance.md` (sizes and linked libraries before and after, the old app's idle samples); the NotchWho audit now lives in `Extensions/NotchWho/Documentation/audit.md` | The old app's idle samples have no recorded conditions, and no energy figure exists. CPU, memory and energy of the old and new apps must be measured under the same conditions (owner step 10) |
| 2 | Feature classification and migration inventory | Completed | `Documentation/migration-inventory.md`: all eight fields per feature, "kept in the core" and "Unresolved" tables | none |
| 3 | App Store compliance and IPC feasibility | Completed | `Documentation/app-store-and-ipc-feasibility.md`: mechanisms compared, guidelines quoted, privacy manifest per edition (section 8), private API position (section 9), SDK version (section 10) | Five checks need a signed build (its section 4). Guidelines 2.5.1, 2.5.13, 2.5.14 and 4.2.3 are named, not quoted; the owner confirms their current wording |
| 4 | Working NotchakoExtensionKit | Completed | `Packages/NotchakoExtensionKit`: all components of the brief. Tested: 130 runtime + 18 kit tests passed | The brief's `ExtensionConnection` is called `ExtensionHostConnection` (file `ExtensionConnection.swift`) |
| 5 | Working host extension manager | Completed | `Notchako/Sources/Notchako/Settings/Extensions/ExtensionsPane.swift`, `ExtensionCard.swift`: icon, name, Experimental badge, version, description, state line, toggle, permission button, Settings…, troubleshooting text; NotchWho Test, Set Up…, Open NotchWho… and Stop. Tested: `ExtensionCardTests` | Look at the page in the running app (owner step 11). The page was only rendered off screen in a test |
| 6 | Authenticated companion communication | Partially completed | Kit: audit token, then code signature, then requirement (`ExtensionSecurityValidator.swift`); release policy now also needs the hardened runtime and refuses `get-task-allow`; the companion checks who is on its socket. Tested: kit trust, handshake and connection tests; end-to-end suite over a real socket (13 + 9 passed) | Only the development policy has run between two processes. The release policy, Team ID and App Group need signed builds (owner step 5) |
| 7 | Independent Browser Live Audio companion | Partially completed | `Extensions/BrowserLiveAudio`: own package, manifest (`dev.fnsh.notchako.audio` 1.0.0), entitlements, tests (69 + 55 passed), scheme, workflow, `known-limitations.md`; built and verified with `Distribution/build-extension.sh --native` | Not signed with a Developer ID, not notarized, never run as an app with real capture (owner steps 5 to 9) |
| 8 | Independent NotchWho companion | Partially completed | `Extensions/NotchWho`: own package, manifest (`dev.fnsh.notchwho` 0.1.0), entitlements, tests (130 + 40 passed), scheme, workflow, `known-limitations.md`; built and verified with `build-extension.sh --native` | Same signing gap. No licensed model ships, so it recognises nobody (by design). Never run with a real camera (owner steps 5 to 9) |
| 9 | Additional companions | Not applicable | `Documentation/migration-inventory.md`, "Looked at and kept in the core": none proposed, with reasons | none |
| 10 | Preserved mascot and notch animations | Completed | `Notchako/Sources/Notchako/UI/ExtensionActivities/NotchWho`: paths equal the approved design (64 × 64 canvas, 6-unit strokes, round caps and joins, sunglasses and smirk). Tested: `MascotTests`; end-to-end `notchWhoTestRunsThroughTheCompanion` checks the expressions in order. Reachable from the Test button | The owner's visual check on a real notch (owner step 11) |
| 11 | Shared activity coordinator | Completed | `Notchako/Sources/Notchako/ExtensionHost/ActivityCoordinator/ExtensionActivityCoordinator.swift`: owner, id, priority, lifetime, renewal, queue; at most 4 activities per owner; Browser Live Audio bars live at most 60 s without renewal. Tested: `ExtensionActivityCoordinatorTests`, end-to-end suite | none |
| 12 | Independent build schemes | Completed | Host schemes `Notchako-AppStore`, `Notchako-AppStore-Companions`, `Notchako-Direct`; extension schemes `NotchWho-Release`, `BrowserLiveAudio-Release`, `NotchakoExtensionKit-Tests`; `APP_STORE` and `DIRECT_DISTRIBUTION` set in `Notchako/Package.swift`. Tested: `Notchako/Distribution/test_configuration.py` (14 OK) | The host schemes wrap `scripts/xcode-build.sh`; Xcode cannot archive them (documented in `Notchako/Distribution/README.md`) |
| 13 | GitHub Actions release workflows | Partially completed | `.github/workflows/notchwho.yml`, `browser-live-audio.yml`, `extensionkit.yml`: build, test, sign, notarize, disk image, checksum, draft release only. Release jobs use the `release` environment. Tested: `test_layout.py` (one workflow per extension, drafts only, environment on secret jobs) | Never run: this repository has no remote. The `release` environment, tag protection and action pinning are owner steps 2 and 3. The host has no workflow, so there is no Direct build or release workflow |
| 14 | Existing user migration documentation | Completed | `Documentation/user-migration.md` (per edition, old Direct NotchWho data and how to remove it, going back); `Notchako/README.md` (editions, extensions, now playing per edition); `Notchako/docs/extensions.md` | none |
| 15 | Security and privacy assessment | Completed | `Documentation/security-privacy-assessment.md`: 2 medium, 10 low, 6 info findings, each now marked fixed, partly fixed or not fixed with the reason | Open items are listed in section 3 below |
| 16 | Before-and-after performance benchmarks | Partially completed | `Documentation/performance.md`: binary sizes and linked libraries before and after, extension manager cost with nothing installed, headless companion idle cost, message path speed | No measurement of the running apps (idle CPU, memory, energy, startup, camera and audio cleanup), alone or together. Needs the apps on screen (owner step 10) |
| 17 | Regression and integration test results | Partially completed | `Documentation/test-results.md`: every suite in both repositories, all four host editions, the end-to-end suite in both extension-host editions; all passed | The manual matrix (light and dark, Reduce Motion, displays, permissions, clean install, upgrade) and everything that needs a signed build (owner steps 5 to 11) |
| 18 | App Store archive inspection report | Partially completed | `Documentation/app-store-inspection.md`; `Notchako/scripts/verify-distribution.sh` (privacy manifest coverage, app group, no MediaRemote and no companion now playing in App Store builds). Findings 1 to 4 fixed | Built from local ad-hoc binaries. No signed archive or `.pkg` was inspected or validated (owner step 12) |
| 19 | Complete cross-repository file migration report | Completed | `Documentation/migration-report.md`: original and new absolute paths, action, dependency changes, build validation, reason; updated for the deleted host files and the files added in the last round | none |
| 20 | Installation and distribution instructions | Completed | `Documentation/installation.md`, `release.md`, `development.md`; `Notchako/Distribution/README.md` | Direct is packed as `Notchako-Direct.zip`, not a `.dmg` as in the brief's example; updates of Direct are by hand |
| 21 | Remaining blockers and known limitations | Completed | Section 3 of this page; `Extensions/NotchWho/known-limitations.md`; `Extensions/BrowserLiveAudio/known-limitations.md` | none |

## 2. Independent installation (addendum)

| Requirement | Status | Evidence | What remains |
|---|---|---|---|
| The kit is a development SDK, not an app the user installs | Completed | `Packages/NotchakoExtensionKit/Package.swift` has libraries only (plus a probe tool) | none |
| The kit is compiled into Notchako and each companion | Completed | `Notchako/Package.swift` (extension hosts only); `Extensions/*/Package.swift` by relative path | none |
| No extension engine inside the kit; the kit stays light | Completed | The kit imports Foundation, Security, Darwin, os and CryptoKit (SHA-256 only); no AppKit, SwiftUI, AVFoundation, Vision, Core ML or Core Audio | none |
| No central background daemon | Completed | `Documentation/architecture.md` section 1: the companion listens, the host connects, nothing else runs | none |
| Own app bundle, bundle identifier, build target, version, manifest | Completed | `Extensions/<Name>/Package.swift`, `manifest.json`, `Resources/Info.plist`; `test_layout.py` checks they agree | none |
| Own permission management | Completed | Each companion asks in its own name (`Resources/<Name>.entitlements`, usage descriptions); the host only forwards a click | Real permission requests not yet seen (owner step 7) |
| Own dependencies and resource lifecycle | Completed | Separate packages; each companion quits 20 s after nothing needs it, at once on goodbye. Tested: end-to-end suite | none |
| Own signing and notarization configuration | Completed in scripts | `Distribution/build-extension.sh <Name>`, `notarize.sh`, per-extension entitlements | Never run with a real certificate (owner steps 5 and 6) |
| Own downloadable artifact | Completed in scripts | `Distribution/package-dmg.sh <Name>` makes `<Name>-v<version>.dmg` | No signed disk image made yet |
| Own install and remove instructions | Completed | `Documentation/installation.md` ("Remove an extension"), each extension's `README.md` | none |
| Own tests | Completed | Separate test targets per extension; results in `test-results.md` | none |
| Installing one never installs the other | Completed | Separate disk images and workflows, no dependency between the extension packages. Tested: `onlyLiveAudioInstalled`, `onlyNotchWhoInstalled` | none |
| Individual releases (`NotchWho-v…dmg`, `BrowserLiveAudio-v…dmg`) | Completed in scripts | Tags `notchwho-v*`, `browser-live-audio-v*`; one workflow each | Workflows never run (owner step 2) |
| Host works with no extension | Completed | Tested: `withNothingInstalledNothingStarts` in both editions; the GitHub build and the App Store edition as shipped contain no extension code | none |
| Host finds each installed companion and shows accurate states | Completed | Launch Services lookup per approved identifier; twelve states. Tested: end-to-end suite | none |
| Each extension turned on and off on its own | Completed | One switch per card. Tested: `turningLiveAudioOff…`, `turningNotchWhoOff…` | none |
| Updates and removal handled | Completed in code | Verdict cache keyed by the bundle's identity and contents, expiring after 10 minutes; removal shows Not installed. Tested: kit discovery tests | An update over a running install not tried with real apps (owner step 11) |
| No unrelated extension as a dependency | Completed | No extension package depends on another | none |
| No extension frameworks or models in the core app | Completed | Direct links no Vision, Core ML or LocalAuthentication; App Store builds contain no NotchWho or MediaRemote code (`verify-distribution.sh`) | none |
| App Store: supported APIs only, no installing of executables, no sandbox bypass | Completed in the build | The App Store variant with companions takes only audio levels from Browser Live Audio and keeps the shipped Apple Music and Spotify now playing | App Review acceptance is Apple's decision (owner step 12) |
| Acceptance: only Notchako, only one companion, both, remove either, remove all | Completed with stand-ins | End-to-end suite with headless companions | Repeat with the real signed apps (owner step 11) |
| Acceptance: disabled or absent extensions cost nothing | Partially completed | Headless: no process, socket, thread or timer; manager adds +0.2 to +0.5 MB (`performance.md`) | Measure the running apps (owner step 10) |

## 3. Remaining blockers and known limitations

### Blockers for a release

- No build has been signed with the team's certificates or notarized. This
  blocks the release of both companions and of the extension-host editions.
- `minimumHostVersion` is `1.0.0` in both manifests. That is Notchako's current
  version, used as a placeholder: the first Direct version with the Extensions
  page has not been decided.
- The GitHub workflows have never run (no remote). The `release` environment
  they expect does not exist yet, and actions are referenced by tag, not by
  commit.
- The App Store variant with companions stays off until App Review accepts the
  companion integration. Guidelines 2.4.5(iv) and 2.5.2 are written broadly
  (feasibility section 6).

### Known limitations

Features and behaviour:

- NotchWho ships no face model, so it recognises nobody and falls back to
  native macOS authentication. It is not Face ID and never unlocks the Mac.
- A check started from NotchWho's own window (opened from Finder) is not shown
  in the notch, although the window's text says it is
  (`Extensions/NotchWho/App/NotchWhoSettingsWindow.swift`, around line 206).
  Use **Test** on the Extensions page instead.
- `NotchWhoExtensionClient.openEnrollment()` has no button; **Set Up…** opens
  NotchWho's settings window.
- In the App Store variant with companions, Browser Live Audio's card shows
  Notchako's own description, not the manifest's, because the manifest
  promises browser music that this edition does not use. That edition's Music
  pane has no "Download from GitHub" line.
- Direct reads Apple Music and Spotify through Apple Events when Browser Live
  Audio is not connected, so macOS may ask for Automation, which the earlier
  Direct never did.
- Old Direct users' NotchWho data under the host's identity is not migrated or
  removed; `user-migration.md` shows how to remove it.
- Browser Live Audio: macOS may deliver silence instead of an error when
  recording is refused, and a force-quit can leave its now-playing helper
  running for a while (`Extensions/BrowserLiveAudio/known-limitations.md`).

Code kept on purpose (two implementations across the product):

- `Notchako/Sources/Notchako/AudioLevelTap.swift` (the built-in audio tap) is
  still compiled by the App Store edition as shipped and the GitHub build.
- `Notchako/Sources/Notchako/NowPlayingAdapter.swift`,
  `Notchako/Vendor/mediaremote-adapter` and `Notchako/scripts/build-adapter.sh`
  are still used by the GitHub build (`scripts/bundle.sh`).
- Reason: those two editions have no extension host and must keep working as
  shipped. Browser Live Audio holds a copy of each. They can go only if the
  owner moves the App Store app to the companions variant and retires the
  GitHub build.

Security findings not fully fixed (details in
[security-privacy-assessment.md](security-privacy-assessment.md)):

- M2 (rest): an in-place edit that keeps the identity and size of every
  fingerprinted file is noticed only when the 10-minute verdict expires. The
  live peer check on every connection is not cached.
- L1 (rest): the release requirement still accepts Apple Development
  certificates.
- L7: a Developer ID build of NotchWho keeps its key in the login keychain
  (documented in its `known-limitations.md`).
- L8 (rest): actions are not pinned by commit; the environment and tag rules
  must be set on GitHub.
- L9: Direct still decodes companion artwork with `NSImage(data:)`.
- L10: Browser Live Audio's capture consent is a plain preference.
- I1: signed host builds do not require a pinned kit revision.
- I4: release binaries of Notchako contain the build path of `StoreShots.swift`
  (existed before this work).
- I6: whether Browser Live Audio needs the audio-input entitlement is unchecked.
- A process of the same user that holds a companion's `.lock` file without
  listening makes a new copy wait 2 s and quit (denial of service only).

Builds and size:

- Every edition records `sdk 15.0` in the executable, as the shipped App Store
  app does. This is kept on purpose so that the app looks and behaves as
  shipped. Upload validation may comment on it.
- The App Store-with-companions executable still contains Browser Live Audio's
  now-playing message types and topic names, because the contract is linked
  whole. No host code uses them.
- Notchako Direct is 8.3 % larger after `strip -x` than before, although the
  NotchWho engine left it; the kit is about as large as the engine was. A
  `-Osize` trial saved 3.2 % and is not applied.
- The extension host now links CryptoKit (the kit hashes two files of each
  companion bundle with SHA-256). The size and library counts in
  `performance.md` were measured before that change.
- Direct is distributed as a ZIP and updated by hand. There is no updater.

Documents outside this repository:

- `Notchako/report.md` still links the deleted `docs/notchwho-*.md` files.
- `Configuration/README.md` (this repository) still calls the signing values
  "repository secrets"; they belong in the `release` environment.

## 4. Steps only the owner can do

Each step needs the owner's certificates, accounts, decisions or a Mac where
apps may be launched. Paths are relative to the repository named.

1. **Review and commit the open changes.**
   In Notchako: `git status` shows `Distribution/README.md`,
   `Distribution/test_scripts.py`, `scripts/appstore-companions.sh` and
   `scripts/direct.sh`. In Notchako-Extensions: `git status` shows the changes
   to `Documentation/` and `README.md`. Read each diff (`git diff`), then
   commit.
2. **Set up GitHub for releases** (only once you decide to publish this
   repository).
   - Add the remote and push: `git remote add origin <repository URL>`, then
     `git push -u origin main`.
   - On GitHub, open **Settings > Environments > New environment**, name it
     `release`. Under **Deployment protection rules**, add yourself as a
     required reviewer. Under **Deployment branches and tags**, choose
     **Selected branches and tags** and add the tag rules `notchwho-v*` and
     `browser-live-audio-v*`.
   - In that environment, add the secrets `DEVELOPER_ID_CERTIFICATE_P12`,
     `DEVELOPER_ID_CERTIFICATE_PASSWORD`, `SIGN_IDENTITY`, `TEAM_ID`,
     `NOTARY_API_KEY_ID`, `NOTARY_API_ISSUER_ID`, `NOTARY_API_KEY`. Do not keep
     them as repository secrets.
   - Open **Settings > Rules > Rulesets > New ruleset > New tag ruleset**,
     target `notchwho-v*`, `browser-live-audio-v*` and `extensionkit-v*`, and
     restrict creation, update and deletion to yourself.
   - Push a branch (no tag) and check that the three workflows' test jobs pass.
3. **Pin the actions.** For each action, find the commit of its tag:
   `git ls-remote https://github.com/actions/checkout 'refs/tags/v4*'` and
   `git ls-remote https://github.com/actions/upload-artifact 'refs/tags/v4*'`.
   In `.github/workflows/notchwho.yml`, `browser-live-audio.yml` and
   `extensionkit.yml`, write each `uses:` as
   `actions/checkout@<40-character commit> # v4.x.y`. Then run
   `python3 Distribution/test_layout.py`.
4. **Set the required Notchako version.** Decide the first Direct version that
   has the Extensions page. Put it in `"minimumHostVersion"` in
   `Extensions/NotchWho/manifest.json` and
   `Extensions/BrowserLiveAudio/manifest.json`, then run
   `python3 Distribution/test_layout.py`.
5. **Signed pair check.**
   - In Notchako:
     `DIRECT_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' scripts/direct.sh`
   - In Notchako-Extensions:
     `SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' TEAM_ID=TEAMID Distribution/build-extension.sh BrowserLiveAudio`,
     then the same with `NotchWho`.
   - Install all three apps in `/Applications`. Open Notchako Direct >
     Settings > Extensions and turn each extension on. Expected: **Ready**,
     then **Active** while in use.
   - In Terminal: `ls -l ~/Library/Group\ Containers/TEAMID.dev.fnsh.notchako/ipc`.
     Expected: `la.sock` and `nw.sock` while each runs, plus their `.lock`
     files. Expected: no macOS question about accessing data from other apps.
   - Copy `/Applications/BrowserLiveAudio.app` to the Desktop, run
     `codesign --force --deep --sign - ~/Desktop/BrowserLiveAudio.app`, move
     the signed app out of `/Applications` and put the re-signed copy in its
     place. Expected: the Extensions page shows **Error** and the companion
     never connects. Put the signed app back afterwards.
6. **Notarize.** With a saved notary profile (`Configuration/README.md`,
   "Saving a notary profile"), in Notchako-Extensions:
   `NOTARY_PROFILE=notchako-notary Distribution/notarize.sh build/<Name>/<Name>.app`,
   then `Distribution/package-dmg.sh <Name>` and
   `Distribution/notarize.sh build/<Name>/<Name>-v<version>.dmg`. For Notchako
   Direct follow "Notarization" in `Notchako/Distribution/README.md`. Check each
   with `spctl --assess --type execute -v /Applications/<App>.app`.
7. **Real permission requests.** With the signed apps: turning an extension on
   shows no macOS request. Click **Allow Camera…** on NotchWho's card: the camera
   request names NotchWho. Click **Allow Audio…** on Browser Live Audio's card,
   then **Allow Audio Capture** in its window: the system audio request names
   Browser Live Audio. Then deny, grant and revoke each one in System Settings >
   Privacy & Security and check the card each time.
8. **Browser Live Audio tamper check.** Copy the signed app, edit
   `Contents/Resources/mediaremote-adapter.pl` in the copy (add a comment
   line), install the copy, play music. Expected: the card shows **Error** and
   Activity Monitor shows no `perl` process from it. Reinstall the signed app.
9. **NotchWho keychain and Touch ID.** With the signed NotchWho, turn it on in
   its window (macOS asks you to confirm it is you; use Touch ID). Then run
   `security find-generic-password -s dev.fnsh.notchwho.vault.v1` and note
   which keychain holds the item (finding L7).
10. **Idle performance.** Follow section 9 of
    [performance.md](performance.md) for the old and the new app under the
    same conditions, and add the numbers there.
11. **Manual matrix.** On a Mac with a notch: the NotchWho mascot through
    **Test** (every expression, sunglasses, smirk); the music bars; light and
    dark mode; Reduce Motion on; an external display; sleep and wake during a
    Browser Live Audio session; a clean install; an upgrade from the released
    Direct version; updating one companion while the other runs; removing
    each companion, then both.
12. **App Store.** For the shipped App Store edition, run your normal
    `scripts/appstore.sh` release with `TEAM_ID`, `APP_IDENTITY`,
    `INSTALLER_IDENTITY` and `PROFILE`, validate `build/AppStore/Notchako.pkg`
    in Transporter, and note any message about the SDK version or privacy
    declarations. Before the companions variant is ever submitted: decide
    what happens to the built-in bars, sign it with
    `APPSTORE_COMPANIONS_SIGN_IDENTITY` (see `Notchako/Distribution/README.md`),
    test it from TestFlight with a notarized Browser Live Audio, and write the
    App Review notes (what companions do, where to get Browser Live Audio, that
    the app works without it).
13. **Decide the retained code.** Decide whether the GitHub build is retired
    and whether the App Store app keeps its built-in bars. Then the host copies
    of the audio tap and the adapter can be removed or kept for good.
14. **Fix `Notchako/report.md`.** Remove or replace its links to the deleted
    `docs/notchwho-*.md` files (their content is in
    `Extensions/NotchWho/Documentation/`).
