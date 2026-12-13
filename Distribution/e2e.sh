#!/bin/bash
# Runs Notchako's end-to-end tests against the two companion harnesses: the host's
# real extension backend in the test process, each companion in its own process,
# over a real Unix socket. The harnesses are command-line programs with a scripted
# face engine and made-up sound; no app is launched, no window is shown and no
# permission is asked for. See Documentation/end-to-end-testing.md.
#
# Usage: Distribution/e2e.sh [<Notchako repository>] [--edition direct|appstore-companions|all] [--runs <n>]
#   The host repository defaults to NOTCHAKO_HOST_ROOT, then ../Notchako next to this repository.
#   Everything is built under NOTCHAKO_BUILD_ROOT/e2e, or a new temporary folder; never inside a repository.
set -euo pipefail
DISTRIBUTION="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "${EXTENSIONS_ROOT:-$DISTRIBUTION/..}" && pwd)"

usage() {
  echo "Usage: Distribution/e2e.sh [<Notchako repository>] [--edition direct|appstore-companions|all] [--runs <n>]" >&2
  exit 2
}

HOST_ARG=""
EDITION="all"
RUNS=1
while (( $# > 0 )); do
  case "$1" in
    --edition) (( $# >= 2 )) || usage; EDITION="$2"; shift 2 ;;
    --runs) (( $# >= 2 )) || usage; RUNS="$2"; shift 2 ;;
    -h|--help) usage ;;
    -*) usage ;;
    *) [[ -z "$HOST_ARG" ]] || usage; HOST_ARG="$1"; shift ;;
  esac
done
case "$EDITION" in
  direct) EDITIONS=(direct) ;;
  appstore-companions) EDITIONS=(appstore-companions) ;;
  all) EDITIONS=(direct appstore-companions) ;;
  *) usage ;;
esac
[[ "$RUNS" =~ ^[1-9][0-9]?$ ]] || { echo "--runs takes 1 to 99." >&2; exit 2; }

HOST_PATH="${HOST_ARG:-${NOTCHAKO_HOST_ROOT:-$ROOT/../Notchako}}"
[[ -f "$HOST_PATH/Package.swift" ]] || { echo "No Notchako repository at $HOST_PATH (pass it, or set NOTCHAKO_HOST_ROOT)." >&2; exit 1; }
HOST="$(cd "$HOST_PATH" && pwd -P)"
ROOT_REAL="$(cd "$ROOT" && pwd -P)"

if [[ -n "${NOTCHAKO_BUILD_ROOT:-}" ]]; then
  mkdir -p "$NOTCHAKO_BUILD_ROOT/e2e"
  OUT="$(cd "$NOTCHAKO_BUILD_ROOT/e2e" && pwd -P)"
else
  OUT="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/notchako-e2e.XXXXXX")" && pwd -P)"
fi
for REPOSITORY in "$ROOT_REAL" "$HOST"; do
  case "$OUT/" in
    "$REPOSITORY"/*) echo "The build folder $OUT is inside $REPOSITORY; set NOTCHAKO_BUILD_ROOT elsewhere." >&2; exit 2 ;;
  esac
done
echo "Building in $OUT"

# 1. Both harnesses, debug only: they trust unsigned peers and refuse to run as release builds.
HARNESS_PACKAGE="$ROOT/Tools/CompanionHarness"
HARNESS_SCRATCH="$OUT/harness-swiftpm"
for PRODUCT in notchwho-harness liveaudio-harness; do
  swift build --package-path "$HARNESS_PACKAGE" --scratch-path "$HARNESS_SCRATCH" --product "$PRODUCT"
done
BIN_PATH="$(swift build --package-path "$HARNESS_PACKAGE" --scratch-path "$HARNESS_SCRATCH" --show-bin-path)"
BIN="$OUT/harnesses"
rm -rf "$BIN"
mkdir -p "$BIN"
cp "$BIN_PATH/notchwho-harness" "$BIN_PATH/liveaudio-harness" "$BIN/"
# Each harness reads its companion's own manifest; the tests put it in the bundle they assemble.
cp "$ROOT/Extensions/NotchWho/manifest.json" "$BIN/notchwho-harness.manifest.json"
cp "$ROOT/Extensions/BrowserLiveAudio/manifest.json" "$BIN/liveaudio-harness.manifest.json"
echo "Harnesses in $BIN"

# 2. The host's end-to-end suites, once per edition and run. Every harness this
# run starts lives under its own folder, so the check at the end counts only those.
RUN_FOLDER="$OUT/work/run-$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$RUN_FOLDER"
FAILED=0
SUMMARY=()
for EDITION_NAME in "${EDITIONS[@]}"; do
  case "$EDITION_NAME" in
    direct) EDITION_ENV=(NOTCHAKO_EDITION=direct NOTCHAKO_APPSTORE_COMPANIONS=) ;;
    appstore-companions) EDITION_ENV=(NOTCHAKO_EDITION=appstore NOTCHAKO_APPSTORE_COMPANIONS=1) ;;
  esac
  for (( RUN = 1; RUN <= RUNS; RUN++ )); do
    WORK="$RUN_FOLDER/$EDITION_NAME-$RUN"
    LOG="$OUT/$EDITION_NAME-$RUN.log"
    mkdir -p "$WORK"
    echo "== $EDITION_NAME, run $RUN of $RUNS (log: $LOG)"
    set +e
    env "${EDITION_ENV[@]}" \
      NOTCHAKO_EXTENSIONKIT_PATH="$ROOT/Packages/NotchakoExtensionKit" \
      NOTCHAKO_E2E_HARNESS_DIR="$BIN" \
      NOTCHAKO_E2E_WORK_DIR="$WORK" \
      swift test --package-path "$HOST" --scratch-path "$OUT/host-$EDITION_NAME" --filter ExtensionEndToEnd \
      2>&1 | tee "$LOG"
    STATUS=${PIPESTATUS[0]}
    set -e
    RESULT="$(grep -E "Test run with [0-9]+ tests? .*(passed|failed)" "$LOG" | tail -n 1 || true)"
    SUMMARY+=("$EDITION_NAME run $RUN: exit $STATUS ${RESULT:-(no summary line)}")
    (( STATUS == 0 )) || FAILED=1
  done
done

# 3. Nothing this run started may outlive the tests.
LEFT="$("$DISTRIBUTION/harness-processes.sh" "$RUN_FOLDER")"
echo
printf '%s\n' "${SUMMARY[@]}"
if [[ -n "$LEFT" ]]; then
  echo "Harness processes still running:" >&2
  echo "$LEFT" >&2
  FAILED=1
fi
exit "$FAILED"
