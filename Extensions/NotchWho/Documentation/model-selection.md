# NotchWho model selection: recognition and anti-spoofing

Status: research note, 2026-12-12. **No model is approved for shipping.** NotchWho's installed-model catalog
(`InstalledModelCatalog`) stays not ready, so every identity path fails closed, until (a) a lawyer confirms commercial redistribution rights for the exact
weight files **and** their training data, and (b) thresholds are calibrated on consented subjects
(see `validation.md`). Nothing here is legal advice.

Scope: on-device face **verification** (1:1, the enrolled Mac owner vs. the person at the camera) and passive
presentation-attack detection (PAD), for Core ML on macOS 15, Apple silicon. No network calls and no Python runtime
in the product.

## 1. Key findings

1. **Weight licence ≠ training-data licence.** Every public, accurate face-recognition checkpoint we found was trained
   on scraped celebrity datasets (MS-Celeb-1M/MS1MV2/MS1MV3, CASIA-WebFace, VGGFace2, WebFace260M). Those datasets
   carry research-only or non-commercial terms, have been withdrawn, or are undisclosed. A permissive licence on the
   weights (Apache-2.0/MIT/BSD) does not clear that upstream risk.
2. **OpenCV SFace** is the lightest, most tooling-friendly candidate with an explicit Apache-2.0 grant on the weight
   files, and it converts cleanly to Core ML (measured below). **Its training dataset is not documented.** Two public
   issues asking OpenCV for exactly this information are open with no maintainer answer.
3. **AuraFace v1 (fal.ai)** is the only candidate whose publisher explicitly states commercial-use intent and
   "commercially and publicly available" training data, but the dataset is unnamed. It is a ResNet-100 with a 261 MB
   ONNX file, about 25× heavier than SFace.
4. **EdgeFace weights are CC BY-NC-SA 4.0 (non-commercial)**, even though its GitHub code is BSD-3-Clause.
   **InsightFace model-zoo weights are non-commercial research only.** Both are excluded.
5. **MiniFASNet (Silent-Face-Anti-Spoofing)**: the code and the in-repo `.pth` weights are under Apache-2.0
   (© 2020 Minivision). The training data is undisclosed, and the vendor sells a commercial SDK. It converts trivially
   to Core ML (about 0.2 ms on the Neural Engine). Its real-world accuracy on a Mac webcam is unknown, and the README
   itself warns that RGB liveness depends on camera and scene.
6. Apple offers **no public face-identity embedding API**. `VNGenerateImageFeaturePrintRequest` is a generic image
   descriptor that is not trained for identity, and the Vision face requests give geometry and quality only.
   LocalAuthentication / Touch ID is the native fallback, not a face matcher.

## 2. Recognition candidates

| | **SFace 2021dec** (OpenCV zoo) | **AuraFace v1** (fal) | **GhostFaceNets** | **EdgeFace** (Idiap) | **FaceNet** (davidsandberg) | InsightFace buffalo_* |
|---|---|---|---|---|---|---|
| Architecture | MobileFaceNet + SFace loss | ResNet-100, ArcFace loss | GhostNet V1/V2, ArcFace | EdgeNeXt-derived hybrid (LoRaLin) | Inception-ResNet-v1 | ResNet/MBF, ArcFace |
| Weight licence | Apache-2.0 (folder LICENSE, no named holder) | Apache-2.0 (LICENSE.md) | MIT (repo) | **CC BY-NC-SA 4.0** (HF card); code BSD-3 | MIT (repo) | **Non-commercial research only** |
| Training data | **Undisclosed**; the paper uses CASIA-WebFace, VGGFace2 and MS1MV2 | "Commercial dataset… various sources", unnamed | MS1MV2 / MS1MV3 (MS-Celeb-1M derived) | WebFace260M subsets (4M/12M) | VGGFace2 or CASIA-WebFace | Glint360K / WebFace600K / MS1M |
| Data-licence risk | Unknown, possibly withdrawn or non-commercial data | Unknown, but the publisher claims commercial data | High (withdrawn MS-Celeb-1M) | High (research licence) plus NC weights | High (VGGFace2 / CASIA terms) | Excluded |
| Commercial redistribution | Weights yes per the licence; **data unresolved** | Weights yes per the licence; data claim unverified | Weights yes; data high risk | **No** | Weights yes; data high risk | **No** |
| Input / embedding | 112×112 RGB → **128-d** (measured) | 112×112 → 512-d | 112×112 → 512-d | 112×112 → 512-d | 160×160 → 512-d (2018 models) | 112×112 → 512-d |
| Size | ONNX 38.7 MB FP32; **Core ML FP16 18 MB; INT8-weight 9.3 MB** (measured) | glintr100.onnx 261 MB | ≈ 8–17 MB (.h5, varies) | 1.24–18.2 M params | ≈ 90 MB | — |
| Reported accuracy | 99.40 % (zoo eval table; LFW protocol in `tools/eval`) | LFW 99.65 %, CFP-FP 95.19 %, AgeDB 96.10 % | LFW 99.68–99.78 % | LFW 99.57–99.83 % | LFW 99.65 % (VGGFace2) | — |
| Core ML route | ONNX → onnx2torch → coremltools (**done, works**) | Same route; untested; large | Keras/TF → coremltools (untested) | PyTorch → coremltools (untested) | TF1 graph, awkward | n/a |
| Expected cost on M-series | **≈ 0.7–0.9 ms/frame on ANE** (measured) | Probably tens of ms and > 130 MB of weights (estimate) | Small (estimate) | Small (estimate) | Medium (estimate) | n/a |

