#!/bin/sh
# Launch foot with the demo yazi config. Dispatched via `hyprctl dispatch exec`
# so it gets a session TTY (foot refuses to start without one).
DEMO_DIR=$(cd "$(dirname "$0")" && pwd)
YAZI_CONFIG_HOME="$DEMO_DIR/config"
export YAZI_CONFIG_HOME
# alpha=1.0: opaque background so the desktop can't show through the recording
exec foot -T yazi-audition-demo -o colors.alpha=1.0 yazi "$DEMO_DIR/samples"