#!/bin/bash
# Packs build/<Name>/<Name>.app into build/<Name>/<Name>-v<version>.dmg plus a
# .sha256 file. Never notarizes or uploads. See Documentation/release.md.
set -euo pipefail
DISTRIBUTION="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "${EXTENSIONS_ROOT:-$DISTRIBUTION/..}" && pwd)"
cd "$ROOT"

usage() { echo "Usage: Distribution/package-dmg.sh <Name> [--allow-adhoc]" >&2; exit 2; }
(( $# >= 1 )) || usage
NAME="$1"; shift
ALLOW_ADHOC=0
if [[ "${1:-}" == "--allow-adhoc" ]]; then ALLOW_ADHOC=1; shift; fi
(( $# == 0 )) || usage
[[ "$NAME" =~ ^[A-Za-z][A-Za-z0-9]*$ ]] || { echo "Extension names are letters and digits only." >&2; exit 2; }

OUT="$ROOT/build/$NAME"
BUILT="$OUT/$NAME.app"
[[ -d "$BUILT" ]] || { echo "Missing $BUILT; run Distribution/build-extension.sh $NAME first." >&2; exit 1; }
VERSION="$(python3 "$DISTRIBUTION/extension_manifest.py" field "Extensions/$NAME/manifest.json" version)"
DMG="$OUT/$NAME-v$VERSION.dmg"

# Work on a clean copy outside synced folders, then inspect exactly what is packed.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/notchako-dmg.XXXXXX")"
MOUNT=""
cleanup() {
  [[ -z "$MOUNT" ]] || hdiutil detach -quiet "$MOUNT" || true
  rm -rf "$STAGE"
}
trap cleanup EXIT
mkdir "$STAGE/content"
ditto --norsrc --noextattr --noqtn "$BUILT" "$STAGE/content/$NAME.app"
"$DISTRIBUTION/verify-extension.sh" "$NAME" "$STAGE/content/$NAME.app"

SIGNATURE="$(codesign -d --verbose=2 "$STAGE/content/$NAME.app" 2>&1)"
if grep -q '^Signature=adhoc' <<< "$SIGNATURE"; then
  if (( ! ALLOW_ADHOC )); then
    echo "$NAME.app is ad-hoc signed. Sign it with SIGN_IDENTITY, or pass --allow-adhoc for a local trial." >&2; exit 1
  fi
  echo "Packing an ad-hoc signed app for a local trial. Not distributable."
elif ! grep -q '^Authority=Developer ID Application:' <<< "$SIGNATURE"; then
  echo "$NAME.app is not signed with a Developer ID Application certificate." >&2; exit 1
fi

ln -s /Applications "$STAGE/content/Applications"
cp "$ROOT/LICENSE" "$STAGE/content/LICENSE.txt"
hdiutil create -quiet -volname "$NAME" -srcfolder "$STAGE/content" -fs APFS -format UDZO -ov "$STAGE/$NAME.dmg"
if [[ -n "${SIGN_IDENTITY:-}" && "${SIGN_IDENTITY}" == "Developer ID Application:"* ]]; then
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$STAGE/$NAME.dmg"
fi
hdiutil verify -quiet "$STAGE/$NAME.dmg"

# Read the image back, without showing it in Finder, and inspect the app inside.
MOUNT="$STAGE/mount"
mkdir "$MOUNT"
hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$MOUNT" "$STAGE/$NAME.dmg"
"$DISTRIBUTION/verify-extension.sh" "$NAME" "$MOUNT/$NAME.app" >/dev/null
hdiutil detach -quiet "$MOUNT"
MOUNT=""

mkdir -p "$OUT"
cp -X "$STAGE/$NAME.dmg" "$DMG"
(cd "$OUT" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "Packed $DMG"
cat "$DMG.sha256"
