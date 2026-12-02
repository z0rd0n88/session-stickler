# Adversarial review of the phone decision cards spec

Run on 2026-12-01 by a fresh reviewer agent with no context beyond the spec path and the problem statement. It reviewed [`phone-decision-cards-spec.md`](phone-decision-cards-spec.md) at commit `b2a874b` plus the traceability fixes made the same day. The reviewer's report is below, unedited. What was done about each finding is in the table at the end.

## The reviewer's report

Checked and holding: every repo file:line citation, the D-1 to D-7 quotes, Bot API 10.5, and the "no documented getUpdates-conflict error" absence claim. I saved doc copies to the session scratchpad; nothing in the repo was touched.

### 1. Passes-but-wrong

- **F1 · CRITICAL (fix now)** — §5 plain-command matcher, AC-7.3. `git push origin#;rm -rf x` is auto-approved. I ran the spec's algorithm on Python 3.12.3: tokens are `['git','push','origin']`, because shlex treats a mid-word `#` as a comment. `bash -c 'echo origin#;echo SECOND-COMMAND-RAN'` printed both lines. AC-7.3 has no `#` case, and the Risks row "rejects every unquoted operator" is false. `git push --receive-pack='sh -c id' /tmp/r` also passes. Fix: set `commenters = ''`, reject `#`, add both cases to AC-7.3.
- **F2 · HIGH (fix before merge)** — G4, AC-6.x. A switcher child's own Stop hook writes `done.json` on the stop the cards hook blocks (`bin/session-switcher:88`). Blast-off closes the window on `done.json` (`README.md:115`). No criterion checks what the runner reports, so the job reads complete with no review. Fix: an AC on runner-visible state, or a DR excluding fleet children from G4.
- **F3 · HIGH (fix before merge)** — FR-20 with FR-18. R-START says review "before other work"; a review always waits the full window, then M-REVIEW says "End your turn now". One unreviewed decision makes every later unattended session in that folder wait 30 minutes and quit. AC-6.4 only checks that text prints. Fix: R-START informs only.
- **F4 · HIGH (fix before merge)** — FR-14, AC-5.3. Mode is per `session_id` and "a session starts attended". A big-next-job chain is many sessions, so each child waits the full window on its first question. Fix: inherit mode by `JOB_DIR`/`SWITCH_PARENT`, or use one machine-wide "last user signal".
- **F5 · HIGH (fix before merge)** — FR-22, AC-7.2, AC-4.5. These are tested in default mode, but `~/.claude/settings.json` has `defaultMode: auto` and `ask` rules only for `.env` reads. A classifier block raises `PermissionDenied`, not `PermissionRequest` (hooks.md:40, V-13), and tool results are stripped from classifier input (permission-modes.md:633). Ticked approvals are never consulted, so G5 is unmet in the real configuration. Fix: add a live auto-mode AC or drop Phase 7 approvals, with a DR.
- **F6 · HIGH (fix before merge)** — FR-6, AC-4.3. Approve returns a bare `allow` for the whole command while the card shows 300 characters. `Write` is approved without its content. Fix: a truncated card gets Deny only, plus "answer at the desk".
- **F7 · HIGH (fix before merge)** — FR-15, AC-5.4. The broker exits 60 s after the last non-notice request. A later `Wait for me again` tap is read only when the next request restarts the broker, after step 5 has already auto-decided that request. Fix: step 5 drains pending updates first, and the AC runs with the broker exited.
- **F8 · MEDIUM (fix when convenient)** — §2 success metrics. No AC shows a card under the real user settings or from a run-job or blast-off child (registration is a Phase 8 non-goal). Desk-wins is never live: AC-3.1 uses a synthetic transcript, and probe `hook.py:47` only greps `"tool_result"`. Fix: one live desk-wins AC on both hosts.
- **F9 · MEDIUM (fix when convenient)** — AC-7.1 checks the printed text, not that Claude asks early. Fix: a live AC.
- **F10 · LOW (optional)** — AC-1.1 claims FR-25, but idle exit arrives in Phase 3. G1's 10 seconds has no criterion.

### 2. Guessable gaps

