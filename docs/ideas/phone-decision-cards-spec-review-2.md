# Second adversarial review of the phone decision cards spec

Run on 2026-12-01 by a fresh reviewer agent with no context beyond the spec path and the problem statement. It reviewed [`phone-decision-cards-spec.md`](phone-decision-cards-spec.md) at commit `273c967`, the revision made after the [first review](phone-decision-cards-spec-review.md). The reviewer's report is below, unedited apart from angle brackets that the tooling had escaped. 27 findings: 5 HIGH, 9 MEDIUM, 13 LOW, none CRITICAL.

**State on 2026-12-02: triaged with the user and applied to the spec, except F5, which the user waived.** What was done about each finding is in the table at the end. The second revision has not been reviewed again.

## The reviewer's report

I checked the spec against the repo files it cites, the two external launchers, the live Claude Code and Telegram docs, the user's `~/.claude/settings.json` (structure only), this Desktop session's own command line and transcript, and small local experiments. I formed my findings before opening the earlier review and read it only for the last step.

**What held up**
- Every repo file:line citation I opened says what the spec claims, except the slips in F27.
- All D-1 to D-13 quotes and the Telegram quotes are in the live docs, including Bot API 10.5 dated November 22, 2026.
- `check_spec.py` passes with 34 FRs and 47 ACs.
- I found no command the own-CLI check wrongly allows; a vertical-tab case my fuzz flagged is one word in real bash.
- The decision records' rejected alternatives are genuine, bar the one gap in F23.
- Nothing rates CRITICAL beyond what §8 row 1 already concedes.

**Spot-check of the earlier review's change table**
- I checked the rows for F1, F3, F4, F7, F10, F11, F12, F13, F16, F20, F21, F22, F23, F24, F26, F27 and F28. Every claimed change is in the spec text.
- Six of those fixes brought a new problem with them, tagged in my F1, F6, F7, F9, F10 and F19 below.

**Not verified**
- I could not start `claude` or reach Telegram, so engine and Bot API behaviour claims are marked "not verified" with what would settle them.

- **F1 · HIGH (fix before merge) · attack 4** — §5 "Mode key", DR-13, FR-12 to FR-15, terminology line 61 ("It starts attended"). A job's unattended state is never cleared or expired, and its key is the same on every run of that job, so a later run can start already unattended and decide its job-start questions at once. That defeats ask-early for any re-run after one timeout. Evidence: `scripts/run-job:63-64` builds the server name from a hash of the job dir, and `bin/blast-off:26` documents `tmux -L blast-off-<name>`. §5 line 238 puts state in a reboot-surviving folder and defines no delete for `unattended.json`. `SessionStart` only prints text. A grep of §8 for re-run, stale, expire or reset finds no such risk row. Introduced by the fix for review F4. Fix: reset or expire the key at job start and add a second-run case to AC-5.7. A per-run key from `$TMUX`'s second field (the server pid) might work but is unverified.

- **F2 · HIGH (fix before merge) · attack 7** — V-11, DR-4, handler step 6, FR-7. Desk detection waits for a `tool_result` line, but that line appears when the tool finishes, not when the desk approves. Approve a slow command at the desk and the card stays open with live buttons; a Deny tap then shows `Denied` on a command that is running. A call that outlasts the window is logged as a timeout: the job flips to unattended and gets a false `denied` decision. Evidence: V-11 was measured on `touch` and a deny (`driver.py:21,31`). In this session's transcript (engine 2.1.330), results landed 110 s (Bash) and 7868 s (Agent) after the `tool_use`, and the only lines naming the id in between were `PreToolUse` attachments at +0 s. Not verified live, and permission wait is not separable from run time in that data. A probe where the desk allows `sleep 120` while the hook sleeps longer would settle it. Fix: run that probe, find a grant-time signal, or say cards for slow tools can show a false outcome and stop the deadline path acting on them.

- **F3 · HIGH (fix before merge) · attack 1** — §2 success metrics, Phase 8 non-goals, AC-1.4 to AC-8.4. Every criterion can pass while no real session on the machine sends a card. Registering the hooks in `~/.claude/settings.json` is a Phase 8 non-goal with no criterion. Live checks use `claude --settings <snippet>` or a throwaway folder. Desktop is checked only for questions (AC-1.4, AC-3.6); permission cards, unattended mode, the Stop gate and ask-early are tmux-only. No run-job or blast-off child is checked at all, which §8 concedes. Evidence: spec lines 404, 782 and 807; the real settings already carry 5 `Stop`, 7 `UserPromptSubmit` and 12 `SessionStart` hooks that no criterion runs beside. Review F8's fix closed only part of this. Fix: add a final phase that registers the snippet and runs one question and one permission card from a Desktop session and from a run-job child under the real settings.

