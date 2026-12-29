# Hand off to a tmux child

`session-switcher brief.md` starts a new Claude session in a tmux window, waits for its first turn, and prints the reply.

## Sub-features

- `reply`: the child's last message is printed, exit 0.
- `timeout`: exit 2 when `SWITCH_TIMEOUT` runs out; the child keeps running.
- `background`: a turn that leaves background work running is followed to the turn that comes after it (`SWITCH_BG_SETTLE`).

## How to get to it (user POV)

- From a terminal: `session-switcher brief.md [workdir]`.
- From any Claude session: `SWITCH_MODE=tmux session-switcher brief.md`.

## Driving it with verify.sh

Preconditions: doctor passes. For `--real`, the user has agreed to a billed session and `claude` is logged in.

- **Get a reply:** `verify.sh tmux`. `reply.txt` holds this run's token, and `relay-last.txt` shows the same reply through a second tool.
- **Get a real reply:** `verify.sh tmux --real`. Same checks; `VERIFY_CLAUDE_FLAGS` replaces the default `--model haiku`.
- **See the timeout:** `SWITCH_TIMEOUT=0 verify.sh tmux`. This drive is expected to fail its checks, and `switcher.txt` ends in `[exit 2]`.
- **Background work:** only in `tests/smoke.sh`, with the fake `claude`.

## Gotchas

- `--real` runs in the repo root, and the switcher accepts the "trust this folder" dialog there.
- The fake `claude` echoes the brief back, so its reply contains more than the token.
