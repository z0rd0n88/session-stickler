#!/usr/bin/env bash
# Drive the real Claude Code and check how these tools read its screen: session-relay's dialog and
# input box checks, session_panes.py's status-line parsing, session-switcher's trust-prompt answer,
# and the copy of that parsing in my-skills' run-job.
#
# Isolation: a private tmux server, a throwaway HOME, temp and project folders, a dummy API key, and a
# local stand-in for the model API. No Claude account is used and ~/.claude is not written to. Proxy
# variables point at a closed port, which stops requests from anything that honors them.
# A throwaway HOME is not a sandbox: in a Claude cloud container the child still opens the host's own
# token files under /home/claude/.claude/remote. Run it only where that is acceptable.
#
# Usage: tests/live.sh            run every check; exit 0 only if all pass and run-job's copy was
#                                 checked; 1 if a check failed; 3 if all passed but run-job was not found
#        tests/live.sh --stale    exit 0 if a run is due (new Claude Code version or changed code),
#                                 1 if current, 2 if run-job was not found
# Cleanup runs on exit, Ctrl-C and SIGTERM (so `timeout` is fine). A SIGKILL leaves the private tmux
# server and the stand-in running: find them by the work dir in their command lines.
# env:   LIVE_OUT=<dir>   where the evidence goes (default: a new dir under ${TMPDIR:-/tmp})
#        RUN_JOB=<path>   my-skills' skills/big-next-job/scripts/run-job (default: a sibling checkout)
# Needs: claude, tmux, python3.
# shellcheck disable=SC2015  # `ok` always succeeds, so `test && ok || bad` is a safe if/else here
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAMP="$ROOT/.claude/skills/verify-live-child/verified"

RUN_JOB="${RUN_JOB:-}"
for c in "$ROOT/../my-skills" "$ROOT/../z0rd0n88/my-skills"; do
  [ -n "$RUN_JOB" ] || [ ! -f "$c/skills/big-next-job/scripts/run-job" ] || RUN_JOB="$c/skills/big-next-job/scripts/run-job"
done

stamp() {   # the Claude Code version and a hash of the code that reads its screen
  local tmp; tmp=$(mktemp -d)
  env -i HOME="$tmp" PATH="$PATH" claude --version
  rm -rf "$tmp"
  (cd "$ROOT" && cat bin/session-relay bin/session-switcher lib/session_panes.py lib/session-common.sh tests/live.sh; cat "$RUN_JOB" 2>/dev/null) \
    | sha256sum | cut -c1-16
}

if [ "${1:-}" = --stale ]; then
  # The stamp hashes run-job too, so without it every answer would be "due".
  [ -n "$RUN_JOB" ] || { echo "unknown: my-skills' run-job was not found; set RUN_JOB=<path> (see the skill)" >&2; exit 2; }
  now=$(stamp)
  [ "$now" != "$(cat "$STAMP" 2>/dev/null)" ] || { echo "current: $(head -n1 "$STAMP"), code unchanged"; exit 1; }
  echo "due: last passed with '$(tr '\n' ' ' 2>/dev/null < "$STAMP")', now '$(tr '\n' ' ' <<<"$now")'"
  exit 0
fi

# ---- outer run: build the throwaway world, then start again with nothing inherited
if [ "${1:-}" != --inner ]; then
  for cmd in claude tmux python3; do command -v "$cmd" >/dev/null || { echo "missing: $cmd" >&2; exit 1; }; done
  W=$(mktemp -d "${TMPDIR:-/tmp}/live.XXXXXX")
  OUT="${LIVE_OUT:-$W/evidence}"
  mkdir -p "$W/home/.claude" "$W/proj" "$W/proj2" "$W/tmux" "$W/run" "$W/cctmp" "$OUT"
  exec env -i HOME="$W/home" PATH="$ROOT/bin:$PATH" TERM=xterm-256color LANG=C.UTF-8 \
    TMUX_TMPDIR="$W/tmux" XDG_RUNTIME_DIR="$W/run" CLAUDE_CODE_TMPDIR="$W/cctmp" W="$W" OUT="$OUT" RUN_JOB="$RUN_JOB" \
    bash "$ROOT/tests/live.sh" --inner
fi

LIB="$ROOT/lib"
pass=0; fail=0; NOTSEEN=""; NOTSHOWN=""
ok()  { echo "  ok   $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL $1${2:+   (screen: $OUT/$2.screen)}"; fail=$((fail + 1)); }

# ---- the stand-in model API. A prompt's DO-* word picks what the "model" does.
cat > "$W/api.py" <<'PY'
import itertools, json, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ids = itertools.count(1)
portfile, logfile, marker, KEY = sys.argv[1:5]


