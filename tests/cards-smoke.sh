#!/usr/bin/env bash
# Smoke test for session-cards (phone decision cards). Uses tests/fake-bin/fake-telegram on
# 127.0.0.1, so it needs python3 but no network, no Telegram bot and no Claude account.
# HOME, the state dir and the config all live in a temp dir; touches nothing else.
# Usage: tests/cards-smoke.sh
# shellcheck disable=SC2015  # `ok` always succeeds, so `test && ok || bad` is a safe if/else here
# shellcheck disable=SC2016  # `until_t N eval '...'` is single-quoted on purpose: re-expanded each poll
# shellcheck disable=SC2034  # so variables read only inside those eval strings look unused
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

# start_hook <out> [event]: waits until no request is open, starts a hook on the event (default
# $EVENT); sets HOOK (pid), RID (request id), MID (first card's message id)
start_hook() {
  until_t 100 eval 'test -z "$(latest_request)"'
  "$CLI" hook <"${2:-$EVENT}" >"$1" 2>"$1.err" &
  HOOK=$!
  until_t 50 eval 'test -n "$(latest_request)"' || { RID=""; MID=""; return 1; }
  RID=$(latest_request)
  until_t 100 eval 'test -n "$(msg_id "$RID")"'
  MID=$(msg_id "$RID")
}
# msg_n <rid> <n>: message id of card n
msg_n() { py 'import json,sys; print(json.load(open(sys.argv[1]))["message_ids"][int(sys.argv[2])])' "$CARDS_STATE_DIR/sent/$1.json" "$2"; }
ncalls() { calls | py 'import json,sys; print(len(json.load(sys.stdin)))'; }
# calls_since <n>: the fake server's calls after the first n, as JSON
calls_since() { calls | py 'import json,sys; print(json.dumps(json.load(sys.stdin)[int(sys.argv[1]):]))' "$1"; }
# reply <text> [reply_to]: a text message from the configured chat
reply() { post /_test/message "$(py 'import json,sys
m = {"chat_id": int(sys.argv[1]), "text": sys.argv[2]}
if len(sys.argv) > 3: m["reply_to"] = int(sys.argv[3])
print(json.dumps(m))' "$CHAT" "$@")" >/dev/null; }
# mk_event <file> <tool_input as a Python expression; Q(text, labels, multi=False, desc="") builds a question>
#          [session id, default sess-2]
mk_event() { py 'import json,sys
def Q(text, labels, multi=False, desc=""):
    return {"question": text, "header": "H", "multiSelect": multi,
            "options": [{"label": l, "description": desc} for l in labels]}
json.dump({"hook_event_name": "PermissionRequest",
  "transcript_path": "/home/someone/.claude/projects/secret-transcript.jsonl",
  "session_id": sys.argv[3] if len(sys.argv) > 3 else "sess-2",
  "cwd": "/home/someone/private-folder/proj", "permission_mode": "default",
  "tool_name": "AskUserQuestion", "tool_input": eval(sys.argv[2])}, open(sys.argv[1], "w"))' "$@"; }
answers_of() { py 'import json,sys; print(json.dumps(json.loads(open(sys.argv[1]).read())["hookSpecificOutput"]["decision"]["updatedInput"]["answers"], sort_keys=True))' "$1" 2>/dev/null; }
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

echo "AC-2.1 two questions: the hook waits for both cards"
EV21="$WORK/ev21.json"
mk_event "$EV21" '{"questions": [Q("Which color?", ["Red", "Blue"]), Q("Which size?", ["S", "M", "L"])]}'
start_hook "$WORK/o21" "$EV21"
tap "$RID:0:1" "$CHAT" "$(msg_n "$RID" 0)"
until_t 30 eval 'py "import json,sys; assert json.load(open(sys.argv[1]))[\"values\"] == [\"Blue\", None]" "$CARDS_STATE_DIR/sent/$RID.json" 2>/dev/null' \
  && ok "sent/<id>.json holds the first card's value" || bad "sent/<id>.json holds the first card's value"
sleep 3
hook_running && [ ! -s "$WORK/o21" ] && ok "prints nothing for 3 s with one of two answered" || bad "prints nothing with one of two answered"
tap "$RID:1:2" "$CHAT" "$(msg_n "$RID" 1)"
until_t 30 eval '! hook_running'
[ "$(answers_of "$WORK/o21")" = '{"Which color?": "Blue", "Which size?": "L"}' ] \
  && ok "allow with both answers" || bad "allow with both answers: $(cat "$WORK/o21")"

echo "AC-2.2 multi-select"
EV22="$WORK/ev22.json"
mk_event "$EV22" '{"questions": [Q("Which toppings?", ["A", "B", "C"], multi=True)]}'
start_hook "$WORK/o22" "$EV22"; base=$(ncalls)
py 'import json,sys; t = json.load(open(sys.argv[1]))["cards"][0]["text"]
assert t.splitlines()[-1] == "Tick options and tap Done, or reply to this message with your own answer.", t' \
  "$CARDS_STATE_DIR/requests/$RID.json" && ok "multi-select card's last line" || bad "multi-select card's last line"
tap "$RID:0:1" "$CHAT" "$MID"
until_t 30 eval 'calls_since $base | py "import json,sys
e = [c for c in json.load(sys.stdin) if c[\"method\"] == \"editMessageReplyMarkup\"]
assert any(\"☑ B\" in [b[\"text\"] for row in c[\"params\"][\"reply_markup\"][\"inline_keyboard\"] for b in row] for c in e)"' \
  && ok "keyboard edit shows ☑ B after the first tap" || bad "keyboard edit shows ☑ B: $(calls_since "$base")"
tap "$RID:0:0" "$CHAT" "$MID"; sleep 0.5
tap "$RID:0:done" "$CHAT" "$MID"
until_t 30 eval '! hook_running'
[ "$(answers_of "$WORK/o22")" = '{"Which toppings?": "A, B"}' ] && ok "answers hold \"A, B\" (option order)" || bad "multi answer: $(cat "$WORK/o22")"
start_hook "$WORK/o22b" "$EV22"; base=$(ncalls)
tap "$RID:0:done" "$CHAT" "$MID"
until_t 30 eval 'calls_since $base | grep -qF "Tick at least one option, or reply with text."' \
  && hook_running && [ ! -s "$WORK/o22b" ] && ok "Done with nothing ticked is refused" || bad "Done with nothing ticked: $(calls_since "$base")"
tap "$RID:0:2" "$CHAT" "$MID"; sleep 0.5; tap "$RID:0:done" "$CHAT" "$MID"
until_t 30 eval '! hook_running'

echo "AC-2.3 typed replies"
start_hook "$WORK/o23"
reply "Teal, because the logo is teal" "$MID"
until_t 30 eval '! hook_running'
[ "$(answers_of "$WORK/o23")" = '{"Which color?": "Teal, because the logo is teal"}' ] \
  && ok "a reply is the answer" || bad "a reply is the answer: $(cat "$WORK/o23")"
LONG=$(py 'print("".join(chr(97 + i % 26) for i in range(1000)))')
start_hook "$WORK/o23b"; base=$(ncalls)
reply "$LONG" "$MID"
until_t 30 eval '! hook_running'
[ "$(answers_of "$WORK/o23b")" = "{\"Which color?\": \"$LONG\"}" ] && ok "answers hold all 1000 characters" || bad "1000-char answer"
until_t 50 eval 'calls_since $base | grep -q editMessageText'
calls_since "$base" | py 'import json,sys
e = [c for c in json.load(sys.stdin) if c["method"] == "editMessageText"]
assert len(e) == 1 and e[0]["params"]["text"].endswith("Answered: " + sys.argv[1][:200] + "…"), e' "$LONG" \
  && ok "closing edit holds the first 200 characters and …" || bad "closing edit of a long reply"

start_hook "$WORK/o23c"; base=$(ncalls)
post /_test/message "{\"chat_id\": 9999, \"text\": \"Green\", \"reply_to\": $MID}" >/dev/null
post /_test/message "{\"chat_id\": $CHAT, \"text\": \"Green\", \"reply_to\": $MID, \"from_id\": 777}" >/dev/null
sleep 3
hook_running && [ ! -s "$WORK/o23c" ] && [ ! -e "$CARDS_STATE_DIR/answers/$RID.json" ] \
  && ! calls_since "$base" | grep -q sendMessage && ok "replies from another chat or sender are ignored" || bad "stranger replies: $(calls_since "$base" | head -c 400)"
tap "$RID:0:0" "$CHAT" "$MID"; until_t 30 eval '! hook_running'

echo "AC-2.4 closed cards and stray text"
until_t 100 eval 'test -z "$(latest_request)"'
OLD_RID=$RID; base=$(ncalls)
tap "$OLD_RID:0:0" "$CHAT" "$MID"
until_t 50 eval 'calls_since $base | grep -qF "This card is closed."' && [ ! -e "$CARDS_STATE_DIR/answers/$OLD_RID.json" ] \
  && ok "a tap on an answered card: This card is closed." || bad "tap on a closed card: $(calls_since "$base")"
start_hook "$WORK/o24"; base=$(ncalls)
reply "just saying hi"
until_t 50 eval 'calls_since $base | grep -qF "Reply to a card to answer it."' && sleep 1 && hook_running && [ ! -s "$WORK/o24" ] \
  && ok "text replying to nothing: Reply to a card to answer it." || bad "stray text: $(calls_since "$base")"
tap "$RID:0:0" "$CHAT" "$MID"; until_t 30 eval '! hook_running'

echo "AC-2.5 Telegram limits"
EV25="$WORK/ev25.json"
mk_event "$EV25" '{"questions": [Q(("\U0001F642" + "q" * 9) * 500, [str(i) + "L" * 149 for i in range(4)], desc="d" * 300)]}'
start_hook "$WORK/o25" "$EV25"; base=$(ncalls)
calls_since 0 | py 'import json,sys
s = [c for c in json.load(sys.stdin) if c["method"] == "sendMessage"][-1]["params"]["text"]
assert len(s.encode("utf-16-le")) // 2 <= 3800, len(s.encode("utf-16-le")) // 2
assert s.splitlines()[0] == "Question · proj", s.splitlines()[0]' && ok "sent text is at most 3800 UTF-16 units, first line Question · proj" || bad "sent text length"
post /_test/fail '{"method": "editMessageText", "status": 400}' >/dev/null
reply "$LONG" "$MID"
until_t 30 eval '! hook_running'
until_t 50 eval 'calls_since $base | grep -q editMessageReplyMarkup'
calls_since "$base" | py 'import json,sys
c = json.load(sys.stdin)
e = [x for x in c if x["method"] == "editMessageText"]
assert len(e) == 1 and len(e[0]["params"]["text"].encode("utf-16-le")) // 2 <= 4096, e
m = [x for x in c if x["method"] == "editMessageReplyMarkup"]
assert m and m[-1]["params"]["reply_markup"] == {"inline_keyboard": []} and m[-1]["params"]["message_id"] == int(sys.argv[1]), m' "$MID" \
  && ok "closing edit at most 4096; on HTTP 400 the buttons are removed" || bad "closing edit / 400 fallback: $(calls_since "$base" | head -c 600)"
until_t 50 eval '! ls "$CARDS_STATE_DIR"/{requests,sent,answers,closed}/"$RID".json >/dev/null 2>&1' \
  && ok "request files deleted after the fallback" || bad "request files left after the fallback"
n=$(calls_since "$base" | py 'import json,sys; print(sum(c["method"] == "editMessageText" for c in json.load(sys.stdin)))'); sleep 2
[ "$(calls_since "$base" | py 'import json,sys; print(sum(c["method"] == "editMessageText" for c in json.load(sys.stdin)))')" = "$n" ] \
  && ok "the refused edit is not repeated" || bad "the refused edit is repeated"
start_hook "$WORK/o25b"; base=$(ncalls)
post /_test/fail '{"method": "editMessageText", "status": 400}' >/dev/null
post /_test/fail '{"method": "editMessageReplyMarkup", "status": 400, "times": 20}' >/dev/null
tap "$RID:0:0" "$CHAT" "$MID"
until_t 30 eval '! hook_running'
until_t 50 eval '! ls "$CARDS_STATE_DIR"/{requests,sent,answers,closed}/"$RID".json >/dev/null 2>&1' && until_t 100 broker_idle \
  && ok "both closing calls refused: request still closes, broker goes idle" || bad "both closing calls refused: $(calls_since "$base" | head -c 400)"
calls_since 0 | py 'import json,sys
c = json.load(sys.stdin); raw = json.dumps(c, ensure_ascii=False)
for x in c:
    for row in (x["params"].get("reply_markup") or {}).get("inline_keyboard", []):
        for b in row:
            assert len(b.get("callback_data", "").encode()) <= 64, b
assert not any("parse_mode" in x["params"] for x in c)
assert "secret-transcript" not in raw and "/home/someone/private-folder" not in raw' \
  && ok "callback_data at most 64 bytes, no parse_mode, no transcript path or full cwd" || bad "limits across all calls"

post /_test/fail '{"method": "editMessageReplyMarkup", "status": 400, "times": 0}' >/dev/null
TX="$WORK/tx"; mkdir -p "$TX"
# mk_desk_event <file> <transcript> <session id> [agent id]: the AC-1.1 question, pointed at a transcript
mk_desk_event() { py 'import json,sys
ev = json.load(open(sys.argv[1])); ev["transcript_path"] = sys.argv[3]; ev["session_id"] = sys.argv[4]
if len(sys.argv) > 5: ev["agent_id"] = sys.argv[5]
json.dump(ev, open(sys.argv[2], "w"))' "$EVENT" "$@"; }
# tx_ask <file> <id>: an unrelated earlier tool_result, then a tool_use <id> for the AC-1.1 question
# whose JSON keys are in reverse order
tx_ask() { mkdir -p "$(dirname "$1")"; py 'import json,sys
ti = json.load(open(sys.argv[1]))["tool_input"]
rev = lambda o: {k: rev(o[k]) for k in reversed(list(o))} if isinstance(o, dict) else [rev(x) for x in o] if isinstance(o, list) else o
line = lambda role, block: json.dumps({"type": role, "message": {"role": role, "content": [block]}}) + "\n"
with open(sys.argv[2], "w") as f:
    f.write(line("user", {"type": "tool_result", "tool_use_id": "OLD", "content": "earlier"}))
    f.write(line("assistant", {"type": "tool_use", "id": sys.argv[3], "name": "AskUserQuestion", "input": rev(ti)}))' "$EVENT" "$1" "$2"; }
# tx_result <file> <id>: the desk's answer to tool_use <id>
tx_result() { py 'import json,sys
open(sys.argv[1], "a").write(json.dumps({"type": "user", "message": {"role": "user", "content": [
  {"type": "tool_result", "tool_use_id": sys.argv[2], "content": "answered at the desk"}]}}) + "\n")' "$1" "$2"; }
# last_edit <n>: last line of the newest editMessageText after the first n calls
last_edit() { calls_since "$1" | py 'import json,sys
e = [c for c in json.load(sys.stdin) if c["method"] == "editMessageText"]
print(e[-1]["params"]["text"].splitlines()[-1] if e else "")'; }
send_times() { calls_since "$1" | py 'import json,sys
print(" ".join("%.2f" % c["at"] for c in json.load(sys.stdin) if c["method"] == "sendMessage"))'; }
now() { date +%s.%N; }
rid_of() { py 'import glob,json,sys
print(next(json.load(open(f))["id"] for f in glob.glob(sys.argv[1] + "/requests/r-*.json") if json.load(open(f))["session_id"] == sys.argv[2]))' "$CARDS_STATE_DIR" "$1" 2>/dev/null; }

echo "AC-3.1 a desk answer closes the card"
for variant in main subagent; do
  if [ "$variant" = main ]; then T="$TX/s31.jsonl"; LINES="$T"; mk_desk_event "$WORK/ev31" "$T" s31
  else T="$TX/s31a.jsonl"; LINES="$TX/s31a/subagents/agent-ag1.jsonl"; mk_desk_event "$WORK/ev31" "$T" s31a ag1; fi
  tx_ask "$LINES" T1
  start_hook "$WORK/o31" "$WORK/ev31"; base=$(ncalls)
  tx_result "$LINES" T1
  until_t 30 eval '! hook_running' && wait "$HOOK" && [ ! -s "$WORK/o31" ] \
    && ok "$variant: hook exits 0, silent, within 3 s of the desk answer" || bad "$variant: hook after the desk answer: $(cat "$WORK/o31")"
  until_t 50 eval 'test "$(last_edit $base)" = "Answered at the desk"' && calls_since "$base" | py 'import json,sys
e = [c for c in json.load(sys.stdin) if c["method"] == "editMessageText"]
assert e[-1]["params"]["reply_markup"] == {"inline_keyboard": []}' && ok "$variant: card ends in Answered at the desk, no buttons" || bad "$variant: closing edit: $(last_edit "$base")"
done

T="$TX/s31b.jsonl"; tx_ask "$T" T0; tx_result "$T" T0
py 'import json,sys  # the same question asked again: a second tool_use T1 with the same input
lines = open(sys.argv[1]).read().splitlines(); ask = json.loads(lines[1])
ask["message"]["content"][0]["id"] = "T1"; open(sys.argv[1], "a").write(json.dumps(ask) + "\n")' "$T"
mk_desk_event "$WORK/ev31b" "$T" s31b
start_hook "$WORK/o31b" "$WORK/ev31b"; base=$(ncalls)
sleep 2
hook_running && [ -n "$MID" ] && ok "an earlier identical call, already answered, does not close the new card" || bad "earlier identical call closed the card"
tx_result "$T" T1
until_t 30 eval '! hook_running' && until_t 50 eval 'test "$(last_edit $base)" = "Answered at the desk"' \
  && ok "the new call's own result closes it" || bad "second call's result: $(last_edit "$base")"

echo "AC-3.2 the session ends"
start_hook "$WORK/o32"; base=$(ncalls)
kill -TERM "$HOOK"
until_t 30 eval '! hook_running' || kill -KILL "$HOOK"
wait "$HOOK"; st=$?  # 0 only through the hook's own handler; without it SIGTERM gives 143
until_t 50 eval 'test "$(last_edit $base)" = "Session ended"' && [ ! -s "$WORK/o32" ] && [ "$st" = 0 ] \
  && ok "SIGTERM: the hook's handler closes it, card ends in Session ended" || bad "SIGTERM: exit $st, $(last_edit "$base")"
start_hook "$WORK/o32b"; base=$(ncalls)
kill -KILL "$HOOK"; wait "$HOOK" 2>/dev/null
until_t 50 eval 'test "$(last_edit $base)" = "Session ended"' && ok "SIGKILL: the broker ends the card within 5 s" || bad "SIGKILL: $(last_edit "$base")"
FC="$WORK/fc"; mkdir -p "$FC"
py 'import json,sys; json.dump({"hooks": {"Stop": [{"hooks": [{"type": "command", "command": sys.argv[1]}]}]}}, open(sys.argv[2], "w"))' \
  "\"$CLI\" hook <\"$EVENT\" >\"$WORK/o32c\"; true" "$FC/settings.json"
until_t 100 eval 'test -z "$(latest_request)"'; base=$(ncalls)
sleep 6011 | FAKE_DELAY=0 "$ROOT/tests/fake-bin/claude" --settings "$FC/settings.json" hi >/dev/null 2>&1 &
FCPID=$!
until_t 50 eval 'test -n "$(latest_request)"'; RID=$(latest_request)
HOOK=$(py 'import json,sys; print(json.load(open(sys.argv[1]))["hook_pid"])' "$CARDS_STATE_DIR/requests/$RID.json")
FCKIDS=$(pgrep -P "$FCPID" -x sleep)
kill "$FCPID"
until_t 30 eval '! hook_running' && until_t 50 eval 'test "$(last_edit $base)" = "Session ended"' && [ ! -s "$WORK/o32c" ] \
  && ok "claude killed with a shell in between: hook exits silently, card ends in Session ended" || bad "claude killed: hook running=$(hook_running && echo yes || echo no) edit=$(last_edit "$base")"
for p in $FCKIDS $(pgrep -f '^sleep 6011$'); do kill "$p" 2>/dev/null; done
hook_running && kill "$HOOK"

echo "AC-3.3 one broker for two sessions, and it survives"
until_t 100 broker_idle
mk_event "$WORK/ev33a" '{"questions": [Q("Session A?", ["A1", "A2"])]}' s33a
mk_event "$WORK/ev33b" '{"questions": [Q("Session B?", ["B1", "B2"])]}' s33b
"$CLI" hook <"$WORK/ev33a" >"$WORK/o33a" & HA=$!
"$CLI" hook <"$WORK/ev33b" >"$WORK/o33b" & HB=$!
until_t 100 eval 'test "$(find "$CARDS_STATE_DIR/sent" -name "r-*.json" | wc -l)" = 2' && ok "both cards sent" || bad "both cards sent"
BP=$(cat "$CARDS_STATE_DIR/broker.lock")
# brokers of this run only: a real broker elsewhere on the machine has another CARDS_STATE_DIR
ours() { for p in $(pgrep -f '^[^ ]*python3 [^ ]*/cards_broker\.py$'); do
  tr '\0' '\n' <"/proc/$p/environ" 2>/dev/null | grep -qxF "CARDS_STATE_DIR=$CARDS_STATE_DIR" && echo "$p"; done; }
kill -0 "$BP" 2>/dev/null && [ "$(ours)" = "$BP" ] && ok "broker.lock names the one live broker ($BP)" || bad "brokers: $(ours)"
tree=$(python3 "$ROOT/lib/session_panes.py" tree "$$" 2>/dev/null)
grep -qw "$HA" <<<"$tree" && ! grep -qw "$BP" <<<"$tree" && ok "the broker is not in the hooks' process tree" || bad "tree: $tree (broker $BP)"
RA=$(rid_of s33a); RB=$(rid_of s33b)
tap "$RA:0:1" "$CHAT" "$(msg_n "$RA" 0)"; tap "$RB:0:0" "$CHAT" "$(msg_n "$RB" 0)"
until_t 50 eval '! kill -0 $HA 2>/dev/null && ! kill -0 $HB 2>/dev/null'
[ "$(answers_of "$WORK/o33a")" = '{"Session A?": "A2"}' ] && [ "$(answers_of "$WORK/o33b")" = '{"Session B?": "B1"}' ] \
  && ok "each tap reaches its own hook" || bad "taps crossed: $(cat "$WORK/o33a") / $(cat "$WORK/o33b")"
start_hook "$WORK/o33c"; BP=$(cat "$CARDS_STATE_DIR/broker.lock")
kill "$BP"
until_t 60 eval '! broker_idle && test "$(cat "$CARDS_STATE_DIR/broker.lock")" != "$BP"' && ok "a killed broker is replaced within 6 s" || bad "no new broker"
tap "$RID:0:1" "$CHAT" "$MID"
until_t 50 eval '! hook_running'
grep -q '"Which color?": "Blue"' "$WORK/o33c" && ok "the new broker answers a tap" || bad "tap after broker restart: $(cat "$WORK/o33c")"
start_hook "$WORK/o33d" "$EV21"
tap "$RID:0:1" "$CHAT" "$(msg_n "$RID" 0)"
until_t 30 eval 'py "import json,sys; assert json.load(open(sys.argv[1]))[\"values\"][0] == \"Blue\"" "$CARDS_STATE_DIR/sent/$RID.json" 2>/dev/null'
kill "$(cat "$CARDS_STATE_DIR/broker.lock")"
tap "$RID:1:0" "$CHAT" "$(msg_n "$RID" 1)"
until_t 100 eval '! hook_running'
[ "$(answers_of "$WORK/o33d")" = '{"Which color?": "Blue", "Which size?": "S"}' ] \
  && ok "broker killed between two taps: both answers arrive" || bad "two taps across a restart: $(cat "$WORK/o33d")"
until_t 100 eval 'test -z "$(latest_request)"'; BP=$(cat "$CARDS_STATE_DIR/broker.lock")
until_t 40 broker_idle && ! kill -0 "$BP" 2>/dev/null && ok "the broker exits within 4 s of the last request" || bad "broker still up"

echo "AC-3.4 Telegram errors"
until_t 100 broker_idle
post /_test/fail '{"method": "sendMessage", "status": 500, "times": -1}' >/dev/null
CARDS_WAIT_SECONDS=3 "$CLI" hook <"$EVENT" >"$WORK/o34" & H=$!
until_t 50 eval '! kill -0 $H 2>/dev/null' && ! grep -q allow "$WORK/o34" && ok "500 on every send: hook ends within 5 s, no allow" || bad "500 on every send"
post /_test/fail '{"method": "sendMessage", "status": 500, "times": 0}' >/dev/null
until_t 100 broker_idle
post /_test/fail '{"method": "sendMessage", "status": 429, "retry_after": 2}' >/dev/null
base=$(ncalls); start_hook "$WORK/o34b"
send_times "$base" | py 'import sys
t = [float(x) for x in sys.stdin.read().split()]
assert len(t) == 2 and t[1] - t[0] >= 2, t' && ok "429 retry_after 2: sent once, 2 s after the refusal" || bad "429: $(send_times "$base")"
tap "$RID:0:0" "$CHAT" "$MID"; until_t 30 eval '! hook_running'
until_t 100 eval 'test -z "$(latest_request)"'
post /_test/fail '{"method": "sendMessage", "status": 400}' >/dev/null
base=$(ncalls); CARDS_WAIT_SECONDS=4 "$CLI" hook <"$EVENT" >"$WORK/o34c" & H=$!
until_t 50 eval 'grep -lq "\"error\": \"" "$CARDS_STATE_DIR"/sent/r-*.json 2>/dev/null' && ok "400 on send: sent/<id>.json has error" || bad "400: no error in sent"
grep -q 'sendMessage: 400' "$CARDS_STATE_DIR/broker.log" && ok "broker.log names the error" || bad "broker.log: $(tail -3 "$CARDS_STATE_DIR/broker.log")"
until_t 60 eval '! kill -0 $H 2>/dev/null'
[ "$(send_times "$base" | wc -w)" = 1 ] && ! grep -q allow "$WORK/o34c" && ok "400 on send: one sendMessage, no allow" || bad "400: sends $(send_times "$base")"
until_t 100 eval 'test -z "$(latest_request)"'
post /_test/fail '{"method": "sendMessage", "status": 0}' >/dev/null
base=$(ncalls); CARDS_WAIT_SECONDS=4 "$CLI" hook <"$EVENT" >"$WORK/o34d" & H=$!
until_t 60 eval '! kill -0 $H 2>/dev/null'
[ "$(send_times "$base" | wc -w)" = 2 ] && grep -q 'sendMessage: 0 IncompleteRead' "$CARDS_STATE_DIR/broker.log" \
  && ok "a cut-off send reply: logged as a network error, retried once, not re-sent every pass" || bad "cut-off send: sends $(send_times "$base")"
post /_test/fail '{"method": "getUpdates", "status": 0}' >/dev/null
start_hook "$WORK/o34e"; tap "$RID:0:1" "$CHAT" "$MID"
until_t 100 eval '! hook_running' && grep -q '"Which color?": "Blue"' "$WORK/o34e" \
  && ok "a cut-off getUpdates reply: the inbox keeps going and the tap arrives" || bad "cut-off getUpdates: $(cat "$WORK/o34e")"
until_t 100 broker_idle
head -c 1100000 /dev/zero | tr '\0' x >>"$CARDS_STATE_DIR/broker.log"  # over the 1 MB trim size
start_hook "$WORK/o34f"; BP=$(cat "$CARDS_STATE_DIR/broker.lock")
[ "$(readlink "/proc/$BP/fd/1" 2>/dev/null)" = "$CARDS_STATE_DIR/broker.log" ] \
  && [ "$(stat -c %s "$CARDS_STATE_DIR/broker.log")" -le 1100000 ] \
  && ok "a trimmed broker.log is still the file the broker writes to" || bad "broker fd 1: $(readlink "/proc/$BP/fd/1")"
tap "$RID:0:1" "$CHAT" "$MID"; until_t 100 eval '! hook_running'
cp "$WORK/token.env" "$WORK/token.env.good"
printf 'TELEGRAM_BOT_TOKEN=%s # my bot\n' "$TOKEN" >"$WORK/token.env"
until_t 100 eval 'test -z "$(latest_request)"'
"$CLI" hook <"$EVENT" >"$WORK/o34g" 2>&1; st=$?
[ "$st" = 0 ] && [ ! -s "$WORK/o34g" ] && [ -z "$(latest_request)" ] \
  && ! grep -rqF "${TOKEN#*:}" "$CARDS_STATE_DIR"/*.log \
  && ok "a token line with a comment: silent no-op, the token is in no log" || bad "bad token line: exit $st, $(cat "$WORK/o34g")"
mv "$WORK/token.env.good" "$WORK/token.env"

echo "AC-3.5 pacing"
until_t 100 eval 'test -z "$(latest_request)"'
for s in 1 2 3; do mk_event "$WORK/ev35$s" "{\"questions\": [Q(\"Pace $s?\", [\"x\", \"y\"])]}" "s35-$s"; done
base=$(ncalls); t0=$(now)
H35=""; for s in 1 2 3; do "$CLI" hook <"$WORK/ev35$s" >"$WORK/o35$s" & H35="$H35 $!"; done
until_t 150 eval 'test "$(send_times $base | wc -w)" = 3'
send_times "$base" | py 'import sys
t = sorted(float(x) for x in sys.stdin.read().split()); t0 = float(sys.argv[1])
assert len(t) == 3 and t[0] - t0 <= 3, (t0, t)
assert all(1.0 <= b - a <= 3 for a, b in zip(t, t[1:])), t' "$t0" && ok "three requests: sends 1.0-3 s apart, first within 3 s" || bad "pacing: t0=$t0 $(send_times "$base")"
for h in $H35; do kill -TERM "$h" 2>/dev/null; done

echo "AC-3.7 the card delay"
until_t 100 eval 'test -z "$(latest_request)"'; until_t 100 broker_idle
write_config "{\"chat_id\": $CHAT, \"token_file\": \"$WORK/token.env\", \"card_delay_seconds\": 3}"
tx_ask "$TX/s37.jsonl" T7; mk_desk_event "$WORK/ev37" "$TX/s37.jsonl" s37
base=$(ncalls); "$CLI" hook <"$WORK/ev37" >"$WORK/o37" & H=$!
sleep 1; tx_result "$TX/s37.jsonl" T7
until_t 30 eval '! kill -0 $H 2>/dev/null' && wait "$H" && [ ! -s "$WORK/o37" ] && [ -z "$(latest_request)" ] && [ "$(ncalls)" = "$base" ] \
  && ok "desk answers inside the delay: silent exit, no request, no Telegram call" || bad "desk inside the delay: calls $(calls_since "$base" | head -c 300)"
tx_ask "$TX/s37b.jsonl" T8; mk_desk_event "$WORK/ev37b" "$TX/s37b.jsonl" s37b
base=$(ncalls); t0=$(now); "$CLI" hook <"$WORK/ev37b" >"$WORK/o37b" & H=$!
until_t 100 eval 'test -n "$(send_times $base)"'
py 'import sys; d = float(sys.argv[2]) - float(sys.argv[1]); assert 3 <= d <= 6, d' "$t0" "$(send_times "$base" | cut -d' ' -f1)" \
  && ok "no answer: first send 3-6 s after the hook starts" || bad "delay 3: t0=$t0 sent $(send_times "$base")"
kill -TERM "$H"; until_t 100 eval 'test -z "$(latest_request)"'
write_config "{\"chat_id\": $CHAT, \"token_file\": \"$WORK/token.env\", \"card_delay_seconds\": 500}"
base=$(ncalls); t0=$(now); CARDS_WAIT_SECONDS=10 "$CLI" hook <"$WORK/ev37b" >"$WORK/o37c" & H=$!
until_t 100 eval 'test -n "$(send_times $base)"'
py 'import sys; d = float(sys.argv[2]) - float(sys.argv[1]); assert 4 <= d <= 7, d' "$t0" "$(send_times "$base" | cut -d' ' -f1)" \
  && ok "delay 500 with a 10 s window: first send about 5 s in" || bad "delay 500: t0=$t0 sent $(send_times "$base")"
kill -TERM "$H"; until_t 100 eval 'test -z "$(latest_request)"'
write_config "{\"chat_id\": $CHAT, \"token_file\": \"$WORK/token.env\", \"card_delay_seconds\": 0}"

echo "AC-1.6 / AC-2.6 / AC-3.8 constraints"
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
