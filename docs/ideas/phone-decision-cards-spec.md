# Spec — Phone Decision Cards

Status: **under revision, not ready to build.** An adversarial review found 31 issues; the fixes and the user's five decisions on them are listed in [`phone-decision-cards-spec-review.md`](phone-decision-cards-spec-review.md) and are not yet applied to the text below. Blueprint approved by the user on 2026-12-01. Settled intent: [`phone-decision-cards.md`](phone-decision-cards.md). Probe scripts and how to re-run them: [`phone-decision-cards-probe/`](phone-decision-cards-probe/README.md).

## 1. Executive Summary

Every Claude Code session on this machine, in the Desktop app or in background tmux, sends a Telegram card when it is blocked on the user: a question (buttons or a typed reply) or a permission prompt (Approve or Deny). The answer goes back into that session through the same hook that sent the card, and the dialog at the desk stays usable, so whichever answers first wins. After 30 minutes with no answer the session goes unattended: it decides questions itself, denies permissions, logs each decision, and the job is not complete until the user has reviewed them.

It is one new tool in this repo, `session-cards`, in Python standard library only, plus hook entries in the user's `settings.json`. A `PermissionRequest` hook waits for the answer. A small on-demand broker program is the only process that talks to Telegram.

## 2. Problem & Goals

**Problem.** A session that asks a question or needs a permission stops until someone looks at it. Background children are worse: `session-relay send` refuses to touch a child that shows a dialog and tells the user to answer it in a terminal (`bin/session-relay:127-131`, `README.md:217`). Desktop sessions are not in tmux at all, so nothing in this repo can reach them (`bin/session-switcher:65-71`).

**Goals**

- G1: a blocked session reaches the user's phone within 10 seconds, and a tap or reply unblocks it.
- G2: the desk dialog keeps working; first answer wins, phone or desk.
- G3: an unanswered session keeps going safely and leaves a reviewable record.
- G4: a job is reported complete only after the user has reviewed every unattended decision.
- G5: fewer permission prompts reach the user at all (ask early, front-loaded approvals).

**Non-goals**

- Group chats, voice, an "I'm away" summary, stuck-session watching, finished or failed pings (intent doc, line 17).
- `ExitPlanMode` plan approvals and MCP elicitation dialogs: no card; they stay desk-only.
- Prompts that auto mode's classifier blocks without asking: no prompt exists, so no card.
- A `session-relay list` state for "waiting on a card", and any change to `session-switcher`'s wait loop.
- Running the `fewer-permission-prompts` skill and turning on auto mode. Both are one-off user actions (intent doc, lines 21-22); `permissions.defaultMode` is already `auto` in the user's `~/.claude/settings.json`.
- Any code from icons8/hub, and any use of `bypassPermissions` or `--dangerously-skip-permissions`.

**Success metrics**

- Every acceptance criterion in §7 passes, including the three live checks (AC-1.4, AC-4.5, AC-6.5).
- `tests/cards-smoke.sh` and the existing `tests/smoke.sh` both end with `0 failed`.

## 3. Users & Context

One user, one WSL2 machine, many sessions. Two hosts run the same engine:

