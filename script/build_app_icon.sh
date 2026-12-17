#!/usr/bin/env bash
# Package the approved 1024 px Blender render. gen.py and restyle.py are for the original icon only.
# Usage: script/build_app_icon.sh [output.icns]
# The default build also updates the README icon. ICON_WORK_DIR keeps the intermediate iconset.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ICON_DIR="$ROOT_DIR/script/icon"
OUTPUT="${1:-$ROOT_DIR/Sources/LightboxNative/Resources/AppIcon.icns}"

if [[ -n "${ICON_WORK_DIR:-}" ]]; then
    WORK="$ICON_WORK_DIR"
    mkdir -p "$WORK"
else
    WORK="$(mktemp -d)"
    trap 'rm -rf "$WORK"' EXIT
fi

if python3 -c 'from PIL.Image import Resampling' 2>/dev/null; then
    runner=(python3)
elif command -v uv >/dev/null; then
    runner=(uv run)
else
    echo 'Icon generation requires Python 3 with Pillow or uv.' >&2
    exit 1
fi

"${runner[@]}" "$ICON_DIR/iconset.py" "$ICON_DIR/master.png" "$WORK/AppIcon.iconset"
iconutil -c icns "$WORK/AppIcon.iconset" -o "$OUTPUT"
if [[ $# -eq 0 ]]; then
    cp "$WORK/AppIcon.iconset/icon_256x256.png" "$ROOT_DIR/.github/media/icon.png"
fi
printf 'Wrote %s\n' "$OUTPUT"
