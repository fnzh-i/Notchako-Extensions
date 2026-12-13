# Releasing an extension

Each extension is released on its own, with its own version, tag, disk image and
release page. Releasing one never builds or ships another.

Never publish a release without authorization. The workflows only ever create
**draft** releases; a person reviews and presses **Publish**.

## Versions and tags

- An extension's version lives in `Extensions/<Name>/manifest.json`. Its
  `Resources/Info.plist` must say the same (`CFBundleShortVersionString`); the
  build fails otherwise. Raise `CFBundleVersion` with every release too.
- Versions are `major.minor.patch`.
- Tags:

| What | Tag | Workflow |
| --- | --- | --- |
| NotchWho | `notchwho-v<version>`, for example `notchwho-v0.1.0` | `.github/workflows/notchwho.yml` |
| Browser Live Audio | `browser-live-audio-v<version>`, for example `browser-live-audio-v1.0.0` | `.github/workflows/browser-live-audio.yml` |
| NotchakoExtensionKit | `extensionkit-v<version>` | `.github/workflows/extensionkit.yml` |

- An extension tag must equal its prefix plus the manifest version; the release
  job stops otherwise.
- The kit is not an app and has no download. Its tag marks a commit that
  Notchako's release build pins with `NOTCHAKO_EXTENSIONKIT_URL` and
  `NOTCHAKO_EXTENSIONKIT_REVISION` (see [development.md](development.md)).
- Disk images are named `<Name>-v<version>.dmg`, for example `NotchWho-v0.1.0.dmg`.

## What every release contains

- `<Name>-v<version>.dmg`: the app, signed with Developer ID and Hardened Runtime,
  notarized and stapled, with a link to Applications and `LICENSE.txt`.
- `<Name>-v<version>.dmg.sha256`.
- Release notes made from `Distribution/release-notes-template.md` by
  `Distribution/release-notes.sh`: install steps, minimum macOS (from
  `Info.plist`), required Notchako version (from the manifest's
  `minimumHostVersion`), permissions, the checksum, licence notices (from this
  extension's section of `THIRD_PARTY_NOTICES.md`) and known limitations (from
  `Extensions/<Name>/known-limitations.md` when it exists; experimental
  extensions are marked as such).

## Checklist

Before tagging:

1. The extension's tests pass: `swift test --package-path Extensions/<Name>`.
2. `python3 Distribution/test_layout.py` passes.
3. Version raised in `manifest.json` and `Info.plist`; `CFBundleVersion` raised.
4. If it needs a newer Notchako, `minimumHostVersion` is set in the manifest, and
   that Notchako is released or about to be.
5. `Extensions/<Name>/known-limitations.md` and `THIRD_PARTY_NOTICES.md` are current.
6. No model weights, certificates or keys in the commit.
7. A local signed build verifies (below), and the app works with a signed
   Notchako Direct on a clean Mac: install, turn on, permission prompt, use,
   turn off, update over the previous version, remove.

Then:

1. Push the tag, for example `git tag notchwho-v0.1.0 && git push origin notchwho-v0.1.0`.
2. The workflow tests the extension, checks the tag against the manifest, imports
   the certificate into a temporary keychain, builds and signs, notarizes the
   app, packs and signs the disk image, notarizes it, writes the checksum and
   release notes, uploads them as a build artifact and creates a draft release.
   The temporary keychain is deleted at the end, whatever happened.
3. Download the draft's disk image on another Mac, check the checksum, open it and
   check Gatekeeper accepts it (`spctl --assess --type open --context
   context:primary-signature -v <Name>-v<version>.dmg`).
4. Read the generated notes, then press **Publish**.

When the signing or notary secrets are missing, the release job still builds an
ad-hoc app and uploads the disk image as an artifact for inspection, and skips
notarization and the draft release. Secrets are listed in
[Configuration/README.md](../Configuration/README.md).

## Releasing by hand

The same steps run on a Mac with the Developer ID certificate in its keychain:

```sh
export SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
export TEAM_ID="TEAMID"
export NOTARY_PROFILE="notchako-notary"

Distribution/build-extension.sh NotchWho
Distribution/notarize.sh build/NotchWho/NotchWho.app
Distribution/package-dmg.sh NotchWho
Distribution/notarize.sh build/NotchWho/NotchWho-v0.1.0.dmg
Distribution/release-notes.sh NotchWho build/NotchWho/NotchWho-v0.1.0.dmg > build/NotchWho/release-notes.md
```

`notarize.sh` staples the ticket and writes the `.sha256` file again, because
stapling changes the disk image. Without credentials it refuses to run.
`package-dmg.sh` refuses an ad-hoc app unless `--allow-adhoc` is given, which is
only for local trials.

## Verifying a download

```sh
shasum -a 256 -c NotchWho-v0.1.0.dmg.sha256          # prints OK
spctl --assess --type open --context context:primary-signature -v NotchWho-v0.1.0.dmg
```

After copying the app to Applications:

```sh
codesign --verify --deep --strict /Applications/NotchWho.app
spctl --assess --type execute -v /Applications/NotchWho.app
```

From a checkout of this repository, `Distribution/verify-extension.sh NotchWho
/Applications/NotchWho.app` runs every check the build runs, without changing
the app.

## What has been checked so far

These checks were run locally on a throwaway test extension with the same layout
as a real one, ad-hoc signed:

- `build-extension.sh`: a universal and a single-architecture build assembled,
  signed (with a nested library signed first) and verified; with `TEAM_ID` set
  the app group was added to the signature.
- `build-extension.sh` and `verify-extension.sh` refused: an `Info.plist`
  version different from the manifest, a source manifest whose version moved on
  after the build, `disable-library-validation`, `get-task-allow`, an entitlement
  outside the allow-list, an app group written into the entitlements file, an
  unneeded usage description, a missing `LSUIElement`, a manifest with a wrongly
  typed key, an audio tap symbol and a Vision link in an app that is not allowed
  them, bundled model weights, a file added to a signed app, a bundled manifest
  changed after signing, a malformed `TEAM_ID` and a `SIGN_IDENTITY` that is not
  a Developer ID.
- `release-notes.sh` filled in the template from the test extension's manifest,
  `Info.plist` and checksum file.
- `package-dmg.sh` refused the ad-hoc app, then with `--allow-adhoc` produced a
  disk image whose checksum file verified.
- `notarize.sh` refused to run without credentials, and refused an ad-hoc disk
  image before uploading anything.
- `xcodebuild -list` read the project and its three schemes.
- `python3 Distribution/test_layout.py` passed, with the checks that need the
  companions' app files skipped until those files exist.

Not checked yet:

- The GitHub workflows have not been run; this repository has no remote yet.
  Their first run, on a pull request and on a tag, is part of the first release.
- Developer ID signing, notarization and stapling have not been run: they need
  the certificate and notary credentials.
- The real NotchWho and Browser Live Audio apps have not been through these
  scripts yet; their app targets are still being added.
