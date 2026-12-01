#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-}"
case "$MODE" in
    launcher|shortcuts|interface) [[ $# == 2 ]] || { echo "Usage: $0 {launcher|shortcuts|interface} DISPLAY_ID" >&2; exit 2; } ;;
    recovery) [[ $# == 1 ]] || exit 2 ;;
    preview|preview-aspect|pinned|return|lifecycle|layout) [[ $# == 1 ]] || exit 2
        if pgrep -x Loupe >/dev/null; then echo 'Quit the workspace app before controller tests.' >&2; exit 1; fi ;;
    *) echo "Usage: $0 {launcher DISPLAY_ID|shortcuts DISPLAY_ID|interface DISPLAY_ID|recovery|preview|preview-aspect|pinned|return|lifecycle|layout}" >&2; exit 2 ;;
esac
APP="$ROOT/build/development/掌桌 Dev.app"
FIXTURE="$ROOT/build/development/Workspace Fixture.app"
[[ -x "$APP/Contents/MacOS/Loupe" && -x "$FIXTURE/Contents/MacOS/WorkspaceFixture" ]] || {
    echo 'Run scripts/build-app.sh --development first.' >&2; exit 1;
}
OUTPUT="$ROOT/build/validation/$MODE-$(date +%Y%m%d-%H%M%S)"
mkdir "$OUTPUT"
python3 - "$MODE" "$APP" "$FIXTURE" "$OUTPUT" "${2:-}" <<'PY'
import json, subprocess, sys
from pathlib import Path
mode, app, fixture, output, display = sys.argv[1:]
out = Path(output)
command = [str(Path(app)/'Contents/MacOS/Loupe')]
if mode == 'recovery':
    result = out/'probe-result.json'
    command += ['--recovery-probe', '--probe-output', output]
elif mode in ('launcher', 'shortcuts', 'interface'):
    result = out/'probe-result.json'
    command += ['--shortcut-probe' if mode == 'shortcuts' else '--launcher-probe', display, '--probe-output', output,
                '--window-fixture', str(Path(fixture)/'Contents/MacOS/WorkspaceFixture')]
    if mode == 'interface': command += ['--interface-only']
else:
    result = out/'result.json'
    command += [f'--{mode}-test-output', str(result), '--preview-fixture-app', fixture]
process = subprocess.Popen(command)
try:
    process.wait(timeout=120)
except subprocess.TimeoutExpired:
    process.terminate()
    try: process.wait(timeout=10)
    except subprocess.TimeoutExpired: process.kill(); process.wait()
    raise SystemExit(f'Test timed out: {output}')
if not result.exists():
    raise SystemExit(f'Test did not produce a result (process exit {process.returncode}): {output}')
data = json.loads(result.read_text())
checks = data.get('checks', {})
failed = [key for key, value in checks.items() if value is not True]
print(json.dumps({'mode': mode, 'passed': data.get('passed'), 'checks': len(checks),
                  'failed': failed, 'result': str(result)}, ensure_ascii=False))
sys.exit(0 if data.get('passed') is True and checks and not failed else 1)
PY