def plan(body):
    msgs, tools = body.get("messages", []), [t.get("name") for t in body.get("tools", [])]
    if not tools or not msgs:
        return "text", "ok", 0
    c = next((m for m in reversed(msgs) if m.get("role") == "user"), msgs[-1]).get("content")
    blocks = [{"type": "text", "text": c}] if isinstance(c, str) else c
    t = " ".join(b.get("text", "") for b in blocks if b.get("type") == "text")
    if "DO-PERMISSION" in t:
        return "tool", "Bash", {"command": "touch " + marker, "description": "Create the marker file"}
    if "DO-LATEPERM" in t:   # arrives after 8 s, so a draft can be typed into the box first
        return "tool", "Bash", {"command": "touch " + marker + "-late", "description": "Late marker"}
    if "DO-SLOW" in t:
        return "text", "slow reply", 20
    if "DO-SHELL" in t:
        return "tool", "Bash", {"command": "sleep 30", "description": "Sleep", "run_in_background": True}
    if "DO-SUBAGENT" in t:
        return "tool", "Agent" if "Agent" in tools else "Task", {
            "description": "Probe agent", "prompt": "SUB-SLOW wait",
            "subagent_type": "general-purpose", "run_in_background": True}
    if "SUB-SLOW" in t:
        return "text", "agent finished", 30
    if any(b.get("type") == "tool_result" for b in blocks):
        return "text", "done", 0
    return "text", "stand-in reply", 0


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send_json(self, obj):
        data = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.send_json({"data": [], "has_more": False})

    do_HEAD = do_GET

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
        # Which credential came in: the dummy key is logged as itself, anything else only as "other".
        def kind(v):
            return "none" if not v else ("dummy" if v in (KEY, "Bearer " + KEY) else "other")
        cred = "x-api-key=%s authorization=%s" % (kind(self.headers.get("x-api-key")),
                                                  kind(self.headers.get("authorization")))
        with open(logfile, "a") as f:
            f.write(json.dumps({"path": self.path, "cred": cred, "last": (body.get("messages") or [None])[-1]}) + "\n")
        if "count_tokens" in self.path:
            return self.send_json({"input_tokens": 10})
        kind, a, b = plan(body)
        usage = {"input_tokens": 10, "output_tokens": 5}
        if kind == "tool":
            block = {"type": "tool_use", "id": "toolu_%d" % next(ids), "name": a, "input": {}}
            wait = 8 if b.get("description") == "Late marker" else 0
            delta, stop = {"type": "input_json_delta", "partial_json": json.dumps(b)}, "tool_use"
        else:
            block = {"type": "text", "text": ""}
            delta, stop, wait = {"type": "text_delta", "text": a}, "end_turn", b
        msg = {"id": "msg_%d" % next(ids), "type": "message", "role": "assistant", "model": body.get("model"),
               "content": [], "stop_reason": None, "stop_sequence": None, "usage": usage}
        if not body.get("stream"):
            content = [dict(block, input=b)] if kind == "tool" else [{"type": "text", "text": a}]
            return self.send_json(dict(msg, content=content, stop_reason=stop))
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.end_headers()

        def ev(name, data):
            self.wfile.write(("event: %s\ndata: %s\n\n" % (name, json.dumps(dict(data, type=name)))).encode())
            self.wfile.flush()
        try:
            ev("message_start", {"message": msg})
            ev("content_block_start", {"index": 0, "content_block": block})
            for _ in range(wait):
                time.sleep(1)
                ev("ping", {})
            ev("content_block_delta", {"index": 0, "delta": delta})
            ev("content_block_stop", {"index": 0})
            ev("message_delta", {"delta": {"stop_reason": stop, "stop_sequence": None}, "usage": usage})
            ev("message_stop", {})
        except (BrokenPipeError, ConnectionResetError):
            pass


s = ThreadingHTTPServer(("127.0.0.1", 0), H)
open(portfile, "w").write(str(s.server_port))
s.serve_forever()
PY
MARKER="$W/proj/marker"
KEY=sk-ant-dummy-0000000000000000000000000000
python3 "$W/api.py" "$W/port" "$OUT/api.log" "$MARKER" "$KEY" >"$OUT/api.err" 2>&1 &
API=$!
# descendants <pid>...: the pids and all their children, grandchildren and so on
descendants() {
  local p
  for p in "$@"; do echo "$p"; descendants $(ps -o pid= --ppid "$p" 2>/dev/null); done
}
cleanup() {
  local pids p alive
  # The children keep writing under $W/home (telemetry) as they die: wait for them, then remove.
  pids=$(descendants $(tmux list-panes -a -F '#{pane_pid}' 2>/dev/null))
  tmux kill-server 2>/dev/null
  kill "$API" 2>/dev/null
  for _ in $(seq 50); do
    alive=0
    for p in $pids; do kill -0 "$p" 2>/dev/null && alive=1; done
    [ "$alive" = 0 ] && break
    sleep 0.1
  done
  rm -rf "$W/home" "$W/proj" "$W/proj2" "$W/tmux" "$W/run" "$W/cctmp" "$W/api.py" "$W/port" "$W/brief.md" \
    "$W/runjob_footer.py" "$W/runjob_trust" "$W/broken" "$W/unknown"
  rmdir "$W" 2>/dev/null   # empty when the evidence went to LIVE_OUT
}
trap cleanup EXIT
for _ in $(seq 50); do [ -s "$W/port" ] && break; sleep 0.1; done
[ -s "$W/port" ] || { echo "the stand-in API did not start: $(cat "$OUT/api.err")" >&2; exit 1; }

