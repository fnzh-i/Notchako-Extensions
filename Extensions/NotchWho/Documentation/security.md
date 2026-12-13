# NotchWho security and authentication feasibility

Reviewed 12 December 2026. This is an experimental engineering assessment, not a biometric security certification.

## Implemented boundary

The NotchWho companion contains an on-device facial verification pipeline (the `NotchWhoEngine` library) that is **dormant**: no licensed, validated recognition or anti-spoofing model is installed, so the model catalog is never ready and enrollment and verification fail closed to native authentication. The application never saves placeholder profiles, and the engine contains no mock or fake recognition provider (those exist only under `Tests/`). No result authorizes a security-sensitive action, unlocks macOS, enters credentials, or replaces native authentication. A match is an in-app, informational result and is never presented as Face ID.

`NativeAuthenticator` uses a fresh `LAContext` and `.deviceOwnerAuthentication` for each app authorization, with no Touch ID reuse interval. Cancellation and invalidation clear the pending continuation and discard late callbacks through request identity checks. Contexts are invalidated at the end of their scope. It never receives the login password or Apple's biometric material. A successful native prompt is not presented as successful facial recognition.

## Template storage (`BiometricVault`)

`BiometricVault` is the only production storage path for the facial template.

- **File**: `~/Library/Application Support/NotchWho/profile.sealed`, in NotchWho's own Application Support (inside its container if it runs sandboxed). The folder is created `0700`, the file `0600`; both are marked `isExcludedFromBackup`. Writes go to a `0600` temp file in the same folder, then `rename(2)` replaces the old file atomically. Symlinks, non-regular files and files larger than the template limit plus 4 KiB are rejected before reading.
- **Encryption**: CryptoKit AES-GCM with a random 256-bit key. Layout: `"NWV1"`, header length, a plaintext JSON header (format, key ID, template schema, embedding and liveness `ModelVersion`s, calibration ID, matcher ID), then the sealed box. Everything before the box is the AES-GCM associated data, so editing the header, or pairing a box with another profile's header, fails authentication. After decryption the header must also describe the decrypted template.
- **Key**: stored in the Data Protection Keychain (`kSecUseDataProtectionKeychain`), `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, synchronization disabled, no access group, NotchWho's own service `dev.fnsh.notchwho.vault.v1`, one item per random key ID.
- **Rotation**: every save generates a new key and key ID. The new key is written first, then the file; only after the file lands are older keys removed. If the file write fails the new key is discarded and the previous profile stays readable.
- **Read**: `load()` never prompts, so verification does not ask for Touch ID each time. Because the key is `WhenUnlocked`, it is only readable while the Mac is unlocked.
- **Write/delete**: `save` and `delete` first require native authentication (fresh context, `.deviceOwnerAuthentication`); a refused, failed or cancelled prompt aborts before anything changes. This is an app-level gate against casual changes, not cryptographic binding: the key item deliberately has no user-presence ACL so reads stay silent. Protection from other processes relies on Keychain code-signing isolation and file permissions.
- **Delete** removes the file and every vault key, and works without models, camera permission or a readable profile.

NotchWho never reads, imports or deletes anything Notchako stored. When the engine was part of Notchako's Direct edition, delete also purged a legacy Keychain item (`LegacyTemplateKeychain`, schema 1) that no release build ever wrote. That item belonged to Notchako's identity, so the companion has no code for it.

## Template format

Templates contain only numerical embeddings plus: schema version (2), a random profile UUID, the exact embedding and liveness `ModelVersion` (identifier, version, SHA-256), calibration ID, matcher ID, creation time and enrollment observation count. No images, names or secrets. Construction and decoding both enforce: supported schema; identifier alphabet and length; lowercase 64-hex digests; 3–12 embeddings of one dimension in 64–1024; finite values; unit norm within 1 %; observation count between the embedding count and 1,000; bounded timestamp; 128 KiB payload. A template is usable only with the calibration it is bound to (`isBound(to:)`). These are defensive format limits, not calibrated biometric thresholds.

## Liveness

Liveness is mandatory for every verification and combines three independent signals; head movement or blinking alone never suffices.

1. **Passive model** (when a validated model exists): every evidence frame must score at or above the calibrated liveness threshold, and so must the (lower) median.
2. **Active challenge** (`ChallengeManager`): a random direction from `SystemRandomNumberGenerator`, never the same as the previous challenge, with a 3 s deadline. It needs two consecutive frontal frames (within 10° yaw/pitch) as a baseline, then at least 12° of movement in the requested direction, reached no sooner than 0.15 s after the baseline. Wrong-direction or sideways swings of 12°, a second face, non-monotonic timestamps or the deadline passing fail it.
3. **Temporal consistency** (`LivenessAssessor`, `FaceContinuity`): consecutive frames must keep the box centre within a speed bound, width within ×1.33, pose change under 240°/s, gaps under 0.75 s, and embeddings at least as similar to each other as the calibrated match threshold. These target photo or screen swaps (teleporting box, instant pose flip, identity change mid-session).

The angle sign convention (screen-left = negative yaw, up = negative pitch) is pinned by tests but still has to be confirmed against Vision on a real device. All motion bounds are engineering guesses, not measured anti-spoofing parameters.

## Verification policy

`VerificationPolicy` takes a `ModelCalibration`, the injected `FaceMatchingProvider`, the session ID and start time. `decide(template:evidence:challenge:evaluatedAt:)` returns:

- `.nativeFallback` for any missing or invalid input: thresholds outside (0, 1]; matcher ID differing from the calibration; template not bound to the calibration's exact models, calibration and matcher; evaluation outside the 8.5 s attempt window (5 s verify + 3.5 s challenge); more than 12 frames; evidence from another session, outside the window, not strictly increasing, with a timestamp disagreeing with its sample, zero or several faces, wrong dimension, non-unit or non-finite vectors or scores; a failed challenge; or any liveness failure above.
- `.insufficientEvidence` for fewer than 3 frames, less than 0.4 s between first and last, or a challenge still pending.
- `.match` only when the best similarity per frame (against every enrolled embedding) meets the match threshold on a strict majority of frames **and** the lower median meets it.
- `.noMatch` for a clean, live, consistent negative.

`AttemptLimiter` keeps retries bounded (2 s cooldown, 30 s after three failures, monotonic time).

## macOS authentication feasibility

Apple documents LocalAuthentication as authorization for app resources, using system-provided methods. On macOS `.deviceOwnerAuthentication` can use Touch ID, Apple Watch, or the user's password. It does not document a general mechanism for an app's custom webcam match to unlock the graphical macOS session. [LocalAuthentication](https://developer.apple.com/documentation/localauthentication), [device-owner policy](https://developer.apple.com/documentation/LocalAuthentication/LAPolicy/deviceOwnerAuthentication).

Public authorization plug-in interfaces exist, so it would be inaccurate to state that macOS authentication cannot be extended at all. Those plug-ins participate in system authorization policy; integrating them requires a fundamentally different installation and security model and conflicts with this project's prohibition on modifying authentication policy/databases. They are excluded. Authorization Services is also unsupported inside App Sandbox. [Authorization plug-ins](https://developer.apple.com/documentation/security/authorization-plug-ins), [Authorization Services](https://developer.apple.com/documentation/security/authorization-services).

No supported route meeting this project's restrictions has been established for webcam-based macOS unlock. No SIP, Gatekeeper, FileVault, loginwindow settings, authorization database, PAM configuration, or password handling is changed. No private screen-lock invocation, synthesized lock keystroke, or undocumented distributed lock notification is used as a production dependency. Automatic locking is not exposed.

Wake and session activation do not prove unlock. Apple DTS distinguishes protected-data/keybag availability from graphical screen-lock state and notes common lock/unlock notifications are implementation details. Therefore NotchWho does not emit a successful-unlock result. Newer protected-data AppKit APIs require availability checks before adoption for the macOS 15 minimum. [Apple DTS clarification](https://developer.apple.com/forums/thread/850327), [AppKit protected-data notification](https://developer.apple.com/documentation/appkit/nsapplicationprotecteddatawillbecomeunavailablenotification).

## Vision and model evaluation

Vision provides face rectangles, landmarks, and capture-quality measurements. Quality considers lighting, focus, blur, pose, and occlusion; it is a ranking signal and does not replace identity inference or presentation-attack detection. [Apple face analysis sample](https://developer.apple.com/documentation/Vision/analyzing-a-selfie-and-visualizing-its-content).

| Candidate | Evidence | Decision |
|---|---|---|
| MobileFaceNet architecture | Original paper reports a roughly 4 MB model and benchmark verification accuracy. Architecture, code, training data, and individual exported weights have separate provenance requirements. [Paper](https://arxiv.org/abs/1804.07573) | No artifact selected; paper results are not NotchWho measurements. |
| InsightFace-sourced MobileFaceNet weights | Upstream code is MIT, while supplied pretrained weights and training data are noncommercial research unless separately licensed. [Upstream terms](https://github.com/deepinsight/insightface/blob/master/README.md) | Do not redistribute under the code license alone. |
| MiniFASNet | Upstream repository uses Apache 2.0 and describes 0.414–0.435M parameter networks. README warns camera/environment affect RGB spoof detection and reports Android rather than Mac timing. [License](https://github.com/minivision-ai/Silent-Face-Anti-Spoofing/blob/master/LICENSE), [Technical notes](https://github.com/minivision-ai/Silent-Face-Anti-Spoofing/blob/master/README_EN.md) | Candidate only. Specific weight redistribution rights, training provenance, conversion parity, Apple Silicon performance and webcam PAD performance remain unverified. |

No model is downloaded automatically and no Python/ONNX runtime is introduced. A future provider must ship approved Core ML artifacts with fixed checksums, explicit commercial rights, preprocessing/alignment contracts, model identifiers, and measured calibration. Generic Vision image featureprints, landmark geometry, blink detection, and head-turn detection must not be substituted for a validated identity/liveness model. A monocular RGB camera cannot be claimed to eliminate photographs, replay videos, masks, virtual-camera injection, or deepfake attacks.

## Privacy and distribution

Camera consent is explicit; processing remains local, with no biometric analytics, model downloads, or network requests. No facial images or embeddings are logged. The macOS camera indicator remains under system control. NotchWho is a separate app the user installs; no App Store build of Notchako contains the engine, and Notchako's App Store builds do not list NotchWho.

Relevant App Review requirements include sandboxing and App Store updates (2.4.5), public intended APIs (2.5.1), use of LocalAuthentication where possible for facial account authentication (2.5.13), camera consent/indication (2.5.14), disclosed rather than hidden functionality (2.5.19), and clear retention/deletion policies (5.1.1). This architecture protects those boundaries; it is not a guarantee of App Review acceptance. [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/).

On macOS, accessibility attributes require the Data Protection Keychain or synchronization; NotchWho uses the former with synchronization explicitly disabled. [Keychain accessibility](https://developer.apple.com/documentation/security/ksecattraccessible), [Data Protection Keychain](https://developer.apple.com/documentation/security/ksecusedataprotectionkeychain).

## Validation and unresolved gates

On 12 December 2026, while the engine was still part of Notchako, 46 tests in `SecurityTests`, `VaultTests`, `LivenessTests` and `VerificationPolicyTests` passed. The same 46 tests moved into this package unchanged and pass here too. They cover template validation and decoding, vault round-trip, permissions and backup exclusion, key rotation, tampered ciphertext, edited headers, files from another vault, missing keys, garbage/oversized/symlinked files, delete removing file and keys, `save`/`delete` aborting when authentication throws or the task is cancelled, `load` never authenticating, challenge pass/fail/timeout/teleport/pose flip, the liveness assessor and the policy decision matrix, plus the existing native-authenticator cancellation tests. Vault tests use an in-memory key store, a temp folder and a fake authenticator; no test touches the real Keychain, the camera, or shows a dialog.

From `Extensions/NotchWho`:

```sh
swift test --filter 'SecurityTests|VaultTests|LivenessTests|VerificationPolicyTests'
```

Native camera, biometric accuracy, real prompts and signed Keychain behavior are separate manual release gates.

No false-acceptance rate, false-rejection rate, spoof-acceptance rate, biometric latency, or Apple Silicon model throughput has been measured because no approved identity/liveness models are present. These are unresolved, not zero. Required future work includes consented representative datasets, separated calibration/test subjects, confidence intervals, camera/lighting coverage, print/video/mask/deepfake/virtual-camera attacks, and independent security review. Model thresholds must be tied to the exact model/preprocessing/calibration identifiers. Native fallback remains mandatory for missing, incompatible, ambiguous, low-quality or invalid evidence.

Signed-device checks remain necessary for native prompt cancellation, Touch ID/password fallback, vault key add/read/delete, that `load()` reads silently while unlocked and fails while locked, the challenge angle sign convention, upgrade signing identity, and data deletion. Permanent deletion removes the sealed file and the application's Keychain keys; it cannot guarantee erasure of copies outside the app, prior backups, or operating-system storage internals. Never promise forensic erasure.
