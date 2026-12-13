# Performance: before and after

This page compares Notchako before the companion split (commit `75efdb4`) with
the split (Notchako commit `13a1df2`, this repository's working tree of
13 December 2026). It covers binary size, linked frameworks, the cost of the
extension manager with nothing installed, the idle cost of a connected
companion, and the speed of the message path.

Rules used on this page:

- Every number comes from a command that was run; the command is given.
- "Not measured" means not measured. Nothing here is an estimate presented as a
  measurement.
- Things that need the real apps running (a window, the camera, system audio,
  a signed build) were not measured. They are listed at the end with the steps
  to measure them.

`<scratch>` below is a build folder outside both repositories.

Changes made after these measurements (sizes and library counts below were
not measured again):

- The kit now hashes two files of each companion bundle with SHA-256 from
  CryptoKit, so both extension-host editions (Direct and App Store with
  companions) link CryptoKit again. The App Store edition as shipped and the
  GitHub build do not.
- `scripts/appstore-companions.sh` now strips the executable with `strip -x`
  before signing, as `scripts/direct.sh` does. Result: arm64 release
  executable 2,550,608 bytes after the strip.
- The harness logs now carry a time stamp on every line (section 7).
- In the App Store edition with companions, Notchako no longer asks Browser
  Live Audio for now playing, only for audio levels (section 9).

## 1. Conditions

| Item | Value |
|---|---|
| Machine | 10 cores, 16 GB memory, macOS 27.2 (Darwin 27.2.0) |
| Host builds | `swift build -c release --product Notchako --arch arm64 --arch x86_64 --scratch-path <scratch>/<edition>`, run in the Notchako repository with the edition variables of its `Package.swift` |
| Companion builds | `EXTENSIONS_ROOT=<copy> Distribution/build-extension.sh <Name>` on a copy of this repository (universal, ad hoc signature) |
| Baseline | App Store and Direct binaries built from `75efdb4` with `scripts/appstore.sh`'s flags (universal, release). The GitHub build ("legacy", no edition variable) of `75efdb4` was built from `git archive 75efdb4` with the command above. |
| Load | Other builds and test runs were going on at the same time (load average between 8 and 32). Time-based numbers in section 5 vary with this; all runs are shown. Sizes are not affected. |

## 2. Host executable size

All sizes in bytes. "strip -x" is the executable after `strip -x` on a copy
(local symbols removed, as `scripts/direct.sh` does). "arm64" is the arm64
slice alone (`lipo -thin arm64`).

| Edition | Before: raw | After: raw | Before: strip -x | After: strip -x | Before: arm64 strip -x | After: arm64 strip -x | Notes |
|---|---|---|---|---|---|---|---|
| GitHub build (no variable) | 8,577,928 | 8,570,552 | 3,125,184 | 3,125,200 | 1,568,712 | 1,568,720 | Unchanged within 16 bytes after stripping. |
| App Store (as shipped) | 8,488,696 | 8,465,704 | 3,057,664 | 3,057,664 | 1,533,952 | 1,533,960 | Stripped size identical. No extension code. |
| App Store with companions | (did not exist) | 12,575,336 | (did not exist) | 5,063,920 | (did not exist) | 2,524,408 | +65.6 % stripped compared with the App Store edition after the change. At the time, `scripts/appstore-companions.sh` shipped the executable unstripped; it now strips it. |
| Direct | 13,002,712 | 13,512,488 | 4,936,416 | 5,347,040 | 2,462,424 | 2,660,064 | +3.9 % raw, +8.3 % stripped, although the NotchWho engine left the binary. |

Commands: `stat -f %z`, `strip -x`, `lipo -thin arm64` on copies of
`<scratch>/<edition>/out/Products/Release/Notchako`.

Full `strip` (all symbols not needed for linking), for comparison: App Store
3,014,240; App Store with companions 4,722,832; Direct 4,980,080; GitHub build
3,081,792.

### Where the growth comes from

Machine code (`size -m` on the arm64 slice after `strip -x`):

| Section | App Store | App Store with companions | Direct before | Direct after |
|---|---|---|---|---|
| `__TEXT,__text` | 832,832 | 1,410,992 | 1,432,948 | 1,492,532 |
| `__TEXT` segment | 1,196,032 | 1,900,544 | 1,949,696 | 2,015,232 |
| `__LINKEDIT` segment | 245,760 | 491,520 | 360,448 | 507,904 |

Object code per module, arm64 (sum of `size` over the module's arm64 object
files in the build folder; same method for every column, so the columns can be
compared with each other, not with the sizes above):

