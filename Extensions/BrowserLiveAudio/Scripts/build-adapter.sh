#!/bin/bash
# Builds MediaRemoteAdapter.framework from Vendor/mediaremote-adapter.
# This lets Browser Live Audio read "Now Playing" from any app (Spotify,
# Music, browsers…) on macOS 15.4+, via Apple's own /usr/bin/perl.
#
# Usage: Scripts/build-adapter.sh <output-directory>
# Writes <output-directory>/MediaRemoteAdapter.framework, signed ad hoc.
# The app's own signing step signs it again with the release identity.
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "Usage: $0 <output-directory>" >&2
  exit 64
fi
mkdir -p "$1"
OUT_DIR="$(cd "$1" && pwd)"
cd "$(dirname "$0")/.."

SRC=Vendor/mediaremote-adapter
OUT="$OUT_DIR/MediaRemoteAdapter.framework"
rm -rf "$OUT"
mkdir -p "$OUT/Versions/A/Resources"

clang -dynamiclib -fobjc-arc -fvisibility=default -O2 \
  -arch arm64 -arch x86_64 -mmacosx-version-min=15.0 \
  -I "$SRC/include" -I "$SRC/src" \
  -framework Foundation -framework AppKit -framework UniformTypeIdentifiers \
  -install_name @rpath/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter \
  "$SRC"/src/adapter/*.m "$SRC"/src/private/*.m "$SRC"/src/utility/*.m \
  -o "$OUT/Versions/A/MediaRemoteAdapter"

cat > "$OUT/Versions/A/Resources/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.vandenbe.MediaRemoteAdapter</string>
<key>CFBundleName</key><string>MediaRemoteAdapter</string>
<key>CFBundleExecutable</key><string>MediaRemoteAdapter</string>
<key>CFBundlePackageType</key><string>FMWK</string>
</dict></plist>
PLIST
ln -sfn A "$OUT/Versions/Current"
ln -sfn Versions/Current/MediaRemoteAdapter "$OUT/MediaRemoteAdapter"
ln -sfn Versions/Current/Resources "$OUT/Resources"

xattr -cr "$OUT"
codesign --force --sign - "$OUT"
echo "Built $OUT"
