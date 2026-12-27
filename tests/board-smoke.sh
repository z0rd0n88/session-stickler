#!/usr/bin/env bash
# Smoke test for session-board. A stand-in `claude` prints a made-up `agents --json` list whose pids
# are real `sleep` processes, some with a made-up account id in their environment. Needs tmux and
# python3, no Claude account. Runs in its own tmux socket dir; touches nothing else.
# Usage: tests/board-smoke.sh
# shellcheck disable=SC2015  # `ok` always succeeds, so `test && ok || bad` is a safe if/else here
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK=$(mktemp -d)
export TMUX_TMPDIR="$WORK/tmux" XDG_RUNTIME_DIR="$WORK/run"; mkdir -p "$TMUX_TMPDIR" "$XDG_RUNTIME_DIR" "$WORK/bin"
export SWITCH_SESSION=board BOARD_ACCOUNTS="$WORK/accounts" FAKE_AGENTS="$WORK/agents.json"
unset TMUX CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_ACCOUNT_UUID
cat > "$WORK/bin/claude" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = agents ]; then
  echo "\$*" > "$WORK/agents.args"
  [ -s "$FAKE_AGENTS" ] || { echo "not today" >&2; exit 3; }
  exec cat "$FAKE_AGENTS"
fi
exec "$ROOT/tests/fake-bin/claude" "\$@"
EOF
chmod +x "$WORK/bin/claude"
export PATH="$WORK/bin:$ROOT/tests/fake-bin:$ROOT/bin:$PATH"
pass=0; fail=0
ok()  { echo "  ok   $1"; pass=$((pass + 1)); }
bad() { echo "  FAIL $1"; fail=$((fail + 1)); echo "${out:-}" | sed 's/^/       /'; }
has() { grep -qE -- "$2" <<<"$out" && ok "$1" || bad "$1"; }
hasnt() { grep -qE -- "$2" <<<"$out" && bad "$1" || ok "$1"; }
pids=()
cleanup() { kill "${pids[@]}" 2>/dev/null; tmux kill-server 2>/dev/null; rm -rf "$WORK"; }
trap cleanup EXIT
cd "$WORK" || exit 1

ONE=11111111-2222-3333-4444-55555555aaaa
TWO=11111111-2222-3333-4444-55555555bbbb
printf '# names\naaaa  home\n' > "$BOARD_ACCOUNTS"

CLAUDE_CODE_ACCOUNT_UUID=$ONE sleep 300 & pids+=($!); P1=$!
CLAUDE_CODE_ACCOUNT_UUID=$TWO sleep 300 & pids+=($!); P2=$!
sleep 300 & pids+=($!); P3=$!
# A session launched with one account's id left in its environment, whose own processes carry another.
CLAUDE_CODE_ACCOUNT_UUID=$ONE bash -c "CLAUDE_CODE_ACCOUNT_UUID=$TWO sleep 300 & echo \$! > '$WORK/inner'; wait" & pids+=($!); P4=$!
for _ in $(seq 1 50); do [ -s "$WORK/inner" ] && break; sleep 0.1; done
pids+=("$(cat "$WORK/inner")")

export P1 P2 P3 P4
python3 - > "$FAKE_AGENTS" <<'EOF'
import json, os, time
now = int(time.time() * 1000)
p = lambda n: int(os.environ[n])
def row(name, minutes, **kw):
    return dict(cwd="/w/repo-" + name[:3], kind="interactive", startedAt=now - minutes * 60000, name=name, **kw)
print(json.dumps([
    row("one busy", 5, pid=p("P1"), status="busy"),
    row("two idle", 90, pid=p("P2"), status="idle"),
    row("two asks", 12, pid=p("P2"), status="waiting", waitingFor="permission prompt"),
    row("one idle", 3000, pid=p("P1"), status="idle"),
    row("no variable", 2, pid=p("P3"), status="idle"),
    row("left over", 2, pid=p("P4"), status="busy"),
    row("no process", 7, id="ab12", state="blocked"),
    row("broke", 7, id="ab13", state="failed"),
    row("evil \x1b[31mred\x1b]0;x\x07\nsecond \u202eline", 7, id="ab14", state="stopped"),
    row("strange", 7, state="brand-new"),
    row("forgotten", 60 * 24 * 40, id="ab16", state="blocked"),
    row("ancient", 60 * 24 * 200),
    row("long done", 60 * 24 * 20, id="ab17", state="stopped"),
    row("long but alive", 60 * 24 * 30, pid=p("P1"), status="waiting"),
    row("cut emoji \ud83d", 7, id="ab15", state="stopped"),
]))
EOF