| Module | Direct before | App Store with companions | Direct after |
|---|---|---|---|
| Notchako (host code) | 1,247,659 | 1,211,481 | 1,310,763 |
| NotchWho engine, in the host | 1,276,936 | – | – |
| NotchakoExtensionKit | – | 367,709 | 367,709 |
| NotchakoExtensionRuntime | – | 745,756 | 745,756 |
| BrowserLiveAudioContract | – | 128,636 | 128,636 |
| NotchWhoContract | – | – | 69,704 |

So the shared kit, compiled into the host, is about as large as the whole
NotchWho engine that left it. The runtime target is the largest part.

Trial: the App Store with companions edition built against a copy of the kit
whose four library targets use `-Osize` in release (the host target already
does): 4,900,552 bytes after `strip -x` (163,368 less, 3.2 %), arm64 slice
2,442,960 (81,448 less). Not applied to the repository.

## 3. Linked frameworks and libraries (host, arm64)

Command: `otool -L -arch arm64`.

| Edition | Before | After | Difference |
|---|---|---|---|
| GitHub build | 42 entries | 42 entries | identical |
| App Store | 42 entries | 42 entries | identical |
| App Store with companions | – | 42 entries | compared with App Store: no Accelerate, CoreAudio, libswiftAccelerate; adds Security, libswiftDarwin, libswift_errno |
| Direct | 52 entries | 42 entries | gone: Vision, CoreML, CoreImage, CoreMedia, CoreVideo, CryptoKit, LocalAuthentication, Accelerate, CoreAudio, libswiftAccelerate, libswiftCompression, libswiftCoreMedia; added: libswiftDarwin, libswift_errno |

No edition of the host links Vision, Core ML or LocalAuthentication any more.
At the time of this table no edition linked CryptoKit either. Since then the
kit uses CryptoKit for SHA-256, so the two extension-host editions link it
again (see the note at the top); the counts above were not measured again. The extension-host editions have no audio tap (`nm -arch arm64`:
0 symbols named `AudioHardwareCreateProcessTap`; the App Store edition has 1).

## 4. Companion size

| Item | NotchWho | Browser Live Audio | Command / notes |
|---|---|---|---|
| Executable, universal, raw | 7,285,320 | 4,989,440 | `stat -f %z` on the build product |
| Executable after `strip -x` | 3,575,888 | 2,627,416 | `strip -x` on a copy |
| Executable in the app (stripped and signed) | 3,598,944 | 2,653,232 | `build-extension.sh` strips with `-x` |
| arm64 slice in the app | 1,763,936 | 1,293,360 | `lipo -thin arm64` |
| Whole app, sum of file sizes | 3,603,356 | 2,959,104 | `find <app> -type f`, summed; Browser Live Audio includes `MediaRemoteAdapter.framework` (286,544) and its script |
| Whole app on disk | 3,528 KB | 2,908 KB | `du -sk` |
| Linked entries (arm64) | 42 | 33 | `otool -L`; NotchWho links Vision, CoreML, AVFoundation, CryptoKit, LocalAuthentication; Browser Live Audio links CoreAudio, Accelerate, ImageIO |
| Recognition model | none shipped | – | `Extensions/NotchWho/Models` holds only `README.md` (1,730 bytes). The app bundle has no model file. |

Installed together (Direct host executable plus both apps) is larger than the
old Direct executable alone: 5,347,040 + 3,603,356 + 2,959,104 bytes against
4,936,416. Each companion is only on disk when the user installs it.

## 5. Message path (kit, level frames)

A benchmark test was added to a copy of the kit outside the repository (not
committed) and run with
`swift test -c release -Xswiftc -enable-testing --filter PerfBench`. It uses the
real `AudioLevelsEvent` (16 bands), the real frame codec, a real Unix socket,
`ExtensionCompanionServer` on one side and `ExtensionHostConnection` on the
other, in one process. Four runs; the machine was busy (section 1).

| Measure | Run 1 | Run 2 | Run 3 | Run 4 |
|---|---|---|---|---|
| Frame on the wire | 109 bytes (80-byte JSON body) | same | same | same |
| Encode (JSON + frame), mean of 100,000 | 18.6 µs | 5.1 µs | 1.9 µs | 2.0 µs |
| Decode (frame + JSON + validation), mean of 100,000 | 26.9 µs | 7.9 µs | 3.4 µs | 3.6 µs |
| One-way latency, one frame at a time, p50 / p95 / p99 (2,900 frames) | 53.5 / 61.0 / 67.8 µs | 36.6 / 70.5 / 97.6 µs | 17.8 / 20.5 / 23.6 µs | 16.6 / 30.5 / 58.8 µs |
| Highest rate, every frame kept (20,000 frames, sender waits for queue room) | 29,934 frames/s | 39,463 | 137,711 | 112,722 |
| Highest rate, replaceable frames (20,000 sent) | 4,358 delivered | 4,447 | 6,853 | 5,916 |
| 60 frames/s for 10 s, replaceable: frames received / rate | 595 of 600 / 59.5 | 595 / 59.5 | 598 / 59.8 | 600 / 60.0 |
| Same, latency p50 / p95 / p99 / max | 198 / 284 / 625 / 2,548 µs | 220 / 431 / 902 / 2,072 µs | 281 / 453 / 1,033 / 1,877 µs | 182 / 359 / 456 / 1,528 µs |

