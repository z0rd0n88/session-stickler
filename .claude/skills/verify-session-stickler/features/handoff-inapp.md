# Stage a handoff in the app's Code tab

Bash cannot start an app session, so the switcher writes the request to disk and exits 3. The agent then calls `mcp__ccd_session__start_session`.

## Sub-features

- `detect`: `CLAUDE_CODE_HOST_SESSION_ID` selects this mode, even when `CLAUDE_CODE_ENTRYPOINT=claude-desktop` is also set.
- `request`: `inapp.json` holds the workdir, brief path and prompt.

## How to get to it (user POV)

- From a session in the app's Code tab: `session-switcher brief.md`.
- From anywhere: `SWITCH_MODE=inapp session-switcher brief.md`.

## Driving it with verify.sh

Preconditions: doctor passes.

- **Stage a request:** `verify.sh inapp`. `switcher.txt` ends in `[exit 3]`; `switch.*/inapp.json` points at a brief that exists; no tmux window was started.

## Gotchas

- Exit 3 is success here.
- The drive stops before `start_session`: that call needs the user's go-ahead, so its result stays not verified.
