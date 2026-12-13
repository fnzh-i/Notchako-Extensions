# NotchWho

NotchWho is an experimental, on-device face check for the Mac's built-in camera.
It is a companion to Notchako: it runs as its own app, in its own process, and
only tells Notchako which phase a check is in, so Notchako can show a small
mascot in the notch.

## What it is, and what it is not

- It **never unlocks macOS**. A match is an in-app, informational result. It
  does not sign anyone in, does not stand in for a password or Touch ID, and
  authorises nothing at the system level.
- It **is not Face ID** and is never presented as Face ID. The built-in camera
  is an ordinary colour camera with no depth sensor.
- It is **experimental**. No model ships with it. Until the user installs
  licensed, validated models, it recognises nobody and asks for native macOS
  authentication instead. There is no demo or simulated recognition.
- It works **on this Mac only**. It makes no network connection, stores no
  photographs or video, and keeps only a small encrypted numerical profile.
- Notchako receives **only the phase** of a check (searching, verifying,
  recognised and so on). No camera frame, face crop, embedding, score, key or
  profile ever leaves NotchWho.

## What is in this package

Three targets, each a layer:

- `NotchWhoEngine` (library) holds everything that touches the camera, the
  models and the face profile.
- `NotchWhoService` (library) is the connection to Notchako and the app's
  lifecycle rules: when to listen, what to send, which commands to accept and
  when to quit. It has no window and no camera of its own, so its tests run
  without either.
- `NotchWho` (executable) is the app: its entry point, its settings window and
  its small menu.

| Folder | What it holds |
| --- | --- |
| `Core/` | `NotchWhoController`, the one public way into the engine. Also one verification session (`NotchWhoEngine`), the tunable limits, and the types the other folders share. |
| `Camera/` | One short session on the built-in camera per action, a gate that keeps at most one frame in flight, and the lighting and positioning check. |
| `Vision/` | Face detection, capture-quality verdicts and the face crops the models need. |
| `Recognition/` | The model manifest, the installed-model catalog, the Core ML providers, the matcher and the policy that decides a session. |
| `Liveness/` | The look-direction challenge and the checks that one continuous face answered it. |
| `Enrollment/` | Guided setup: capture, pruning, a check on fresh frames, then an encrypted save. |
| `Security/` | The encrypted profile file, its Keychain key and native macOS authentication. |
| `Storage/` | The numerical face profile and its validation. |
| `Lifecycle/` | Cancels a running session when the Mac sleeps, locks, overheats or the app quits. |
| `Service/` | `NotchWhoService`: the socket, status, phases, commands and quit rules. |
| `App/` | The app delegate, launch modes, the settings and setup window, the menu. |
| `Resources/` | `Info.plist` and `NotchWho.entitlements` for the app bundle. |
| `Models/` | Where models go. No weights are kept in this repository. |
| `Documentation/` | Audit, security notes, model format, model selection and validation. |
| `Tests/` | The engine's tests and the service's tests. |

`NotchWhoPhase` and `LookDirection` are not defined here. They come from
`NotchWhoContract` in `../../Packages/NotchakoExtensionKit`, because Notchako
uses them too.

## Build and test

From this folder:

```
swift build
swift test
```

The tests use stand-ins for the camera, the models, the Keychain, native
authentication and Notchako itself, so running them starts no camera, shows no
window and shows no system prompt. The benchmark suite is skipped unless
`NOTCHWHO_QA_DIR` names a folder for its report.

The app bundle is built from the repository root with
`Distribution/build-extension.sh NotchWho`, which embeds `Resources/Info.plist`,
copies `manifest.json` into the app and signs it. See
[../../Documentation/development.md](../../Documentation/development.md).

A debug build of the bare executable has no app bundle around it, so it cannot
find its manifest. Point `NOTCHWHO_MANIFEST` at `manifest.json` to run it that
way. Release builds ignore that variable.

## Models

Models are installed by the user into NotchWho's own Application Support folder:

```
~/Library/Application Support/NotchWho/Models/
```

See [Models/README.md](Models/README.md) for what goes there and
[Documentation/model-format.md](Documentation/model-format.md) for the manifest.

## Install

NotchWho is one app. Installing it installs nothing else, and no other
extension needs it.

1. Get the disk image, `NotchWho-v<version>.dmg`, and its `.sha256` file from
   the NotchWho release page. The address of that page is announced when the
   repository is published.
2. Optional but recommended: check the download with
   `shasum -a 256 -c NotchWho-v<version>.dmg.sha256` in the folder you
   downloaded it to.
