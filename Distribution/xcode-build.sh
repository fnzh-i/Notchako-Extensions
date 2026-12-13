#!/bin/bash
# Called by the shared Xcode schemes. Compilation and tests only; packaging and
# signing stay explicit (Distribution/build-extension.sh).
set -euo pipefail
DISTRIBUTION="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "${EXTENSIONS_ROOT:-$DISTRIBUTION/..}" && pwd)"
cd "$ROOT"
TARGET="${1:?Missing target}"
CONFIG="${2:?Missing configuration}"
[[ "$TARGET" =~ ^[A-Za-z][A-Za-z0-9]*(-Tests)?$ ]] || exit 2
case "$CONFIG" in Debug*) MODE=debug ;; Release*) MODE=release ;; *) exit 2 ;; esac
SCRATCH="$ROOT/build/Xcode/$TARGET"
if [[ "$TARGET" == *-Tests ]]; then
  # <Package>-Tests runs the tests of Packages/<Package>.
  exec swift test -c "$MODE" --package-path "Packages/${TARGET%-Tests}" --scratch-path "$SCRATCH"
fi
exec swift build -c "$MODE" --package-path "Extensions/$TARGET" --product "$TARGET" --scratch-path "$SCRATCH"
