# Busy and background

## Sub-features

A turn running (`esc to interrupt`), a background shell (`· 1 shell ·`), a subagent (its row under `● main`).

## How to get to it (user POV)

The STATE column of `session-relay list`, and `send --wait`.

## Driving it with tests/live.sh

`DO-SLOW`, `DO-SHELL` and `DO-SUBAGENT`. Proof: the saved screen, the `busy work rows` triple, and the STATE `working` or `background`.

## Gotchas

- With a subagent the count reads "2 background tasks" for one row; the check asserts the row.
- Each step waits for `idle` before the next, or the follow-up turn lands on the next screen.