3. Open the disk image and drag **NotchWho** into **Applications**.
4. Open Notchako, open its **Settings**, choose **Extensions** and turn
   **NotchWho** on. NotchWho is listed only in Notchako Direct.

Turning it on means "Notchako may talk to NotchWho". It does not open the
camera and shows no permission prompt.

You never need to open NotchWho yourself. Notchako starts it in the background
when you ask for a test or for NotchWho's settings, and NotchWho quits on its
own when it is no longer needed. Opening it from Finder shows its window. While
the window is open it has a Dock icon and a menu; when you close the window it
goes back to being invisible.

### What it asks for, and when

- **Camera.** macOS asks once, in NotchWho's name, the first time you set up a
  facial profile or check the camera from NotchWho's window, or when you click
  the permission button for NotchWho in Notchako. Nothing else asks. Change it
  later in System Settings › Privacy & Security › Camera.
- **Your Mac password or Touch ID.** macOS asks when you turn recognition on,
  set up or replace a profile, or delete it. This only confirms it is you; it
  never unlocks the Mac, and NotchWho never sees the password.

Setup and testing stay unavailable until licensed, validated models are
installed (see [Models](#models)).

## Remove

1. In Notchako's **Settings › Extensions**, turn NotchWho off. Notchako keeps
   working; the NotchWho card shows **Not installed** once the app is gone.
2. Quit NotchWho if its window is open, then drag **NotchWho** from
   **Applications** to the Trash.

That removes the app. To remove everything it kept on this Mac as well:

- Its folder, with the encrypted face profile and any models you installed:
  `~/Library/Application Support/NotchWho/`.
  The face profile alone is `profile.sealed` in that folder. Deleting the
  profile from NotchWho's window before removing the app also deletes its key.
- Its preferences: `defaults delete dev.fnsh.notchwho` in Terminal.
- Its Keychain item, the key that protects the profile: open **Keychain Access**,
  search for `dev.fnsh.notchwho.vault.v1` and delete that item, or run
  `security delete-generic-password -s dev.fnsh.notchwho.vault.v1` in Terminal.
- Its camera permission entry: `tccutil reset Camera dev.fnsh.notchwho` in
  Terminal. It also disappears from System Settings › Privacy & Security ›
  Camera.

Removing NotchWho changes nothing in Notchako's own settings or data, and does
not affect any other extension.

What the engine itself keeps on the Mac, in detail:

- the encrypted face profile, `~/Library/Application Support/NotchWho/profile.sealed`;
- its key, a Keychain item under the service `dev.fnsh.notchwho.vault.v1`;
- three preferences in NotchWho's own defaults: `notchWho.enabled`,
  `notchWho.performanceMode` and `notchWho.verifyOnWake`;
- the models the user installed in `~/Library/Application Support/NotchWho/Models/`.
  NotchWho never deletes these.

If NotchWho runs sandboxed, the two folders above are inside its container.

## How it talks to Notchako

- NotchWho and Notchako are two separate apps. Neither loads the other's code.
- When NotchWho starts, it opens a private connection point (a Unix socket in
  a folder only your user account can open). Notchako connects to it. Nothing
  goes over the network.
- Before either side reads anything, each checks the other's code signature:
  both must be signed by the same developer team, and NotchWho only accepts
  Notchako.
- Notchako sends short requests: run a test, stop, show NotchWho's window,
  "my mirror is using the camera", pause, resume, quit, and "ask for the
  camera" after you click that button.
- NotchWho answers with the phase of a check (looking, verifying, recognised
  and so on) and a few yes/no facts for its card: whether recognition is on,
  whether models are installed, whether a profile exists, whether it is busy,
  and the camera permission. Notchako draws the mascot from the phase.
- Camera images, face crops, face measurements, the profile, keys and
  passwords never leave NotchWho.
- Only one app can use the camera at a time. While Notchako's mirror has it,
  NotchWho stops any check and waits.
- When Notchako quits or you turn NotchWho off, NotchWho quits too, unless its
  window is open. Otherwise it quits by itself 20 seconds after nothing needs it.

## More

- [known-limitations.md](known-limitations.md): what it cannot do yet; also printed in each release's notes.
- [Documentation/audit.md](Documentation/audit.md): what was reviewed and why the design is what it is.
- [Documentation/security.md](Documentation/security.md): the security review and what stays unverified.
- [Documentation/validation.md](Documentation/validation.md): what has been measured.
- [Documentation/model-selection.md](Documentation/model-selection.md): the models that were considered.
- [../../Documentation/architecture.md](../../Documentation/architecture.md): how companions and Notchako work together.
