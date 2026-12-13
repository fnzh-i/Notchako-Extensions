# End-to-end testing

Notchako and each companion are separate processes that talk over a Unix
socket (architecture section 5). The unit tests on both sides use an in-memory
transport or play the other side inside the same process. The end-to-end tests
put the real pieces together:

- Notchako's real extension backend (`RuntimeExtensionBackend`, `ExtensionHost`)
  and the kit's runtime, in the host's test process;
- each companion's real service (`NotchWhoService`, `LiveAudioService`) in its
  own process, started by Notchako when it is needed;
- a real Unix socket between them, with the real signature checks on both ends
  under the debug-only development policy (architecture section 11).

Only the hardware and the workspace are replaced. Nothing opens the camera,
starts an audio tap or the now-playing adapter, shows a window, asks for a
permission or launches an app.

## The pieces

| Piece | Where | What it is |
| --- | --- | --- |
| `notchwho-harness` | `Tools/CompanionHarness` | `NotchWhoService` with a scripted engine and a fixed camera answer. |
| `liveaudio-harness` | `Tools/CompanionHarness` | `LiveAudioService` on its synthetic path: made-up sound through the real analysis, a made-up track, preferences in memory. With `--misbehave` it plays a companion that breaks the protocol. |
| `ExtensionEndToEndTests` | Notchako, `Tests/NotchakoTests/ExtensionEndToEndTests.swift` | The scenarios below. Skipped unless `NOTCHAKO_E2E_HARNESS_DIR` is set. |
| `Distribution/e2e.sh` | this repository | Builds both harnesses and runs the host suites for both editions that host extensions. |

The harnesses are command-line programs. They have no `NSApplication`, window,
menu bar item or Dock icon, and they refuse to run as release builds: they
trust unsigned peers, which only debug builds may do.

## Running it

```sh
Distribution/e2e.sh                                   # both editions, once
Distribution/e2e.sh ../Notchako --edition direct      # one edition
Distribution/e2e.sh --runs 3                          # repeat, to look for flaky tests
NOTCHAKO_BUILD_ROOT=<folder> Distribution/e2e.sh      # build under <folder>/e2e
```

- The Notchako repository is the first argument, else `NOTCHAKO_HOST_ROOT`, else
  `../Notchako` next to this repository.
- Everything is built under `NOTCHAKO_BUILD_ROOT/e2e`, or a new temporary folder.
  The script refuses a build folder inside either repository.
- It builds both harnesses in debug, copies them to `<build>/harnesses` together
  with each companion's `manifest.json` (as `<harness>.manifest.json`), then runs
  `swift test --filter ExtensionEndToEnd` in Notchako for:
  - Direct (`NOTCHAKO_EDITION=direct`);
  - the App Store edition with companions
    (`NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1`).
- Notchako is built against this repository's kit (`NOTCHAKO_EXTENSIONKIT_PATH`).
- Each run gets its own work folder, `<build>/work/run-<date>-<pid>/`, and
  every harness it starts runs from there.
- It prints one summary line per edition and run, writes each run's log to
  `<build>/<edition>-<run>.log`, and fails when a test fails or a harness
  process started from this run's folder is still running afterwards.
  `Distribution/harness-processes.sh <folder>` makes that check: it lists only
  harness processes whose executable path starts in that folder, so a harness
  from another run, or another program that merely mentions a harness in its
  arguments, is never counted.

To run the suites by hand, point the tests at a folder holding both
executables and both manifest copies:

```sh
cd Notchako
NOTCHAKO_EDITION=direct NOTCHAKO_E2E_HARNESS_DIR=<build>/harnesses \
  swift test --scratch-path <folder outside the repository> --filter ExtensionEndToEnd
```

| Variable | Effect |
| --- | --- |
| `NOTCHAKO_E2E_HARNESS_DIR` | Folder with `notchwho-harness`, `liveaudio-harness` and their manifest copies. Without it, or without both executables, the suite is skipped (not failed). |
| `NOTCHAKO_E2E_WORK_DIR` | Where each test's folder goes (default: the temporary folder). |
| `NOTCHAKO_E2E_KEEP` | Keep each test's folder, with every harness's output, instead of removing it. |

The normal host test runs do not set `NOTCHAKO_E2E_HARNESS_DIR`, so they report
the suite as skipped and are otherwise unchanged. Builds without an extension
host (the shipped App Store edition and the GitHub build) do not compile the file.

## What each test does

Every test builds a fresh world: its own folder, its own socket folder, its own
preferences suite, and a host with the real backend. Only two things differ from
the app:

