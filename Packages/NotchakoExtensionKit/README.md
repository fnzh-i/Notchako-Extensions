# NotchakoExtensionKit

The shared Swift package between Notchako and its companion apps. It is
compiled into the host and into each companion. It is not an app, not a daemon,
and never installed on its own.

It contains no AppKit, SwiftUI, AVFoundation, Vision, Core ML or Core Audio.
The runtime uses only Foundation, Security, Darwin, Dispatch and `os`.

The design decisions behind it are in `../../Documentation/architecture.md`
(sections 5 and 6).

## Targets

| Target | What it holds |
|---|---|
| `NotchakoExtensionKit` | Value types and the wire format: manifest, descriptor, capabilities, permissions, compatibility, lifecycle, activities, commands, events, errors, frames. Foundation only. |
| `NotchakoExtensionRuntime` | Sockets, the connection on both ends, signature checks, discovery, the registry and the host session helper. |
| `NotchWhoContract` | The messages NotchWho and Notchako exchange, NotchWho's allow-list entry and its `facialRecognition` capability. |
| `BrowserLiveAudioContract` | The messages Browser Live Audio and Notchako exchange, and its allow-list entry. |

Anything that names one companion lives in that companion's contract target,
never in the core kit. A host built without NotchWho does not link
`NotchWhoContract`, so its binary carries nothing NotchWho-specific. That is
why `ExtensionCapability.facialRecognition` is declared in `NotchWhoContract`:
code that imports it still writes `.facialRecognition`, and the value on the
wire is still `"facialRecognition"`.

`Tools/extensionkit-probe` is a small command-line tool for checking a
connection by hand (see below).

## How the host uses it

The host keeps one `ExtensionRegistry` for its approved descriptors, and one
`ExtensionHostSession` per extension. It implements two small protocols with
`NSWorkspace`: `ExtensionLocating` (find the app by bundle identifier) and
`ExtensionLaunching` (open it in the background).

```swift
let validator = ExtensionSecurityValidator()            // release trust policy
let registry = ExtensionRegistry(descriptors: [BrowserLiveAudioExtension.descriptor])
let session = ExtensionHostSession(
    descriptor: BrowserLiveAudioExtension.descriptor,
    host: ExtensionHostIdentity(bundleIdentifier: "dev.fnsh.notchako.direct", version: ExtensionVersion(2, 0, 0)),
    registry: registry, locator: workspaceLocator, launcher: workspaceLauncher, validator: validator,
    socketDirectory: { try ExtensionSocketDirectory.resolve(teamIdentifier: validator.ownTeamIdentifier) },
    acceptedEventTopics: ExtensionKitTopics.events.union([AudioLevelsEvent.topic, NowPlayingEvent.topic]),
    isNeeded: { await model.wantsLiveAudio })

// When the companion is needed (never at launch, never while it is off):
try await session.ensureConnected()
try await session.send(ExtensionCommand(AudioCaptureCommand(enabled: true)))

for await item in session.events {
    switch item {
    case .connected: break
    case .event(let event):
        if let levels = await session.decode(event, as: AudioLevelsEvent.self) { bars.show(levels.levels) }
    case .disconnected: activities.removeAll(owner: BrowserLiveAudioExtension.identifier)
    }
}

// Turning it off, or quitting:
try await session.send(ExtensionCommand(ExtensionLifecycleCommand(action: .shutdown)))
await session.disconnect(.disabled)
```

The Extensions page reads `registry.snapshot()` or `registry.changes()`. The
state it shows is always `record.state`, which is derived from the facts in
`ExtensionLifecycle`. The host still records the user's choice with
`registry.setPreference`.

Lower-level pieces exist for hosts that need them: `ExtensionDiscovery`,
`ExtensionSocketTransport.connect` and `ExtensionHostConnection.open`.

`session.decode(_:as:)` counts an event that fails validation against the
live connection, like `connection.decode(_:as:)`; three of them close it.
Prefer it to `try? event.decode(...)`, which counts nothing.

