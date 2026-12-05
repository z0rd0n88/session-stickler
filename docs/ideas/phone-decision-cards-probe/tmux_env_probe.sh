#!/usr/bin/env bash
# Does $TMUX (and an env var set on the tmux window) reach a hook's environment?
# Starts the real `claude` TUI in a private tmux server named run-job-envprobe with a SessionStart
# hook that writes its own TMUX and SWITCH_ID values. No prompt is sent, so no model turn runs.
set -uo pipefail
D="$(cd "$(dirname "$0")" && pwd)"
PROJ="$D/proj-tui"; mkdir -p "$PROJ" "$D/out"
OUT="$D/out/tmux-env.txt"; rm -f "$OUT"
python3 -c '
import json, sys
d, out = sys.argv[1], sys.argv[2]
cmd = "sh -c \"printf %s\\\\n TMUX=$TMUX SWITCH_ID=$SWITCH_ID > " + out + "\""
json.dump({"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": cmd}]}]}},
          open(d + "/settings-env.json", "w"))' "$D" "$OUT"
SCRUB=$(env | grep -o '^CLAUDE[A-Z_]*=' | sed 's/=$//; s/^/-u /')
T="tmux -L run-job-envprobe -f /dev/null"
$T kill-server 2>/dev/null
# shellcheck disable=SC2086
env $SCRUB $T new-session -d -s p -x 110 -y 40 -c "$PROJ" -e SWITCH_ID=switch.probe1 \
  "claude --settings $D/settings-env.json --setting-sources project --model haiku; sleep 2"
for i in $(seq 1 25); do
  sleep 1
  SCREEN=$($T capture-pane -p -t p 2>/dev/null) || break
  if echo "$SCREEN" | grep -q "trust this folder"; then $T send-keys -t p Enter; fi
  [ -s "$OUT" ] && break
done
$T kill-server 2>/dev/null
if [ -s "$OUT" ]; then cat "$OUT"; else echo "no SessionStart hook output after ${i}s"; fi
