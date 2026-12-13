#!/bin/bash
# Builds one companion app: build/<Name>/<Name>.app. Signs locally; never
# notarizes, uploads or launches anything. See Documentation/release.md.
set -euo pipefail
DISTRIBUTION="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "${EXTENSIONS_ROOT:-$DISTRIBUTION/..}" && pwd)"
cd "$ROOT"

usage() { echo "Usage: Distribution/build-extension.sh <Name> [--native]" >&2; exit 2; }
(( $# >= 1 )) || usage
NAME="$1"; shift
NATIVE=0
if [[ "${1:-}" == "--native" ]]; then NATIVE=1; shift; fi
(( $# == 0 )) || usage
[[ "$NAME" =~ ^[A-Za-z][A-Za-z0-9]*$ ]] || { echo "Extension names are letters and digits only." >&2; exit 2; }

SOURCE="$ROOT/Extensions/$NAME"
MANIFEST="$SOURCE/manifest.json"
PLIST="$SOURCE/Resources/Info.plist"
ENTITLEMENTS="$SOURCE/Resources/$NAME.entitlements"
for FILE in "$SOURCE/Package.swift" "$MANIFEST" "$PLIST" "$ENTITLEMENTS"; do
  [[ -f "$FILE" ]] || { echo "Missing $FILE" >&2; exit 1; }
done

IDENTITY="${SIGN_IDENTITY:--}"
if [[ "$IDENTITY" != "-" && "$IDENTITY" != "Developer ID Application:"* ]]; then
  echo "SIGN_IDENTITY must name a Developer ID Application certificate." >&2; exit 2
fi
TEAM="${TEAM_ID:-}"
if [[ -n "$TEAM" ]]; then
  [[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || { echo "TEAM_ID must be ten capital letters or digits." >&2; exit 2; }
  # A Developer ID certificate names its team in brackets; both must agree.
  if [[ "$IDENTITY" == *")" && "$IDENTITY" != *"($TEAM)" ]]; then
    echo "SIGN_IDENTITY belongs to a different team than TEAM_ID." >&2; exit 2
  fi
elif [[ "$IDENTITY" != "-" ]]; then
  echo "TEAM_ID is required with SIGN_IDENTITY: companions need the shared app group." >&2; exit 2
fi

# manifest.json is the source of truth; Info.plist must say the same thing.
python3 "$DISTRIBUTION/extension_manifest.py" check "$MANIFEST"
ID="$(python3 "$DISTRIBUTION/extension_manifest.py" field "$MANIFEST" id)"
VERSION="$(python3 "$DISTRIBUTION/extension_manifest.py" field "$MANIFEST" version)"
PLIST_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
PLIST_EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$PLIST")"
[[ "$PLIST_ID" == "$ID" ]] || { echo "Info.plist identifier $PLIST_ID does not match manifest id $ID." >&2; exit 1; }
[[ "$PLIST_VERSION" == "$VERSION" ]] || { echo "Info.plist version $PLIST_VERSION does not match manifest version $VERSION." >&2; exit 1; }
[[ "$PLIST_EXECUTABLE" == "$NAME" ]] || { echo "CFBundleExecutable must be $NAME." >&2; exit 1; }
# The app group is added at signing time from TEAM_ID, never kept in a file.
if /usr/libexec/PlistBuddy -c 'Print :com.apple.security.application-groups' "$ENTITLEMENTS" >/dev/null 2>&1; then
  echo "Remove com.apple.security.application-groups from $ENTITLEMENTS; set TEAM_ID instead." >&2; exit 1
fi

OUT="$ROOT/build/$NAME"
SCRATCH="$OUT/swiftpm"
FLAGS=(-c release --package-path "$SOURCE" --product "$NAME" --scratch-path "$SCRATCH")
if (( ! NATIVE )); then FLAGS+=(--arch arm64 --arch x86_64); fi
# Embed Info.plist in the executable so every architecture carries the identity.
# Skipped when the package already does it itself.
if ! grep -q '__info_plist' "$SOURCE/Package.swift"; then
  FLAGS+=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$PLIST")
fi
swift build "${FLAGS[@]}"
BIN_DIR="$(swift build "${FLAGS[@]}" --show-bin-path)"

# Sign outside synced folders: Finder tags added during assembly invalidate signatures.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/notchako-extension.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$NAME" "$APP/Contents/MacOS/$NAME"
# Drop local symbol tables; global symbols stay for crash logs.
strip -x "$APP/Contents/MacOS/$NAME"
cp "$PLIST" "$APP/Contents/Info.plist"
cp "$MANIFEST" "$APP/Contents/Resources/manifest.json"
[[ ! -f "$SOURCE/Resources/AppIcon.icns" ]] || cp "$SOURCE/Resources/AppIcon.icns" "$APP/Contents/Resources/"
for BUNDLE in "$BIN_DIR"/*.bundle; do
  # SwiftPM resource bundles. Bundle.module does not look in Contents/Resources,
  # so companions load their resources through Bundle.main instead.
  [[ -d "$BUNDLE" ]] && cp -R "$BUNDLE" "$APP/Contents/Resources/"
done
if [[ -f "$SOURCE/Scripts/bundle-extras.sh" ]]; then
  # The extension's own resources and frameworks, added before anything is signed.
  (cd "$SOURCE" && bash Scripts/bundle-extras.sh "$APP")
fi
xattr -cr "$APP"

SIGN=(--force --options runtime --sign "$IDENTITY")
[[ "$IDENTITY" == "-" ]] || SIGN+=(--timestamp)
# Nested code first, deepest first, with the same identity and no entitlements.
# Resources are sealed by the outer signature and are not signed on their own.
CODE_DIRS=()
for DIR in Frameworks PlugIns XPCServices Helpers Library; do
  [[ -d "$APP/Contents/$DIR" ]] && CODE_DIRS+=("$APP/Contents/$DIR")
done
if (( ${#CODE_DIRS[@]} )); then
  while IFS= read -r NESTED; do
    codesign "${SIGN[@]}" "$NESTED"
  done < <(find "${CODE_DIRS[@]}" \( -name '*.framework' -o -name '*.dylib' -o -name '*.bundle' \
             -o -name '*.app' -o -name '*.xpc' -o \( -type f -perm -u+x -path '*/Contents/Helpers/*' \) \) -print \
           | awk -F/ '{ print NF "\t" $0 }' | sort -rn | cut -f2-)
fi

SIGNING_ENTITLEMENTS="$STAGE/$NAME.entitlements"
cp "$ENTITLEMENTS" "$SIGNING_ENTITLEMENTS"
if [[ -n "$TEAM" ]]; then
  /usr/libexec/PlistBuddy -c 'Add :com.apple.security.application-groups array' \
    -c "Add :com.apple.security.application-groups:0 string $TEAM.dev.fnsh.notchako" "$SIGNING_ENTITLEMENTS" >/dev/null
fi
codesign "${SIGN[@]}" --entitlements "$SIGNING_ENTITLEMENTS" "$APP"
"$DISTRIBUTION/verify-extension.sh" "$NAME" "$APP"

rm -rf "$OUT/$NAME.app"
mkdir -p "$OUT"
ditto "$APP" "$OUT/$NAME.app"
"$DISTRIBUTION/verify-extension.sh" "$NAME" "$OUT/$NAME.app" >/dev/null || \
  echo "The copy in $OUT failed to verify; sync metadata may have touched it. Rebuild outside synced folders." >&2
echo "Built $OUT/$NAME.app ($ID $VERSION)"
if [[ "$IDENTITY" == "-" ]]; then
  echo "Local ad-hoc build only. Developer ID signing and notarization are required before distribution."
else
  echo "Developer ID signed. Not notarized. See Documentation/release.md."
fi
