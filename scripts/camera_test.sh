#!/bin/bash
# Camera checks with a green test bubble (no real camera, so no camera permission is needed):
#  1. Full Screen: the bubble is in the video where it is on screen.
#  2. Selected Area: a bubble outside the area is moved inside it and recorded.
#  3. Window: the bubble is placed on the window, and both keep being recorded while the window moves.
set -uo pipefail
cd "$(dirname "$0")/.."
BIN="EZ Capture.app/Contents/MacOS/EZCapture"
OUT="$(pwd)/selftest-output/camera"
rm -rf "$OUT"; mkdir -p "$OUT"
failures=0

# colour <file> <fx> <fy> <frame>: average rgb hex of an 8x8 patch at a fraction of the picture.
colour() {
  local size w h x y
  size=$(dims "$1")
  w=${size%x*}; h=${size#*x}
  x=$(python3 -c "print(max(0,min($w-8,int($2*$w)-4)))"); y=$(python3 -c "print(max(0,min($h-8,int($3*$h)-4)))")
  ffmpeg -hide_banner -loglevel error -i "$1" -vf "select=eq(n\\,$4),crop=8:8:$x:$y,scale=1:1" -frames:v 1 -f rawvideo -pix_fmt rgb24 "$OUT/px.rgb" -y
  xxd -p "$OUT/px.rgb"
}
dims() { ffmpeg -hide_banner -i "$1" 2>&1 | grep -m1 "Video:" | grep -oE "[0-9]{2,5}x[0-9]{2,5}" | head -1; }
frames() { ffmpeg -hide_banner -i "$1" -map 0:v:0 -f null - 2>&1 | grep -o 'frame= *[0-9]*' | tail -1 | tr -dc '0-9'; }
is_green() { local r=$((16#${1:0:2})) g=$((16#${1:2:2})) b=$((16#${1:4:2})); [ $g -gt 200 ] && [ $r -lt 190 ] && [ $b -lt 140 ]; }
is_magenta() { local r=$((16#${1:0:2})) g=$((16#${1:2:2})) b=$((16#${1:4:2})); [ $r -gt 200 ] && [ $g -lt 80 ] && [ $b -gt 200 ]; }

check_bubble() { # name json
  local file fx fy n rgb
  file=$(plutil -extract file raw -o - "$2" 2>/dev/null)
  if [ -z "$file" ]; then echo "FAIL $1: $(cat "$2" 2>/dev/null)"; failures=$((failures+1)); return 1; fi
  fx=$(plutil -extract cameraCenter.0 raw -o - "$2"); fy=$(plutil -extract cameraCenter.1 raw -o - "$2")
  n=$(frames "$file")
  rgb=$(colour "$file" "$fx" "$fy" $((n-3)))
  echo "$1: $(dims "$file"), $n frames, bubble at ($fx, $fy) colour $rgb"
  if is_green "$rgb"; then echo "PASS $1 camera in video"; else echo "FAIL $1 camera in video"; failures=$((failures+1)); fi
  echo "$file" > "$OUT/$1.path"
}

"$BIN" --selftest 2 --target full --camera --out "$OUT/full" --result "$OUT/full.json" >/dev/null 2>"$OUT/full.log"
check_bubble full "$OUT/full.json"

"$BIN" --selftest 2 --target area --area 120,140,800,450 --camera --out "$OUT/area" --result "$OUT/area.json" >/dev/null 2>"$OUT/area.log"
check_bubble area "$OUT/area.json"

# A magenta window that moves 160 pt right and 90 pt down about 2 s into the recording.
cat > "$OUT/mover.swift" <<'SWIFT'
import AppKit
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let screen = NSScreen.main!
let frame = NSRect(x: screen.frame.minX + 150, y: screen.frame.maxY - 120 - 420, width: 640, height: 420)
let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
w.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
w.orderFrontRegardless()
DispatchQueue.main.asyncAfter(deadline: .now() + 6) { w.setFrameOrigin(NSPoint(x: frame.minX + 160, y: frame.minY - 90)) }
DispatchQueue.main.asyncAfter(deadline: .now() + 15) { exit(0) }
app.run()
SWIFT
swiftc -O "$OUT/mover.swift" -o "$OUT/mover" 2>/dev/null
"$OUT/mover" & MOVER=$!
sleep 2
"$BIN" --selftest 5 --target window --window-pid $MOVER --camera --out "$OUT/window" --result "$OUT/window.json" >/dev/null 2>"$OUT/window.log"
kill $MOVER 2>/dev/null
if check_bubble window "$OUT/window.json"; then
  file=$(cat "$OUT/window.path"); n=$(frames "$file")
  wf=$(plutil -extract windowFrame.0 raw -o - "$OUT/window.json"),$(plutil -extract windowFrame.1 raw -o - "$OUT/window.json")
  # Every frame near the window's top-left corner must show the window (a few frames may lag while it moves).
  ffmpeg -hide_banner -loglevel error -i "$file" -vf "crop=8:8:iw*0.15:ih*0.15,scale=1:1" -f rawvideo -pix_fmt rgb24 "$OUT/corner.rgb" -y
  miss=$(xxd -p -c 3 "$OUT/corner.rgb" | while read -r c; do is_magenta "$c" || echo x; done | wc -l | tr -d ' ')
  echo "window ended at $wf (moved from 150,120); frames without the window at its corner: $miss of $n"
  if [ "$wf" = "310,210" ] && [ "$miss" -le 15 ]; then echo "PASS window followed"; else echo "FAIL window followed"; failures=$((failures+1)); fi
fi

defaults delete com.ezcapture.mac cameraBubbleOrigin 2>/dev/null
exit $failures