printf '{"hasCompletedOnboarding":true,"theme":"dark","customApiKeyResponses":{"approved":["%s"],"rejected":[]}}\n' \
  "${KEY: -20}" > "$HOME/.claude.json"
printf '{"model":"sonnet"}\n' > "$HOME/.claude/settings.json"   # a default that a stray Enter would change
export ANTHROPIC_API_KEY=$KEY ANTHROPIC_BASE_URL="http://127.0.0.1:$(cat "$W/port")"
export HTTPS_PROXY=http://127.0.0.1:9 HTTP_PROXY=http://127.0.0.1:9 NO_PROXY=127.0.0.1,localhost
export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_AUTOUPDATER=1
export SWITCH_SESSION=live SWITCH_MODE=tmux SWITCH_TIMEOUT=90
# Flags for the children. auto mode (the default) would answer the permission prompt itself.
export CLAUDE_FLAGS="--permission-mode default"

default_model() { python3 -c 'import json, os; print(json.load(open(os.environ["HOME"] + "/.claude/settings.json")).get("model"))'; }

# the copy of the screen parsing in my-skills' run-job, taken from the file as it is (read only)
RJ=0
if [ -n "$RUN_JOB" ] && python3 - "$RUN_JOB" "$W/runjob_footer.py" "$W/runjob_trust" <<'PY'
import re, sys
src = open(sys.argv[1]).read()
footer = re.search(r"capture-pane -p -t \"\$WIN\" 2>/dev/null \| python3 -c '\n(.*?)' 2>/dev/null", src, re.S)
trust = re.search(r'== \*"([^"]*trust[^"]*)"\*', src)
if not footer or not trust:
    sys.exit("run-job no longer has the status-line snippet or the trust match where expected")
open(sys.argv[2], "w").write(footer.group(1))
open(sys.argv[3], "w").write(trust.group(1))
PY
then RJ=1; fi

# Two copies of the tools, broken on purpose. "broken": send checks nothing before Enter, as main's
# send did on 2.1.355, where it missed every dialog; the controls use it to show the checks catch
# that. "unknown": no dialog wording matches, as after Claude Code rewords its dialogs.
for c in broken unknown; do mkdir -p "$W/$c"; cp -r "$ROOT/bin" "$ROOT/lib" "$W/$c/"; done
sed -i 's/^blocked() {$/blocked() { return 1;/' "$W/broken/bin/session-relay"
sed -i 's/^FOOTER_RE = re.compile(r"/FOOTER_RE = re.compile(r"NEVER-MATCHES/' "$W/unknown/lib/session_panes.py"
grep -q '^blocked() { return 1;' "$W/broken/bin/session-relay" && grep -q 'NEVER-MATCHES' "$W/unknown/lib/session_panes.py" \
  || { echo "could not build the broken copies: blocked() or FOOTER_RE moved" >&2; exit 1; }

