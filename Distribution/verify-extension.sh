#!/bin/bash
# Read-only inspection of a built companion app. Never signs, uploads, or launches it.
set -euo pipefail
DISTRIBUTION="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "${EXTENSIONS_ROOT:-$DISTRIBUTION/..}" && pwd)"
if (( $# != 2 )); then echo "Usage: Distribution/verify-extension.sh <Name> /path/to/<Name>.app" >&2; exit 2; fi
NAME="$1"
APP="$(cd "$2" && pwd)"
MANIFEST="$ROOT/Extensions/$NAME/manifest.json"
BIN="$APP/Contents/MacOS/$NAME"
INFO="$APP/Contents/Info.plist"
fail() { echo "$NAME: $*" >&2; exit 1; }
[[ -f "$MANIFEST" ]] || fail "missing source manifest $MANIFEST"
[[ -f "$BIN" ]] || fail "missing executable Contents/MacOS/$NAME"
[[ -f "$INFO" ]] || fail "missing Contents/Info.plist"

# What each permission may add. A manifest permission allows its entitlement and
# requires its usage description; every other usage description must be absent.
#   permission          entitlement it may use                  usage description it needs
PERMISSIONS='
camera              com.apple.security.device.camera        NSCameraUsageDescription
systemAudioCapture  com.apple.security.device.audio-input   NSAudioCaptureUsageDescription
'
# The permissions each known extension declares. A manifest that asks for more fails.
#   extension         permissions
DECLARED='
NotchWho          camera
BrowserLiveAudio  systemAudioCapture
'
# What belongs to one extension only. Any other app that contains it fails, so
# installing one companion never ships another one's engine.
#   owner             kind       marker
MARKERS='
NotchWho          framework  Vision
NotchWho          framework  CoreML
NotchWho          string     NotchWhoEngine
NotchWho          string     MobileFaceNet
NotchWho          string     MiniFASNet
BrowserLiveAudio  framework  MediaRemoteAdapter
BrowserLiveAudio  file       mediaremote-adapter
BrowserLiveAudio  string     AudioHardwareCreateProcessTap
BrowserLiveAudio  string     CATapDescription
BrowserLiveAudio  string     MRMediaRemote
'
APP_GROUP_SUFFIX=dev.fnsh.notchako

TMP="$(mktemp -d "${TMPDIR:-/tmp}/notchako-verify.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

# Identity: manifest shape, bundle and bundled manifest against the source manifest.
python3 "$DISTRIBUTION/extension_manifest.py" check "$MANIFEST" || fail "invalid manifest.json"
[[ -f "$APP/Contents/Resources/manifest.json" ]] || fail "missing Contents/Resources/manifest.json"
cmp -s "$MANIFEST" "$APP/Contents/Resources/manifest.json" || fail "bundled manifest.json differs from the source manifest"
ID="$(python3 "$DISTRIBUTION/extension_manifest.py" field "$MANIFEST" id)"
VERSION="$(python3 "$DISTRIBUTION/extension_manifest.py" field "$MANIFEST" version)"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$INFO" 2>/dev/null; }
[[ "$(plist CFBundleIdentifier)" == "$ID" ]] || fail "bundle identifier $(plist CFBundleIdentifier) is not manifest id $ID"
[[ "$(plist CFBundleShortVersionString)" == "$VERSION" ]] || fail "bundle version $(plist CFBundleShortVersionString) is not manifest version $VERSION"
[[ "$(plist CFBundleExecutable)" == "$NAME" ]] || fail "CFBundleExecutable is not $NAME"
[[ "$(plist LSUIElement)" == "true" ]] || fail "LSUIElement must be true: companions are agent apps"
[[ -n "$(plist LSMinimumSystemVersion)" ]] || fail "LSMinimumSystemVersion is missing"

# URL scheme: the one Notchako opens to start the companion in the background.
#   extension         scheme
SCHEMES='
NotchWho          notchako-notchwho
BrowserLiveAudio  notchako-liveaudio
'
SCHEME="$(awk -v n="$NAME" '$1 == n { print $2 }' <<< "$SCHEMES")"
if [[ -n "$SCHEME" ]]; then
  python3 - "$INFO" "$SCHEME" <<'PY' || fail "CFBundleURLTypes must register the $SCHEME scheme"
import plistlib, sys
info = plistlib.load(open(sys.argv[1], "rb"))
schemes = {s for t in info.get("CFBundleURLTypes", []) for s in t.get("CFBundleURLSchemes", [])}
sys.exit(0 if sys.argv[2] in schemes else 1)
PY
fi

# Permissions: the manifest's permissions decide entitlements and usage descriptions.
python3 - "$MANIFEST" > "$TMP/permissions.txt" <<'PY'
import json, sys
print("\n".join(json.load(open(sys.argv[1]))["permissions"]))
PY
EXPECTED_DECLARED="$(awk -v n="$NAME" '$1 == n { $1 = ""; print }' <<< "$DECLARED" | tr ' ' '\n' | sed '/^$/d' | sort)"
if [[ -n "$EXPECTED_DECLARED" ]]; then
  [[ "$(sort "$TMP/permissions.txt" | sed '/^$/d')" == "$EXPECTED_DECLARED" ]] || \
    fail "manifest permissions differ from what $NAME is known to need: $(echo $EXPECTED_DECLARED)"
fi
ALLOWED_ENTITLEMENTS=(com.apple.security.application-groups)
REQUIRED_USAGE=()
while read -r PERMISSION ENTITLEMENT USAGE; do
  [[ -n "$PERMISSION" ]] || continue
  if grep -qx "$PERMISSION" "$TMP/permissions.txt"; then
    ALLOWED_ENTITLEMENTS+=("$ENTITLEMENT"); REQUIRED_USAGE+=("$USAGE")
  fi
done <<< "$PERMISSIONS"
while read -r PERMISSION; do
  [[ -z "$PERMISSION" ]] || awk -v p="$PERMISSION" '$1 == p { found = 1 } END { exit !found }' <<< "$PERMISSIONS" || \
    fail "permission $PERMISSION is not in the table in verify-extension.sh"
done < "$TMP/permissions.txt"
python3 - "$INFO" "${REQUIRED_USAGE[@]+"${REQUIRED_USAGE[@]}"}" <<'PY' || fail "usage descriptions do not match the manifest permissions"
import plistlib, sys
info = plistlib.load(open(sys.argv[1], "rb"))
required = set(sys.argv[2:])
present = {k for k in info if k.startswith("NS") and k.endswith("UsageDescription")}
for key in sorted(required - present):
    print(f"missing {key}", file=sys.stderr)
for key in sorted(present - required):
    print(f"{key} is present but no manifest permission needs it", file=sys.stderr)
for key in sorted(required & present):
    if not str(info[key]).strip():
        print(f"{key} is empty", file=sys.stderr)
sys.exit(1 if present != required or any(not str(info[k]).strip() for k in present) else 0)
PY

# Signature.
codesign --verify --deep --strict "$APP" || fail "signature is not valid"
codesign -d --verbose=4 "$APP" > /dev/null 2> "$TMP/signature.txt"
codesign -d --entitlements - --xml "$APP" > "$TMP/entitlements.plist" 2>/dev/null || true
[[ -s "$TMP/entitlements.plist" ]] || echo '<plist version="1.0"><dict/></plist>' > "$TMP/entitlements.plist"
ADHOC=0
grep -q '^Signature=adhoc' "$TMP/signature.txt" && ADHOC=1
TEAM="$(sed -n 's/^TeamIdentifier=//p' "$TMP/signature.txt")"
if (( ! ADHOC )); then
  grep -q 'flags=.*runtime' "$TMP/signature.txt" || fail "Hardened Runtime is missing"
  grep -q '^Authority=Developer ID Application:' "$TMP/signature.txt" || fail "not signed with a Developer ID Application certificate"
  grep -q '^Timestamp=' "$TMP/signature.txt" || fail "signature has no secure timestamp"
  [[ "$TEAM" =~ ^[A-Z0-9]{10}$ ]] || fail "signature has no Team ID"
fi
python3 - "$TMP/entitlements.plist" "$ADHOC" "$TEAM" "$APP_GROUP_SUFFIX" "${ALLOWED_ENTITLEMENTS[@]}" <<'PY' || fail "entitlements are not allowed"
import plistlib, re, sys
path, adhoc, team, suffix, allowed = sys.argv[1], sys.argv[2] == "1", sys.argv[3], sys.argv[4], set(sys.argv[5:])
entitlements = plistlib.load(open(path, "rb"))
never = {"com.apple.security.get-task-allow", "com.apple.security.cs.disable-library-validation"}
bad = False
for key in sorted(set(entitlements) & never):
    print(f"{key} must never be present", file=sys.stderr); bad = True
for key in sorted(set(entitlements) - allowed - never):
    print(f"{key} is not on this extension's allow-list", file=sys.stderr); bad = True
for key, value in entitlements.items():
    if key in allowed and key != "com.apple.security.application-groups" and value is not True:
        print(f"{key} must be true", file=sys.stderr); bad = True
groups = entitlements.get("com.apple.security.application-groups")
if groups is None:
    if not adhoc:
        print("a Developer ID companion needs the shared app group; set TEAM_ID", file=sys.stderr); bad = True
elif not (isinstance(groups, list) and len(groups) == 1 and isinstance(groups[0], str)
          and re.fullmatch(r"[A-Z0-9]{10}\." + re.escape(suffix), groups[0])):
    print(f"the only app group allowed is <Team ID>.{suffix}", file=sys.stderr); bad = True
elif not adhoc and groups[0] != f"{team}.{suffix}":
    print("the app group's Team ID differs from the signing team", file=sys.stderr); bad = True
sys.exit(1 if bad else 0)
PY

# Every Mach-O file in the bundle, and the identity embedded in each architecture.
: > "$TMP/macho.txt"
while IFS= read -r FILE; do
  file -b "$FILE" | grep -q 'Mach-O' && echo "$FILE" >> "$TMP/macho.txt"
done < <(find "$APP" -type f)
ARCHS="$(lipo -archs "$BIN")"
for ARCH in $ARCHS; do
  otool -arch "$ARCH" -s __TEXT __info_plist "$BIN" > "$TMP/section.txt"
  python3 - "$TMP/section.txt" "$ID" "$VERSION" "$ARCH" <<'PY' || fail "embedded Info.plist is wrong for $ARCH"
import pathlib, plistlib, re, sys
rows = pathlib.Path(sys.argv[1]).read_text().splitlines()
words = [word for line in rows if re.match(r'^[0-9a-fA-F]{8,16}\s', line) for word in line.split()[1:]]
# otool formats arm64 as little-endian words and x86_64 as individual bytes.
data = b''.join(bytes.fromhex(word)[::-1] if len(word) == 8 else bytes.fromhex(word) for word in words)
if not data:
    sys.exit(f"{sys.argv[4]} has no __TEXT,__info_plist section")
embedded = plistlib.loads(data.rstrip(b'\0'))
if embedded.get('CFBundleIdentifier') != sys.argv[2]:
    sys.exit(f"{sys.argv[4]} carries identifier {embedded.get('CFBundleIdentifier')}")
if embedded.get('CFBundleShortVersionString') != sys.argv[3]:
    sys.exit(f"{sys.argv[4]} carries version {embedded.get('CFBundleShortVersionString')}")
PY
done
if (( ! ADHOC )); then
  # Nested code must come from the same team.
  while IFS= read -r FILE; do
    NESTED_TEAM="$(codesign -d --verbose=2 "$FILE" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
    [[ "$NESTED_TEAM" == "$TEAM" ]] || fail "${FILE#"$APP"/} is signed by another team"
  done < "$TMP/macho.txt"
fi

# No model weights, ever.
WEIGHTS="$(find "$APP" \( -iname '*.mlmodel' -o -iname '*.mlmodelc' -o -iname '*.mlpackage' -o -iname '*.onnx' \) -print)"
[[ -z "$WEIGHTS" ]] || fail "model weights are bundled: ${WEIGHTS//$APP\//}"

# Independence: nothing that belongs to another extension.
: > "$TMP/libraries.txt"; : > "$TMP/strings.txt"
while IFS= read -r FILE; do
  for ARCH in $(lipo -archs "$FILE" 2>/dev/null || echo ""); do
    otool -arch "$ARCH" -L "$FILE" >> "$TMP/libraries.txt" 2>/dev/null || true
  done
  nm -a "$FILE" >> "$TMP/strings.txt" 2>/dev/null || true
  strings -a "$FILE" >> "$TMP/strings.txt"
done < "$TMP/macho.txt"
(cd "$APP" && find . -print) > "$TMP/files.txt"
while read -r OWNER KIND MARKER; do
  [[ -n "$OWNER" && "$OWNER" != "$NAME" ]] || continue
  case "$KIND" in
    framework) grep -q "/$MARKER.framework/" "$TMP/libraries.txt" && fail "links $MARKER.framework, which belongs to $OWNER" ;;
    file) grep -qi "$MARKER" "$TMP/files.txt" && fail "contains a $MARKER file, which belongs to $OWNER" ;;
    string) grep -q "$MARKER" "$TMP/strings.txt" && fail "contains $MARKER, which belongs to $OWNER" ;;
    *) fail "unknown marker kind $KIND" ;;
  esac
done <<< "$MARKERS"

# Development-only paths and switches are compiled into debug builds only.
DEVELOPMENT_ONLY='
Vendor/mediaremote-adapter/bin
build/MediaRemoteAdapter.framework
BROWSERLIVEAUDIO_SYNTHETIC
BROWSERLIVEAUDIO_MANIFEST
NOTCHWHO_MANIFEST
NOTCHAKO_EXTENSION_IPC_DIR
Synthetic Song
'
while IFS= read -r MARKER; do
  [[ -z "$MARKER" ]] || ! grep -qF "$MARKER" "$TMP/strings.txt" || fail "contains the development-only text '$MARKER'"
done <<< "$DEVELOPMENT_ONLY"

if (( ADHOC )); then
  echo "Verified $NAME $VERSION ($ID): ad-hoc signature, $(echo "$ARCHS" | tr ' ' '/'). Not distributable."
else
  echo "Verified $NAME $VERSION ($ID): Developer ID team $TEAM, Hardened Runtime, $(echo "$ARCHS" | tr ' ' '/')."
fi