- **Desktop.** The app starts `~/.claude/remote/ccd-cli/<version>` with `--output-format stream-json --input-format stream-json --permission-prompt-tool=stdio --setting-sources=user,project,local` and its own `--settings <json>` (read from this session's `/proc/<pid>/cmdline`, 2026-12-01). User-level hooks run there: this spec's own research session had its `Read` and `Bash` calls blocked by hooks from `~/.claude/settings.json`.
- **tmux children.** `session-switcher` starts `claude --settings <dir>/settings.json '<brief>'` in a tmux window with `SWITCH_ID`, `SWITCH_DIR` and `SWITCH_PARENT` in its environment (`bin/session-switcher:100-102`). big-next-job's run-job and blast-off start children the same way (`lib/session_panes.py:4-9`). A blast-off child carries `JOB_DIR` (`lib/session_panes.py:273`) and is closed by its runner when its turn ends (`README.md:115`).

The user's `~/.claude/settings.json` already registers a `PermissionRequest` hook with matcher `*` (an Orca agent hook, timeout 10). Several hooks on one event run side by side.

## 4. Requirements

### Terminology

| Term | Meaning |
|---|---|
| desk | The Claude Code UI the session runs in: the Desktop app window or the tmux pane. |
| request | One blocked tool call seen by one `PermissionRequest` hook run. |
| card | One Telegram message with buttons. A request with N questions has N cards; a permission request has one. |
| broker | The on-demand program that sends, reads and edits Telegram messages. |
| wait window | How long a request waits for an answer. Default 30 minutes. |
| attended / unattended | Session modes. A session starts attended. |
| decision | One logged choice made while unattended. |

### Functional

Question cards

- FR-1: The system MUST send one question card per question to the configured Telegram chat when a session with cards enabled reaches an `AskUserQuestion` prompt.
- FR-2: A tap on an option button MUST answer that question in the session with the option's label.
- FR-3: A text reply to a question card MUST answer that question with the reply's text, word for word.
- FR-4: For a multi-select question, taps MUST toggle options and a Done button MUST submit the ticked labels joined with `", "` in option order.
- FR-5: A request with several questions MUST be answered only when every question has an answer.

Permission cards

- FR-6: The system MUST send one permission card with Approve and Deny buttons for every other permission prompt, and a tap MUST decide it.

Desk and safety

- FR-7: The desk dialog MUST stay usable while a card waits. When the desk answers first, the card MUST be closed and marked `Answered at the desk`.
- FR-8: A tap or reply on a closed card MUST NOT change any decision; the user sees `This card is closed.`
- FR-9: The broker MUST act only on updates whose chat id equals the configured `chat_id`.
- FR-10: On any failure (no config, no token, Telegram unreachable, an exception in the hook) the hook MUST exit 0 with empty stdout, so the desk dialog behaves as if the hook did not exist. It MUST NOT approve anything on failure.
- FR-24: A card MUST contain only: the session label, the question header, text, option labels and descriptions; or for a permission card the tool name and a summary of at most 300 characters. It MUST NOT contain transcript text, file contents, the full working-directory path or environment values.
- FR-25: Only the broker MUST talk to Telegram at run time. At most one broker runs. Any waiting hook MUST start one when none runs, and the broker MUST exit after 60 idle seconds.
- FR-29: When a session ends or its hook dies while a card waits, the card MUST be closed and marked `Session ended`.
- FR-30: The hook MUST send no card for `ExitPlanMode`.

Unattended mode

- FR-11: The wait window MUST default to 30 minutes and be configurable from 1 to 45 minutes.
- FR-12: When a question request gets no answer in the wait window, the session MUST become unattended, the hook MUST tell Claude to decide for itself and record the choice, and a decision MUST be logged.
- FR-13: When a permission request gets no answer in the wait window, the session MUST become unattended, the permission MUST be denied, and a decision MUST be logged.
- FR-14: While a session is unattended, each new question or permission request MUST be decided at once (FR-12 and FR-13 behaviour without waiting), logged, and announced by a notice card.
- FR-15: A session MUST return to attended when the user taps `Wait for me again` on a notice card, answers any of its questions, or submits a prompt at the desk.
- FR-16: `session-cards decided <decision_id> <choice> <why>` MUST record Claude's choice and reason on a decision.
- FR-27: `session-cards status` SHOULD print the wait window, whether the broker runs, pending requests, and each known session's mode and unreviewed count.

Review

- FR-17: When a session with unreviewed decisions tries to stop, the `Stop` hook MUST block the stop once and tell Claude to walk the user through each decision.
- FR-18: A review question MUST never be decided automatically. With no answer in the wait window, Claude MUST be told to stop and report the job as not complete.
- FR-19: An answer to a review question, from phone or desk, MUST mark that decision `accepted` or `redo`.
- FR-20: While unreviewed decisions exist, each user prompt in that session, and each session start in the same folder, MUST add a reminder to Claude's context.

Ask early and approvals

- FR-21: At session start with cards enabled, the hook MUST add the ask-early block (§5, `B-START`) to Claude's context.
- FR-22: The prefixes the user ticks in an `Approvals` question MUST be recorded for that session, and a later `Bash` permission request for one plain command that starts with a recorded prefix MUST be approved without a card and logged.
- FR-23: The hook MUST NOT auto-approve a command that contains a shell operator, substitution or line break, or any tool other than `Bash`.

Fleet and setup

- FR-26: The session label MUST show the folder name, plus the window name for a `session-switcher` child or the job name for a blast-off child.
- FR-28: `session-cards setup` MUST verify the token, discover the chat id, write the config, and print the `settings.json` snippet.
- FR-31: `session-relay send`'s refusal for a child that shows a dialog SHOULD mention the Telegram card.

### Interdependencies

- FR-14 applies to request kinds `question`, `approvals` and `permission` only. Kind `review` always waits (FR-18).
- The built-in and session approvals (FR-22) are checked before the attended/unattended branch, so an unattended session can still run `session-cards decided`.
- A request is kind `review` only when every question in the call is a review question, and kind `approvals` only when every question has the header `Approvals`. A mixed call is kind `question`.
- A deny produced by FR-12, FR-13 or FR-18 never runs the tool, so `PostToolUse` does not fire for it (V-10). Review marking and approvals recording therefore happen only on real user answers.

### Non-functional

- NFR-1: A new request is sent to Telegram within 3 seconds of the hook starting, measured in `tests/cards-smoke.sh` as the gap between hook start and the fake server's `sendMessage` record.
- NFR-2: A tap reaches the hook's stdout within 3 seconds, measured the same way from the injected tap.
- NFR-3: The broker sends at most one message per 1.05 seconds (Telegram FAQ: "In a single chat, avoid sending more than one message per second"), measured from the fake server's call timestamps.
- NFR-4: The state directory is mode 0700 and every file in it 0600, checked with `stat -c %a`.

### Global constraints

- GC-1: `python3 >= 3.10`, standard library only. No pip packages. (This box has Python 3.12.3.)
- GC-2: No `bypassPermissions`, no `--dangerously-skip-permissions`, no code from icons8/hub.
- GC-3: The hook writes at most one JSON object to stdout and nothing else. Every error path exits 0 with empty stdout.
- GC-4: The bot token is read only by the broker and `setup`. It never appears in a log, in argv, or in the state directory.
- GC-5: Telegram messages are plain text (no `parse_mode`), at most 4096 characters. `callback_data` is at most 64 bytes.
- GC-6: The `PermissionRequest` hook entry uses `"timeout": 3000`. The wait window never exceeds 2700 seconds.
- GC-7: Tests need no Claude account and no network. `tests/cards-smoke.sh` follows the `ok`/`bad` pattern of `tests/smoke.sh:17-20` and ends with `<n> passed, <m> failed`.
- GC-8: Bash entry scripts use `set -euo pipefail` and resolve `LIB` the way `bin/session-relay:35` does.

`tests/cards-smoke.sh` carries a `constraints` group that checks GC-1 (every `import` in `lib/cards_*.py` and `lib/session_cards.py` is in `sys.stdlib_module_names`), GC-2 (`grep -rn "bypassPermissions\|dangerously-skip-permissions" bin/session-cards lib/cards_*.py lib/session_cards.py` finds nothing), GC-4 (the test token string appears in no file under the state directory), GC-8 (`bin/session-cards` contains `set -euo pipefail`) and NFR-4. The script reaches only `127.0.0.1` (GC-7). Each phase restates the group as its last criterion.

## 5. Architecture & Design

### Verified facts

Tested on 2026-12-01 with the scripts in [`phone-decision-cards-probe/`](phone-decision-cards-probe/README.md). "Desktop-style host" is `ccd-cli` 2.1.330 started with Desktop's own flags and a script standing in for the app window. "TUI" is `claude` 2.1.332 in tmux.

| # | Fact | Evidence |
|---|---|---|
| V-1 | A `PermissionRequest` hook fires for `AskUserQuestion`, in default, auto and bypass modes. | Scenarios `ask_hook_wins`; `tui_probe.sh` (auto mode, and `--dangerously-skip-permissions`) |
| V-2 | Returning `decision.behavior: "allow"` with `updatedInput` = the input plus `answers: {<question text>: <answer>}` answers the question. An answer that is not an option label is accepted as free text. | `ask_hook_wins`, `ask_free_text` |
| V-3 | The engine sends the dialog to the host before the hook finishes, on both hosts. The dialog was on the TUI screen for the whole 15 s the hook waited. | `perm_hook_wins` (request at 3.49 s, hook start 3.53 s), `tui_probe.sh` |
| V-4 | Hook answers first: the engine sends `control_cancel_request` to the host and uses the hook's answer. The TUI closes its dialog and shows `Allowed by PermissionRequest hook`. | `perm_hook_wins`, `ask_hook_wins`, `tui_probe.sh` |
| V-5 | Desk answers first: the desk's answer is used. The hook is not signalled until the session exits. | `perm_desk_wins`, `ask_desk_wins` |
| V-6 | A hook that prints `allow` after the desk denied has no effect; the command did not run. | `perm_late_hook_allow` |
| V-7 | A hook with `"timeout": 3000` waited 662 s and 1905 s and its answer was still used. | `ask_long`, `ask_very_long` |
| V-8 | A hook killed by its `timeout` leaves the dialog open; the desk answer still works. | `ask_hook_timeout` |
| V-9 | `decision.behavior: "deny"` with a `message` on `AskUserQuestion` returns the message to Claude as the tool error, and Claude chose an option itself. | `ask_hook_denies` |
| V-10 | `PostToolUse` fires for an answered `AskUserQuestion` (desk or hook) with `tool_response.answers`. It does not fire after a deny. A desk deny of `Bash` fires no `PostToolUse`, `PostToolUseFailure`, `PermissionDenied` or `Notification` hook on the Desktop-style host. | `ask_desk_wins`, `ask_free_text`, `ask_hook_denies`, `perm_desk_wins` |
| V-11 | The transcript gains a `tool_result` line for the tool call about 0.3 s after the desk answers, for allow and deny. The assistant line holding the `tool_use` block is written before it. | `perm_desk_wins`, transcript dump of `grant_via_question` |
| V-12 | `PermissionRequest` input has `session_id`, `transcript_path`, `cwd`, `permission_mode`, `tool_name`, `tool_input` and no `tool_use_id`. The hook's environment has `CLAUDE_CODE_SESSION_ID` and `CLAUDE_PROJECT_DIR`. | Any scenario's hook log |
| V-13 | In auto mode a `permissions.ask` rule still raises `PermissionRequest`, and a hook deny is honoured. A call the classifier allows raises none. | `auto_ask_rule`, `auto_plain` |
| V-14 | `updatedPermissions` (`addRules`, `Bash`, `touch:*`, destination `session`) returned on an `AskUserQuestion` request did not stop the next `touch` from prompting. | `grant_via_question` (one attempt) |
| V-15 | Subagent transcripts live at `<dirname(transcript_path)>/<session_id>/subagents/agent-<agent_id>.jsonl`. | `ls` of this session's project dir |

From the docs, fetched 2026-12-01:

| # | Fact | Source |
|---|---|---|
| D-1 | "For a call that reaches a `--permission-prompt-tool` or the Agent SDK's `canUseTool` callback, the hooks run alongside your host, and whichever decides first applies." | code.claude.com/docs/en/hooks |
| D-2 | Hook `timeout` is in seconds; default 600 for `command` hooks. No maximum is documented. | same |
| D-3 | "Hook entries merge across settings levels rather than replacing each other." | same |
| D-4 | `Stop`: `{"decision": "block", "reason": "..."}` prevents stopping; `stop_hook_active` is true when Claude is already continuing because of a stop hook. | same |
| D-5 | Multi-select answers: "pass an array of labels or join them with `", "`". | code.claude.com/docs/en/agent-sdk/user-input |
| D-6 | Bot API 10.5. `getUpdates`: "An update is considered confirmed as soon as getUpdates is called with an offset higher than its update_id"; updates "will not be kept longer than 24 hours"; "will not work if an outgoing webhook is set up". | core.telegram.org/bots/api |
| D-7 | `sendMessage` text is "1-4096 characters"; `callback_data` is "1-64 bytes"; after a tap "Telegram clients will display a progress bar until you call answerCallbackQuery". | same |

Not verified: that the real Desktop window closes its dialog on `control_cancel_request` (AC-1.4 checks it), and anything live against Telegram, which needs a bot token only the user can create.

### Component map

```
Claude Code session (Desktop or tmux)
  │ PermissionRequest / PostToolUse / Stop / UserPromptSubmit / SessionStart  (stdin JSON)
  ▼
bin/session-cards hook  ──►  lib/session_cards.py        (one short-lived process per hook event)
  │  writes requests/<id>.json, closed/<id>.json          reads answers/<id>.json
  ▼
state dir  ~/.local/state/session-cards/                  (files, one writer per file)
  ▲  reads requests/, closed/        writes sent/, answers/, sessions/<sid>/attended.json
  │
lib/cards_broker.py   (at most one, detached, started by any waiting hook, exits when idle)
  │ HTTPS: sendMessage, getUpdates, answerCallbackQuery, editMessageText
  ▼
Telegram Bot API  ◄──►  the user's phone
```

The hook never calls Telegram. The broker never prints to a session. They meet only in the state directory.

### Configuration

`~/.config/session-cards/config.json` (path override: `$CARDS_CONFIG`):

| Key | Type | Constraint | Default |
|---|---|---|---|
| `enabled` | bool | `false` turns every hook into a no-op | `true` |
| `chat_id` | int | required; the private chat `setup` found | none |
| `wait_minutes` | int | 1 to 45; a value outside the range is clamped | `30` |
| `token_file` | str | file holding a line `TELEGRAM_BOT_TOKEN=<token>` | `~/.config/secrets/telegram.env` |

Environment: `SESSION_CARDS=off` disables cards for one process tree. Test-only overrides: `CARDS_STATE_DIR`, `CARDS_API_BASE` (default `https://api.telegram.org`), `CARDS_WAIT_SECONDS` (replaces `wait_minutes * 60`), `CARDS_IDLE_SECONDS` (default 60).

### State directory

`${XDG_STATE_HOME:-$HOME/.local/state}/session-cards/`, mode 0700. It is not under `$XDG_RUNTIME_DIR` because decisions must survive a reboot. Every JSON file is written whole to a temp name and renamed. Each has one writer, with two exceptions: `attended.json` (several writers, last write wins, which is right for a timestamp) and the decision log (appended under `flock`).

| Path | Writer | Content |
|---|---|---|
| `requests/<request_id>.json` | hook, once | request record (below) |
| `sent/<request_id>.json` | broker | `{"message_ids": [int, ...]}`, one per card |
| `answers/<request_id>.json` | broker | `{"values": [...], "at": float}`, one value per card |
| `closed/<request_id>.json` | hook | `{"reason": "phone" \| "desk" \| "timeout" \| "session-ended", "at": float}` |
| `sessions/<session_id>/unattended.json` | hook | `{"at": float}` |
| `sessions/<session_id>/attended.json` | broker, or the `UserPromptSubmit` / `PostToolUse` handler | `{"at": float}` |
| `sessions/<session_id>/approvals.json` | `PostToolUse` handler | `{"prefixes": [str, ...]}` |
| `sessions/<session_id>/auto-approved.jsonl` | hook | one line per auto-approval: `{"at", "command", "prefix"}` |
| `decisions/<session_id>.jsonl` | hook and CLI, append under `flock` | decision events (below) |
| `offset` | broker | next `getUpdates` offset, as text |
| `broker.lock` | broker | held with `flock` for the broker's life; holds its pid |
| `broker.log`, `hook-errors.log` | broker, hook | diagnostics; never the token |

A session is **unattended** when `unattended.json` exists and `attended.json` is missing or has a smaller `at`.

Request record:

| Field | Type | Values |
|---|---|---|
| `id` | str | `r-` + 8 hex digits |
| `kind` | str | `question`, `review`, `approvals`, `permission`, `notice` |
| `session_id` | str | from the hook input |
| `label` | str | session label |
| `created`, `deadline` | float | epoch seconds; for `notice`, `deadline == created` |
| `hook_pid` | int or null | pid of the waiting hook; null for `notice` |
| `hook_start` | str or null | field 22 of `/proc/<hook_pid>/stat`, the pid-reuse guard `session-airspace` uses for its held list (`bin/session-airspace:28`) |
| `cards` | list | card objects |

Card object: `text` (str, at most 4096 chars), `mode` (`choice`: one tap completes the card; `multi`: taps toggle, `done` completes; `notice`: never completes), `accepts_text` (bool), `buttons` (list of `{"key": str, "text": str up to 40 chars, "value": str}`). The broker sends `callback_data = "<request_id>:<card index>:<key>"` (at most 20 bytes). Keys: `"0"` to `"3"` for options, `done` for multi-select, `a` and `d` for a permission card, `b` for a notice card.

Answer values: a `choice` card's value is the tapped button's `value` or the reply text; a `multi` card's value is the list of ticked `value`s in option order, or the reply text.

Decision events, one JSON object per line: `{"event": "created", "id": "d-<8 hex>", "at", "session_id", "cwd", "kind": "question" | "permission", "prompt", "options": [str], "choice": str | null}`, `{"event": "decided", "id", "at", "choice", "why"}`, `{"event": "reviewed", "id", "at", "verdict": "accept" | "redo", "note"}`. Folded status:

| Status | Meaning |
|---|---|
| `open` | a question Claude was told to decide; no choice recorded yet |
| `decided` | choice recorded, not reviewed. A permission denial starts here with choice `denied` |
| `accepted` | the user answered Accept |
| `redo` | the user answered anything else; `note` holds the answer |

`open` and `decided` are **unreviewed**.

### The `PermissionRequest` handler

Input fields used: `session_id`, `transcript_path`, `cwd`, `tool_name`, `tool_input`, and `agent_id` when present. Steps, in order:

1. `load_config()` returns `None` → exit 0, no output.
2. `tool_name == "ExitPlanMode"` → exit 0, no output.
3. `tool_name == "Bash"` and `approved_prefix(session_id, tool_input["command"])` is not `None` → print `allow`, append to `auto-approved.jsonl`, exit.
4. Pick the kind. `AskUserQuestion`: `review` if every question has header `Review` and text matching `^\[(d-[0-9a-f]{8})\]`; `approvals` if every question has header `Approvals`; else `question`. Any other tool: `permission`.
5. If the session is unattended and the kind is not `review`: log the decision (not for `approvals`), write a `notice` request, start the broker, print the deny for that kind, exit.
6. Otherwise write the request, start the broker, and loop every 0.5 s until one of:
   - `answers/<id>.json` exists → write `closed` reason `phone`, print the decision.
   - **Desk answered** → write `closed` reason `desk`, exit 0 with no output. Detection: find the `tool_use_id` by scanning the transcript for the last `assistant` line with a `tool_use` block whose `name` equals `tool_name` and whose `input` equals `tool_input`; the desk has answered when a later line holds a `tool_result` block with that `tool_use_id`. The transcript is `transcript_path`, or `<dirname(transcript_path)>/<session_id>/subagents/agent-<agent_id>.jsonl` when the input has `agent_id`. If no matching `tool_use` is found within 15 s, write one line to `hook-errors.log` and keep waiting without desk detection.
   - Deadline reached → set the session unattended (not for `review`), log the decision (kinds `question` and `permission`), write `closed` reason `timeout`, print the deny for that kind.
   - `os.getppid()` differs from its value at start, or SIGTERM / SIGHUP / SIGINT arrives → write `closed` reason `session-ended`, exit 0 with no output.
   - Every 5 s: start the broker again if `broker.lock` is free.
7. Any uncaught exception → append the traceback to `hook-errors.log`, exit 0 with no output.

Outputs (all inside `{"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": ...}}`):

| Case | `decision` |
|---|---|
| question answered | `{"behavior": "allow", "updatedInput": {...tool_input, "answers": {<question text>: <value>}}}`; a list value is joined with `", "` |
| permission approved, or auto-approved | `{"behavior": "allow"}` |
| permission denied on the phone | `{"behavior": "deny", "message": "Denied by the user on their phone."}` |
| automatic decision | `{"behavior": "deny", "message": <M-QUESTION, M-PERMISSION, M-APPROVALS or M-REVIEW>}` |

### Fixed texts

`<cli>` is the absolute path of `bin/session-cards`. `<N>` is the wait window in minutes. `<lead>` is `No answer from the user after <N> minutes.` at a deadline and `The user is away and this session is unattended.` for an at-once decision.

- **M-QUESTION**: `<lead> Decide this yourself using your best judgment, then record it by running: <cli> decided <decision_id> "<what you chose>" "<why>". Then continue the job. The user reviews every unattended decision before the job counts as complete.`
- **M-PERMISSION**: `<lead> This was denied as the safe default (logged as <decision_id>). Do not retry it and do not work around it. Continue with the parts of the job that do not need it.`
- **M-APPROVALS**: `<lead> Nothing was pre-approved. Continue; each risky action will be asked on its own.`
- **M-REVIEW**: `No answer to the review. End your turn now and make the last line of your reply exactly: JOB NOT COMPLETE: unattended decisions await review.`
- **R-STOP** (the `Stop` block reason): `<n> unattended decision(s) await the user's review, so this job is not complete. Run "<cli> decisions --unreviewed" to list them. For each one, ask the user with AskUserQuestion: header "Review", question text starting with the decision id in square brackets (for example "[d-1a2b3c4d] I chose Red because it matches the logo. Accept?"), and the two options "Accept" and "Redo". On Redo, redo that work the way the user's answer says. If a review question gets no answer, end your turn with the last line exactly: JOB NOT COMPLETE: unattended decisions await review.`
- **R-PROMPT** (`UserPromptSubmit`): `Phone cards: <n> unattended decision(s) in this session await the user's review. Run "<cli> decisions --unreviewed" and ask the user about each one before other work: AskUserQuestion, header "Review", question starting with [<decision id>], options Accept and Redo.`
- **R-START** (`SessionStart`): the same sentence with `in this session` replaced by `from other sessions in this folder` and the command `<cli> decisions --cwd "<cwd>" --unreviewed`.
- **B-START** (`SessionStart`, always when enabled):

  ```
  PHONE CARDS ACTIVE. Your questions and permission prompts reach the user's phone, and the user may be away.
  1. At the start of a job, ask every question you can foresee with AskUserQuestion before you start work. Ask a later question the moment it comes up, never saved for the end.
  2. If the job will need risky commands (push, install, delete), ask one AskUserQuestion with header "Approvals" and multiSelect true. Each option label is a command prefix such as "git push". With only one prefix, add the option "None".
  3. If an answer tells you to decide yourself, decide, run the "decided" command it names, and continue.
  4. If a stop is blocked for a review, follow it. The job is not complete until every unattended decision is reviewed.
  ```

- Broker replies: `This card is closed.` · `Reply to a card to answer it.` · `Use the buttons on a permission card.` · `Tick at least one option, or reply with text.`
- Outcome lines appended to a card when it closes: `Answered: <answer>` · `Approved` · `Denied` · `Answered at the desk` · `No answer after <N> min. Decided without you.` · `Session ended` · `Waiting for you again.`

### Card formats

Session label: `basename(cwd)`; then ` · sw-<id>` when `SWITCH_ID` is `switch.<id>` in the hook's environment (`bin/session-switcher:61-62,101`); else ` · job <basename(JOB_DIR)>` when `JOB_DIR` is set.

```
Question · <label>                     Permission · <label>
<header>: <question>                   <tool_name> wants to run:
                                       <summary>
1. <option label> - <description>
2. ...                                 [Approve] [Deny]

Tap a button, or reply to this message with your own answer.
```

- First line is `Review · <label>` or `Approvals · <label>` for those kinds, and `Unattended · <label>` for a notice card, whose body is `Decided without you (<decision_id>):` plus the question text or permission summary cut to 300 characters, with one button `Wait for me again`.
- A multi-select card's last line is `Tick options and tap Done, or reply to this message with your own answer.` Its buttons read `☐ <label>` or `☑ <label>`, then `Done`.
- One button per row for options. Button text is the option label cut to 40 characters.
- The question text is cut to 3000 characters and each description to 200, each cut marked with `…`.
- Permission summary by tool: `Bash` → `command`; `Edit`, `Write`, `NotebookEdit` → `file_path` (or `notebook_path`); `WebFetch` → `url`; anything else → the `tool_input` JSON. Always cut to 300 characters plus `…`.
- A card closes by `editMessageText` with the original text, a blank line, the outcome line, and `reply_markup: {"inline_keyboard": []}`.

### Broker behaviour

- Start: take `flock(LOCK_EX | LOCK_NB)` on `broker.lock`; if it is held, exit 0 at once. Started by the hook with a double fork and `setsid`, stdio to `broker.log`, so it is not in the session's process tree and `session-airspace hold` (`lib/session-common.sh:46-49`) cannot freeze it.
- Outbox thread, every 0.5 s: send the cards of each request that has no `sent` file; close the cards of each request that has a `closed` file, then delete that request's four files; treat a request whose `hook_pid` is gone or whose start time differs as closed with reason `session-ended`; delete a `notice` request once tapped or 24 hours old.
- Inbox thread: `getUpdates` with `timeout=25`, `allowed_updates=["message","callback_query"]`, and the stored offset; store the new offset after each batch. Drop every update whose chat id is not `chat_id`.
  - Tap on an open card: record it per the card's `mode`, call `answerCallbackQuery`, and when every card of the request has a value write `answers/<id>.json` and close the cards with `Answered: <answer>`, `Approved` or `Denied`.
  - Tap `b` on a notice card: write `sessions/<session_id>/attended.json`, close the card with `Waiting for you again.`
  - Tap on an unknown or closed card: `answerCallbackQuery` with text `This card is closed.`
  - Text message that replies to an open card with `accepts_text`: its text is that card's value. Reply to a permission card: send `Use the buttons on a permission card.` Any other text: send `Reply to a card to answer it.`
  - `Done` with nothing ticked: `answerCallbackQuery` with `Tick at least one option, or reply with text.`
- Errors: HTTP 429 → wait `parameters.retry_after` seconds and retry; any other failure → retry with delays 1, 2, 4, … up to 30 s while requests are pending.
- Exit when no request other than `notice` has existed for `CARDS_IDLE_SECONDS`.

### The plain-command matcher

`plain_tokens(command)` returns a token list or `None`:

1. `None` if the command contains a backtick, `$`, a backslash, `\n` or `\r`.
2. Tokenise with `shlex.shlex(command, posix=True, punctuation_chars=True)` and `whitespace_split = True`. `None` if that raises `ValueError`, or if any token consists only of characters from `();<>|&`.
3. Otherwise the tokens.

`approved_prefix(session_id, command)` returns the first prefix whose tokens (`plain_tokens(prefix)`) equal the first tokens of `plain_tokens(command)`, else `None`. Prefixes checked: the built-ins `<cli> decided` and `<cli> decisions`, then the session's `approvals.json`.

### Hook registration (outside this repo)

`session-cards setup` prints this snippet with `<cli>` filled in. The user adds it to the tracked `~/.claude/settings.json` through the ClaudeConfig repo's own branch-and-PR flow. Hooks there load in Desktop sessions (§3) and merge with a child's `--settings` file (D-3). Until then, a phase's live check uses `claude --settings <file>` in tmux, and a throwaway folder's `.claude/settings.json` for Desktop.

```json
{"hooks": {
  "PermissionRequest": [{"matcher": "*", "hooks": [{"type": "command", "command": "<cli> hook", "timeout": 3000}]}],
  "PostToolUse": [{"matcher": "AskUserQuestion", "hooks": [{"type": "command", "command": "<cli> hook", "timeout": 10}]}],
  "Stop": [{"hooks": [{"type": "command", "command": "<cli> hook", "timeout": 10}]}],
  "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "<cli> hook", "timeout": 10}]}],
  "SessionStart": [{"matcher": "startup|resume|clear|compact", "hooks": [{"type": "command", "command": "<cli> hook", "timeout": 10}]}]
}}
```

Human-only steps before Phase 1's live check: create a bot with @BotFather, put `TELEGRAM_BOT_TOKEN=<token>` in `~/.config/secrets/telegram.env` (mode 0600), run `session-cards setup` in a terminal and send the bot `/start` when it asks.

### Dependencies

| Dependency | Version | Where confirmed |
|---|---|---|
| Python | 3.12.3 on this box; floor 3.10 for `sys.stdlib_module_names` | `python3 --version`, 2026-12-01 |
| Claude Code | 2.1.330 (`ccd-cli`, Desktop) and 2.1.332 (`claude`) | `/proc/<pid>/cmdline` of a Desktop session; `claude --version` |
| Telegram Bot API | 10.5 | core.telegram.org/bots/api, fetched 2026-12-01 |
| tmux | 3.4, tests only | `tmux -V` |

### File manifest

| File | Create / Modify | Phases | Responsibility |
|---|---|---|---|
| `bin/session-cards` | Create | 1 | Bash entry: resolve `LIB`, `exec python3 "$LIB/session_cards.py" "$@"` |
| `lib/cards_store.py` | Create | 1 | State paths, atomic JSON, config, ids |
| `lib/cards_broker.py` | Create | 1; modified 2, 3, 5 | The broker and its Telegram client |
| `lib/session_cards.py` | Create | 1; modified 2-8 | CLI dispatch and every hook handler; builds requests and card texts |
| `lib/cards_decisions.py` | Create | 5 | Session mode, decision log |
| `lib/cards_approvals.py` | Create | 5; modified 7 | Plain-command matcher, approved prefixes |
| `tests/fake-bin/fake-telegram` | Create | 1; modified 2, 3 | Fake Bot API server with test controls |
| `tests/cards-smoke.sh` | Create | 1; modified 2-8 | All automated checks for this spec |
| `skills/session-cards/SKILL.md` | Create | 8 | Teaches Claude setup, status, the review walk |
| `bin/session-relay:127-131,148-151` | Modify | 8 | Dialog refusal mentions the card |
| `skills/session-relay/SKILL.md:40` | Modify | 8 | Same, for the skill's step 4 |
| `README.md:44-50,192-242` | Modify | 8 | Toolkit row, new section, tests, skills, security, layout |
| `docs/ideas/phone-decision-cards-probe/*` | Exists | none | Probe scripts; not shipped code |

Each file is created in one phase. `lib/session_cards.py`, `lib/cards_broker.py` and the two test files grow in later phases because each phase is a vertical slice through them; every such phase lists the modification.

## 6. Decision Records

### DR-1: One `PermissionRequest` hook carries both card types
- Decision: Questions and permission prompts are both handled by a `PermissionRequest` hook with matcher `*`. Approved by the user 2026-12-01.
- Context: The intent doc named `PreToolUse` for questions. "First answer wins, phone or desk" was an open unknown.
- Rationale: With `PermissionRequest` the engine shows the desk dialog and races it against the hook (V-3, V-4, V-5, D-1). One event covers both card types (V-1).
- Alternatives considered:
  - `PreToolUse` on `AskUserQuestion` — rejected because the desk gets no dialog until the hook returns (`ask_pretool`: no request reached the host in 8 s), so a user at the desk would wait up to 30 minutes.
  - `Notification` hook plus `tmux send-keys` — rejected because it cannot reach Desktop sessions, and `session-relay` refuses to press keys in a dialog on purpose (`bin/session-relay:41-51`).
- Consequences: Depends on engine behaviour that is tested but only partly documented (V-1 is not in the docs). The hook must find out for itself that the desk answered (DR-4).

### DR-2: An on-demand broker program is the only Telegram client
- Decision: A detached Python process, started by any waiting hook, does all Telegram traffic and exits after 60 idle seconds. Chosen by the user 2026-12-01 ("a special agent … triggered by the hook", clarified as a small program).
- Context: Telegram confirms an update for everyone once any `getUpdates` call passes its id (D-6), so two readers on one token would steal each other's taps. `docs/ideas/session-board.md:14` set "No daemon", and line 84 listed a "Slack bridge" under Not Doing.
- Rationale: One reader is required by the API. Starting it on demand keeps the repo's "nothing to install or keep alive" property.
- Alternatives considered:
  - A systemd user service — rejected because it is a daemon to install and monitor, against `session-board.md:14`.
  - Each hook long-polls under a shared lock — rejected because the lock holder is a child of one session: `session-airspace hold` would freeze it (`lib/session-common.sh:46-49`) and stall every other session's cards.
  - A model-driven agent session as the relay — rejected by the user: cost and seconds of delay per card, and a model between the user and permission approvals.
- Consequences: This supersedes the "Slack bridge" Not-Doing line of `session-board.md` for Telegram, by the user's confirmed intent. A broker can be killed with the session that started it (a blast-off child's systemd scope), so hooks must restart it.