- **The locator** reports the harness where Launch Services would report the
  app. The test assembles a small bundle for it: `Contents/MacOS/<harness>`,
  `Contents/Resources/manifest.json` (the companion's real manifest) and an
  `Info.plist` with the companion's bundle identifier, then signs that copy
  ad hoc with that identifier. The kit's checks of the bundle on disk and of the
  running peer then see the companion's identifier, as they would for the app.
- **The launcher** starts the harness executable with `Process`, passing
  `<scheme>://background` the way Launch Services passes the URL. It never uses
  `NSWorkspace` and never opens an app. It reports the start and the end of each
  process to the backend, as `NSWorkspace` notifications would.

Sleep and wake are sent by the test through the same fake workspace.

The companion checks the host with the development policy too. The test process
is not signed as Notchako, so each harness is told to also accept the test
runner's signing identifier (`--allow-host`, read from the test process's own
signature).

| Scenario | Test | Editions |
| --- | --- | --- |
| Nothing installed: nothing is launched, no socket folder appears, every extension reads Not installed. | `withNothingInstalledNothingStarts` | both |
| NotchWho: turning it on starts nothing; a test click starts the companion in the background, the handshake completes, the scripted phases arrive in order (initializing, searching, face detected, verifying, recognized, idle), the recognition activity is on screen for the whole session and then ends, the phases map to the mascot expressions (sleepy, searching, attentive, thinking, recognized, hidden), and after the grace period the companion hears goodbye and quits on its idle delay. | `notchWhoTestRunsThroughTheCompanion` | Direct |
| NotchWho ignores a test until the camera was asked for; the permission click reaches the companion, which asks (a fake that agrees), and a test then runs. | `notchWhoAsksForTheCameraOnlyAfterAClick` | Direct |
| Browser Live Audio: turning it on starts nothing; asking for levels (and, in Direct, now playing) starts it, level frames make the bars live, the visualization activity reaches the coordinator, the state is Active; when nothing wants it any more it quits on its idle delay. In Direct the made-up track arrives; in the App Store edition with companions no now playing reaches Notchako from the companion. | `liveAudioLevelsNowPlayingAndBars` | both |
| Sleep: the companion is suspended, its activity and live levels go; wake resumes the same process and everything comes back. | `sleepSuspendsAndWakeResumes` | both |
| The user quits the companion (`SIGTERM`, the harness's Quit): goodbye `shutdown`, shown as stopped by the user, not started again on its own; turning it off and on starts it again. | `companionQuitByTheUserIsNotStartedAgainUntilTheUserActs` | both |
| The companion is killed (`SIGKILL`): the host announces the end, reports the connection as lost with an error, removes the activity and levels, and, because it is still wanted, starts and reconnects it. | `killedCompanionIsNoticedAndStartedAgainWhileWanted` | both |
| Turning an extension off: `shutdown` and goodbye; the companion quits at once (its idle delay is set to 120 s, so a quick exit can only come from the goodbye). | `turningLiveAudioOffSaysGoodbyeAndTheCompanionQuits`, `turningNotchWhoOffSaysGoodbyeAndTheCompanionQuits` | both / Direct |
| A second copy finds the live socket and quits with status 3; the first keeps serving. | `aSecondCopyFindsTheSocketAndQuits` | both |
| Only one companion installed: the other reads Not installed and nothing of it is launched or listening. In the App Store edition with companions NotchWho is never looked up or launched, even when an app with its identifier is installed. | `onlyLiveAudioInstalled`, `onlyNotchWhoInstalled` (Direct), `notchWhoIsNeverOfferedHere` (App Store with companions) | both |
| A companion that breaks the protocol after the handshake (bad frame magic, three status reports that fail validation, a frame kind only the host may send) is cut off and shown as Disconnected because it misbehaved. | `aCompanionThatBreaksTheProtocolIsCutOff` (3 cases) | both |

After every test, whatever happened in it, the host says goodbye as it does
when Notchako quits; any harness still running gets `SIGTERM` and then
`SIGKILL`; and the test checks that no harness process and no socket file were
left behind.

Waits are on conditions, never fixed sleeps, with generous limits (90 seconds
for a start or an exit), because timers on a busy Mac can fire late. The few
fixed pauses check that something did *not* happen.

### Socket paths

A socket address holds at most 104 bytes. A test folder deep inside a build
folder is too long for that, so the test then reaches it through a short
symbolic link in the temporary folder (`nke-<id>`) that points at the test
folder. The socket folder itself is a real folder, as the kit requires. The link
is removed with the test.

## The harnesses

Both take the socket folder from `NOTCHAKO_EXTENSION_IPC_DIR` and refuse to
start without it, so they never touch the private folder a real debug companion
would use.

```
notchwho-harness [--background | --settings | notchako-notchwho://background]
                 [--manifest <file>] [--idle-delay <seconds>] [--allow-host <identifier>]…
                 [--script <phase,phase,…>] [--phase-interval <seconds>] [--result-hold <seconds>]
                 [--camera granted|denied|restricted|notDetermined]

liveaudio-harness [--background | --settings | notchako-liveaudio://background]
                  [--manifest <file>] [--idle-delay <seconds>] [--allow-host <identifier>]…
                  [--misbehave frame|schema|kind]
```

| Option | Default | Meaning |
| --- | --- | --- |
| `--manifest` | the bundle around the executable | The companion manifest to send in the welcome. |
| `--idle-delay` | 20 | Seconds without a host, window or session before quitting (architecture section 9). |
| `--allow-host` | none | Also accept this signing identifier as Notchako. Repeatable. |
| `--script` | `initializing,searching,faceDetected,verifying,recognized` | The phases of one session. Liveness challenges are written `livenessChallenge-left` and so on. |
| `--phase-interval` | 0.3 | Seconds each phase stays. |
| `--result-hold` | 0.5 | Seconds the last phase stays before the engine goes idle. |
| `--camera` | granted | The camera answer. Asking for access turns `notDetermined` into `granted`, as if the user agreed. |
| `--misbehave` | none | Complete the handshake, then break the protocol in one way, then quit once the host hangs up. |

They follow the companion rules of architecture section 9 that make sense
without a window: the socket is the single-instance lock, they quit at once
after a goodbye for quitting or turning off, and otherwise after the idle delay.
`SIGTERM`, `SIGINT` and `SIGHUP` go through the same path as the app's Quit:
the service stops, a connected host hears goodbye `shutdown`, and the socket
file is removed.

Each prints one line per event on standard error,
`<tool> <event> [key=value…] t=<time>`. The time is UTC with milliseconds
(ISO 8601), so lines from the host test and both harnesses can be compared. The
time from launch to handshake is the `host-connected` time minus the `launched`
time.

```
notchwho-harness launched pid=… mode=background idle-delay=2.0 t=2026-12-13T10:39:33.627Z
notchwho-harness listening socket=…/ipc/nw.sock t=…
notchwho-harness host-connected t=…
notchwho-harness test-started t=…
notchwho-harness phase name=initializing t=…
…
notchwho-harness host-gone t=…
notchwho-harness quit-requested t=…
notchwho-harness exit status=0 reason=quit t=…
```

Other events: `suspended`, `resumed`, `host-camera busy=…`, `camera-requested`,
`window-requested screen=…` (no window is shown), `test-cancelled`,
`capture state=…`, `now-playing following=…`, `status state=… detail=…`,
`fault-sent fault=…`, `host-closed`, `signal name=…`, `could-not-listen problem=…`.

| Exit status | Meaning |
| --- | --- |
| 0 | Quit the way the app would (idle, a goodbye, `shutdown`, a signal). |
| 2 | Bad arguments, no `NOTCHAKO_EXTENSION_IPC_DIR`, or a release build. |
| 3 | Another copy holds the socket. |
| 4 | Listening failed for another reason (manifest, socket folder). |

The harness package has its own unit tests (arguments, phase names, the
scripted engine, the camera fake, the idle delay, the log time stamps):

```sh
cd Tools/CompanionHarness
swift build --build-tests --scratch-path <folder outside the repository>
swift test --skip-build --scratch-path <same folder>
```

## Known gaps

- Only the development trust policy runs here. Team signatures, the App Group
  container and the release policy need signed builds of both sides.
- The companions' app layers (windows, menus, Launch Services URLs, sleep
  observers, the capture indicator) are not part of the harnesses.
