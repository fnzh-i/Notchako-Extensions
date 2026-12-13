# Architecture

Notchako stays a small notch app. Optional, heavy or permission-hungry features
live in separate companion apps that the user installs one at a time.

**Small notch. Endless possibilities. Install only what you need.**

## 1. The three pieces

| Piece | Where | What it is |
|---|---|---|
| Notchako (host) | `Notchako` repository | The notch app. Draws everything, owns settings, finds and talks to companions. Works with zero companions. |
| Companions | `Notchako-Extensions/Extensions/<Name>` | One ordinary Mac app per extension. Does the processing, owns its own permissions and data. |
| NotchakoExtensionKit | `Notchako-Extensions/Packages/NotchakoExtensionKit` | Swift package compiled into the host and into every companion. Not an app, not a daemon. |

Rules that hold everywhere:

- The host never loads companion code. A companion is a separate process the host talks to.
- A companion sends typed data and picks from activities the host already knows how to draw. It never sends views or code.
- There is no shared background service. Each companion runs only while it is needed.
- Installing one companion never installs or starts another.

## 2. Who owns what

| | Host (Notchako) | NotchWho companion | Browser Live Audio companion |
|---|---|---|---|
| Notch drawing, animation, mascot, music bars | yes | no | no |
| Extensions settings page | yes | no | no |
| Camera, Vision, Core ML, liveness, enrollment, face profile | no | yes | no |
| Camera permission | mirror only | yes | no |
| System audio capture, FFT, band levels | no (see §9) | no | yes |
| Now playing from any app (MediaRemote adapter) | no; Direct shows what the companion reports | no | yes |
| Now playing from Apple Music and Spotify (Apple Events) | yes (the only source in the App Store editions) | no | no |
| Its own settings window | n/a | yes | yes |

## 3. Package layout

`Packages/NotchakoExtensionKit` holds four library targets:

| Target | Depends on | Contents |
|---|---|---|
| `NotchakoExtensionKit` | Foundation | `ExtensionManifest`, `ExtensionDescriptor`, `ExtensionCapability`, `ExtensionPermission`, `ExtensionCompatibility`, `ExtensionLifecycle`, `ExtensionActivity`, `ExtensionCommand`, `ExtensionEvent`, `ExtensionError`, the frame format |
| `NotchakoExtensionRuntime` | the above, Security, Darwin, CryptoKit (SHA-256 only) | `ExtensionTransport`, `ExtensionHostConnection` (file `ExtensionConnection.swift`), `ExtensionCompanionServer`, `ExtensionDiscovery`, `ExtensionRegistry`, `ExtensionSecurityValidator`, `ExtensionBundleVerdictCache` |
| `NotchWhoContract` | `NotchakoExtensionKit` | Messages NotchWho and Notchako exchange |
| `BrowserLiveAudioContract` | `NotchakoExtensionKit` | Messages Browser Live Audio and Notchako exchange |

None of them imports AppKit, SwiftUI, AVFoundation, Vision, Core ML or Core Audio.

Each extension is its own Swift package (`Extensions/<Name>/Package.swift`) with
its own version, manifest, tests, bundle identifier and release. It depends on
the kit by relative path.

The repository root also has a `Package.swift`. Swift Package Manager only reads
a manifest at the root of a repository it fetches by URL, so that file re-exports
the kit for pinned remote builds. It points at the same sources and copies nothing.

## 4. Editions of the host

Separation is decided when the app is compiled, not by a switch at run time.

| Edition | How it is selected | In-process audio tap | MediaRemote adapter | In-process NotchWho | Extension host |
|---|---|---|---|---|---|
| App Store (as shipped) | `NOTCHAKO_EDITION=appstore` | yes | no | no | no |
| App Store with companions | `NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1` | no | no | no | yes |
| Direct | `NOTCHAKO_EDITION=direct` | no | no | no | yes |
| GitHub build (unchanged) | no variable | yes | yes | no | no |

`EXTENSION_HOST` is the compilation condition for everything in the last column.
A build without it contains no extension code, links no kit, and has no
Extensions page.

The App Store edition keeps shipping exactly what it ships today until two things
are decided outside the code: whether App Review accepts the companion
integration, and whether the built-in live audio bars should leave the App Store
app. The second variant exists so that switch is one environment variable.