### DR-3: Hooks and broker share files, one writer per file
- Decision: All coordination is JSON files in the state directory, each written by exactly one side with temp-file-and-rename.
- Context: Many short-lived hook processes and one broker, all local, low volume.
- Rationale: No protocol to version, state visible with `ls` and `cat`, same style as `done.json` (`bin/session-switcher:88`). One writer per file removes write races.
- Alternatives considered:
  - A Unix socket to the broker — rejected because every hook would need connect, retry and reconnect logic for a broker that comes and goes.
  - SQLite — rejected because nothing here needs queries, and files are easier to inspect and test from bash.
- Consequences: Polling at 0.5 s adds up to half a second of delay in each direction.

### DR-4: The hook learns of a desk answer from the transcript
- Decision: The waiting hook watches the session transcript for the `tool_result` of its own tool call.
- Context: When the desk wins, the hook is not signalled (V-5), `PermissionRequest` input has no `tool_use_id` (V-12), and a desk deny fires no hook at all (V-10).
- Rationale: The transcript is the only signal that covers allow and deny (V-11).
- Alternatives considered:
  - `PostToolUse` only — rejected because it never fires for a desk deny, so a denied card would stay open until its deadline and then flip the session to unattended.
  - Record `tool_use_id` in a `PreToolUse` hook on every tool — rejected because it adds a process to every tool call in every session to save one transcript scan.
