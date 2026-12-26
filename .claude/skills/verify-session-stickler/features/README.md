# session-stickler verification map

The maintained list of user-facing behavior and how to prove it. Read this, then the matching feature file.

| Feature | File | Drive |
|---|---|---|
| Hand off to a tmux child and get its reply | [handoff-tmux.md](handoff-tmux.md) | `verify.sh tmux [--real]` |
| Stage a handoff in the app's Code tab | [handoff-inapp.md](handoff-inapp.md) | `verify.sh inapp` |
| Open a pre-filled Claude Desktop session | [handoff-desktop.md](handoff-desktop.md) | `verify.sh desktop`, `verify.sh deeplink` |
| See and steer children | [relay.md](relay.md) | `verify.sh relay` |
| Hold and release children | [airspace.md](airspace.md) | `verify.sh airspace` |

Not mapped: `session-cards` (Telegram decision cards). `tests/cards-smoke.sh` covers it with a fake Telegram.

## Baseline preconditions

- `verify.sh doctor` exits 0 and names the checkout under test.
- Never drive the default tmux server or a `handoff` session: those are the user's.

## Proof and skip reporting

- Give the evidence dir and whether `claude` was real or fake.
- Report a path you could not reach as not verified, with the unmet precondition. A different path passing does not cover it.