One build never has two live copies of a feature: a variant either compiles the
in-process audio tap and adapter or it compiles the extension host, never both.
The in-process files (`AudioLevelTap.swift`, `NowPlayingAdapter.swift`,
`Vendor/mediaremote-adapter`, `scripts/build-adapter.sh`) stay in the host
repository for the two variants in the table that have no extension host. They
can go only if the owner moves the App Store app to the companions variant and
retires the GitHub build. The old in-process NotchWho sources were deleted; the
migration report records both.

Now playing differs between the two extension hosts. Direct shows what Browser
Live Audio reports (any app, browsers included). The App Store variant with
companions keeps exactly the shipped App Store source, Apple Music and Spotify
through Apple Events, and takes only audio levels and the visualization
activity from Browser Live Audio (section 12).

## 5. How the two sides talk

### 5.1 Options considered

| Mechanism | Verdict | Why |
|---|---|---|
| XPC service embedded in the host | Rejected | An embedded XPC service is part of the host bundle. It cannot be an independently installed and updated app, and it would ship extension code in the App Store binary. |
| Mach service through launchd (`NSXPCListener(machServiceName:)`) | Rejected for now | Needs every companion to register a launch agent. That means a background item the user must approve, a process launchd may start on its own, and a lookup that the sandbox only allows for names inside the app group. It is the heaviest option for the user. |
| Unix domain socket inside a shared App Group container | **Chosen** | Local only, no port, no daemon, no launch agent. Works for a sandboxed host and for Developer ID companions. The kernel reports who is on the other end, so both sides can check the peer's code signature. |
| Localhost TCP | Rejected | Any local process can connect or squat the port, and the host would need a network entitlement used as a server. |
| Distributed notifications | Rejected | Broadcast to every process, unauthenticated, and not available to a sandboxed app for arbitrary payloads. |
| Apple Events between the apps | Rejected | Needs an Automation prompt per companion and gives no streaming channel. |

### 5.2 The channel

- The companion listens; the host connects. The App Store host therefore never acts as a server.
- Socket path: `<App Group container>/ipc/<socketName>.sock`. The App Group is `<Team ID>.dev.fnsh.notchako`. The Team ID is read from the running app's own code signature.
- The directory is created `0700`, the socket `0600`. Both sides refuse a directory that is a symlink, is not owned by the current user, or is writable by others.
- `sun_path` holds 104 bytes, so socket names are short (`nw`, `la`). A path that does not fit is an error, never truncated.
- Unsigned development builds have no Team ID. Debug builds only (`#if DEBUG`) fall back to `~/Library/Caches/dev.fnsh.notchako.extensions-dev/ipc`, or to `NOTCHAKO_EXTENSION_IPC_DIR` when set. Release builds have no fallback: no Team ID means no connection.

### 5.3 Who is on the other end

Both sides check the peer before any message is read.

1. Read the peer's audit token from the socket (`LOCAL_PEERTOKEN`).
2. Turn it into a code object (`SecCodeCopyGuestWithAttributes`) and check its validity against a requirement.
3. Accept only when all of these hold:
   - the signature is valid and chains to Apple (`anchor apple generic`);
   - the peer's Team ID equals this process's own Team ID;
   - the peer's bundle identifier is on the allow-list: the host accepts only the descriptor's `bundleIdentifier`; a companion accepts only `dev.fnsh.notchako` and `dev.fnsh.notchako.direct`;
   - the peer runs with the hardened runtime and does not carry `get-task-allow`.

Before starting a companion, the host runs the same check on the app bundle on
disk (`SecStaticCode`), so an untrusted app is never launched by Notchako. A
passed bundle check is remembered for at most 10 minutes, keyed by the bundle's
file identities and sizes and a SHA-256 of its `Info.plist` and
`_CodeSignature/CodeResources`. The live peer check is never remembered.

A companion that finds another program listening on its socket path does not
take it for a second copy: it checks that listener's signature and reports the
problem. The host shows an untrusted peer on the socket as an error on the
companion's card.

`manifest.json` plays no part in this. It is display metadata, read only after
the signature passes.

Debug builds can opt into a development policy (same user, allow-listed
identifier, signature not required) so unsigned local builds can be exercised.
That policy is compiled out of release builds.

### 5.4 Frames

Every message is one frame: a 4-byte length, a 30-byte binary header, a topic and a JSON body.

```
u32  length of the rest (30 … 262144)
u16  magic 0x4E4B
u8   wire version (1)
u8   kind: hello 1, welcome 2, reject 3, command 4, event 5, ping 6, pong 7, goodbye 8
u64  sequence, strictly increasing per sender, starting at 1
16B  session, all zero until the welcome
u16  topic length (≤ 96)
…    topic, ASCII letters, digits, ".", "-", "_"
…    JSON body
```

