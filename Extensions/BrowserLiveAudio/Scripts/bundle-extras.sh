#!/bin/bash
# Adds the vendored MediaRemote adapter to an assembled BrowserLiveAudio.app:
#   Contents/Frameworks/MediaRemoteAdapter.framework   (built from Vendor/ by build-adapter.sh)
#   Contents/Resources/mediaremote-adapter.pl          (the adapter script)
#   Contents/Resources/mediaremote-adapter-LICENSE.txt (its BSD licence; binary
#                                                       redistribution must carry it)
# These are the places AdapterResources.locate() looks.
#
# Usage: Scripts/bundle-extras.sh <path to BrowserLiveAudio.app>
# Distribution/build-extension.sh runs it before signing and signs the nested
# framework itself, so this script signs nothing of its own. The framework is
# built in a temporary folder, never inside the repository.
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "Usage: $0 <path to BrowserLiveAudio.app>" >&2
  exit 64
fi
[ -d "$1/Contents" ] || { echo "$1 is not an app bundle." >&2; exit 1; }
APP="$(cd "$1" && pwd)"
cd "$(dirname "$0")/.."

VENDOR=Vendor/mediaremote-adapter
WORK="$(mktemp -d "${TMPDIR:-/tmp}/browserliveaudio-adapter.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

bash Scripts/build-adapter.sh "$WORK" >/dev/null

mkdir -p "$APP/Contents/Frameworks" "$APP/Contents/Resources"
rm -rf "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
ditto "$WORK/MediaRemoteAdapter.framework" "$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
cp "$VENDOR/bin/mediaremote-adapter.pl" "$APP/Contents/Resources/mediaremote-adapter.pl"
cp "$VENDOR/LICENSE" "$APP/Contents/Resources/mediaremote-adapter-LICENSE.txt"
echo "Added MediaRemoteAdapter.framework and the adapter script to $(basename "$APP")"
