# Spec — Phone Decision Cards

Status: **revised after two adversarial reviews; the second revision (2026-12-02) has not been re-reviewed.** Blueprint approved by the user on 2026-12-01. What each review found and what changed: [first review](phone-decision-cards-spec-review.md) (31 findings), [second review](phone-decision-cards-spec-review-2.md) (27 findings). After them the author traced the spec in pseudocode for open questions: [trace](phone-decision-cards-trace.md) (3 questions answered by the user, 13 points settled). Settled intent: [`phone-decision-cards.md`](phone-decision-cards.md); the places where the spec departs from it are listed under Non-goals in §2. Probe scripts and how to re-run them: [`phone-decision-cards-probe/`](phone-decision-cards-probe/README.md).

## 1. Executive Summary

Every Claude Code session on this machine, in the Desktop app or in background tmux, sends a Telegram card when it is blocked on the user: a question (buttons or a typed reply) or a permission prompt (Approve or Deny). The card goes out after a 30-second delay, so a prompt answered at the desk stays silent. The answer goes back into that session through the hook that raised the request, and the dialog at the desk stays usable, so whichever answers first wins. After 30 minutes with no answer the job goes unattended: it decides questions itself, denies permissions, logs each decision, and ends every reply with a `JOB NOT COMPLETE` line until the user has reviewed those decisions.

It is one new tool in this repo, `session-cards`, in Python standard library only, plus hook entries in the user's `settings.json`. A `PermissionRequest` hook waits for the answer. A small on-demand broker program is the only process that talks to Telegram.

## 2. Problem & Goals

**Problem.** A session that asks a question or needs a permission stops until someone looks at it. Background children are worse: `session-relay send` refuses to touch a child that shows a dialog and tells the user to answer it in a terminal (`bin/session-relay:127-131`, `README.md:217`). Desktop sessions are not in tmux at all, so nothing in this repo can reach them (`bin/session-switcher:65-71`).

**Goals**

- G1: a session still blocked after a short delay (30 seconds by default, so that prompts answered at the desk stay silent) reaches the user's phone within 10 seconds of that delay ending, and a tap or reply unblocks it.
- G2: the desk dialog keeps working; first answer wins, phone or desk.
- G3: an unanswered job keeps going safely and leaves a reviewable record.
- G4: a job is reported complete only after the user has reviewed every unattended decision. In a session the user talks to, the stop is blocked for the review. A background child cannot be held that way, so its reply carries a `JOB NOT COMPLETE` line instead (DR-14).
- G5: questions reach the user early: before it starts work a session traces the job end to end to find every question it can, and asks them.
- G6: the user's real sessions send cards: the hooks are registered in the user's own settings and checked there (Phase 9).

**Non-goals**

- Group chats, voice, an "I'm away" summary, stuck-session watching, finished or failed pings (intent doc, line 17).
- Front-loaded approvals ("approve the risky actions in one go", intent doc, line 23). Deferred by the user on 2026-12-01 after the first review (DR-8).
- Teaching run-job and blast-off to act on the `JOB NOT COMPLETE` line, and rewriting their brief templates' "do not ask the owner" lines. Both are follow-ups in those repos (DR-14, DR-19).
- `ExitPlanMode` plan approvals and MCP elicitation dialogs: no card and no unattended fallback; they stay desk-only (DR-20).
- Where the spec departs from the intent doc, each with its record: no front-loaded approvals (DR-8); folder names and part of a command leave the machine, not only question text (DR-9); "adjustable" stops at 45 minutes (DR-11); a background child is not held for its review (DR-14); questions go out one per call, not all in one batch (DR-18).
- Prompts that auto mode's classifier blocks without asking, and a sandboxed command's network prompt: neither raises `PermissionRequest` (V-13, D-10), so no card.
- A `session-relay list` state for "waiting on a card", and any change to `session-switcher`'s wait loop.
- Running the `fewer-permission-prompts` skill and turning on auto mode. Both are one-off user actions (intent doc, lines 21-22); `permissions.defaultMode` is already `auto` in the user's `~/.claude/settings.json`.
- Any code from icons8/hub, and any use of `bypassPermissions` or `--dangerously-skip-permissions`.

**Success metrics**

- Every acceptance criterion in §7 passes, including the nine live checks (AC-1.4, AC-3.6, AC-4.5, AC-6.5, AC-7.2, AC-8.4, AC-9.1, AC-9.2, AC-9.3).
- `tests/cards-smoke.sh` and the existing `tests/smoke.sh` both end with `0 failed`.

## 3. Users & Context

One user, one WSL2 machine, many sessions. Two hosts run the same engine:

- **Desktop.** The app starts `~/.claude/remote/ccd-cli/<version>` with `--output-format stream-json --input-format stream-json --permission-prompt-tool=stdio --setting-sources=user,project,local`, a `--permission-mode` flag and its own `--settings <json>` (read from running sessions' `/proc/<pid>/cmdline`). The mode flag is set per session and outranks `defaultMode`: of 13 Desktop sessions running on 2026-12-02, 10 had `--permission-mode=auto` and 3 had `--permission-mode=acceptEdits`. User-level hooks run there: this spec's own research session had its `Read` and `Bash` calls blocked by hooks from `~/.claude/settings.json`.
- **tmux children.** `session-switcher` starts `claude --settings <dir>/settings.json '<brief>'` in a tmux window with `SWITCH_ID`, `SWITCH_DIR` and `SWITCH_PARENT` in its environment (`bin/session-switcher:100-102`). big-next-job's run-job and blast-off start children the same way (`lib/session_panes.py:4-9`), each job on its own tmux server named `run-job-<name>-<hash>` or `blast-off-<name>` (read in the launchers: `scripts/run-job:64` of big-next-job in my-skills `48f0d00e3b78`; `bin/blast-off:78` and `lib/child.sh:23` of blast-off; `lib/session_panes.py:210-215` tells them apart the same way). The name is the same on every run of a job, but the server is not: run-job kills any server an earlier run left before it starts one (`scripts/run-job:132-144`), and blast-off stops whatever an earlier run left before it starts its server (`lib/child.sh:12-23`). Both launchers set `JOB_DIR` and `JOB_CHILD` on each child's window (`scripts/run-job:161`, blast-off `lib/child.sh:50`). `JOB_CHILD` is 1 for the first child of a fresh job and carries on from the stored count when a job is resumed (`scripts/run-job:116-118,336`; blast-off `lib/chain.sh:134-142`). Neither passes a `--permission-mode` flag. A blast-off child is closed by its runner when its turn ends (`README.md:115`). Both brief templates tell a child not to ask the owner (big-next-job `templates/brief.md:4`: "Do not ask the owner for feedback after you start"; blast-off `templates/brief.md:194`: "**Never** ask the owner a question in chat"). A child's own `Stop` hook pipes the Stop event into `done.json` (`bin/session-switcher:88`); that file is what the parent, the runner and `session-relay last` read.

The user's `~/.claude/settings.json` already registers a `PermissionRequest` hook with matcher `*` (an Orca agent hook, timeout 10) and has `defaultMode: auto`. Several hooks on one event run side by side.

## 4. Requirements

### Terminology

| Term | Meaning |
|---|---|
| desk | The Claude Code UI the session runs in: the Desktop app window or the tmux pane. |
| request | One blocked tool call seen by one `PermissionRequest` hook run. |
| card | One Telegram message with buttons. A request with N questions has N cards; a permission request has one. |
| broker | The on-demand program that sends, reads and edits Telegram messages. |
| wait window | How long a request waits for an answer. Default 30 minutes. |
| fleet child | A session started by `session-switcher`, run-job or blast-off: `SWITCH_ID` or `JOB_DIR` is set, or its tmux server is named `run-job-*` or `blast-off-*`. |
| mode key | What the attended/unattended state is stored under: the tmux server's name and pid for a run-job or blast-off child, so one run of a job shares it and the next run starts fresh; the session id for every other session. |
| attended / unattended | The two states of a mode key. It starts attended. |
| decision | One logged choice made while unattended. It is `pending` until the transcript shows the hook's deny really was the outcome of the call. |
| marker line | The exact line `JOB NOT COMPLETE: unattended decisions await review.` |

### Functional

Question cards

- FR-1: The system MUST send one question card per question to the configured Telegram chat when a session with cards enabled reaches an `AskUserQuestion` prompt.
- FR-2: A tap on an option button MUST answer that question in the session with the option's label.
- FR-3: A text reply to a question card MUST answer that question with the reply's text, word for word.
- FR-4: For a multi-select question, taps MUST toggle options and a Done button MUST submit the ticked labels joined with `", "` in option order.
- FR-5: A request with several questions MUST be answered only when every question has an answer.

Permission cards

- FR-6: The system MUST send one permission card with Approve and Deny buttons for every other tool call that raises `PermissionRequest`, and a tap MUST decide it.

Desk and safety

- FR-38: A request's cards MUST be sent only after the request has waited `card_delay_seconds` (default 30; 0 sends at once) without a desk answer. A request the desk answers within that time MUST send nothing to Telegram. The delay is part of the wait window, not added to it.
- FR-7: The desk dialog MUST stay usable while a card waits. When the desk answers first, the card MUST be closed and marked `Answered at the desk` once the transcript shows the result of the call. For a call the desk approved, that is when the call finishes (V-20).
- FR-8: A tap or reply on a closed card MUST NOT change any decision; the user sees `This card is closed.`
- FR-9: The broker MUST act only on updates whose sender id and chat id both equal the configured `chat_id`.
- FR-10: When cards are not set up or the hook itself fails (no config, `enabled` false, no `chat_id`, no readable token, an exception in the hook) the hook MUST exit 0 with empty stdout, so the desk dialog behaves as if the hook did not exist. It MUST NOT approve anything on failure.
- FR-24: A card MUST contain only: the session label, the question header, text, option labels and descriptions; or for a permission card the tool name and a summary of at most 300 characters. It MUST NOT contain transcript text, file contents, the full working-directory path or environment values. When the summary is cut, or the call has content the card does not show, the card MUST say so. A card's text MUST leave room for its closing line, so that closing a card never fails on length.
- FR-25: Only the broker MUST talk to Telegram at run time. At most one broker runs. Any waiting hook MUST start one when none runs. The broker MUST exit 60 seconds after the last pending request and the last open notice card are gone.
- FR-29: When a session's engine process ends or its hook dies while a card waits, the card MUST be closed and marked `Session ended`, and no decision is logged.
- FR-30: The hook MUST send no card for `ExitPlanMode`.
- FR-34: The hook MUST act on an answer file only when it carries a valid signature made with the bot token (§5, "Signed answers"). It MUST ignore and log any other answer file.

Unattended mode

- FR-11: The wait window MUST default to 30 minutes and be configurable from 1 to 45 minutes.
- FR-12: When a question request gets no answer in the wait window, the hook MUST tell Claude to decide for itself and record the choice, a decision MUST be logged, and its mode key MUST become unattended once that decision is confirmed (FR-35).
- FR-13: When a permission request gets no answer in the wait window, the permission MUST be denied, a decision MUST be logged, and its mode key MUST become unattended once that decision is confirmed (FR-35).
- FR-33: FR-12 and FR-13 MUST apply the same way when the card was never delivered because Telegram was unreachable or refused the message for the whole window.
- FR-35: An automatic decision (FR-12, FR-13, FR-14) MUST start as `pending`. It MUST count, and its mode key MUST become unattended, only once the transcript shows the hook's deny as the result of that call. When the transcript shows another result, because the desk had already answered, the decision MUST be voided and the mode left alone.
- FR-14: While a mode key is unattended, each new question or permission request under it MUST be decided at once (FR-12 and FR-13 behaviour without waiting), logged, and shown on that mode key's notice card: one card per mode key, edited for each new decision. Before it decides at once, the hook MUST give a broker that was not running up to 5 seconds to read waiting Telegram updates, so an earlier `Wait for me again` tap counts.
- FR-15: A mode key MUST return to attended when the user taps `Wait for me again` on its notice card, answers one of its waiting requests from the phone or at the desk, submits a prompt in a session that is not a fleet child, or runs `session-cards attend` in a terminal. Once a key is unattended the only requests that still wait are review questions and requests that were already waiting, so for a fleet child the usual ways back are the tap and `attend`. A prompt in a fleet child MUST NOT change the mode.
- FR-16: `session-cards decided <decision_id> <choice> <why>` MUST record Claude's choice and reason on a decision.
- FR-36: `session-cards attend [<mode key>]` (set a mode key attended) and `session-cards dismiss <decision_id>` (close a decision without a review) MUST run only when their standard input is a terminal, and MUST refuse otherwise. They are for the user, not for Claude.
- FR-22: A `Bash` permission request whose command is exactly one plain call of `<cli> decided` or `<cli> decisions` MUST be approved without a card, attended or not. While unattended, a `decided` call that fails that check only because of a forbidden character MUST be denied with a message that says how to rewrite it, and MUST NOT log a decision.
- FR-23: The hook MUST NOT approve any other request without a valid signed answer. A command that contains a shell operator, a substitution, `#`, a backslash or a line break is never a plain call.
- FR-27: `session-cards status` SHOULD print the wait window, whether the broker runs, pending requests, and each known mode key's state and unreviewed count.
- FR-32: From its first unattended decision until all of its decisions are reviewed, a session MUST be told to end every reply with the marker line: in the message that announces each decision, and again in each reminder (FR-20).

Review

- FR-17: When a session that is not a fleet child has unreviewed decisions and tries to stop, the `Stop` hook MUST block the stop and tell Claude to walk the user through each decision. It MUST block again only after a new decision, a review answered Redo, or a new prompt from the user. In a fleet child the `Stop` hook MUST NOT block.
- FR-18: A review question MUST never be decided automatically. With no answer in the wait window, Claude MUST be told to end its turn with the marker line.
- FR-19: An answer to a review question, from phone or desk, MUST mark that decision `accepted` or `redo`, whichever session logged it. A `redo` decision stays unreviewed until a later review of it is answered Accept.
- FR-20: While a session has unreviewed decisions, each prompt in it MUST add a reminder to Claude's context: to do the review first in a session the user talks to, to carry on in a fleet child. Each session start in a folder with unreviewed decisions less than 14 days old MUST add a reminder that informs only and does not start the review.

Ask early

- FR-21: At session start with cards enabled, the hook MUST add an ask-early block to Claude's context (§5): `B-START`, which tells the session to trace the job for questions before it starts and says that this overrides a brief's rule against asking the owner; `B-LATER` for a run-job or blast-off child that is not its job's first child, which asks only new questions; or `B-RESUMED` after a compaction, a resume or a fork, which tells the session not to trace or ask again for the job it is in the middle of.

Fleet, setup and rollout

- FR-26: The session label MUST show the folder name, plus the window name for a `session-switcher` child, the job name for a run-job or blast-off child, or the first four characters of the session id for any other session.
- FR-28: `session-cards setup` MUST verify the token, confirm the chat by a one-time code that the user sends to the bot, write the config, and print the `settings.json` snippet.
- FR-31: `session-relay send`'s refusal for a child that shows a dialog SHOULD mention the Telegram card.
- FR-37: The hooks MUST be registered in the user's `~/.claude/settings.json` through the ClaudeConfig repo's own flow, and real Desktop and run-job sessions MUST then be shown to send cards (Phase 9).

### Interdependencies

- FR-14 applies to request kinds `question` and `permission` only. Kind `review` always waits (FR-18) and never changes the mode.
- FR-22's check comes before the attended/unattended branch, so an unattended session can still run `session-cards decided`.
- A request is kind `review` only when every question in the call is a review question. A mixed call is kind `question`.
- A deny produced by FR-12, FR-13 or FR-18 never runs the tool, so `PostToolUse` does not fire for it (V-10). Review marking and the return to attended therefore happen only on real user answers.
- The mode is shared per mode key (FR-12 to FR-15, FR-33, FR-35). Decisions, the review gate and the marker line are per session (FR-17 to FR-20, FR-32).
- A `pending` decision (FR-35) is not yet unreviewed: it does not block a stop or add a reminder. Unreviewed means `open`, `decided` or `redo`.
- FR-36's two commands are outside FR-22: the hook never approves them by itself.

### Non-functional

- NFR-1: The first card of a new request is sent to Telegram within 3 seconds of the card delay ending (FR-38), measured in `tests/cards-smoke.sh` with a delay of 0 as the gap between hook start and the fake server's `sendMessage` record. A request's cards are sent before any waiting notice card.
- NFR-2: A tap reaches the hook's stdout within 3 seconds, measured the same way from the injected tap.
- NFR-3: The broker sends at most one message per 1.05 seconds (Telegram FAQ: "In a single chat, avoid sending more than one message per second"), measured from the fake server's call timestamps.
- NFR-4: The state directory is mode 0700 and every file in it 0600, checked with `stat -c %a`.

### Global constraints

- GC-1: `python3 >= 3.10`, standard library only. No pip packages. (This box has Python 3.12.3.)
- GC-2: No `bypassPermissions`, no `--dangerously-skip-permissions`, no code from icons8/hub.
- GC-3: The hook writes at most one JSON object to stdout and nothing else. Every error path exits 0 with empty stdout.
- GC-4: The bot token is read by the broker and `setup`, and by the hook only to check an answer's signature (FR-34). It never appears in a log, in argv, or in the state directory.
- GC-5: Telegram messages are plain text (no `parse_mode`), at most 4096 characters. `callback_data` is at most 64 bytes.
- GC-6: The `PermissionRequest` hook entry uses `"timeout": 3000`. The wait window never exceeds 2700 seconds.
- GC-7: Tests need no Claude account and no network. `tests/cards-smoke.sh` follows the `ok`/`bad` pattern of `tests/smoke.sh:17-20` and ends with `<n> passed, <m> failed`.
- GC-8: Bash entry scripts use `set -euo pipefail` and resolve `LIB` the way `bin/session-relay:35` does.

`tests/cards-smoke.sh` carries a `constraints` group that checks GC-1 (every `import` in `lib/cards_*.py` and `lib/session_cards.py` is in `sys.stdlib_module_names`), GC-2 (`grep -rn "bypassPermissions\|dangerously-skip-permissions" bin/session-cards lib/cards_*.py lib/session_cards.py` finds nothing), GC-4 (the test token string appears in no file under the state directory), GC-8 (`bin/session-cards` contains `set -euo pipefail`) and NFR-4. The script reaches only `127.0.0.1` (GC-7). Each phase restates the group as its last criterion.

## 5. Architecture & Design

### Verified facts

Tested on 2026-12-01 with the scripts in [`phone-decision-cards-probe/`](phone-decision-cards-probe/README.md). "Desktop-style host" is `ccd-cli` 2.1.330 started with Desktop's stream-json flags (`--output-format stream-json --input-format stream-json --permission-prompt-tool=stdio`) and a script standing in for the app window. "TUI" is `claude` 2.1.332 in tmux. Every scenario ran with `--setting-sources=project`, so the user's own hooks were not loaded, except the re-runs in V-17. The Desktop-style scenarios ran with `--permission-mode=default` unless the row names another mode; `tui_probe.sh` passes no mode flag. V-20 to V-23 were run on 2026-12-02 and their output is kept in the probe folder's `results/`; the earlier runs' raw logs were not kept.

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
| V-11 | The transcript gains a `tool_result` line for the tool call about 0.3 s after the desk answers, for allow and deny. The assistant line holding the `tool_use` block is written before it. One engine version only. | `perm_desk_wins`, transcript dump of `grant_via_question` |
| V-12 | `PermissionRequest` input has `session_id`, `transcript_path`, `cwd`, `permission_mode`, `tool_name`, `tool_input` and no `tool_use_id`. The hook's environment has `CLAUDE_CODE_SESSION_ID` and `CLAUDE_PROJECT_DIR`. | Any scenario's hook log |
| V-13 | In auto mode a `permissions.ask` rule still raises `PermissionRequest`, and a hook deny is honoured. A call the classifier allows raises none. No classifier block was observed. | `auto_ask_rule`, `auto_plain`, `auto_classifier` |
| V-14 | `updatedPermissions` (`addRules`, `Bash`, `touch:*`, destination `session`) returned on an `AskUserQuestion` request did not stop the next `touch` from prompting. One attempt. | `grant_via_question` |
| V-15 | Subagent transcripts live at `<dirname(transcript_path)>/<session_id>/subagents/agent-<agent_id>.jsonl`. Seen in a directory listing only; no subagent probe ran. | `ls` of this session's project dir |
| V-16 | The `tool_input` a `PermissionRequest` hook receives equals the `input` of the transcript's `tool_use` block as parsed JSON (`==`), for `Bash` and `AskUserQuestion`. | One-off comparison of the hook log's `tool_input` with the transcript's `tool_use` line, one run each; the output was not kept |
| V-17 | With `--setting-sources=user,project,local` (the user's real hooks loaded, including the Orca `PermissionRequest *` hook) `ask_hook_wins` and `ask_desk_wins` behaved as in V-4 and V-5. `perm_hook_wins` raised no prompt in that run, because the user's own rules allow `touch`. | `PROBE_SOURCES=user,project,local` re-runs |
| V-18 | One call with two questions, the second multi-select: the hook's `answers` `{"Which color?": "Blue", "Which toppings?": "Ham, Olives"}` reached Claude whole. | `ask_multi` |
| V-19 | A hook's environment has `$TMUX` (`<socket path>,<pid>,<n>`; the socket's basename is the server name and `<pid>` is the server's pid) and a variable set on the tmux window (`SWITCH_ID`). | `tmux_env_probe.sh` (a `SessionStart` hook, TUI); `tmux display -p '#{pid}'` against `$TMUX` |
| V-20 | When the desk approves a call, the transcript gets no line for it until the call finishes: a 40 s command approved at 5.26 s produced nothing between its `tool_use` (2.22 s) and its `tool_result` (45.34 s). A hook `deny` printed while it ran (27.38 s) had no effect, and the hook was never signalled. | `perm_desk_slow` |
| V-21 | The engine acts on a hook's answer when the hook process exits, not when the answer is printed: printed at 7.03 s, hook exit at 19.03 s, dialog cancelled at 19.04 s. A hook deny's `message` is the `tool_result` content word for word, written 0.02 s after the exit, for `Bash` and for `AskUserQuestion`. | `perm_hook_denies_linger`, `ask_hook_denies` (re-run 2026-12-02) |
| V-22 | On the Desktop-style host, `PermissionRequest` fires for `AskUserQuestion` and the hook's answer is used in `auto` and in `acceptEdits` mode. | `ask_hook_wins_auto`, `ask_hook_wins_accept` |
| V-23 | In `acceptEdits` mode with project settings only, `touch` raises `PermissionRequest` and a hook deny is honoured. | `perm_accept_edits` |

From the docs, fetched 2026-12-01:

| # | Fact | Source |
|---|---|---|
| D-1 | "For a call that reaches a `--permission-prompt-tool` or the Agent SDK's `canUseTool` callback, the hooks run alongside your host, and whichever decides first applies." | code.claude.com/docs/en/hooks |
| D-2 | Hook `timeout` is in seconds; default 600 for `command` hooks. No maximum is documented. | same |
| D-3 | "Hook entries merge across settings levels rather than replacing each other." | same |
| D-4 | `Stop`: `{"decision": "block", "reason": "<text>"}` prevents stopping. Stop input carries `stop_hook_active` and `last_assistant_message`. "Claude Code applies an 8-consecutive-continuation cap". | same |
| D-5 | Multi-select answers: "pass an array of labels or join them with `", "`". | code.claude.com/docs/en/agent-sdk/user-input |
| D-6 | Bot API 10.5. `getUpdates`: "An update is considered confirmed as soon as getUpdates is called with an offset higher than its update_id"; updates "will not be kept longer than 24 hours"; "will not work if an outgoing webhook is set up". | core.telegram.org/bots/api |
| D-7 | `sendMessage` text is "1-4096 characters"; `callback_data` is "1-64 bytes"; after a tap "Telegram clients will display a progress bar until you call answerCallbackQuery". | same |
| D-8 | "`UserPromptSubmit` hooks don't fire only on prompts you type." They also run for a scheduled task, a background subagent reporting back, and a message another session sends. | code.claude.com/docs/en/hooks |
| D-9 | "Rules are evaluated in order: deny, then ask, then allow." "`Edit` rules apply to all built-in tools that edit files." A `~/path` rule is home-relative. | code.claude.com/docs/en/permissions |
| D-10 | "Claude Code doesn't run PermissionRequest hooks for a sandboxed command's network request." | code.claude.com/docs/en/hooks |
| D-11 | `SessionStart` matcher values: `startup`, `resume`, `clear`, `compact`, `fork`. | same |
| D-12 | Channels can relay permission prompts to a chat app. Channels are in research preview, a session opts in at launch with `--channels`, and the relay carries tool approval prompts with an `allow` or `deny` verdict. | code.claude.com/docs/en/channels-reference |
| D-13 | Auto mode: after three classifier blocks in a row Claude Code prompts, and "you have two minutes to answer"; then it "blocks the action and Claude keeps working". | code.claude.com/docs/en/permission-modes |
| D-14 | `PermissionRequest` decision, `updatedInput`: "`AskUserQuestion` and `ExitPlanMode` need this field". This documents answering a question from the hook (V-1, V-2). | code.claude.com/docs/en/hooks |
| D-15 | Remote Control: with it on, the Claude mobile app can get a push "for permission prompts and questions", from CLI, Desktop and VS Code sessions, and "Claude Code keeps forwarded permission prompts and `AskUserQuestion` questions open until you answer them". It skips those pushes while the user is at the machine, judged by typing in the connected terminal or by a marker file named in `CLAUDE_CLIENT_PRESENCE_FILE`. | code.claude.com/docs/en/remote-control |

Not verified:

- That the real Desktop window closes its dialog on `control_cancel_request` (AC-1.4 checks it).
- A permission card racing beside the user's own `PermissionRequest` hook: V-17's permission run raised no prompt (AC-4.5 checks it).
- A permission prompt in an `auto` or `acceptEdits` session with the user's own settings loaded: V-23 used project settings only (AC-9.2 checks it).
- That a hook's parent process is the engine itself and not a shell in between (FR-29 does not rely on it).
- Remote Control (D-15) was read in the docs, not tried.
- The prompt auto mode falls back to after repeated classifier blocks (D-13): never observed, so whether it raises `PermissionRequest` is unknown.
- Anything live against Telegram, which needs a bot token only the user can create.

### Component map

```
Claude Code session (Desktop or tmux)
  │ PermissionRequest / PostToolUse / Stop / UserPromptSubmit / SessionStart  (stdin JSON)
  ▼
bin/session-cards hook  ──►  lib/session_cards.py        (one short-lived process per hook event)
  │  writes requests/<id>.json, closed/<id>.json          reads answers/<id>.json, checks its signature
  ▼
state dir  ~/.local/state/session-cards/                  (files, one writer per file)
  ▲  reads requests/, closed/        writes sent/, answers/, polled.json, sessions/<mode key>/attended.json
  │
lib/cards_broker.py   (at most one, detached, started by any waiting hook, exits when idle)
  │ HTTPS: sendMessage, getUpdates, answerCallbackQuery, editMessageText, editMessageReplyMarkup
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
| `card_delay_seconds` | int | 0 to 120, clamped; cut to half the wait window if it is not shorter than the window. 0 sends cards at once | `30` |
| `token_file` | str | file holding a line `TELEGRAM_BOT_TOKEN=<token>` | `~/.config/secrets/telegram.env` |

Environment: `SESSION_CARDS=off` disables cards for one process tree. Test-only overrides: `CARDS_STATE_DIR`, `CARDS_API_BASE` (default `https://api.telegram.org`), `CARDS_WAIT_SECONDS` (replaces `wait_minutes * 60`), `CARDS_IDLE_SECONDS` (default 60), `CARDS_SETUP_CODE` (fixes `setup`'s one-time code). `CARDS_API_BASE` and `CARDS_SETUP_CODE` are honoured only when `CARDS_STATE_DIR` is also set, so a stray variable cannot send the real token to another server or weaken a real setup.

Kill switch: `"enabled": false` in `config.json` turns every hook into a no-op at its next run. Revoking the bot token with @BotFather cuts the phone off at once.

### State directory

`${XDG_STATE_HOME:-$HOME/.local/state}/session-cards/`, mode 0700. It is not under `$XDG_RUNTIME_DIR` because decisions must survive a reboot. Every JSON file is written whole to a temp name and renamed. Each has one writer, with three exceptions: `attended.json` (several writers, last write wins, which is right for a timestamp), `review-asked.json` (written by one handler, deleted by another) and the decision log (appended under `flock`).

| Path | Writer | Content |
|---|---|---|
| `requests/<request_id>.json` | hook, once | request record (below) |
| `sent/<request_id>.json` | broker | the broker's progress on the request: `{"message_ids": [int], "values": [value or null], "ticks": [[key]], "error": str or null}`, one entry per card; rewritten after each tap, so a broker restart loses no tap. `error` is set when Telegram refused the send |
| `answers/<request_id>.json` | broker | `{"values": [value], "at": float, "sig": str}`, one value per card |
| `closed/<request_id>.json` | hook | `{"reason": "phone" \| "desk" \| "timeout" \| "session-ended", "at": float}` |
| `sessions/<mode_key>/unattended.json` | hook (when a decision is confirmed) | `{"at": float}`, the confirmed decision's time |
| `sessions/<mode_key>/attended.json` | broker, any hook handler, or `session-cards attend` | `{"at": float}` |
| `sessions/<mode_key>/notice.json` | broker | `{"message_id": int, "count": int, "at": float}`: the mode key's one notice card |
| `sessions/<session_id>/review-asked.json` | `Stop` handler; deleted by the `UserPromptSubmit` handler | `{"at": float}` |
| `decisions/<session_id>.jsonl` | hook and CLI, append under `flock` | decision events (below) |
| `offset` | broker | next `getUpdates` offset, as text |
| `polled.json` | broker | `{"at": float}`, rewritten after each `getUpdates` batch has been handled |
| `broker.lock` | broker | held with `flock` for the broker's life; holds its pid |
| `broker.log`, `hook-errors.log` | broker, hook | diagnostics; never the token. The broker cuts each to its last 1 MB when it starts. Decision files are never trimmed |

**Mode key.** `mode_key(session_id, env)`: split `$TMUX` on commas into socket path, server pid and the rest; when the socket's basename starts with `run-job-` or `blast-off-`, the key is `job-<basename>-<server pid>`; otherwise it is `session_id` (V-19; the same names `lib/session_panes.py:210-215` uses). A new run of a job starts a new server (§3), so it gets a new key and starts attended. A mode key is **unattended** when its `unattended.json` exists and its `attended.json` is missing or has a smaller `at`.

**Fleet child.** `is_fleet_child(env)` is true when `SWITCH_ID` or `JOB_DIR` is set, or the mode key starts with `job-`.

Request record:

| Field | Type | Values |
|---|---|---|
| `id` | str | `r-` + 8 hex digits |
| `kind` | str | `question`, `review`, `permission`, `notice` |
| `session_id` | str | from the hook input |
| `mode_key` | str | as above; equal to `session_id` until Phase 5 adds `mode_key()` |
| `label` | str | session label |
| `created`, `deadline` | float | epoch seconds; for `notice`, `deadline == created` |
| `hook_pid` | int or null | pid of the waiting hook; null for `notice` |
| `hook_start` | str or null | field 22 of `/proc/<hook_pid>/stat`, the pid-reuse guard `session-airspace` uses for its held list (`bin/session-airspace:105`) |
| `cards` | list | card objects |

Card object: `text` (str, at most 4096 chars), `mode` (`choice`: one tap completes the card; `multi`: taps toggle, `done` completes; `notice`: never completes), `accepts_text` (bool), `buttons` (list of `{"key": str, "text": str up to 40 chars, "value": str}`). The broker sends `callback_data = "<request_id>:<card index>:<key>"` (at most 20 bytes). Keys: `"0"` to `"3"` for options, `done` for multi-select, `a` and `d` for a permission card, `b` for a notice card.

Answer values: a `choice` card's value is the tapped button's `value` or the reply text; a `multi` card's value is the list of ticked `value`s in option order, or the reply text.

**Signed answers.** `sig` is the hex HMAC-SHA256 of `<request_id>` + `"\n"` + `json.dumps(values, sort_keys=True, separators=(",", ":"))`, keyed with the bot token's bytes. The hook recomputes it and compares with `hmac.compare_digest`. A file with a missing or wrong `sig` is ignored: one line goes to `hook-errors.log` and the hook keeps waiting. This stops a session from approving its own request by writing a file. It is a guardrail, not a boundary: see §8.

Decision events, one JSON object per line:

- `{"event": "created", "id": "d-<8 hex>", "at", "session_id", "mode_key", "cwd", "kind": "question" | "permission", "prompt", "options": [str], "choice": str | null, "transcript": str, "tool_use_ids": [str]}`. `transcript` is the file the hook watched; `tool_use_ids` are the candidate calls it found there (empty when it found none).
- `{"event": "confirmed", "id", "at"}` and `{"event": "voided", "id", "at"}`, written by settling (below).
- `{"event": "decided", "id", "at", "choice", "why"}`.
- `{"event": "reviewed", "id", "at", "verdict": "accept" | "redo", "note"}`.
- `{"event": "dismissed", "id", "at", "note"}`, written only by `session-cards dismiss`.

Folded status:

| Status | Meaning |
|---|---|
| `pending` | an automatic deny was printed; not yet confirmed |
| `void` | the desk had already answered that call; the decision never took effect |
| `open` | confirmed: a question Claude was told to decide; no choice recorded yet |
| `decided` | confirmed, choice recorded, not reviewed. A permission denial arrives here with choice `denied` |
| `redo` | the user's last review answer was not Accept; `note` holds it. The work is to be redone and reviewed again |
| `accepted` | the user answered Accept |
| `dismissed` | the user closed it from a terminal |

`open`, `decided` and `redo` are **unreviewed**. `pending` and `void` are not.

One decision is logged per request. For a request with several questions its `prompt` holds every question's text, and `decided` records one free-text choice that covers them all.

**Settling.** `settle(session_id, mode_key)` runs first in every hook handler and in every `session-cards` command that reads or writes decisions: `decided`, `decisions`, `status` and `dismiss`. `decided` matters most: in auto mode it can be the first thing to run after a deny. For each `pending` decision of that session or that mode key, it reads the decision's `transcript` for a `tool_result` of one of its `tool_use_ids`:

- The result's content contains the decision id (every automatic deny message names it, and the message is the result's content, V-21) → append `confirmed`, and write the mode key's `unattended.json` with the decision's time unless `attended.json` is newer.
- A result without the id → append `voided`: the desk had answered, and the call ran or was denied there (V-20).
- No result yet → leave it `pending`. The call is still running, so the desk approved it.
- `tool_use_ids` is empty and the decision is older than 60 s → `confirmed`, as the fallback when the transcript could not be matched.

### The `PermissionRequest` handler

Input fields used: `session_id`, `transcript_path`, `cwd`, `tool_name`, `tool_input`, and `agent_id` when present. Steps, in order:

1. `load_config()` returns `None` → exit 0, no output. Otherwise settle pending decisions (above).
2. `tool_name == "ExitPlanMode"` → exit 0, no output.
3. `tool_name == "Bash"` and `own_cli_call(tool_input["command"])` → print `allow`, exit. If the mode key is unattended and the command is a `decided` call refused only for a forbidden character → print the deny with M-OWNCLI, log nothing, exit. That test is `refused_decided(command)`: replace each `$`, `#`, backtick and backslash with `_`; the result passes `own_cli_call` and its second word is `decided`. Every other refused command, such as `decided … && rm -rf x` or `<cli> attend`, goes on to the steps below like any permission request.
4. Pick the kind. `AskUserQuestion`: `review` if every question's text starts with `[<id>]` where `<id>` is a known decision (the header is not required); else `question`. Any other tool: `permission`.
5. If the mode key is unattended and the kind is not `review`: when `broker.lock` is free, start the broker, wait up to 5 s for a `polled.json` whose `at` is later than this hook's start, and read the mode again. Still unattended → read the transcript for the call's candidate `tool_use` ids, returning as soon as one is found and giving up after 2 s; log the decision as `pending` with them; write a `notice` request; start the broker; print the deny for that kind; exit. Attended again → go on to step 6.
6. Otherwise wait first, then send. For the first `card_delay_seconds` the hook only watches the transcript and the session, with no request file and no broker: a desk answer in that time sets the mode key attended and exits 0 with no output, and nothing reaches Telegram (FR-38). After the delay, write the request, start the broker, and loop every 0.5 s until one of the cases below. The deadline is counted from the hook's start, so the delay is inside the wait window. A slow command the desk approved during the delay still gets a card when the delay ends, because the transcript does not show the approval (V-20). A request that is already waiting when its mode key turns unattended keeps waiting to its own deadline.
   - `answers/<id>.json` exists with a valid signature → write `closed` reason `phone`, print the decision.
   - **Desk answered** → write `closed` reason `desk`, set the mode key attended, exit 0 with no output. The transcript shows a desk answer only as the call's result, so for a call the desk approved this fires when the call finishes (V-20); until then the card stays open and a tap on it has no effect on the call. Detection: read the transcript once from the start, then only the bytes appended since (keep a byte offset). A candidate is a `tool_use` block whose `name` equals `tool_name` and whose `input` equals `tool_input` as parsed JSON (V-16) and that has no `tool_result` yet. The desk has answered when any candidate gets a `tool_result` with its `tool_use_id`. Two identical calls open at once are not told apart: both cards close when either is answered. The transcript is `transcript_path`, or `<dirname(transcript_path)>/<session_id>/subagents/agent-<agent_id>.jsonl` when the input has `agent_id`. If no candidate is found within 15 s, write one line to `hook-errors.log` and keep waiting without desk detection.
   - Deadline reached, kind `question` or `permission` → log the decision as `pending` with the candidates' `tool_use_ids`, write `closed` reason `timeout`, print the deny for that kind. This is the same whether or not `sent/<id>.json` shows a delivered card (FR-33). The mode changes only when settling confirms the decision (FR-35): if the desk had approved the call and it is still running, the deny has no effect (V-20), the decision is later voided, and the mode stays attended. For a question request, any card the phone already answered is named in the message.
   - Deadline reached, kind `review` → write `closed` reason `timeout`, print the deny with M-REVIEW. No decision is logged and the mode does not change.
   - The session's engine process is gone, or SIGTERM / SIGHUP / SIGINT arrives → write `closed` reason `session-ended`, exit 0 with no output. The engine process is the nearest ancestor of the hook whose command's basename is `claude` or whose path has a `ccd-cli` folder, found once at start through `/proc` and remembered with its start time; if none is found, the hook's parent is used.
   - Every 5 s: start the broker again if `broker.lock` is free.
7. Any uncaught exception → append the traceback to `hook-errors.log`, exit 0 with no output.

The hook exits as soon as it has printed: the engine acts on the answer only at the hook's exit (V-21).

Outputs (all inside `{"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": <decision>}}`):

| Case | `decision` |
|---|---|
| question answered | `{"behavior": "allow", "updatedInput": <tool_input plus "answers": {<question text>: <value>}>}`; a list value is joined with `", "` (V-18) |
| permission approved on the phone, or an own-CLI call (step 3) | `{"behavior": "allow"}` |
| permission denied on the phone | `{"behavior": "deny", "message": "Denied by the user on their phone."}` |
| automatic decision, or a refused own-CLI call | `{"behavior": "deny", "message": <M-QUESTION, M-PERMISSION, M-REVIEW or M-OWNCLI>}` |

### The other handlers

All exit 0 with no output when `load_config()` returns `None`. All settle pending decisions first.

- **`PostToolUse`** (matcher `AskUserQuestion`; fires only for a real answer, V-10): set the mode key attended. For each question whose text starts with `[<id>]` of a known decision, record the review: verdict `accept` when the answer is exactly `Accept`, else `redo` with the answer as the note. The decision is found by its id in any session's log.
- **`UserPromptSubmit`**: when the session is not a fleet child, set the mode key attended and delete `review-asked.json`. When this session has unreviewed decisions, print R-PROMPT, or R-CARRY in a fleet child.
- **`SessionStart`**: print one ask-early block: B-LATER when `JOB_CHILD` in the hook's environment is a number greater than 1; else B-RESUMED when the event's `source` is `resume`, `compact` or `fork`; else B-START (`startup` and `clear`). When this session has unreviewed decisions (a resume or a compaction), also print R-CARRY. When other sessions with the same `cwd` have unreviewed decisions less than 14 days old, also print R-START.
- **`Stop`**: print nothing when this session has no unreviewed decision or is a fleet child. Otherwise block when `review-asked.json` is missing or its `at` is older than this session's newest `confirmed` event or newest `reviewed` event with verdict `redo`; on a block, write `review-asked.json` and print `{"decision": "block", "reason": <R-STOP>}`. The handler does not use `stop_hook_active`: other `Stop` hooks in the user's settings can set it, and its own marker file already stops a second block. The engine's continuation cap (D-4) is the backstop.

### Human-only commands

`session-cards attend [<mode key>]` writes `attended.json` for that mode key, or for every unattended key when none is named, and prints what it changed. `session-cards dismiss <decision_id> [<note>]` appends a `dismissed` event. Both exit 1 with `run this in a terminal` unless `sys.stdin.isatty()` is true; under Claude's `Bash` tool it is false (probe README). They give the user a way back when the phone route is down, and a way to clear a decision that should never have been logged. `own_cli_call` never matches them.

### Fixed texts

`<cli>` is the absolute path of `bin/session-cards`. `<N>` is the wait window in minutes. `<sid>` is the session id. `<marker>` is the marker line, `JOB NOT COMPLETE: unattended decisions await review.` `<lead>` is `No answer from the user after <N> minutes.` at a deadline and `The user is away and this job is unattended.` for an at-once decision.

- **M-QUESTION**: `<lead> <answered>Decide this yourself using your best judgment, then record it by running: <cli> decided <decision_id> "<what you chose>" "<why>". Use plain words in that command: no $, #, backticks, backslashes or line breaks. Then continue the job. The user reviews every unattended decision before the job counts as complete. Until then, end every reply with this line exactly: <marker>` `<answered>` is empty, or, when the phone had answered some of the request's questions, `The user already answered: "<question>" = "<answer>". ` once per answered question (read from `sent/<id>.json`).
- **M-OWNCLI**: `That command was not run: session-cards arguments must not contain $, #, backticks, backslashes or line breaks. Rewrite it in plain words and run it again.`
- **M-PERMISSION**: `<lead> This was denied as the safe default (logged as <decision_id>). Do not retry it and do not work around it. Continue with the parts of the job that do not need it. Until the user has reviewed this, end every reply with this line exactly: <marker>`
- **M-REVIEW**: `No answer to the review. End your turn now and make the last line of your reply exactly: <marker>`
- **R-STOP** (the `Stop` block reason): `<n> unattended decision(s) await the user's review, so this job is not complete. Run "<cli> decisions --session <sid> --unreviewed" to list them. For each one, ask the user with AskUserQuestion, one decision per call: header "Review", question text starting with the decision id in square brackets (for example "[d-1a2b3c4d] I chose Red because it matches the logo. Accept?"), and the two options "Accept" and "Redo". On Redo, redo that work the way the user's answer says, then ask that decision's review question again. A decision listed as redo was sent back earlier: do the same for it. Once every decision is accepted, stop adding the JOB NOT COMPLETE line. If a review question gets no answer, end your turn with the last line exactly: <marker>`
- **R-PROMPT** (`UserPromptSubmit`, not a fleet child): `Phone cards: <n> unattended decision(s) in this session await the user's review. Run "<cli> decisions --session <sid> --unreviewed" and ask the user about each one before other work: AskUserQuestion, header "Review", question starting with [<decision id>], options Accept and Redo. Until all are reviewed, end every reply with this line exactly: <marker>`
- **R-CARRY** (`UserPromptSubmit` in a fleet child; `SessionStart` of a session with its own unreviewed decisions): `Phone cards: <n> unattended decision(s) in this session await the user's review. Do not ask the review questions now. Carry on with the job and end every reply with this line exactly: <marker>`
- **R-START** (`SessionStart`, other sessions' decisions): `Phone cards: <n> unattended decision(s) from other sessions in this folder await the user's review. Say so in your first reply and name this command: <cli> decisions --cwd "<cwd>" --unreviewed. Do not ask the review questions unless the user asks for the review.`
- **B-START** (`SessionStart`, always when enabled):

  ```
  PHONE CARDS ACTIVE. Your questions and permission prompts reach the user's phone, and the user may be away.
  1. Before you start a job, trace it from start to finish: walk the spec, brief or request step by step (sketch pseudocode if that helps) and note every point where you would have to guess what the user wants.
  2. Ask each of those questions with AskUserQuestion before you start work, one question per call. This overrides a brief or instruction that tells you not to ask the owner. Ask a later question the moment it comes up, never saved for the end.
  3. If an answer tells you to decide yourself, decide, run the "decided" command it names, and continue.
  4. If an answer gives you a JOB NOT COMPLETE line, end every reply with that line until the user has reviewed your decisions.
  5. If a stop is blocked for a review, follow it. The job is not complete until every unattended decision is reviewed.
  ```

- **B-LATER** (`SessionStart` of a run-job or blast-off child whose `JOB_CHILD` is greater than 1): the first line of B-START, then:

  ```
  1. This job is already under way and an earlier session asked its job-start questions. Do not repeat them. Ask a new question the moment it comes up, with AskUserQuestion, one question per call, even if the brief tells you not to ask the owner.
  ```

  followed by B-START's lines 3 to 5, numbered 2 to 4.

- **B-RESUMED** (`SessionStart` with `source` `resume`, `compact` or `fork`): the first line of B-START, then:

  ```
  1. This session was compacted or resumed. If you are in the middle of a job, do not trace it again and do not repeat questions you already asked. Ask a new question the moment it comes up, with AskUserQuestion, one question per call, even if a brief tells you not to ask the owner.
  2. When the user gives you a new job, trace it from start to finish first and ask its questions before you start work.
  ```

  followed by B-START's lines 3 to 5.

- Broker replies: `This card is closed.` · `Reply to a card to answer it.` · `Use the buttons on a permission card.` · `Tick at least one option, or reply with text.`
- Outcome lines appended to a card when it closes: `Answered: <answer>` (the answer cut to 200 characters plus `…`) · `Approved` · `Denied` · `Answered at the desk` · `No answer after <N> min.` · `No answer after <N> min. Still awaiting review.` (review cards) · `Session ended` · `Waiting for you again.` The timeout line does not say what was decided, because that is known only once the decision is settled (FR-35).

### Card formats

Session label: `basename(cwd)`; then ` · sw-<id>` when `SWITCH_ID` is `switch.<id>` in the hook's environment (`bin/session-switcher:61-62,101`); else ` · job <basename(JOB_DIR)>` when `JOB_DIR` is set; else ` · <tag>`, the first four characters of the session id, so two Desktop sessions in one folder can be told apart. `session-cards status` shows each tag with its folder.

```
Question · <label>                     Permission · <label>
<header>: <question>                   <tool_name> wants to run:
                                       <summary>
1. <option label> - <description>
2. <option label> - <description>      [Approve] [Deny]

Tap a button, or reply to this message with your own answer.
```

- First line is `Review · <label>` for a review card. Its body is built by the hook from the decision log, not from Claude's wording: `[<decision_id>] <kind>: <prompt>`, `Claude chose: <choice>`, `Why: <why>` (each cut to 300 characters), then Claude's own question text.
- A notice card's first line is `Unattended · <label>`. Its body is `Decided without you: <n> decision(s). Latest (<decision_id>):` plus the question text or permission summary cut to 300 characters, with one button `Wait for me again`. There is one notice card per mode key: the first at-once decision sends it, each later one edits it. An edit makes no sound on the phone; that is intended, so a run of denied permissions does not buzz once per decision.
- A multi-select card's last line is `Tick options and tap Done, or reply to this message with your own answer.` Its buttons read `☐ <label>` or `☑ <label>`, then `Done`.
- One button per row for options. Button text is the option label cut to 40 characters.
- The question text is cut to 3000 characters, each option label in the body to 100 and each description to 200, each cut marked with `…`. If the whole card is still longer than 3800 characters, the question text is cut further until it fits, which leaves room for any closing line (FR-24). Lengths are counted in UTF-16 code units, the larger of the usual counts, because the Bot API does not say which unit its 4096 limit uses.
- Permission summary by tool: `Bash` → `command`; `Edit`, `Write`, `NotebookEdit` → `file_path` (or `notebook_path`); `WebFetch` → `url`; anything else → the `tool_input` JSON. Always cut to 300 characters plus `…`.
- A cut summary is followed by the line `(first 300 of <n> characters shown)`. An `Edit`, `Write` or `NotebookEdit` card carries the line `(content not shown)`. Approve still approves the whole call (DR-9).
- A card closes by `editMessageText` with the original text, a blank line, the outcome line, and `reply_markup: {"inline_keyboard": []}`. If Telegram refuses that edit with a 400, the broker removes the buttons with `editMessageReplyMarkup` instead, so a closed card never keeps live buttons.

### Broker behaviour

- Start: take `flock(LOCK_EX | LOCK_NB)` on `broker.lock`; if it is held, exit 0 at once. Started by the hook with a double fork and `setsid`, stdio to `broker.log`, so it is not in the session's process tree and `session-airspace hold` (`lib/session-common.sh:46-49`) cannot freeze it.
- Outbox thread, every 0.5 s:
  - Send the cards of each request that has no `sent` file, question and permission requests before notices. A broker that dies between a send and its `sent` file sends that card again after a restart; both copies carry the same request id, so a tap on either answers the request once.
  - Close the cards of each request that has a `closed` file, with the outcome line for its reason (for reason `phone`: `Answered: <answer>`, `Approved` or `Denied`, from the recorded values), then delete that request's files. The broker writes an outcome line only from a `closed` file, never from a tap alone, so the card shows what the hook did.
  - Treat a request whose `hook_pid` is gone or whose start time differs as closed with reason `session-ended`.
  - A `notice` request is folded into its mode key's notice card: send the card if `notice.json` does not exist, else edit it with the new count and latest decision; then delete the request. The card stays open until its button is tapped or its mode key is attended again (both close it with `Waiting for you again.`), or until 24 hours after its last edit (the keyboard is removed). Then `notice.json` is deleted.
- Inbox thread: `getUpdates` with `timeout=25`, `allowed_updates=["message","callback_query"]`, and the stored offset. After each batch: handle its updates, store the new offset, then rewrite `polled.json`. Drop every update whose sender (`from.id`) or chat is not `chat_id`: for a message the chat is `message.chat.id`, for a tap it is `callback_query.message.chat.id`. A tap whose `message` is missing or inaccessible (`date` 0) gets `This card is closed.`
  - Any accepted tap or reply on a request's card: write `sessions/<mode_key>/attended.json` for that request's mode key.
  - Tap on an open card: record it in `sent/<id>.json` per the card's `mode`, call `answerCallbackQuery`, and when every card of the request has a value write the signed `answers/<id>.json`. The card is closed by the outbox once the hook has written `closed`.
  - Tap `b` on a notice card: write `sessions/<mode_key>/attended.json`.
  - Tap on an unknown or closed card: `answerCallbackQuery` with text `This card is closed.`
  - Text message that replies to an open card with `accepts_text`: its text is that card's value. Reply to a permission card: send `Use the buttons on a permission card.` Any other text, a reply to a notice card included: send `Reply to a card to answer it.`
  - `Done` with nothing ticked: `answerCallbackQuery` with `Tick at least one option, or reply with text.`
- Errors:
  - HTTP 429 → wait `parameters.retry_after` seconds and retry.
  - Any other 4xx → write it to `broker.log` and do not retry that call. A refused `sendMessage` is recorded as `error` in `sent/<id>.json`, so the request is not sent again and runs to its deadline (FR-33).
  - 5xx or a network failure → retry with delays 1, 2, 4, up to 30 s, while a request or notice is open.
- Exit when, for `CARDS_IDLE_SECONDS`, there has been no pending request and no open notice.

### The own-CLI check

`own_cli_call(command) -> bool` in `lib/session_cards.py` is the only thing the hook approves by itself (FR-22):

1. False if the command contains a backtick, `$`, a backslash, `#`, `\n` or `\r`.
2. Tokenise with `shlex.shlex(command, posix=True, punctuation_chars=True)`, `whitespace_split = True` and `commenters = ""`. False if that raises `ValueError`, or if any token consists only of characters from `();<>|&`.
3. True only when the first token is the absolute path of `bin/session-cards` and the second is `decided` or `decisions`.

Neither subcommand can mark a review or change a mode. The algorithm was run on Python 3.12.3 against AC-5.5's cases (`own_cli_test.py` in the probe folder). It also refuses an honest `decided` call whose choice or reason contains one of the rejected characters, such as `saves about $5` or `issue #12`. M-QUESTION therefore tells Claude to use plain words, and step 3 answers such a call with M-OWNCLI when unattended, so it is rewritten and not logged as a second decision.

### Hook registration (outside this repo)

`session-cards setup` prints this snippet with `<cli>` filled in. In Phase 9 the user adds it to the tracked `~/.claude/settings.json` through the ClaudeConfig repo's own branch-and-PR flow. Hooks there load in Desktop sessions (§3) and merge with a child's `--settings` file (D-3). Until then, a phase's live check uses `claude --settings <file>` in tmux, and a throwaway folder's `.claude/settings.json` for Desktop and for fleet children.

`setup` confirms the chat with a one-time code: it prints six random digits, waits for a private message whose text is exactly that code, and takes that message's chat as `chat_id`. A message with any other text is ignored. `--yes` skips the code and takes the first private message; it is accepted only when `CARDS_API_BASE` is in effect, which means tests only. `setup` exits 1 with `a broker is running (pid <n>)` when it cannot take `broker.lock`. It stores the `getUpdates` offset past the last update it read, so the first broker does not answer old messages such as `/start` or the code. Run again later, it replaces `chat_id` and keeps the other config keys. In the token file, the line `TELEGRAM_BOT_TOKEN=<token>` is read with surrounding spaces and quotes stripped; other lines are ignored.

```json
{"permissions": {"deny": ["Edit(~/.local/state/session-cards/**)", "Edit(~/.config/session-cards/**)"]},
 "hooks": {
  "PermissionRequest": [{"matcher": "*", "hooks": [{"type": "command", "command": "<cli> hook", "timeout": 3000}]}],
  "PostToolUse": [{"matcher": "AskUserQuestion", "hooks": [{"type": "command", "command": "<cli> hook", "timeout": 10}]}],
  "Stop": [{"hooks": [{"type": "command", "command": "<cli> hook", "timeout": 10}]}],
  "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "<cli> hook", "timeout": 10}]}],
  "SessionStart": [{"matcher": "startup|resume|clear|compact|fork", "hooks": [{"type": "command", "command": "<cli> hook", "timeout": 10}]}]
}}
```

The deny rules stop the file-editing tools from writing the state and config folders (D-9). A `Bash` command can still write there; §8 states that residual.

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
| `lib/cards_store.py` | Create | 1 | State paths, atomic JSON, config, ids, answer signing |
| `lib/cards_broker.py` | Create | 1; modified 2, 3, 4, 5 | The broker and its Telegram client |
| `lib/session_cards.py` | Create | 1; modified 2-8 | CLI dispatch, every hook handler, the own-CLI check; builds requests and card texts |
| `lib/cards_decisions.py` | Create | 5 | Mode key, mode, decision log, settling |
| `tests/fake-bin/fake-telegram` | Create | 1; modified 2, 3 | Fake Bot API server with test controls |
| `tests/cards-smoke.sh` | Create | 1; modified 2-8 | All automated checks for this spec |
| `skills/session-cards/SKILL.md` | Create | 8 | Teaches Claude setup, status, the review walk |
| `bin/session-relay:127-131,148-151` | Modify | 8 | Dialog refusal mentions the card |
| `skills/session-relay/SKILL.md:40` | Modify | 8 | Same, for the skill's step 4 |
| `README.md:44-50,192-242` | Modify | 8, 9 | Toolkit row, new section, tests, skills, security, layout; in Phase 9 the rollout note |
| `~/.claude/settings.json` (ClaudeConfig repo) | Modify | 9 | The hook entries and deny rules, added through that repo's own flow |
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
  - The channels permission relay with the official Telegram plugin (D-12) — rejected because a session must be launched with `--channels`, which Desktop's fixed command line does not pass; the relay's documented scope is tool approvals, not `AskUserQuestion`; it has no unattended mode or decision log; and it is a research preview. Not tested here; rejected on the docs alone.
  - Remote Control, Claude Code's own phone route (D-15): the Claude mobile app gets a push for permission prompts and questions from CLI and Desktop sessions and can answer them. It was missed until the second review. The user was told of it on 2026-12-02 and rejected it, choosing to keep Telegram. The spec's own notes: it has no unattended mode, decision log or review step, and it was read in the docs, not tried.
- Consequences: Depends on engine behaviour that is tested and now partly documented: the docs say a `PermissionRequest` hook answers `AskUserQuestion` through `updatedInput` (D-14), but not that the desk dialog stays open meanwhile (V-3). The hook must find out for itself that the desk answered (DR-4).

### DR-2: An on-demand broker program is the only Telegram client
- Decision: A detached Python process, started by any waiting hook, does all Telegram traffic and exits 60 seconds after the last pending request and the last open notice card are gone. Chosen by the user 2026-12-01 ("a special agent … triggered by the hook", clarified as a small program).
- Context: Telegram confirms an update for everyone once any `getUpdates` call passes its id (D-6), so two readers on one token would steal each other's taps. `docs/ideas/session-board.md:14` set "No daemon", and line 84 listed a "Slack bridge" under Not Doing.
- Rationale: One reader is required by the API. Starting it on demand keeps the repo's "nothing to install or keep alive" property. It stays up while a notice card is open so that a `Wait for me again` tap is confirmed on the phone at once.
- Alternatives considered:
  - A systemd user service — rejected because it is a daemon to install and monitor, against `session-board.md:14`.
  - Each hook long-polls under a shared lock — rejected because the lock holder is a child of one session: `session-airspace hold` would freeze it (`lib/session-common.sh:46-49`) and stall every other session's cards.
  - A model-driven agent session as the relay — rejected by the user: cost and seconds of delay per card, and a model between the user and permission approvals.
  - Exit 60 seconds after the last request even with notice cards open — rejected because a later `Wait for me again` tap would show a spinner and take effect only when the next request restarted the broker.
- Consequences: This supersedes the "Slack bridge" Not-Doing line of `session-board.md` for Telegram, by the user's confirmed intent. After an unattended run the broker can stay up for as long as 24 hours past the last decision, polling Telegram every 25 seconds; `session-cards status` shows it. A broker can be killed with the session that started it (blast-off stops each child's systemd scope, `lib/child.sh:146`), so hooks must restart it, and an at-once decision first lets a fresh broker read waiting taps (FR-14). A `Wait for me again` tap made after a killed broker's last request is read only when some later request starts a broker, within the 24 hours Telegram keeps it (D-6).

### DR-3: Hooks and broker share files, one writer per file
- Decision: All coordination is JSON files in the state directory, each written by exactly one side with temp-file-and-rename.
- Context: Many short-lived hook processes and one broker, all local, low volume.
- Rationale: No protocol to version, state visible with `ls` and `cat`, same style as `done.json` (`bin/session-switcher:88`). One writer per file removes write races.
- Alternatives considered:
  - A Unix socket to the broker — rejected because every hook would need connect, retry and reconnect logic for a broker that comes and goes.
  - SQLite — rejected because nothing here needs queries, and files are easier to inspect and test from bash.
- Consequences: Polling at 0.5 s adds up to half a second of delay in each direction.

### DR-4: The hook learns of a desk answer from the transcript
- Decision: The waiting hook reads the session transcript once, then tails it, for the `tool_result` of its own tool call, matched by parsed-JSON equality of the input (V-16).
- Context: When the desk wins, the hook is not signalled (V-5), `PermissionRequest` input has no `tool_use_id` (V-12), and a desk deny fires no hook at all (V-10).
- Rationale: The transcript is the only signal that covers allow and deny (V-11).
- Alternatives considered:
  - `PostToolUse` only — rejected because it never fires for a desk deny, so a denied card would stay open until its deadline and then flip the job to unattended.
  - Record `tool_use_id` in a `PreToolUse` hook on every tool — rejected because it adds a process to every tool call in every session to save one transcript scan.
- Consequences: The transcript's line format is not a documented interface. Two identical calls open at once share one outcome. The transcript records a desk answer only as the call's result, so a card for a call the desk approved stays open until that call finishes (V-20); a tap on it meanwhile does nothing to the call, and the deadline path has to be confirmed afterwards (DR-17).

### DR-5: An unanswered question is denied with an instruction
- Decision: At the deadline a question request returns `deny` with M-QUESTION; a permission request returns `deny` with M-PERMISSION.
- Context: The intent wants best judgment on questions and deny on permissions, each logged.
- Rationale: Tested: Claude reads the message and chooses (V-9). A deny runs no tool, so no `PostToolUse` fires and nothing can mistake it for a user answer (V-10).
- Alternatives considered:
  - `allow` with a made-up answer such as "use your judgment" — rejected because it is indistinguishable from a real answer in `PostToolUse`, which would wrongly mark the job attended and could mark review questions answered.
- Consequences: Recording the choice depends on Claude running the `decided` command.

### DR-6: Once unattended, later requests are decided at once
- Decision: After the first timeout, new question and permission requests do not wait; they send a notice card. Chosen by the user 2026-12-01.
- Context: A job with five more questions would otherwise add 2.5 hours.
- Rationale: The user's choice; the notice card keeps the user informed and offers a way back.
- Alternatives considered:
  - Wait the full window every time — rejected by the user for the added hours.
  - A short grace window, say two minutes, on each later request — rejected because it still adds minutes per question with nobody there, and `Wait for me again` already serves the user who comes back.
- Consequences: A user who returns but does not tap or prompt gets no chance to answer later questions.

### DR-7: Review is a tagged question, enforced at Stop, and ends as "not complete" when unanswered
- Decision: In a session that is not a fleet child, the `Stop` hook blocks and tells Claude to ask one `Review` question per decision; `PostToolUse` marks the result; with no answer Claude stops with the marker line. A Redo answer keeps the decision unreviewed until the redone work is reviewed and accepted, as the intent doc says ("accepts it or has it redone"). The hook tracks its own "already asked" marker file and blocks again only after a new decision, a Redo answer or a new prompt. The user can close a decision without a review only from a terminal (`session-cards dismiss`, FR-36). The no-answer behaviour was chosen by the user 2026-12-01.
- Context: The job is not complete until the user reviews. Hooks cannot wait forever (D-2). The user's settings hold other `Stop` hooks, so `stop_hook_active` can be true for a block that was not this hook's.
- Rationale: Review answers arrive through the same card and desk path as every other question. Marking in `PostToolUse` works for desk and phone answers alike (V-10).
- Alternatives considered:
  - Keep re-asking until answered — rejected by the user: one model turn per retry with nobody there.
  - A `session-cards reviewed` command Claude runs — rejected because Claude could mark its own decisions reviewed without the user. `dismiss` differs in refusing to run without a terminal, which Claude's `Bash` tool does not have; that is a guardrail, since a pseudo-terminal can be faked.
  - Count a Redo answer as reviewed, as the first revision did — rejected because the gate would open before the work was redone.
  - Block only when `stop_hook_active` is false — rejected because another `Stop` hook blocking first would silence the review.
- Consequences: The files are writable by Claude, so this is a guardrail, not a security boundary. Fleet children are handled by DR-14.

### DR-8: Front-loaded approvals are deferred
- Decision: This spec has no "approve the risky actions in one go". The hook approves nothing by itself except its own two CLI subcommands (FR-22). Decided by the user 2026-12-01 after the review, replacing the earlier hook-side prefix list.
- Context: The intent doc lists front-loaded approvals as step 3 of "fewer permission prompts". The review showed two problems with the prefix list. In an auto-mode session a risky command is either allowed or blocked by the classifier and seldom raises a `PermissionRequest`, so ticked prefixes would rarely be consulted. And the matcher had a bypass (`git push origin#;rm -rf x`). The first point is weaker than the user was told when they decided: the second review found that Desktop sessions take their mode from a per-session flag, and 3 of 13 running ones were in `acceptEdits`, where an unlisted command does prompt (V-23). There, front-loaded approvals would be consulted often.
- Rationale: A security-sensitive matcher that seldom fires is cost without benefit. What cuts prompts under auto mode should be measured first.
- Alternatives considered:
  - The hook-side prefix list as first specified — rejected for the two reasons above.
  - `updatedPermissions` session rules returned from an Approvals question — rejected because the one test showed the rule not applied (V-14), and it would only work when the phone answered, never the desk.
  - Echoing a `Bash` request's own `permission_suggestions` back as `updatedPermissions`, and adding rules to the `settings.json` allowlist — neither tested nor ruled out. Both are the starting points for the later spec.
- Consequences: Departs from the intent doc; G5 is now "ask early" only. A later spec owns approvals.

### DR-9: Cards show the question text plus a session label
- Decision: Cards carry what §5 "Card formats" lists. A permission card keeps its Approve button even when it shows only part of the call, and says what it leaves out. Both chosen by the user 2026-12-01.
- Context: The intent says only the question text leaves the machine, but cards from several sessions must be told apart and a permission cannot be judged blind.
- Alternatives considered:
  - Strict (no label, tool name only) — rejected by the user: approving without seeing the command.
  - Deny only on a card that cannot show the whole call, as the review proposed — rejected by the user, who chose to keep Approve as first specified.
- Consequences: Folder names and up to 300 characters of a command reach Telegram's servers. Approve on a cut card approves text the user has not seen. A card from a Desktop or one-off session also carries the first four characters of its session id, which the user chose on 2026-12-02 so that two sessions in one folder can be told apart.

### DR-10: Python standard library, bash smoke tests
- Decision: `urllib` for HTTP, a bash smoke script with a fake Telegram server for tests.
- Context: `README.md:125` describes the repo as Bash scripts that need `python3` only for JSON and `/proc` parsing; `tests/smoke.sh` needs only `tmux` and `python3`.
- Alternatives considered:
  - `python-telegram-bot` — rejected because it adds a pip dependency and an install step for six API methods.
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
- Decision: Engine-level evidence is accepted now; AC-1.4 requires the live Desktop check, and it is strict: the answer must land and the dialog must close. Chosen by the user 2026-12-01.
- Alternatives considered:
  - Check in the app before writing the spec — rejected by the user.
- Consequences: Phase 1 can fail on Desktop UI behaviour the probes could not see. If it does, work stops and goes back to the user.

### DR-13: The unattended state is shared by a whole job
- Decision: The mode is stored under a mode key: the tmux server's name and pid for run-job and blast-off children, the session id otherwise. The shared key was chosen by the user 2026-12-01; adding the pid is the spec's own answer to the second review, so that a re-run of a job does not start already unattended. Only a tap, a real answer, or a prompt in a session that is not a fleet child sets the mode back to attended; that rule is the spec's own answer to the review's finding on `UserPromptSubmit`.
- Context: A big-next-job chain is many sessions. With a per-session mode each child would wait the full window on its first question. `UserPromptSubmit` also fires for prompts nobody typed (D-8), and `session-relay send` pastes prompts into children (`bin/session-relay:143-153`).
- Rationale: The job's tmux server name is already how this repo tells runners apart (`lib/session_panes.py:210-215`), and it reaches the hook with the server's pid (V-19). Each run starts a new server (§3).
- Alternatives considered:
  - The server name alone, as the first revision had it — rejected because the name is the same on every run, so one timeout would leave every later run of that job unattended from its first question.
  - One mode per session — rejected because a chain would wait 30 minutes per child.
  - One machine-wide "last time the user did anything" — rejected because a user busy in one Desktop session would keep an unrelated overnight job waiting on every question.
- Consequences: A `session-switcher` child outside a job keeps its own mode. The key reads the server's name and pid only, so a job whose launcher does not name its server `run-job-*` or `blast-off-*` falls back to one mode per session, and a server kept alive across two runs carries its state over. A fleet child's prompts never set the mode back, and once its key is unattended its requests are denied at once, so nothing waits at the desk to be answered. Its ways back to attended are the `Wait for me again` tap, an answer to a review question, and `session-cards attend` from a terminal (FR-36). In a Desktop session a scheduled task or a subagent report still counts as a prompt and sets the mode back to attended with nobody there.

### DR-14: A fleet child carries a marker line instead of a review gate
- Decision: In a fleet child the `Stop` hook never blocks. From its first unattended decision the child is told to end every reply with the marker line, so the reply its parent or runner reads says the job is not complete. Chosen by the user 2026-12-01 ("marker line now").
- Context: A child's own `Stop` hook writes `done.json` on the very stop a review block would catch (`bin/session-switcher:88`). The parent reads its reply from that file, and blast-off closes the window on it (`README.md:115`). A block would start a review nobody is waiting for, in a window about to close.
- Rationale: The marker is on the reply before any `Stop` hook runs, so `done.json` and `session-relay last` carry it. The decisions stay in the state directory for a later session to review (R-START).
- Alternatives considered:
  - Block the stop in children too — rejected because `done.json` is already written, so the runner reports the job complete while the child is still asking.
  - Change run-job and blast-off to wait for the review — rejected for this spec: they live in another repo. It is the follow-up.
- Consequences: Until that follow-up, a runner treats a reply with the marker like any other reply. The marker depends on Claude following an instruction.

### DR-15: Answers are signed with the bot token
- Decision: The broker signs each `answers/<id>.json` with an HMAC keyed by the bot token, and the hook ignores a file without a valid signature.
- Context: The hook prints `allow` on the strength of a file in a directory the gated session can write, and request ids are listable.
- Rationale: The token is a secret both sides already have. Signing costs a dozen lines of standard library.
- Alternatives considered:
  - Deny rules for the state directory only — rejected as the sole measure because they cover the file-editing tools and not `Bash` (D-9).
  - Signing review events as well — rejected because the `PostToolUse` handler writes them, and a session can run that handler itself with a forged event, so a signature there would prove nothing.
  - A separate random signing key — rejected because it would sit in a file the session can read just as well as the token file.
- Consequences: The hook now reads the token (GC-4). A session can still forge an answer with one `Bash` command, either by reading the token file or by calling this tool's own `read_token` and `sign`, and a session can still mark its own review. Both are stated in §8.

### DR-16: A card that was never delivered still ends in unattended mode
- Decision: When Telegram is unreachable or refuses the card for the whole window, the deadline is handled like any unanswered card: unattended, decision logged. Chosen by the user 2026-12-01.
- Context: The first draft said both "stay silent" and "deny and go unattended" for this case.
- Rationale: The spec's own reading of the choice: the user is just as absent whether the card arrived or not, the desk dialog was open for the whole window, and staying silent would leave a job hanging on a network fault.
- Alternatives considered:
  - Stay silent at the deadline and leave the desk dialog open — rejected by the user, who chose "go unattended".
- Consequences: A Telegram outage turns a job unattended after one window. FR-10's silent exit now covers only a missing setup and the hook's own errors.

### DR-17: An automatic decision is pending until the transcript confirms it
- Decision: A deny the hook prints by itself is logged as `pending`. The next hook event settles it from the transcript: confirmed when the call's result is the hook's own message, voided when it is anything else. Only a confirmed decision makes its mode key unattended.
- Context: The second review asked what happens when the desk approves a slow command. Tested: the transcript shows nothing until the command ends, and a hook deny printed meanwhile is ignored (V-20). Without a check, the deadline would log a `denied` decision for a command that ran, and turn the job unattended with the user sitting at the desk.
- Rationale: The result line is the one place that says what really happened, and the deny message already carries the decision id (V-21).
- Alternatives considered:
  - Check inside the hook after printing the deny — rejected because the engine acts on the answer only when the hook exits (V-21), so the hook cannot see its own result.
  - Start a detached checker process at each deadline — rejected because the next hook event of the session can do the same check with no extra process.
  - Trust the deadline, as the first revision did — rejected for the false decision and the false unattended state described above.
- Consequences: The mode changes at the next hook event, not at the deadline; nothing needs it sooner. A phone tap on a card whose call the desk already approved has no effect on the call, and that card can show `Denied` for a command that ran: the desk is the truth. A session that dies between a deny and its next hook event leaves a `pending` decision that `session-cards decisions` or `status` settles.

### DR-18: Ask early by tracing the job
- Decision: `B-START` tells a session to walk the spec, brief or request from start to finish before it starts work, note every point where it would have to guess, and ask each one. Chosen by the user 2026-12-02, in their words: "It should run a trace through of the spec. Maybe even a very, very light prototype, pseudocode. I don't know what a good way would be to try and identify all possible questions, but we should try and do that."
- Context: The intent doc says Claude "asks every question it can foresee … all up front". The first revision had narrowed that to "the questions where a wrong guess would be costly", without a record.
- Rationale: A trace is a concrete way to find the questions; "ask what you can foresee" alone leaves the finding to chance. "One question per call" is the spec's reading of the user's standing rule to present decisions one at a time; the user did not restate it for this decision.
- Alternatives considered:
  - Only the costly questions, as the first revision had it — rejected by the user, who asked for all possible questions.
  - All questions in one call, up to four per card set, as the intent doc's "all up front" could be read — rejected by the spec in favour of the user's one-at-a-time rule; a batch is also lost whole if one card goes unanswered.
- Consequences: More cards at job start. A trace costs a model turn before any work begins. Whether sessions really do it is checked live only (AC-7.2). After a compaction, a resume or a fork the session gets `B-RESUMED`, which tells it not to trace the same job again; the user chose that short form on 2026-12-02.

### DR-19: Cards override a brief's "do not ask the owner"
- Decision: `B-START` says that asking through cards overrides a brief's rule against asking the owner. Chosen by the user 2026-12-02 ("Cards win"). A run-job or blast-off child that is not its job's first child gets `B-LATER`, which asks only new questions; that part is the spec's own.
- Context: Both fleet brief templates tell children not to ask (§3). They were written when a question meant a stalled job.
- Rationale: The user's intent doc wants questions asked, at the start and as they come up, and the phone removes the reason for the old rule. Without `B-LATER` every child of a chain would repeat the trace and the same questions.
- Alternatives considered:
  - Ask at job start only, then follow the brief — rejected by the user.
  - Briefs win and fleet children get no ask-early block — rejected by the user.
- Consequences: Two instructions in a child's context disagree until the brief templates are changed, which is a follow-up in their repos; `B-START` states the precedence. `B-LATER` relies on `JOB_CHILD`, which both launchers set today (§3).

### DR-20: Plan approvals and MCP dialogs get no card
- Decision: The hook exits silently for `ExitPlanMode`, and no hook is registered for MCP elicitation. Neither gets a card or an unattended fallback. This is the spec's own decision.
- Context: The problem statement says a session sends a card "when it is blocked on the user", and both dialogs can be reached by hooks (D-14 for `ExitPlanMode`).
- Rationale: A plan is long text that a 300-character card cannot show, and an automatic deny would leave the session in plan mode, unable to work, which helps nobody. Neither launcher starts children in plan mode (§3).
- Alternatives considered:
  - An Approve/Deny card for the plan — rejected because approving a plan the card cannot show is worse than waiting for the desk.
  - Deny the plan when unattended — rejected because the session then stays in plan mode with nothing it is allowed to do.
- Consequences: A session that enters plan mode, or meets an MCP dialog, waits at the desk with no card. A fleet child in that state runs into its runner's timeout.

### DR-21: Rollout is the spec's last phase
- Decision: Phase 9 registers the hooks in the user's real `~/.claude/settings.json` and checks real Desktop and run-job sessions. Chosen by the user 2026-12-02.
- Context: Through Phase 8 every live check runs with a snippet file or a throwaway folder, so all of them can pass while no real session sends a card.
- Rationale: The intent is that every session on the machine sends cards. Only the real settings file makes that true, beside the user's other hooks.
- Alternatives considered:
  - Leave registration as a separate ClaudeConfig PR outside the spec — rejected by the user.
  - Also repeat every earlier live check in the Desktop app — rejected by the user in favour of one rollout phase.
- Consequences: The last phase changes another repo and needs the user's own hands for the merge and for `land_config.py`. From then on a bug in the hook reaches every session, so the kill switch (`"enabled": false`) and the fail-open rule (FR-10) carry real weight.

### DR-22: A card waits 30 seconds before it is sent
- Decision: A request sends its cards only after `card_delay_seconds` (default 30, 0 to 120) with no desk answer. Chosen by the user 2026-12-02, after a trace of the spec ([`phone-decision-cards-trace.md`](phone-decision-cards-trace.md)) showed that every prompt would otherwise buzz the phone, even one answered at the desk two seconds later.
- Context: Once the hooks are in the real settings, every question and permission prompt in every session raises a card. The trace questions at job start arrive just after the user typed the request, so they are at the desk.
- Rationale: Thirty seconds is long enough to answer at the desk and short against a 30-minute window. The delay is inside the window, so the unattended fallback comes no later.
- Alternatives considered:
  - Send at once, as first specified — rejected by the user.
  - The delay plus `session-cards off` and `on` commands — rejected by the user in favour of the delay alone; `"enabled": false` remains the way to silence cards.
  - Detect that the user is at the desk, as Remote Control does with a presence file (D-15) — rejected by the spec: it needs a screen-lock listener on the Windows side, outside this repo's reach.
- Consequences: G1's 10 seconds now starts when the delay ends. A slow command approved at the desk during the delay still gets a card afterwards, because the approval is invisible until the command ends (V-20). Tests and the Phase 1 tracer set the delay to 0.

## 7. Implementation Plan

Phases run in order. Each one ends with `tests/cards-smoke.sh` green. Fixtures for hook events are JSON files piped to `session-cards hook`; no Claude account is needed except for the criteria marked **live**.

**After Phase 1, stop and show the user the result of AC-1.4 on both hosts. Start Phase 2 only on their go-ahead.**

Live checks run a real `claude` with its default setting sources, so the user's own settings and hooks are loaded. They never pass `--setting-sources`.

### Phase 1 — Tracer bullet: one question, one tap

- Outcome: In one session, one single-select question appears as a Telegram card, and one button tap answers it in that session.
- Files:
  - Create: `bin/session-cards` — entry script
  - Create: `lib/cards_store.py` — state, config, ids, signing
  - Create: `lib/cards_broker.py` — send one card, read taps, sign the answer, close cards, idle exit
  - Create: `lib/session_cards.py` — `hook` (one single-select `AskUserQuestion`), `setup`
  - Create: `tests/fake-bin/fake-telegram` — fake Bot API
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: none.
  - Produces:
    - `lib/cards_store.py`: `STATE_DIR: pathlib.Path`; `load_config() -> dict | None` (returns `None` when the file is missing or invalid, `enabled` is false, `chat_id` is missing, the token cannot be read, or `SESSION_CARDS=off`; clamps `wait_minutes` to 1..45); `wait_seconds(config: dict) -> int`; `read_token(config: dict) -> str | None`; `sign(token: str, request_id: str, values: list) -> str`; `write_json(path: Path, obj: dict) -> None` (temp file, rename, mode 0600); `read_json(path: Path) -> dict | None`; `new_id(prefix: str) -> str`; `proc_start(pid: int) -> str | None`.
    - `lib/cards_broker.py`: `main() -> int`; `api(token: str, method: str, params: dict, timeout: float = 35) -> dict` (POSTs JSON to `$CARDS_API_BASE/bot<token>/<method>`, returns `result`, raises `TelegramError` with `error_code: int`, `description: str`, `retry_after: int | None`).
    - `lib/session_cards.py`: `main(argv: list[str]) -> int`; `ensure_broker() -> None`; `handle_permission_request(ev: dict, config: dict) -> dict | None` (the object to print, or `None` for silence).
    - CLI: `session-cards hook` (stdin: hook JSON; dispatches on `hook_event_name`; unknown events exit 0 silently); `session-cards setup [--yes]` (exit 1 with a message naming the token path when the token is missing or `getMe` fails; takes `broker.lock` while it reads updates and exits 1 when a broker holds it; confirms the chat by the one-time code of §5; `--yes` is refused unless `CARDS_API_BASE` is in effect).
    - `tests/fake-bin/fake-telegram <port-file>`: serves `/bot<token>/<method>` for `getMe`, `sendMessage`, `getUpdates`, `answerCallbackQuery`, `editMessageText`; test controls `POST /_test/tap {"chat_id", "message_id", "data"}`, `POST /_test/message {"chat_id", "text", "reply_to"}`, `GET /_test/calls` (list of `{"method", "params", "at"}`).
- Gotchas: A request with more than one question, a multi-select question, or any tool other than `AskUserQuestion` exits 0 silently in this phase. At the deadline this phase writes `closed` reason `timeout` and exits 0 with no output; the broker ends that card with `No answer after <N> min.` until Phase 5 extends the line. This phase's broker already exits when idle and retries any Telegram error after a fixed 2 s; Phase 3 replaces the retry with the full error rules. The session label is `basename(cwd)` until Phase 8, and the request record's `mode_key` is the session id until Phase 5. The broker edits a card only after the hook has written `closed`. The hook exits right after it prints (V-21). Phases 1 and 2 send cards at once: `load_config()` reads and clamps `card_delay_seconds` from the start, but the delay itself needs the transcript watch and arrives in Phase 3. The live check sets it to 0.
- Complexity: integration
- Non-goals: typed replies, multi-select, desk detection, permission cards, unattended mode.
- Depends on: none. Live check needs the human-only steps in §5.
- Acceptance criteria:
  - AC-1.1 (FR-1, FR-2, GC-3, NFR-2): Given the fake server and a config pointing at it, when `session-cards hook` receives a `PermissionRequest` event for `AskUserQuestion` with the one question `Which color?` (options Red, Blue) and the fake server injects a tap on `<request_id>:0:1` from the configured chat, then within 3 s the hook's stdout is exactly one JSON object whose `decision.behavior` is `allow`, whose `updatedInput.answers` is `{"Which color?": "Blue"}` and whose `updatedInput.questions` equals the input's; the fake server recorded one `sendMessage`, one `answerCallbackQuery` and one `editMessageText` ending in `Answered: Blue`.
  - AC-1.2 (FR-9, FR-34): Given the same pending request, when a tap arrives from a different chat id, or from the configured chat with a different sender id, then the hook prints nothing for 3 s and no `answers/` file exists. When the test then writes `answers/<request_id>.json` itself with `values: ["Red"]` and no `sig`, and again with a wrong `sig`, the hook prints nothing for 3 s each time and `hook-errors.log` gains a line. A following tap on Blue from the configured chat is accepted and the answer is Blue.
  - AC-1.3 (FR-10, GC-3): Given `CARDS_CONFIG` pointing at a missing file, when the same event is piped in, then the hook exits 0 within 1 s with empty stdout and the fake server recorded zero calls. The same holds for a valid config whose `token_file` does not exist.
  - AC-1.4 (FR-1, FR-2, FR-7) **live**: Given a real bot set up with `session-cards setup`, `card_delay_seconds: 0` in `config.json`, a tmux session started with `claude --settings <snippet file>`, and a Claude Desktop Code-tab session in a folder whose `.claude/settings.json` holds the snippet, when each is told `Use AskUserQuestion to ask "Which color?" with options Red and Blue, then reply CHOSEN=<label>`, then the card reaches the phone within 10 s; and when the user taps Blue without touching the desk, each session replies `CHOSEN=Blue` and its desk dialog closes with no desk input. Both hosts must pass both parts; a Desktop dialog that stays open fails the phase. The PR records the two transcripts' `tool_result` lines.
  - AC-1.5 (FR-28, GC-6): Given the fake server, a token file and `CARDS_SETUP_CODE=424242`, when `session-cards setup` runs and the fake server delivers a private message `hello` from chat 999 and then a private message `424242` from chat 4242, then the config has `chat_id: 4242`, `enabled: true`, `wait_minutes: 30`, and stdout contains the snippet with the absolute path of `bin/session-cards`, `"timeout": 3000` and the two `Edit(` deny rules. Given no token file, it exits 1, names the expected path, and writes no config. Given `--yes` with `CARDS_API_BASE` unset, it exits 1 and writes no config. Given a running broker, it exits 1 and names the broker's pid. After a successful run the stored `offset` is past the code message, so a broker started next sends no reply to it. Run a second time with a code from chat 5555 and `wait_minutes: 10` already in the config, it sets `chat_id: 5555` and keeps `wait_minutes: 10`.
  - AC-1.6 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group: standard-library imports only, no `bypassPermissions` or `dangerously-skip-permissions` string in the new files, `set -euo pipefail` in `bin/session-cards`, state dir 0700 and files 0600, the test token absent from the state dir.

### Phase 2 — Complete question cards

- Outcome: Every `AskUserQuestion` shape (one to four questions, multi-select, a typed reply) can be answered from the phone, and closed cards refuse input.
- Files:
  - Modify: `lib/session_cards.py` — build cards for all question shapes; join multi-select values
  - Modify: `lib/cards_broker.py` — `multi` mode, text replies, closed-card replies, progress kept in `sent/<id>.json`
  - Modify: `tests/fake-bin/fake-telegram` — record `editMessageReplyMarkup`
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: everything Phase 1 produces, unchanged.
  - Produces: `build_question_cards(tool_input: dict, label: str, kind: str) -> list[dict]` in `lib/session_cards.py` (card objects as in §5; `kind` sets the first line); the request record's `cards[].mode` values `choice` and `multi`; answer values as str or list of str; `values` and `ticks` in `sent/<id>.json`.
- Gotchas: A ticked multi-select keyboard is redrawn with `editMessageReplyMarkup`, not a new message. Join order is option order, not tap order.
- Complexity: integration
- Non-goals: desk detection, permission cards, review behaviour (its first line only).
- Depends on: Phase 1
- Acceptance criteria:
  - AC-2.1 (FR-5): Given a request with two questions, when only the first card is tapped, then the hook prints nothing for 3 s; when the second is tapped, the hook prints `allow` with both questions in `answers`, and `sent/<id>.json` held the first card's value in between.
  - AC-2.2 (FR-4): Given a multi-select question with options A, B, C, when B, then A, then Done are tapped, then `answers` holds `"A, B"` and the fake server recorded a keyboard edit showing `☑ B` after the first tap. Given Done with nothing ticked, the callback answer text is `Tick at least one option, or reply with text.` and the hook prints nothing.
  - AC-2.3 (FR-3): Given a pending question card, when a message `Teal, because the logo is teal` replies to it, then `answers` holds exactly that string. Given a reply of 1000 characters, the closing edit's `Answered:` line holds its first 200 characters and `…`, and `answers` holds all 1000.
  - AC-2.4 (FR-8): Given an answered request, when its card is tapped again, then the callback answer text is `This card is closed.` and no new `answers/` file appears. Given a text message that replies to nothing, the bot sends `Reply to a card to answer it.` and no request is answered.
  - AC-2.5 (FR-24, GC-5): Given a question of 5000 characters with four options whose labels are 150 characters and whose descriptions are 300, then the sent text is at most 3800 characters, the closing edit after a 1000-character reply is at most 4096, every `callback_data` is at most 64 bytes, no call to the fake server has `parse_mode`, and neither the event's `transcript_path` nor its full `cwd` appears in any call. Given the fake server answering that closing `editMessageText` with HTTP 400, the broker calls `editMessageReplyMarkup` with an empty keyboard.
  - AC-2.6 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 3 — Desk wins, and the broker survives

- Outcome: A card closes itself when the desk answers or the session ends, and the broker handles two sessions, its own death and Telegram errors.
- Files:
  - Modify: `lib/session_cards.py` — transcript watch, the card delay, signal and engine-process watch, broker restart in the wait loop
  - Modify: `lib/cards_broker.py` — stale requests, the error rules of §5, pacing
  - Modify: `tests/fake-bin/fake-telegram` — `POST /_test/fail {"method", "status", "retry_after", "times"}`
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: Phase 1 and 2 interfaces, unchanged.
  - Produces: `class DeskWatch` in `lib/session_cards.py` with `__init__(self, transcript_path: str, session_id: str, agent_id: str | None, tool_name: str, tool_input: dict)` and `answered(self) -> bool | None` (reads only the bytes appended since its last call; `None` while no candidate `tool_use` has been found) and `candidate_ids: list[str]` (the `tool_use` ids found so far); `closed` reasons `desk` and `session-ended`; `error` in `sent/<id>.json`.
- Gotchas: An earlier `tool_result` for a different call is in the same transcript (V-11's run showed one), so match on the `tool_use_id`, never on "any tool_result". Compare inputs as parsed JSON, not as text (V-16). Never use `pkill -f` in tests; find the broker's pid in `broker.lock`.
- Complexity: design-judgment
- Non-goals: permission cards, unattended mode. At the deadline the hook still exits silently.
- Depends on: Phase 2
- Acceptance criteria:
  - AC-3.1 (FR-7): Given a pending request and a transcript file holding an `assistant` line with a `tool_use` block (id `T`, the event's tool name, and the event's input with its JSON keys in a different order) after an unrelated earlier `tool_result`, when a `user` line with a `tool_result` for `T` is appended, then within 3 s the hook exits 0 with empty stdout, `closed/<id>.json` has reason `desk`, and the fake server recorded an `editMessageText` ending in `Answered at the desk` with an empty keyboard. The same holds for an event with `agent_id` whose lines are in `<session_id>/subagents/agent-<agent_id>.jsonl`.
  - AC-3.2 (FR-29): Given a pending request, when the hook gets SIGTERM, then `closed` has reason `session-ended` and the card ends in `Session ended`. When instead the hook is killed with SIGKILL, the broker makes the same edit within 5 s. Given a hook started through `sh -c` by `tests/fake-bin/claude`, so that a shell sits between them, when that `claude` process is killed, then within 3 s `closed` has reason `session-ended`, the hook has exited, and it printed nothing.
  - AC-3.3 (FR-25): Given two hooks started together for two session ids, then `broker.lock` names one live pid, both cards are sent, and each tap reaches its own hook. `python3 lib/session_panes.py tree <a hook's parent pid>` does not list the broker's pid, so a held session cannot freeze it. When that broker is killed while a request waits, a new broker holds the lock within 6 s and a tap is then answered. When the broker is killed between the two taps of a two-question request, the second tap still completes the request with both answers. With `CARDS_IDLE_SECONDS=2`, the broker has exited 4 s after the last request closed.
  - AC-3.4 (FR-23): Given the fake server failing `sendMessage` with HTTP 500 on every call and `CARDS_WAIT_SECONDS=3`, then the hook ends within 5 s and never prints `allow`. Given one HTTP 429 with `retry_after: 2`, the card is sent exactly once, at least 2 s after the failure. Given HTTP 400 on `sendMessage`, the fake server records exactly one `sendMessage` for that request, `broker.log` names the error, `sent/<id>.json` has `error`, and the hook never prints `allow`.
  - AC-3.5 (NFR-1, NFR-3): Given three requests created at once, then consecutive `sendMessage` timestamps at the fake server are at least 1.0 s apart, and each request's first card is sent within 3 s of the moment the broker's send slot is free for it; the very first is within 3 s of its hook's start.
  - AC-3.6 (FR-7) **live**: Given the two sessions of AC-1.4, still with `card_delay_seconds: 0`, and the same instruction, when the user picks Red in the desk dialog without touching the phone, then each session replies `CHOSEN=Red` and its card ends in `Answered at the desk` within 5 s. Both hosts must pass.
  - AC-3.7 (FR-38): Given `card_delay_seconds: 3`, when the transcript shows the call's result 1 s after the hook starts, then the hook exits 0 with empty stdout, no `requests/` file was written and the fake server recorded zero calls. When nothing answers, the first `sendMessage` comes between 3 s and 6 s after the hook's start. Given `card_delay_seconds: 500` and `CARDS_WAIT_SECONDS=10`, the first `sendMessage` comes about 5 s after the hook's start (half the window).
  - AC-3.8 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 4 — Permission cards

- Outcome: A permission prompt for any tool arrives as an Approve/Deny card, and a tap decides it.
- Files:
  - Modify: `lib/session_cards.py` — permission requests, summaries, `ExitPlanMode` skip
  - Modify: `lib/cards_broker.py` — `Approved` and `Denied` outcome lines, the refusal of a text reply to a permission card
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: Phase 1-3 interfaces; `cards[].mode == "choice"` with button keys `a` and `d`, values `allow` and `deny`, `accepts_text: false`.
  - Produces: `build_permission_card(tool_name: str, tool_input: dict, label: str) -> dict`; `permission_summary(tool_name: str, tool_input: dict) -> str` (at most 301 characters including `…`).
- Gotchas: The `allow` output must not carry `updatedInput` or `updatedPermissions`. With the user's settings loaded, `touch` raises no prompt (V-17), so the live check adds an `ask` rule; `ask` outranks `allow` (D-9) and still prompts in auto mode (V-13).
- Complexity: mechanical
- Non-goals: "always allow" buttons, unattended mode.
- Depends on: Phase 3
- Acceptance criteria:
  - AC-4.1 (FR-6): Given a `PermissionRequest` event for `Bash` with command `touch /tmp/x`, then the card text contains `Bash wants to run:` and the command; when Approve is tapped, stdout's `decision` is exactly `{"behavior": "allow"}`.
  - AC-4.2 (FR-6): Given the same event, when Deny is tapped, then `decision` is `{"behavior": "deny", "message": "Denied by the user on their phone."}`.
  - AC-4.3 (FR-24): Given a `Bash` command of 1000 characters, the card shows its first 300 characters, `…` and the line `(first 300 of 1000 characters shown)`. Given a `Write` event, the card shows `file_path` and the line `(content not shown)`, and no part of `content`.
  - AC-4.4 (FR-30, FR-6): Given an `ExitPlanMode` event, the hook exits 0 with empty stdout, writes no request, and the fake server records no call. Given a text reply to a permission card, the bot sends `Use the buttons on a permission card.` and the hook prints nothing.
  - AC-4.5 (FR-6, FR-7) **live**: Given a real tmux session started with `claude --settings <file>` where the file is the snippet plus `"ask": ["Bash(touch *)"]` under `permissions`, when Claude is told to run `touch <file>` and the user taps Deny, then the file does not exist and the desk prompt has closed; repeated with Approve, the file exists. This is the first run of a permission card beside the user's own `PermissionRequest` hook.
  - AC-4.6 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 5 — Unattended mode and the decision log

- Outcome: A job nobody answers keeps going safely, every choice it makes alone is on record, and no decision is recorded for a call the desk had in fact answered.
- Files:
  - Create: `lib/cards_decisions.py` — mode key, mode, decision log, settling
  - Modify: `lib/session_cards.py` — deadline outputs, at-once path, `own_cli_call` and M-OWNCLI, mode changes in the `UserPromptSubmit` and `PostToolUse` handlers and on a desk answer, `decided`, `decisions`, `status`, `attend`, `dismiss`
  - Modify: `lib/cards_broker.py` — one notice card per mode key, `Wait for me again`, `attended.json` on any accepted tap, `polled.json`, staying up while a notice is open, timeout outcome lines
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: Phase 1-4 interfaces; `DeskWatch`'s candidate `tool_use` ids from Phase 3.
  - Produces:
    - `lib/cards_decisions.py`: `mode_key(session_id: str, env: Mapping[str, str]) -> str`; `is_fleet_child(env: Mapping[str, str]) -> bool`; `is_unattended(key: str) -> bool`; `set_unattended(key: str, at: float) -> None`; `set_attended(key: str) -> None`; `add_decision(session_id: str, mode_key: str, cwd: str, kind: str, prompt: str, options: list[str], choice: str | None, transcript: str, tool_use_ids: list[str]) -> str` (returns `d-<8 hex>`, status `pending`; `kind` is `question` or `permission`); `settle(session_id: str, mode_key: str) -> None`; `record_choice(decision_id: str, choice: str, why: str) -> bool` (False for an unknown, void, accepted or dismissed id); `record_review(decision_id: str, verdict: str, note: str) -> bool` (finds the id in any session's log); `dismiss(decision_id: str, note: str) -> bool`; `list_decisions(session_id: str | None = None, cwd: str | None = None) -> list[dict]` (folded: `id, session_id, mode_key, cwd, at, kind, prompt, options, choice, why, status, note`).
    - `lib/session_cards.py`: `own_cli_call(command: str) -> bool`; `refused_decided(command: str) -> bool`.
    - CLI: `session-cards decided <decision_id> <choice> <why>` (prints `recorded <id>`; exit 1 with `unknown decision: <id>` or `already reviewed: <id>` on stderr); `session-cards decisions [--session ID | --cwd DIR | --all] [--unreviewed] [--json]` (default session: `$CLAUDE_CODE_SESSION_ID`; exit 1 if neither is given; one line per decision: id, status, kind, prompt cut to 70 characters, choice); `session-cards status`; `session-cards attend [<mode key>]` and `session-cards dismiss <decision_id> [<note>]` (both exit 1 with `run this in a terminal` when stdin is not a terminal).
- Gotchas: Appends to `decisions/<session_id>.jsonl` take an exclusive `flock`; two hooks of one session can run at once. The `PostToolUse` handler (matcher `AskUserQuestion`) calls `set_attended` on every answered question; a deny never reaches it (V-10). The broker writes `attended.json` before it rewrites `polled.json`, or step 5's second look at the mode can miss the tap. A deny's message must contain the decision id, because settling looks for it in the call's result. Settling runs before anything else in every handler.
- Complexity: design-judgment
- Non-goals: the `Stop` gate, review marking and reminders.
- Depends on: Phase 4
- Acceptance criteria:
  - AC-5.1 (FR-11, FR-12, FR-32, FR-35, GC-6): Given `CARDS_WAIT_SECONDS=2`, a transcript holding the call's `tool_use` line, and a question request nobody answers, then at the deadline stdout's `decision` is `deny` with a message that contains a `d-` id, `decided <that id>`, `Use plain words` and the marker line; the card ends in `No answer after`; the decision is listed as `pending` and `sessions/<session_id>/unattended.json` does not exist. When a `tool_result` for that call whose content is that message is appended to the transcript and `session-cards decisions --session <session_id>` runs, then the decision is `open` and `unattended.json` exists. Given a config with `wait_minutes: 90`, `session-cards status` prints a 45 minute window.
  - AC-5.2 (FR-13, FR-32, FR-35): Given a permission request nobody answers, then `decision` is `deny` with a message containing `denied as the safe default` and the marker line. After the same kind of `tool_result` line, a following `PermissionRequest` event for that session, whose own `tool_use` line is in the transcript, settles it first: the decision is listed as `decided` with choice `denied`, and that event is denied within 2 s.
  - AC-5.3 (FR-35): Given a permission request that times out while the transcript holds only its `tool_use` line, when a `tool_result` for that call without the decision id (`"(Bash completed with no output)"`) is appended and `session-cards decisions --session <session_id> --unreviewed` runs, then it lists nothing, the decision is `void`, no `unattended.json` exists, and a following question event waits (prints nothing for 2 s). Given a `pending` decision whose `tool_use_ids` is empty and whose time is set back 61 s, the same command lists it as `decided` or `open`.
  - AC-5.4 (FR-14, FR-27): Given an unattended mode key, a running broker, a wait window of 60 s and a transcript that holds the call's `tool_use` line, when a new question event arrives, then the hook prints `deny` within 2 s, a notice card with the single button `Wait for me again` is sent, a decision is logged, and `session-cards status` shows that mode key as `unattended` with its unreviewed count. When a second question event arrives, the fake server records an `editMessageText` of that same message containing `2 decision(s)` and no new `sendMessage`. With the broker stopped, the first `deny` comes within 8 s. With no `tool_use` line in the transcript, the `deny` comes within 4 s and the decision's `tool_use_ids` is empty.
  - AC-5.5 (FR-14, FR-15, FR-25): Given that notice card and `CARDS_IDLE_SECONDS=2`, the broker is still running 6 s after the last request closed. When the button is tapped, the card ends in `Waiting for you again.`, the next question event prints nothing for 2 s (it waits), and the broker exits once that request is closed and idle. Given a second unattended mode key whose broker is killed before the tap is injected, the next question event prints nothing for 8 s. The same return to waiting follows each of: a `UserPromptSubmit` event with no fleet variable set; a `PostToolUse` event for an answered `AskUserQuestion`. Given a second request of the same mode key that was already waiting when the key became unattended, a phone tap on its card sets the key attended, and so does a desk answer seen in its transcript. After a `UserPromptSubmit` event with `SWITCH_ID` set, the next question event is still denied at once.
  - AC-5.6 (FR-16, FR-22, FR-23): Given an `open` decision, when `session-cards decided <id> "Red" "matches the logo; safest"` runs, then it is listed as `decided` with that choice and reason. Given an unknown id, it exits 1 with `unknown decision` and the log is unchanged. Given an unattended mode key, a `Bash` permission event whose command is `<cli> decided <id> "Red" "why"` is allowed within 1 s with no card. None of these prints `allow`: that command with `&& rm -rf x` appended; with `#;rm -rf x` appended to its last word; `<cli> decisions; ls`; `<cli> decisions|sh`; `<cli> decided <id> $(cat f) x`; ``<cli> decided <id> `id` x``; `<cli> decisions > out`; `FOO=1 <cli> decisions`; `sudo <cli> decisions`; `/tmp/evil/bin/session-cards decisions`; `<cli> setup --yes`; `<cli> hook`; `<cli> attend`; `<cli> dismiss <id>`; a command with a line break after `decisions`; and a `Write` event whose `file_path` is `<cli> decisions`. Given the unattended mode key and the command `<cli> decided <id> "Red" "saves about $5 a month"`, stdout's `decision` is `deny` with a message containing `Rewrite it in plain words`, no new decision is logged and no notice is sent. The same command with `&& rm -rf x` appended does not get that message: it is denied like any other permission request, with a decision logged.
  - AC-5.7 (FR-33): Given the fake server failing `sendMessage` with HTTP 500 on every call and `CARDS_WAIT_SECONDS=3`, then at the deadline `decision` is `deny` with M-QUESTION and a `pending` decision is logged; after the matching `tool_result` line and a run of `session-cards decisions --session <session_id>` the mode key is unattended. The same holds for HTTP 400.
  - AC-5.8 (FR-12, FR-14, FR-15): Given `TMUX=/tmp/tmux-1000/run-job-x,111,0` in the hook's environment and transcripts that hold each call's `tool_use` line, when a question event for session id `A` times out and is settled, then `sessions/job-run-job-x-111/unattended.json` exists and a question event for session id `B` with the same `TMUX` is denied within 2 s. A question event with `TMUX=/tmp/tmux-1000/run-job-x,222,0` (the same job, a new server) waits, and so does one with no `TMUX`.
  - AC-5.9 (FR-36): Given an unattended mode key, `session-cards attend </dev/null` exits 1 with `run this in a terminal` and the key stays unattended; run under a pseudo-terminal (`script -qec`) it exits 0 and the next question event waits. Given a `decided` decision, `session-cards dismiss <id>` with stdin from `/dev/null` exits 1 and changes nothing; under a pseudo-terminal the decision is `dismissed` and `decisions --unreviewed` no longer lists it.
  - AC-5.10 (FR-12): Given a request with the two questions `Which color?` and `Which size?`, when the phone answers the first with Blue and nobody answers the second, then at the deadline the deny message contains `The user already answered: "Which color?" = "Blue".`
  - AC-5.11 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 6 — The review gate

- Outcome: A session the user talks to cannot finish quietly with unreviewed decisions; the user's Accept or Redo is recorded from phone or desk, and a Redo is not closed until the redone work is accepted.
- Files:
  - Modify: `lib/session_cards.py` — `Stop` handler, review kind and its card body, review marking in `PostToolUse`, reminders in `UserPromptSubmit` and `SessionStart`
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: `list_decisions`, `record_review`, `is_fleet_child`, `set_attended`, `settle` from `lib/cards_decisions.py`; `build_question_cards(tool_input, label, kind="review")`.
  - Produces: hook outputs for `Stop` (`{"decision": "block", "reason": <R-STOP>}` or nothing), `UserPromptSubmit` (plain text R-PROMPT or R-CARRY, or nothing), `SessionStart` (plain text R-CARRY and R-START, or nothing); `sessions/<session_id>/review-asked.json`; `build_review_card(decision: dict, question: dict, label: str) -> dict` in `lib/session_cards.py`.
- Gotchas: Do not key the block on `stop_hook_active` (DR-7). A child of `session-switcher` also has its own `Stop` hook writing `done.json` (`bin/session-switcher:88`); both run, which is why a fleet child is never blocked (DR-14). A review question is known by its `[d-…]` id, not by its header, or a wrongly headed one would be logged as a new decision.
- Complexity: integration
- Non-goals: re-asking on a timer; reviewing from Telegram without a session; any change to run-job or blast-off.
- Depends on: Phase 5
- Acceptance criteria:
  - AC-6.1 (FR-17): Given a session with one `decided` decision, when a `Stop` event arrives (with `stop_hook_active` true or false), then stdout is `{"decision": "block", "reason": <text>}`, the reason contains `header "Review"` and the marker line, and `review-asked.json` exists. A second `Stop` event prints nothing. A `Stop` event blocks again after each of: a new confirmed decision; a review answered `Redo`; a `UserPromptSubmit` event with no fleet variable set. With `SWITCH_ID` set, with no unreviewed decision, or with only a `pending` decision, a `Stop` event prints nothing.
  - AC-6.2 (FR-18): Given an unattended mode key and `CARDS_WAIT_SECONDS=3`, when an `AskUserQuestion` event with header `Check` and the question `[d-<id>] Fine?` arrives for a known decision, then the request's kind is `review`; the card's first line is `Review ·`, and its body holds the logged prompt and the lines `Claude chose:` and `Why:`; the hook prints nothing for 2 s, and at the deadline prints `deny` with M-REVIEW; no new decision is logged, the mode is unchanged, and the card ends in `Still awaiting review.`
  - AC-6.3 (FR-19): Given a `decided` decision, when a `PostToolUse` event for `AskUserQuestion` carries the answer `Redo, use blue instead` to its review question, then its status is `redo`, `note` holds that text, and `decisions --unreviewed` still lists it. When a later event carries `Accept`, the status is `accepted`. The same marking works when the event's session id differs from the session that logged the decision. An answer naming an unknown id changes nothing.
  - AC-6.4 (FR-20, FR-32): Given two unreviewed decisions in a session, a `UserPromptSubmit` event for it prints text containing `2 unattended decision(s)`, `before other work` and the marker line; with `SWITCH_ID` set it prints text containing `Do not ask the review questions now` and the marker line. Given unreviewed decisions from another session with the same `cwd`, a `SessionStart` event prints text containing `decisions --cwd` and `Do not ask the review questions unless`; when those decisions are set back 15 days it prints no such text. With none, neither prints a reminder.
  - AC-6.5 (FR-12, FR-17, FR-19, FR-32) **live**: Given a real tmux session started with `claude --settings <snippet file>`, and `wait_minutes: 1` and `card_delay_seconds: 0` in `config.json`, when Claude asks a question that nobody answers, then it decides, runs `decided`, and ends its reply with the marker line; its stop is blocked and a review card arrives; after the user taps Accept, `session-cards decisions` shows `accepted` and the session's last message has no `JOB NOT COMPLETE` line.
  - AC-6.6 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 7 — Ask early

- Outcome: Before it starts work a session traces the job for questions and asks them, even when its brief says not to ask; a later child of the same job does not repeat them.
- Files:
  - Modify: `lib/session_cards.py` — `B-START`, `B-LATER` and `B-RESUMED` in `SessionStart`
  - Test: `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: the `SessionStart` handler from Phase 6.
  - Produces: the `SessionStart` handler's output now starts with one of `B-START`, `B-LATER` and `B-RESUMED`, followed by any Phase 6 reminder.
- Gotchas: `B-START` asks one question per call because of the user's standing rule to present decisions one at a time (DR-18); if that rule changes, change the text with it. `B-LATER` is chosen from `JOB_CHILD` alone; a job whose launcher does not set it gets `B-START` in every child. A resumed job carries its child count on (§3), so its first child after the resume gets `B-LATER`, which is right: the earlier run asked the job-start questions.
- Complexity: mechanical
- Non-goals: front-loaded approvals (DR-8); changing the brief templates (DR-19).
- Depends on: Phase 6
- Acceptance criteria:
  - AC-7.1 (FR-21): Given cards enabled, a `SessionStart` event prints text whose first line is `PHONE CARDS ACTIVE. Your questions and permission prompts reach the user's phone, and the user may be away.` followed by the five numbered lines of `B-START`, which contain `trace it from start to finish` and `overrides a brief`. With `JOB_CHILD=1` in the environment the output is the same. With `JOB_CHILD=2` it is `B-LATER`: it contains `already under way` and not `trace it`. With `source` `compact`, `resume` or `fork` and no `JOB_CHILD` it is `B-RESUMED`: it contains `compacted or resumed` and `do not trace it again`; with `source` `clear` it is `B-START`. Given `enabled: false`, stdout is empty.
  - AC-7.2 (FR-21) **live**: Given a throwaway work folder, the one the children run in, whose `.claude/settings.json` holds the snippet, and a job whose brief is big-next-job's `templates/brief.md`, filled in for a small task that leaves two points open (for example the output file's name and its format), when run-job starts the job in that folder, then the first child's transcript shows one `AskUserQuestion` call for each open point before its first `Edit`, `Write` or file-changing `Bash` call; and a second child, if the job starts one, asks neither again. Run three times; at least two runs must pass.
  - AC-7.3 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 8 — The tmux fleet and the docs

- Outcome: Cards from background children say which child they are, a child's reply shows when its job is not complete, existing tools point at the card, and the README and skill describe the feature.
- Files:
  - Modify: `lib/session_cards.py` — label from `SWITCH_ID` and `JOB_DIR`
  - Modify: `bin/session-relay:127-131,148-151` — add `or on its Telegram card (session-cards status)` to the dialog refusal
  - Modify: `skills/session-relay/SKILL.md:40` — same
  - Create: `skills/session-cards/SKILL.md`
  - Modify: `README.md:44-50` (toolkit row), `README.md:192-198` (tests), `README.md:200-206` (skills), `README.md:208-217` (security), `README.md:219-242` (layout), plus a new `### Phone decision cards` section under `## How it works`
  - Test: `tests/cards-smoke.sh`, `tests/smoke.sh`
- Interfaces:
  - Consumes: `build_question_cards(tool_input, label, kind)` and `build_permission_card(tool_name, tool_input, label)`, which already take `label: str`.
  - Produces: `session_label(cwd: str, session_id: str, env: Mapping[str, str]) -> str` in `lib/session_cards.py`, replacing the `basename(cwd)` label of Phases 1-7 at the one place the handler computes it.
- Gotchas: `session-relay send` must keep refusing to press Enter in a dialog; only its message changes. A blast-off child is closed by its runner at its first stop (`README.md:115`), so its unreviewed decisions surface through the marker line in its reply and through R-START in a later session.
- Complexity: mechanical
- Non-goals: a `session-relay list` state for waiting cards; changing `session-switcher`'s wait; registering the hooks in the user's settings, which is Phase 9.
- Depends on: Phase 7
- Acceptance criteria:
  - AC-8.1 (FR-26): Given `cwd` `/home/me/project` and session id `5518ab11-1525-4f3a-997b-8c8f905aeb72`, the card's first line is `Question · project · 5518`; with `SWITCH_ID=switch.Xa91Qd` in the hook's environment it is `Question · project · sw-Xa91Qd`; with only `JOB_DIR=/jobs/api` it is `Question · project · job api`.
  - AC-8.2 (FR-31): Given a fake child showing a permission dialog (`tests/smoke.sh:69`'s `ASK-PERMISSION` prompt), `session-relay send` still exits 5, sends nothing, and its message contains `Telegram card`; `tests/smoke.sh` ends with `0 failed`.
  - AC-8.3 (FR-27, FR-28, FR-36): The README's toolkit table has a `bin/session-cards` row; its new section names every config key (`enabled`, `chat_id`, `wait_minutes`, `card_delay_seconds`, `token_file`), every hook event in the snippet, the three human-only setup steps, the two terminal-only commands (`attend`, `dismiss`) and the kill switch; its security section says question text and up to 300 characters of a command leave the machine, and that the review gate and signed answers are guardrails. `skills/session-cards/SKILL.md` has frontmatter `name: session-cards` and a description of at most 200 characters.
  - AC-8.4 (FR-17, FR-26, FR-32) **live**: Given a throwaway folder whose `.claude/settings.json` holds the snippet, and `wait_minutes: 1` and `card_delay_seconds: 0` in `config.json`, when `session-switcher` starts a child there with a brief that makes it ask one question and nobody answers, then the card's first line ends in `· sw-<id>`; the child decides and finishes without a review block; and `session-relay last <child>` prints a reply whose last line is the marker line.
  - AC-8.5 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

### Phase 9 — Rollout to the user's real sessions

- Outcome: The hooks are in the user's own `~/.claude/settings.json`, and a real Desktop session and a real run-job child are shown to send cards beside the user's other hooks.
- Files:
  - Modify: `~/.claude/settings.json` (in the ClaudeConfig repo) — add `setup`'s snippet through that repo's branch, pull request and `land_config.py`; the merge is the user's action
  - Modify: `README.md` — the "Phone decision cards" section says the hooks are registered globally and how to turn them off
  - Test: the live checks below; `tests/cards-smoke.sh`
- Interfaces:
  - Consumes: the snippet printed by `session-cards setup` (Phase 1); everything from Phases 1-8.
  - Produces: nothing new in this repo.
- Gotchas: The user's settings already hold other hooks on `PermissionRequest`, `Stop`, `UserPromptSubmit` and `SessionStart`; hooks on one event run side by side and entries merge (D-3). Check in sessions started after the change has landed. Rollback is two steps: set `"enabled": false` in `config.json`, which takes effect at each hook's next run, then revert the ClaudeConfig pull request.
- Complexity: integration
- Non-goals: changing run-job, blast-off or their brief templates; a live check from a blast-off child.
- Depends on: Phase 8
- Acceptance criteria:
  - AC-9.1 (FR-37) **live**: Given the snippet merged into `~/.claude/settings.json` and landed, when a new tmux session is started with plain `claude` (no `--settings`) in a folder with no project snippet and told to ask "Which color?", then with the default 30-second delay a card arrives between 30 and 40 seconds later, `session-cards status` lists the request while it waits, and a phone tap answers it. Asked again and answered at the desk within 30 seconds, it sends no card. With `"enabled": false` the same prompt gives the desk dialog and no card.
  - AC-9.2 (FR-6, FR-17, FR-37) **live**: Given a new Desktop Code-tab session started after the merge, in a folder with no project snippet, then a question card is answered from the phone; in a session whose mode is `acceptEdits`, a command outside the user's allow rules raises a permission card and Deny from the phone stops it; and with `wait_minutes: 2` and the default 30-second delay an unanswered question is decided and logged, and the session's stop is blocked until its review card, which arrives 30 seconds after the block and leaves 90 seconds to answer, is accepted.
  - AC-9.3 (FR-14, FR-26, FR-32, FR-37) **live**: Given a small job started with run-job after the merge, with `wait_minutes: 2` and the default 30-second delay, then the first child's card arrives about 30 seconds after its question and is labelled `· job <name>`; when nobody answers, a later request in the same run is decided at once and that child's last reply ends with the marker line; and a second run of the same job starts attended: its first question waits.
  - AC-9.4 (GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4): Given no network and no Claude account, `tests/cards-smoke.sh` ends with `0 failed`, including its `constraints` group (standard-library imports only, no bypass strings, `set -euo pipefail` in `bin/session-cards`, 0700/0600 modes, token absent from state).

## 8. Risks & Mitigations

| Risk | Likelihood / Impact | Mitigation or contingency |
|---|---|---|
| A session writes the files the hook trusts, or marks its own review. Signed answers stop a plain file write, but one `Bash` command can forge a signature, by reading the token file or by calling this tool's own `read_token` and `sign`; and a session can pipe a forged `PostToolUse` event into `session-cards hook` to mark a decision accepted (DR-15, DR-7). | Low / High | Signed answers (FR-34); deny rules for the state and config folders in the snippet; auto mode's classifier judges the `Bash` command. Nothing else stands in the way, and the README security section says so: these are guardrails, not boundaries. |
| Approve on a card that shows 300 characters of a longer command, or a `Write` without its content, approves text the user has not seen (DR-9). | Medium / High | The card says what it leaves out (FR-24); the desk dialog shows everything; Deny is always there. Kept by the user's decision. |
| A card for a call the desk already approved stays open until the call finishes, and a tap on it does nothing to the call; the card can then show `Denied` for a command that ran (DR-4, DR-17). | Medium / Medium | The deadline path is confirmed from the transcript before any decision counts or the mode changes (FR-35, AC-5.3). The wrong outcome line on such a card is accepted and documented: the desk is the truth. |
| A `pending` decision is never settled, or is confirmed wrongly because the transcript could not be matched (DR-17). | Low / Medium | `session-cards decisions` and `status` settle too; an unmatched decision is confirmed after 60 s, the safe side for the record; `session-cards dismiss` clears a wrong one. |
| The card delay hides a prompt from the phone for its first 30 seconds, and a slow command approved at the desk in that time still gets a card afterwards (DR-22). | Certain / Low | The delay is inside the wait window and adjustable down to 0. The late card for an approved command is the same known limit as above: a tap on it does nothing. |
| The Desktop window does not close its dialog when the phone wins (DR-12). | Low / High | AC-1.4 checks it live and is strict. If it fails, Phase 1 fails and the question goes back to the user; no fallback is specified. |
| The race and `PermissionRequest` for `AskUserQuestion` are engine behaviour tested on 2.1.330 and 2.1.332 only (DR-1). | Medium / High | Fail open (FR-10): without the hook's answer the desk dialog still works. Re-run the probe scripts after a Claude Code upgrade. |
| The transcript format changes, or lags, so a desk answer is not seen (DR-4). V-11 comes from one version and V-15 from a directory listing. | Medium / Medium | The card then stays open to its deadline; the decision is still settled from the transcript and falls back to confirmed after 60 s if it cannot be matched. A prompt in a session the user talks to sets the mode back; a fleet child needs the `Wait for me again` tap or `session-cards attend` (FR-15). AC-3.1's fixture uses real transcript lines and AC-3.6 checks both hosts live; the 15 s "not found" line in `hook-errors.log` makes the breakage visible. |
| The hook is registered in every session, so a bug in it reaches every session (DR-21). | Low / High | Fail open on every error (FR-10); the kill switch `"enabled": false`; `SESSION_CARDS=off` for one process tree; Phase 9 states the rollback. |
| A fleet child's runner ignores the marker line and reports the job complete (DR-14). | High until the follow-up / Medium | The line is in `done.json` and `session-relay last`; decisions persist and R-START surfaces them in the next session in that folder; `session-cards decisions --all --unreviewed` is the full list. Runner support is the named follow-up. |
| Claude drops the marker line, which is an instruction and not a mechanism (DR-14). | Medium / Medium | Every decision message and every reminder repeats it (FR-32); `SessionStart` repeats it after a compaction; the decision log, not the line, is the record. |
| A child's brief and `B-START` disagree about asking the owner, and the child follows the brief (DR-19). | Medium / Medium | `B-START` states the precedence; AC-7.2 runs a child from a real brief template. Changing the templates is the follow-up in their repos. |
| Tracing a job for questions sends many cards at job start, or sessions skip the trace (DR-18). | Medium / Low | One question per call keeps each card small; unanswered ones fall back to Claude's judgment after the window. AC-7.2 checks the behaviour live; the text is one place to tune. |
| A session in plan mode, or one that meets an MCP dialog, gets no card and no fallback; a fleet child there waits for its runner's timeout (DR-20). | Low / Medium | Neither launcher starts children in plan mode. Stated in the README. |
| A Telegram outage turns a job unattended after one window (DR-16). | Low / Medium | Questions get Claude's judgment and permissions are denied, both logged and reviewed; the desk dialog was usable throughout; `session-cards attend` brings a job back without the phone. |
| One timeout makes every later child of that run decide at once (DR-13). | Medium / Medium | That is the user's choice; the notice card offers `Wait for me again`, and all decisions are reviewed. A new run of the job starts attended. |
| In a Desktop session a scheduled task, a subagent report or a cross-session message counts as a prompt and sets the mode back to attended with nobody there (DR-13, D-8). | Medium / Low | The safe direction: the next request waits one window, then the job is unattended again. |
| run-job and blast-off each run a timeout clock on a child (`JOB_CHILD_TIMEOUT`, default 14400 s in `scripts/run-job:71` and 7200 s in blast-off); a wait on a card counts toward it, and a child that runs out is killed and replaced. | Low / Medium | Each wait is at most 45 minutes, but every return to attended allows another, so a child whose user keeps answering late can add several. Keep `wait_minutes` well below a lowered `JOB_CHILD_TIMEOUT`. Teaching the runners about cards belongs to the same follow-up as the marker line. |
| Auto mode's fallback prompt after three classifier blocks decides itself after two minutes (D-13); whether it raises `PermissionRequest` was never observed. | Low / Low | If it does, the card outlives the prompt by up to the window; the transcript watch closes it once the tool result is written, and a late tap has no effect (V-6). |
| The broker dies with the session that started it, e.g. a blast-off child's systemd scope (DR-2). | Medium / Low | Every waiting hook restarts it within 5 s (AC-3.3), and an at-once decision first lets a fresh broker read waiting taps (AC-5.5). The offset file prevents replays. A tap made after a job's last request waits for the next broker start. |
| The broker stays up for as long as 24 hours after an unattended run (DR-2). | Certain after a timeout / Low | One idle long poll every 25 s. It ends when the notice is tapped, the mode key is attended again, or 24 hours pass. `session-cards status` shows it. |
| Polling files adds up to 0.5 s each way (DR-3). | Certain / Low | Inside NFR-1 and NFR-2's 3 s. |
| Claude does not run `decided`, or writes it with a character the own-CLI check refuses (DR-5, DR-8). | Medium / Low | The decision stays `open`, still counts as unreviewed, and the review shows no recorded choice. A refused call gets M-OWNCLI and is rewritten (AC-5.6). |
| A user back at the desk who neither taps nor prompts misses later questions (DR-6). | Medium / Medium | The notice card offers `Wait for me again`; answering any card or desk dialog also sets the mode back; all decisions are reviewed before completion. |
| The own-CLI check approves something it should not (DR-8). | Low / Medium | It approves two read-or-record subcommands of one absolute path, and rejects `$`, backticks, backslashes, `#`, line breaks and every unquoted operator. AC-5.6 is the negative table; the algorithm was run against it, and the second review's fuzzing found no command wrongly allowed. Deny rules and `PreToolUse` guards still run before any permission request. |
| Front-loaded approvals were deferred on a premise that holds less well than stated: `acceptEdits` Desktop sessions do prompt for unlisted commands (DR-8). | Medium / Low | More permission cards than expected in those sessions; each is a tap. The deferred spec should start from this fact. |
| Folder names and command text reach Telegram's servers; a command can contain a secret (DR-9). | Medium / Medium | 300-character cap, no file contents, `SESSION_CARDS=off` for sensitive work, README warning. |
| Hand-rolled HTTP retry and long polling have bugs a library would not (DR-10). | Medium / Low | Six methods, all covered against the fake server, including 429, 400 and 500 (AC-3.4). |
| "Adjustable" stops at 45 minutes, and 1905 s to 2700 s is untested (DR-11). | Low / Low | A hook killed by its timeout fails open to the desk (V-8). |
| Two `getUpdates` readers on one token, or a webhook set on the bot, break delivery. Concurrent-reader errors are not in the docs and were not tested live (needs the user's token). | Low / High | One broker under `flock`; `setup` takes the same lock; a `getUpdates` error naming a webhook or a conflict is written to `broker.log` and shown by `session-cards status`. |
| A child that asks early blocks past `session-switcher`'s 180 s wait, or its parent reads a reply that carries the marker line. | Medium / Low | The parent already handles a timeout (exit 2, `bin/session-switcher:142-147`); the skill documents `session-relay read`, `session-cards status` and what the marker line means. |
| A held session's hook is frozen past its deadline. | Low / Low | On release it applies whatever is there: an answer if one arrived, else the deadline path. |

## 9. Testing & Validation

- **Automated.** `tests/cards-smoke.sh` starts `tests/fake-bin/fake-telegram` on a free local port, points `CARDS_API_BASE`, `CARDS_CONFIG` and `CARDS_STATE_DIR` at a temp dir, and drives `session-cards hook` with event JSON on stdin. Its config sets `card_delay_seconds: 0` except where a criterion names another value. It needs `python3` only. Run: `tests/cards-smoke.sh`, then `tests/smoke.sh` (unchanged tools must stay green).
- **Live.** AC-1.4, AC-3.6, AC-4.5, AC-6.5, AC-7.2, AC-8.4, AC-9.1, AC-9.2 and AC-9.3 need the real bot, a phone, and real sessions with the user's own settings loaded. They are run by a person and recorded in the PR.
- **Re-probe.** After a Claude Code upgrade, re-run `docs/ideas/phone-decision-cards-probe/driver.py` for `perm_hook_wins`, `ask_hook_wins`, `ask_desk_wins`, `ask_multi`, `perm_late_hook_allow`, `perm_desk_slow` and `perm_hook_denies_linger`, and `tmux_env_probe.sh`.

Derived criteria check: empty input (AC-1.3 no config; AC-2.2 Done with nothing ticked), maximum size (AC-2.3, AC-2.5, AC-4.3), concurrency (AC-3.3), dependency failure (AC-3.4, AC-5.7), permission denied (AC-4.2, AC-5.2), tampering (AC-1.2, AC-5.6, AC-5.9), negative path per phase (AC-1.2, AC-1.3, AC-2.4, AC-3.4, AC-4.4, AC-5.3, AC-6.1, AC-7.1, AC-8.2, AC-9.1), liveness (`session-cards status` and `broker.log`, AC-5.4).

### Traceability

| FR | Criterion | Check | Test |
|---|---|---|---|
| FR-1, FR-2, GC-3, NFR-2 | AC-1.1 | Within 3 s, one tap on Blue yields `allow` with `answers {"Which color?": "Blue"}`; one send, one callback answer, one closing edit | `tests/cards-smoke.sh` |
| FR-9, FR-34 | AC-1.2 | A tap from another chat or sender and an unsigned or wrongly signed answer file are ignored; the real tap is then accepted | `tests/cards-smoke.sh` |
| FR-10, GC-3 | AC-1.3 | No config or no token: exit 0, empty stdout, zero Telegram calls | `tests/cards-smoke.sh` |
| FR-1, FR-2, FR-7 | AC-1.4 | Live: card within 10 s; tmux and Desktop both reply `CHOSEN=Blue` after a phone tap; desk dialog closes | manual |
| FR-28, GC-6 | AC-1.5 | `setup` takes the chat that sends the one-time code and prints the snippet with `"timeout": 3000` and the deny rules; no token file, `--yes` outside tests, or a running broker exits 1 | `tests/cards-smoke.sh` |
| GC-1, GC-2, GC-4, GC-7, GC-8, NFR-4 | AC-1.6, AC-2.6, AC-3.8, AC-4.6, AC-5.11, AC-6.6, AC-7.3, AC-8.5, AC-9.4 | With no network or account, smoke ends `0 failed` with the `constraints` group: stdlib imports, no bypass strings, `set -euo pipefail`, 0700/0600, token absent | `tests/cards-smoke.sh` |
| FR-5 | AC-2.1 | Two questions: no output until both cards are answered | `tests/cards-smoke.sh` |
| FR-4 | AC-2.2 | Taps B, A, Done give `"A, B"`; empty Done is refused | `tests/cards-smoke.sh` |
| FR-3 | AC-2.3 | A reply's text becomes the answer, word for word; the outcome line is cut to 200 characters | `tests/cards-smoke.sh` |
| FR-8 | AC-2.4 | A tap on a closed card gets `This card is closed.`; stray text gets `Reply to a card to answer it.` | `tests/cards-smoke.sh` |
| FR-24, GC-5 | AC-2.5 | Long question, labels and descriptions: card ≤ 3800, closing edit ≤ 4096, callback data ≤ 64 bytes, no `parse_mode`, no paths; a refused closing edit still removes the buttons | `tests/cards-smoke.sh` |
| FR-7 | AC-3.1 | A `tool_result` for the call's id closes the card as `Answered at the desk`; hook silent | `tests/cards-smoke.sh` |
| FR-29 | AC-3.2 | SIGTERM or SIGKILL of the hook, or the death of the engine process above a shell, ends the card with `Session ended` | `tests/cards-smoke.sh` |
| FR-25 | AC-3.3 | One broker for two sessions, outside their process trees; restart within 6 s, also between two taps of one request; idle exit | `tests/cards-smoke.sh` |
| FR-23 | AC-3.4 | HTTP 500 and 400: the hook never prints `allow`, and a 400 is not retried; HTTP 429: one send after `retry_after` | `tests/cards-smoke.sh` |
| NFR-1, NFR-3 | AC-3.5 | Sends at least 1.0 s apart; each request's first card within 3 s of its send slot | `tests/cards-smoke.sh` |
| FR-7 | AC-3.6 | Live: a desk answer wins on both hosts and the card closes as `Answered at the desk` | manual |
| FR-38 | AC-3.7 | A desk answer inside the card delay sends nothing to Telegram; otherwise the card goes out when the delay ends; an over-long delay is cut to half the window | `tests/cards-smoke.sh` |
| FR-6 | AC-4.1 | Bash card shows the command; Approve gives `{"behavior": "allow"}` | `tests/cards-smoke.sh` |
| FR-6 | AC-4.2 | Deny gives `deny` with `Denied by the user on their phone.` | `tests/cards-smoke.sh` |
| FR-24 | AC-4.3 | Command cut to 300 characters with the "shown" line; `Write` shows the path and `(content not shown)`, never content | `tests/cards-smoke.sh` |
| FR-30, FR-6 | AC-4.4 | `ExitPlanMode`: no card; text reply to a permission card is refused | `tests/cards-smoke.sh` |
| FR-6, FR-7 | AC-4.5 | Live, user settings loaded, `ask` rule for `touch`: Deny leaves no file and closes the desk prompt; Approve creates the file | manual |
| FR-11, FR-12, FR-32, FR-35, GC-6 | AC-5.1 | Unanswered question: `deny` naming `decided <id>` and the marker line, decision `pending`; `open` and unattended only after the transcript shows the deny; window clamped to 45 | `tests/cards-smoke.sh` |
| FR-13, FR-32, FR-35 | AC-5.2 | Unanswered permission: `deny` with the marker line; `decided` with choice `denied` once confirmed | `tests/cards-smoke.sh` |
| FR-35 | AC-5.3 | A deadline on a call the desk had approved: decision voided, mode stays attended; unmatched decision confirmed after 60 s | `tests/cards-smoke.sh` |
| FR-14, FR-27 | AC-5.4 | Unattended: `deny` within 2 s (8 s with the broker stopped), one notice card edited for the second decision, `status` shows it | `tests/cards-smoke.sh` |
| FR-14, FR-15, FR-25 | AC-5.5 | The broker stays up for a notice; a tap, a phone answer, a desk answer, a desk prompt or an answered question returns to waiting; a fleet child's prompt does not | `tests/cards-smoke.sh` |
| FR-16, FR-22, FR-23 | AC-5.6 | `decided` records choice and reason; the own-CLI call is allowed; sixteen operator, `#`, path, subcommand and tool cases are not; a refused `decided` gets M-OWNCLI and no decision | `tests/cards-smoke.sh` |
| FR-33 | AC-5.7 | Card never delivered (500 or 400): the deadline still gives `deny` and, once confirmed, unattended | `tests/cards-smoke.sh` |
| FR-12, FR-14, FR-15 | AC-5.8 | Two sessions on one `run-job-*` server share the unattended state; a new server for the same job, or no tmux, does not | `tests/cards-smoke.sh` |
| FR-36 | AC-5.9 | `attend` and `dismiss` refuse without a terminal and work under a pseudo-terminal | `tests/cards-smoke.sh` |
| FR-12 | AC-5.10 | A partly answered request: the deny message names the answers the phone gave | `tests/cards-smoke.sh` |
| FR-17 | AC-6.1 | `Stop` blocks once with R-STOP; again only after a new decision, a Redo or a prompt; never in a fleet child, for a `pending` decision, or when nothing is unreviewed | `tests/cards-smoke.sh` |
| FR-18 | AC-6.2 | A review question is known by its id, shows the logged decision, waits even when unattended; the deadline gives M-REVIEW | `tests/cards-smoke.sh` |
| FR-19 | AC-6.3 | Redo keeps the decision unreviewed with its note; a later Accept closes it, across sessions; unknown ids change nothing | `tests/cards-smoke.sh` |
| FR-20, FR-32 | AC-6.4 | Reminders: review-first on a prompt, carry-on in a fleet child, inform-only at session start for decisions under 14 days old; none when clean | `tests/cards-smoke.sh` |
| FR-12, FR-17, FR-19, FR-32 | AC-6.5 | Live: unanswered question, own decision, marker line, blocked stop, review card, Accept recorded | manual |
| FR-21 | AC-7.1 | `SessionStart` prints `B-START`, `B-LATER` for a later child, or `B-RESUMED` after a compaction, resume or fork, when enabled; nothing when disabled | `tests/cards-smoke.sh` |
| FR-21 | AC-7.2 | Live: a run-job child started from a real brief asks both open points before it changes a file, in two of three runs; a second child does not repeat them | manual |
| FR-26 | AC-8.1 | Labels: folder plus a four-character session tag; folder plus `sw-<id>`; folder plus `job <name>` | `tests/cards-smoke.sh` |
| FR-31 | AC-8.2 | `session-relay send` still exits 5 on a dialog and now mentions the card; old smoke green | `tests/smoke.sh` |
| FR-27, FR-28, FR-36 | AC-8.3 | README and skill document the tool, config keys, hook events, setup steps, the terminal-only commands, the kill switch and the guardrail note | `grep` on `README.md`, `skills/session-cards/SKILL.md` |
| FR-17, FR-26, FR-32 | AC-8.4 | Live: a `session-switcher` child's card is labelled, its stop is not blocked, and `session-relay last` ends with the marker line | manual |
| FR-37 | AC-9.1 | Live: with the hooks in the real settings, a plain `claude` session sends a card after the default delay and none when answered at the desk first; `"enabled": false` stops it | manual |
| FR-6, FR-17, FR-37 | AC-9.2 | Live, real Desktop session: question card, permission card in `acceptEdits` mode, and the unattended review cycle | manual |
| FR-14, FR-26, FR-32, FR-37 | AC-9.3 | Live, real run-job job: labelled card, job-wide unattended state, marker line, and a second run that starts attended | manual |

## 10. Open Questions

None.