- A frame over 256 KiB, a bad magic, an unknown kind or a bad topic ends the connection.
- The companion picks a random session in its welcome. A later frame with another session, or a sequence that does not increase, ends the connection. A new connection always gets a new session, and the host drops every activity of the old one, so an event from an earlier session can never be applied.
- The host only sends `hello`, `command`, `ping`, `pong`, `goodbye`. The companion only sends `welcome`, `reject`, `event`, `ping`, `pong`, `goodbye`. Anything else ends the connection.
- An unknown topic is ignored. A known topic whose body fails validation is dropped and counted; three in one connection end it. The host counts these for every message it decodes, not only for status reports.

### 5.5 Handshake

```
host                               companion
 | connect                              |
 | check peer signature                 | check peer signature (close if untrusted)
 | hello {host version, version ranges} |
 |------------------------------------->|
 |                                      | reject {code}  + close      (no overlap, busy)
 |      welcome {session, manifest, status}
 |<-------------------------------------|
 | check manifest id and compatibility  |
 | commands ……………………………………………………………> |
 | <…………………………………………………………… events    |
```

- Each step has a deadline (`ExtensionRuntime.handshakeTimeout`, `launchTimeout`). A missed deadline closes the socket and shows an error.
- A companion serves one host at a time. A second connection is refused with `busy`.

### 5.6 Backpressure

- Outgoing messages go through a bounded queue per connection (64).
- A message type may be marked replaceable (audio levels, phase updates). A newer one replaces an unsent older one, so a slow reader gets the latest value, not a backlog.
- When the queue is full of messages that cannot be replaced, the connection is closed as overloaded.
- Reads are bounded by the frame limit; nothing grows with what the peer sends.

## 6. Lifecycle

The twelve states on the Extensions page are derived from facts, never set by
hand (`ExtensionLifecycle.state`):

| State | Meaning |
|---|---|
| Not installed | No app with the approved bundle identifier was found. |
| Installed | Found and trusted; the user has not turned it on. |
| Disabled | The user turned it off. Nothing of it runs. |
| Connecting | Starting the companion or finishing the handshake. |
| Ready | On and usable. An on-demand companion may not be running. |
| Active | The companion is working (a session, audio capture). |
| Suspended | Connected but paused. |
| Disconnected | The connection dropped without a goodbye. |
| Incompatible | This Notchako cannot work with that companion. |
| Permission required | The companion needs a macOS permission. |
| Update required | The companion is too old. |
| Error | Untrusted signature, failed start, refused handshake or a fault. |

How a companion starts and stops:

- **Found** with `NSWorkspace.urlForApplication(withBundleIdentifier:)` for the approved identifiers only. Nothing is scanned or downloaded.
- **Started** by the host with `NSWorkspace.open(_:withApplicationAt:configuration:)` on the checked bundle, passing `<scheme>://background`, without activating it. A companion opened by the user from Finder shows its own window instead.
- **Noticed** when the user starts it by hand: the host observes `NSWorkspace.didLaunchApplicationNotification` and connects if the extension is on. No polling.
- **Stopped** when it is turned off (`shutdown`), when the host quits (`goodbye`), or by itself when it has had no host and no open window for a short while.
- **One instance**: a second copy that finds the first one running hands over and quits. A lock file next to the socket (`<socketName>.lock`) makes this safe when two copies start at once; it stays in the folder after the companion quits.
- **Sleep**: the host sends `suspend` before sleep and `resume` after wake if the work is still wanted. Companions also stop on their own when the Mac sleeps or locks.
- **Crash**: the socket closes, the host removes that companion's activities, restores the notch, and shows Disconnected. It reconnects with backoff only while something still needs the companion.
- **Permissions** are asked for by the companion, in its own name, and only after the user clicks. Turning an extension on never opens the camera or starts audio capture by itself.

## 7. Activities

A companion can ask the host to present one of a fixed set of activities:

| Kind | Drawn by the host as | Default priority |
|---|---|---|
| `recognition` | The NotchWho mascot below the notch | urgent |
| `visualization` | Live music bars beside the notch | ambient |

The host's activity coordinator owns the outcome:

- each activity has a unique identifier and an owner taken from the authenticated connection;
- the host clamps priority and lifetime to what that extension is allowed;
- the highest priority is presented; lower ones wait and come back when it ends (a recognition session covers the music bars, which return afterwards);
- activities expire if they are not renewed, can be cancelled by their owner, and are all removed when their owner disconnects;
- one owner holds at most 4 activities at a time, and Browser Live Audio's bars live at most 60 seconds without a renewal.

