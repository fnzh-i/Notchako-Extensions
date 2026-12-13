# Configuration

Settings the build and release scripts read. Nothing secret is stored in this
repository: certificates, keys and passwords stay in the Keychain on your Mac,
or in the repository's encrypted secrets on GitHub.

| File | Used by |
| --- | --- |
| `Extensions.xcconfig` | Every configuration in `Notchako-Extensions.xcodeproj`: macOS 15.0, no Xcode signing (the scripts sign). |
| `signing.env.example` | A template for a local `signing.env` holding the variables below. `signing.env` is ignored by git. |

## Variables

| Variable | Read by | Meaning |
| --- | --- | --- |
| `SIGN_IDENTITY` | `build-extension.sh`, `package-dmg.sh` | The certificate to sign with. Must start with `Developer ID Application:`. Unset means an ad-hoc signature for local trials. |
| `TEAM_ID` | `build-extension.sh` | Your ten-character Apple Team ID. The script adds the app group `<TEAM_ID>.dev.fnsh.notchako` to the entitlements at signing time. Required with `SIGN_IDENTITY`; it must match the team in brackets at the end of the identity. |
| `NOTARY_PROFILE` | `notarize.sh` | Name of a profile saved with `xcrun notarytool store-credentials`. Preferred on your own Mac. |
| `NOTARY_KEYCHAIN` | `notarize.sh` | Optional keychain that holds `NOTARY_PROFILE`, when it is not the default one. |
| `NOTARY_API_KEY_ID` | `notarize.sh` | App Store Connect API key ID. Used when `NOTARY_PROFILE` is not set. |
| `NOTARY_API_ISSUER_ID` | `notarize.sh` | The issuer ID that goes with the key. |
| `NOTARY_API_KEY_PATH` | `notarize.sh` | Path to the key's `.p8` file. |
| `NOTARY_API_KEY` | `notarize.sh` | The `.p8` text itself, instead of a path. CI uses this; the script writes it to a private temporary file and deletes it afterwards. |
| `EXTENSIONS_ROOT` | every script in `Distribution/` | Optional. Runs the scripts against another checkout with the same layout, for example a test fixture. Defaults to this repository. |

`notarize.sh` refuses to run without either `NOTARY_PROFILE` or the three API
key values, and never prints them.

The app group must never be written into an extension's `.entitlements` file:
the Team ID differs between whoever builds the companion, and
`build-extension.sh` refuses a file that already has one.

## Saving a notary profile

```sh
xcrun notarytool store-credentials notchako-notary \
  --apple-id "<Apple ID>" --team-id "<Team ID>"
```

It asks for an app-specific password and keeps it in your login keychain.

## GitHub secrets

The release jobs in `.github/workflows/` read these secrets from the GitHub
`release` environment (not repository secrets; see `Documentation/release.md`). When the
signing or notary secrets are missing, the jobs still build and test, but skip
signing, notarization and the draft release.

| Secret | Holds |
| --- | --- |
| `DEVELOPER_ID_CERTIFICATE_P12` | The Developer ID Application certificate and its private key, exported as `.p12` and base64-encoded. |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | The password chosen when exporting the `.p12`. |
| `SIGN_IDENTITY` | The certificate's full name, as above. |
| `TEAM_ID` | Your Team ID. |
| `NOTARY_API_KEY_ID` | App Store Connect API key ID. |
| `NOTARY_API_ISSUER_ID` | Its issuer ID. |
| `NOTARY_API_KEY` | The `.p8` text. |
