#!/usr/bin/env bash
# verify.sh: drive the session-stickler CLIs the way a user does and keep the proof.
#   verify.sh doctor              read-only: is this checkout worth driving?
#   verify.sh tmux [--real]       switcher in tmux mode; --real starts a real (billed) claude child
#   verify.sh inapp               switcher in inapp mode: exit 3 and a staged start_session request
#   verify.sh desktop             switcher in desktop mode; the opener is a stub, no window opens
#   verify.sh relay               list, send --wait, last, kill on a fake child
#   verify.sh airspace            hold and release a fake child, checked in /proc
#   verify.sh deeplink [--open]   stage the Desktop deep-link probe; --open opens the real link
#   verify.sh deeplink-result <evidence-dir>   what the deep-link session recorded
#   verify.sh record <evidence-dir>            (the deep-link session runs this, not you)
# Exit: 0 every check passed, 1 a check failed or the run could not start, 2 deeplink-result has
#   nothing recorded yet, 129/130/143 interrupted (HUP/INT/TERM).
# Evidence: ${XDG_STATE_HOME:-~/.local/state}/session-stickler-verify/<time>-<feature>.<random>/
set -uo pipefail

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE   # a git hook exports these; they would name another checkout
SELF="$(readlink -f "$0")"
ROOT="$(git -C "$(dirname "$SELF")" rev-parse --show-toplevel)" || exit 1
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/session-stickler-verify"
FAILED=0 CHILD="" SCRATCH="" STOPPING=""

