# SPDX-License-Identifier: AGPL-3.0-or-later
#
# What the checks need from the platform. Source it with CHECKS set. On Windows the checks run in
# Git Bash (Git for Windows): `sh checks/smoke`.
#
#   running PID    true while the process runs
#   ON_WINDOWS     1 there, else empty

ON_WINDOWS=""

case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
        ON_WINDOWS=1
        # `python3` is often missing, or only the Microsoft Store's placeholder. This one also
        # drops the carriage returns Python prints there, which would end up in shell variables.
        KICKEM_BIN="$CHECKS/out/.bin"
        mkdir -p "$KICKEM_BIN"
        cat > "$KICKEM_BIN/python3" <<'SHIM'
#!/bin/bash
set -o pipefail
if command -v py >/dev/null 2>&1; then py -3 "$@"; else python "$@"; fi | tr -d '\r'
SHIM
        chmod +x "$KICKEM_BIN/python3"
        PATH="$KICKEM_BIN:$PATH"
        export PATH
        # Git Bash's kill knows only its own processes, not Windows process ids.
        running() { tasklist //FI "PID eq $1" //NH 2>/dev/null | grep -qw "$1"; }
        ;;
    *)
        running() { kill -0 "$1" 2>/dev/null; }
        ;;
esac
