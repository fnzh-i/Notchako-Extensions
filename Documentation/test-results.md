# Regression and integration test results

This page records the test results for the companion split (deliverable 17 of
the brief). The owner ran every suite below on one Mac (macOS 27.2, Swift 6.4)
on 13 December 2026.

- Final run: all suites, one after the other, between 18:48 and 19:03.
- Trees tested: the working trees of both repositories as they stood during
  the run (Notchako on branch `feat/companion-extension-integration`). Notchako
  commit `c36c7c5` and Notchako-Extensions commit `7204cb3` were made during
  that time.
- Every build went to a scratch folder outside both repositories
  (`--scratch-path`, `NOTCHAKO_BUILD_ROOT`).
- Result of the final run: every suite passed. No test failed. After the run no
  harness process was running and no socket file was left.

"Skipped" below means the test is in the count but did not run, because the
variable it needs was not set. Such tests are listed by name.

## 1. Notchako-Extensions

Run from each package folder with `swift test --scratch-path <scratch>`, and
from the repository root for the layout checks.

| Suite | Command | Tested | Result |
|---|---|---|---|
| NotchakoExtensionKit, runtime tests | `swift test` in `Packages/NotchakoExtensionKit` | 130 tests (`NotchakoExtensionRuntimeTests`) | 130 passed, 0 failures |
| NotchakoExtensionKit, kit tests | same run | 18 tests (`NotchakoExtensionKitTests`) | 18 passed, 0 failures |
| NotchWho, engine | `swift test` in `Extensions/NotchWho` | 130 tests in 16 suites | 130 passed. This count includes the 6 tests of `QABenchmarkTests`, skipped here (they need `NOTCHWHO_QA_DIR`) |
| NotchWho, service | same run | 40 tests in 8 suites | 40 passed |
| Browser Live Audio, engine | `swift test` in `Extensions/BrowserLiveAudio` | 69 tests in 10 suites | 69 passed |
| Browser Live Audio, service | same run | 55 tests (`BrowserLiveAudioServiceTests`) | 55 passed, 0 failures |
| CompanionHarness | `swift test` in `Tools/CompanionHarness` | 15 tests in 5 suites | 15 passed |
| Repository layout | `python3 Distribution/test_layout.py` | 20 checks | OK |

What these suites cover, in short:

- Kit: frame codec and fuzzing, handshake, session and sequence rules, schema
  failures, payload limits, queues and back-pressure, trust policies, the
  bundle verdict cache (including the 10-minute limit), socket folder safety,
  the single-instance lock (`SingleInstanceTests`), discovery and the registry.
- NotchWho: the face-check engine with stand-ins for the camera and models,
  enrollment, liveness, the encrypted profile, the service rules (when to quit,
  host gone, commands) and the boundary of what may cross to Notchako.
- Browser Live Audio: band analysis, capture rules, artwork limits, the adapter
  parser, the signature check before the adapter starts
  (`SignatureCheckTests`), the minimal adapter environment, and the rule that
  an App Store host never starts the adapter (`NowPlayingGateTests`).
- CompanionHarness: arguments, phase names, the scripted engine, the camera
  stand-in, the idle delay handed to the service, and the log time stamps.
- Layout: manifests, `Info.plist` and entitlements per extension, the minimum
  Notchako version in every manifest and in the release notes, one workflow per
  extension, the `release` environment on jobs with secrets, the harness
  process check, no home paths, keys, identities or model weights in the
  repository.

## 2. Notchako, one table per edition

Run in the Notchako folder. Each edition also runs the `FluidMotion` tests
(12 tests in 2 suites, all passed in every edition).

### GitHub build (no edition variable)

| Tested | Command | Result |
|---|---|---|
| App tests | `env -u NOTCHAKO_EDITION swift test --scratch-path <scratch>` | 81 tests in 13 suites passed |
| FluidMotion | same run | 12 passed |

### App Store edition as shipped

| Tested | Command | Result |
|---|---|---|
| App tests | `NOTCHAKO_EDITION=appstore swift test --scratch-path <scratch>` | 81 tests in 13 suites passed |
| FluidMotion | same run | 12 passed |

### App Store edition with companions

| Tested | Command | Result |
|---|---|---|
| App tests | `NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1 swift test --scratch-path <scratch>` | 168 tests in 23 suites passed. This count includes the 9 end-to-end tests, skipped here (they need `NOTCHAKO_E2E_HARNESS_DIR`; they ran in section 3) |
| FluidMotion | same run | 12 passed |

### Direct edition

| Tested | Command | Result |
|---|---|---|
| App tests | `NOTCHAKO_EDITION=direct swift test --scratch-path <scratch>` | 220 tests in 25 suites passed. This count includes the 13 end-to-end tests, skipped here (they ran in section 3) |
| FluidMotion | same run | 12 passed |

