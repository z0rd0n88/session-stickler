#!/usr/bin/env bash
# Smoke test for session-cards (phone decision cards). Uses tests/fake-bin/fake-telegram on
# 127.0.0.1, so it needs python3 but no network, no Telegram bot and no Claude account.
# HOME, the state dir and the config all live in a temp dir; touches nothing else.
# Usage: tests/cards-smoke.sh
# shellcheck disable=SC2015  # `ok` always succeeds, so `test && ok || bad` is a safe if/else here
# shellcheck disable=SC2016  # `until_t N eval '...'` is single-quoted on purpose: re-expanded each poll
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLI="$ROOT/bin/session-cards"
WORK=$(mktemp -d)
export HOME="$WORK/home"; mkdir -p "$HOME"
export CARDS_STATE_DIR="$WORK/state" CARDS_CONFIG="$WORK/config.json"
export CARDS_WAIT_SECONDS=30 CARDS_IDLE_SECONDS=2
unset SESSION_CARDS XDG_STATE_HOME
TOKEN="123456:TEST-token-abcdef"
CHAT=4242
pass=0; fail=0
ok()  { echo "  ok   $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL $1"; fail=$((fail + 1)); }
cleanup() {
  [ -n "${FAKE:-}" ] && kill "$FAKE" 2>/dev/null
  pid=$(cat "$CARDS_STATE_DIR/broker.lock" 2>/dev/null) && [ -n "$pid" ] && kill "$pid" 2>/dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

# --- helpers ---------------------------------------------------------------------------------
py() { python3 -c "$@"; }
post() { py 'import sys,urllib.request as u
print(u.urlopen(u.Request(sys.argv[1], data=sys.argv[2].encode(), headers={"Content-Type": "application/json"})).read().decode())' "$BASE$1" "$2"; }
calls() { py 'import sys,urllib.request as u; print(u.urlopen(sys.argv[1]).read().decode())' "$BASE/_test/calls"; }
count_calls() { calls | py 'import sys,json; print(sum(c["method"] == sys.argv[1] for c in json.load(sys.stdin)))' "$1"; }
# until <tenths> <command...>: poll every 0.1 s
until_t() { local n=$1; shift; while [ "$n" -gt 0 ]; do "$@" && return 0; sleep 0.1; n=$((n - 1)); done; return 1; }
latest_request() { find "$CARDS_STATE_DIR/requests" -name 'r-*.json' 2>/dev/null | head -1 | xargs -r basename | sed 's/\.json$//'; }
msg_id() { py 'import json,sys; print(json.load(open(sys.argv[1]))["message_ids"][0])' "$CARDS_STATE_DIR/sent/$1.json" 2>/dev/null; }
tap() { post /_test/tap "{\"chat_id\": $2, \"message_id\": $3, \"data\": \"$1\"${4:+, \"from_id\": $4}}" >/dev/null; }
broker_idle() { flock -n "$CARDS_STATE_DIR/broker.lock" true; }
write_config() { py 'import json,sys; json.dump(json.loads(sys.argv[2]), open(sys.argv[1], "w"))' "$CARDS_CONFIG" "$1"; }

EVENT="$WORK/event.json"
py 'import json,sys; json.dump({"hook_event_name": "PermissionRequest", "session_id": "sess-1",
  "transcript_path": "/nonexistent/t.jsonl", "cwd": "/tmp/proj", "permission_mode": "default",
  "tool_name": "AskUserQuestion", "tool_input": {"questions": [{"question": "Which color?",
  "header": "Color", "multiSelect": False, "options": [{"label": "Red", "description": "warm"},
  {"label": "Blue", "description": "cool"}]}]}}, open(sys.argv[1], "w"))' "$EVENT"

# start a hook while no other request is open: sets HOOK (pid), RID (request id), MID (message id)
start_hook() {
  "$CLI" hook <"$EVENT" >"$1" 2>"$1.err" &
  HOOK=$!
  until_t 50 eval 'test -n "$(latest_request)"' || { RID=""; MID=""; return 1; }
  RID=$(latest_request)
  until_t 50 eval 'test -n "$(msg_id "$RID")"'
  MID=$(msg_id "$RID")
}
hook_running() { kill -0 "$HOOK" 2>/dev/null; }

# --- fake server + config ----------------------------------------------------------------------
"$ROOT/tests/fake-bin/fake-telegram" "$WORK/port" &
FAKE=$!
until_t 50 test -s "$WORK/port" || { echo "fake-telegram did not start"; exit 1; }
BASE="http://127.0.0.1:$(cat "$WORK/port")"
export CARDS_API_BASE="$BASE"
printf 'TELEGRAM_BOT_TOKEN=%s\n' "$TOKEN" >"$WORK/token.env"
write_config "{\"chat_id\": $CHAT, \"token_file\": \"$WORK/token.env\", \"card_delay_seconds\": 0}"

