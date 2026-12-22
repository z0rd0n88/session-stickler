#!/usr/bin/env bash
# Can Claude Code sessions on two accounts, on one computer, list and message each other?
#   probe.sh check    look only: versions, who is signed in, guard hooks. No sign-in, no cost.
#   probe.sh signin   sign the second account in, in its own folder. Your normal login is untouched.
#   probe.sh run      the test: three messages between short Haiku sessions
#   probe.sh clean    sign the second account out and delete its folder
# Results stay on this computer, in ~/session-board-probe/. Do not commit them.
set -uo pipefail
umask 077

SECOND="${PROBE_SECOND_DIR:-$HOME/.claude-board-probe}"
OUT="${PROBE_OUT:-$HOME/session-board-probe}"
MARK=".made-by-session-board-probe"
MODEL="${PROBE_MODEL:-haiku}"
FIRST_SETTINGS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"

# A key or token in the environment would override both logins, and the rest would make a test
# session think it belongs to the session this was started from.
unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN CLAUDECODE \
  CLAUDE_CODE_SESSION_ID CLAUDE_CODE_CHILD_SESSION CLAUDE_CODE_MESSAGING_SOCKET \
  CLAUDE_CODE_MESSAGING_TOKEN

die() { echo "stopped: $*" >&2; exit 1; }

# as <first|second> <claude args...>: run claude signed in as that account
as() {
  local who="$1"; shift
  if [ "$who" = second ]; then CLAUDE_CONFIG_DIR="$SECOND" timeout 180 claude "$@"
  else timeout 180 claude "$@"; fi
}

account() {
  local file email
  email="$(as "$1" auth status 2>/dev/null | jq -r '.email // empty')"
  file="${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json"
  [ "$1" = second ] && file="$SECOND/.claude.json"
  [ -n "$email" ] || email="$(jq -r '.oauthAccount.emailAddress // empty' "$file" 2>/dev/null)"
  echo "$email"
}
masked() { sed -E 's/^(.).*@/\1***@/'; }

need() {
  local t
  for t in claude jq timeout od; do command -v "$t" >/dev/null || die "$t is not installed"; done
}

cmd_check() {
  echo "claude:          $(claude --version) (messaging needs 2.1.224 or later)"
  echo "first account:   $(account first | masked)"
  if [ -d "$SECOND" ]; then echo "second account:  $(account second | masked)"
  else echo "second account:  not signed in yet (run: $0 signin)"; fi
  if [ -d "$HOME/.claude-cc2" ]; then echo "old cc2 folder:  still there, not used by this test"
  else echo "old cc2 folder:  gone"; fi
  echo "hooks that look like an account guard, in $FIRST_SETTINGS:"
  if [ -r "$FIRST_SETTINGS" ]; then
    jq -r '.hooks // {} | .. | .command? // empty' "$FIRST_SETTINGS" \
      | grep -iE 'account|guard|oauth' | sort -u | sed 's/^/  /' || echo "  none found by name"
  else echo "  no settings file"; fi
}

cmd_signin() {
  if [ -e "$SECOND" ] && [ ! -e "$SECOND/$MARK" ]; then
    die "$SECOND exists and this script did not make it; set PROBE_SECOND_DIR to another folder"
  fi
  mkdir -p "$SECOND" && touch "$SECOND/$MARK" || die "cannot create $SECOND"
  echo "Sign in to the SECOND account in the browser. If it opens on the first account, switch there."
  CLAUDE_CONFIG_DIR="$SECOND" claude auth login || die "sign-in failed"
  cmd_check
}

cmd_clean() {
  [ -e "$SECOND/$MARK" ] || die "$SECOND was not made by this script"
  as second auth logout
  rm -rf -- "$SECOND"
  echo "removed $SECOND"
}

