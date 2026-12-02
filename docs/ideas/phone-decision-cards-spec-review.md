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

**State on 2026-12-01: paused before the revision.** The spec file still holds the pre-review text. Nothing below is applied yet except where marked "done". Not pushed; PR description not updated.

### The user's decisions on the review (2026-12-01)

1. Front-loaded approvals: **drop from this spec** (F1, F5, F17, F25). Keep the ask-early instruction. A later spec tests what reduces prompts under auto mode first.
2. Background children and "not complete until reviewed" (F2): **marker line now.** Once a session has unreviewed decisions, every reply it ends on finishes with `JOB NOT COMPLETE: unattended decisions await review.` Teaching blast-off and run-job to act on the line is a follow-up in their repos.
3. Unattended state (F4): **shared by the whole job**, keyed by the job's tmux server name (`run-job-*`, `blast-off-*`, read from `$TMUX`). Desktop and one-off sessions stay per session.
4. Approve on a card that cannot show everything (F6): **keep Approve** as first specified.
5. Telegram unreachable, card never delivered (F20): **go unattended** at the deadline like any unanswered card.

### Follow-up probes run after the review (scripts in `phone-decision-cards-probe/`)

- `ask_hook_wins` and `ask_desk_wins` re-run with `--setting-sources=user,project,local` (the user's real hooks loaded, including the Orca `PermissionRequest *` hook): both behaved as before. `perm_hook_wins` with user settings raised no prompt at all, because the user's own rules allow `touch` (F28).
- `ask_multi`: two questions in one call, the second multi-select; the hook answered `{"Which color?": "Blue", "Which toppings?": "Ham, Olives"}` and Claude received both (F29).
- The hook's `tool_input` equals the transcript's `tool_use` input as parsed JSON, for `Bash` and `AskUserQuestion` (F12).
- Channels docs read (F18): research preview; needs `claude --channels plugin:telegram@claude-plugins-official` at launch, which Desktop's fixed command line does not pass; docs list `Bash`, `Write`, `Edit` approvals, not questions; no unattended mode.
- `UserPromptSubmit` also fires for scheduled tasks, background subagent reports and cross-session messages (F24, confirmed in the hooks docs).

### Planned change per finding

| Finding | Plan |
|---|---|
| F1 | Matcher rejects `#` and sets `commenters = ""`. With approvals dropped it only guards the built-in `<cli> decided` / `<cli> decisions` prefixes; add the `#;` case to AC-5.5. Fold the matcher into `lib/session_cards.py` (`own_cli_call(command) -> bool`); drop `lib/cards_approvals.py`. |
| F2 | Decision 2. New FR-32: M-QUESTION and M-PERMISSION tell Claude to end every reply with the marker line until reviewed. Live AC-6.5 checks `session-relay last` shows the line. DR-14. Runner changes are a non-goal with follow-up issues. |
| F3 | R-START informs only: mention the unreviewed decisions to the user; do not ask the review questions unless the user asks. |
| F4 | Decision 3. `mode_key(session_id, env)` in `lib/cards_decisions.py`; mode files under `sessions/<mode_key>/`; request record gains `mode_key`. DR-13. Fold the job-scope check into AC-5.3. |
| F5, F17, F25 | Decision 1. Remove kind `approvals`, M-APPROVALS, `approvals.json`, `auto-approved.jsonl`, `record_approvals`, B-START line 2. Repurpose FR-22 (built-in own-CLI allow) and FR-23 (nothing else auto-allowed). Rewrite DR-8 as "deferred"; note the untested native route (echo `permission_suggestions` on the Bash request). Phase 7 becomes ask-early only. |
| F6 | Decision 4. Keep Approve. Add the line `(first 300 of <n> characters shown)` when cut. Record in DR-9 and a Risks row. |
| F7 | Notice requests keep the broker alive until tapped or 24 h old. At-once path: if `broker.lock` was free at hook start, start the broker, wait up to 5 s for `polled.json` newer than hook start, then re-check the mode. AC-5.4 runs with the broker exited. |
| F8 | Live desk-wins AC in Phase 3 on both hosts. Live checks run with default setting sources (user settings loaded). Phase 8 gets a `[cross-repo]` live AC for a `session-switcher` child once the snippet is registered. Move the "broker not in the session's process tree" check into AC-3.3. |
| F9 | Live AC in Phase 7: the first tool call of a job with an obvious open choice is `AskUserQuestion`. |
| F10 | Remove FR-25 from AC-1.1. AC-1.4 adds "card arrives within 10 s". |
| F11 | 429 → wait `retry_after`; other 4xx → log, do not retry that call; 5xx and network → backoff. Outcome answer cut to 200 characters. |
| F12 | Scan the transcript once, then tail from a byte offset. Equality is parsed-JSON `==` (probed). Candidates are every matching `tool_use` without a result; the desk has answered when any gets one. |
| F13 | Own marker `sessions/<session_id>/review-asked.json`. Block when unreviewed decisions exist and the marker is missing or older than the newest decision event or `attended.json`. Drop the `stop_hook_active` dependence. Rewrite AC-6.1. |
| F14 | B-START wording reconciled with `~/.claude/AGENTS.md` prime directive 1 and the "one at a time" rule: ask up front the questions where a wrong guess is costly, one question per entry. |
| F15 | AC-1.4 is strict: the Desktop dialog must close. If it does not, Phase 1 fails and goes back to the user. Fix the Risks row. |
| F16 | State that partial ticks are lost on a broker restart. Timeout line for review cards: `No answer after <N> min. Still awaiting review.` Add `fork` to the SessionStart matcher. Add a stop-and-present gate after Phase 1. |
| F18 | DR-1 gains the channels permission relay as a rejected alternative, with the reasons above. |
| F19 | DR-6 gains "a short grace window" as a rejected alternative. |
| F20 | Decision 5. New FR-33. FR-10 covers only no config, no token and hook exceptions. Rewrite AC-3.4 (never prints `allow`); AC-5.1 adds the never-delivered case. DR-16. |
| F21 | Phase 4 also modifies `lib/cards_broker.py`; fix the manifest. |
| F22 | Phase 1's broker includes idle exit and a fixed 2 s retry. |
| F23 | "Six API methods". |
| F24 | `UserPromptSubmit` marks attended only when the session is not a fleet child (`SWITCH_ID`, `JOB_DIR`, or a `run-job-*` / `blast-off-*` tmux server). Risks row for subagent reports in desktop sessions (safe direction: it waits longer). |
| F26 | Fix §1 wording ("through the hook that raised it"). |
| F27 | Signed files. `answers/<id>.json` and `reviewed` decision events carry an HMAC-SHA256 keyed with the bot token; the hook verifies and ignores unsigned ones. `sign(token, payload) -> str` in `lib/cards_store.py`. GC-4 amended: the hook reads the token only to verify. New FR-34, DR-15, a Risks row; AC-1.2 and AC-6.3 gain forged-file cases. |
| F28 | done (probes re-run). Fix §5's wording: the probes used `--setting-sources=project` except the two re-runs. Add V-17. |
| F29 | done (probe). Add V-18. |
| F30 | Risks rows: auto mode's two-minute fallback prompt; run-job's child timeout against a 30-minute wait. |
| F31 | Note the thin evidence for V-11 and V-15 in the transcript Risks row. Sandboxed network prompts become a non-goal. |

### Then

Re-run the mechanical checks (`check_spec.py` logic: every FR has an AC, every AC cites a requirement, every AC is in the traceability table, phase sizes), sync the updated probe scripts and results into `phone-decision-cards-probe/`, commit, push, and update PR 19's description.
