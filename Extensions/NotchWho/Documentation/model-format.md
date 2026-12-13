# NotchWho model format

NotchWho has no built-in recognition. It runs only when someone installs a
licensed face-embedding model, a licensed liveness (anti-spoofing) model, and a
calibration that was measured for exactly that pair. **No model ships in this
repository and the app never downloads one.** With nothing installed, every
identity path fails closed and NotchWho's model status explains what is missing.

Code: `Recognition/` in this package (`ModelManifest`, `InstalledModelCatalog`,
`CoreMLEmbeddingProvider`, `CoreMLLivenessProvider`, `FaceMatcher`,
`TensorPreprocessor`). Tests: `Tests/NotchWhoEngineTests/ModelCatalogTests.swift`.

## Where files go

```
~/Library/Application Support/NotchWho/Models/
├── manifest.json
├── <embedding model>.mlmodelc | .mlpackage | .mlmodel
└── <liveness model>.mlmodelc | .mlpackage | .mlmodel
```

This is NotchWho's own Application Support folder (inside its container if it
runs sandboxed), never one that belongs to Notchako. `NotchWhoController.modelsDirectory`
returns it. NotchWho only reads this folder; it never creates, changes or deletes anything
there. Model paths in the manifest are relative to the folder, must not contain
`..`, and must not be symbolic links. `.mlmodel` and `.mlpackage` files are
compiled on first use into a temporary directory that is deleted when the model
is released; installing a precompiled `.mlmodelc` avoids that step.

The two models are independent: either can be replaced on its own. Replacing one
changes its `version`/`sha256`, which invalidates the calibration (and any enrolled
template) until a new calibration for the new pair is installed.

## manifest.json (formatVersion 1)

```json
{
  "formatVersion": 1,
  "embedding": {
    "role": "embedding",
    "version": { "identifier": "example-embed-fp16", "version": "1.0", "sha256": "<64 lowercase hex>" },
    "file": "ExampleEmbed.mlmodelc",
    "inputName": "input",
    "outputName": "embedding",
    "preprocessing": {
      "width": 112, "height": 112,
      "alignment": "fivePointSimilarity", "cropScale": 1,
      "channelOrder": "rgb",
      "mean": [127.5], "scale": [0.0078125]
    },
    "embeddingDimension": 128,
    "license": "Apache-2.0",
    "redistributionConfirmed": true
  },
  "liveness": {
    "role": "liveness",
    "version": { "identifier": "example-live", "version": "1.0", "sha256": "<64 lowercase hex>" },
    "file": "ExampleLive.mlpackage",
    "inputName": "input",
    "outputName": "logits",
    "preprocessing": {
      "width": 80, "height": 80,
      "alignment": "scaledBoundingBox", "cropScale": 2.7,
      "channelOrder": "bgr",
      "mean": [0], "scale": [1]
    },
    "liveClassIndex": 1,
    "license": "Apache-2.0",
    "redistributionConfirmed": true
  },
  "calibration": {
    "calibrationID": "example-cal-2026-12",
    "embeddingModel": { "identifier": "example-embed-fp16", "version": "1.0", "sha256": "<same as above>" },
    "livenessModel": { "identifier": "example-live", "version": "1.0", "sha256": "<same as above>" },
    "matcherID": "cosine-v1",
    "matchThreshold": 0.0,
    "livenessThreshold": 0.0
  }
}
```

The thresholds above are deliberately invalid placeholders (see below); the
example is rejected as written.

| Field | Rules |
| --- | --- |
| `formatVersion` | Must be `1`. Any other value is rejected for both models. |
| `embedding`, `liveness`, `calibration` | Each optional. Missing → that part reports "not installed" / "no calibration". |
| `role` | Must match the slot (`embedding` or `liveness`). |
| `version.identifier`, `version.version`, `calibrationID`, `matcherID` | 1–96 chars from `A–Z a–z 0–9 . _ -` (the same rule stored templates use). |
| `version.sha256` | 64 lowercase hex characters; must equal the computed checksum (below). |
| `file` | Relative path ending in `.mlmodelc`, `.mlpackage` or `.mlmodel`. |
| `inputName`, `outputName` | Non-empty; must exist in the model. The output must be a multi-array. |
| `preprocessing.width/height` | 1–512, and must equal the model's input size. |
| `preprocessing.alignment` | `fivePointSimilarity` (ArcFace-style 5-landmark warp) or `scaledBoundingBox` (square box × `cropScale`). |
| `preprocessing.cropScale` | Finite, > 0, ≤ 4. |
| `preprocessing.channelOrder` | `rgb` or `bgr`. |
| `preprocessing.mean/scale` | 1 value (all channels) or 3 (per channel, in `channelOrder`); finite; scale ≠ 0. Input value = `(pixel − mean) × scale` with pixels in 0…255. |
| `embeddingDimension` | Embedding only; 64–512; must equal the output size. |
| `liveClassIndex` | Liveness only; 0–15; index of the "live" class in the output. |
| `license` | SPDX id or license name, shown to the user. |
| `redistributionConfirmed` | Must be `true`: the installer confirms the license allows this use. Otherwise the model is "license unconfirmed" and unused. |
| `matchThreshold`, `livenessThreshold` | Finite and strictly between 0 and 1. |
| `calibration.embeddingModel/livenessModel` | Must equal the installed `version` objects exactly (identifier, version and sha256). |
| `calibration.matcherID` | Must equal the app's matcher, currently `cosine-v1`. |

