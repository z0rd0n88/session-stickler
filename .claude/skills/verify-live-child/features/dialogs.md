# Dialogs

## Sub-features

Trust prompt, permission prompt, `/model`, "Switch model?", `/config`, `/permissions`; the normal input box.

## How to get to it (user POV)

`session-relay send <target> "<prompt>"` while the child shows one of them.

## Driving it with tests/live.sh

A real child is launched by `session-switcher`; `DO-PERMISSION` makes the stand-in ask for a `touch` command; panels are opened with their slash command. Proof: exit 5 with "nothing was sent" (the check before the paste, not the one after it), no `PROBE-` text in `api.log`, no marker file, `model` still `sonnet`.

## Gotchas

- `--permission-mode default` is required: auto mode answers permission prompts itself.
- `/config` takes two Esc to close.
- "Switch model?" appears only once the conversation has something to re-read.
- The trust prompt highlights "No, exit", so a stray Enter quits the child.
