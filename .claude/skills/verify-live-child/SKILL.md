---
name: verify-live-child
description: Check that session-stickler still reads the real Claude Code screen correctly (dialogs, input box, busy and background status, trust prompt, and the copy in my-skills' run-job). Use when `claude --version` changes, when bin/session-relay, bin/session-switcher, lib/session_panes.py, lib/session-common.sh or tests/live.sh change, or when `session-relay send` or a STATE column looks wrong.
---

# verify-live-child

Covers only how these tools read the screen of a real `claude` child in tmux. `tests/smoke.sh` covers the rest with a fake `claude`, which can only repeat wording someone already saw. This check is where new wording shows up.

## When to run

```bash
tests/live.sh --stale   # exit 0: a run is due (it says why); exit 1: current; exit 2: run-job not found
```

On exit 2, set `RUN_JOB` (below) and ask again: the stamp covers `run-job` too, so without it every answer would be "due".

Run it when that exits 0. `verified` (next to this file) holds the version and code hash of the last passing run; a passing run rewrites it, so commit it with the change.

## Doctor

```bash
claude --version && tmux -V && python3 --version
```

No sign-in is needed. Do not set up a key: the script uses a dummy one and a local stand-in for the model API.

## Launch and drive

```bash
RUN_JOB=<my-skills checkout>/skills/big-next-job/scripts/run-job tests/live.sh
```

Takes 2 to 4 minutes, so give the Bash tool 600000 ms. `RUN_JOB` can be left out when `my-skills` is checked out beside this repo. If you cannot reach `my-skills`, say so; the run prints `NOT CHECKED` for it, does not stamp the run, and exits 3: not a pass. Never edit that repo from here.

The script builds its own world (private tmux server, throwaway `HOME` and project folders) and removes it on exit, after waiting for the child to stop writing (a `SIGKILL` skips that and leaves the tmux server and the stand-in running). It stops only what it started. Do not point it at `~/.claude` or the default tmux server. A throwaway `HOME` is not a sandbox: in a Claude cloud container the child still opens the host's own token files.

## Evidence

The run prints each saved screen beside what the parsers returned. Screens and logs stay in the `evidence:` directory it names (`LIVE_OUT=<dir>` chooses it). Quote the output in the PR, including the `NOT CHECKED` and `NOT SEEN` lines. A pass needs all of:

- `send` exits 5 on every dialog, before it pastes anything ("nothing was sent"), and the dialog is still open and untouched 2 s later
- a copy of the tools that knows no dialog wording refuses every dialog too, for having no input box
- the permission prompt's marker file is absent and the default model is unchanged
- every input box shape is accepted and sent; a `!` prompt, bash mode, a draft typed by hand and a permission prompt drawn above that draft are refused, and nothing they hold runs
- every request to the stand-in carried the dummy `x-api-key` and no `Authorization` header
- the controls pass: a copy of `send` that checks nothing is caught on the permission prompt and on `/model` (and on `/permissions` unless the run prints `NOT SHOWN` for it), and pressing the refused Enter by hand creates the marker and changes the model, so those checks can fail

## On a failure

1. Read the screen file named on the `FAIL` line, and the `FAIL` lines before it: one dialog left open makes later steps fail.
2. Decide what changed: the footer wording (`dialog_line` in `bin/session-relay`), the input box (`find_box` and `input_box` in `lib/session_panes.py`; the `.history` file holds the scrollback it reads), the status line (`parse_footer`), or the trust prompt (`bin/session-switcher`, and `run-job` in `my-skills`).
3. A new or renamed dialog, or a panel that needs another key to close, may be a fault in `tests/live.sh`, not in the tools. Say which it is.
4. **Propose** the new wording as a diff, quoting the screen line it comes from, with the matching lines in `tests/fake-bin/claude` and `tests/smoke.sh`. Do not loosen a check to make it pass, and do not apply a change to what `send` accepts without the owner's agreement.
5. After the fix, run `tests/smoke.sh` and then `tests/live.sh`.

## Features

See [`features/README.md`](features/README.md).
