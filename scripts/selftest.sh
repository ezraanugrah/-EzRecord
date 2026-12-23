#!/bin/bash
# Records a few seconds in each mode with the built app and checks the videos with ffmpeg.
# The terminal (or app) that runs this needs Screen & System Audio Recording permission.
set -uo pipefail
cd "$(dirname "$0")/.."

BIN="EZ Capture.app/Contents/MacOS/EZCapture"
OUT="$(pwd)/selftest-output"
[ -x "$BIN" ] || { echo "Build first: ./build.sh"; exit 1; }
command -v ffmpeg >/dev/null || { echo "ffmpeg is needed for the checks"; exit 1; }
rm -rf "$OUT"
mkdir -p "$OUT"
failures=0

# record <name> <seconds> [--target full|area|window] [--area x,y,w,h]
record() {
  local name=$1; shift
  "$BIN" --selftest "$@" --out "$OUT/$name" --result "$OUT/$name.json" >/dev/null 2>"$OUT/$name.log" &
  local pid=$!
  # Never wait forever: stop the app if it has not finished after 60 seconds.
  ( sleep 60; kill "$pid" 2>/dev/null ) &
  local watchdog=$!
  wait "$pid"
  kill "$watchdog" 2>/dev/null
  wait "$watchdog" 2>/dev/null
  if ! grep -q '"ok" : true' "$OUT/$name.json" 2>/dev/null; then
    echo "FAIL $name: $(cat "$OUT/$name.json" 2>/dev/null || echo 'no result')"
    failures=$((failures + 1))
    return 1
  fi
  local file
  file=$(plutil -extract file raw -o - "$OUT/$name.json")
  echo "== $name: $(basename "$file")"
  ffmpeg -hide_banner -i "$file" 2>&1 | grep -E "Duration|Stream" | sed 's/^ */   /'
  local frames
  frames=$(ffmpeg -hide_banner -i "$file" -map 0:v:0 -f null - 2>&1 | grep -o 'frame= *[0-9]*' | tail -1 | tr -dc '0-9')
  echo "   video frames: ${frames:-0}"
  [ "${frames:-0}" -gt 0 ] || { echo "   FAIL: no video frames"; failures=$((failures + 1)); }
  local black
  black=$(ffmpeg -hide_banner -i "$file" -vf blackdetect=d=0.1:pix_th=0.02 -an -f null - 2>&1 | grep -o 'black_duration:[0-9.]*' | head -1)
  echo "   fully black stretch: ${black:-none}"
  LAST_FILE=$file
}

audio_level() {
  ffmpeg -hide_banner -i "$1" -map 0:a:0 -af volumedetect -f null - 2>&1 | grep -E "max_volume|mean_volume" | sed 's/.*\] /   /'
}

record full 3 --target full
record full-4k 3 --target full --resolution uhd2160
record area 3 --target area --area 120,140,800,450
record area-4k 3 --target area --area 120,140,800,450 --resolution uhd2160
record area-1080p 3 --target area --area 120,140,400,300 --resolution fhd1080
record half-4k 3 --target area --area 0,25,720,860 --resolution uhd2160
record window 3 --target window

# System audio: play a short sound while recording.
( sleep 1; for i in 1 2 3; do afplay -v 0.25 /System/Library/Sounds/Glass.aiff; done ) &
if record sound 4 --target area --area 0,0,400,300; then
  audio_level "$LAST_FILE"
  info=$(ffmpeg -hide_banner -i "$LAST_FILE" 2>&1 || true)
  if ! grep -q "Audio:" <<<"$info"; then
    echo "   FAIL: no audio track"; failures=$((failures + 1))
  fi
fi
wait

echo
if [ $failures -eq 0 ]; then echo "All checks passed."; else echo "$failures check(s) failed."; fi
exit $failures
