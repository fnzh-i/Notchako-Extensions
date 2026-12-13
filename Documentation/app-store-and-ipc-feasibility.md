# App Store compliance and IPC feasibility

This is the assessment behind the choices in [architecture.md](architecture.md).
It separates what Apple's documentation says, what was checked on a Mac, and
what still needs a signed build or a decision.

Apple's pages were read on 12 December 2026.

## 1. Can a sandboxed App Store app talk to a separately installed companion?

Technically yes, through an App Group. Apple documents this use directly.

From the `com.apple.security.application-groups` entitlement page
(<https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.application-groups>):

> In macOS, use app groups to enable IPC communication between two sandboxed apps, or between a sandboxed app and a nonsandboxed app.

> Apps within a group can communicate with other members in the group using IPC mechanisms including Mach IPC, XPC, POSIX semaphores and shared memory, and UNIX domain sockets.

> In macOS, you can also create app groups or add apps to existing app groups using this identifier format: `<team identifier>.<group name>`

> You don’t need to register app groups that use this format on the Apple Developer website.

From "Accessing files from the macOS App Sandbox"
(<https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox>),
an app can use a group container when it is "distributed through the Mac App
Store, or notarized" and, for a notarized app, when "the app group’s identifier
is contained in your app’s provisioning profile or prefixed with your Apple
Developer team identifier." Otherwise "the system displays a request for someone
to authorize your app’s access to the app group container."