usage() { sed -n '2,/^set -uo/p' "$SELF" | sed '$d; s/^# \{0,1\}//'; }
check() {
  local name=$1; shift
  if "$@" >/dev/null 2>&1; then name="  ok   $name"; else name="  FAIL $name"; FAILED=1; fi
  echo "$name" | tee -a "$EV/checks.txt"
  return 0
}
# run <file> <cmd...>: run a command; keep the command, its output and exit code as evidence
run() {
  local f="$EV/$1.txt"; shift
  { printf '$'; printf ' %q' "$@"; echo; } > "$f"
  "$@" >> "$f" 2>&1 & CHILD=$!   # with `wait`, an interrupt is handled at once, not when the command ends
  wait "$CHILD"; RC=$?; CHILD=""
  echo "[exit $RC]" >> "$f"
}
die() { echo "$1" >&2; FAILED=1; exit 1; }
start() {
  local t
  case "$STATE" in /*) ;; *) die "XDG_STATE_HOME must be an absolute path" ;; esac
  for t in session-switcher session-relay session-airspace; do
    [ -x "$ROOT/bin/$t" ] || die "not executable: $ROOT/bin/$t (an installed copy would run instead)"
  done
  mkdir -p "$STATE" || exit 1
  EV=$(mktemp -d "$STATE/$(date +%Y%m%d-%H%M%S)-$1.XXXX") || exit 1
  trap finish EXIT
  trap 'interrupted 129' HUP; trap 'interrupted 130' INT; trap 'interrupted 143' TERM
  # stop here on failure: with no private TMUX_TMPDIR, tmux falls back to the user's own server
  SCRATCH=$(mktemp -d /tmp/ssv.XXXXXX) || die "no temp dir"
  mkdir "$SCRATCH/tmux" "$SCRATCH/run" "$SCRATCH/stub" || die "no temp dir"
  cd "$ROOT" || die "cannot enter $ROOT"
  export TMUX_TMPDIR="$SCRATCH/tmux" XDG_RUNTIME_DIR="$SCRATCH/run" SWITCH_SESSION=verify
  export PATH="$ROOT/bin:$PATH"
  # the caller may itself be a Claude session; each drive sets the variables it needs
  unset TMUX SWITCH_MODE CLAUDE_CODE_HOST_SESSION_ID CLAUDE_CODE_ENTRYPOINT CLAUDE_FLAGS
  { git -C "$ROOT" log -1 --format='%H %s'; git -C "$ROOT" status --short; } > "$EV/build.txt"
}
# ours: pids of everything this run started, tmux server included, by the private TMUX_TMPDIR they inherited
ours() (
  unset TMUX_TMPDIR   # or this search would find itself
  command grep -lzxF -- "TMUX_TMPDIR=$SCRATCH/tmux" /proc/[0-9]*/environ 2>/dev/null | cut -d/ -f3
)
# `timeout` signals twice, microseconds apart: a repeat must neither end bash nor cut the cleanup short
interrupted() { [ -z "$STOPPING" ] || return 0; FAILED=$1; finish; }
finish() {
  local pids i
  STOPPING=1; trap '' HUP INT TERM; trap - EXIT
  if [ -n "$CHILD" ]; then kill -KILL "$CHILD" 2>/dev/null; wait "$CHILD" 2>/dev/null; fi
  if [ -n "$SCRATCH" ]; then
    # end every process of this run before removing the dir: a tmux client that outlived it would fall
    # back to the user's own server
    for ((i = 0; i < 100; i++)); do
      pids=$(ours); [ -n "$pids" ] || break
      # shellcheck disable=SC2086  # one pid per word
      kill -KILL $pids 2>/dev/null; sleep 0.02
    done
    if [ -z "$pids" ]; then rm -rf "$SCRATCH"; else echo "still running, kept $SCRATCH:" $pids >&2; FAILED=1; fi
  fi
  echo "evidence: $EV"
  exit "$FAILED"
}
fake() {
  export PATH="$ROOT/tests/fake-bin:$PATH"
  [ "$(command -v claude)" = "$ROOT/tests/fake-bin/claude" ] || die "the fake claude is not executable; a real one would run"
}
launch() { # launch <brief text>: tmux mode; sets WIN and DIR
  printf '%s\n' "$1" > "$EV/brief.md"
  run switcher session-switcher "$EV/brief.md" "$ROOT"
  WIN=$(sed -n 's/^launched  window=\(sw-[^ ]*\).*/\1/p' "$EV/switcher.txt")
  DIR=$(sed -n 's/^launched .* dir=//p' "$EV/switcher.txt")
  [ -n "$WIN" ] || { check "the child launched" false; exit; }   # the later checks would pass on an empty name
}
stub_opener() { # record the link instead of opening it; an empty WSL_DISTRO_NAME skips rundll32.exe
  printf '#!/bin/sh\nfor a; do :; done\nprintf "%%s\\n" "$a" > "%s/opened-link.txt"\n' "$EV" > "$SCRATCH/stub/xdg-open"
  chmod +x "$SCRATCH/stub/xdg-open"
  cp "$SCRATCH/stub/xdg-open" "$SCRATCH/stub/rundll32.exe"   # in case the change under test ignores WSL_DISTRO_NAME
  export PATH="$SCRATCH/stub:$PATH" WSL_DISTRO_NAME=
}
windows() { tmux list-windows -a 2>/dev/null | wc -l; }
has() { command grep -qF -- "$1" "$2"; }
staged() { [ "$RC" -eq 0 ] && has "claude://code/new" "$EV/switcher.txt"; }
closed() { # the kill succeeded, the server still answers, and the window is gone
  local names
  [ "$RC" -eq 0 ] && names=$(tmux list-windows -a -F '#{window_name}') && ! command grep -qxF -- "$WIN" <<<"$names"
}
released() { local st; st=$(state_of "$1"); [ -n "$st" ] && [ "$st" != T ]; }
state_of() { awk '/^State:/ {print $2}' "/proc/$1/status"; }

