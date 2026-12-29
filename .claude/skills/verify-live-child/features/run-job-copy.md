# run-job's copy

## Sub-features

The status-line snippet in `bg_status`, and the `Yes, I trust this folder` match.

## How to get to it (user POV)

`run-job` in `z0rd0n88/my-skills` watches its own children the same way.

## Driving it with tests/live.sh

The snippet and the trust string are extracted from the file at `RUN_JOB` and run over every saved screen. Proof: the same triple as `session_panes.py`.

## Gotchas

- The extraction expects the snippet right after `capture-pane`; if `run-job` moves it, the run prints `NOT CHECKED`, which is not a pass.
- Read only. A difference is reported, and fixed in `my-skills` separately.
