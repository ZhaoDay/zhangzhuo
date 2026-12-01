#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[[ $# == 0 ]] || { echo "Usage: $0" >&2; exit 2; }
TAG="$(python3 - "$ROOT/assets/branding.json" <<'PY'
import json,re,sys
b=json.load(open(sys.argv[1]));tag=b['releaseTag']
if not re.fullmatch(r'v'+re.escape(b['version'])+r'-beta\.[1-9]\d*', tag):
    raise SystemExit('releaseTag must match the app version: vVERSION-beta.NUMBER')
print(tag)
PY
)"
NAME="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["displayName"])' "$ROOT/assets/branding.json")"
SOURCE="$ROOT/build/release/$NAME.app"
OUTPUT="$ROOT/output/releases/$TAG"
FILENAME="Zhangzhuo-${TAG#v}-arm64.dmg"
DMG="$OUTPUT/$FILENAME"
SUMS="$OUTPUT/SHA256SUMS.txt"
[[ ! -e "$DMG" && ! -e "$SUMS" ]] || { echo "Release output already exists: $OUTPUT. Use a new beta tag or move the old files first." >&2; exit 1; }
mkdir -p "$ROOT/build" "$OUTPUT"
STAGING="$(mktemp -d "$ROOT/build/dmg.XXXXXX")"
TEMP_DMG="$STAGING/package.dmg"
cleanup() { rm -rf "$STAGING"; }
trap cleanup EXIT
# The public beta uses a portable ad hoc signature, independent of local certificates.
SIGNING_IDENTITY=- "$ROOT/scripts/build-app.sh" --release
python3 "$ROOT/scripts/verify-release.py" "$SOURCE"
mkdir "$STAGING/contents"
ditto "$SOURCE" "$STAGING/contents/$NAME.app"
ln -s /Applications "$STAGING/contents/Applications"
cp "$ROOT/docs/install-beta.txt" "$STAGING/contents/安装说明.txt"
hdiutil create -volname "$NAME ${TAG#v}" -fs HFS+ -format UDZO \
    -srcfolder "$STAGING/contents" "$TEMP_DMG"
hdiutil verify "$TEMP_DMG"
python3 - "$TEMP_DMG" "$DMG" "$SUMS" <<'PY'
import hashlib,sys
from pathlib import Path
source,destination,sums=map(Path,sys.argv[1:])
checksum=hashlib.sha256(source.read_bytes()).hexdigest()
# Exclusive creation preserves an earlier package even if two builds race.
with destination.open('xb') as target:
    target.write(source.read_bytes())
try:
    with sums.open('x') as target:
        target.write(checksum+'  '+destination.name+'\n')
except Exception:
    destination.unlink()
    raise
PY
echo "Created beta DMG: $DMG"
echo "Checksum: $SUMS"
