#!/bin/sh
# Launch foot with the demo yazi config. record.sh runs this under `script`,
# because foot needs a terminal it can write to.
DEMO_DIR=$(cd "$(dirname "$0")" && pwd)
YAZI_CONFIG_HOME="$DEMO_DIR/config"
export YAZI_CONFIG_HOME
# Point the demo config at this repo's plugins. The links are made here, not
# committed: `ya pkg` refuses to install a repo containing directory symlinks.
mkdir -p "$YAZI_CONFIG_HOME/plugins"
ln -sfn ../../../audition.yazi "$YAZI_CONFIG_HOME/plugins/audition.yazi"
ln -sfn ../../../waveform.yazi "$YAZI_CONFIG_HOME/plugins/waveform.yazi"
# alpha=1.0: opaque background so the desktop can't show through the recording
exec foot -T yazi-audition-demo -o colors.alpha=1.0 yazi "$DEMO_DIR/samples"
