#!/usr/bin/env bash
# Record a demo GIF of yazi-audition (waveform preview visible) using a real
# terminal: foot (sixel images) + gpu-screen-recorder (monitor capture) +
# wtype (keystrokes) + ffmpeg (crop/scale/palette).
#
# Usage: demo/record.sh [output.gif]
#
# NOTE: wtype types into the FOCUSED window. The script focuses nothing itself;
# the foot window grabs focus when it opens. Keep hands off the keyboard and
# mouse (focus changes, key presses) until the recording finishes.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:-$HERE/demo-foot.gif}"
REC="$(mktemp -u /tmp/yazi-audition-rec.XXXXXX.mp4)"
FPS=20
SCALE_W=1280
TITLE=yazi-audition-demo

need() { command -v "$1" >/dev/null 2>&1 || { echo "record.sh: missing required command: $1" >&2; exit 1; }; }
for c in foot gpu-screen-recorder wtype ffmpeg hyprctl jq ps script; do need "$c"; done

# foot refuses to start without a session TTY, so launch it under `script`.
launch() {
	script -qfc "$HERE/run-foot.sh" /dev/null >/dev/null 2>&1 &
	LAUNCH_PID=$!
}

foot_pid() { ps -o pid=,args= -C foot | grep -F "$TITLE" | awk '{print $1}' | head -1; }

cleanup() {
	[ -n "${FPID:-}" ] && kill "$FPID" 2>/dev/null || true
	[ -n "${LAUNCH_PID:-}" ] && kill "$LAUNCH_PID" 2>/dev/null || true
	[ -n "${GSR_PID:-}" ] && kill "$GSR_PID" 2>/dev/null || true
	rm -f "${REC:-}"
}
trap cleanup EXIT

# ---------------------------------------------------------------- countdown --
cat <<EOF

  Recording starts in 5 seconds.

  * wtype sends keystrokes to the FOCUSED window: hands off the keyboard.
  * Do not move or click anything until the script says it is done.

EOF
for i in 5 4 3 2 1; do echo "  $i..."; sleep 1; done

# ------------------------------------------------------------------- launch --
launch
FPID=""
for _ in $(seq 1 20); do
	FPID="$(foot_pid)"
	[ -n "$FPID" ] && break
	sleep 0.5
done
[ -n "$FPID" ] || { echo "record.sh: foot window never appeared" >&2; exit 1; }

# let yazi draw its first preview (waveform image) before recording starts
sleep 2

GEO="$(hyprctl clients -j | jq -r --argjson pid "$FPID" '.[] | select(.pid==$pid) | "\(.at[0]),\(.at[1]) \(.size[0])x\(.size[1])"')"
[ -n "$GEO" ] || { echo "record.sh: could not find window geometry for pid $FPID" >&2; exit 1; }
echo "recording window: $GEO"

# ----------------------------------------------------------------- record --
# desktop notifications would be captured on screen; clear any leftovers
# (matches on the start of the summary)
omarchy-notification-dismiss 'yazi-audition demo recording'

MON="$(gpu-screen-recorder --list-monitors | head -1 | cut -d'|' -f1)"
gpu-screen-recorder -w "$MON" -f "$FPS" -k h264 -o "$REC" -cursor no >/dev/null 2>&1 &
GSR_PID=$!
sleep 1   # let the encoder warm up

# ------------------------------------------------------------ keystrokes --
# C-p play/pause, 'N jump to N0%, M play-as-you-move, C-x stop
# wtype types into whatever has focus, so refuse to type unless that is the demo
# window: otherwise the keys land in the user's own windows.
focused() { [ "$(hyprctl activewindow -j | jq -r .pid)" = "$FPID" ]; }
key() {
	sleep "$1"; shift
	focused || { echo "record.sh: demo window lost focus; not typing (recording aborted)" >&2; exit 1; }
	wtype "$@"
}
focused || { echo "record.sh: demo window isn't focused; not typing. Click it and re-run." >&2; exit 1; }
# Snappy on purpose: about one beat per step, so the GIF shows each change
# and none of the waiting. The convert step trims the encoder warm-up.
key 0.5 -M ctrl -k p -m ctrl                          # play demo-bass.mp3
key 1.6 "'5"                                          # jump to 50%
key 1.4 "'8"                                          # jump to 80%
key 1.4 M                                             # play-as-you-move on
key 1.2 -k Down                                       # auto-play hihat
key 1.2 -k Down                                       # auto-play pad
key 1.2 -k Down                                       # auto-play riff
sleep 1.6

kill "$GSR_PID" 2>/dev/null || true
wait "$GSR_PID" 2>/dev/null || true
focused && wtype -M ctrl -k x -m ctrl                # stop, after the capture ends

# ---------------------------------------------------------------- convert --
X="${GEO%%,*}"; Y="${GEO#*,}"; Y="${Y%% *}"
W="${GEO##* }"; W="${W%x*}"; H="${GEO##*x}"
# keep the top 700px (waveform, details, hints) plus the status bar at the
# bottom, and drop the empty middle; then scale
YB=$((Y + H - 40))
# -ss 1.0 drops the encoder warm-up second before the first keystroke
ffmpeg -y -loglevel error -ss 1.0 -i "$REC" \
	-vf "split=2[s0][s1];[s0]crop=$W:700:$X:$Y[top];[s1]crop=$W:40:$X:$YB[bot];[top][bot]vstack=inputs=2[stack];[stack]scale=$SCALE_W:-1:flags=lanczos[sc];[sc]split[a][b];[a]palettegen=max_colors=96:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle" \
	-loop 0 "$OUT"
rm -f "$REC"

echo "done: $OUT"