- **F4 · HIGH (fix before merge) · attack 1** — FR-21, `B-START`, AC-7.2, G5. Both fleet brief templates tell children not to ask, so `B-START` contradicts the brief in two of the three background launchers. The spec does not say which wins. AC-7.2 measures a bare tmux session given a prompt that flags its own gap, which is not the fleet case. Evidence: `my-skills/skills/big-next-job/templates/brief.md:4` says "Do not ask the owner for feedback after you start: make the best supported, reversible choice and record it". `blast-off/templates/brief.md:194` says "**Never** ask the owner a question in chat". A grep of §8 for brief or template finds nothing. Fix: decide it in a decision record (cards override the brief, or fleet children get no `B-START`), and make AC-7.2 run a child started from a real brief template.

- **F5 · HIGH (fix before merge) · attack 6** — §8 Risks. The largest risk left when the spec is built exactly as written has no row: whoever controls the configured Telegram chat operates every session. FR-9 authenticates by chat id alone, FR-3 passes a typed reply to Claude word for word as the user's answer, and FR-6 lets the same chat approve the permission prompt that follows. A lost unlocked phone or a taken-over Telegram account is remote control of the machine. Evidence: `sed -n '791,820p' … | grep -c -i -E 'account|takeover|stolen|lost|unlock|authenticat|impersonat|chat id|chat_id|hijack|compromis|someone else'` prints 0. Row 1 covers only a local session forging files; the Telegram row covers only privacy. Fix: add the row with a decision, for example permission approvals needing a second factor or being off by default, plus a documented kill switch.

- **F6 · MEDIUM (fix when convenient) · attack 2** — FR-7, FR-14, FR-15, FR-33, G2, §8 transcript row. A fleet child has no desk route back to attended. Once its key is unattended, the hook denies within seconds, so the desk dialog is cancelled before a returned user can answer. FR-15 forbids a prompt there from changing the mode, and no CLI command sets a key attended. After a Telegram outage (FR-33) the only way back is a tap on the service that is down. Evidence: the CLI list in Phases 1 and 5 is `hook`, `setup`, `decided`, `decisions`, `status`. The transcript row's mitigation "any desk prompt flips it back (FR-15)" contradicts FR-15 for fleet children. Introduced by the fixes for review F20 and F24. Fix: add `session-cards attend <key>` for a human at a terminal and correct that row.

- **F7 · MEDIUM (fix when convenient) · attack 1** — FR-16, FR-22, FR-23, M-QUESTION, AC-5.5. The own-CLI check refuses commands that follow M-QUESTION's template exactly when the choice or reason contains `$`, `#`, a backtick, a backslash or a line break. Where Bash prompts, the refused call becomes a permission request. Unattended, that is denied with "Do not retry it", logs a second false decision and sends a notice card, and the real decision stays `open`. Evidence: I ran the spec's algorithm in `own_cli_fuzz.py`. It refused `… "cheaper: saves about $5 a month"`, `… "matches issue #12"`, ``… "Use `ruff`" …`` and a two-line reason; AC-5.5 tests no such case. Introduced by the fix for review F1. Fix: name the forbidden characters in M-QUESTION, or take choice and reason on stdin, and give a refused own-CLI call its own message instead of the at-once permission path.

- **F8 · MEDIUM (fix when convenient) · attack 7** — §3, V-1, V-13, V-17, DR-8 context. The mode claims are weaker than stated.
  - A Desktop session's mode comes from the host's `--permission-mode` flag, which outranks `defaultMode`. This session's host passes `--permission-mode=acceptEdits`, and §3's flag list omits the flag. DR-8's "seldom raises a `PermissionRequest`" is therefore unverified for Desktop.
  - The user-settings re-runs still forced default mode (`driver.py:104`).
  - `tui_probe.sh:30` passes `--setting-sources project` and no mode flag, so the "auto mode" evidence for V-1 cannot be reproduced from the documented command.
  - No probe ran `AskUserQuestion` on the Desktop-style host in auto or acceptEdits.
  - The raw logs were not kept (probe `README.md:59`).
  
  Evidence: `/proc` cmdline of this session's `ccd-cli`; permission-modes doc ("the first of these that applies: 1. The `--permission-mode` flag"). Fix: correct §3 and DR-8, re-run `ask_hook_wins` and `auto_ask_rule` with the real mode values, and keep the logs.

