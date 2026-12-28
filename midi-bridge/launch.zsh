#!/bin/zsh
set -eu

ROOT=${0:A:h:h}
if [[ -n ${KICKEM_RUN_DIR:-} ]]; then
  RUN_DIR=${KICKEM_RUN_DIR:A}
else
  CACHE_ROOT=${KICKEM_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/kickem}
  RUN_DIR=${CACHE_ROOT:A}/run
fi
export KICKEM_RUN_DIR="$RUN_DIR"

if ! python3 -c 'import json, os, sys
try:
    with open(sys.argv[1]) as f: state = json.load(f)
    pids = [int(state[k]) for k in ("kick_pid", "panel_pid")]
    assert not state.get("stopped") and all(pid > 0 for pid in pids)
    for pid in pids: os.kill(pid, 0)
except (OSError, ValueError, KeyError, TypeError, AssertionError):
    raise SystemExit(1)' "$RUN_DIR/state.json"; then
  print 'kickem-midi: starting KickEmulator'
  "$ROOT/kickem" run --detach --screen embedded --out "$RUN_DIR"
fi

if pgrep -f "$ROOT/midi-bridge/main.swift" >/dev/null 2>&1; then
  print 'kickem-midi: bridge already running'
  exit 0
fi

export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
exec xcrun swift \
  -module-cache-path "${TMPDIR:-/tmp}/kickem-swift-module-cache" \
  "$ROOT/midi-bridge/main.swift" \
  "$ROOT/midi-bridge/mapping.json"