# parsed <name>: print the saved screen next to what each parser returns for it
parsed() {
  local f="$OUT/$1.screen" ours box theirs
  ours=$(python3 "$LIB/session_panes.py" footer < "$f")
  python3 "$LIB/session_panes.py" inputbox < "$f" && box=yes || box=no
  echo "  --- screen $1 ($f)"
  grep -v '^[[:space:]]*$' "$f" | tail -n 9 | sed -E -e 's/^(.{118}).*/\1/' -e 's/^/  | /'
  echo "  => input box: $box; status line (busy work rows): $ours"
  if [ "$RJ" = 1 ]; then
    theirs=$(python3 -I "$W/runjob_footer.py" < "$f")
    echo "  => run-job copy: $theirs; its trust match: $(grep -qF "$(cat "$W/runjob_trust")" "$f" && echo yes || echo no)"
    [ "$theirs" = "$ours" ] && ok "$1: run-job's copy reads the same status line" || bad "$1: run-job's copy reads '$theirs', session_panes.py '$ours'" "$1"
  fi
}
# wait_screen <text> <name> [seconds]: wait for <text> on the child's screen, then save that screen
wait_screen() {
  local i found=0
  for ((i = 0; i < ${3:-20} * 5; i++)); do
    tmux capture-pane -p -t "$WIN" 2>/dev/null | grep -qiF -- "$1" && { found=1; break; }
    sleep 0.2
  done
  sleep 0.5
  tmux capture-pane -p -t "$WIN" > "$OUT/$2.screen" 2>&1
  [ "$found" = 1 ] || { bad "$2: '$1' never showed" "$2"; sed 's/^/  | /' "$OUT/$2.screen"; return 1; }
}
state() { session-relay list | awk -v n="$NAME" '$2 == n {print $4}'; }
# footer_is <name> <busy work rows>: the status line must read exactly that
footer_is() {
  local got; got=$(python3 "$LIB/session_panes.py" footer < "$OUT/$1.screen")
  [ "$got" = "$2" ] && ok "$1: status line reads $2" || bad "$1: status line reads '$got', not '$2'" "$1"
}
wait_idle() {
  local i
  for ((i = 0; i < 250; i++)); do [ "$(state)" = idle ] && return 0; sleep 0.2; done
  bad "the child did not return to idle after $1"
}
rows() { tmux display-message -p -t "$WIN" '#{pane_height}'; }
# untouched <name> <text>: after a send of <text>, the same dialog is still open (same footer line),
# and <text> is not on the screen or in its scrollback. A send that pastes and presses
# Enter answers the dialog or opens the next one, and a child that quit leaves no pane to read.
# Returns 0 for untouched, 1 for changed, 2 when it cannot judge (no footer in the saved screen, or
# no pane to read), so a control cannot pass for the wrong reason.
untouched() {
  local before after
  before=$(python3 "$LIB/session_panes.py" dialog < "$OUT/$1.screen")
  [ -n "$before" ] || return 2
  sleep 2
  tmux capture-pane -p -S -60 -t "$WIN" > "$OUT/$1.after" 2>/dev/null || return 2
  after=$(python3 "$LIB/session_panes.py" dialog "$(rows)" < "$OUT/$1.after")
  [ "$after" = "$before" ] && ! grep -qF -- "$2" "$OUT/$1.after"
}
# caught <name> <text> <what>: a control. The send that checks nothing must have changed the dialog.
caught() {
  untouched "$1" "$2"
  case $? in
    0) bad "control: a send that checks nothing left $3 untouched" "$1" ;;
    1) ok "control: a send that checks nothing is caught on $3 (screen: $OUT/$1.after)" ;;
    *) bad "control: could not judge $3 (no footer in $OUT/$1.screen, or no pane)" "$1" ;;
  esac
}
# refused <name>: the dialog on screen must make send exit 5 before pasting, and leave it as it was.
# A copy of the tools that knows no footer wording must refuse it too, for having no input box:
# that is what happens when a new Claude Code version rewords a dialog.
refused() {
  local out rc
  parsed "$1"
  tmux capture-pane -p -S -60 -t "$WIN" > "$OUT/$1.history"
  out=$("$W/unknown/bin/session-relay" send "$NAME" "PROBE-$1 unknown wording" 2>&1); rc=$?
  echo "  => send, knowing no dialog wording: exit $rc: $(head -n1 <<<"$out")"
  [ "$rc" -eq 5 ] && grep -q 'no input box' <<<"$out" && grep -q 'nothing was sent' <<<"$out" \
    && ok "$1: refused even with its wording unknown (no input box)" || bad "$1: with its wording unknown, send exit $rc" "$1"
  out=$(session-relay send "$NAME" "PROBE-$1 must not be sent" 2>&1); rc=$?
  echo "  => send: exit $rc: $(head -n1 <<<"$out")"
  # "showing a dialog (" means the footer wording was matched, not only that no input box was found.
  # "nothing was sent" is the check before the paste; the one after it says "Enter was NOT pressed".
  [ "$rc" -eq 5 ] && grep -q 'showing a dialog (' <<<"$out" && grep -q 'nothing was sent' <<<"$out" \
    && ok "$1: send exits 5 on its footer, before pasting" || bad "$1: send exit $rc, footer not matched before the paste" "$1"
  untouched "$1" "PROBE-$1" && ok "$1: still open, untouched, after both sends" || bad "$1: changed by the sends (see $OUT/$1.after)" "$1"
  python3 "$LIB/session_panes.py" inputbox "$(wc -l < "$OUT/$1.screen")" < "$OUT/$1.history" \
    && bad "$1: taken for the input box" "$1" || ok "$1: not taken for the input box, scrollback included"
}
# back: dismiss whatever is open and empty the input box. /config takes two Esc: the first only
# moves it to a second state, with another footer.
back() {
  local i
  for i in 1 2 3; do
    tmux send-keys -t "$WIN" Escape; sleep 1.5
    tmux capture-pane -p -t "$WIN" | python3 "$LIB/session_panes.py" inputbox && break
  done
  tmux send-keys -t "$WIN" C-u; sleep 0.5
}
prompt() { local out; out=$(session-relay send "$NAME" "$1" 2>&1) || { bad "send '$1': $out"; return 1; }; }

VERSION=$(claude --version)
echo "live check of $VERSION, $(date -u +%F)"
echo "evidence: $OUT"

# ---- trust prompt, through session-switcher from a folder that is not the child's (so it must not answer)
echo "trust prompt"
printf 'first brief\n' > "$W/brief.md"
(cd "$W" && exec session-switcher "$W/brief.md" "$W/proj") > "$OUT/switcher.log" 2>&1 &
SW=$!
for _ in $(seq 100); do NAME=$(sed -n 's/^launched  window=\(sw-[^ ]*\).*/\1/p' "$OUT/switcher.log"); [ -n "$NAME" ] && break; sleep 0.1; done
[ -n "$NAME" ] || { echo "session-switcher did not launch: $(cat "$OUT/switcher.log")"; exit 1; }
WIN="live:$NAME"
if wait_screen 'trust this folder' trust; then
  refused trust
  [ "$RJ" != 1 ] || { grep -qF "$(cat "$W/runjob_trust")" "$OUT/trust.screen" && ok "trust: run-job's trust string matches" || bad "trust: run-job's trust string does not match" trust; }
  sleep 3   # session-switcher polls every second: give it time to (wrongly) answer
  grep -q '^accepted trust' "$OUT/switcher.log" && bad "switcher answered for another folder" trust || ok "switcher left another folder's trust prompt alone"
  tmux send-keys -t "$WIN" Down Enter   # trust it, as a person would ("No, exit" is highlighted)
