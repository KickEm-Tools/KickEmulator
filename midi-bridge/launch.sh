#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
exec xcrun swift \
  -module-cache-path "${TMPDIR:-/tmp}/kickem-swift-module-cache" \
  "$ROOT/midi-bridge/main.swift" \
  "$ROOT/midi-bridge/mapping.json"
