# session-switcher: one entry point for tmux, Desktop and in-app sessions

## Goal

`session-switcher` picks the right way to start a Claude session for the caller, and gives each kind a tested path or an explicit error.

## Assumptions

1. A caller inside the app's Code tab has `CLAUDE_CODE_HOST_SESSION_ID` set (seen in this session: `local_…`). A Desktop deep-link session has it too (verified 2026-12-24 on WSL with a probe session), so it routes to `inapp`; `SWITCH_MODE` overrides.
2. Bash cannot call `mcp__ccd_session__start_session`. The in-app path therefore prepares the request and hands it to the agent.
3. Desktop cannot take a folder or send a prompt (already documented). Unchanged.

## Mode detection (first match wins)

| Order | Condition | Mode |
|---|---|---|
| 1 | `SWITCH_MODE=tmux\|desktop\|inapp` | that mode |
| 2 | `CLAUDE_CODE_HOST_SESSION_ID` set | `inapp` |
| 3 | `CLAUDE_CODE_ENTRYPOINT=claude-desktop` | `desktop` |
| 4 | otherwise | `tmux` |

## Paths and exit codes

| Mode | Does | Exit |
|---|---|---|
| tmux | starts child in tmux, waits for first reply | 0 reply, 2 timeout, 1 error |
| desktop | opens `claude://code/new` link, no reply | 0 |
| inapp | writes `$DIR/brief.md` and `$DIR/inapp.json`, prints the `start_session` request | 3 (handoff; agent makes the call) |
| any | missing `tmux`/`claude` in tmux mode | 1, names `SWITCH_MODE=inapp` and `desktop` as alternatives |

## Steps

1. `bin/session-switcher`: mode detection above; `inapp` branch; tmux-missing error names alternatives; help text from header.
2. `skills/session-switcher/SKILL.md`: mode table; step for exit 3 (call `mcp__ccd_session__start_session` with the prompt in `inapp.json`; reply then via `mcp__ccd_session_mgmt__get_session` / `list_events`).
3. `README.md`: usage row, env list, exit codes.
4. `tests/smoke.sh`: unset `CLAUDE_CODE_HOST_SESSION_ID` in the harness; new checks for each mode, the desktop path (stub `xdg-open`), the inapp handoff (no tmux window created), explicit override, and tmux-missing error.

## Verify

- `tests/smoke.sh` passes (existing checks unchanged, new checks added).
- Each mode exercised here: tmux with the fake `claude`; desktop with a stub opener; inapp prints the request and exits 3.
- Plugin cache untouched.

## Out of scope

- Forking a session with its context: no bash-reachable mechanism; `session-switcher` spawns from a brief only.
- Managing in-app or Desktop sessions after spawn (send, list, stop): use the `mcp__ccd_session_mgmt__*` tools. The skill lists which tool does what.
- `session-relay`, `session-airspace`, `session-cards`: unchanged.
- Commit and push: not done without the user's approval.

## Unknowns

- Which callers still reach `desktop` by detection: every app session checked so far sets `CLAUDE_CODE_HOST_SESSION_ID` and routes to `inapp`. `SWITCH_MODE=desktop` always works.