Excluded outright: EdgeFace (NC weights) and InsightFace zoo models (NC weights). Listed for completeness only.

### 2.1 SFace (OpenCV zoo): preferred technical candidate, licence partly unresolved

- Model folder and LICENSE: https://github.com/opencv/opencv_zoo/tree/main/models/face_recognition_sface. The README
  says "All files in this directory are licensed under Apache 2.0 License". The LICENSE file is stock Apache-2.0 with
  the copyright placeholder unfilled and no NOTICE file. HF mirror: https://huggingface.co/opencv/face_recognition_sface
  (same text, empty licence metadata).
- Credits: contributed by Yaoyao Zhong; ONNX conversion by Chengrui Wang. Paper: *SFace: Sigmoid-Constrained Hypersphere
  Loss for Robust Face Recognition*, https://arxiv.org/abs/2205.12010. Its abstract reports experiments "trained on
  CASIA-WebFace, VGGFace2, and MS-Celeb-1M". Original code: https://github.com/zhongyy/SFace (no LICENSE file, no
  released weights).
- **Provenance gap**: neither the zoo nor the paper maps `face_recognition_sface_2021dec.onnx` to a dataset. Open
  issues requesting it, with no maintainer reply as of 2026-12-12:
  https://github.com/opencv/opencv_zoo/issues/313 (quotes SHA-256 `0ba9fbfa…4e79`, which matches the file we tested)
  and https://github.com/opencv/opencv_zoo/issues/322.
