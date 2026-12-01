#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE=production
SWIFT_FLAGS=(-O)
TARGET=arm64-apple-macos14.0
if [[ "${1:-}" == "--development" ]]; then
    MODE=development
    SWIFT_FLAGS=(-Onone -D WORKSPACE_TESTING)
elif [[ "${1:-}" == "--release" ]]; then
    MODE=release
elif [[ $# -gt 0 ]]; then
    echo "Usage: $0 [--development|--release]" >&2; exit 2
fi
[[ $# -le 1 ]] || { echo "Usage: $0 [--development|--release]" >&2; exit 2; }
BUILD="$ROOT/build/$MODE"
CONFIG="$ROOT/assets/branding.json"
if [[ -z "${SIGNING_IDENTITY:-}" ]]; then
    if [[ "$MODE" == release ]]; then
        SIGNING_IDENTITY='-'
    elif security find-identity -v -p codesigning 2>/dev/null | rg -F '"Loupe Dev"' >/dev/null; then
        SIGNING_IDENTITY='Loupe Dev'
    else
        SIGNING_IDENTITY='-'
    fi
fi
APP_NAME="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["displayName"])' "$CONFIG")"
BUNDLE_NAME="$APP_NAME"
[[ "$MODE" != development ]] || BUNDLE_NAME="$APP_NAME Dev"
APP="$BUILD/$BUNDLE_NAME.app"
mkdir -p "$BUILD"
python3 - "$CONFIG" "$BUILD" <<'PY'
import json,sys
from pathlib import Path
b=json.load(open(sys.argv[1]));p=Path(sys.argv[2])
q=lambda s:json.dumps(s,ensure_ascii=False)
(p/'Branding.swift').write_text('enum AppBranding {\n'+f'    static let name = {q(b["displayName"])}\n    static let workspaceDisplayName = {q(b["workspaceDisplayName"])}\n    static let subtitle = {q(b["subtitle"])}\n    static let bundleIdentifier = {q(b["bundleIdentifier"])}\n'+'}\n')
(p/'Branding.h').write_text('#define WORKSPACE_DISPLAY_NAME @'+q(b['workspaceDisplayName'])+'\n')
PY
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$ROOT/docs/usage.md" "$APP/Contents/Resources/UsageGuide.md"
clang -target "$TARGET" -fobjc-arc -include "$BUILD/Branding.h" -c "$ROOT/macos/Workspace/VirtualDisplay.m" -o "$BUILD/VirtualDisplay.o"
swift "$ROOT/assets/MakeIcon.swift" "$BUILD/AppIcon.iconset" "$APP/Contents/Resources/MenuBarIcon.png"
iconutil -c icns "$BUILD/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
SOURCES=()
while IFS= read -r -d '' file; do SOURCES+=("$file"); done < <(find "$ROOT/macos" -name '*.swift' -print0)
if [[ "$MODE" == development ]]; then
    SOURCES+=("$ROOT/tests/WorkspaceLauncherProbe.swift" "$ROOT/tests/WorkspaceShortcutProbe.swift" "$ROOT/tests/WorkspaceConnectionRecoveryProbe.swift" "$ROOT/tests/WorkspaceControllerChecks.swift" "$ROOT/tests/WorkspaceWindowReturnChecks.swift" "$ROOT/tests/WorkspaceLifecycleChecks.swift" "$ROOT/tests/WorkspacePreviewAspectChecks.swift" "$ROOT/tests/WorkspaceLayoutMemoryChecks.swift" "$ROOT/tests/Demo/WorkspaceDemo.swift")
fi
swiftc -target "$TARGET" "${SWIFT_FLAGS[@]}" -parse-as-library -import-objc-header "$ROOT/macos/Workspace/VirtualDisplay.h" \
    "${SOURCES[@]}" "$BUILD/Branding.swift" "$BUILD/VirtualDisplay.o" -o "$APP/Contents/MacOS/Loupe"
python3 - "$CONFIG" "$APP" "$BUNDLE_NAME" "$MODE" <<'PY'
import json,sys,plistlib
from pathlib import Path
b=json.load(open(sys.argv[1]));p=Path(sys.argv[2])/'Contents/Info.plist'
v={'CFBundleExecutable':b['executableName'],'CFBundleIdentifier':b['bundleIdentifier'],'CFBundleName':sys.argv[3],
'CFBundleDisplayName':sys.argv[3],'CFBundleIconFile':'AppIcon.icns','CFBundleVersion':b['build'],
'CFBundleShortVersionString':b['version'],'CFBundlePackageType':'APPL','LSUIElement':False,
'LSMinimumSystemVersion':'14.0','NSHighResolutionCapable':True}
if sys.argv[4] == 'release':
    v['ZhangzhuoReleaseChannel'] = 'beta'
    v['ZhangzhuoReleaseTag'] = b['releaseTag']
p.write_bytes(plistlib.dumps(v))
PY
if [[ "$MODE" == development ]]; then
    HELPER="$APP/Contents/Helpers/Loupe Demo.app"
    mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources"
    cp "$APP/Contents/MacOS/Loupe" "$HELPER/Contents/MacOS/LoupeDemo"
    cp "$APP/Contents/Resources/AppIcon.icns" "$HELPER/Contents/Resources/AppIcon.icns"
    python3 - "$HELPER" <<'PY'
import plistlib,sys
from pathlib import Path
(Path(sys.argv[1])/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleExecutable':'LoupeDemo','CFBundleIdentifier':'com.kozono.loupe.demo','CFBundleName':'Workspace Demo','CFBundlePackageType':'APPL','LSUIElement':True,'NSHighResolutionCapable':True,'CFBundleIconFile':'AppIcon.icns'}))
PY
    codesign --force --sign "$SIGNING_IDENTITY" --identifier com.kozono.loupe.demo "$HELPER"
    FIXTURE="$BUILD/Workspace Fixture.app"
    mkdir -p "$FIXTURE/Contents/MacOS"
    swiftc -target "$TARGET" -O "$ROOT/tests/Fixtures/window-controls-fixture.swift" -o "$FIXTURE/Contents/MacOS/WorkspaceFixture"
    python3 - "$FIXTURE" <<'PY'
import plistlib,sys
from pathlib import Path
(Path(sys.argv[1])/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleExecutable':'WorkspaceFixture','CFBundleIdentifier':'com.kozono.loupe.fixture','CFBundleName':'Workspace Fixture','CFBundlePackageType':'APPL','LSUIElement':False,'NSHighResolutionCapable':True}))
PY
    codesign --force --sign "$SIGNING_IDENTITY" --identifier com.kozono.loupe.fixture "$FIXTURE"
    codesign --verify --deep --strict "$FIXTURE"
fi
codesign --force --sign "$SIGNING_IDENTITY" --identifier com.kozono.loupe.host "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $MODE: $APP"