- **F9 · MEDIUM (fix when convenient) · attack 7** — §8 row 1, DR-15, GC-4. The row says the user's guard hook "stands in front of the token"; it does not. The guard matches the text `/.config/secrets` in a command (`~/.claude/hooks/secrets-guard.py:39,59`). The spec ships `read_token(config)` and `sign(token, request_id, values)` in `lib/cards_store.py`, so one Python line forges a signed answer without naming that path. Any process that starts the broker with `CARDS_API_BASE` set gets real-token signatures against a fake server, and the token is sent in the URL. Evidence: read of the guard and the Phase 1 Produces list; not run, since no code exists. Introduced by the fix for review F27. Fix: drop the guard-hook claim, honour `CARDS_API_BASE` only alongside a non-default `CARDS_STATE_DIR`, and leave the classifier as the only named guardrail.

- **F10 · MEDIUM (fix when convenient) · attack 4** — AC-2.1 against Phase 3. AC-2.1 requires "when the broker is killed between the two taps, the second tap still completes". The hook's "broker restart in the wait loop" is a Phase 3 file change, so on Phase 1-2 code nothing restarts the broker. Evidence: Phase 2 and Phase 3 Files lists; Phase 1 gotchas mention only idle exit and a 2 s retry. Added by the fix for review F16. Fix: move the restart into Phase 2, or move that clause to AC-3.3.

- **F11 · MEDIUM (fix when convenient) · attack 5** — §2 non-goals, FR-30. `ExitPlanMode` approvals and MCP elicitation get no card and no decision record, only a non-goal line. A session blocked on either sends nothing and has no unattended fallback, so a fleet child hangs until its runner's timeout. The problem statement says a session sends a card "when it is blocked on the user". Evidence: the hooks doc says `AskUserQuestion` and `ExitPlanMode` both "need this field" (`updatedInput`) on a `PermissionRequest` allow, and documents an `Elicitation` hook event, so both are reachable. Probe `README.md:56` also records a startup dialog that blocks before any hook. Fix: add a decision record with the reason, and specify at least the unattended deny for `ExitPlanMode`.

- **F12 · MEDIUM (fix when convenient) · attack 5** — §2 line 26, `B-START`, DR-9, DR-11, DR-14. Line 26 calls DR-8 "the one place the spec departs from the intent doc". That is false. DR-9 widens "only the question text leaves the machine", DR-11 caps "adjustable" at 45 minutes, and DR-14 drops the review gate for fleet children. One departure has no decision record at all: the intent says Claude "asks every question it can foresee … all up front", while `B-START` asks only "where a wrong guess would be costly, … one question per call". Evidence: intent doc lines 10, 14-16; Phase 7's gotcha is the only mention. Fix: correct line 26 and add a decision record for the ask-early narrowing.

- **F13 · MEDIUM (fix when convenient) · attack 1** — FR-19, DR-7, status table, AC-6.3, R-STOP. `redo` counts as reviewed. The marker stops and the Stop gate opens the moment the user says Redo, not when the work is redone; the intent says "accepts it or has it redone. Only then". The review card also shows whatever Claude wrote after `[d-…]`, not the logged prompt, choice and reason. Evidence: spec lines 281-288 and 321. Fix: keep `redo` unreviewed until a follow-up Accept, and have the hook build the review card body from the decision log.

- **F14 · MEDIUM (fix when convenient) · attack 2** — decision log, FR-17, FR-20, R-START. A decision cannot be voided or expired, and false ones arise several ways: a missed desk answer (F2), a refused `decided` (F7), or a review question with the wrong header, which is then treated as a plain question and logged anew. Each one blocks Stop, and R-START repeats in every later session in that folder, fleet children included. A human has no terminal command to clear one. Evidence: `record_review` is reachable only through `PostToolUse` (Phase 5 Produces, DR-7). Fix: add a human-run `session-cards dismiss <id>` that needs a TTY, and an age limit on R-START.

