# Security and privacy assessment

Scope: the shared SDK (`Packages/NotchakoExtensionKit`), the NotchWho and Browser
Live Audio companion apps (`Extensions/`), the scripts and workflows of this
repository, and the extension host in the Notchako repository (its
`Sources/Notchako/ExtensionHost`, `Configuration`, `scripts`). State reviewed:
13 December 2026, Notchako branch `feat/companion-extension-integration` at
commit 13a1df2, this repository's working tree.

Threat model used throughout:

- **Local attacker in the same user session**: any program the user runs, with
  the user's file access but without the companions' camera or audio
  permissions and without the team's signing key.
- **A compromised companion**: a companion that processes outside input (Browser
  Live Audio reads track data and artwork from any app or web page) and sends
  messages to the host.
- **Supply chain and CI**: anyone who can open a pull request or push a tag.

Root, kernel and physical attackers are out of scope.

## Summary

No blocker was found. The trust design holds up: both sides check the peer's
code signature from the kernel's audit token before any byte is read. Release
builds have exactly one trust policy (same team, allow-listed identifier,
Apple-anchored requirement; since the fixes also the hardened runtime and no
`get-task-allow`). The development policy and the
`NOTCHAKO_EXTENSION_IPC_DIR` override are absent from every release binary
checked. Nothing biometric, no audio and no credential can cross to the host.

The two medium findings are about Browser Live Audio's MediaRemote adapter,
which runs inside Apple's `/usr/bin/perl`. The new bundle verdict cache makes one
of them easier to exploit. Both are now fixed (see the status table below).

| Severity | Count |
|---|---|
| Blocker | 0 |
| High | 0 |
| Medium | 2 |
| Low | 10 |
| Info | 6 |

### Status after the fixes (13 December 2026)

Each finding below now has a **Status** line. In short:

| Finding | Status |
|---|---|
| M1 adapter environment and unchecked code | Fixed |
| M2 verdict cache misses resource changes | Fixed, with a 10-minute limit for edits that keep size and identity |
| L1 release requirement | Partly fixed: hardened runtime required, `get-task-allow` refused; Apple Development certificates still accepted |
| L2 socket squatting | Fixed |
| L3 single-instance race | Fixed |
| L4 schema failures not counted | Fixed |
| L5 unlimited activities | Fixed |
| L6 development paths in release | Fixed |
| L7 login keychain fallback | Not fixed in code; documented as a known limitation |
| L8 release from any tag | Partly fixed: the `release` environment is in the workflows; the GitHub settings and action pinning are left to the owner |
| L9 artwork decoding in the host | Not fixed |
| L10 consent as a preference | Not fixed |
| I1 to I6 | I5 resolved (folders deleted); I1, I2, I3, I4, I6 unchanged |

The tests named in the status lines all passed in the final run
([test-results.md](test-results.md)).

## Findings

### M1. The adapter's perl process inherits the environment and loads unchecked code with Browser Live Audio's permissions (medium)

- Where: `Extensions/BrowserLiveAudio/BrowserIntegration/AdapterProcess.swift` lines 37–55 (no `environment` is set, so the child inherits everything); `NowPlayingMonitor.swift` lines 95 and 115 (runs `/usr/bin/perl <script> <framework>`).
- Facts checked: `/usr/bin/perl` is signed with `flags=0x0(none)`, so it has no hardened runtime and no library validation. It loads any `MediaRemoteAdapter.framework` it is given. Perl honours `PERL5OPT` and `PERL5LIB`. A `Process` built the same way as `FoundationAdapterProcess`, started with `PERL5LIB=<dir> PERL5OPT=-MW4Probe`, ran the planted module before the script (`W4PROBE injected module ran in pid 56078`).
- Scenario: a program in the user's session runs `launchctl setenv PERL5OPT -M<module>` and `launchctl setenv PERL5LIB <its folder>`. The next time Notchako starts Browser Live Audio and now-playing is wanted, the planted module runs as a child of Browser Live Audio. macOS treats Browser Live Audio as the responsible process for that child, so the planted code can use the system audio recording permission the user granted to Browser Live Audio, and it gets MediaRemote data. A changed `Contents/Resources/mediaremote-adapter.pl` or a changed framework binary does the same thing (see M2). Macos checks neither file when perl loads it.
- Fix:
  1. Set `process.environment` to a fixed minimal dictionary, for example `["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]`. Optionally pass perl's `-T`, which also makes perl ignore `PERL5LIB` and `PERL5OPT`.
  2. Before starting the adapter, check the app's own bundle with `SecStaticCodeCheckValidity` and `kSecCSCheckNestedCode | kSecCSStrictValidate` against its designated requirement, or check the framework's signature against the same team, and compare the script with a hash built into the binary.
  3. Refuse to run the adapter when the check fails.
