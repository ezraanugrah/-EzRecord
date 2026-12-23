#!/bin/bash
# Two extra checks:
#  1. Selected Area records the right spot: a magenta test window is shown at a known place,
#     that exact area is recorded, and the video must be magenta.
#  2. Two audio tracks (like system audio + microphone) are mixed into one track.
set -uo pipefail
cd "$(dirname "$0")/.."
BIN="EZ Capture.app/Contents/MacOS/EZCapture"
OUT="$(pwd)/selftest-output/extra"
rm -rf "$OUT"; mkdir -p "$OUT"
failures=0

# 1. Area position.
cat > "$OUT/patch.swift" <<'SWIFT'
import AppKit
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let screen = NSScreen.main!
// 400x300 points, 200 from the left and 160 from the top of the main screen.
let frame = NSRect(x: screen.frame.minX + 200, y: screen.frame.maxY - 160 - 300, width: 400, height: 300)
let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
w.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
w.level = .floating
w.orderFrontRegardless()
DispatchQueue.main.asyncAfter(deadline: .now() + 12) { exit(0) }
app.run()
SWIFT
swiftc -O "$OUT/patch.swift" -o "$OUT/patch" 2>/dev/null
"$OUT/patch" & PATCH=$!
sleep 2
# Inner part of the patch (20 pt margin), in top-left display points.
"$BIN" --selftest 2 --target area --area 220,180,360,260 --out "$OUT/area" --result "$OUT/area.json" >/dev/null 2>&1
kill $PATCH 2>/dev/null
file=$(plutil -extract file raw -o - "$OUT/area.json" 2>/dev/null)
if [ -n "$file" ]; then
  ffmpeg -hide_banner -loglevel error -i "$file" -vf "select=eq(n\\,3),scale=1:1" -frames:v 1 -f rawvideo -pix_fmt rgb24 "$OUT/pixel.rgb" -y
  rgb=$(xxd -p "$OUT/pixel.rgb")
  echo "area video average colour (rgb hex): $rgb  (magenta = ff00ff)"
  r=$((16#${rgb:0:2})); g=$((16#${rgb:2:2})); b=$((16#${rgb:4:2}))
  if [ $r -gt 200 ] && [ $g -lt 60 ] && [ $b -gt 200 ]; then echo "PASS area position"; else echo "FAIL area position"; failures=$((failures+1)); fi
else
  echo "FAIL area recording: $(cat "$OUT/area.json" 2>/dev/null)"; failures=$((failures+1))
fi

# 2. Audio mixing.
ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc=size=640x360:rate=30:duration=3 \
  -f lavfi -i sine=frequency=440:duration=3 -f lavfi -i sine=frequency=1000:duration=3 \
  -map 0:v -map 1:a -map 2:a -c:v h264_videotoolbox -b:v 2M -c:a aac "$OUT/two-tracks.mp4" -y
before=$(ffmpeg -hide_banner -i "$OUT/two-tracks.mp4" 2>&1 | grep -c "Audio:")
"$BIN" --merge-audio "$OUT/two-tracks.mp4" >/dev/null 2>&1
after=$(ffmpeg -hide_banner -i "$OUT/two-tracks.mp4" 2>&1 | grep -c "Audio:")
vcodec=$(ffmpeg -hide_banner -i "$OUT/two-tracks.mp4" 2>&1 | grep -o "Video: h264" | head -1)
dur=$(ffmpeg -hide_banner -i "$OUT/two-tracks.mp4" 2>&1 | grep -o "Duration: [0-9:.]*")
frames=$(ffmpeg -hide_banner -i "$OUT/two-tracks.mp4" -map 0:v:0 -f null - 2>&1 | grep -o 'frame= *[0-9]*' | tail -1 | tr -dc '0-9')
# Both tones must be present: measure the level around 440 Hz and around 1000 Hz.
low=$(ffmpeg -hide_banner -i "$OUT/two-tracks.mp4" -map 0:a:0 -af "bandpass=f=440:w=60,volumedetect" -f null - 2>&1 | grep -o "mean_volume: [-0-9.]*")
high=$(ffmpeg -hide_banner -i "$OUT/two-tracks.mp4" -map 0:a:0 -af "bandpass=f=1000:w=100,volumedetect" -f null - 2>&1 | grep -o "mean_volume: [-0-9.]*")
echo "audio tracks: $before -> $after; $vcodec; $dur; video frames $frames; 440 Hz $low; 1000 Hz $high"
if [ "$before" = 2 ] && [ "$after" = 1 ] && [ "${frames:-0}" -ge 85 ]; then echo "PASS audio mixing"; else echo "FAIL audio mixing"; failures=$((failures+1)); fi

# 3. Loudness: a quiet sound next to a loud one stays in the video at its own level (both ways round),
#    and two very loud sounds at once are turned down, not cut off (no crackle).
mk() { # name musicAmplitude micAmplitude
  ffmpeg -hide_banner -loglevel error -f lavfi -i testsrc=size=320x240:rate=30:duration=3 \
    -f lavfi -i "aevalsrc=${2}*sin(2*PI*440*t):s=48000:d=3" -f lavfi -i "aevalsrc=${3}*sin(2*PI*1000*t):s=48000:d=3" \
    -map 0:v -map 1:a -map 2:a -c:v libx264 -preset ultrafast -c:a aac -b:a 192k -ar 48000 "$OUT/$1.mp4" -y
}
band() { ffmpeg -hide_banner -i "$1" -map 0:a:$2 -af "bandpass=f=$3:w=60,volumedetect" -f null - 2>&1 | grep -oE "max_volume: [-0-9.]+" | grep -oE "[-0-9.]+$"; }
clipped() { ffmpeg -hide_banner -loglevel error -i "$1" -map 0:a:0 -f s16le -ac 1 - | python3 -c "
import sys,array; a=array.array('h'); a.frombytes(sys.stdin.buffer.read()); print(sum(1 for x in a if abs(x)>=32700))"; }
for c in "quietmusic 0.05 0.9" "quietmic 0.9 0.05" "bothloud 0.9 0.9"; do
  set -- $c
  mk $1 $2 $3
  bm=$(band "$OUT/$1.mp4" 0 440); bv=$(band "$OUT/$1.mp4" 1 1000)
  "$BIN" --merge-audio "$OUT/$1.mp4" >/dev/null 2>&1
  am=$(band "$OUT/$1.mp4" 0 440); av=$(band "$OUT/$1.mp4" 0 1000); cl=$(clipped "$OUT/$1.mp4")
  echo "$1: Mac sound $bm -> $am dB, microphone $bv -> $av dB, clipped samples $cl"
  ok=$(python3 -c "
bm,bv,am,av,cl=$bm,$bv,$am,$av,$cl
if '$1'=='bothloud': print(cl==0 and abs(am-av)<1 and am>-9)
else: print(cl==0 and abs(am-bm)<2 and abs(av-bv)<2)")
  if [ "$ok" = True ]; then echo "PASS loudness $1"; else echo "FAIL loudness $1"; failures=$((failures+1)); fi
done

exit $failures