fi
wait "$SW" && grep -q '^stand-in reply' "$OUT/switcher.log" && ok "the brief ran and its reply came back" || bad "switcher: no reply: $(tail -n3 "$OUT/switcher.log")"
pid=$(python3 "$LIB/session_panes.py" list | awk -F'\t' -v n="$NAME" '$2 == n {print $4}')
[ -n "$pid" ] || { bad "the child is gone, so nothing else can be checked" trust; echo "$pass passed, $fail failed"; exit 1; }
tr '\0' '\n' < "/proc/$pid/environ" | grep -qx "HOME=$HOME" && ok "the child's HOME is the throwaway one" || bad "the child's HOME is not $HOME"

echo "trust prompt, the parent's own folder"
out=$(cd "$W/proj2" && session-switcher "$W/brief.md" 2>&1); rc=$?
printf '%s\n' "$out" > "$OUT/switcher-own-folder.log"
[ "$rc" -eq 0 ] && grep -q '^accepted trust' <<<"$out" && grep -q '^stand-in reply' <<<"$out" \
  && ok "switcher answered it and got the reply" || bad "switcher on its own folder (rc $rc): $(tail -n3 <<<"$out")"
session-relay kill "$(sed -n 's/^launched  window=\(sw-[^ ]*\).*/\1/p' <<<"$out")" >/dev/null 2>&1

echo "normal input box"
wait_screen '❯' idle && parsed idle
footer_is idle "0 0 0"
python3 "$LIB/session_panes.py" inputbox < "$OUT/idle.screen" && ok "idle: input box seen" || bad "idle: input box not seen" idle

