# Input box shapes

## Sub-features

A long draft at 80x24 and at 80x12, a long session name at 40 columns (with a short and a long draft), a draft that quotes a dialog footer, a prompt starting with `!`, bash mode and a draft typed by hand (both refused), a permission prompt that arrives over a draft (at 80 and at 34 columns), and two prompts queued behind a busy turn.

## How to get to it (user POV)

`session-relay send <target> "<prompt>"` with a long or multi-line prompt, in a small or narrow pane, or in a session renamed with `/rename`.

## Driving it with tests/live.sh

Each draft is pasted by hand, its screen saved as `<name>.screen` and the screen plus 60 lines of scrollback as `<name>.history`, then cleared with one Ctrl-C and sent with `session-relay send --wait`. Proof: the parser accepts the saved scrollback, `send` exits 0 and the stand-in's reply comes back. `!touch …` must exit 1 and leave no file behind.

## Gotchas

- A long draft takes one of three forms, and the pane decides which: it fits; it scrolls (top rule "─── ↑ N more ───"); or it grows past the top of the pane, so the top rule and the `❯` line are in the scrollback. On 2.1.356 a child started by `session-switcher` grew its box, while one started by hand at 80x24 scrolled it at 7 lines; the cause was not found. The run prints the form it saw and a `NOT SEEN` line when no draft scrolled. `tests/smoke.sh` keeps a real scrolled screen from 2.1.355.
- A long session name in a 40-column pane moves the top rule's text to column 1: ` a-very-long-session-name… ─`.
- Two Ctrl-C in a row quit Claude Code: clear a draft with one.
- `/rename` must run on an empty box, or it is appended to the draft.
- `send` pastes only into an empty box ("holding a draft" otherwise), so a person's draft is never sent with the prompt.
- On 2.1.356 a permission prompt that arrives while the box holds a draft is drawn above the box, which stays, with "Send or clear your message to answer" and no `esc to` footer. `input_box` refuses that hint. In a 34-column pane it wraps between "to" and "answer", sometimes with a blank line before the rule, so the lines above the box are joined before matching. A question menu uses the same hint. The stand-in's `DO-LATEPERM` asks 8 s late so a draft can be typed first.
- While a prompt is queued, the empty box shows the placeholder "Press up to edit queued messages" (after a no-break space). `send` counts it as empty, so a second queued send works.
