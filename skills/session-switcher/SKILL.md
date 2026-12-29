---
name: session-switcher
description: Opens a new Claude Code session, hands it a brief file, and returns its first reply in tmux mode. Use when the user asks to "hand this off", "start a new session with this", or "switch sessions".
---

# Session Switcher

Hands work to a fresh Claude Code session. It picks one of three modes, first match wins: `SWITCH_MODE` if set; **inapp** when `CLAUDE_CODE_HOST_SESSION_ID` is set (you run in the app's Code tab); **desktop** when `CLAUDE_CODE_ENTRYPOINT=claude-desktop` (a Claude Desktop chat); otherwise **tmux**.

| Mode | Starts the new session by | Reply back | Exit |
|---|---|---|---|
| tmux | a tmux window running `claude` | yes, the new session's first reply | 0 reply, 2 timeout |
| desktop | opening a `claude://code/new` link | no | 0 |
| inapp | nothing: the agent calls `mcp__ccd_session__start_session` (see **In-app mode**) | no, read it with `mcp__ccd_session_mgmt__list_events` | 3 handoff |

Needs a shell and `python3`; tmux mode also needs `claude` and `tmux`, and without either it exits 1 and names the other two modes.

## Steps

1. Write the brief to a file (for example `handoff.md`). Put everything the new session needs in it; the new session shares no context with you. Start it with a heading, not a `-`. Don't point it at files in your scratchpad or task-output dirs (`/tmp/claude-<uid>/<project>/<session-uuid>/...`): `session-switcher` refuses such a brief and names each path. Copy those files somewhere durable (a gitignored dir in the repo) and point the brief there.
2. Run:

```bash
session-switcher handoff.md [workdir]
```

   Set `CLAUDE_FLAGS="--dangerously-skip-permissions"` when the new session must use tools unattended. `SWITCH_TIMEOUT` (seconds, default 180) bounds the wait; a new session that reads a long brief and starts subagents can take over two minutes. Give this Bash call a longer timeout than that (for example `timeout: 240000`); the Bash tool's default 120 s ends the call before `session-switcher` does. `CLAUDE_FLAGS` and `SWITCH_TIMEOUT` apply to tmux mode only. `SWITCH_MODE=tmux|desktop|inapp` overrides the detected mode.
3. If a line of the output starts with `asked Claude Desktop to open`, follow **Desktop mode** below and stop here. If it exits 3 with a line that starts with `in-app handoff`, follow **In-app mode** below and stop here.
4. Otherwise read the output: `launched window=sw-<id>`, `child session: <id>`, `transcript: <path>`, and the new session's last message. Relay the message to the user.
5. The new session stays open as window `sw-<id>`. Continue it with `session-relay send sw-<id> --wait "<prompt>"` (the `session-relay` skill), and close it with `session-relay kill sw-<id>`. In a terminal, `tmux attach -t handoff` also works; from Claude Desktop it does not.

## In-app mode

Bash cannot start an app session, so `session-switcher` stages the request and exits 3.

1. Read `<dir>/inapp.json` (the path is on the `request:` line). It has `workdir`, `brief` and `prompt`.
2. Load `mcp__ccd_session__start_session` and `mcp__ccd_session_mgmt__list_events` with ToolSearch if they are not loaded. If `start_session` does not exist, rerun with `SWITCH_MODE=tmux`.
3. Start the session. Write a `title` that names the task (under 60 characters) and a `background` of at least 80 characters. Then pick by who wants it:
   - **The user asked for the session to start now:** call `start_session` once with `initiation: "user_asked"`, the `title`, the file's `prompt` and the `background`.
   - **The user named the task, but did not ask for it to start now:** call it with `initiation: "offer"` and the `title` only, as the only tool call in that message. It waits for the user. An offer card cannot carry a folder: `start_session` refuses `cwd`, `host`, `environment` and `preset` on an offer, so it always opens in the current project. To start in another folder, use `initiation: "user_asked"` with `cwd` instead. If they pick New session, follow the result: call `start_session` again with the `proposal_id` it gives, the file's `prompt` and the `background`. If they pick Do it here, carry out the brief yourself.
   - **It is your own idea:** call it with `initiation: "own_initiative"`, the `title`, `prompt` and `background`. The user gets a card, and nothing runs until they start it.

   Whichever you pick, the folder must match the prompt, which says `Work in <workdir>`:
   - `workdir` is the folder this session works in: pass `use_worktree: false`. If the work should end in its own branch or PR, or the call refuses `false` (for example "its worktree can't be shared"), pass `use_worktree: true` and remove the prompt's `Work in ...` sentence. With `true`, if the work builds on this session's branch, pass `source_branch` with that branch: a new worktree starts from the base branch, without uncommitted edits (commit them first if the user agrees).
   - `workdir` is any other folder: pass it as `cwd` with `use_worktree: false`. `cwd` works only with `user_asked`, so if the user has not asked for the session, ask them in chat first.

   If the app refuses the start and its message names a fix you can make, make it and call again. For a symlinked folder, pass the real folder it names as `cwd` and use that folder in the prompt's `Work in ...`.

   If only the user can unblock it, tell them the app's reason, what unblocks it, and that `SWITCH_MODE=tmux` can go ahead without the app if they agree (in a folder Claude has never opened, tmux waits at a trust dialog too, see **Limits**). Then end your turn. Known cases:
   - **The folder "has not been opened and trusted in this app yet":** the user opens that exact path once from New session and accepts the trust prompt if one appears. Opening a symlink to it does not count. Once they say it is open, make the same call again.
   - **"The user is working over Remote Control", and another session started or forked this one:** the user starts it in the desktop app with the file's `prompt`, or pastes this into a session they opened themselves: `Use the session-switcher skill to hand off <brief> with workdir <workdir>. Start it now.` Fill in both paths.
4. Once the session has started, keep its session id and give the user a link they can click: `[<title>](#<session id>)`. Then end your turn: for a session you started, the app normally continues you with a note when its turn ends. If the user started it from a card, or no note came, read the reply when the user asks (`mcp__ccd_session_mgmt__list_sessions` has the id of a session started from a card). The reply does not come back through bash: read it with `mcp__ccd_session_mgmt__list_events` and that id; `get_session` returns metadata only. Continue the session with `SendMessage` to that id.
5. The staged brief is in a temporary dir that a restart clears. If the session starts after one, run `session-switcher` again.
6. `session-relay` and `session-airspace` do not see in-app sessions.

## Desktop mode

`session-switcher` copies the brief to `<dir>/brief.md` and opens a `claude://code/new` link that pre-fills a prompt: work in `<workdir>`, read that brief. Desktop does not take the folder from the link and does not send the prompt.

- Tell the user: in Desktop, pick an environment that can reach `<workdir>`, then press Enter.
- No session id or reply comes back. Tell the user to continue in Desktop.
- If no window appears, give the user the link `session-switcher` printed.
- When you need the reply back, rerun with `SWITCH_MODE=tmux`.
- There is no tmux window, so `session-relay` and `session-airspace` cannot see or steer it.

## What the new session sees (tmux mode)

- argv: `claude --settings <dir>/settings.json '<brief>'`, started by a shell that stays as its parent (`env -u ... claude ...; :`), so `session-airspace` can hold it.
- env: `SWITCH_ID`, `SWITCH_DIR`, `SWITCH_PARENT` (your session id). `CLAUDECODE`, `CLAUDE_CODE_SESSION_ID`, `CLAUDE_CODE_HOST_SESSION_ID` and `CLAUDE_CODE_ENTRYPOINT` are removed.
- Its `Stop` event (`session_id`, `transcript_path`, `last_assistant_message`) is written to `$SWITCH_DIR/done.json`.

## Limits (tmux mode)

- One brief in, first reply out. For a running conversation, use `session-relay`.
- `Stop` fires every turn; `done.json` holds the latest one. If the first turn ends with work still running in the background (a shell, a monitor or a subagent), `session-switcher` says so and keeps waiting (within `SWITCH_TIMEOUT`) for the turn Claude starts when that work finishes, and prints that reply. If it is still working when time is up, it prints the reply so far with a note and exits 2. Once background work was seen, the reply is taken only after `SWITCH_BG_SETTLE` quiet seconds (10), since Claude starts its follow-up turn about a second after the work ends.
- The brief is a command-line argument, readable from `/proc` by any process of the same user. For secrets, put a file path in the brief instead of the secret.
- A folder the new session has never opened shows Claude's trust dialog. `session-switcher` answers it only when the workdir is the parent's own directory; otherwise it times out and someone must answer it in a terminal (`tmux attach -t handoff`).
- A warning before launch means RAM is already at `SWITCH_RAM_WARN` percent (default 85) or more; check `session-airspace status` before adding sessions.
- Exit 1 with a list of paths means the brief points into a session's temporary dirs; copy the files and rerun (or `SWITCH_ALLOW_TEMP=1` to launch anyway).
- Exit 2 means timeout; the new session is still running. Check it with `session-relay read sw-<id>`, and get the reply later with `session-relay last sw-<id>`.