do_doctor() {
  local bad=0 t
  echo "checkout: $ROOT"
  echo "build:    $(git -C "$ROOT" log -1 --format='%h %s') ($(git -C "$ROOT" branch --show-current))"
  echo "dirty:    $(git -C "$ROOT" status --porcelain | wc -l) file(s)"
  for t in tmux python3 git pgrep; do command -v "$t" >/dev/null && echo "ok   $t" || { echo "MISSING $t"; bad=1; }; done
  command -v claude >/dev/null && echo "ok   claude" || echo "note claude not on PATH: tmux --real will not work"
  for t in session-switcher session-relay session-airspace; do
    [ -x "$ROOT/bin/$t" ] && bash -n "$ROOT/bin/$t" && echo "ok   bin/$t" || { echo "BROKEN bin/$t"; bad=1; }
  done
  echo "caller:   entrypoint=${CLAUDE_CODE_ENTRYPOINT:-unset} host_session=${CLAUDE_CODE_HOST_SESSION_ID:-unset}"
  exit "$bad"
}

do_tmux() {
  start tmux
  local token="VERIFY-$$-$RANDOM"
  if [ "${1:-}" = --real ]; then
    export CLAUDE_FLAGS="${VERIFY_CLAUDE_FLAGS:---model haiku}"
    echo real > "$EV/claude-kind.txt"
  else fake; echo fake > "$EV/claude-kind.txt"; fi
  launch "Reply with exactly this and nothing else: $token"
  check "exit 0 ($(cat "$EV/claude-kind.txt") claude)" [ "$RC" -eq 0 ]
  # the text after the marker is the child's reply, not an echo of the launch
  sed -n '/^--- child/,$p' "$EV/switcher.txt" > "$EV/reply.txt"
  check "the reply came back through bash" has "$token" "$EV/reply.txt"
  check "the Stop event reached done.json" [ -s "$DIR/done.json" ]
  cp "$DIR/done.json" "$EV/" 2>/dev/null
  run relay-last session-relay last "$WIN"
  check "session-relay last shows the same reply" has "$token" "$EV/relay-last.txt"
  run screen session-relay read "$WIN" 40
  run kill session-relay kill "$WIN"
  check "kill closes the window" closed
}

do_inapp() {
  start inapp
  export XDG_RUNTIME_DIR="$EV" CLAUDE_CODE_HOST_SESSION_ID=local_verify CLAUDE_CODE_ENTRYPOINT=claude-desktop
  printf 'verify brief\n' > "$EV/brief.md"
  run switcher session-switcher "$EV/brief.md" "$ROOT"
  local req; req=$(echo "$EV"/switch.*/inapp.json)
  check "exit 3 (host session id wins over the desktop entrypoint)" [ "$RC" -eq 3 ]
  check "names the tool the agent must call" has mcp__ccd_session__start_session "$EV/switcher.txt"
  check "request has workdir and a prompt pointing at a readable brief" python3 -I -c '
import json, os, sys
r = json.load(open(sys.argv[1]))
assert r["workdir"] == sys.argv[2]
assert r["brief"] in r["prompt"] and open(r["brief"]).read() == "verify brief\n"' "$req" "$ROOT"
  check "no tmux window was started" [ "$(windows)" -eq 0 ]
}

do_desktop() {
  start desktop
  stub_opener
  export XDG_RUNTIME_DIR="$EV" CLAUDE_CODE_ENTRYPOINT=claude-desktop
  printf 'verify brief\n' > "$EV/brief.md"
  run switcher session-switcher "$EV/brief.md" "$ROOT"
  check "exit 0" [ "$RC" -eq 0 ]
  check "says no reply comes back" has "no reply comes back in desktop mode" "$EV/switcher.txt"
  check "the link decodes to a prompt naming the workdir and a readable brief" python3 -I -c '
import re, sys, urllib.parse as u
p = u.urlsplit(open(sys.argv[1]).read().strip())
assert (p.scheme, p.netloc, p.path) == ("claude", "code", "/new")
q = u.parse_qs(p.query)["q"][0]
assert sys.argv[2] in q and open(re.search(r"Read (/.+?/brief\.md) and follow", q)[1]).read() == "verify brief\n"' "$EV/opened-link.txt" "$ROOT"
  check "no tmux window was started" [ "$(windows)" -eq 0 ]
  echo "  note the opener was a stub: this does not prove that Desktop opens"
}