Notes:
- Replaceable frames are coalesced by design: a level frame not yet written is
  replaced by a newer one. At 60 frames/s up to 5 of 600 were replaced. The
  sender's sleeps can wake late on a busy machine and then send several frames
  back to back; that this was the cause in these runs was not checked.
- The worst 60 frames/s latency seen (2.5 ms) is well under one 60 Hz display
  frame (16.7 ms).

## 6. Extension manager cost with no companion installed

### From the code

At launch in the editions with an extension host (`main.swift` calls
`model.extensions.start()`), with nothing installed or turned on:

- For each approved extension (two in Direct, one in App Store with
  companions): one Launch Services lookup by bundle identifier, done once,
  in a task. No folder is scanned. The signature check of a found app runs
  off the main thread.
- Four `NSWorkspace` notification observers (app launched, app quit, sleep,
  wake). They only act on the approved bundle identifiers.
- One task waiting on the registry's change stream.
- No timer, no socket, no extra thread, no app launch. Connection
  keepalives (every 15 s) exist only while a companion is connected.
- The builds without an extension host (App Store as shipped, GitHub build)
  compile none of this (section 2: unchanged size, identical libraries).

### Measured

A test was added to a copy of the Notchako repository (not committed), Direct
edition, debug build, run with
`NOTCHAKO_EDITION=direct swift test --filter W4ManagerCostTests`. It measures
the test process: 30 s with no host, then it creates `ExtensionHost` with the
real `RuntimeExtensionBackend`, calls `start()`, waits 2 s, then 60 s idle.
CPU time from `getrusage`, memory from `task_info` (physical footprint),
threads from `task_threads`, open files and sockets with `fstat`.

| Measure | Nothing installed (locator returns nothing) | Real Launch Services lookup (nothing installed on this Mac) |
|---|---|---|
| CPU for create + start + 2 s | 9.6 ms | 15.0 ms |
| Statuses after start | both Not installed | both Not installed |
| CPU while idle, 60 s, with host | 0.163 % of one core | 0.181 % |
| CPU while idle, 30 s, before the host existed | 0.178 % | 0.148 % |
| Memory (footprint) added | +480 KB after start, +512 KB after 60 s | +192 KB, +208 KB |
| Threads before / after | 5 / 5 | 5 / 4 |
| Open files / sockets after | 7 / 0 (same as before) | 7 / 0 |

The idle CPU with and without the host differs by less than the test
process's own background activity (its polling loop wakes four times a second),
so the manager's idle CPU cost is not measurable here. These numbers are for a
debug build inside a test process, not for the app.

## 7. Companion idle cost (headless stand-ins)

The real companion apps were not run (they would show windows and ask for
permissions). The headless harnesses in `Tools/CompanionHarness` run the same
companion services with fake hardware: no camera, no audio tap, no
now-playing adapter process, no AppKit. They are debug builds (they refuse to
run as release builds). The real apps will use more; these numbers are a lower
bound.

Method: a test in a copy of the kit (not committed) starts the harness with
`<scheme>://background --idle-delay 900`, connects as a host over a real
socket, completes the handshake, then stays connected and idle while sampling
the harness with `ps -o %cpu=,rss=,time=` and `ps -M` once a second for 75 s.

| Measure | notchwho-harness | liveaudio-harness |
|---|---|---|
| Launch to socket ready | 430.1 ms | 436.4 ms |
| Launch to handshake complete | 432.6 ms | 440.5 ms |
| Samples | 71 over 76 s | 70 over 76 s |
| %CPU (every sample) | 0.0 | 0.0 |
| CPU time used, first sample → last | 0:00.02 → 0:00.02 | 0:00.02 → 0:00.03 |
| Resident memory, min / mean / max | 9,536 / 10,176 / 11,792 KB | 7,072 / 8,083 / 9,792 KB |
| Threads | 2 to 6 | 4 |
| Still connected at the end | yes | yes |

The launch times include polling for the socket every 5 ms.

### End-to-end suite

`EXTENSIONS_ROOT=<copy> NOTCHAKO_BUILD_ROOT=<scratch> Distribution/e2e.sh <Notchako>`:

| Edition | Result | Time |
|---|---|---|
| Direct | 13 tests passed | 51.3 s |
| App Store with companions | 9 tests passed (second attempt; the first stopped while building because the disk was full) | 36.6 s |

