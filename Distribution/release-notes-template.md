{{NAME}} {{VERSION}} is a companion extension for Notchako. It is installed on
its own: it does not need, install or start any other extension.

{{SUMMARY}}

## Install

1. Download `{{DMG}}` below and check it against the checksum in this release.
2. Open the disk image and drag **{{NAME}}** into **Applications**.
3. Open Notchako's settings, choose **Extensions**, and turn **{{NAME}}** on.

The full guide, including how to update and remove it, is in
`Documentation/installation.md` in this repository.

## Requirements

- macOS {{MINIMUM_MACOS}} or later.
- Notchako: {{MINIMUM_NOTCHAKO}}

## Permissions

{{PERMISSIONS}}

Turning the extension on in Notchako never opens a permission prompt by itself.

## Checksum

```
{{CHECKSUM}}
```

Check it with `shasum -a 256 -c {{DMG}}.sha256` in the folder you downloaded to.

## Licence notices

{{NAME}} is released under the MIT licence (`LICENSE`, also inside the disk image).

{{NOTICES}}

## Known limitations

{{LIMITATIONS}}