- **F11 · MEDIUM (fix when convenient)** — §5 broker errors. Every non-429 failure retries forever. `Answered: <answer>` with a long reply exceeds 4096 characters and returns 400 forever, blocking the single outbox. Fix: drop and log 4xx errors; cap the outcome line.
- **F12 · MEDIUM (fix when convenient)** — Step 6 desk detection. Three things are undecided: whether to rescan the whole transcript every 0.5 s or tail it, how to handle identical parallel calls, and what "input equals" means. Equality was never probed.
- **F13 · MEDIUM (fix when convenient)** — Phase 6 gate. It keys on `stop_hook_active`, but user settings hold five other Stop hooks. If one blocks first, the cards hook stays silent. Fix: keep its own "already asked" marker; the 8-continuation cap (hooks.md:2945) bounds loops.
- **F14 · MEDIUM (fix when convenient)** — Phase 7 gotcha. The B-START conflict check is left to the implementer. A conflict exists: `~/.claude/AGENTS.md` says "ask only when a wrong guess is costly" and to present decisions "one at a time".
- **F15 · MEDIUM (fix when convenient)** — AC-1.4 requires the Desktop dialog to close. The Risks table calls a stale dialog cosmetic. The spec does not say which wins.
- **F16 · LOW (optional)** — Smaller undecided points:
  - Partial answers and ticks have no state file, so a broker restart loses them.
  - The timeout outcome line says "Decided without you" for review and approvals.
  - The snippet's SessionStart matcher omits `fork` (hooks.md:297).
  - There is no stop-and-present gate after Phase 1.

### 3. Strawman decisions

- **F17 · MEDIUM (fix when convenient)** — DR-8. The native route is rejected on V-14: one attempt, granting a Bash rule from an `AskUserQuestion` request. Echoing `permission_suggestions` on the Bash request itself was never tried (hooks.md:2348; probe README:50). Neither was the settings.json allowlist the problem statement names.
- **F18 · MEDIUM (fix when convenient)** — DR-1, DR-2. No mention of channels permission relay, with its official Telegram plugin: "applies whichever answer arrives first and closes the other" (channels-reference.md:438-442). I did not verify it covers `AskUserQuestion` or Desktop. Fix: record it with a rejection reason.
- **F19 · LOW (optional)** — DR-6 and DR-12 each list one alternative; a short grace window was not considered. The other DRs' alternatives are genuine.

### 4. Composition failure

- **F20 · HIGH (fix before merge)** — AC-3.4 against AC-5.1. With Telegram down, AC-3.4 says the hook stays silent at the deadline; Phase 5 says deny and go unattended. Both stay in the smoke test and step 6 does not separate them. Fix: branch on `sent/<id>.json`, and say which behaviour is intended.
- **F21 · MEDIUM (fix when convenient)** — Phase 4 lists only `session_cards.py`, and the manifest says the broker changes in phases 2, 3 and 5. AC-4.4's `Use the buttons on a permission card.` and the `Approved`/`Denied` lines are broker behaviour.
- **F22 · MEDIUM (fix when convenient)** — The Phase 1 broker has no idle exit or backoff (both Phase 3), yet AC-1.4 runs it against real Telegram.
- **F23 · LOW (optional)** — DR-10 says seven API methods; the spec names six.

### 5. Intent drift

- **F24 · HIGH (fix before merge)** — FR-15 treats `UserPromptSubmit` as "a prompt at the desk". It also fires for background-subagent reports, scheduled tasks and cross-session messages (hooks.md:1529-1534). `session-relay send` pastes prompts too (`bin/session-relay:143-153`). An unattended session flips back with nobody there. Fix: ignore it when `SWITCH_ID` or `JOB_DIR` is set.
- **F25 · MEDIUM (fix when convenient)** — The problem says unattended "denies permissions". §4 Interdependencies checks ticked prefixes first, so an unattended session approves them. No DR.
- **F26 · LOW (optional)** — §1 says the answer returns through "the same hook that sent the card"; §5 says the hook never calls Telegram. FR-12 and FR-14 say "logged"; AC-7.4 logs nothing for approvals.

### 6. The missing top risk

- **F27 · HIGH (fix before merge)** — Not in the table. The hook prints `allow` on the strength of files the gated session can write: `answers/<id>.json` (ids are listable in `requests/`) and `sessions/<sid>/approvals.json`. The only tampering row covers the review gate, at Low/Medium. In auto mode a classifier decides whether that write runs. Fix: add the row, add deny rules for the state dir to the snippet, and state the Bash residual.

### 7. Unverified capability claims

- **F28 · HIGH (fix before merge)** — §5 says the probes used "Desktop's own flags". `driver.py:97` and `tui_probe.sh:30` use `--setting-sources=project`; Desktop uses `user,project,local` (§3). No probe ran beside the user's Orca `PermissionRequest *` hook, and the docs do not say how parallel decisions combine (hooks.md:411). Fix: re-run `perm_hook_wins` and `ask_desk_wins` with user settings.
- **F29 · MEDIUM (fix when convenient)** — FR-4, FR-5. Multi-question and multi-select were never probed (`driver.py:118-119` answers `questions[0]`). hooks.md says "join labels with commas"; D-5 says `", "`.
- **F30 · MEDIUM (fix when convenient)** — The auto-mode fallback prompt blocks itself after two minutes (permission-modes.md:563-580), and no classifier block was observed (probe README:45). Run-job's child timeout (`README.md:114`) against a 30-minute wait is absent from Risks.
- **F31 · LOW (optional)** — Remaining thin evidence:
  - V-11 is one version; the docs say transcript timing varies by version (hooks.md:2947).
  - V-15 comes from `ls`, with no subagent probe.
  - Sandboxed network prompts raise no `PermissionRequest` (hooks.md:2248), so they get no card.

