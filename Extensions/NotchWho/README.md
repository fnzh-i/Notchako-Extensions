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

`NotchWhoEngine` is a library. It holds everything that touches the camera, the
models and the face profile. The app window and the connection to Notchako will
be separate targets of this package; they are not here yet.

| Folder | What it holds |
| --- | --- |
| `Core/` | `NotchWhoController`, the one public way in. Also one verification session (`NotchWhoEngine`), the tunable limits, and the types the other folders share. |
| `Camera/` | One short session on the built-in camera per action, a gate that keeps at most one frame in flight, and the lighting and positioning check. |
| `Vision/` | Face detection, capture-quality verdicts and the face crops the models need. |
| `Recognition/` | The model manifest, the installed-model catalog, the Core ML providers, the matcher and the policy that decides a session. |
| `Liveness/` | The look-direction challenge and the checks that one continuous face answered it. |
| `Enrollment/` | Guided setup: capture, pruning, a check on fresh frames, then an encrypted save. |
| `Security/` | The encrypted profile file, its Keychain key and native macOS authentication. |
| `Storage/` | The numerical face profile and its validation. |
| `Lifecycle/` | Cancels a running session when the Mac sleeps, locks, overheats or the app quits. |
| `Models/` | Where models go. No weights are kept in this repository. |
| `Documentation/` | Audit, security notes, model format, model selection and validation. |
| `Tests/` | The engine's tests. |

`NotchWhoPhase` and `LookDirection` are not defined here. They come from
`NotchWhoContract` in `../../Packages/NotchakoExtensionKit`, because Notchako
uses them too.

## Build and test

From this folder:

```
swift build
swift test
```

The tests use stand-ins for the camera, the models, the Keychain and native
authentication, so running them starts no camera and shows no system prompt.
The benchmark suite is skipped unless `NOTCHWHO_QA_DIR` names a folder for its
report.

## Models

Models are installed by the user into NotchWho's own Application Support folder:

```
~/Library/Application Support/NotchWho/Models/
```

See [Models/README.md](Models/README.md) for what goes there and
[Documentation/model-format.md](Documentation/model-format.md) for the manifest.

## Install

> To be completed when the NotchWho app is added to this package.

## Remove

> To be completed when the NotchWho app is added to this package.

What the engine itself keeps on the Mac, for that section:

- the encrypted face profile, `~/Library/Application Support/NotchWho/profile.sealed`;
- its key, a Keychain item under the service `dev.fnsh.notchwho.vault.v1`;
- three preferences in NotchWho's own defaults: `notchWho.enabled`,
  `notchWho.performanceMode` and `notchWho.verifyOnWake`;
- the models the user installed in `~/Library/Application Support/NotchWho/Models/`.
  NotchWho never deletes these.

Deleting the profile from inside NotchWho removes the profile file and its key.
If NotchWho runs sandboxed, the two folders above are inside its container.

## More

- [Documentation/audit.md](Documentation/audit.md): what was reviewed and why the design is what it is.
- [Documentation/security.md](Documentation/security.md): the security review and what stays unverified.
- [Documentation/validation.md](Documentation/validation.md): what has been measured.
- [Documentation/model-selection.md](Documentation/model-selection.md): the models that were considered.
- [../../Documentation/architecture.md](../../Documentation/architecture.md): how companions and Notchako work together.
