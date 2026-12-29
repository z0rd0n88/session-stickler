# Open a pre-filled Claude Desktop session

Desktop mode opens a `claude://code/new` link. Desktop fills in the prompt; the user picks the environment and presses Enter. No reply comes back.

## Sub-features

- `link`: the link decodes to a prompt that names the workdir and a readable brief.
- `deeplink-env`: which mode a session started by that link would itself pick.

## How to get to it (user POV)

- From a Claude Desktop chat (`CLAUDE_CODE_ENTRYPOINT=claude-desktop`, no host session id): `session-switcher brief.md`.
- From anywhere: `SWITCH_MODE=desktop session-switcher brief.md`.

## Driving it with verify.sh

Preconditions: doctor passes. For `deeplink`, the user is at the machine running Claude Desktop.

- **Check the link:** `verify.sh desktop`. `opened-link.txt` holds the link the opener was given.
- **Stage the probe:** `verify.sh deeplink` prints the link; `verify.sh deeplink --open` opens it for real. Have the user run `--open`.
- **Send it:** the user picks the WSL environment and presses Enter. That session runs `verify.sh record <evidence-dir>`.
- **Read the answer:** `verify.sh deeplink-result <evidence-dir>` prints both variables and the mode they lead to. Exit 2 means nothing was recorded yet; exit 1 means there is no such folder.

## Gotchas

- Do not run `verify.sh record` yourself: it records your session's variables, not the deep-link session's.
- On WSL, `--open` starts the Windows program `rundll32.exe`. It prints nothing and exits 0 even if no window appears, so ask the user what opened.
- Seen on WSL, 2026-12-24: a deep-link session had `CLAUDE_CODE_HOST_SESSION_ID` and `CLAUDE_CODE_ENTRYPOINT=claude-desktop` set, so it routes to `inapp`.
