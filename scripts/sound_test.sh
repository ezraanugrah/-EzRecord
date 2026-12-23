#!/bin/bash
# Mac sound + microphone in one recording: a test tone plays once recording has started, the
# microphone is on (the Mac's own microphone unless --mic-device is given). Checks that both sounds
# were heard and ended up mixed into one audio track. Records ~4 s of the room; the video is deleted.
set -uo pipefail
cd "$(dirname "$0")/.."
BIN="EZ Capture.app/Contents/MacOS/EZCapture"
OUT="$(pwd)/selftest-output/sound"
rm -rf "$OUT"; mkdir -p "$OUT"
ffmpeg -hide_banner -loglevel error -f lavfi -i "sine=frequency=440:duration=3,volume=0.5" -ar 48000 -ac 2 "$OUT/tone.wav" -y
"$BIN" --selftest 4 --target area --area 100,120,640,360 --mic "$@" --out "$OUT/rec" --result "$OUT/rec.json" >/dev/null 2>"$OUT/rec.log" & APP=$!
for _ in $(seq 1 150); do grep -q "^\[EZCapture\] recording" "$OUT/rec.log" && break; sleep 0.1; done
afplay "$OUT/tone.wav"
wait $APP
file=$(plutil -extract file raw -o - "$OUT/rec.json" 2>/dev/null)
sound=$(plutil -convert json -o - "$OUT/rec.json" | python3 -c 'import json,sys; d=json.load(sys.stdin); s=d.get("sound",{}); print(d.get("microphoneDevice",""), s.get("heardSystem"), s.get("heardMicrophone"))')
read -r device heardSystem heardMic <<<"$sound"
tracks=$( [ -n "$file" ] && ffmpeg -hide_banner -i "$file" 2>&1 | grep -c "Audio:" )
micformat=$(grep -oE "mic audio format: [0-9.]+ Hz, [0-9] ch" "$OUT/rec.log")
echo "microphone: $device ($micformat); Mac sound heard: $heardSystem; microphone heard: $heardMic; audio tracks: $tracks"
rm -rf "$OUT/rec"
if [ "$heardSystem" = True ] && [ "$heardMic" = True ] && [ "$tracks" = 1 ]; then echo "PASS Mac sound + microphone"; exit 0; fi
echo "FAIL Mac sound + microphone"; exit 1
