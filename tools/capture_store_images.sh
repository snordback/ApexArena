#!/bin/bash
# Renders the itch.io store images into itch/ using headless Chrome and tools/capture.html.
#
#   bash tools/capture_store_images.sh
#
# Needs Google Chrome. Starts a local web server on port 8765 for the duration.
# Uses a throwaway Chrome profile, so your normal Chrome data is never touched.
set -e
cd "$(dirname "$0")/.."
OUT=itch
mkdir -p "$OUT"
CHROME="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
PROFILE="$(mktemp -d)"
PORT=8765

python3 -m http.server $PORT --bind 127.0.0.1 >/dev/null 2>&1 &
SERVER=$!
trap 'kill $SERVER 2>/dev/null; rm -rf "$PROFILE"' EXIT
sleep 1

shot() {  # scene width height scale output
    "$CHROME" --headless=new --user-data-dir="$PROFILE" --no-first-run --disable-gpu --hide-scrollbars \
        --mute-audio --force-device-scale-factor="$4" --window-size="$2,$3" --virtual-time-budget=20000 \
        --screenshot="$OUT/$5" "http://127.0.0.1:$PORT/tools/capture.html?scene=$1" >/dev/null 2>&1
    echo "  $OUT/$5"
}

echo "Screenshots (1920 x 1080):"
shot rival  1920 1080 1 screenshot-1-rival-ghost.png
shot split  1920 1080 1 screenshot-2-sector-split.png
shot record 1920 1080 1 screenshot-3-new-record.png
shot menu   1920 1080 1 screenshot-4-track-select.png

echo "Cover (630 x 500, plus a sharp 1260 x 1000 version):"
shot cover 630 500 2 cover-1260x1000.png
sips -z 500 630 "$OUT/cover-1260x1000.png" --out "$OUT/cover-630x500.png" >/dev/null
echo "  $OUT/cover-630x500.png"