# listen <who> <name>: start a session that waits about a minute for a message
listen() {
  as "$1" -p --name "$2" --model "$MODEL" --max-budget-usd 0.50 --settings "$RUN/$1.json" \
    --allowedTools "Bash(sleep:*)" --output-format stream-json --verbose \
    "Run the Bash command 'sleep 5', one call at a time, up to 12 times. Another session may send you a message with a code word. As soon as it arrives, stop and reply only: GOT <code word>. If none arrives, reply only: NONE." \
    </dev/null >"$RUN/$2.log" 2>&1 &
}

# ask_to_send <who> <target name> <code>
ask_to_send() {
  as "$1" -p --name "sender-for-$2" --model "$MODEL" --max-budget-usd 0.50 --settings "$RUN/$1.json" \
    --allowedTools "SendMessage ListAgents" --output-format stream-json --verbose \
    "List my other sessions. Then send the session named $2 this exact text: code word $3. If you cannot find it or the send fails, reply with the exact error." \
    </dev/null >"$RUN/send-$2.log" 2>&1
}

# trial <label> <from> <to>
trial() {
  local label="$1" from="$2" to="$3" code name pid i listed=no got=no
  code="w$(od -An -N4 -tx4 /dev/urandom | tr -d ' ')"
  name="probe-$from-to-$to"
  listen "$to" "$name"; pid=$!
  # Send only once the listener is really running: its first sleep shows in its log.
  for i in $(seq 1 45); do
    grep -q '"type":"tool_use"' "$RUN/$name.log" && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 1
  done
  if ! kill -0 "$pid" 2>/dev/null; then
    printf '%-28s the listening session ended early: %s\n' "$label" \
      "$(jq -rR 'fromjson? | select(.type == "result") | .result' "$RUN/$name.log" | head -c 300)" \
      | tee -a "$RUN/summary.txt"
    return 1
  fi
  as "$from" agents --json >"$RUN/agents-$name.json" 2>&1
  jq -e --arg n "$name" 'any(.[]; .name == $n)' "$RUN/agents-$name.json" >/dev/null 2>&1 && listed=yes
  ask_to_send "$from" "$name" "$code"
  wait "$pid"
  # Only the sender was told the code word, so the listener can know it only from a message.
  grep -q "$code" "$RUN/$name.log" && got=yes
  printf '%-28s listed: %-4s message arrived: %s\n' "$label" "$listed" "$got" | tee -a "$RUN/summary.txt"
  [ "$got" = yes ]
}

cmd_run() {
  local a b
  a="$(account first)"; b="$(account second)"
  if [ -z "${PROBE_SAME_ACCOUNT_OK:-}" ]; then
    [ -n "$a" ] || die "the first account is not signed in"
    [ -n "$b" ] || die "the second account is not signed in (run: $0 signin)"
    [ "$a" != "$b" ] || die "both folders are signed in to the same account"
  fi
  RUN="$OUT/$(date -u +%Y%m%dT%H%M%SZ)"
  mkdir -p "$RUN" || die "cannot create $RUN"
  echo '{"crossSessionInbound":"accept"}' >"$RUN/first.json"
  # The second folder has none of your hooks, so pass them in: an account guard stays on there too.
  if [ -r "$FIRST_SETTINGS" ]; then
    jq '{hooks: (.hooks // {}), crossSessionInbound: "accept"}' "$FIRST_SETTINGS" >"$RUN/second.json" \
      || die "cannot read $FIRST_SETTINGS"
  else cp "$RUN/first.json" "$RUN/second.json"; fi
  cd "$RUN" || die "cannot enter $RUN"

  claude --version >"$RUN/summary.txt"
  trial "first to first (control)" first first \
    || die "the control failed, so the test itself is not working here; see $RUN"
  trial "first to second" first second &
  trial "second to first" second first &
  wait
  echo "saved in $RUN"
}

need
case "${1:-}" in
  check|signin|run|clean) "cmd_$1" ;;
  *) sed -n '2,7p' "$0"; exit 1 ;;
esac