- **F15 · LOW (optional) · attack 1** — "Broker behaviour", step 6. The broker writes the outcome line (`Approved`, `Answered: Blue`) as soon as a tap arrives, before the hook confirms the answer was used. A tap that lands just after the deadline or just after a desk answer shows an outcome that did not happen. Evidence: spec lines 300-302 and 381; V-6 shows a late hook answer is ignored. Fix: the broker edits the card only from the hook's `closed/<id>.json` reason.

- **F16 · LOW (optional) · attack 4** — FR-29 against AC-3.2. FR-29 covers "a session ends or its hook dies", but AC-3.2 kills only the hook. The parent-death check assumes the hook's parent is the `claude` process. Evidence: not verified for hooks; this session's Bash tool has an `sh` between `claude` and the command. If hooks do too, the hook outlives a killed session and later takes the deadline path for it. Fix: add a case that kills the hook's parent, and watch the session pid from `/proc` rather than `getppid()`.

- **F17 · LOW (optional) · attack 2** — "Card formats", GC-5, broker 4xx rule. The closing edit can exceed 4096 characters: a 3000-character question, four options with 200-character descriptions, then up to 213 characters of `Answered:` line. The resulting 400 is "not retried", so the card keeps live buttons. Option labels in the body have no cut. Whether Telegram counts as Python's `len()` does is not verified. Evidence: arithmetic on spec lines 367-370; the Bot API says "1-4096 characters after entities parsing". Review F11's fix cut the answer but not the total. Fix: reserve 220 characters, cut labels, and fall back to `editMessageReplyMarkup` on a 400.

- **F18 · LOW (optional) · attack 4** — NFR-1 against NFR-3. A four-question request cannot be "sent within 3 seconds" at one message per 1.05 s, and notice cards share the same slot. AC-3.5 measures only the first send. Fix: define NFR-1 as the first card, and send request cards before notices.

- **F19 · LOW (optional) · attack 2** — FR-14, DR-2. Each at-once decision sends its own notice card with no cap, so a job that keeps hitting denied permissions sends a card every 1.05 s. A blast-off broker is stopped with each child's scope (`blast-off/lib/child.sh:146`), so a `Wait for me again` tap after the job's last request is never read. This comes with the fix for review F7. Fix: one notice per mode key, edited in place with a count.

- **F20 · LOW (optional) · attack 2** — FR-5, deadline path. When some cards of a multi-question request are answered on the phone and one is not, the deadline denies the whole call and the user's given answers are thrown away. Fix: pass them in M-QUESTION as "already answered".

- **F21 · LOW (optional) · attack 2** — FR-15. A phone tap on a permission card does not set the mode attended; only an answered `AskUserQuestion` does, since the `PostToolUse` matcher is that tool. Fix: the broker writes `attended.json` on any valid tap from the configured chat.

- **F22 · LOW (optional) · attack 2** — FR-28, `setup`. The chat is whichever private chat messaged the bot first. `--yes` skips the confirmation, and the confirmation shows only a display name. Fix: `setup` prints a one-time code the user must send to the bot; keep `--yes` for the fake server only.

- **F23 · LOW (optional) · attack 3** — DR-1. It never weighs the first-party phone route, Remote Control. The docs give it "Push when actions required for permission prompts and questions", and it keeps forwarded prompts and `AskUserQuestion` questions open until answered. It has no unattended mode, so the decision may stand, but a competent engineer would have listed it. Fix: add it as a rejected alternative with the reason.

- **F24 · LOW (optional) · attack 7** — DR-1 consequences, V-1. "V-1 is not in the docs" is out of date. The `PermissionRequest` decision table now says `AskUserQuestion` and `ExitPlanMode` "need this field" (`updatedInput`), which documents answering a question from this hook. Fix: cite it as a D-row and soften the "engine behaviour only" risk row.

- **F25 · LOW (optional) · attack 7** — §8 runner-timeout row. "At most one full wait per job (DR-13)" is not true. Each return to attended (a tap, or an answer near the end of the window) allows another full wait, and blast-off's child clock is 7200 s. Fix: say "one full wait per return to attended" and give the sum.

- **F26 · LOW (optional) · attack 2** — smaller points the implementer must guess.
  - Which field carries the chat id for a callback query (`message.chat.id` or `from.id`), and what to do with an `InaccessibleMessage`.
  - The request record's `mode_key` in Phases 1-4, before `mode_key()` exists in Phase 5.
  - What `setup` does while a broker holds the lock.
  - Whether `broker.log`, `hook-errors.log` and the decision files are ever trimmed.

