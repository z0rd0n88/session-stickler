# Screen readings

All are driven by one run of `tests/live.sh`.

| Feature | What reads the screen |
|---|---|
| [Dialogs](dialogs.md) | `session-relay send`, `session-switcher` |
| [Input box shapes](input-box.md) | `session-relay send` |
| [Busy and background](busy-and-background.md) | `session-relay list` and `send --wait` |
| [run-job's copy](run-job-copy.md) | `my-skills`, `big-next-job/scripts/run-job` |