- Browser Live Audio's now-playing adapter is not started by the harness, so
  the adapter's own signature check runs only in the companion's unit tests.
- The tests run sequentially. One full run of both editions takes about a
  minute and a half once everything is built.

## Results

The latest results of every suite are in [test-results.md](test-results.md).
Final run, 13 December 2026: `Distribution/e2e.sh` (both editions, once):
Direct 13 tests passed in 49.3 s, App Store with companions 9 tests passed in
27.8 s; harness package 15 tests in 5 suites passed; no harness process and no
socket file left.

First recorded on 13 December 2026, on this Mac, with the commands above,
when the suite was written:

- Harness package: debug build with tests, no warnings; 13 unit tests in 4 suites passed.
- `Distribution/e2e.sh` (both editions, once): Direct 13 tests passed (the protocol
  test counts as one, with 3 cases), App Store with companions 9 tests passed.
- `Distribution/e2e.sh --runs 3`: all six runs passed. Direct took 62, 55 and 50
  seconds; App Store with companions 38, 21 and 26 seconds.
- `NOTCHAKO_EDITION=direct swift test --filter ExtensionEndToEnd` without
  `NOTCHAKO_E2E_HARNESS_DIR`: the suite and its 13 tests were reported as skipped.
- After the runs no harness process was running (checked then with `pgrep`;
  the script now uses `Distribution/harness-processes.sh`) and no socket file
  or short link was left.
- Two earlier runs, while the tests were being written, failed. One was a test
  that sampled the page state by polling and missed the brief Disconnected state
  before the reconnect; it now listens to the backend's reports instead. In the
  other, the NotchWho grace was set to 1 second for speed: the grace ran out
  before the newly started companion sent its first phase, Notchako let it go and
  the companion cancelled the test. The tests now use the app's 10-second grace.