echo "AC-1.1 tap answers the question"
start_hook "$WORK/out1"
[ -n "$RID" ] && [ -n "$MID" ] && ok "card sent (request $RID, message $MID)" || bad "card sent"
tap "$RID:0:1" "$CHAT" "$MID"
until_t 30 eval '! hook_running' && ok "hook exits within 3 s of the tap" || bad "hook exits within 3 s of the tap"
py 'import json,sys
out = sys.stdin.read().strip(); obj = json.loads(out)
ev = json.load(open(sys.argv[1]))
d = obj["hookSpecificOutput"]["decision"]
assert obj["hookSpecificOutput"]["hookEventName"] == "PermissionRequest"
assert d["behavior"] == "allow"
assert d["updatedInput"]["answers"] == {"Which color?": "Blue"}
assert d["updatedInput"]["questions"] == ev["tool_input"]["questions"]
assert out.count("\n") == 0' "$EVENT" <"$WORK/out1" && ok "stdout is one allow with answers Blue" || bad "stdout is one allow with answers Blue: $(cat "$WORK/out1")"
until_t 50 eval 'test "$(count_calls editMessageText)" = 1'
calls | py 'import json,sys
c = json.load(sys.stdin); m = [x["method"] for x in c]
assert m.count("sendMessage") == 1, m
assert m.count("answerCallbackQuery") == 1, m
e = [x for x in c if x["method"] == "editMessageText"]
assert len(e) == 1 and e[0]["params"]["text"].endswith("Answered: Blue"), e
assert e[0]["params"]["reply_markup"] == {"inline_keyboard": []}' && ok "one send, one answerCallbackQuery, one edit ending 'Answered: Blue'" || bad "fake server calls: $(calls)"

echo "AC-1.2 only the configured chat and a signed answer count"
start_hook "$WORK/out2"
tap "$RID:0:1" 9999 "$MID"
tap "$RID:0:1" "$CHAT" "$MID" 777
sleep 3
hook_running && [ ! -s "$WORK/out2" ] && [ ! -e "$CARDS_STATE_DIR/answers/$RID.json" ] \
  && ok "taps from another chat or sender are ignored" || bad "taps from another chat or sender are ignored"
errs() { cat "$CARDS_STATE_DIR/hook-errors.log" 2>/dev/null | wc -l; }
for sig in none wrong; do
  before=$(errs)
  py 'import json,sys
obj = {"values": ["Red"], "at": 1.0}
if sys.argv[2] == "wrong": obj["sig"] = "0" * 64
json.dump(obj, open(sys.argv[1], "w"))' "$CARDS_STATE_DIR/answers/$RID.json" "$sig"
  sleep 3
  hook_running && [ ! -s "$WORK/out2" ] && [ "$(errs)" -gt "$before" ] \
    && ok "answer file with $sig sig is ignored and logged" || bad "answer file with $sig sig is ignored and logged"
done
tap "$RID:0:1" "$CHAT" "$MID"
until_t 30 eval '! hook_running'
grep -q '"answers": {"Which color?": "Blue"}' "$WORK/out2" && ok "a following tap is accepted" || bad "a following tap is accepted: $(cat "$WORK/out2")"

echo "AC-1.3 no config or no token: silent no-op"
n0=$(calls | py 'import json,sys; print(len(json.load(sys.stdin)))')
for case in missing-config missing-token; do
  if [ "$case" = missing-config ]; then cfg="$WORK/none.json"; else
    cfg="$WORK/notoken.json"
    py 'import json,sys; json.dump({"chat_id": 4242, "token_file": sys.argv[2]}, open(sys.argv[1], "w"))' "$cfg" "$WORK/no-such-token.env"
  fi
  start=$(date +%s%N)
  out=$(CARDS_CONFIG="$cfg" timeout 5 "$CLI" hook <"$EVENT"); rc=$?
  ms=$(( ($(date +%s%N) - start) / 1000000 ))
  [ "$rc" = 0 ] && [ -z "$out" ] && [ "$ms" -lt 1000 ] && ok "$case: exit 0, empty stdout, ${ms} ms" || bad "$case: rc=$rc out=$out ${ms} ms"
done
n1=$(calls | py 'import json,sys; print(len(json.load(sys.stdin)))')
[ "$n0" = "$n1" ] && ok "no fake server calls" || bad "no fake server calls ($n0 -> $n1)"

echo "AC-1.5 setup"
until_t 100 broker_idle || bad "broker went idle before setup"
SETUP_CFG="$WORK/setup.json"
# no token file (HOME is the temp dir, so the default token path is missing)
out=$(CARDS_CONFIG="$SETUP_CFG" "$CLI" setup 2>&1); rc=$?
[ "$rc" = 1 ] && grep -q "$HOME/.config/secrets/telegram.env" <<<"$out" && [ ! -e "$SETUP_CFG" ] \
  && ok "no token file: exit 1, names the path, no config" || bad "no token file: rc=$rc $out"