## 8. What never crosses the boundary

| Never sent to the host | Never sent to a companion |
|---|---|
| Camera frames, face crops, landmarks | The user's preferences beyond what a command needs |
| Embeddings, similarity scores, templates | Shelf files, notes, calendar data |
| Encryption keys, passwords, credentials | Anything from another companion |
| Audio samples or recordings | |

The contract modules contain no type that could hold any of the left column:
NotchWho messages are phases and booleans; audio messages are a few bytes of
band levels and track text.

NotchWho stays an experimental in-app face check. It never unlocks macOS, never
replaces Touch ID or the password, and is never presented as Face ID.

## 9. Rules every companion follows

- **Two ways to start.** Started by Notchako in the background (`<scheme>://background`, or the argument `--background`): no window, no Dock icon. Opened by the user, or asked for its settings (`<scheme>://settings`, `--settings`, or the `openSettings` command): its settings window. While a window is open the companion behaves like a normal app with a Dock icon and a Quit menu; with no window it is invisible.
- **When it quits.** At once when Notchako says goodbye because it is quitting or the extension was turned off, unless the user has the companion's own window open. Otherwise by itself 20 seconds after the last of: a connected host, an open window, a running session. A timer exists only during that wait.
- **One instance.** The socket is the lock: a second copy that finds a live socket quits.
- **Nothing sensitive starts by itself.** The camera and the audio tap start only on an explicit command that follows a click, and only after the user has agreed inside the companion. Launching or connecting never does.
- **Its own data.** Its own preferences domain, Application Support folder and Keychain items. It never reads what Notchako stored, and Notchako never reads the companion's.
- **Quiet logs.** `os.Logger` with the bundle identifier as subsystem. No face data, no audio, no track titles.

## 10. Rules the host follows

- **Approved list per edition.** Direct knows NotchWho and Browser Live Audio. An App Store build with companions knows Browser Live Audio only: experimental extensions are never listed in an App Store build, and the NotchWho mascot and client are not compiled into it (`NOTCHWHO_EXTENSION` is defined for Direct only).
- **Turning an extension on** means "Notchako may talk to this app". It never opens a permission prompt, the camera or audio capture.
- **When a companion is needed.** NotchWho: from an explicit action (Test, Set Up…, Open NotchWho…, a permission button) until its activity ends, plus a 10-second grace period. A test that never starts is let go after 30 seconds, a window request after 30 seconds without a connection, and a permission request after 60 seconds without an answer. Browser Live Audio: in Direct, while it is on and Notchako wants now-playing data or live levels; in the App Store variant with companions, only while it wants live levels. A companion that is not needed gets a goodbye and may quit.
- **Turning it off** sends `shutdown`, then goodbye. Nothing of it runs afterwards.
- **Quitting Notchako** says goodbye to every connected companion so none is left running.
- **No downloads.** The Extensions page explains how to install an extension. A link is shown only in the Direct edition and only when one was set at build time; none is set in this repository.
- **Zero cost when unused.** With no companion installed or enabled the host starts no timer, opens no socket and launches nothing.

## 11. Trying it without a certificate

Release builds trust only apps signed by the same team, so an ad-hoc release
build cannot connect to anything. For local trials use debug builds of both
sides: they accept unsigned peers of the same user and use a private socket
folder (section 5.2). `Documentation/development.md` has the steps.

## 12. App Store position

- The App Store edition as shipped is unchanged: same bundle identifier, same entitlements, same features, no extension code.
- The companion-aware App Store variant needs one new entitlement (`com.apple.security.application-groups` for `<Team ID>.dev.fnsh.notchako`, added by `scripts/appstore-companions.sh` when it signs with a team certificate) and drops `com.apple.security.device.audio-input`. It carries its own privacy manifest. It never downloads, installs or updates anything; the user installs companions themselves.
- Companion integration changes what the app can do after review, so it must be described to App Review before that variant is submitted. Until that is accepted, the variant stays off.
- Companions are never used to do something the sandbox forbids the host from doing on its own behalf: they run under their own identity, with their own permission prompts, and return only the data listed above. In that variant the host never asks Browser Live Audio for now playing, because the companion reads it through a private framework; Browser Live Audio also ignores such a request from a host signed as `dev.fnsh.notchako`.
