#!/usr/bin/env bash
# TUI probe: run the real `claude` terminal UI in a private tmux server with the probe hooks and
# record the screen once a second. usage: tui_probe.sh <name> <hook-sleep> <ask|bash> [extra claude flags]
set -uo pipefail
D="$(cd "$(dirname "$0")" && pwd)"
NAME="$1"; SLEEP="$2"; KIND="$3"; shift 3
PROJ="$D/proj-tui"; mkdir -p "$PROJ" "$D/out"
LOGF="$D/tui-$NAME.log"; : > "$LOGF"; : > "$D/hook.log"
MARKER="$D/out/marker-tui-$NAME"; rm -f "$MARKER"
printf '{"PermissionRequest": {"answer": true, "sleep": %s, "label": "Blue", "behavior": "allow"}}' "$SLEEP" > "$D/mode.json"
python3 -c '
import json, sys
d = sys.argv[1]; cmd = "python3 " + d + "/hook.py"
h = {"PermissionRequest": [{"matcher": "*", "hooks": [{"type": "command", "command": cmd, "timeout": 3000}]}],
     "PreToolUse": [{"matcher": "AskUserQuestion", "hooks": [{"type": "command", "command": cmd}]}]}
for e in ("PostToolUse", "PostToolUseFailure", "PermissionDenied", "Notification", "Stop"):
    h[e] = [{"hooks": [{"type": "command", "command": cmd}]}]
json.dump({"hooks": h}, open(d + "/settings-tui.json", "w"))' "$D"
if [ "$KIND" = ask ]; then
  PROMPT="Use the AskUserQuestion tool once to ask me exactly this question: Which color? Use the header Color and two options labelled Red and Blue. Then reply with only: CHOSEN=<the label I picked>."
else
  PROMPT="Run exactly this one bash command and nothing else: touch $MARKER  Then reply with the single word DONE, or DENIED if you were not allowed."
fi
SCRUB=$(env | grep -o '^CLAUDE[A-Z_]*=' | sed 's/=$//; s/^/-u /')
T="tmux -L cardsprobe -f /dev/null"
$T kill-server 2>/dev/null
T0=$(date +%s.%N)
# shellcheck disable=SC2086
env $SCRUB $T new-session -d -s p -x 110 -y 40 -c "$PROJ" \
  "claude --settings $D/settings-tui.json --setting-sources project --model haiku $* '$PROMPT'; sleep 2"
for i in $(seq 1 "${TUI_SECS:-45}"); do
  sleep 1
  SCREEN=$($T capture-pane -p -t p 2>/dev/null) || { echo "[$i] pane gone" >> "$LOGF"; break; }
  { printf '\n######## t=%.1fs\n' "$(echo "$(date +%s.%N) - $T0" | bc)"; echo "$SCREEN" | grep -v '^[[:space:]]*$' | tail -n 22; } >> "$LOGF"
  if echo "$SCREEN" | grep -q "trust this folder"; then $T send-keys -t p Enter; echo "(sent Enter to trust dialog)" >> "$LOGF"; fi
  if echo "$SCREEN" | grep -q "Yes, I accept"; then $T send-keys -t p Down Enter; echo "(accepted bypass warning)" >> "$LOGF"; fi
  if echo "$SCREEN" | grep -qE '^. CHOSEN=(Red|Blue)|^.{0,4}(DONE|DENIED)'; then
    if [ "${seen_end:-0}" -ge 2 ]; then break; fi; seen_end=$(( ${seen_end:-0} + 1 ))
  fi
done
$T kill-server 2>/dev/null
echo "--- marker exists: $([ -e "$MARKER" ] && echo yes || echo no)"
echo "--- hook log (seconds since launch)"
python3 -c '
import json, sys
t0 = float(sys.argv[2])
for line in open(sys.argv[1]):
    e = json.loads(line)
    extra = ""
    if e["what"] == "start":
        i = e["input"]
        extra = " keys=" + ",".join(sorted(i.keys()))
        if e.get("event") in ("Notification",): extra += " " + json.dumps({k: i.get(k) for k in ("notification_type", "message")})
        if e.get("event") in ("PostToolUse", "PostToolUseFailure"): extra += " " + json.dumps({k: i.get(k) for k in ("tool_response", "error")})[:300]
    if e["what"] == "end": extra = " output=" + json.dumps(e["output"])[:200]
    print("[%7.2fs] hook pid=%s %s %s %s%s" % (e["t"] - t0, e["pid"], e["what"], e.get("event", ""), e.get("tool", ""), extra))' "$D/hook.log" "$T0"