- Note: the old in-process adapter in the GitHub build of Notchako had the same weakness. The permission involved is now the companion's.
- **Status: fixed.** The adapter process gets only `PATH=/usr/bin:/bin`; nothing is inherited (`AdapterLaunch.minimalEnvironment`). Before every start of the adapter, Browser Live Audio checks its own bundle with `SecStaticCodeCheckValidity` (nested code, strict, all architectures; `BrowserIntegration/AdapterIntegrity.swift`). A changed signed bundle is refused, in debug builds too; the card then shows an error (`nowPlayingUntrusted`) and no adapter runs. Tested: the real wrapper runs `/usr/bin/env` with `PERL5LIB`, `PERL5OPT`, `PERLLIB` and `DYLD_*` set in the test process, and only `PATH` arrives; refusal tests; on a release build, an edited adapter script gave `-67054` and an edited framework binary `-67010`. Not yet tried on a Developer ID build. The GitHub build of Notchako still has the old weakness.

### M2. The bundle verdict cache does not notice changes to sealed resources or nested code (medium)

- Where: `Packages/NotchakoExtensionKit/Sources/NotchakoExtensionRuntime/ExtensionBundleVerdictCache.swift` lines 40–58. The fingerprint stamps only the bundle folder, `Contents`, `Info.plist`, `MacOS`, the main executable and `_CodeSignature/CodeResources`.
- Checked: I built a copy of the kit in a scratch folder, added one probe test and ran it. The probe writes a signed-looking bundle and runs discovery once. Then it rewrites `Contents/Frameworks/X.framework/Versions/A/X` and `Contents/Resources/adapter.pl` in place and runs discovery again. Result: `fingerprintEqual=true bundleChecks=1`. The second discovery reused the stored verdict and never checked the signature again.
- Scenario: Notchako has already checked Browser Live Audio once in this session. Something then rewrites the adapter script, the adapter framework or `manifest.json` inside the installed app. Notchako's next discovery returns the stored verdict, so it starts the changed app and reads the changed manifest. Before the cache, the full static check would have refused it. The check of the live peer still runs on every connection (confirmed in `ExtensionConnection.swift` line 49 and `ExtensionCompanionServer.swift` line 153). However, that check only covers the running main executable, so it cannot catch M1-style changes to resources. macOS App Management protection reduces this risk but does not remove it. Bundles outside `/Applications`, and programs the user has allowed to manage apps, are still exposed.
- Fix (any one of these):
  - Read `_CodeSignature/CodeResources` and stamp every file it lists. That costs one `lstat` per file, which is still far cheaper than hashing.
  - Stamp `Contents/Resources` and `Contents/Frameworks` recursively.
  - At least, give each stored verdict a time limit, for example 10 minutes.
  - Also do M1's self-check in Browser Live Audio itself.
- **Status: fixed.** Stored verdicts expire after 10 minutes (`ExtensionBundleVerdictCache.defaultMaximumAge = 600`). The fingerprint now includes a SHA-256 of `Info.plist` and `_CodeSignature/CodeResources`, so any re-signing changes it, and it no longer reads file dates. M1's self-check is in place too. Tested: `testAVerdictExpiresAfterItsMaximumAge` (reused at 599 s, full check at 600 s), `testAnExpiredVerdictNoLongerHidesAFailingCheck`, `testAnInPlaceEditOfTheSealedFilesIsCheckedAgain`. Left: an in-place edit that keeps the identity and size of every fingerprinted file is seen only when the verdict expires.