When this was measured, the harness logs carried no time stamps, so section 7's
table above is the measurement of the time from launch to handshake. Every
harness line now ends with ` t=<UTC time with milliseconds>`, so later runs can
read it from the logs: the `host-connected` time minus the `launched` time. The
latest suite results are in [test-results.md](test-results.md).

## 8. Targets from the brief (section 21)

| Target | Result | Why |
|---|---|---|
| Core idle CPU overhead below 0.5 % | Not measured for the app. Manager alone: no measurable overhead. | The app cannot be launched here. In a headless test the started manager added no CPU distinguishable from the test process's own 0.15 to 0.18 % (section 6). The old app's idle samples (below) averaged 1.77 %, so the whole app should be measured before and after under the same conditions. |
| Extension manager idle RAM below 10 MB | Met (headless test) | +0.2 to +0.5 MB footprint with nothing installed (section 6). |
| Disabled camera activity: zero | Met for the extension path (headless); not measured on hardware | Nothing installed or turned off: nothing is launched, no socket, no thread (sections 6 and 7, end-to-end tests). No host edition links Vision or Core ML (section 3). The host still has its own camera code (`AVCaptureDevice`, 3 symbols in every edition) for the existing mirror feature, which is not part of the extensions. The camera light was not observed. |
| Disabled audio capture: zero | Met for the extension path (headless); not measured on hardware | Same evidence. The extension-host editions contain no audio tap (`nm`: 0 `AudioHardwareCreateProcessTap` symbols, 1 in the App Store edition) and do not link the CoreAudio framework; they still link AVFAudio and AudioToolbox, which the app uses for its sounds. |
| Disabled companion processing: zero unnecessary processing | Met (headless) | A turned-off or missing companion is not launched or contacted; the end-to-end tests check that turning one off makes it quit. |
| Idle network activity: zero for extension processing | Met by reading the code; not measured | The kit uses only `AF_UNIX` sockets; no `URLSession`, `Network` or `AF_INET` in the kit or either companion. No network monitor was run. |
| NotchWho active RAM below 100 MB | Not measured | Needs the camera. Lower bound: the headless NotchWho service idles at 9.5 to 11.8 MB. |
| NotchWho model size below 15 MB | Not measured | No model is shipped yet. The whole app is 3.6 MB. |
| Recognition latency below 1 s | Not measured | Needs a model and the camera. |
| UI responsiveness: no noticeable regression | Not measured | Needs the app on screen. Level frames arrive within 2.6 ms in every run at 60 frames/s (section 5), less than one display frame. |

### The old app's idle samples

The baseline folder holds 30 `ps` samples of the old app at idle: %CPU 0.9 to
3.8 (mean 1.77), resident memory 35,616 to 35,888 KB (mean 35,806). Which
edition, which conditions and which sampling interval were used is not
recorded with them. The new app could not be sampled the same way here, so
there is no "after" for this row yet.

## 9. Measuring the rest on a Mac with the apps

Do these on a Mac where launching the apps is fine. Use the same conditions
for the old and the new version: quit other apps, wait 2 minutes after launch,
no music playing, pointer away from the notch, notch closed.

1. Build and install the edition to measure (App Store build as you normally
   test it; `scripts/appstore-companions.sh`; `scripts/direct.sh`;
   `scripts/bundle.sh` for the GitHub build). Do the same for the released
   version or a build of `75efdb4`.
2. Sample every Notchako-related process for 2 minutes:

   ```sh
   for i in $(seq 1 120); do
     date +%s
     ps -o pid=,%cpu=,rss=,comm= -p "$(pgrep -d, -f 'Notchako|NotchWho|BrowserLiveAudio|mediaremote-adapter')"
     sleep 1
   done > idle-<edition>-<case>.txt
   ```

   Energy: `top -l 120 -s 1 -stats pid,command,cpu,mem,power | grep -E 'Notchako|NotchWho|BrowserLive|perl'`,
   or the Energy tab in Activity Monitor.
3. Cases, for each edition with an extension host:
   - no companion installed;
   - Browser Live Audio installed and turned on, Now Playing shown, nothing
     playing (in Direct it stays running while it is turned on and Now Playing
     is shown; in the App Store edition with companions it runs only while the
     live bars want audio levels);
   - the same with music playing and the bars on screen (add host + companion
     + adapter together);
   - NotchWho installed and turned on, idle (it should not be running);
   - during a NotchWho test from the Extensions page: NotchWho's resident
     memory (target below 100 MB) and the time from the click to the result.
4. Check the camera light and the microphone/recording indicator stay off in
   every case where the companion is turned off or not installed.
5. Add the numbers to this page next to the old ones.
