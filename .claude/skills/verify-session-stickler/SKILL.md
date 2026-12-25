---
name: verify-session-stickler
description: Drives the session-stickler CLIs (session-switcher, session-relay, session-airspace) like a user and keeps proof. Use to verify a change to bin/ or lib/, or to check a Desktop deep link.
---

# Verify session-stickler

**Author: z0rd0n88.**

These are short-lived CLIs, so there is no server to start. `verify.sh` gives every drive its own tmux server and temp dir, runs the real script from this checkout, and saves the proof. Run it by the path under **Doctor**, from the root of the checkout you are testing: it tests the checkout it is stored in, not the current folder.

`tests/smoke.sh` is the regression suite (always with a fake `claude`). Use this skill to prove one behavior with artifacts, or to check what smoke cannot: a real `claude` child and a real Desktop window.

## Launch

Nothing to build. Needed: Linux, `tmux`, `python3`, `git`, `pgrep`; `claude` only for `tmux --real`.

## Doctor

```bash
.claude/skills/verify-session-stickler/verify.sh doctor
```

Read-only. Exit 0 means drive it. Check that `checkout:` and `build:` name the code you mean to test; an installed plugin copy is a different build.

## Drive

`verify.sh` below is short for that same path.

| Command | Proves | Feature file |
|---|---|---|
| `verify.sh tmux` | tmux mode returns the child's reply (fake `claude`) | [handoff-tmux](features/handoff-tmux.md) |
| `verify.sh tmux --real` | the same with a real `claude`. Starts a billed session: ask the user first | [handoff-tmux](features/handoff-tmux.md) |
| `verify.sh inapp` | in-app mode stages a usable request and exits 3 | [handoff-inapp](features/handoff-inapp.md) |
| `verify.sh desktop` | desktop mode builds a correct link (stub opener) | [handoff-desktop](features/handoff-desktop.md) |
| `verify.sh deeplink [--open]` | what a real deep-link session sets. Needs the user at Desktop | [handoff-desktop](features/handoff-desktop.md) |
| `verify.sh relay` | list, send, last, kill | [relay](features/relay.md) |
| `verify.sh airspace` | hold and release really stop and resume the process | [airspace](features/airspace.md) |

Rules, and what is not covered: [features/README.md](features/README.md).

Exit 0 means every check passed. 1 means one failed or the run could not start. `deeplink-result` exits 2 while nothing has been recorded. 129, 130 or 143 means the run was interrupted.

On exit 1, read the failed command's file in the evidence dir before you report. If you are making the change, fix it and rerun the same drive.

## Evidence

Each drive prints `evidence: <dir>`, under `${XDG_STATE_HOME:-~/.local/state}/session-stickler-verify/`. It holds `build.txt` (commit and dirty files), `checks.txt`, and one file per command with the command line, output and exit code.

- Quote the evidence dir when you report a result.
- Say which `claude` ran: `claude-kind.txt` reads `fake` or `real`. A fake pass proves the scripts, not Claude Code's behavior.
- A `desktop` pass proves the link, not that Desktop opened. Only `deeplink-result` proves anything about a deep-link session.
- `inapp` stops at the staged request. Whether `mcp__ccd_session__start_session` accepts it is not covered; report that as not verified.

## Cleanup

Automatic on exit, also after a failure or an interrupt (not after `kill -9`): every process the run started, its private tmux server and its `/tmp/ssv.*` dir are removed, and the evidence stays. Never run `tmux kill-server` by hand: without the run's `TMUX_TMPDIR` it closes the user's own sessions. Runs do not share state, so several can run at once.