echo "session-board"
out=$(session-board 2>&1)
has "a working session, with its account's name" '^home +working +5m +repo-one +one busy$'
has "a finished session on the other account, shown by the end of its id" '^\.\.\.bbbb +finished +1h30m .*two idle$'
has "a waiting session says what for" '^\.\.\.bbbb +needs you +12m .*two asks  \(permission prompt\)$'
has "days in the age" 'finished +2d2h .*one idle$'
has "no variable is ?, not a guess" '^\? +finished .*no variable$'
has "a leftover id in the session's own environment loses to its processes' id" '^\.\.\.bbbb +working .*left over$'
has "a blocked background session with no process needs you" '^\? +needs you .*no process$'
has "a blocked session with no process, started over a week ago, is old" '^\? +old +40d0h .*forgotten$'
has "so is one Claude Code reports no state for" '^\? +old .*ancient$'
has "one that was stopped keeps its state, however long ago" '^\? +stopped +20d0h .*long done$'
has "a session that runs is never old" '^home +needs you +30d0h .*long but alive$'
grep -vE "^$|needs you, " <<<"$out" | tail -2 | grep -vq " old " && bad "old sessions come last" || ok "old sessions come last"
has "a failed session" '^\? +failed .*broke$'
has "an unknown state is shown as unknown" '^\? +unknown .*strange$'
has "control characters in a title are dropped" 'stopped .*evil red \]0;x second line$'
has "a title cut in the middle of an emoji doesn't crash the board" 'stopped .*cut emoji$'
hasnt "no escape character reaches the terminal" $'\x1b|\u202e'
hasnt "the full account id is never printed" '55555555(aaaa|bbbb)'
sed -n '2,3p' <<<"$out" | grep -vq 'needs you' && bad "waiting sessions come first" || ok "waiting sessions come first"
has "a count of each state" '^3 needs you, 1 failed, 2 working, 3 finished, 3 stopped, 1 unknown, 2 old$'
grep -qx 'agents --json' "$WORK/agents.args" && ok "asks for running sessions only" || bad "asks for running sessions only"
session-board --all >/dev/null; grep -qx 'agents --json --all' "$WORK/agents.args" && ok "--all asks for completed ones too" || bad "--all"
out=$(session-board --json | python3 -c 'import json,sys; r=json.load(sys.stdin); print(len(r), r[0]["state"])' 2>&1)
has "--json is valid, in the same order" '^15 needs you$'
out=$(session-board --bogus 2>&1); [ $? -eq 1 ] && ok "an unknown option is refused" || bad "an unknown option is refused"

echo "tmux children"
printf 'first brief\n' > brief.md
SWITCH_TIMEOUT=20 session-switcher brief.md > switch.out 2>&1
W=$(sed -n 's/^launched  window=\(sw-[^ ]*\).*/\1/p' switch.out)
CPID=$(python3 "$ROOT/lib/session_panes.py" list | cut -f4)
echo '[]' > "$FAKE_AGENTS"
out=$(session-board 2>&1)
has "a child \`claude agents\` doesn't list still shows" "finished .*$W  \[board:1\]$"
echo "[{\"cwd\":\"/w\",\"kind\":\"interactive\",\"startedAt\":1,\"name\":\"named child\",\"pid\":$CPID,\"status\":\"idle\"}]" > "$FAKE_AGENTS"
out=$(session-board 2>&1)
has "a child in both lists shows once, with its relay target" 'finished .*named child  \[board:1\]$'
has "and is counted once" '^1 finished$'
session-airspace hold "$W" >/dev/null
out=$(session-board 2>&1); has "a held child shows as held" 'held .*named child'
session-airspace release "$W" >/dev/null
: > "$FAKE_AGENTS"
out=$(session-board 2>&1); rc=$?
has "when \`claude agents\` fails, the tmux children still show" "finished .*$W"
[ "$rc" -eq 1 ] && has "and it says the list is incomplete (exit 1)" 'error: .*not today.*every session outside tmux is missing' || bad "exit code ($rc)"
session-relay kill "$W" >/dev/null
# A copy whose tmux scan crashes, with a list from `claude agents` that is fine.
mkdir copy; cp -r "$ROOT/bin" "$ROOT/lib" copy/
sed -i 's/^def cmd_list():$/def cmd_list():\n    raise OSError("scan broke")/' copy/lib/session_panes.py
echo "[{\"cwd\":\"/w\",\"kind\":\"interactive\",\"startedAt\":1,\"name\":\"still here\",\"pid\":$P1,\"status\":\"idle\"}]" > "$FAKE_AGENTS"
out=$(copy/bin/session-board 2>&1); rc=$?
has "when the tmux scan fails, the other sessions still show" '^home +finished .*still here$'
[ "$rc" -eq 1 ] && has "and it says so (exit 1)" '^error: .*scan broke' || bad "exit code ($rc)"
echo '[]' > "$FAKE_AGENTS"
out=$(session-board 2>&1); has "no sessions" '^No Claude Code sessions found'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