- Every dataset the paper names is problematic for commercial use:
  - MS-Celeb-1M was withdrawn by Microsoft in 2019
    (https://www.irishtimes.com/business/technology/microsoft-quietly-deletes-largest-public-face-recognition-data-set-1.3916825,
    https://betanews.com/2019/06/07/microsoft-deletes-ms-celeb-1m-database).
  - CASIA-WebFace is released for research and education under a signed institutional agreement
    (https://arxiv.org/abs/1411.7923 → CBSR download page). The official agreement PDF was not retrieved, so this
    rests on secondary sources.
  - VGGFace2's terms are inconsistently reported (CC BY 4.0 in a 2017 archive vs. CC BY-NC 4.0 on the HF mirror,
    https://huggingface.co/datasets/ProgramComputer/VGGFace2). The official Oxford page was not retrieved.
- Apache-2.0 duties if shipped: include the licence text, keep any notices, state modifications (the Core ML
  conversion and quantisation are modifications), and do not use OpenCV trademarks. Add an "Acknowledgements"
  entry naming OpenCV Zoo, SFace (Zhong et al.) and the converters.
- Preprocessing (primary source: OpenCV `FaceRecognizerSF`,
  https://github.com/opencv/opencv/blob/4.x/modules/objdetect/src/face_recognize.cpp): 5-point similarity warp to
  112×112 with ArcFace destination landmarks (38.2946,51.6963) (73.5318,51.5014) (56.0252,71.7366)
  (41.5493,92.3655) (70.7299,92.2041), then `blobFromImage(scale 1, mean 0, swapRB=true)` from a BGR Mat, which gives
  **RGB 0–255**. The ONNX graph itself begins with `Sub 127.5` and `Mul 0.0078125` (measured), so no external
  normalisation is needed. OpenCV's reference thresholds (cosine 0.363, L2 1.128, from `sface.py` in the zoo) were
  tuned on LFW with YuNet alignment. **Do not reuse them**: recalibrate with Apple Vision landmarks.

### 2.2 AuraFace v1 (fal.ai): legal fallback, heavy

- https://huggingface.co/fal/AuraFace-v1. The licence is Apache-2.0 (LICENSE.md, no named holder). The card says it was
  trained "on commercially and publicly available data sources to enable its usage in commercial setting", on
  "a commercial dataset comprising face images from various sources", which is unnamed. Stated limitations: efficacy
  may vary by ethnicity, and generalisation is limited by the training data. Blog:
  https://huggingface.co/blog/isidentical/auraface.
- The repo also bundles InsightFace auxiliary models (`scrfd_10g_bnkps.onnx`, `1k3d68.onnx`, `2d106det.onnx`,
  `genderage.onnx`). Secondary sources say these remain InsightFace non-commercial. **Use only `glintr100.onnx`**, and
  only after legal confirmation. 261 MB FP32 (≈ 130 MB FP16) is large for a menu-bar app. A recognition model this
  size would need INT8 or palettisation and a fresh accuracy check.

### 2.3 GhostFaceNets

- https://github.com/HamadYA/GhostFaceNets: MIT licence, Keras `.h5` weights in GitHub Releases, trained on MS1MV2 and
  MS1MV3 (both derived from the withdrawn MS-Celeb-1M). Technically attractive (small, 512-d, LFW ≈ 99.7 %), but it
  carries the clearest data-provenance risk.

### 2.4 EdgeFace (excluded: non-commercial weights)

- Code: https://github.com/otroshi/edgeface (LICENSE BSD-3-Clause, © 2024 Idiap authors). Weights:
  https://huggingface.co/Idiap/EdgeFace-XXS. The model card licence is **cc-by-nc-sa-4.0**. Trained on WebFace260M
  subsets (https://arxiv.org/html/2307.01838: "WebFace 12M and WebFace 4M"), 112×112, 512-d, normalised with mean
  0.5 / std 0.5. This is a good example of a permissive repo licence that does **not** clear the weights.

### 2.5 FaceNet (davidsandberg) and others

- https://github.com/davidsandberg/facenet: MIT code. Models 20180402-114759 (VGGFace2, LFW 99.65 %) and
  20180408-102900 (CASIA-WebFace, LFW 99.05 %). These are TensorFlow 1 graphs, about 90 MB, use bounding-box crops
  (MTCNN plus margin), and are trained on research-only data. Not recommended.
- InsightFace (https://github.com/deepinsight/insightface/tree/master/python-package): "The pretrained models provided
  with this library are for non-commercial research only". Excluded.
- Apple Vision `VNGenerateImageFeaturePrintRequest`: a generic scene/object descriptor, not trained for identity, with
  no published FAR/FRR. Not suitable as an identity embedding.

## 3. Anti-spoofing (liveness) candidates

| | **MiniFASNetV2 / V1SE** (Minivision) | CelebA-Spoof AENet | In-house / commercial SDK |
|---|---|---|---|
| Licence | Apache-2.0, © 2020 Minivision (repo incl. `resources/anti_spoof_models/*.pth`) | **Non-commercial research and education only** | Contractual |
| Training data | **Undisclosed** (3-class folder layout only; no dataset named) | CelebA-Spoof (non-commercial, no redistribution) | Own consented data / vendor |
| Size | ≈ 0.43 M params; Core ML FP16 ≈ 0.94 MB each (measured) | Larger (ResNet-18) | Varies |
| Input | 80×80, **BGR, raw 0–255 (no /255)**, scaled face-box crop | — | — |
| Accuracy | README: TPR 97.8 % at FPR 1e-5 (open "APK" fused model, vendor data); 99.7 % for the closed high-precision model | — | — |
| Core ML | PyTorch → coremltools (**done, works**) | — | — |

- Primary sources: https://github.com/minivision-ai/Silent-Face-Anti-Spoofing (README, LICENSE "Copyright 2020
  Minivision", `test.py`, `src/anti_spoof_predict.py`, `src/data_io/functional.py`, `src/generate_patches.py`).
- Preprocessing details verified in code:
  - `to_tensor` deliberately does **not** divide by 255 ("modify by zkx").
  - The image comes from `cv2.imread` (BGR) with no colour swap.
  - Class index **1 = real**; the 3 classes are fake / real / fake. The demo sums the softmax outputs of the two models
    and halves the score.
  - The crop (`CropImage._get_new_box`) scales box width and height **separately** by the model's scale (2.7 for
    V2, 4.0 for V1SE), clamps the scale to fit the image, then **shifts** the box inside the frame (no padding) and
    resizes to 80×80. Non-square boxes are stretched.
  - The scale is encoded in the file name (`2.7_80x80_MiniFASNetV2.pth`, `4_0_0_80x80_MiniFASNetV1SE.pth`).
- **Contract gap:** `PreprocessingConfiguration.Alignment.scaledBoundingBox` is documented as a *square* crop. To
  reproduce MiniFASNet training faithfully, the crop in `Vision/FaceAlignment.swift` must scale width and height independently and
  shift (not pad) at frame edges. Otherwise accept the mismatch and absorb it in calibration. The face box also comes
  from Minivision's own Caffe RetinaFace detector, not Apple Vision, so box geometry differs. **The liveness threshold
  must be calibrated with Vision boxes.**
- Limitations: passive RGB PAD from a single webcam is weak against high-quality replays and masks, and the README
  itself warns that results depend on camera and scene. Treat it as one signal combined with `ChallengeManager`'s
  randomised look-direction challenge, never as proof of liveness.
- Commercial alternatives if legal review rejects MiniFASNet's undisclosed data: (a) license a commercial PAD SDK
  with on-device inference and explicit redistribution terms (Minivision's own commercial SDK is advertised at
  https://ai.minivision.cn/); (b) train an in-house PAD model on consented, owned capture data. In both cases keep
  the active challenge. CelebA-Spoof-trained models (https://github.com/ZhangYuanhan-AI/CelebA-Spoof) are
  non-commercial and excluded.

## 4. Drop-in manifest values (`ModelConfiguration` / `PreprocessingConfiguration`)

`value = (pixel − mean) × scale`, with pixel in 0…255 and channels in `channelOrder`.

| Candidate | role | width×height | alignment | cropScale | channelOrder | mean | scale | embeddingDimension / liveClassIndex | input → output name* |
|---|---|---|---|---|---|---|---|---|---|
| SFace 2021dec FP16 | embedding | 112×112 | fivePointSimilarity | 1 | rgb | [0,0,0] (normalisation is inside the graph) | [1,1,1] | **128** | `data` → `embedding` (ONNX `fc1`) |
| AuraFace glintr100 | embedding | 112×112 | fivePointSimilarity | 1 | rgb | [127.5,127.5,127.5] | [0.0078431] ×3 | 512 | set at conversion |
| GhostFaceNets | embedding | 112×112 | fivePointSimilarity | 1 | rgb | [127.5,…] | [0.0078125] ×3 | 512 | set at conversion |
| EdgeFace (excluded) | embedding | 112×112 | fivePointSimilarity | 1 | rgb | [127.5,…] | [0.0078431] ×3 | 512 | — |
| FaceNet 2018 | embedding | 160×160 | scaledBoundingBox | ≈ 1.2 (MTCNN margin) | rgb | [127.5,…] | [0.0078125] ×3 | 512 | — |
| MiniFASNetV2 (2.7) | liveness | 80×80 | scaledBoundingBox† | 2.7 | **bgr** | [0,0,0] | [1,1,1] | liveClassIndex **1** | `input` → `probabilities` (softmax appended at conversion) |
| MiniFASNetV1SE (4.0) | liveness | 80×80 | scaledBoundingBox† | 4.0 | **bgr** | [0,0,0] | [1,1,1] | liveClassIndex **1** | `input` → `probabilities` |

\* Names are whatever the conversion script assigns. The values shown are the ones used in our test.
† Upstream crop is per-axis, not square (see §3).
Only the SFace and MiniFASNet rows were checked against code **and** a real conversion. The AuraFace, GhostFaceNets
and FaceNet mean/scale values follow their documented pipelines and must be re-verified at conversion time.

Shipping two MiniFASNet models means either fusing them into one Core ML model (sum of softmaxes ÷ 2, as `test.py`
does) or extending the catalog to two liveness configurations. The current contract has one liveness configuration,
so a single fused model is simplest.

Suggested `ModelVersion.identifier` values: `sface-2021dec-fp16`, `minifasnet-v2-2.7-fp16` (sha256 = of the installed
artifact). Set `redistributionConfirmed: false` until legal sign-off, so the catalog reports `.licenseUnconfirmed`.

## 5. Conversion feasibility test (what actually ran)

Run on an Apple M4, macOS 27.2.1, in a throwaway virtual environment outside the repository (Python 3.9.6, coremltools 9.0,
torch 2.8.0, onnx 1.19.1, onnx2torch 1.5.15). Every download, venv and converted model was **deleted afterwards**,
and **no weights were placed in the repository**. Inputs were random tensors, so this tests conversion parity and
speed only, **not recognition or anti-spoofing accuracy**. SFace and MiniFASNet weights are published under
Apache-2.0, but their training data is undisclosed. The test was a throwaway technical check and does not mean the
weights are cleared for use.

**SFace** (`face_recognition_sface_2021dec.onnx`, 38,696,353 bytes, SHA-256
`0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79`)
- coremltools 9.0 has **no ONNX frontend** (`hasattr(ct.converters, "onnx") == False`). It was deprecated from
  coremltools 6 (https://apple.github.io/coremltools/docs-guides/source/faqs.html).
- ONNX graph: opset 11, input `data [1,3,112,112]`, output `fc1 [1,128]`, 9.67 M parameters. Ops: Sub 1, Mul 1,
  Conv 27, BatchNormalization 29, PRelu 27, Dropout 1, Flatten 1, Gemm 1. All are supported.
- Route: `onnx2torch.convert` → `torch.jit.trace` → `ct.convert(mlprogram, FLOAT16, macOS15)`. **Success.**
- Output: `.mlpackage` 18 MB, compiled `.mlmodelc` 18 MB. INT8 linear weight quantisation gives 9.3 MB.
- Cosine similarity vs. FP32 torch on the same input: CPU 0.99991, GPU 1.00000, CPU+ANE 0.99999, ALL 1.00000.
  INT8-weight vs. FP16: 0.99821. The INT8 drop needs checking on real face pairs before use.
- Median latency per prediction over 50 runs (Python `MLModel.predict`, includes bridging overhead):
  CPU 1.99 ms, CPU+GPU 2.70 ms, **CPU+ANE 0.86 ms**, ALL 1.31 ms, INT8-weight CPU+ANE 0.67 ms.
  At 5–10 inference fps (`RecognitionPerformanceMode`) the compute cost is negligible. Energy and peak memory were
  **not measured**. Expect the resident footprint to be on the order of the model size (≈ 20 MB) plus Core ML runtime
  overhead.

**MiniFASNet** (in-repo `2.7_80x80_MiniFASNetV2.pth` 1,849,453 bytes; `4_0_0_80x80_MiniFASNetV1SE.pth` 1,856,130 bytes)
- Loaded with `torch.load(weights_only=True)` into the repo's `MiniFASNet.py` definitions (pure torch), using
  conv6 kernel (5,5) for 80×80. A softmax was appended and the result converted to FP16 mlprogram. **Success.**
- 434,560 / 433,586 parameters; `.mlpackage` ≈ 0.94 MB each. Max |Δprob| vs. torch is 0.0001.
- Median latency: V2 CPU 0.47 ms / CPU+ANE 0.20 ms; V1SE CPU 0.36 ms / CPU+ANE 0.19 ms.

Reproducing the conversion for an approved model is a developer-machine step (never in the product or CI against
the repo): ONNX → onnx2torch → coremltools for ONNX sources, or coremltools directly for PyTorch sources. Pin the
tool versions above, since torch 2.8 is newer than coremltools 9.0's tested 2.7 (it warned but worked).

## 6. Recommendation

1. **Technical first choice: SFace 2021dec (FP16) for embeddings plus fused MiniFASNetV2/V1SE for passive liveness,
   combined with the randomised `ChallengeManager` look challenge.** Together they total about 20 MB and run in about
   1 ms per frame on the ANE. Both carry explicit Apache-2.0 grants on the files, use simple operators, and are proven
   to convert. Ship nothing until both legal and calibration gates below pass.
2. **Legal gate (blocking):** a lawyer must confirm commercial redistribution rights for each exact file, including
   the training data behind it. For SFace, the dataset is undocumented (opencv_zoo #313 / #322 are unanswered) and the
   datasets named in the paper are research-only or withdrawn. **Commercial use therefore carries legal risk
   regardless of the Apache-2.0 weight licence.** For MiniFASNet, the training data is undisclosed. Seek written
   confirmation from OpenCV/the SFace authors and from Minivision, or a commercial licence.
3. **If the legal gate fails for SFace:** use AuraFace v1 `glintr100.onnx` only (not the bundled InsightFace
   detectors), quantised and re-measured. It is the only candidate whose publisher asserts commercial training data,
   at roughly 10–25× the size and cost. If that also fails, license a commercial on-device SDK or train on consented,
   owned data.
4. **If the legal gate fails for MiniFASNet:** use a commercial PAD SDK or train in-house, and keep the active
   challenge in any case.
5. **Calibration is still required** for any choice. Measure FAR/FRR and the liveness threshold on consented subjects
   (diverse skin tones, glasses, lighting, Mac webcams), with Apple Vision landmarks and boxes as the alignment
   source, for the exact `ModelVersion` pair. Record the result as a `ModelCalibration`. Never reuse upstream
   thresholds. NotchWho remains a convenience presence check. It is not macOS authentication and not Face ID.
