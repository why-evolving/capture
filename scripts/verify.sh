#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
case "${1:-}" in
  ""|--interactive) ;;
  --release) [[ $# == 2 ]] || exit 2; exec python3 scripts/check-experience.py "$2" ;;
  *) echo 'usage: verify.sh [--interactive | --release artifacts/verify-…]' >&2; exit 2 ;;
esac
RUN="verify-$(date +%Y%m%d-%H%M%S)-$$"
RUN_DIR="$ROOT/artifacts/$RUN"
OUT="$ROOT/.build/$RUN"
APP="$OUT/Capture.app"
BIN="$APP/Contents/MacOS/Capture"
mkdir -p artifacts .build
mkdir "$RUN_DIR" "$OUT"
printf 'Evidence: %s\n' "$RUN_DIR"
git rev-parse --verify HEAD > "$RUN_DIR/source.txt"
python3 scripts/check-docs.py
python3 scripts/ui-controls.py --check
python3 scripts/check-native-report.py --self-test > "$RUN_DIR/report-validator.log" 2>&1
python3 scripts/check-experience.py --self-test > "$RUN_DIR/experience-validator.log" 2>&1
zsh scripts/test.sh > "$RUN_DIR/core.log" 2>&1
zsh scripts/build.sh "$OUT" > "$RUN_DIR/build.log" 2>&1
python3 scripts/signing.py verify "$APP" >> "$RUN_DIR/build.log" 2>&1
python3 scripts/check-publication.py --binary "$BIN" | tee "$RUN_DIR/privacy-scan.json"
python3 - "$APP" "$RUN_DIR" <<'PY'
import json, plistlib, sys
from pathlib import Path
app, run = map(Path, sys.argv[1:])
info = plistlib.loads((app/'Contents/Info.plist').read_bytes())
(run/'built.json').write_text(json.dumps(dict(candidate=run.name, version=info['CFBundleShortVersionString'], build=info['CFBundleVersion'])))
PY
report() { python3 scripts/check-native-report.py "$@"; }
offline() {
    local suite="$1"; shift
    "$BIN" --self-check "$RUN_DIR/$suite" "$@" > "$RUN_DIR/$suite.log" 2>&1
}
interactive() {
    local suite="$1"; shift
    open -n -W "$APP" --args --self-check "$RUN_DIR/$suite" "$@"
}
offline workflow --workflow-only
report "$RUN_DIR/workflow" --workflow-only
offline login-items --login-item-only
report "$RUN_DIR/login-items" --login-items
if [[ "${1:-}" != --interactive ]]; then
    offline selection --selection-only
    offline after-flow --after-flow-only
    offline after-flow/relaunch --preset-relaunch
    report "$RUN_DIR/after-flow" --after-flow
    offline recording --recording-only
    report "$RUN_DIR/recording" --recording-offline
    echo 'Offline only. Desktop checks and UI review are pending.'
    exit 0
fi
interactive native --screen-check
offline native/relaunch --preset-relaunch
report "$RUN_DIR/native" --after-flow
report "$RUN_DIR/native"
interactive quick --quick-recording-only
report "$RUN_DIR/quick" --quick-recording
interactive live --recording-only --recording-screen-check
report "$RUN_DIR/live" --recording
for SIZE in standard compact; do
    EXTRA=()
    if [[ "$SIZE" == compact ]]; then EXTRA=(--performance-compact); fi
    interactive "editor-$SIZE" --editor-performance --performance-clicks "${EXTRA[@]}"
    report "$RUN_DIR/editor-$SIZE" --editor-tabs
done
swift scripts/check-desktop.swift --verify "$RUN"
python3 scripts/check-experience.py --collect "$RUN_DIR"