Links:
hooks — https://code.claude.com/docs/en/hooks
permission-modes — https://code.claude.com/docs/en/permission-modes
channels-reference — https://code.claude.com/docs/en/channels-reference
Telegram Bot API — https://core.telegram.org/bots/api

## What was done

**State on 2026-12-01: every finding is applied to the spec or answered below.** The revised spec has not been reviewed again.

### The user's decisions on the review (2026-12-01)

1. Front-loaded approvals: **drop from this spec** (F1, F5, F17, F25). Keep the ask-early instruction. A later spec tests what reduces prompts under auto mode first.
2. Background children and "not complete until reviewed" (F2): **marker line now.** Once a session has unreviewed decisions, every reply it ends on finishes with `JOB NOT COMPLETE: unattended decisions await review.` Teaching blast-off and run-job to act on the line is a follow-up in their repo.
3. Unattended state (F4): **shared by the whole job**, keyed by the job's tmux server name (`run-job-*`, `blast-off-*`, read from `$TMUX`). Desktop and one-off sessions stay per session.
4. Approve on a card that cannot show everything (F6): **keep Approve** as first specified.
5. Telegram unreachable, card never delivered (F20): **go unattended** at the deadline like any unanswered card.

### Follow-up probes run after the review (scripts in `phone-decision-cards-probe/`)

