#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NAME="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["displayName"])' "$ROOT/assets/branding.json")"
SOURCE="$ROOT/build/production/$NAME.app"
DESTINATION="$HOME/Applications/$NAME.app"
LEGACY="$HOME/Applications/Loupe.app"
REGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
[[ -d "$SOURCE" ]] || { echo 'Run scripts/build-app.sh first.' >&2; exit 1; }
if pgrep -x Loupe >/dev/null; then echo "Quit the workspace app before installing." >&2; exit 1; fi
codesign --verify --deep --strict "$SOURCE"
mkdir -p "$(dirname "$DESTINATION")"
# Bundle identity and executable stay stable; only the visible product name changes.
if [[ -d "$LEGACY" && "$LEGACY" != "$DESTINATION" ]]; then
    ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$LEGACY/Contents/Info.plist")"
    [[ "$ID" == com.kozono.loupe.host ]] || { echo 'Legacy path belongs to another app.' >&2; exit 1; }
    BACKUP="$HOME/Library/Caches/Loupe/InstallBackups/branding-migration-build20/Loupe.app"
    [[ ! -e "$BACKUP" ]] || { echo "Backup already exists: $BACKUP" >&2; exit 1; }
    mkdir -p "$(dirname "$BACKUP")"
    "$REGISTER" -u "$LEGACY"
    mv "$LEGACY" "$BACKUP"
fi
if [[ -d "$DESTINATION" ]]; then
    ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$DESTINATION/Contents/Info.plist")"
    [[ "$ID" == com.kozono.loupe.host ]] || { echo 'Destination belongs to another app.' >&2; exit 1; }
fi
ditto "$SOURCE" "$DESTINATION"
codesign --verify --deep --strict "$DESTINATION"
touch "$DESTINATION"
"$REGISTER" -f "$DESTINATION"
echo "Installed $DESTINATION"