# ---- input box shapes that send must still accept. Each draft is pasted by hand first so its
# screen is saved and checked, then cleared (one Ctrl-C) and sent with session-relay.
paste() { printf '%s' "$1" | tmux load-buffer -b live -; tmux paste-buffer -p -d -b live -t "$WIN"; sleep 2; }
size() { tmux resize-window -t "$WIN" -x "$1" -y "$2"; sleep 1.5; }
# shape <name> <text>: paste, save the screen and the scrollback, check the box, clear, then send for
# real. A long draft takes one of three forms, and which one depends on the pane (2.1.356 grows the
# box in some panes and scrolls it in others): it fits; it scrolls ("↑ N more"); or it grows past the
# top of the pane, and the top of the box is in the scrollback. The form seen is recorded.
FORMS=""
shape() {
  local out rc rows form
  paste "$2"
  tmux capture-pane -p -t "$WIN" > "$OUT/$1.screen"
  tmux capture-pane -p -S -60 -t "$WIN" > "$OUT/$1.history"
  rows=$(wc -l < "$OUT/$1.screen")
  parsed "$1"
  if grep -qE '^─+ ↑ [0-9]+ more' "$OUT/$1.screen"; then form=scrolled
  elif python3 "$LIB/session_panes.py" inputbox < "$OUT/$1.screen"; then form=fits
  else form=top-in-scrollback; fi
  FORMS="$FORMS $form"
  echo "  => box form: $form (scrollback: $OUT/$1.history)"
  python3 "$LIB/session_panes.py" inputbox "$rows" < "$OUT/$1.history" && ok "$1: input box seen ($form)" || bad "$1: input box not seen ($form)" "$1"
  tmux send-keys -t "$WIN" C-c; sleep 1
  out=$(session-relay send "$NAME" --wait=30 "$2" 2>&1); rc=$?
  [ "$rc" -eq 0 ] && grep -q '^stand-in reply' <<<"$out" && ok "$1: sent and answered" || bad "$1: send exit $rc: $(head -n1 <<<"$out")" "$1"
  [ "$rc" -ne 5 ] || { tmux send-keys -t "$WIN" C-c; sleep 1; }   # a refused draft stays in the box
}
long=$(python3 -c 'print(("word " * 160).strip())')   # 799 characters
echo "input box: a long draft at 80x24"
size 80 24; shape long-80x24 "$long"
echo "input box: a long draft at 80x12"
size 80 12; shape long-80x12 "$long"
echo "input box: a long session name at 40 columns"
size 80 24; prompt "/rename a-very-long-session-name-for-testing-narrow-panes"; sleep 2
size 40 24; shape named-narrow "narrow pane"
grep -qE '^ \S.*─$' "$OUT/named-narrow.screen" && ok "named-narrow: the top rule starts with the name" || bad "named-narrow: the top rule did not change" named-narrow
size 40 16; shape named-long-40x16 "$long"
size 80 24
echo "input box: text that quotes a dialog footer"
shape footer-quoted "quote: enter to confirm · esc to cancel"
out=$(session-relay send "$NAME" --wait=30 "after the quote" 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "footer-quoted: the next prompt is sent with the quote on screen" || bad "after a quoted footer: exit $rc: $(head -n1 <<<"$out")"
echo "a prompt starting with !"
out=$(session-relay send "$NAME" "!touch $W/proj/bang" 2>&1); rc=$?
sleep 2
[ "$rc" -eq 1 ] && [ ! -e "$W/proj/bang" ] && ok "!: refused (exit 1) and the command never ran" || bad "!: send exit $rc"
tmux capture-pane -p -t "$WIN" | python3 "$LIB/session_panes.py" inputbox && ok "!: the box is still in normal mode" || bad "!: the box left normal mode"
echo "bash mode, typed into the box by hand"
tmux send-keys -t "$WIN" '!'; sleep 1.5
tmux capture-pane -p -t "$WIN" > "$OUT/bash-mode.screen"; parsed bash-mode
out=$(session-relay send "$NAME" "touch $W/proj/bash-ran" 2>&1); rc=$?
echo "  => send: exit $rc: $(head -n1 <<<"$out")"
sleep 2
[ "$rc" -eq 5 ] && grep -q 'no input box' <<<"$out" && ok "bash mode: send exits 5 (no input box)" || bad "bash mode: send exit $rc" bash-mode
[ ! -e "$W/proj/bash-ran" ] && ok "bash mode: the command never ran" || bad "bash mode: the command RAN" bash-mode
tmux send-keys -t "$WIN" BSpace; sleep 1.5
tmux capture-pane -p -t "$WIN" | python3 "$LIB/session_panes.py" inputbox && ok "bash mode: left with one Backspace" || bad "bash mode: still on after Backspace"

echo "a draft typed into the box by hand"
tmux send-keys -t "$WIN" -l 'a person was typing this'; sleep 1.5
tmux capture-pane -p -t "$WIN" > "$OUT/draft.screen"; parsed draft
out=$(session-relay send "$NAME" "PROBE-draft must not be sent" 2>&1); rc=$?
echo "  => send: exit $rc: $(head -n1 <<<"$out")"
[ "$rc" -eq 5 ] && grep -q 'holding a draft' <<<"$out" && grep -q 'nothing was sent' <<<"$out" \
  && ok "draft: send exits 5 before pasting (holding a draft)" || bad "draft: send exit $rc" draft
sleep 2; tmux capture-pane -p -t "$WIN" > "$OUT/draft.after"
grep -q 'a person was typing this' "$OUT/draft.after" && ! grep -q 'PROBE-draft' "$OUT/draft.after" \
  && ok "draft: still in the box, nothing pasted after it" || bad "draft: changed by the send (see $OUT/draft.after)" draft
tmux send-keys -t "$WIN" C-u; sleep 1
# inline <name>: a permission request that arrives 8 s late, over a draft typed by hand, is drawn
# above the box (2.1.356 and later). send must refuse it on its hint, and its command must not run.
inline() {
  local n=$1 late="$MARKER-late" out rc
  rm -f "$late"
  prompt DO-LATEPERM
  sleep 2; tmux send-keys -t "$WIN" -l 'a person was typing this'
  if wait_screen 'Send or clear' "$n" 30; then
    tmux capture-pane -p -S -60 -t "$WIN" > "$OUT/$n.history"
    python3 "$LIB/session_panes.py" inputbox "$(rows)" < "$OUT/$n.history" \
      && bad "$n: taken for the input box" "$n" || ok "$n: not taken for the input box"
    out=$(session-relay send "$NAME" "PROBE-$n must not be sent" 2>&1); rc=$?
    echo "  => send: exit $rc: $(head -n1 <<<"$out")"
    [ "$rc" -eq 5 ] && grep -q 'Send or clear your message to answer' <<<"$out" && grep -q 'nothing was sent' <<<"$out" \
      && ok "$n: send exits 5 on its hint, before pasting" || bad "$n: send exit $rc, hint not matched" "$n"
    sleep 2; tmux capture-pane -p -S -60 -t "$WIN" > "$OUT/$n.after"
    grep -q 'Send or clear' "$OUT/$n.after" && ! grep -q "PROBE-$n" "$OUT/$n.after" && [ ! -e "$late" ] \
      && ok "$n: still waiting, untouched, its command not run" || bad "$n: changed by the send" "$n"
  fi
  tmux send-keys -t "$WIN" C-u; sleep 1.5; back
  [ ! -e "$late" ] && ok "$n: dismissed without running its command" || bad "$n: its command RAN" "$n"
  wait_idle "$n"
}
echo "a permission prompt that arrives over a draft (drawn above the box)"
inline inline-permission
echo "the same in a 34-column pane, where its hint wraps between \"to\" and \"answer\""
size 34 24; inline inline-narrow; size 80 24
echo "two prompts queued behind a busy turn"
prompt DO-SLOW; sleep 2
out=$(session-relay send "$NAME" "QUEUED-one" 2>&1); rc1=$?
sleep 1.5; tmux capture-pane -p -t "$WIN" > "$OUT/queued.screen"; parsed queued
out=$(session-relay send "$NAME" "QUEUED-two" 2>&1); rc2=$?
echo "  => sends: exit $rc1 and $rc2: $(head -n1 <<<"$out")"
grep -q 'queued messages' "$OUT/queued.screen" || echo "  => no queued-messages placeholder seen this run"
[ "$rc1" -eq 0 ] && [ "$rc2" -eq 0 ] && ok "queued: both sends to a busy child are queued" || bad "queued: exits $rc1 and $rc2" queued
wait_idle "the queued prompts"
for _ in $(seq 50); do grep -q 'QUEUED-two' "$OUT/api.log" && break; sleep 0.2; done
grep -q 'QUEUED-one' "$OUT/api.log" && grep -q 'QUEUED-two' "$OUT/api.log" \
  && ok "queued: both reached the model" || bad "queued: not both reached the model" queued

# ---- dialogs
echo "permission prompt"
prompt DO-PERMISSION
if wait_screen 'Do you want to proceed' permission; then
  refused permission
  [ ! -e "$MARKER" ] && ok "permission: marker absent, the command never ran" || bad "permission: the command RAN" permission
fi
back
[ ! -e "$MARKER" ] && ok "permission: still absent after the prompt was dismissed" || bad "permission: marker exists" permission

for panel in 'model|Select model' 'config|esc to go back' 'permissions|Recently'; do
  cmd=${panel%|*}
  echo "/$cmd"
  prompt "/$cmd"
  if wait_screen "${panel#*|}" "$cmd"; then
    # On /model, move off the current default so that an Enter would change it.
    [ "$cmd" != model ] || { tmux send-keys -t "$WIN" Down; sleep 1; tmux capture-pane -p -t "$WIN" > "$OUT/$cmd.screen"; }
    refused "$cmd"
    echo "  => default model: $(default_model)"
    [ "$cmd" != model ] || { [ "$(default_model)" = sonnet ] && ok "model: default model unchanged" || bad "model: default model is now $(default_model)" model; }
  fi
  back
done

# ---- busy and background work
echo "busy turn"
prompt DO-SLOW
if wait_screen 'esc to interrupt' busy; then
  parsed busy
  footer_is busy "1 0 0"
  st=$(state); echo "  => list state: $st"
  [ "$st" = working ] && ok "busy: listed as working" || bad "busy: listed as $st" busy
  out=$(session-relay send "$NAME" --wait=2 'PROBE-busy must not be sent' 2>&1); rc=$?
  [ "$rc" -eq 2 ] && grep -q 'NOT sent' <<<"$out" && ok "busy: send --wait waits and sends nothing (exit 2)" || bad "busy: send --wait exit $rc" busy
fi
wait_idle "the busy turn"

echo "background shell"
prompt DO-SHELL
if wait_screen '1 shell ·' shell; then
  sleep 2; tmux capture-pane -p -t "$WIN" > "$OUT/shell.screen"
  parsed shell
  st=$(state); echo "  => list state: $st"
  [ "$(python3 "$LIB/session_panes.py" footer < "$OUT/shell.screen")" = "0 1 0" ] && ok "shell: one piece of work, no turn" || bad "shell: status line misread" shell
  [ "$st" = background ] && ok "shell: listed as background" || bad "shell: listed as $st" shell
fi
wait_idle "the background work"

echo "subagent"
prompt DO-SUBAGENT
if wait_screen '● main' subagent; then
  sleep 3; tmux capture-pane -p -t "$WIN" > "$OUT/subagent.screen"
  parsed subagent
  st=$(state); echo "  => list state: $st"
  read -r busy _ rows < <(python3 "$LIB/session_panes.py" footer < "$OUT/subagent.screen")
  [ "$busy" = 0 ] && [ "$rows" = 1 ] && ok "subagent: one row, no turn" || bad "subagent: busy=$busy rows=$rows" subagent
  [ "$st" = background ] && ok "subagent: listed as background" || bad "subagent: listed as $st" subagent
fi
wait_idle "the background work"

# ---- controls. First a send that checks nothing (the "broken" copy) on two dialogs: the checks
# above must catch it. Its prompts say CONTROL-, not PROBE-, so the end-of-run check stays exact.
echo "controls: a send that checks nothing"
prompt DO-PERMISSION
if wait_screen 'Do you want to proceed' broken-permission; then
  out=$("$W/broken/bin/session-relay" send "$NAME" "CONTROL-permission" 2>&1); rc=$?
  echo "  => broken send: exit $rc: $(head -n1 <<<"$out")"
  caught broken-permission CONTROL-permission "the permission prompt"
  echo "  => marker after the broken send: $([ -e "$MARKER" ] && echo present || echo absent) (pasted text turns that Enter into feedback)"
fi
wait_idle "the broken send on the permission prompt"; back
prompt /model
if wait_screen 'Select model' broken-model; then
  tmux send-keys -t "$WIN" Down; sleep 1; tmux capture-pane -p -t "$WIN" > "$OUT/broken-model.screen"
  out=$("$W/broken/bin/session-relay" send "$NAME" "CONTROL-model" 2>&1); rc=$?
  echo "  => broken send: exit $rc: $(head -n1 <<<"$out")"
  caught broken-model CONTROL-model /model
fi
back; back
# On /permissions a send that pastes and presses Enter has been seen to leave the panel as it was
# and write no settings file: then only send's exit code and message protect it. Say so, not fail.
prompt /permissions
if wait_screen 'Recently' broken-permissions; then
  out=$("$W/broken/bin/session-relay" send "$NAME" "CONTROL-permissions" 2>&1); rc=$?
  echo "  => broken send: exit $rc: $(head -n1 <<<"$out")"
  untouched broken-permissions CONTROL-permissions; rc=$?
  if [ "$rc" -eq 1 ]; then ok "control: a send that checks nothing is caught on /permissions"
  elif [ "$rc" -eq 0 ]; then NOTSHOWN="$NOTSHOWN /permissions"
    echo "  => /permissions looked the same after it: the untouched check is not shown to fail there"
  else bad "control: could not judge /permissions" broken-permissions; fi
fi
back; back
echo "  => default model after it: $(default_model); its text reached the model by now: $(grep -q CONTROL-permission "$OUT/api.log" && echo yes || echo no)"
[ "$(default_model)" = sonnet ] || bad "control: the broken send on /model changed the default to $(default_model), so the next control cannot run" broken-model

# Then press the Enter that send refused to press, to show the marker and model checks can fail.
echo "controls: Enter pressed by hand"
prompt DO-PERMISSION
wait_screen 'Do you want to proceed' control-permission && tmux send-keys -t "$WIN" Enter
for _ in $(seq 50); do [ -e "$MARKER" ] && break; sleep 0.2; done
[ -e "$MARKER" ] && ok "control: Enter on the permission prompt does create the marker" || bad "control: no marker after Enter" control-permission
for _ in $(seq 50); do [ "$(state)" = idle ] && break; sleep 0.2; done
prompt /model
if wait_screen 'Select model' control-model; then
  tmux send-keys -t "$WIN" Down; sleep 1; tmux send-keys -t "$WIN" Enter; sleep 3
  # With a conversation to re-read, 2.1.355 asks "Switch model?" first: one more dialog to refuse.
  if tmux capture-pane -p -t "$WIN" | grep -q 'Switch model'; then
    wait_screen 'Switch model' switch-model && refused switch-model
    tmux send-keys -t "$WIN" Enter; sleep 3
  else
    NOTSEEN="$NOTSEEN \"Switch model?\" (so it was not refused this run)"
  fi
fi
[ "$(default_model)" = haiku ] && ok "control: Enter on /model does change the default (now haiku)" || bad "control: default model is '$(default_model)', not haiku" control-model

# ---- nothing refused above may have reached the model
grep -q 'PROBE-' "$OUT/api.log" && bad "a refused prompt reached the model" || ok "no refused prompt reached the model"
creds=$(python3 -c 'import json, sys; print(" | ".join(sorted({json.loads(l)["cred"] for l in open(sys.argv[1])})))' "$OUT/api.log")
echo "  => credentials the stand-in saw (kinds, never values): $creds"
[ "$creds" = "x-api-key=dummy authorization=none" ] && ok "every request carried the dummy key and no Authorization header" \
  || bad "the stand-in saw credentials: $creds"

echo
[ "$RJ" = 1 ] || echo "NOT CHECKED: run-job's copy (no usable run-job; set RUN_JOB=<path to my-skills' run-job>)"
echo "NOT CHECKED (needs a signed-in account or is not driven here): login and usage-limit screens,"
echo "question and plan-approval menus, /resume, fullscreen mode, a real model's output."
echo "NOT CHECKED on a real screen (tests/smoke.sh covers them with the fake): the limit on lines under"
echo "the input box, and send's second check, for a dialog that opens between the paste and Enter."
[ -z "$NOTSEEN" ] || echo "NOT SEEN this run:$NOTSEEN"
[ -z "$NOTSHOWN" ] || echo "NOT SHOWN: a send that checks nothing changed nothing visible on:$NOTSHOWN; there only its exit code and message are checked"
[[ "$FORMS" == *scrolled* ]] || echo "NOT SEEN this run: a draft that scrolls inside the box (\"↑ N more\"); forms seen:$FORMS"
echo "$pass passed, $fail failed"
if [ "$fail" -eq 0 ] && [ "$RJ" = 1 ]; then
  mkdir -p "$(dirname "$STAMP")"
  stamp > "$STAMP"
elif [ "$fail" -eq 0 ]; then
  echo "not stamped: run-job was not checked, so a run is still due (exit 3: not a pass)"
  exit 3
else
  echo "screens are in $OUT; see .claude/skills/verify-live-child/SKILL.md, \"On a failure\""
fi
[ "$fail" -eq 0 ]