### L1. The release requirement accepts development-signed peers and does not require the hardened runtime (low)

- Where: `ExtensionSecurityValidator.swift` lines 83–92 (the third alternative accepts any Apple Worldwide Developer Relations leaf of the team, Apple Development certificates included) and lines 130–144 (no check of the peer's code-signing flags).
- Scenario: a build of `dev.fnsh.notchwho`, `dev.fnsh.notchako.audio` or `dev.fnsh.notchako` exists on the Mac. It is signed with the team's Apple Development certificate (an Xcode run with automatic signing), or it is team-signed without `--options runtime`. A local program starts that build with `DYLD_INSERT_LIBRARIES`, or attaches to it through `get-task-allow`, and can then pose as the companion or the host. Posing as the host lets it start a NotchWho test (the camera turns on) and receive Browser Live Audio's track data. `Distribution/verify-extension.sh` refuses such builds for anything packaged here, so the risk only applies to builds made outside the scripts.
- Fix: in the release policy, require `kSecCodeSignatureRuntime` in the peer's `kSecCodeInfoFlags`. Also refuse peers whose entitlements contain `com.apple.security.get-task-allow`. Consider dropping the development-certificate alternative from release builds.
- **Status: partly fixed.** The release policy now refuses a peer or bundle without the hardened runtime (`untrusted.hardenedRuntimeMissing`) or with `get-task-allow` (`untrusted.debuggable`). Tested: `testReleasePolicyNeedsTheHardenedRuntimeAndNoDebugging`, `testReleaseValidatorRefusesADebuggablePeerAndBundle`, and `testRealInspectorReadsTheHardenedRuntimeAndGetTaskAllow` on three ad-hoc signed copies of `/usr/bin/true`. Not changed: Apple Development certificates are still accepted (such builds normally carry `get-task-allow` and are now refused for that). Every release build of the host and the companions must keep `--options runtime`; the scripts do.

### L2. A local program can take the socket path and stop a companion from running (low)

- Where: `ExtensionSocket.swift` lines 470–485 (`clearStaleSocket` reports `alreadyListening` for any live listener) and `ExtensionHostSession.swift` lines 159–160 (an `.untrusted` peer at the socket records no failure).
- Scenario: a local program listens on `<group container>/ipc/la.sock`. When Browser Live Audio starts, it finds a live socket, believes another copy is running and quits. Notchako connects, the peer check fails and the connection closes. The Extensions page shows no specific reason. A symlink or plain file at the socket path also stops the companion from listening (`pathOccupied`). This is denial of service only: no data is exchanged with the untrusted listener.
- Fix: in `clearStaleSocket`, check the probed listener's audit token against the companion's own identity, and remove the path only when the listener is untrusted. In the host, record `.untrusted` from a live peer as an error ("Something other than <name> is answering on its socket").
- **Status: fixed.** A companion that finds an untrusted listener on its socket path reports `socketOccupiedByUntrustedProcess` instead of quitting as a second copy. The host records an untrusted peer as an error (`untrusted.unexpectedPeer`), and the card says "Another app is using <name>'s connection. Quit that app, or reinstall <name>." Tested: `testAnUntrustedListenerIsReportedNotTakenForAnotherCopy`, `testTheServerChecksWhoIsOnItsSocket`, `testAnUntrustedProcessOnTheSocketIsAVisibleFailure`; in Notchako `untrustedSocketPeerIsShownAsAnotherApp` and `anotherAppOnTheSocketIsShownOnTheCard`.

### L3. The single-instance lock can be lost when two copies start at once (low)

- Where: `ExtensionSocket.swift` lines 406–418. The listener binds, then calls `chmod`, `lstat` and only then `listen`.
- Scenario (from reading the code): copy A has bound but not yet called `listen`. Copy B probes the socket, gets `ECONNREFUSED`, unlinks A's socket file and binds its own. Both copies run. A listens on a socket file that no longer exists and quits after its idle delay. There is no security impact beyond a short duplicate process.
- Fix: take an `flock` on a lock file next to the socket before clearing or binding.
- **Status: fixed.** Each listener takes an `flock` on `<ipc>/<socketName>.lock` (`0600`, no symlinks followed) before probing, clearing or binding, and holds it until it closes. The `.lock` file stays in the folder after the companion quits. Tested: `SingleInstanceTests.testListenersRacingInOneProcessLeaveExactlyOneOwner` (40 rounds of 8 listeners); it failed on the old code and passes now. A same-user program that holds the lock without listening makes a new copy wait 2 s and quit (denial of service only).

### L4. The host never counts invalid contract messages, unlike what architecture section 5.4 says (low)

- Where: Notchako `Sources/Notchako/ExtensionHost/ExtensionHost.swift` lines 246 and 249; `LiveAudio/LiveAudioExtensionClient.swift` lines 116, 125 and 132; `NotchWho/NotchWhoExtensionClient.swift` lines 45 and 59. Each uses `try? event.decode(...)` and never calls `reportSchemaFailure`. Only status reports are counted (kit `ExtensionHostSession.swift` line 212).
- Scenario: a faulty or compromised companion keeps sending invalid `audio.nowPlaying` or activity messages. The host drops each one but never closes the connection, although the documented rule is three failures per connection.
- Fix: decode through `ExtensionHostConnection.decode(_:as:)`, which counts failures, or call `backend`'s connection `reportSchemaFailure()` on each failed decode.
- **Status: fixed.** The kit has `ExtensionHostSession.decode(_:as:)` and `reportSchemaFailure()`; every host call site now decodes through `ExtensionChannel.decode(_:as:)`, which counts failures against the live connection. Tested: `testDecodeCountsSchemaFailuresAgainstTheLiveConnection`; in Notchako `ExtensionSchemaTests`, including a real socket where three bad bodies end the connection and the card shows that the companion misbehaved.

### L5. A companion can hold any number of activities (low)

- Where: Notchako `Sources/Notchako/ExtensionHost/ActivityCoordinator/ExtensionActivityCoordinator.swift` lines 118–121. New activities are appended without a per-owner limit. Browser Live Audio's policy has no maximum lifetime (`maximumTimeToLive: nil`, line 18).
- Scenario: a compromised Browser Live Audio sends visualization requests with new identifiers and no lifetime. The host's activity list grows for as long as the connection lasts, and each change re-sorts the list and re-renders.
- Fix: limit each owner to a small number of live activities, for example 4, and refuse more with a new refusal reason. Give the visualization policy a maximum lifetime; Browser Live Audio renews its activity every 20 s already.
- **Status: fixed.** At most 4 activities per owner (`maximumActivitiesPerOwner`, refusal `.tooMany`); Browser Live Audio's visualization lives at most 60 s without renewal (it asks for 30 s and renews every 20 s). Tested: `oneOwnerHoldsAtMostFourActivities`, `barsCannotOutliveTheirRenewals`.

### L6. Development fallback paths for the adapter are compiled into release builds (low)

- Where: `Extensions/BrowserLiveAudio/BrowserIntegration/AdapterResources.swift` lines 22–46. Checked: `strings -a` on a release build of Browser Live Audio shows `Vendor/mediaremote-adapter/bin/mediaremote-adapter.pl` and `build/MediaRemoteAdapter.framework`.
- Scenario: if the bundled script or framework is missing, the app searches up to six parent folders of its executable. For an app in `~/Downloads/x/`, those folders are writable by any local program, so a planted script and framework would be run by perl (see M1).
- Fix: wrap the folder search in `#if DEBUG`. Release builds use only the copies inside the bundle.
- **Status: fixed.** The `Vendor/` and `build/` lookups are compiled in debug builds only. Checked with `strings -a` on the release binary: `Vendor/mediaremote-adapter` 0, `build/MediaRemoteAdapter.framework` 0 (the debug binary has the first one, as a control). `Distribution/verify-extension.sh` now refuses any app that contains these development-only strings.

### L7. NotchWho's vault key falls back to the login keychain in Developer ID builds (low)

- Where: `Extensions/NotchWho/Security/BiometricVault.swift` lines 234–296. The companion's entitlements (`Resources/NotchWho.entitlements`, and the app group added at signing) have no `keychain-access-groups`, so a Developer ID build always gets `errSecMissingEntitlement` and stores the key in the file-based login keychain.
- Effect: the key is then not `WhenUnlockedThisDeviceOnly`. It follows the login keychain's lock state and its backups. The sealed profile is excluded from backups, so a restored backup holds the key without the template. The profile stays encrypted at rest. The user-facing text and `Extensions/NotchWho/Documentation/security.md` describe the stricter keychain.
- Fix: either ship with a provisioning profile that grants the data protection keychain, or change the documentation and the privacy text to describe the login keychain fallback.
- **Status: not fixed in code.** The fallback is now stated in `Extensions/NotchWho/known-limitations.md`, which goes into the release notes. Which keychain a Developer ID build really uses must be checked on a signed build.

### L8. Release workflows can sign from any tagged commit (low)

- Where: `.github/workflows/notchwho.yml` and `browser-live-audio.yml`, job `release` (lines 47–55). `extensionkit.yml` has no secrets.
- Checked and fine: pull requests run only the `test` job. They get `contents: read` and no secrets, and use `pull_request`, not `pull_request_target`. Inputs reach shell steps through `env:`, never through inline `${{ }}`. The tag must equal the manifest version. Secrets are masked, the certificate is decoded under `umask 077`, and the temporary keychain is always deleted. The release is created as a draft, so publishing needs a person.
- Scenario: anyone with push access can push a `notchwho-v*` tag on a commit whose workflow or scripts were changed on a side branch. The release job then runs that code with the Developer ID certificate and notary key in its environment.
- Fix: put the signing and notary secrets in a GitHub environment with required reviewers, and use it in the `release` job. Protect `*-v*` tags. Pin third-party actions to commit hashes instead of `@v4`.
- **Status: partly fixed.** The release jobs of `notchwho.yml` and `browser-live-audio.yml` now run in the `release` environment, so a pushed tag waits for that environment's approval. `test_layout.py` requires the environment on every job that reads secrets or runs `gh release`. Left to the owner: creating the environment with reviewers and tag rules on GitHub, moving the secrets into it, tag protection, and pinning the actions by commit (this needs network access; a comment in each workflow says so). See [release.md](release.md).

### L9. The host decodes companion artwork with `NSImage(data:)` in any format (low)

- Where: Notchako `Sources/Notchako/NowPlaying.swift` line 169. The bytes come from `audio.artwork`, which is size-capped (160,000 bytes), but the format is not checked.
- Browser Live Audio decodes the untrusted original and re-encodes it as JPEG with ImageIO (`ArtworkEncoder.swift`), which is a good boundary. However, a compromised companion could send any image format, or a PDF, to the host's image decoders.
- Fix: in the host, accept only data that starts with the JPEG or PNG signature. Decode it with `CGImageSourceCreateThumbnailAtIndex` and a maximum pixel size, as the companion does.
- **Status: not fixed.** The artwork decoding in `NowPlaying.swift` is shared with the App Store edition as shipped and the GitHub build, which must not change. In the App Store edition with companions the companion's artwork can no longer reach the host at all (now playing comes from Apple Events there). Direct still takes companion artwork.

### L10. Browser Live Audio's capture consent is a plain preference (low)

- Where: `Extensions/BrowserLiveAudio/Service/LiveAudioService.swift` lines 238–247 (`settings.hasCaptureConsent`).
- Scenario: the user once allowed capture and macOS granted the permission, then the user withdrew consent inside the companion. A local program runs `defaults write` on the companion's domain to set consent again. Capture then starts the next time Notchako wants live bars, with no click.
- Fix: accept that the macOS permission is the real gate and say so in the documentation, or keep the consent flag in the companion's keychain item instead of its preferences.
- **Status: not fixed.** The macOS system audio permission remains the real gate.

### I1. The SDK revision is not pinned for signed host builds (info)

`scripts/direct.sh` and `scripts/appstore-companions.sh` in Notchako build from the sibling checkout unless `NOTCHAKO_EXTENSIONKIT_URL` and `NOTCHAKO_EXTENSIONKIT_REVISION` are set. A signed release could therefore include uncommitted SDK changes. Suggestion: require the URL and revision whenever a signing identity is given.

### I2. Model checksums prove integrity, not origin (info)

NotchWho reads models and their SHA-256 values from the same user-writable folder (`Recognition/InstalledModelCatalog.swift`). A local program could install any model with a matching manifest. Recognition grants nothing (`NotchWhoController.swift` lines 10–11), and no model is shipped, so there is no impact today. If models are ever shipped, sign the manifest or build the expected hashes into the binary.

### I3. Launch Services can be given a look-alike app (info)

`NSWorkspace.urlForApplication(withBundleIdentifier:)` may return a look-alike app with the same identifier, for example in `~/Applications`. The signature check refuses it, so this is denial of service only. There is also a short window between the check on disk and `NSWorkspace.open` in which the bundle could be swapped. The live peer check still applies afterwards.

### I4. The developer's home path is in Notchako's release binaries (info, existed before this work)

`strings -a` on both extension-host release builds shows the absolute build path of `Sources/Notchako/StoreShots.swift`, which includes the developer's home folder and user name. Suggestion: use `#fileID` instead of `#file`/`#filePath`, or remove the call site from release builds.

### I5. Build folders exist in both repositories (info)

There is a `.build` folder in both repositories, dated 12 and 13 December, before this review. Both are ignored by git. Delete them before archiving either repository. **Status: resolved;** both folders were deleted.

### I6. The audio-input entitlement may be broader than needed (info)

Browser Live Audio carries `com.apple.security.device.audio-input`, as the old App Store build did, together with `NSAudioCaptureUsageDescription`. Check on a signed build whether the system audio tap works without the microphone entitlement. If it does, drop the entitlement.

## What holds (checked)

### Trust

- Release policy (`ExtensionSecurityValidator.swift` lines 130–144): a process without a well-formed Team ID trusts nobody. Unsigned and ad-hoc peers are refused. The identifier must be on the allow-list and the team must equal this process's own team. The signature must satisfy a requirement that pins the Apple anchor, the identifier and the team. The requirement text is built only from strings that pass strict character checks (`isCodeIdentifier`, `isTeamIdentifier`), never from a manifest.
- Peer identity comes from `LOCAL_PEERTOKEN` (`ExtensionSocket.swift` lines 347–364). It is converted with `SecCodeCopyGuestWithAttributes(kSecGuestAttributeAudit)` and checked with `SecCodeCheckValidity` on every connection, before any byte is read. That happens in the host (`ExtensionConnection.swift` line 49) and in the companion (`ExtensionCompanionServer.swift` lines 153–156). An untrusted peer gets its socket closed and nothing else: no hello, no welcome and no busy slot.
- The bundle verdict cache stores only successful static checks. It re-applies the policy on every hit and never covers the live peer check. The kit's tests `BundleVerdictCacheTests` passed, including "live peer checked on every connection". M2 describes what the fingerprint misses.
- Release builds contain no development policy and no folder override. Results of `strings -a` and `nm | swift demangle` on release builds (positive control: older debug builds of both companions in the scratch folder show each string once and the `ExtensionTrustPolicy.development` symbol once):

| Release binary | `NOTCHAKO_EXTENSION_IPC_DIR` | `extensions-dev` | `ExtensionTrustPolicy.development` | other debug-only strings |
|---|---|---|---|---|
| NotchWho | 0 | 0 | 0 | `NOTCHWHO_MANIFEST` 0 |
| Browser Live Audio | 0 | 0 | 0 | `BROWSERLIVEAUDIO_SYNTHETIC` 0, `BROWSERLIVEAUDIO_MANIFEST` 0, "Synthetic Song" 0 |
| Notchako Direct | 0 | 0 | 0 | |
| Notchako App Store with companions | 0 | 0 | 0 | "notchwho" 0, "facialRecognition" 0 |

- Policy selection: Notchako debug builds always use the development policy (`RuntimeExtensionBackend.swift` lines 32–38). Companion debug builds use it only when they have no team (`NotchWhoService.swift` lines 160–166, `ServiceConfiguration.swift` lines 104–113). `scripts/direct.sh --debug` refuses a Developer ID identity, and `Configuration/Extensions.xcconfig` turns code signing off for the Xcode project. A debug build therefore cannot carry the team's signature through the scripts.

### Local IPC

- Socket folder: `<App Group container>/ipc`, created `0700`. A folder that is a symlink, is not a folder, belongs to another user or is writable by group or others is refused. The socket is `0600`. A path that does not fit `sun_path` is refused, never shortened. All descriptors are close-on-exec and ignore `SIGPIPE`. The kit tests `SocketSafetyTests` (10) passed.
- Frames: the length is checked before the body is read, and limited to 30–262,144 bytes. The reader never holds more than one frame. Bad magic, version, kind or topic close the connection. Session and strictly increasing sequence numbers are enforced, and each frame kind is allowed in one direction only. Unknown topics are ignored. `FrameCodecFuzzTests` and `ConnectionRuleTests` passed.
- Queues: at most 64 outgoing messages per connection, with at most one unsent replaceable message per topic. A queue full of messages that cannot be replaced closes the connection as overloaded. Incoming messages are bounded at 64, with back-pressure. Host commands kept for a starting companion are capped at 32.
- Timeouts: 5 s for the handshake, 8 s for a launch, keepalive ping after 15 s, connection lost after 45 s of silence, 1 s for a goodbye. Reconnects back off from 1 s to 30 s, 4 attempts at most.

### Privacy boundary

- `NotchWhoContract.swift` has only these types: phase names with an optional look direction, four booleans (`recognitionEnabled`, `modelsReady`, `hasProfile`, `busy`) and five command names. No field can hold an image, embedding, score, template, key or credential.
- `BrowserLiveAudioContract.swift`: 1–16 band levels of one byte each, track text limited to 512 characters per field, bundle identifiers, playback numbers, and artwork limited to 160,000 bytes. No field can hold audio samples. The companion re-encodes artwork as JPEG with ImageIO at a maximum of 300 px (`ArtworkEncoder.swift`). The adapter's input lines are capped at 32 MiB (`AdapterStreamParser.swift` line 16).
- Logging: the companions log only lifecycle events, command names, topics and error codes (`NotchWhoService.swift`, `LiveAudioService.swift`, `AppDelegate.swift`, `NowPlayingMonitor.swift`, `AudioLevelMonitor.swift`). There are no track titles and no face data at any level. The extension host code in Notchako has no log statements.
- NotchWho rules: there is no stored login password and no credential replay. `NativeAuthenticator` uses only `LAContext.deviceOwnerAuthentication`, with zero reuse duration. Nothing writes to the authorization database. There is no Face ID claim; the text says the opposite. The template is sealed with AES-GCM under a random 256-bit key kept in the keychain, the header is authenticated, the file is `0600` in a `0700` folder and excluded from backups. Only booleans leave the app. The NotchWho release binary has no symbol matching mock, fake, scripted or simulate, links no network framework and contains no URL. Without installed, checked models the catalog is never ready, and NotchWho shows an unavailable state.

### Permissions

- Notchako's Direct and App Store-with-companions editions have no audio tap: `nm` shows no `CATapDescription` or `AudioHardwareCreateProcessTap`. The only camera request in Notchako is the Mirror's, made when the Mirror view appears (`Camera.swift` line 56), as before this work. Turning an extension on only lets Notchako talk to the companion. Permission buttons act on a click (`ExtensionHost.requestPermission`, `openPrivacySettings`).
- NotchWho asks for the camera only through `requestPermission` and refuses `startTest` while the camera permission was never asked (`NotchWhoService.swift` lines 372–383). Browser Live Audio captures only while Notchako asks for it, the user has agreed in the companion's window, and the host has not suspended it (`desiredCapture`, `LiveAudioService.swift` line 397). A command left over from an ended connection is ignored.
- Entitlements:

| Product | Entitlements |
|---|---|
| Notchako Direct (`Configuration/Direct.entitlements`) | camera, apple-events; the app group is added when signing with a Developer ID |
| Notchako App Store with companions (`Configuration/AppStore-Companions.entitlements`) | sandbox, camera, calendars, user-selected read-only, app-scoped bookmarks, network client, apple-events and a temporary exception for Music and Spotify; no audio-input; the app group is added by `scripts/appstore-companions.sh` when it signs with a team certificate |
| NotchWho (built ad-hoc with a placeholder team) | camera, app group `<team>.dev.fnsh.notchako`; flags `adhoc,runtime` |
| Browser Live Audio (same) | audio-input, app group; flags `adhoc,runtime`; nested framework also `runtime` |

### Scripts and CI

- `Distribution/build-extension.sh` refuses any identity other than Developer ID and checks that the team matches the identity. It refuses an app group kept in the entitlements file, signs nested code first and always runs `verify-extension.sh`. That script requires the hardened runtime and refuses `get-task-allow` and `disable-library-validation`.
- `Distribution/notarize.sh` runs with `set +x`, writes the API key under `umask 077` into a `0700` temporary folder that is removed on exit, and refuses to upload anything that is not Developer ID signed.
- No workflow publishes a release. A tag creates a draft only when both signing and notary secrets exist.

## Checks run

These checks were run for the review, before the fixes. The checks behind each
fix are in its status line, and the final test results in
[test-results.md](test-results.md).

| Check | Result |
|---|---|
| Release build of NotchWho (`swift build -c release --product NotchWho`, scratch folder) | built; strings and symbols as in the table above |
| Release build of Browser Live Audio (same) | built; as above, plus the two fallback paths in L6 |
| Release builds of Notchako, `NOTCHAKO_EDITION=direct` and `NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1` | built (6,860,504 and 6,381,640 bytes); as above |
| `Distribution/build-extension.sh <Name> --native` with `TEAM_ID` set to a placeholder, on a copy of this repository | both apps built and passed `verify-extension.sh`; entitlements and flags as in the table above |
| Kit tests on a copy of the package, plus one probe test | runtime tests 110 passed (109 plus the probe), kit tests 18 passed |
| Probe: in-place edits of a nested framework and a resource | fingerprint unchanged, verdict reused (M2) |
| Probe: `Process` running `/usr/bin/perl` with `PERL5LIB`/`PERL5OPT` set | planted module ran (M1) |
| `codesign -dv /usr/bin/perl` | `flags=0x0(none)`, platform binary |

## Needs signed builds or a person at the Mac

These cannot be checked without the team's certificates, an Apple account, or a
running app with real permission prompts:

1. Release policy end to end: Direct Notchako and both companions signed with the team's Developer ID. Both sides must connect, and a copy of a companion re-signed ad-hoc must be refused (Extensions page shows an untrusted error).
2. App Group access on macOS 15 and later: the signed companions and Direct Notchako must reach `~/Library/Group Containers/<team>.dev.fnsh.notchako/ipc` without the "would like to access data from other apps" prompt. A program outside the team must get the prompt or be refused.
3. App Store-with-companions inside the App Sandbox: TestFlight build with the app group in its provisioning profile. Connecting to the companion's socket must work, and nothing outside the container must be reachable.
4. The camera prompt appears only after "Allow Camera…" is clicked. The system audio prompt appears only after capture is allowed in Browser Live Audio's window. Neither appears when an extension is turned on.
5. NotchWho's keychain in a Developer ID build: confirm the fallback in L7 and decide how to describe it.
6. Whether Browser Live Audio's system audio tap works without `com.apple.security.device.audio-input` (I6).
7. Notarization of both companions and `spctl --assess` on the stapled disk images.