Discovery and every connection attempt check the companion's signature on
disk. That check reads and hashes the whole app, so the validator remembers a
passed verdict in `validator.bundleVerdicts` (an `ExtensionBundleVerdictCache`,
shared by copies of the validator, at most 8 apps). The verdict is reused only
while the app's fingerprint is unchanged, and for at most ten minutes
(`maximumAge`). The fingerprint is the file identity (device and inode) of the
app folder, `Contents`, `Contents/MacOS` and the main executable, the
executable's size, and the identity and SHA-256 of `Contents/Info.plist` and
`Contents/_CodeSignature/CodeResources`. Updating, re-signing or replacing the
app changes it, and the next check is a full one. An edit in place that keeps
every one of those files as it was (a sealed resource, or nested code) is
caught by the full check once the ten minutes are up. A failed check is never
remembered. The check of the running companion on each connection is never
cached. Pass `bundleVerdicts: nil` to check every time, or call `removeAll()`
to start over.

The fingerprint reads no file dates. A companion lives outside the host's
containers, and file dates there are a "required reason" API for which the
host's privacy manifest has no fitting reason. Discovery reads the manifest
the same way (`URLResourceValues` and `open`/`read`, no `stat`).

When the process on the companion's socket fails the peer check although the
app on disk passed, the session throws `untrusted(.unexpectedPeer)` and records
it with `registry.setFailure`, so the Extensions page shows an error instead
of nothing. It stays until a connection succeeds.

## How a companion uses it

```swift
let validator = ExtensionSecurityValidator()
let server = ExtensionCompanionServer(
    manifest: try ExtensionDiscovery.readManifest(inBundleAt: Bundle.main.bundleURL),
    socketName: BrowserLiveAudioExtension.descriptor.socketName,
    directory: try ExtensionSocketDirectory.resolve(teamIdentifier: validator.ownTeamIdentifier),
    validator: validator,
    status: ExtensionStatusReport(state: .ready, permissions: [.systemAudioCapture: .notDetermined]),
    acceptedCommandTopics: ExtensionKitTopics.commands.union([AudioCaptureCommand.topic]),
    onHostConnected: { _ in idleTimer.cancel() },
    onHostGone: { _ in idleTimer.start() })

do {
    try server.start()
} catch ExtensionSocketError.alreadyListening {
    // Another copy is running: hand over and quit.
} catch ExtensionSocketError.socketOccupiedByUntrustedProcess {
    // Something not signed like this app holds the socket: report it, do not
    // quit as if it were another copy.
}

for await command in server.commands {
    if let capture = server.decode(command, as: AudioCaptureCommand.self) { tap.setActive(capture.enabled) }
}

// From the audio callback, at most the requested rate:
try? server.send(ExtensionEvent(AudioLevelsEvent(levels: levels, signal: true)), replaceable: true)
```

`server.updateStatus(_:)` sends a new status report to the host (and keeps it
for the next welcome). `server.decode(_:as:)` and
`connection.decode(_:as:)` count a message that fails validation against the
connection. Three of them close it.

## The security model, in plain words

- **Local only.** The companion listens on a Unix domain socket inside the
  shared App Group folder of the team (`<Team ID>.dev.fnsh.notchako/ipc`). No
  network port, no background service, no launch agent. The folder is created
  readable by this user only. A folder that is a symbolic link, belongs to
  someone else or can be written by others is refused. The socket file can only
  be opened by its owner.
- **Both sides check who is on the other end before reading anything.** The
  kernel reports the peer's audit token. Its code signature must chain to
  Apple, belong to this app's own team, and carry an allowed identifier. The
  team and identifier are pinned inside the code requirement, so the check
  cannot be satisfied by a different signer. The host accepts only the
  extension's own bundle identifier; a companion accepts only Notchako.
- **Release builds also need a locked-down peer.** The peer's signature must
  turn on the hardened runtime (`codesign --options runtime`) and must not
  carry `com.apple.security.get-task-allow`
  (`untrusted.hardenedRuntimeMissing`, `untrusted.debuggable`). Without them
  another process of the same user could inject code into the peer or attach
  to it and speak with its signature. A release build signed with an Apple
  Development certificate from Xcode usually carries `get-task-allow`, so use
  debug builds of both sides for local trials.
- **One copy per companion.** The listener holds `flock` on
  `<socket name>.lock` in the socket folder from before it probes, clears or
  binds the socket until it closes, so two copies started at the same moment
  cannot both decide the socket is stale. A second copy that finds a trusted
  listener fails with `alreadyListening`. If whatever listens is not signed
  like the companion itself, `server.start()` fails with
  `socketOccupiedByUntrustedProcess` instead, so the companion can say so. The
  lock file stays in the folder after the companion quits; that is expected.