- **F27 · LOW (optional) · attack 7** — §3 citations. `lib/session_panes.py:273` reads `JOB_DIR`; blast-off sets it at `blast-off/lib/child.sh:50`. `bin/blast-off:26` is a usage comment, not the code that names the server. `bin/session-airspace:28` is the held-file comment; the start-time read is at line 105. Fix: cite the lines that do the work.

Links:
Claude Code hooks — https://code.claude.com/docs/en/hooks
Claude Code permissions — https://code.claude.com/docs/en/permissions
Claude Code permission modes — https://code.claude.com/docs/en/permission-modes
Claude Code channels reference — https://code.claude.com/docs/en/channels-reference
Claude Code settings — https://code.claude.com/docs/en/settings
Claude Code Remote Control — https://code.claude.com/docs/en/remote-control
Agent SDK user input — https://code.claude.com/docs/en/agent-sdk/user-input
Telegram Bot API — https://core.telegram.org/bots/api
Telegram Bots FAQ — https://core.telegram.org/bots/faq

## What was done

### The user's decisions (2026-12-02)

1. F3, no real session is ever checked: **add a rollout phase.** Phase 9 registers the hooks in the real settings and live-checks a Desktop session and a run-job child.
2. F4, ask-early against the fleet briefs: **cards win.** A child may ask despite its brief's no-ask rule.
3. F5, whoever holds the Telegram chat controls the sessions: the user answered **"Don't worry about this."** No change to the spec.
4. F12, the ask-early wording. The user's answer, word for word: "It should run a trace through of the spec. Maybe even a very, very light prototype, pseudocode. I don't know what a good way would be to try and identify all possible questions, but we should try and do that." `B-START` now tells a session to trace the job for every question before it starts. "One question per call" is the spec's own reading of the user's standing one-at-a-time rule.
5. F23, Remote Control. Told that Claude Code's own Remote Control already pushes questions and permission prompts to the Claude mobile app, the user chose **"Keep Telegram, carry on"**.

### Probes and lookups run for the triage

Scripts and trimmed output are in [`phone-decision-cards-probe/`](phone-decision-cards-probe/README.md).

- `perm_desk_slow` (F2): confirmed. After the desk approved a 40-second command, the transcript got no line for that call until it finished, and a hook deny printed meanwhile did nothing.
- `perm_hook_denies_linger` (F2): the engine acts on a hook's answer only when the hook process exits, so a hook cannot check its own result after printing.
- `ask_hook_denies`, re-run (F2): a denied question's result in the transcript is the hook's message word for word, so the fix's check works for questions as well as commands.
- `ask_hook_wins_auto`, `ask_hook_wins_accept`, `perm_accept_edits` (F8): questions reach the hook in `auto` and `acceptEdits` modes on the Desktop-style host; in `acceptEdits` an unlisted command raises a permission request.
- F8: 13 Desktop engine processes were running, 10 with `--permission-mode=auto` and 3 with `--permission-mode=acceptEdits`.
- F1: the second field of `$TMUX` is the tmux server's pid, and both launchers start a new server per run.
- F4: both brief lines read in the templates. F11: neither launcher passes a `--permission-mode` flag. F24: the `updatedInput` line read in the hooks doc. F23: the Remote Control doc read.

### What changed per finding