do_relay() {
  start relay; fake
  launch "first message"
  run list session-relay list
  check "list shows the child" has "$WIN" "$EV/list.txt"
  run send session-relay send "$WIN" --wait=20 "second message"
  check "send --wait returns the reply to this prompt" has "echo: second message" "$EV/send.txt"
  run last session-relay last "$WIN"
  check "last agrees" has "echo: second message" "$EV/last.txt"
  run kill session-relay kill "$WIN"
  check "kill closes the window" closed
}

do_airspace() {
  start airspace; fake
  launch "hold me"
  local pane pid
  pane=$(tmux list-panes -a -F '#{window_name} #{pane_pid}' | awk -v w="$WIN" '$1 == w {print $2}')
  pid=$(pgrep -P "$pane" | head -1)
  check "found the child process" [ -n "$pid" ]
  run hold session-airspace hold "$WIN"
  run status-held session-airspace status
  sleep 1
  check "held: the kernel reports the process stopped (T)" [ "$(state_of "$pid")" = T ]
  check "status says HOLDING" has HOLDING "$EV/status-held.txt"
  run release session-airspace release "$WIN"
  sleep 1
  check "released: the process runs again" released "$pid"
  run send session-relay send "$WIN" --wait=20 "awake again"
  check "the child answers after release" has "echo: awake again" "$EV/send.txt"
}

do_deeplink() {
  start deeplink
  [ "${1:-}" = --open ] || stub_opener
  export XDG_RUNTIME_DIR="$EV" SWITCH_MODE=desktop
  printf 'Run this one command with the Bash tool, show its output, then stop. Change nothing else.\n\n    bash %q record %q\n' "$SELF" "$EV" > "$EV/brief.md"
  run switcher session-switcher "$EV/brief.md" "$ROOT"
  check "link staged" staged
  cat "$EV/switcher.txt"
  [ "$FAILED" = 0 ] || exit
  echo
  [ "${1:-}" = --open ] || echo "0. Nothing was opened. Open the claude:// link above."
  echo "1. In Desktop, pick the WSL environment and press Enter on the pre-filled prompt."
  echo "2. When it has answered:  bash $SELF deeplink-result $EV"
}

do_record() {
  [ -d "${1:-}" ] || { echo "no such evidence dir: ${1:-}" >&2; exit 1; }
  { echo "CLAUDE_CODE_HOST_SESSION_ID=${CLAUDE_CODE_HOST_SESSION_ID:-unset}"
    echo "CLAUDE_CODE_ENTRYPOINT=${CLAUDE_CODE_ENTRYPOINT:-unset}"
    echo "recorded=$(date -Is)"; } | tee "$1/deeplink-env.txt"
}

do_deeplink_result() {
  local f="${1:-}/deeplink-env.txt" mode
  [ -d "$1" ] || { echo "no such evidence dir: $1" >&2; exit 1; }
  [ -s "$f" ] || { echo "NOT VERIFIED: nothing recorded in ${1:-<evidence-dir>} yet"; exit 2; }
  cat "$f"
  if ! has "CLAUDE_CODE_HOST_SESSION_ID=unset" "$f"; then mode=inapp
  elif has "CLAUDE_CODE_ENTRYPOINT=claude-desktop" "$f"; then mode=desktop
  else mode=tmux; fi
  echo "a deep-link session that runs session-switcher is routed to: $mode (worked out from these variables, not run)"
}

case "$#:${1:-}:${2:-}" in
  1:doctor:|1:tmux:|1:inapp:|1:desktop:|1:relay:|1:airspace:|1:deeplink:) ;;
  2:tmux:--real|2:deeplink:--open|2:record:?*|2:deeplink-result:?*) ;;
  0::|1:-h:|1:--help:) usage; exit 0 ;;
  *) echo "unknown command or option: $*" >&2; usage >&2; exit 1 ;;
esac
cmd=$1; shift
"do_${cmd//-/_}" "$@"