### Scripts and configuration (all editions)

| Tested | Command | Result |
|---|---|---|
| Package and Xcode configuration | `python3 Distribution/test_configuration.py` | 14 tests, OK |
| Build and release scripts | `python3 Distribution/test_scripts.py` | 37 tests, OK |

The only compiler warning in the host runs is in
`Sources/Notchako/NowPlayingScripted.swift:261` ("'weak' ownership of capture
'self' differs from implicitly-captured strong reference"). That file has not
changed since commit `75efdb4`, before this work.

## 3. End-to-end suite

Command, from the Notchako-Extensions folder:
`NOTCHAKO_BUILD_ROOT=<scratch> bash Distribution/e2e.sh` (both editions, once).
It builds both harnesses, then runs Notchako's `ExtensionEndToEndTests` with
the real extension backend, the real kit and a real socket. See
[end-to-end-testing.md](end-to-end-testing.md) for how it works.

| Edition | Tested | Result | Time |
|---|---|---|---|
| Direct | 13 tests in 1 suite | 13 passed, exit 0 | 49.3 s |
| App Store with companions | 9 tests in 1 suite | 9 passed, exit 0 | 27.8 s |
| Leftovers | `Distribution/harness-processes.sh` on the run's folder, and a search for socket files in the build folder | none found | |

Scenarios and where each one ran:

| Scenario | Test | Direct | App Store with companions |
|---|---|---|---|
| Nothing installed: nothing starts, no socket folder, every extension Not installed | `withNothingInstalledNothingStarts` | passed | passed |
| Browser Live Audio: turning it on starts nothing; levels make the bars live, the visualization activity is shown, state Active, then it quits when not needed. Direct also gets the made-up track; the App Store edition gets no now playing from the companion | `liveAudioLevelsNowPlayingAndBars` | passed | passed |
| Sleep suspends the companion; wake resumes the same process | `sleepSuspendsAndWakeResumes` | passed | passed |
| The user quits the companion: not started again until the user acts | `companionQuitByTheUserIsNotStartedAgainUntilTheUserActs` | passed | passed |
| The companion is killed: noticed, activity removed, started again while still wanted | `killedCompanionIsNoticedAndStartedAgainWhileWanted` | passed | passed |
| Turning Browser Live Audio off: goodbye, it quits at once | `turningLiveAudioOffSaysGoodbyeAndTheCompanionQuits` | passed | passed |
| A second copy finds the live socket and quits | `aSecondCopyFindsTheSocketAndQuits` | passed | passed |
| A companion that breaks the protocol (bad frame, bad schema three times, wrong frame kind) is cut off | `aCompanionThatBreaksTheProtocolIsCutOff` (3 cases) | passed | passed |
| NotchWho test click: the companion starts, the phases arrive in order, the mascot shows, then it quits | `notchWhoTestRunsThroughTheCompanion` | passed | not in this edition |
| NotchWho asks for the camera only after a click | `notchWhoAsksForTheCameraOnlyAfterAClick` | passed | not in this edition |
| Turning NotchWho off: goodbye, it quits at once | `turningNotchWhoOffSaysGoodbyeAndTheCompanionQuits` | passed | not in this edition |
| Only Browser Live Audio installed | `onlyLiveAudioInstalled` | passed | not in this edition |
| Only NotchWho installed | `onlyNotchWhoInstalled` | passed | not in this edition |
| NotchWho is never looked up or started, even when installed | `notchWhoIsNeverOfferedHere` | not in this edition | passed |

## 4. Earlier runs

Earlier full runs on the same day, as the work went on, in time order. Counts
are "app tests + FluidMotion" for Notchako and "first + second test target" for
the packages. Only what each run recorded is listed.

| Suite | First full run (16:54) | Second full run (17:37) | Review-stage run (about 18:00) | Final run (18:48) |
|---|---|---|---|---|
| Kit (runtime + kit) | 91 + 17 | 109 + 18 | 109 + 18 | 130 + 18 |
| NotchWho (engine + service) | 130 + 38 | 130 + 38 | 130 + 38 | 130 + 40 |
| Browser Live Audio (engine + service) | 59 + 50 | 59 + 50 | 59 + 50 | 69 + 55 |
| CompanionHarness | not run | not run | 13 | 15 |
| Notchako, GitHub build | 80 + 12 | 80 + 12 | 80 + 12 | 81 + 12 |
| Notchako, App Store | 80 + 12 | 80 + 12 | 80 + 12 | 81 + 12 |
| Notchako, App Store with companions | 138 + 12 | 159 + 12 | 159 + 12 | 168 + 12 |
| Notchako, Direct | 169 + 12 | 197 + 12 | 197 + 12 | 220 + 12 |
| End to end, Direct | not run | 13 (52.3 s) | 13 | 13 (49.3 s) |
| End to end, App Store with companions | not run | 9 (33.0 s) | 9 | 9 (27.8 s) |
| `test_layout.py` | 14 | 14 | 14 | 20 |
| `test_configuration.py` | 13 | 13 | 13 | 14 |
| `test_scripts.py` | 18 | 18 | 18 | 37 |

All of these passed. The counts grew as tests were added: first for the
end-to-end work, then for the fixes listed in
[security-privacy-assessment.md](security-privacy-assessment.md) and
[app-store-inspection.md](app-store-inspection.md).

Things that went wrong in earlier runs, and what was done:

- End to end, review stage: the App Store-with-companions half stopped with
  "No space left on device" while building. Result after freeing space: 9
  passed. The disk, not a test, was the cause.
- End to end, another review-stage run: both editions passed (13 and 9), but the script
  exited 1. Its leftover check (`pgrep`) matched another program's command
  line. Fixed: each run now has its own folder, and
  `Distribution/harness-processes.sh` lists only harnesses started from that
  folder. `test_layout.py` checks this with look-alike processes.
- `Distribution/e2e.sh --runs 3` (while the suite was written): all six runs
  passed. Direct took 62, 55 and 50 s; App Store with companions 38, 21 and
  26 s.
- Two runs failed while the end-to-end tests were being written (a test that
  polled and missed a short state, and a grace period set too short). Both
  tests were changed; see [end-to-end-testing.md](end-to-end-testing.md).

Checks that a new test fails on the old code (run on scratch copies):

- Kit: on the code before the fixes, the single-instance race test failed
  (two owners per round), the time-stamp test failed (two checks instead of
  one), and an untrusted listener left the state Ready with no error. All pass
  on the current code. `SingleInstanceTests` and `BundleVerdictCacheTests`: 5
  runs, 26 passed each time.
- Notchako (Direct): with the activity cap, the NotchWho waiting rules and the
  schema counting reverted, 12 of the new or changed tests failed; on the
  current tree all pass.
- `test_scripts.py` against the scripts of the previous commit: 17 failures
  and 7 errors; on the current scripts 37 OK.

## 5. Builds checked

Release builds made with the scripts, ad-hoc signed, then checked with the
verifiers:

| Tested | Result |
|---|---|
| `scripts/appstore-companions.sh --native` (Notchako) | exit 0; `verify-distribution.sh appstore-companions` passed |
| `scripts/direct.sh --native` (Notchako) | exit 0; verified twice (staged app and the app read back from the ZIP) |
| `Distribution/build-extension.sh BrowserLiveAudio --native` and `NotchWho --native`, on a copy of this repository | both "Verified", ad-hoc signature, arm64; both pass the current `verify-extension.sh` |
| Shipped App Store build (`-DAPPSTORE` release binary with the shipped privacy manifest) | passes `verify-distribution.sh appstore` |
| Tampered copies of the App Store-with-companions build | wrong privacy manifest: refused (exit 1); wrong app group: refused (exit 1); untouched copy: passed |

Binary contents of these builds are recorded in
[app-store-inspection.md](app-store-inspection.md) and
[security-privacy-assessment.md](security-privacy-assessment.md).

## 6. Not tested here

These need a signed build, an Apple account, a person at the Mac or a running
app with its windows. None of them has been done yet:

- **Signed builds.** No build was signed with a Developer ID, Apple
  Distribution or Apple Development certificate. The release trust policy
  (same team, hardened runtime, no `get-task-allow`) has run only against
  test stand-ins and ad-hoc copies. The team-signed path of
  `scripts/appstore-companions.sh` and `scripts/direct.sh` (app group added,
  Team ID check) is checked only by option tests.
- **App Group.** No build has used `~/Library/Group Containers/<Team
  ID>.dev.fnsh.notchako/ipc`. Whether macOS asks the user about the group
  container is unknown.
- **Real camera and audio permission requests.** No companion app was
  launched. NotchWho's camera request and Browser Live Audio's system audio
  request were never shown. The end-to-end suite uses a scripted camera and made-up sound.
- **Keychain under Developer ID.** NotchWho's key storage in a Developer ID
  build (login keychain fallback, see the security assessment, L7) was not
  checked.
- **Touch ID.** NotchWho's native macOS authentication fallback was not used.
- **Idle CPU and memory of the running apps.** The apps were not run. Only
  headless measurements exist (see [performance.md](performance.md)).
- **App Review.** Nothing was submitted.
- **Notarization.** Nothing was notarized or stapled; `spctl` was not run on a
  notarized app.
- **GitHub workflows.** This repository has no remote, so the three workflows
  have never run.
- **The manual matrix.** Light and dark mode, Reduce Motion, external displays,
  the mascot on a real notch, permission denied then granted then revoked,
  clean install, and upgrade from the released version.