- Consequences: The transcript's line format is not a documented interface.

### DR-5: An unanswered question is denied with an instruction
- Decision: At the deadline a question request returns `deny` with M-QUESTION; a permission request returns `deny` with M-PERMISSION.
- Context: The intent wants best judgment on questions and deny on permissions, each logged.
- Rationale: Tested: Claude reads the message and chooses (V-9). A deny runs no tool, so no `PostToolUse` fires and nothing can mistake it for a user answer (V-10).
- Alternatives considered:
  - `allow` with a made-up answer such as "use your judgment" — rejected because it is indistinguishable from a real answer in `PostToolUse`, which would wrongly mark the session attended and could mark review questions answered.
- Consequences: Recording the choice depends on Claude running the `decided` command.

### DR-6: Once unattended, later requests are decided at once
- Decision: After the first timeout, new question and permission requests do not wait; they send a notice card. Chosen by the user 2026-12-01.
- Context: A job with five more questions would otherwise add 2.5 hours.
- Rationale: The user's choice; the notice card keeps the user informed and offers a way back.
- Alternatives considered:
  - Wait the full window every time — rejected by the user for the added hours.
- Consequences: A user who returns but does not tap or prompt gets no chance to answer later questions.

### DR-7: Review is a tagged question, enforced at Stop, and ends as "not complete" when unanswered
- Decision: The `Stop` hook blocks once and tells Claude to ask one `Review` question per decision; `PostToolUse` marks the result; with no answer Claude stops with `JOB NOT COMPLETE`. The no-answer behaviour was chosen by the user 2026-12-01.
- Context: The job is not complete until the user reviews. Hooks cannot wait forever (D-2).
- Rationale: Review answers arrive through the same card and desk path as every other question. Marking in `PostToolUse` works for desk and phone answers alike (V-10).
- Alternatives considered:
  - Keep re-asking until answered — rejected by the user: one model turn per retry with nobody there.
  - A `session-cards reviewed` command Claude runs — rejected because Claude could mark its own decisions reviewed without the user.
