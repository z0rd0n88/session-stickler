# See and steer children

`session-relay` lists running children, sends prompts to them, and reads their replies without `tmux attach`.

## Sub-features

- `list`: one line per child.
- `send --wait`: types a prompt and returns the reply to that prompt.
- `last`: the latest full reply.
- `read`: the child's screen.
- `kill`: closes the window.

## How to get to it (user POV)

- `session-relay <command>` from a terminal or a Claude session; `session-switcher` prints the exact follow-up command.

## Driving it with verify.sh

Preconditions: doctor passes.

- **Send and read back:** `verify.sh relay`. `send.txt` and `last.txt` both hold `echo: second message`.
- **Kill:** same run; the window is gone from the private tmux server.

## Gotchas

- `send` exits 5 when the child shows a dialog, 3 when it is held, and 2 on a `--wait` timeout. The `relay` drive does not exercise these.
