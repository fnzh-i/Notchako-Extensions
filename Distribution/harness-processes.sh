#!/bin/bash
# Lists harness processes started from inside one folder, one "pid command"
# line each, and nothing else. Distribution/e2e.sh gives each run its own
# folder, so a harness from another run, or any other process that merely
# mentions a harness in its arguments, is never counted.
#
# Usage: Distribution/harness-processes.sh <folder>
set -euo pipefail
if (( $# != 1 )) || [[ ! -d "$1" ]]; then
  echo "Usage: Distribution/harness-processes.sh <folder>" >&2
  exit 2
fi
# A process shows the path it was started with, which may go through a
# symbolic link (/var and /private/var), so both spellings are matched.
literal() { printf '%s' "$1" | sed 's/[]\.[*^$()+?{}|]/\\&/g'; }
GIVEN="$(literal "$(cd "$1" && pwd -L)")"
REAL="$(literal "$(cd "$1" && pwd -P)")"
pgrep -fl "^($GIVEN|$REAL)/([^ ]*/)?(notchwho|liveaudio)-harness( |\$)" || true