- Consequences: A blast-off child is closed at its first stop, so its review moves to a later session. The files are writable by Claude, so this is a guardrail, not a security boundary.

### DR-8: Front-loaded approvals are a hook-side prefix list
- Decision: Ticked prefixes are stored per session and matched by the hook with the plain-command matcher. Chosen by the user 2026-12-01.
- Context: The intent wants risky actions approved in one go at job start.
- Rationale: The engine-native route did not work in testing (V-14). A hook-side list fails safe: anything that does not match still sends a card.
- Alternatives considered:
  - `updatedPermissions` session rules returned from the Approvals question — rejected because the one test showed the rule not applied (V-14), and it would only work when the phone answered, never the desk.
  - Leave approvals out of this spec — rejected by the user.
- Consequences: The matcher is security-sensitive code in this repo.

### DR-9: Cards show the question text plus a session label
- Decision: Cards carry what §5 "Card formats" lists. Chosen by the user 2026-12-01.
- Context: The intent says only the question text leaves the machine, but cards from several sessions must be told apart and a permission cannot be judged blind.
- Alternatives considered:
  - Strict (no label, tool name only) — rejected by the user: approving without seeing the command.
- Consequences: Folder names and up to 300 characters of a command reach Telegram's servers.

### DR-10: Python standard library, bash smoke tests
- Decision: `urllib` for HTTP, a bash smoke script with a fake Telegram server for tests.
- Context: `README.md:125` describes the repo as Bash scripts that need `python3` only for JSON and `/proc` parsing; `tests/smoke.sh` needs only `tmux` and `python3`.
- Alternatives considered:
  - `python-telegram-bot` — rejected because it adds a pip dependency and an install step for seven API methods.
  - pytest — rejected because the repo has no Python test runner and the hook is driven by stdin and files, which bash exercises directly.
- Consequences: The broker hand-rolls retry and long polling.

### DR-11: The wait window is capped at 45 minutes
- Decision: Hook `timeout` is 3000 s; the window is 1 to 45 minutes.
- Context: A hook killed by its timeout sends no decision and leaves the card open (V-8). No maximum timeout is documented (D-2).
- Rationale: 3000 is the value tested (V-7); 2700 s leaves 300 s of margin.
- Alternatives considered:
  - A multi-hour timeout — rejected because nothing above 3000 s was tested, and a long window delays the unattended fallback the intent wants.
- Consequences: "Adjustable" stops at 45 minutes. Waits between 1905 s and 2700 s rely on the documented `timeout` field, not on a test.

### DR-12: The real Desktop window is checked in Phase 1, not before
- Decision: Engine-level evidence is accepted now; AC-1.4 requires the live Desktop check. Chosen by the user 2026-12-01.
- Alternatives considered:
  - Check in the app before writing the spec — rejected by the user.
- Consequences: Phase 1 can fail on Desktop UI behaviour the probes could not see.

## 7. Implementation Plan

Phases run in order. Each one ends with `tests/cards-smoke.sh` green. Fixtures for hook events are JSON files piped to `session-cards hook`; no Claude account is needed except for the criteria marked **live**.

### Phase 1 — Tracer bullet: one question, one tap