- **An app without a team trusts nobody.** A release build that is unsigned or
  ad-hoc signed has no team identifier, so it rejects every peer
  (`untrusted.hostUnsigned`).
- **The manifest is not proof of anything.** It is read only after the
  signature passed, and only for display and compatibility.
- **Every frame is checked.** A wrong session, a sequence that does not
  increase, a frame kind from the wrong side or an oversized frame ends the
  connection. A length prefix over 256 KiB ends it before any of the body is
  read. Unknown topics are ignored.
- **Nothing grows without bound.** Outgoing messages wait in a queue of 64.
  A replaceable message (levels, phases) drops its unsent older copy and
  joins the back of the queue, so messages arrive in the order they were
  sent: a newer phase never overtakes a result queued before it. A queue
  full of messages that cannot be replaced closes the connection as
  overloaded. Messages queued before a goodbye are still sent, in order. Reading pauses when the consumer falls behind.
- **No timers while idle.** Keepalive runs only while connected. Reconnecting
  after a crash happens a few times with growing delays, and only while the
  host still needs the companion.

### Required-reason APIs in the runtime

For the host's and the companions' privacy manifests. These are every call in
`Sources/NotchakoExtensionRuntime` to an API on Apple's required-reason list:

| Category | Where | What it touches |
|---|---|---|
| File timestamp (`lstat`) | `ExtensionSocket.swift`, `ExtensionSocketDirectory.prepare` and `check` | The socket folder: `ipc` inside the App Group container (debug builds only: the override or the caches folder). |
| File timestamp (`lstat`) | `ExtensionSocket.swift`, `ExtensionSocketListener.init`, `close` and `clearStaleSocket` | The socket file inside that folder. |

Only the type, owner, permissions, device and inode are read; no date is
used. There is no use of system boot time (`systemUptime`,
`mach_absolute_time`; the clock is `ContinuousClock`), disk space or user
defaults in the runtime.

### Development builds

Debug builds (and only debug builds, `#if DEBUG`) can use
`ExtensionTrustPolicy.development`: same user, an allowed identifier when the
peer has one, no signature required. Debug builds also fall back to
`~/Library/Caches/dev.fnsh.notchako.extensions-dev/ipc` when they have no team,
and honour `NOTCHAKO_EXTENSION_IPC_DIR`. A release build has none of these:
there is no setting, variable or file that selects them.

## Running the tests

From this folder, with a build folder outside the repository:

```sh
swift build --scratch-path <build folder>
swift test  --scratch-path <build folder>
swift build -c release --scratch-path <build folder>
```

The tests use fakes for code identities, an in-memory transport, a manual
clock and real Unix sockets in short-named temporary folders. They
start no apps and ask for no permission.

## The probe

`extensionkit-probe` speaks the protocol from the command line, so you can
check a connection without the real apps.

```sh
# Terminal 1: pretend to be Browser Live Audio and send five level events to the first host.
extensionkit-probe companion --dir <socket folder> --extension liveaudio --events 5 --seconds 60

# Terminal 2: connect as a host, ask for a status report, print what arrives for three seconds.
extensionkit-probe host --dir <socket folder> --extension liveaudio --command reportStatus --seconds 3
```

It prints one line per event (`listening`, `host`, `command`, `sent`,
`welcome`, `event`, `host-gone`, `end`) and exits with a non-zero status on
any error. The socket folder must be private to you (`mkdir -m 700`).

A release build of the probe uses the release trust policy, so two unsigned
copies refuse each other (`untrusted.hostUnsigned`). A debug build adds
`--development` and `--allow-identifier <id>`. The linker gives the probe an
identifier of its own, which is not on any allow-list. Read it with
`codesign -dv <probe>` and pass it to both sides:

```sh
ID=$(codesign -dv <probe> 2>&1 | sed -n 's/^Identifier=//p')
extensionkit-probe companion --dir <folder> --extension notchwho --development --allow-identifier "$ID"
extensionkit-probe host      --dir <folder> --extension notchwho --development --allow-identifier "$ID"
```
