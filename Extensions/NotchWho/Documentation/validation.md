# NotchWho performance and validation report

12 December 2026. These are local engineering results, not a biometric certification.
No licensed, calibrated model is installed, so recognition is disabled by design and
every identity path falls back to native macOS authentication.

The results from 12 December 2026 were taken while the engine was still built into
Notchako's Direct edition. They are kept as they were measured. The section "In this
package" lists what was run after the move.

## Baseline before NotchWho

At `f6a9eda`, `swift test` passed 88 tests (76 app tests and 12 FluidMotion tests). A
short, uncontrolled `top` sample of the running legacy app showed 0.0% CPU and about
39 MB. It is not a reproducible idle benchmark.

## Tests in Notchako (12 December 2026)

Each edition used its own scratch path. Every run exited 0.

| Command | Result |
| --- | --- |
| `NOTCHAKO_EDITION=direct swift test` | NotchakoTests 91 in 13 suites; NotchWhoTests 144 in 16 suites; FluidMotionTests 12 in 2 suites, all passed |
| `NOTCHAKO_EDITION=appstore swift test` | 80 in 12 suites + 12 in 2 suites, all passed |
| `swift test` (legacy) | 80 in 12 suites + 12 in 2 suites, all passed |
| `python3 Distribution/test_configuration.py` | 5 tests OK |

Before the review fixes, NotchWhoTests had 123 tests (132 with the QA benchmark suite,
whose 9 tests are skipped unless `NOTCHWHO_QA_DIR` is set).
`Tests/NotchWhoTests/HardeningTests.swift` adds coverage for the following:

- Identity is decided only on fresh evidence after a passed challenge.
- A face swap during or after the challenge never matches.
- The challenge anchor rejects a face that jumped.
- A cancelled vault save writes nothing, even when approval arrives late.
- Keychain fallback queries.
- The screen lock cancels the session.
- The camera check refuses to start at critical thermal state.
- The mascot does not look like Face ID, the gaze is visible, and the success keyframe uses a matching mouth.
  These three checks are about drawing the mascot, which Notchako does, so they stayed in
  Notchako's tests.

All biometric evidence in tests is synthetic. Passing tests says nothing about accuracy
or spoof resistance.

## Release builds and bundles of Notchako (12 December 2026)

Universal (arm64 + x86_64) release builds of both editions completed. The only
warnings were the existing one at `NowPlayingScripted.swift:261` and the
toolchain notice that x86_64 is deprecated. The bundles were ad-hoc signed with
Hardened Runtime, and `scripts/verify-distribution.sh` passed for both editions. Support/
is unchanged from HEAD.

| Executable | Before (single-arch QA build) | After (universal) |
| --- | --- | --- |
| App Store, unstripped | 4,324,536 B | 8,469,720 B |
| App Store, `strip -x` | 1,533,928 B | 3,105,456 B (measured only; `appstore.sh` unchanged) |
| Direct, unstripped | 6,523,464 B | 12,996,776 B |
| Direct, `strip -x` (now done in `scripts/direct.sh`) | 2,427,608 B | 4,936,392 B |

The App Store binary has 0 NotchWho symbols and links none of Vision, Core ML,
LocalAuthentication or CryptoKit. The Direct binary links all four.

## Micro-benchmarks (QA run, release build with testing enabled, synthetic input)

- FaceAnalyzer with no face in frame: 2.5–4.3 ms per frame, plus 49–92 ms on the first call.
- Quality math on a 640×480 frame: under 10 µs.
- Alignment crop: 0.26–0.43 ms.
- Cosine matching, 1 probe vs 12 templates: 2.8 µs at d=128, 6.0 µs at d=512.
- Full `decide` with 12×12: 39–96 µs.
- Mascot render (now drawn by Notchako): 0.16–0.17 ms per frame.
- SHA-256 of a 20 MiB `.mlmodelc`: 10.3 ms.

The source was `Tests/NotchWhoTests/QABenchmarkTests.swift` in Notchako. The engine
benchmarks are now in `Tests/NotchWhoEngineTests/QABenchmarkTests.swift` in this
package; the mascot benchmark stayed in Notchako. They were not re-run after the move.

The confirmation step added by the fix runs the same per-frame work for at least 3
more frames. Its timing was not re-measured.

## In this package (13 December 2026)

Run from `Extensions/NotchWho`. Both exited 0.

| Command | Result |
| --- | --- |
| `swift build` | Built with no warnings |
| `swift test` | 130 tests in 16 suites passed; the 6 `QABenchmarkTests` are skipped because `NOTCHWHO_QA_DIR` was not set |
| `swift test --filter 'SecurityTests\|VaultTests\|LivenessTests\|VerificationPolicyTests'` | 46 tests in 4 suites passed |

Of Notchako's 144 NotchWho tests, 129 moved here. The other 15 draw the mascot or the
notch activity row and stayed in Notchako: the 9 in `MascotTests.swift`, 2 in
`HardeningTests.swift` (the Face ID look-alike check and the success keyframe mouth),
and 4 rendering benchmarks in `QABenchmarkTests.swift`. One more check in
`HardeningTests.swift` was split: the challenge wording stays here, and the size of
the mascot's gaze is checked in Notchako. One test is new here: `IdentityTests` checks
that the profile folder, the models folder and the Keychain service use NotchWho's own
name.

## Not measured (needs real hardware, a person, or models)

- Real camera start latency and time to first frame, and end-to-end session time.
- Vision landmarks and the 5-point warp on real faces, and the yaw/pitch sign convention that the challenge and enrollment poses rely on.
- Core ML / Neural Engine inference time, energy, thermal behaviour, and memory during a live session.
- App-level idle CPU and memory of the NotchWho app, and of Notchako while NotchWho runs.
- Native Touch ID or password prompts, including cancel and dismiss behaviour.
- Signed Keychain behaviour: whether the Data Protection Keychain or the login-keychain fallback is used under Developer ID, and a real save, load and delete.
- Screen-lock, sleep and session-switch cancellation on device.
- FAR/FRR and presentation-attack acceptance. These need licensed models and a consented, separate calibration set (see `model-format.md`).

No performance target is claimed to be met. No security equivalence to Face ID or
Touch ID is claimed.
