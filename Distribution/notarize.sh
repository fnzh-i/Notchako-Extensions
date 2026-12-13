#!/bin/bash
# Submits a signed companion (.dmg, or .app before it is packed) to Apple's
# notary service, waits, staples the ticket and checks it with Gatekeeper.
# Credentials come only from the environment and are never printed:
#   NOTARY_PROFILE                       a profile saved with `xcrun notarytool store-credentials`
#   NOTARY_API_KEY_ID, NOTARY_API_ISSUER_ID and NOTARY_API_KEY_PATH (a .p8 file)
#     or NOTARY_API_KEY (the .p8 text itself, as CI secrets provide it)
set -euo pipefail
set +x
if (( $# != 1 )); then echo "Usage: Distribution/notarize.sh <path to .dmg or .app>" >&2; exit 2; fi
TARGET="${1%/}"
[[ -e "$TARGET" ]] || { echo "Missing $TARGET" >&2; exit 1; }
case "$TARGET" in *.dmg|*.app) ;; *) echo "Only .dmg and .app can be notarized here." >&2; exit 2 ;; esac

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/notchako-notary.XXXXXX")"
chmod 700 "$STAGE"
trap 'rm -rf "$STAGE"' EXIT

AUTH=()
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  AUTH=(--keychain-profile "$NOTARY_PROFILE")
  [[ -z "${NOTARY_KEYCHAIN:-}" ]] || AUTH+=(--keychain "$NOTARY_KEYCHAIN")
elif [[ -n "${NOTARY_API_KEY_ID:-}" && -n "${NOTARY_API_ISSUER_ID:-}" ]]; then
  KEY_FILE="${NOTARY_API_KEY_PATH:-}"
  if [[ -z "$KEY_FILE" && -n "${NOTARY_API_KEY:-}" ]]; then
    KEY_FILE="$STAGE/AuthKey.p8"
    (umask 077 && printf '%s\n' "$NOTARY_API_KEY" > "$KEY_FILE")
  fi
  [[ -n "$KEY_FILE" && -f "$KEY_FILE" ]] || { echo "Set NOTARY_API_KEY_PATH or NOTARY_API_KEY." >&2; exit 2; }
  AUTH=(--key "$KEY_FILE" --key-id "$NOTARY_API_KEY_ID" --issuer "$NOTARY_API_ISSUER_ID")
else
  echo "No notary credentials. Set NOTARY_PROFILE, or NOTARY_API_KEY_ID, NOTARY_API_ISSUER_ID and a key." >&2
  echo "See Configuration/README.md." >&2
  exit 2
fi

# Only a Developer ID signature can be notarized; stop early instead of uploading.
if ! codesign -d --verbose=2 "$TARGET" 2>&1 | grep -q '^Authority=Developer ID Application:'; then
  if [[ "$TARGET" == *.dmg ]]; then
    echo "The disk image is not Developer ID signed; package it with SIGN_IDENTITY set." >&2
  else
    echo "The app is not Developer ID signed." >&2
  fi
  exit 1
fi

UPLOAD="$TARGET"
if [[ "$TARGET" == *.app ]]; then
  UPLOAD="$STAGE/$(basename "$TARGET" .app).zip"
  ditto -c -k --norsrc --keepParent "$TARGET" "$UPLOAD"
fi
echo "Submitting $(basename "$TARGET") to the notary service and waiting for the result."
xcrun notarytool submit "$UPLOAD" "${AUTH[@]}" --wait --timeout 1h --output-format json > "$STAGE/result.json"
STATUS="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status",""))' "$STAGE/result.json")"
SUBMISSION="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id",""))' "$STAGE/result.json")"
echo "Submission $SUBMISSION: $STATUS"
if [[ "$STATUS" != "Accepted" ]]; then
  [[ -z "$SUBMISSION" ]] || xcrun notarytool log "$SUBMISSION" "${AUTH[@]}" || true
  exit 1
fi

xcrun stapler staple "$TARGET"
xcrun stapler validate "$TARGET"
if [[ "$TARGET" == *.dmg ]]; then
  spctl --assess --type open --context context:primary-signature --verbose=4 "$TARGET"
  # Stapling changed the image, so its checksum file is written again.
  if [[ -f "$TARGET.sha256" ]]; then
    (cd "$(dirname "$TARGET")" && shasum -a 256 "$(basename "$TARGET")" > "$(basename "$TARGET").sha256")
    cat "$TARGET.sha256"
  fi
else
  codesign --verify --deep --strict "$TARGET"
  spctl --assess --type execute --verbose=4 "$TARGET"
fi
echo "Notarized and stapled $(basename "$TARGET")."