From `containerURL(forSecurityApplicationGroupIdentifier:)`
(<https://developer.apple.com/documentation/foundation/filemanager/containerurl(forsecurityapplicationgroupidentifier:)>):

> In macOS, a URL of the expected form is always returned, even if the app group is invalid, so be sure to test that you can access the underlying directory before attempting to use it.

What follows from that:

- The group is `<Team ID>.dev.fnsh.notchako`. It needs no registration and no provisioning profile change beyond the entitlement itself.
- A Unix domain socket in that container is a documented way for the sandboxed host and a Developer ID companion to talk.
- The code never trusts the returned URL: it checks that the directory exists, is owned by the user and is not writable by anyone else before using it.
- An unsigned or un-notarized build would make macOS ask the user about the group container. Development builds therefore use a separate folder and never touch the group container.

## 2. Mechanisms compared

| Mechanism | Sandboxed host | Independent companion | Peer identity | Extra burden | Decision |
|---|---|---|---|---|---|
| XPC service embedded in the host | yes | no: it is part of the host bundle | implicit | ships extension code in the App Store app | rejected |
| Mach service via launchd (`NSXPCConnection(machServiceName:)`) | lookup allowed only for names inside the app group | yes, with a launch agent per companion | code-signing requirement on the connection | a background item the user must approve; launchd may start it | kept as a possible later option |
| Unix domain socket in the App Group container | yes (documented) | yes | audit token from the socket, then a code-signing check | none: no daemon, no agent, no port | **chosen** |
| Localhost TCP or WebSocket | needs the host to act as a server or the companion to hold a port | yes | none built in | port squatting, any local process can connect | rejected |
| Distributed notifications | restricted in the sandbox | yes | none | broadcast to everyone | rejected |
| Apple Events between the apps | needs an Automation grant per companion | yes | weak | a permission prompt per companion, no streaming | rejected |
| `ServiceManagement` (`SMAppService`) | registers helpers that live inside the host bundle | no | n/a | would bundle the helper in the App Store app | not applicable to external companions |

An embedded XPC service does not become usable for an app the user installs
separately, so it was not assumed to.

## 3. What was checked on a Mac

Checked on macOS 27.2 with the Swift 6.4 toolchain:

| Check | Result |
|---|---|
| `getsockopt(SOL_LOCAL, LOCAL_PEERTOKEN)` on a connected Unix socket | returns a 32-byte audit token |
| `SecCodeCopyGuestWithAttributes` with that token (`kSecGuestAttributeAudit`) | succeeds and yields the peer's code object |
| Validity of an ad-hoc signed peer against `anchor apple generic` | fails with `-67050`, so an unsigned or ad-hoc peer is rejected by the release policy |
| Team identifier of an ad-hoc signed binary | absent, so a release build without a real signature refuses every peer |
| `sun_path` capacity | 104 bytes; socket names are kept to two letters and over-long paths are an error |
| `containerURL(forSecurityApplicationGroupIdentifier:)` without the entitlement | returns a path, creates nothing |
| App Sandbox profile and `/Applications` | the sandbox profile allows reading files under `/Applications`, which the host needs to check a companion's signature and read its manifest |

## 4. What still needs a signed build

These cannot be exercised without the developer's certificates and are listed
as open items, not as results:

1. The App Store variant, signed with the `application-groups` entitlement, creating and using `~/Library/Group Containers/<Team ID>.dev.fnsh.notchako/ipc`.
2. A notarized Developer ID companion using the same group without a system prompt.
3. The signature check accepting the real pair (App Store host with Developer ID companion, and Direct host with Developer ID companion) and rejecting a companion signed by another team.
4. The sandboxed host starting a companion with `NSWorkspace` and a background URL.
5. A companion installed outside `/Applications` (for example in `~/Downloads`): the sandboxed host may not be able to read it. The Extensions page then asks the user to move it to Applications.

## 5. App Review guidelines that apply

Quoted from <https://developer.apple.com/app-store/review/guidelines/>.

> **2.4.5(ii)** They must be packaged and submitted using technologies provided in Xcode; no third-party installers allowed. They must also be self-contained, single app installation bundles and cannot install code or resources in shared locations.

> **2.4.5(iii)** They may not auto-launch or have other code run automatically at startup or login without consent nor spawn processes that continue to run without consent after a user has quit the app.

> **2.4.5(iv)** They may not download or install standalone apps, kexts, additional code, or resources to add functionality or significantly change the app from what we see during the review process.

> **2.4.5(vii)** They must use the Mac App Store to distribute updates; other update mechanisms are not allowed.

> **2.5.2** Apps should be self-contained in their bundles, and may not read or write data outside the designated container area, nor may they download, install, or execute code which introduces or changes features or functionality of the app, including other apps.

> **2.3.1(a)** All new features, functionality, and product changes must be described with specificity in the Notes for Review section of App Store Connect (generic descriptions will be rejected) and accessible for review.

Before any submission, also re-read 2.5.13 (face recognition used for account
authentication), 2.5.14 (consent and a clear indication when recording) and
4.2.3 (an app should work on its own). They are named here but not quoted,
because their text could not be captured in full on the day of this review.

How the design answers each one:

| Guideline | What the host does |
|---|---|
| 2.4.5(ii) | Installs nothing. The only thing written to the shared group container is a socket file created by the companion. |
| 2.4.5(iii) | A companion started by Notchako quits when Notchako quits or turns it off. Nothing is registered to start at login. |
| 2.4.5(iv) | Never downloads or installs a companion. The user gets it from the developer's site and puts it in Applications. |
| 2.4.5(vii) | The host updates only through the Mac App Store. Companions are updated by the user; the host has no updater. |
| 2.5.2 | The host loads no external code. It starts a separate app the user installed, and that app runs under its own identity, sandbox rules and permission prompts. |
| 2.3.1(a) | The companion integration must be described in the review notes, with the companions made available to the reviewer. |
| 4.2.3 | Notchako is complete without any companion. Extensions are optional. |

## 6. The honest risk

Guidelines 2.4.5(iv) and 2.5.2 are written broadly: "execute code which
introduces or changes features or functionality of the app, including other
apps." A host that gains features when a separately downloaded app is present
can be read as falling under that sentence, even though it downloads nothing.
Other Mac App Store apps do offer optional helpers from their own sites, so this
is not ruled out, but acceptance is Apple's decision for each app and cannot be
established from documentation.

The second risk is about existing users. The App Store app ships live audio bars
today, using the audio-input entitlement it was approved with. Moving that
feature into a companion would take something away from people who already have
it unless they install the companion.

## 7. Position taken

- **App Store edition as shipped: unchanged.** Same bundle identifier, entitlements and features. It contains no extension code, links no SDK and has no Extensions page. This is the build that is produced unless a variable says otherwise.
- **App Store edition with companions: built and tested as a separate variant, switched off.** It is selected with `NOTCHAKO_APPSTORE_COMPANIONS=1`. It adds the app group entitlement, removes the audio-input entitlement and the in-process audio tap, and gains the Extensions page. It should be submitted only after (a) the open items in section 4 pass with a signed build, (b) the integration is described to App Review, and (c) the owner decides what happens to the built-in live audio bars.
- **Direct edition: companions on.** It is not sandboxed and is distributed outside the store, so the guidelines above do not govern it. It still follows the same rules (no silent installs, no silent permission transfer, signature checks both ways).
- **NotchWho** stays out of anything that could be read as system authentication. It is an in-app, experimental face check. It never unlocks macOS, and it is never described as Face ID.

If the integration cannot be accepted for the store, the App Store edition
simply stays as it is: the variant is a compile-time switch, so no extension
code ever reaches the store build.