### Availability per model

Checked in this order; the first failure wins:

1. no entry → `notInstalled`
2. malformed entry or unsafe path → `invalid`
3. `redistributionConfirmed` false → `licenseUnconfirmed`
4. file missing, unreadable, symbolic link, or checksum mismatch → `invalid`
5. calibration values out of range → `invalid`
6. no calibration, or calibration bound to another version or matcher → `unvalidated`
7. otherwise → `ready`

NotchWho runs only when **both** are `ready` and the calibration names exactly
this pair and matcher. Providers built from such a catalog report
`isValidated == true`; providers built any other way never do. The checksum is
verified again immediately before Core ML loads the model.

## Model inputs and outputs

* **Input**: a multi-array (Float32 or Float16) shaped `[1, 3, H, W]` / `[3, H, W]`
  (CHW, typical of PyTorch/ONNX exports) or `[1, H, W, 3]` / `[H, W, 3]` (HWC,
  typical of TensorFlow). The layout is read from the model; a square 3×3 input
  is treated as CHW. Alternatively an image input of the configured size, in which
  case normalisation must be built into the model and the manifest must use
  `mean: [0]`, `scale: [1]`.
* **Embedding output**: `embeddingDimension` floats. The app L2-normalises them;
  the cosine matcher compares normalised vectors.
* **Liveness output**: class scores. If they are already probabilities (each in
  0…1 and summing to 1) they are used as-is, otherwise softmax is applied. A
  single output is a probability if it lies in 0…1, otherwise a logit (sigmoid).
  The score is the probability at `liveClassIndex`.
* Models run with `computeUnits = .all`, letting Core ML use the Neural Engine
  (fast, low power), the GPU, or the CPU. Inference runs off the main thread on
  one reused input buffer, and the model is released when the session ends.

## How checksums are computed

* **Single file** (`.mlmodel`): SHA-256 of the file bytes, i.e.
  `shasum -a 256 Model.mlmodel`.
* **Directory** (`.mlmodelc`, `.mlpackage`): every regular file inside, skipping
  names that start with `.` (e.g. `.DS_Store`) and files flagged hidden, sorted by relative path compared
  byte-wise as UTF-8. For each file, feed SHA-256:
  1. the relative path in UTF-8 (`/` separators, no leading `./`),
  2. one `0x00` byte,
  3. the file size as an 8-byte big-endian unsigned integer,
  4. the file contents.

  Symbolic links anywhere inside make the artifact invalid.

Reference implementation: `ModelChecksum.sha256(of:)` in `ModelManifest.swift`.
A test (`checksumOfFilesAndDirectories`) recomputes the directory format
independently.

## Calibration must be measured

Thresholds are never guessed, copied from a paper, or tuned on the person who
will use the app. A calibration is valid only if it was measured:

* on the exact installed embedding model, liveness model and matcher (the
  manifest binds all three by checksum and id);
* on subjects who are **separate** from any data used to train or tune either
  model, with enough people and sessions to estimate false-accept and
  false-reject rates at the chosen operating point;
* with liveness measured against real presentation attacks (prints, screens,
  replays) under the camera and lighting NotchWho actually uses.

Record the dataset, method and measured rates in the validation report
(`validation.md`) and give the calibration a new `calibrationID`
whenever anything changes. Any change to either model or the matcher requires a
new calibration and re-enrollment.

## Limits

This is an experimental, informational feature. A match never unlocks macOS,
never stands in for a password, and is not Face ID. When models are missing or
anything is uncertain, NotchWho asks for native macOS authentication instead.
