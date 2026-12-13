# Models

No model ships with NotchWho and none is ever stored in this folder or anywhere
else in this repository. NotchWho never downloads one either. This page only
says where a user puts the models they are licensed to use.

## Where models are installed

```
~/Library/Application Support/NotchWho/Models/
├── manifest.json
├── <embedding model>.mlmodelc | .mlpackage | .mlmodel
└── <liveness model>.mlmodelc | .mlpackage | .mlmodel
```

This is NotchWho's own Application Support folder. If NotchWho runs sandboxed,
the same path is inside its container. When nothing is installed, NotchWho's
model status text names the exact folder it looked in.

NotchWho only reads this folder. It never creates, changes or deletes anything
there, and it never looks in a folder that belongs to Notchako.

## What is needed

- a face-embedding model whose license allows this use,
- a liveness (anti-spoofing) model whose license allows this use,
- a `manifest.json` that names both by SHA-256 checksum and carries a
  calibration measured for exactly that pair.

The manifest fields, the checksum rules and the calibration rules are in
[../Documentation/model-format.md](../Documentation/model-format.md). What was
looked at when choosing models is in
[../Documentation/model-selection.md](../Documentation/model-selection.md).

## Without models

Every identity path fails closed: no camera session starts for recognition or
setup, nothing is matched, and NotchWho asks for native macOS authentication
instead. There is no built-in, demo or simulated recognition.

## Keeping weights out of the repository

Do not commit `.mlmodel`, `.mlmodelc`, `.mlpackage` or `.onnx` files here or
anywhere else in this repository.