mkdir -p "$HOME/.config/secrets"; printf 'TELEGRAM_BOT_TOKEN="%s"\n' "$TOKEN" >"$HOME/.config/secrets/telegram.env"
# --yes outside test mode
out=$(env -u CARDS_STATE_DIR -u CARDS_API_BASE CARDS_CONFIG="$SETUP_CFG" "$CLI" setup --yes 2>&1); rc=$?
[ "$rc" = 1 ] && [ ! -e "$SETUP_CFG" ] && ok "--yes without CARDS_API_BASE: exit 1, no config" || bad "--yes refused: rc=$rc $out"
# a running broker
CARDS_IDLE_SECONDS=30 python3 "$ROOT/lib/cards_broker.py" >/dev/null 2>&1 &
BPID=$!
until_t 30 test -s "$CARDS_STATE_DIR/broker.lock"
out=$(CARDS_CONFIG="$SETUP_CFG" "$CLI" setup 2>&1); rc=$?
[ "$rc" = 1 ] && grep -q "a broker is running (pid $BPID)" <<<"$out" && [ ! -e "$SETUP_CFG" ] \
  && ok "running broker: exit 1, names pid $BPID" || bad "running broker: rc=$rc $out"
kill "$BPID" 2>/dev/null; wait "$BPID" 2>/dev/null
# the real flow: a wrong message, then the code
CARDS_CONFIG="$SETUP_CFG" CARDS_SETUP_CODE=424242 "$CLI" setup >"$WORK/setup.out" 2>&1 &
SPID=$!
until_t 50 grep -q 424242 "$WORK/setup.out"
post /_test/message '{"chat_id": 999, "text": "hello"}' >/dev/null
uid=$(post /_test/message '{"chat_id": 4242, "text": "424242"}' | py 'import json,sys; print(json.load(sys.stdin)["update_id"])')
until_t 100 eval '! kill -0 $SPID 2>/dev/null'; wait "$SPID"; rc=$?
py 'import json,sys; c = json.load(open(sys.argv[1]))
assert c["chat_id"] == 4242 and c["enabled"] is True and c["wait_minutes"] == 30, c' "$SETUP_CFG" 2>/dev/null \
  && [ "$rc" = 0 ] && ok "code from chat 4242: chat_id 4242, enabled, wait 30" || bad "setup: rc=$rc $(cat "$WORK/setup.out")"
grep -qF "$ROOT/bin/session-cards hook" "$WORK/setup.out" && grep -qF '"timeout": 3000' "$WORK/setup.out" \
  && [ "$(grep -o 'Edit(' "$WORK/setup.out" | wc -l)" = 2 ] && ok "prints the snippet" || bad "prints the snippet"
[ "$(cat "$CARDS_STATE_DIR/offset")" -gt "$uid" ] && ok "offset is past the code message" || bad "offset $(cat "$CARDS_STATE_DIR/offset") vs $uid"
# second run keeps wait_minutes, replaces chat_id
py 'import json,sys; c = json.load(open(sys.argv[1])); c["wait_minutes"] = 10; json.dump(c, open(sys.argv[1], "w"))' "$SETUP_CFG"
CARDS_CONFIG="$SETUP_CFG" CARDS_SETUP_CODE=135791 "$CLI" setup >"$WORK/setup2.out" 2>&1 &
SPID=$!
until_t 50 grep -q 135791 "$WORK/setup2.out"
post /_test/message '{"chat_id": 5555, "text": "135791"}' >/dev/null
until_t 100 eval '! kill -0 $SPID 2>/dev/null'; wait "$SPID"
py 'import json,sys; c = json.load(open(sys.argv[1])); assert c["chat_id"] == 5555 and c["wait_minutes"] == 10, c' "$SETUP_CFG" \
  && ok "second run: chat_id 5555, wait_minutes kept at 10" || bad "second run: $(cat "$SETUP_CFG")"

echo "AC-1.6 constraints"
files=("$ROOT/bin/session-cards" "$ROOT"/lib/cards_*.py "$ROOT/lib/session_cards.py")
py 'import ast,sys
bad = []
for f in sys.argv[1:]:
    for n in ast.walk(ast.parse(open(f).read())):
        names = [a.name for a in n.names] if isinstance(n, ast.Import) else [n.module] if isinstance(n, ast.ImportFrom) and n.level == 0 else []
        bad += [m for m in names if m.split(".")[0] not in sys.stdlib_module_names and not m.startswith("cards_")]
assert not bad, bad' "$ROOT"/lib/cards_*.py "$ROOT/lib/session_cards.py" && ok "standard-library imports only" || bad "standard-library imports only"
! grep -rn "bypassPermissions\|dangerously-skip-permissions" "${files[@]}" && ok "no bypass strings" || bad "no bypass strings"
grep -q 'set -euo pipefail' "$ROOT/bin/session-cards" && ok "bin/session-cards uses set -euo pipefail" || bad "set -euo pipefail"
[ "$(stat -c %a "$CARDS_STATE_DIR")" = 700 ] && ok "state dir is 0700" || bad "state dir mode $(stat -c %a "$CARDS_STATE_DIR")"
loose=$(find "$CARDS_STATE_DIR" \( -type d ! -perm 700 \) -o \( -type f ! -perm 600 \))
[ -z "$loose" ] && ok "state dirs 0700, files 0600" || bad "loose modes: $loose"
! grep -rqF "$TOKEN" "$CARDS_STATE_DIR" && ok "test token absent from the state dir" || bad "test token found in the state dir"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