| Finding | About | What changed in the spec |
|---|---|---|
| F1 | A job's unattended state carried over to its next run | The mode key now includes the tmux server's pid, which changes on each run (§5 "Mode key", DR-13, AC-5.8, AC-9.3). |
| F2 | A desk approval of a slow command is not seen until it finishes | Confirmed by probe (V-20, V-21). An automatic decision is now `pending` until the transcript shows the hook's deny as the call's result; otherwise it is voided and the mode stays attended (FR-35, DR-17, AC-5.1 to AC-5.3). The spec says a card for such a call stays open and can show a wrong outcome. |
| F3 | Every check can pass with no real session sending a card | Phase 9, FR-37, DR-21, G6, three live checks (AC-9.1 to AC-9.3). The Phase 8 non-goal is gone. |
| F4 | `B-START` contradicts the fleet briefs | `B-START` states that cards override a brief's no-ask rule (DR-19). AC-7.2 runs a run-job child from the real brief template. Changing the templates is a named follow-up. |
| F5 | Whoever holds the Telegram chat controls the sessions | Waived by the user. No change. The sender-id check (FR-9) and the setup code (FR-28) came from F26 and F22, not from this finding. |
| F6 | A fleet child has no desk route back to attended | `session-cards attend`, terminal only (FR-36, AC-5.9), is the route back for a human at the machine. An answer to a request that is still waiting also sets the mode back (FR-15), but once a key is unattended its new requests are denied at once, so that seldom applies. The transcript Risks row is corrected. |
| F7 | The own-CLI check refuses honest `decided` calls with `$` or `#` | M-QUESTION tells Claude to use plain words; a refused call gets M-OWNCLI and logs no decision (FR-22, AC-5.6). |
| F8 | Mode claims weaker than stated | §3 lists the `--permission-mode` flag and the counts seen. V-22 and V-23 are new probes in the real modes. §5 says which mode each probe used and that `tui_probe.sh` passes none. DR-8 says its premise holds less well in `acceptEdits` sessions, with a Risks row. New probe output is kept. |
| F9 | The guard hook does not protect the token | The claim is removed. Risks row 1 and DR-15 say a session can forge a signature with one `Bash` command. `CARDS_API_BASE` is honoured only together with `CARDS_STATE_DIR`. |
| F10 | AC-2.1 needed a broker restart that arrives in Phase 3 | The clause moved to AC-3.3. |
| F11 | `ExitPlanMode` and MCP dialogs had no record | DR-20, the spec's own decision, with a Risks row. No unattended deny was added: it would leave the session stuck in plan mode. |
| F12 | Ask-early was narrowed without a record | Decision 4. `B-START` rewritten around a trace (DR-18). §2 lists every departure from the intent doc with its record. |
| F13 | `redo` counted as reviewed | `redo` stays unreviewed until a later Accept; the Stop gate blocks again after a Redo (FR-19, DR-7, AC-6.1, AC-6.3). The review card's body is built from the decision log (AC-6.2). |
| F14 | A decision could not be voided or dismissed | `void` comes from settling (F2). `session-cards dismiss`, terminal only (FR-36). A review question is recognised by its id, not its header. R-START covers only decisions under 14 days old. |
| F15 | The card showed an outcome before the hook confirmed it | The broker writes an outcome line only from the hook's `closed` file (§5 "Broker behaviour"). |
| F16 | The session-end check assumed the hook's parent is the engine | The hook finds the engine process among its ancestors (handler step 6); AC-3.2 kills an engine above a shell. |
| F17 | The closing edit could exceed 4096 characters | Card text is capped at 3800, option labels are cut, and a refused closing edit falls back to removing the buttons (FR-24, AC-2.5). |
| F18 | NFR-1 and NFR-3 could not both hold | NFR-1 is the first card of a request; request cards go before notices (AC-3.5). |
| F19 | One notice card per decision, with no cap | One notice card per mode key, edited for each new decision (FR-14, AC-5.4). DR-2 states the limit when blast-off kills the broker. |
| F20 | Phone answers to part of a request were thrown away | The deny message names the answers already given (M-QUESTION, AC-5.10). |
| F21 | A tap on a permission card did not set the mode back | Any accepted tap or reply does (FR-15, AC-5.5). |
| F22 | `setup` took whichever chat wrote first | A one-time code confirms the chat; `--yes` works only in tests (FR-28, AC-1.5). |
| F23 | Remote Control was never weighed | DR-1 records it as rejected by the user (D-15). |
| F24 | "V-1 is not in the docs" was out of date | D-14 added; DR-1's consequences corrected. |
| F25 | "At most one full wait per job" was untrue | The runner-timeout Risks row now says each return to attended allows another wait. |
| F26 | Small points left to the implementer | Decided: sender and chat fields for taps and messages, an inaccessible message, `mode_key` before Phase 5, `setup` while a broker runs, log trimming. |
| F27 | Three citations pointed at the wrong lines | Corrected in §3 and the request record table. |

### Checks after the revision

These counts are from 2026-12-02, before the author's [trace](phone-decision-cards-trace.md) added to them.

- `python3 phone-decision-cards-probe/check_spec.py phone-decision-cards-spec.md`: 37 FRs, 54 acceptance criteria, 21 decision records, 9 phases, 9 live criteria; no FR without a criterion, no criterion missing from the traceability table, and every cited `V-`, `D-`, `DR-` and fixed-text name is defined.
- `python3 phone-decision-cards-probe/own_cli_test.py`: 3 commands allowed, 19 refused.
