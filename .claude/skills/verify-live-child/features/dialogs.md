# Dialogs

## Sub-features

Trust prompt, permission prompt, `/model`, "Switch model?", `/config`, `/permissions`; the normal input box.

## How to get to it (user POV)

`session-relay send <target> "<prompt>"` while the child shows one of them.

## Driving it with tests/live.sh

A real child is launched by `session-switcher`; `DO-PERMISSION` makes the stand-in ask for a `touch` command; panels are opened with their slash command. Proof: exit 5 with "nothing was sent" (the check before the paste, not the one after it); 2 s later the same dialog is still open with the same footer and no probe text on screen; a copy of the tools that knows no footer wording refuses it too; no `PROBE-` text in `api.log`, no marker file, `model` still `sonnet`. The marker and model checks alone cannot catch a broken `send` (its pasted text turns the permission Enter into feedback, and one Enter on `/model` only opens "Switch model?"), which is why the "untouched" check exists. On `/permissions` a send that checks nothing can leave the panel looking the same: the run then prints `NOT SHOWN` for it, and there only the exit code and message protect it. "Switch model?" appears only with a conversation to re-read; a run that never sees it prints `NOT SEEN`.

## Gotchas

- `--permission-mode default` is required: auto mode answers permission prompts itself.
- `/config` takes two Esc to close.
- "Switch model?" appears only once the conversation has something to re-read.
- The trust prompt highlights "No, exit", so a stray Enter quits the child.