- Outcome: In one session, one single-select question appears as a Telegram card, and one button tap answers it in that session.
- Files:
  - Create: `bin/session-cards` — entry script
  - Create: `lib/cards_store.py` — state, config, ids
  - Create: `lib/cards_broker.py` — send one card, read taps, close cards
  - Create: `lib/session_cards.py` — `hook` (one single-select `AskUserQuestion`), `setup`
  - Create: `tests/fake-bin/fake-telegram` — fake Bot API
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: none.
  - Produces:
    - `lib/cards_store.py`: `STATE_DIR: pathlib.Path`; `load_config() -> dict | None` (returns `None` when the file is missing or invalid, `enabled` is false, `chat_id` is missing, or `SESSION_CARDS=off`; clamps `wait_minutes` to 1..45); `wait_seconds(config: dict) -> int`; `read_token(config: dict) -> str | None`; `write_json(path: Path, obj: dict) -> None` (temp file, rename, mode 0600); `read_json(path: Path) -> dict | None`; `new_id(prefix: str) -> str`; `proc_start(pid: int) -> str | None`.
    - `lib/cards_broker.py`: `main() -> int`; `api(token: str, method: str, params: dict, timeout: float = 35) -> dict` (POSTs JSON to `$CARDS_API_BASE/bot<token>/<method>`, returns `result`, raises `TelegramError` with `error_code: int`, `description: str`, `retry_after: int | None`).
    - `lib/session_cards.py`: `main(argv: list[str]) -> int`; `ensure_broker() -> None`; `handle_permission_request(ev: dict, config: dict) -> dict | None` (the object to print, or `None` for silence).
    - CLI: `session-cards hook` (stdin: hook JSON; dispatches on `hook_event_name`; unknown events exit 0 silently); `session-cards setup [--yes]` (exit 1 with a message naming the token path when the token is missing or `getMe` fails; takes `broker.lock` while it reads updates; asks to confirm the sender's name unless `--yes`).
    - `tests/fake-bin/fake-telegram <port-file>`: serves `/bot<token>/<method>` for `getMe`, `sendMessage`, `getUpdates`, `answerCallbackQuery`, `editMessageText`; test controls `POST /_test/tap {"chat_id", "message_id", "data"}`, `POST /_test/message {"chat_id", "text", "reply_to"}`, `GET /_test/calls` (list of `{"method", "params", "at"}`).
- Gotchas: A request with more than one question, a multi-select question, or any tool other than `AskUserQuestion` exits 0 silently in this phase. At the deadline this phase writes `closed` reason `timeout` and exits 0 with no output; the broker ends that card with `No answer after <N> min.` until Phase 5 extends the line. The session label is `basename(cwd)` until Phase 8.
- Complexity: integration
- Non-goals: typed replies, multi-select, desk detection, permission cards, unattended mode.
- Depends on: none. Live check needs the human-only steps in §5.
- Acceptance criteria:
  - AC-1.1 (FR-1, FR-2, FR-25, GC-3, NFR-2): Given the fake server and a config pointing at it, when `session-cards hook` receives a `PermissionRequest` event for `AskUserQuestion` with the one question `Which color?` (options Red, Blue) and the fake server injects a tap on `<request_id>:0:1` from the configured chat, then within 3 s the hook's stdout is exactly one JSON object whose `decision.behavior` is `allow`, whose `updatedInput.answers` is `{"Which color?": "Blue"}` and whose `updatedInput.questions` equals the input's; the fake server recorded one `sendMessage`, one `answerCallbackQuery` and one `editMessageText` ending in `Answered: Blue`.
  - AC-1.2 (FR-9): Given the same pending request, when a tap arrives from a different chat id, then the hook prints nothing for 3 s and no `answers/` file exists; a following tap from the configured chat is accepted.
  - AC-1.3 (FR-10, GC-3): Given `CARDS_CONFIG` pointing at a missing file, when the same event is piped in, then the hook exits 0 within 1 s with empty stdout and the fake server recorded zero calls.
  - AC-1.4 (FR-1, FR-2, FR-7) **live**: Given a real bot set up with `session-cards setup`, a tmux session started with `claude --settings <snippet file>`, and a Claude Desktop Code-tab session in a folder whose `.claude/settings.json` holds the snippet, when each is told `Use AskUserQuestion to ask "Which color?" with options Red and Blue, then reply CHOSEN=<label>` and the user taps Blue on the phone without touching the desk, then each session replies `CHOSEN=Blue` and its desk dialog closes with no desk input. Both hosts must pass; the PR records the two transcripts' `tool_result` lines.
  - AC-1.5 (FR-28, GC-6): Given the fake server holding one private message from chat 4242 and a token file, when `session-cards setup --yes` runs, then the config has `chat_id: 4242`, `enabled: true`, `wait_minutes: 30`, and stdout contains the snippet with the absolute path of `bin/session-cards` and `"timeout": 3000`. Given no token file, it exits 1, names the expected path, and writes no config.
  - AC-1.6 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group: standard-library imports only, no `bypassPermissions` or `dangerously-skip-permissions` string in the new files, `set -euo pipefail` in `bin/session-cards`, state dir 0700 and files 0600, the test token absent from the state dir.

### Phase 2 — Complete question cards

- Outcome: Every `AskUserQuestion` shape (one to four questions, multi-select, a typed reply) can be answered from the phone, and closed cards refuse input.
- Files:
  - Modify: `lib/session_cards.py` — build cards for all question shapes; join multi-select values
  - Modify: `lib/cards_broker.py` — `multi` mode, text replies, closed-card replies
  - Modify: `tests/fake-bin/fake-telegram` — record `editMessageReplyMarkup`
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: everything Phase 1 produces, unchanged.
  - Produces: `build_question_cards(tool_input: dict, label: str, kind: str) -> list[dict]` in `lib/session_cards.py` (card objects as in §5; `kind` sets the first line); the request record's `cards[].mode` values `choice` and `multi`; answer values as str or list of str.
- Gotchas: A ticked multi-select keyboard is redrawn with `editMessageReplyMarkup`, not a new message. Join order is option order, not tap order.
- Complexity: integration
- Non-goals: desk detection, permission cards, review and approvals behaviour (their first lines only).
- Depends on: Phase 1
- Acceptance criteria:
  - AC-2.1 (FR-5): Given a request with two questions, when only the first card is tapped, then the hook prints nothing for 3 s; when the second is tapped, the hook prints `allow` with both questions in `answers`.
  - AC-2.2 (FR-4): Given a multi-select question with options A, B, C, when B, then A, then Done are tapped, then `answers` holds `"A, B"` and the fake server recorded a keyboard edit showing `☑ B` after the first tap. Given Done with nothing ticked, the callback answer text is `Tick at least one option, or reply with text.` and the hook prints nothing.
  - AC-2.3 (FR-3): Given a pending question card, when a message `Teal, because the logo is teal` replies to it, then `answers` holds exactly that string.
  - AC-2.4 (FR-8): Given an answered request, when its card is tapped again, then the callback answer text is `This card is closed.` and no new `answers/` file appears. Given a text message that replies to nothing, the bot sends `Reply to a card to answer it.` and no request is answered.
  - AC-2.5 (FR-24, GC-5): Given a question of 5000 characters, then the sent text is at most 4096 characters, every `callback_data` is at most 64 bytes, no call to the fake server has `parse_mode`, and neither the event's `transcript_path` nor its full `cwd` appears in any call.
  - AC-2.6 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 3 — Desk wins, and the broker survives

- Outcome: A card closes itself when the desk answers or the session ends, and the broker handles two sessions, its own death and Telegram errors.
- Files:
  - Modify: `lib/session_cards.py` — transcript watch, signal and parent watch, broker restart in the wait loop
  - Modify: `lib/cards_broker.py` — stale requests, backoff, pacing, idle exit
  - Modify: `tests/fake-bin/fake-telegram` — `POST /_test/fail {"method", "status", "retry_after", "times"}`
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: Phase 1 and 2 interfaces, unchanged.
  - Produces: `desk_answered(transcript_path: str, session_id: str, agent_id: str | None, tool_name: str, tool_input: dict) -> bool | None` in `lib/session_cards.py` (`None` while the `tool_use` line has not been found); `closed` reasons `desk` and `session-ended`.
- Gotchas: An earlier `tool_result` for a different call is in the same transcript (V-11's run showed one), so match on the `tool_use_id`, never on "any tool_result". Never use `pkill -f` in tests; find the broker's pid in `broker.lock`.
- Complexity: design-judgment
- Non-goals: permission cards, unattended mode. At the deadline the hook still exits silently.
- Depends on: Phase 2
- Acceptance criteria:
  - AC-3.1 (FR-7): Given a pending request and a transcript file holding an `assistant` line with a `tool_use` block (id `T`, the event's tool name and input) after an unrelated earlier `tool_result`, when a `user` line with a `tool_result` for `T` is appended, then within 3 s the hook exits 0 with empty stdout, `closed/<id>.json` has reason `desk`, and the fake server recorded an `editMessageText` ending in `Answered at the desk` with an empty keyboard. The same holds for an event with `agent_id` whose lines are in `<session_id>/subagents/agent-<agent_id>.jsonl`.
  - AC-3.2 (FR-29): Given a pending request, when the hook gets SIGTERM, then `closed` has reason `session-ended` and the card ends in `Session ended`. When instead the hook is killed with SIGKILL, the broker makes the same edit within 5 s.
  - AC-3.3 (FR-25): Given two hooks started together for two session ids, then `broker.lock` names one live pid, both cards are sent, and each tap reaches its own hook. When that broker is killed while a request waits, a new broker holds the lock within 6 s and a tap is then answered. With `CARDS_IDLE_SECONDS=2`, the broker has exited 4 s after the last request closed.
  - AC-3.4 (FR-10): Given the fake server failing `sendMessage` with HTTP 500 on every call and `CARDS_WAIT_SECONDS=3`, then the hook exits 0 with empty stdout and never prints a decision. Given one HTTP 429 with `retry_after: 2`, the card is sent exactly once, at least 2 s after the failure.
  - AC-3.5 (NFR-1, NFR-3): Given three requests created at once, then consecutive `sendMessage` timestamps at the fake server are at least 1.0 s apart, and the first is within 3 s of its hook's start.
  - AC-3.6 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 4 — Permission cards

- Outcome: A permission prompt for any tool arrives as an Approve/Deny card, and a tap decides it.
- Files:
  - Modify: `lib/session_cards.py` — permission requests, summaries, `ExitPlanMode` skip
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: Phase 1-3 interfaces; `cards[].mode == "choice"` with button keys `a` and `d`, values `allow` and `deny`, `accepts_text: false`.
  - Produces: `build_permission_card(tool_name: str, tool_input: dict, label: str) -> dict`; `permission_summary(tool_name: str, tool_input: dict) -> str` (at most 301 characters including `…`).
- Gotchas: The `allow` output must not carry `updatedInput` or `updatedPermissions`.
- Complexity: mechanical
- Non-goals: "always allow" buttons, approvals, unattended mode.
- Depends on: Phase 3
- Acceptance criteria:
  - AC-4.1 (FR-6): Given a `PermissionRequest` event for `Bash` with command `touch /tmp/x`, then the card text contains `Bash wants to run:` and the command; when Approve is tapped, stdout's `decision` is exactly `{"behavior": "allow"}`.
  - AC-4.2 (FR-6): Given the same event, when Deny is tapped, then `decision` is `{"behavior": "deny", "message": "Denied by the user on their phone."}`.
  - AC-4.3 (FR-24): Given a `Bash` command of 1000 characters, the card shows its first 300 characters and `…`. Given a `Write` event, the card shows `file_path` and no part of `content`.
  - AC-4.4 (FR-30, FR-6): Given an `ExitPlanMode` event, the hook exits 0 with empty stdout, writes no request, and the fake server records no call. Given a text reply to a permission card, the bot sends `Use the buttons on a permission card.` and the hook prints nothing.
  - AC-4.5 (FR-6, FR-7) **live**: Given a real tmux session started with `--permission-mode default` and the snippet, when Claude is told to run `touch <file>` and the user taps Deny, then the file does not exist and the desk prompt has closed; repeated with Approve, the file exists.
  - AC-4.6 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 5 — Unattended mode and the decision log

- Outcome: A session nobody answers keeps going safely, and every choice it makes alone is on record.
- Files:
  - Create: `lib/cards_decisions.py` — session mode and decision log
  - Create: `lib/cards_approvals.py` — plain-command matcher and the built-in prefixes
  - Modify: `lib/session_cards.py` — deadline outputs, at-once path, `UserPromptSubmit` and `PostToolUse` handlers (attended only), `decided`, `decisions`, `status`
  - Modify: `lib/cards_broker.py` — notice cards, `Wait for me again`, timeout outcome line
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: Phase 1-4 interfaces.
  - Produces:
    - `lib/cards_decisions.py`: `is_unattended(session_id: str) -> bool`; `set_unattended(session_id: str) -> None`; `set_attended(session_id: str) -> None`; `add_decision(session_id: str, cwd: str, kind: str, prompt: str, options: list[str], choice: str | None) -> str` (returns `d-<8 hex>`; `kind` is `question` or `permission`); `record_choice(decision_id: str, choice: str, why: str) -> bool` (False for an unknown or already reviewed id); `record_review(decision_id: str, verdict: str, note: str) -> bool`; `list_decisions(session_id: str | None = None, cwd: str | None = None) -> list[dict]` (folded: `id, session_id, cwd, at, kind, prompt, options, choice, why, status, note`).
    - `lib/cards_approvals.py`: `plain_tokens(command: str) -> list[str] | None`; `approved_prefix(session_id: str, command: str) -> str | None` (built-in prefixes only in this phase).
    - CLI: `session-cards decided <decision_id> <choice> <why>` (prints `recorded <id>`; exit 1 with `unknown decision: <id>` or `already reviewed: <id>` on stderr); `session-cards decisions [--session ID | --cwd DIR | --all] [--unreviewed] [--json]` (default session: `$CLAUDE_CODE_SESSION_ID`; exit 1 if neither is given; one line per decision: id, status, kind, prompt cut to 70 characters, choice); `session-cards status`.
- Gotchas: Appends to `decisions/<session_id>.jsonl` take an exclusive `flock`; two hooks of one session can run at once. The `PostToolUse` handler (matcher `AskUserQuestion`) calls `set_attended` on every answered question; a deny never reaches it (V-10).
- Complexity: design-judgment
- Non-goals: the `Stop` gate and review marking; session approvals.
- Depends on: Phase 4
- Acceptance criteria:
  - AC-5.1 (FR-11, FR-12, GC-6): Given `CARDS_WAIT_SECONDS=2` and a question request nobody answers, then at the deadline stdout's `decision` is `deny` with a message that contains a `d-` id and `decided <that id>`; `decisions` lists that id with status `open`; `sessions/<sid>/unattended.json` exists; the card ends in `Decided without you.` Given a config with `wait_minutes: 90`, `session-cards status` prints a 45 minute window.
  - AC-5.2 (FR-13): Given a permission request nobody answers, then `decision` is `deny` with a message containing `denied as the safe default`, and the decision is listed with status `decided` and choice `denied`.
  - AC-5.3 (FR-14, FR-27): Given an unattended session and a wait window of 60 s, when a new question event arrives, then the hook prints `deny` within 2 s, a notice card with the single button `Wait for me again` is sent, a decision is logged, and `session-cards status` shows that session as `unattended` with its unreviewed count.
  - AC-5.4 (FR-15): Given that notice card, when its button is tapped, then the next question event prints nothing for 2 s (it waits) and the card ends in `Waiting for you again.` The same return to waiting follows a `UserPromptSubmit` event, and a `PostToolUse` event for an answered `AskUserQuestion`.
  - AC-5.5 (FR-16, FR-22, FR-23): Given an `open` decision, when `session-cards decided <id> "Red" "matches the logo; safest"` runs, then it is listed as `decided` with that choice and reason. Given an unknown id, it exits 1 with `unknown decision` and the log is unchanged. Given an unattended session, a `Bash` permission event whose command is `<cli> decided <id> "Red" "why"` is allowed within 1 s with no card, and the same command with `&& rm -rf x` appended is not.
  - AC-5.6 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 6 — The review gate

- Outcome: A session with unreviewed decisions cannot finish quietly; the user's Accept or Redo is recorded from phone or desk.
- Files:
  - Modify: `lib/session_cards.py` — `Stop` handler, review kind, review marking in `PostToolUse`, reminders in `UserPromptSubmit` and `SessionStart`
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: `list_decisions`, `record_review`, `is_unattended`, `set_attended` from `lib/cards_decisions.py`; `build_question_cards(..., kind="review")`.
  - Produces: hook outputs for `Stop` (`{"decision": "block", "reason": <R-STOP>}` or nothing), `UserPromptSubmit` (plain text R-PROMPT or nothing), `SessionStart` (plain text R-START or nothing).
- Gotchas: Block only when `stop_hook_active` is false, or the session can never stop (D-4). A child of `session-switcher` also has its own `Stop` hook writing `done.json` (`bin/session-switcher:88`); both run.
- Complexity: integration
- Non-goals: re-asking on a timer; reviewing from Telegram without a session.
- Depends on: Phase 5
- Acceptance criteria:
  - AC-6.1 (FR-17): Given a session with one unreviewed decision, when a `Stop` event with `stop_hook_active: false` arrives, then stdout is `{"decision": "block", "reason": ...}` and the reason contains `header "Review"` and `JOB NOT COMPLETE`. With `stop_hook_active: true`, or with no unreviewed decision, stdout is empty.
  - AC-6.2 (FR-18): Given an unattended session and `CARDS_WAIT_SECONDS=3`, when an `AskUserQuestion` event with header `Review` and question `[d-<id>] …` arrives, then the hook prints nothing for 2 s, and at the deadline prints `deny` with M-REVIEW; no new decision is logged and the session's mode is unchanged.
  - AC-6.3 (FR-19): Given a `decided` decision, when a `PostToolUse` event for `AskUserQuestion` carries the answer `Accept` to its review question, then its status is `accepted`; with the answer `Redo, use blue instead` the status is `redo` and `note` holds that text. An answer naming an unknown id, or a question whose header is not `Review`, changes nothing.
  - AC-6.4 (FR-20): Given two unreviewed decisions in a session, a `UserPromptSubmit` event for it prints text containing `2 unattended decision(s)`. Given unreviewed decisions from another session with the same `cwd`, a `SessionStart` event prints text containing `decisions --cwd`. With none, neither prints a reminder.
  - AC-6.5 (FR-12, FR-17, FR-19) **live**: Given a real tmux session with `wait_minutes: 1`, when Claude asks a question that nobody answers, then it decides, runs `decided`, and at the end its stop is blocked and a review card arrives; after the user taps Accept, `session-cards decisions` shows `accepted` and the session's last message has no `JOB NOT COMPLETE` line.
  - AC-6.6 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 7 — Ask early, and approvals in one go

- Outcome: Sessions ask their questions and approvals up front, and an approved plain command runs later without a card.
- Files:
  - Modify: `lib/cards_approvals.py` — session prefixes
  - Modify: `lib/session_cards.py` — `B-START` in `SessionStart`, approvals recording in `PostToolUse`, approvals kind at the deadline
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: `plain_tokens`, `approved_prefix` from Phase 5; `set_unattended`.
  - Produces: `record_approvals(session_id: str, labels: list[str]) -> None` in `lib/cards_approvals.py` (unions with earlier labels; ignores a label for which `plain_tokens` is `None`); `approved_prefix` now also checks `sessions/<session_id>/approvals.json`.
- Gotchas: `PostToolUse` gives the multi-select answer as one string joined with `", "` (D-5). Take as ticked each option label of `tool_input` that is an element of the answer split on `", "`; ignore any option label that itself contains a comma. Before merging, check `B-START` against the instruction text already loaded in sessions (`~/.claude/rules`, `AGENTS.md`, other `SessionStart` hooks) for conflicts.
- Complexity: design-judgment
- Non-goals: prefixes for tools other than `Bash`; approvals that outlive the session.
- Depends on: Phase 6
- Acceptance criteria:
  - AC-7.1 (FR-21): Given cards enabled, a `SessionStart` event prints text whose first line is `PHONE CARDS ACTIVE. Your questions and permission prompts reach the user's phone, and the user may be away.` followed by the four numbered lines of `B-START`. Given `enabled: false`, stdout is empty.
  - AC-7.2 (FR-22): Given a `PostToolUse` event for an `Approvals` question with options `git push`, `npm install`, `None` and the answer `git push, npm install`, when a `Bash` permission event with command `git push origin main` follows in that session, then the hook prints `allow` within 1 s, writes no request, the fake server records no call, and `auto-approved.jsonl` gains a line with the command and prefix.
  - AC-7.3 (FR-23): Given the same approvals, none of these is auto-approved (each creates a request): `git push origin main && rm -rf x`; `git push; ls`; `git push $(cat f)`; ``git push `id` ``; `git push > out`; `FOO=1 git push`; `git pushx`; `sudo git push`; a command with a line break after `git push`; a `Write` event whose `file_path` is `git push`; and `git push origin main` in a different session.
  - AC-7.4 (FR-12, FR-22): Given an `Approvals` question nobody answers, then at the deadline `decision` is `deny` with M-APPROVALS, the session is unattended, no decision is logged and no prefix is recorded.
  - AC-7.5 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 8 — The tmux fleet and the docs

- Outcome: Cards from background children say which child they are, existing tools point at the card, and the README and skill describe the feature.
- Files:
  - Modify: `lib/session_cards.py` — label from `SWITCH_ID` and `JOB_DIR`
  - Modify: `bin/session-relay:127-131,148-151` — add `or on its Telegram card (session-cards status)` to the dialog refusal
  - Modify: `skills/session-relay/SKILL.md:40` — same
  - Create: `skills/session-cards/SKILL.md`
  - Modify: `README.md:44-50` (toolkit row), `README.md:192-198` (tests), `README.md:200-206` (skills), `README.md:208-217` (security), `README.md:219-242` (layout), plus a new `### Phone decision cards` section under `## How it works`
  - Test: `tests/cards-smoke.sh`, `tests/smoke.sh`
- Interfaces:
  - Consumes: `build_question_cards(tool_input, label, kind)` and `build_permission_card(tool_name, tool_input, label)`, which already take `label: str`.
  - Produces: `session_label(cwd: str, env: Mapping[str, str]) -> str` in `lib/session_cards.py`, replacing the `basename(cwd)` label of Phases 1-7 at the one place the handler computes it.
- Gotchas: `session-relay send` must keep refusing to press Enter in a dialog; only its message changes. A blast-off child is closed by its runner at its first stop (`README.md:115`), so its unreviewed decisions surface through R-START in a later session.
- Complexity: mechanical
- Non-goals: a `session-relay list` state for waiting cards; changing `session-switcher`'s wait; registering the hooks in `~/.claude/settings.json` (a separate ClaudeConfig PR using `setup`'s snippet).
- Depends on: Phase 7
- Acceptance criteria:
  - AC-8.1 (FR-26): Given `cwd` `/home/me/project`, the card's first line is `Question · project`; with `SWITCH_ID=switch.Xa91Qd` in the hook's environment it is `Question · project · sw-Xa91Qd`; with only `JOB_DIR=/jobs/api` it is `Question · project · job api`.
  - AC-8.2 (FR-25): Given a broker started by a hook, `python3 lib/session_panes.py tree <the hook's parent pid>` does not list the broker's pid, so a held session cannot freeze it.
  - AC-8.3 (FR-31): Given a fake child showing a permission dialog (`tests/smoke.sh:69`'s `ASK-PERMISSION` prompt), `session-relay send` still exits 5, sends nothing, and its message contains `Telegram card`; `tests/smoke.sh` ends with `0 failed`.
  - AC-8.4 (FR-27, FR-28): The README's toolkit table has a `bin/session-cards` row; its new section names every config key (`enabled`, `chat_id`, `wait_minutes`, `token_file`), every hook event in the snippet, and the three human-only setup steps; its security section says question text and up to 300 characters of a command leave the machine. `skills/session-cards/SKILL.md` has frontmatter `name: session-cards` and a description of at most 200 characters.
  - AC-8.5 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

## 8. Risks & Mitigations

| Risk | Likelihood / Impact | Mitigation or contingency |
|---|---|---|
| The Desktop window does not close its dialog when the phone wins (DR-12). | Low / Medium | AC-1.4 checks it live. The answer still lands (V-4); a stale dialog would be cosmetic, and a late desk click has no effect once the call has a result. |
| The race and `PermissionRequest` for `AskUserQuestion` are engine behaviour tested on 2.1.330 and 2.1.332 only (DR-1). | Medium / High | Fail open (FR-10): without the hook's answer the desk dialog still works. Re-run the probe scripts after a Claude Code upgrade. |
| The transcript format changes, so a desk answer is not seen (DR-4). | Medium / Medium | The card then stays open to its deadline and the session flips to unattended; any desk prompt flips it back (FR-15). AC-3.1's fixture uses real transcript lines; the 15 s "not found" line in `hook-errors.log` makes the breakage visible. |
| The broker dies with the session that started it, e.g. a blast-off child's systemd scope (DR-2). | Medium / Low | Every waiting hook restarts it within 5 s (AC-3.3). The offset file prevents replays. |
| Polling files adds up to 0.5 s each way (DR-3). | Certain / Low | Inside NFR-1 and NFR-2's 3 s. |
| Claude does not run `decided` (DR-5). | Medium / Low | The decision stays `open`, still counts as unreviewed, and the review shows no recorded choice. |
| A user back at the desk who neither taps nor prompts misses later questions (DR-6). | Medium / Medium | Every at-once decision sends a notice card with `Wait for me again`; all are reviewed before completion. |
| Claude edits the state files or marks decisions itself; the review gate is not a security boundary (DR-7). | Low / Medium | Marking happens only in `PostToolUse` on real answers; nothing in the CLI marks a review. Stated in the README security section. |
| A blast-off child is closed at its first stop, before any review (DR-7). | High for blast-off / Medium | Decisions persist in the state dir; R-START surfaces them at the next session start in that folder. |
| The plain-command matcher approves something it should not (DR-8). | Low / High | Rejects `$`, backticks, backslashes, line breaks and every unquoted operator; `Bash` only; exact token-prefix match; deny rules and `PreToolUse` guards still run before any permission request. AC-7.3 is the negative table. |
| Folder names and command text reach Telegram's servers; a command can contain a secret (DR-9). | Medium / Medium | 300-character cap, no file contents, `SESSION_CARDS=off` for sensitive work, README warning. |
| Hand-rolled HTTP retry and long polling have bugs a library would not (DR-10). | Medium / Low | Seven methods, all covered against the fake server, including 429 and 500 (AC-3.4). |
| "Adjustable" stops at 45 minutes, and 1905 s to 2700 s is untested (DR-11). | Low / Low | A hook killed by its timeout fails open to the desk (V-8). |
| Two `getUpdates` readers on one token, or a webhook set on the bot, break delivery. Concurrent-reader errors are not in the docs and were not tested live (needs the user's token). | Low / High | One broker under `flock`; `setup` takes the same lock; a `getUpdates` error naming a webhook or a conflict is written to `broker.log` and shown by `session-cards status`. |
| A child that asks early blocks past `session-switcher`'s 180 s wait, or its parent reads a pre-review reply. | Medium / Low | The parent already handles a timeout (exit 2, `bin/session-switcher:142-147`); the skill documents `session-relay read` and `session-cards status`. |
| A held session's hook is frozen past its deadline. | Low / Low | On release it applies whatever is there: an answer if one arrived, else the deadline path. |
| `B-START` conflicts with other injected instructions. | Low / Medium | Phase 7's gotcha requires the conflict check; AC-7.1 pins the text. |

## 9. Testing & Validation

- **Automated.** `tests/cards-smoke.sh` starts `tests/fake-bin/fake-telegram` on a free local port, points `CARDS_API_BASE`, `CARDS_CONFIG` and `CARDS_STATE_DIR` at a temp dir, and drives `session-cards hook` with event JSON on stdin. It needs `python3` only. Run: `tests/cards-smoke.sh`, then `tests/smoke.sh` (unchanged tools must stay green).
- **Live.** AC-1.4, AC-4.5 and AC-6.5 need the real bot, a phone, and real sessions. They are run by a person and recorded in the PR.
- **Re-probe.** After a Claude Code upgrade, re-run `docs/ideas/phone-decision-cards-probe/driver.py` for `perm_hook_wins`, `ask_hook_wins`, `ask_desk_wins` and `perm_late_hook_allow`.

Derived criteria check: empty input (AC-1.3 no config; AC-2.2 Done with nothing ticked), maximum size (AC-2.5, AC-4.3), concurrency (AC-3.3), dependency failure (AC-3.4), permission denied (AC-4.2, AC-5.2), negative path per phase (AC-1.2, AC-1.3, AC-2.4, AC-3.4, AC-4.4, AC-5.5, AC-6.1, AC-7.3, AC-8.3), liveness (`session-cards status` and `broker.log`, AC-5.1).

### Traceability

| FR | Criterion | Check | Test |
|---|---|---|---|
| FR-1, FR-2, FR-25, GC-3, NFR-2 | AC-1.1 | Within 3 s, one tap on Blue yields `allow` with `answers {"Which color?": "Blue"}`; one send, one callback answer, one closing edit | `tests/cards-smoke.sh` |
| FR-9 | AC-1.2 | A tap from another chat is ignored; the right chat is then accepted | `tests/cards-smoke.sh` |
| FR-10, GC-3 | AC-1.3 | No config: exit 0, empty stdout, zero Telegram calls | `tests/cards-smoke.sh` |
| FR-1, FR-2, FR-7 | AC-1.4 | Live: tmux and Desktop both reply `CHOSEN=Blue` after a phone tap; desk dialog closes | manual |
| FR-28, GC-6 | AC-1.5 | `setup --yes` writes the config and prints the snippet with `"timeout": 3000`; no token file exits 1 | `tests/cards-smoke.sh` |
| GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4 | AC-1.6, AC-2.6, AC-3.6, AC-4.6, AC-5.6, AC-6.6, AC-7.5, AC-8.5 | With no network or account, smoke ends `0 failed` with the `constraints` group: stdlib imports, no bypass strings, `set -euo pipefail`, 0700/0600, token absent | `tests/cards-smoke.sh` |
| FR-5 | AC-2.1 | Two questions: no output until both cards are answered | `tests/cards-smoke.sh` |
| FR-4 | AC-2.2 | Taps B, A, Done give `"A, B"`; empty Done is refused | `tests/cards-smoke.sh` |
| FR-3 | AC-2.3 | A reply's text becomes the answer, word for word | `tests/cards-smoke.sh` |
| FR-8 | AC-2.4 | A tap on a closed card gets `This card is closed.`; stray text gets `Reply to a card to answer it.` | `tests/cards-smoke.sh` |
| FR-24, GC-5 | AC-2.5 | 5000-character question: text ≤ 4096, callback data ≤ 64 bytes, no `parse_mode`, no paths | `tests/cards-smoke.sh` |
| FR-7 | AC-3.1 | A `tool_result` for the call's id closes the card as `Answered at the desk`; hook silent | `tests/cards-smoke.sh` |
| FR-29 | AC-3.2 | SIGTERM and SIGKILL of the hook both end the card with `Session ended` | `tests/cards-smoke.sh` |
| FR-25 | AC-3.3 | One broker for two sessions; restart within 6 s; idle exit | `tests/cards-smoke.sh` |
| FR-10 | AC-3.4 | HTTP 500: hook silent at the deadline; HTTP 429: one send after `retry_after` | `tests/cards-smoke.sh` |
| NFR-1, NFR-3 | AC-3.5 | Sends at least 1.0 s apart; first within 3 s | `tests/cards-smoke.sh` |
| FR-6 | AC-4.1 | Bash card shows the command; Approve gives `{"behavior": "allow"}` | `tests/cards-smoke.sh` |
| FR-6 | AC-4.2 | Deny gives `deny` with `Denied by the user on their phone.` | `tests/cards-smoke.sh` |
| FR-24 | AC-4.3 | Command cut to 300 characters; `Write` shows the path, never content | `tests/cards-smoke.sh` |
| FR-30, FR-6 | AC-4.4 | `ExitPlanMode`: no card; text reply to a permission card is refused | `tests/cards-smoke.sh` |
| FR-6, FR-7 | AC-4.5 | Live: Deny leaves no file and closes the desk prompt; Approve creates the file | manual |
| FR-11, FR-12, GC-6 | AC-5.1 | Unanswered question: `deny` naming `decided <id>`, decision `open`, session unattended; window clamped to 45 | `tests/cards-smoke.sh` |
| FR-13 | AC-5.2 | Unanswered permission: `deny`, decision `decided` with choice `denied` | `tests/cards-smoke.sh` |
| FR-14, FR-27 | AC-5.3 | Unattended session: `deny` within 2 s, notice card, decision logged, `status` shows it unattended | `tests/cards-smoke.sh` |
| FR-15 | AC-5.4 | `Wait for me again`, a desk prompt, or an answered question returns the session to waiting | `tests/cards-smoke.sh` |
| FR-16, FR-22, FR-23 | AC-5.5 | `decided` records choice and reason; unknown id exits 1; the built-in prefix is allowed, with `&&` it is not | `tests/cards-smoke.sh` |
| FR-17 | AC-6.1 | `Stop` blocks once with R-STOP; never when `stop_hook_active` or nothing is unreviewed | `tests/cards-smoke.sh` |
| FR-18 | AC-6.2 | A review question waits even when unattended; the deadline gives M-REVIEW | `tests/cards-smoke.sh` |
| FR-19 | AC-6.3 | `Accept` marks `accepted`; other text marks `redo` with a note; unknown ids change nothing | `tests/cards-smoke.sh` |
| FR-20 | AC-6.4 | Reminders on prompt (same session) and session start (same folder); none when clean | `tests/cards-smoke.sh` |
| FR-12, FR-17, FR-19 | AC-6.5 | Live: unanswered question, own decision, blocked stop, review card, Accept recorded | manual |
| FR-21 | AC-7.1 | `SessionStart` prints `B-START` when enabled, nothing when disabled | `tests/cards-smoke.sh` |
| FR-22 | AC-7.2 | A ticked prefix auto-approves `git push origin main` with no card, and logs it | `tests/cards-smoke.sh` |
| FR-23 | AC-7.3 | Eleven operator, substitution, prefix and tool cases are not auto-approved | `tests/cards-smoke.sh` |
| FR-12, FR-22 | AC-7.4 | Unanswered Approvals: M-APPROVALS, unattended, nothing recorded | `tests/cards-smoke.sh` |
| FR-26 | AC-8.1 | Labels: folder; folder plus `sw-<id>`; folder plus `job <name>` | `tests/cards-smoke.sh` |
| FR-25 | AC-8.2 | The broker's pid is outside the session's process tree | `tests/cards-smoke.sh` |
| FR-31 | AC-8.3 | `session-relay send` still exits 5 on a dialog and now mentions the card; old smoke green | `tests/smoke.sh` |
| FR-27, FR-28 | AC-8.4 | README and skill document the tool, config keys, hook events and setup steps | `grep` on `README.md`, `skills/session-cards/SKILL.md` |

## 10. Open Questions

None.