- `ask_hook_wins` and `ask_desk_wins` re-run with `--setting-sources=user,project,local` (the user's real hooks loaded, including the Orca `PermissionRequest *` hook): both behaved as before. `perm_hook_wins` with user settings raised no prompt at all, because the user's own rules allow `touch`, so a permission card beside the user's hooks is still untested (F28).
- `ask_multi`: two questions in one call, the second multi-select; the hook answered `{"Which color?": "Blue", "Which toppings?": "Ham, Olives"}` and Claude received both (F29).
- The hook's `tool_input` equals the transcript's `tool_use` input as parsed JSON, for `Bash` and `AskUserQuestion` (F12).
- `tmux_env_probe.sh`: `$TMUX` and a variable set on the tmux window both reach a hook's environment (F4, F24).
- `own_cli_test.py`: the own-CLI check that replaces the prefix matcher allows 3 commands and refuses 17, including `#;rm -rf x` (F1).
- Channels docs read (F18): research preview; a session opts in at launch with `--channels`, which Desktop's fixed command line does not pass; the docs describe tool approval prompts, not questions; no unattended mode.
- `UserPromptSubmit` also fires for scheduled tasks, background subagent reports and cross-session messages (F24, confirmed in the hooks docs).

### What changed per finding

| Finding | About | What changed in the spec |
|---|---|---|
| F1 | `#` bypass in the plain-command matcher | The prefix matcher is gone with approvals. What is left is `own_cli_call`: it rejects `#`, sets `commenters = ""`, and allows only `<cli> decided` and `<cli> decisions`. The `#;` case is in AC-5.5. `lib/cards_approvals.py` is removed from the manifest. |
| F2 | A fleet child's `done.json` is written on the stop the review would block | Decision 2. FR-32 and DR-14: a fleet child's `Stop` is never blocked; its replies end with the marker line. Live AC-8.4 checks `session-relay last` shows the line. Runner changes are a named non-goal. |
| F3 | R-START made later sessions wait and quit | R-START informs only. A new R-CARRY tells a fleet child to carry on. Only R-PROMPT, in a session the user typed into, asks for the review first (FR-20). |
| F4 | Mode was per session, so each chain child waited | Decision 3. Mode key (§5 "State directory"), DR-13, AC-5.7. `$TMUX` reaching the hook is V-19. |
| F5 | Approvals untested under the user's auto mode | Decision 1: approvals removed. Live checks now run with the user's settings loaded; AC-4.5 adds an `ask` rule so `touch` prompts. |
| F6 | Approve on a card that shows 300 characters | Decision 4: Approve kept. The card now says `(first 300 of <n> characters shown)` or `(content not shown)` (FR-24, AC-4.3). Recorded in DR-9 and a Risks row. |
| F7 | A late `Wait for me again` tap was read too late | The broker stays up while a notice card is open (FR-25, DR-2). An at-once decision first gives a fresh broker 5 s to read waiting taps (FR-14, `polled.json`). AC-5.4 runs with the broker killed. |
| F8 | No live check under real settings or from a child | Live checks use default setting sources. New live desk-wins AC-3.6 on both hosts and live AC-8.4 from a `session-switcher` child. No live check from a run-job or blast-off child: stated as a non-goal of Phase 8 and a Risks row. |
| F9 | AC-7.1 checked text, not behaviour | Live AC-7.2: the first tool call is one `AskUserQuestion`, in two of three runs. |
| F10 | AC-1.1 claimed FR-25; G1's 10 s had no check | FR-25 removed from AC-1.1. AC-1.4 requires the card within 10 s. |
| F11 | Broker retried every error forever; long outcome line | Error rules in §5 "Broker behaviour": 429 waits, other 4xx is logged and not retried, 5xx backs off. The `Answered:` line is cut to 200 characters (AC-2.3, AC-3.4). |
| F12 | Desk detection left undecided | Read once, then tail from a byte offset; parsed-JSON equality (V-16); any matching open call counts; identical parallel calls share one outcome (handler step 6, DR-4). |
| F13 | The Stop gate keyed on `stop_hook_active` | Own marker file `review-asked.json`; block again only after a new decision or a new prompt (FR-17, DR-7, AC-6.1). |
| F14 | B-START conflicted with `AGENTS.md` | B-START rewritten: ask what would be costly to guess wrong, one question per call. Phase 7's gotcha names the two rules. |
| F15 | AC-1.4 and the Risks table disagreed on a stale dialog | AC-1.4 is strict: a Desktop dialog that stays open fails Phase 1 (DR-12, Risks). |
| F16 | Smaller undecided points | Taps and ticks are kept in `sent/<id>.json`, so a broker restart loses none (AC-2.1). Review cards time out with `Still awaiting review.` `fork` added to the `SessionStart` matcher. A stop-and-present gate follows Phase 1. |
| F17 | The native approvals route was rejected too early | DR-8 rewritten as "deferred". It names echoing `permission_suggestions` and the `settings.json` allowlist as untested starting points for a later spec. |
| F18 | Channels permission relay not mentioned | DR-1 records it as a rejected alternative with reasons (D-12). Rejected on the docs alone; not tested. |
| F19 | DR-6 and DR-12 listed one alternative | DR-6 gains the short grace window. DR-12 is unchanged: only one alternative was ever on the table. |
| F20 | AC-3.4 and AC-5.1 contradicted with Telegram down | Decision 5. FR-33, DR-16, AC-5.6. AC-3.4 now says "never prints `allow`", which stays true after Phase 5. FR-10 covers only a missing setup and hook errors. |
| F21 | Phase 4 listed no broker change | Phase 4 modifies `lib/cards_broker.py`; the manifest says phases 2, 3, 4, 5. |
| F22 | Phase 1's broker had no idle exit or retry | Phase 1's broker exits when idle and retries after a fixed 2 s; Phase 3 brings the full error rules. |
| F23 | "Seven API methods" | Six, in DR-10 and the Risks row. |
| F24 | `UserPromptSubmit` treated as "the user is back" | A prompt in a fleet child never changes the mode (FR-15, AC-5.4). In a Desktop session a scheduled task or subagent report still does: a Risks row, safe direction. |
| F25 | Unattended sessions approved ticked prefixes | Gone with approvals. The only self-approval left is the own-CLI check (FR-22, FR-23). |
| F26 | §1 and §5 disagreed on where Telegram is called | §1 now says the answer returns "through the hook that raised the request". |
| F27 | The hook trusts files the gated session can write | Broker-written answer files are signed with the bot token (FR-34, DR-15, AC-1.2), and the snippet denies edits to the state and config folders. Review events are not signed, because the session can run the handler that writes them. Both residuals are the first Risks row. |
| F28 | Probes did not use Desktop's setting sources | §5 now says which scenarios ran with which sources (V-17). The permission race beside the user's hook is listed under "Not verified" and is what AC-4.5 checks. |
| F29 | Multi-question and multi-select never probed | Probed: V-18. |
| F30 | Auto mode's two-minute fallback; runner timeouts | Two Risks rows (D-13; run-job's and blast-off's child timeout). |
| F31 | Thin evidence on V-11 and V-15; sandboxed network prompts | Both facts say how thin they are, and the transcript Risks row repeats it. Sandboxed network prompts are a non-goal (D-10). |

### Checks after the revision

- `python3 phone-decision-cards-probe/check_spec.py phone-decision-cards-spec.md`: 34 FRs, 47 acceptance criteria, no FR without a criterion, no criterion missing from the traceability table, every DR has a rejected alternative and a Risks row.
- Every `V-`, `D-`, `DR-` and fixed-text name the spec cites is defined in it.
