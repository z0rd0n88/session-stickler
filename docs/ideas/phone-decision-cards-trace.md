# Trace of the phone decision cards spec

Run on 2026-12-02 against [`phone-decision-cards-spec.md`](phone-decision-cards-spec.md) at commit `4a181c5`. The method is the one the spec now asks of every session (DR-18): walk the job from start to finish in pseudocode, and note every point where the builder would have to guess. This is a paper trace by the spec's own author, not a third review and not code.

It found 16 guess points: 3 are the user's to decide (Q1 to Q3) and 13 were small enough to settle in the spec (S1 to S13). The answers and what changed are at the end.

## The pseudocode

The whole feature, reduced to what each part does in order. `?Qn` and `?Sn` mark the guess points.

```
hook(event):                                   # one short process per hook event
    cfg = load_config()                        # None -> exit silently
    settle(session, mode_key)                  # confirm or void pending decisions
    if event is PermissionRequest:
        if tool is ExitPlanMode: exit silently
        if tool is Bash and own_cli_call(cmd): print allow; exit
        kind = review | question | permission
        if unattended(mode_key) and kind != review:
            let a fresh broker read waiting taps (up to 5 s)
            if still unattended:
                ids = candidate tool_use ids in transcript        ?S2
                log decision(pending, ids)                         ?S5
                write notice request; print deny; exit
        write request(cards)                                       ?Q1 ?Q3
        loop every 0.5 s:
            signed answer file      -> closed=phone; print answer; exit
            transcript shows result -> closed=desk; attended; exit
            deadline                -> log decision(pending); closed=timeout; print deny; exit   ?S9
            engine process gone     -> closed=session-ended; exit
    if event is PostToolUse(AskUserQuestion): attended; mark reviews
    if event is UserPromptSubmit: if not fleet child: attended; print reminder if unreviewed
    if event is SessionStart: print B-START or B-LATER              ?Q2
                              print reminders
    if event is Stop: if unreviewed and not fleet child and not already asked: block

broker():                                      # at most one, started by any hook
    outbox: send cards of new requests; close cards of closed requests; fold notices   ?S6 ?S7
    inbox:  getUpdates; check sender and chat; record taps and replies;                ?S3 ?S8
            when every card of a request has a value: write the signed answer file
    exit when nothing is pending and no notice is open

cli:
    decided <id> <choice> <why>   # Claude records its own choice                      ?S1
    decisions, status             # read, and settle first
    attend, dismiss               # the user only, from a terminal
    setup                         # token, one-time code, config, snippet              ?S4 ?S10
```

## The walks

Each walk follows one story through that pseudocode.

| Walk | Story | Guess points it hit |
|---|---|---|
| A | Tracer bullet: a Desktop session asks one question, the phone taps Blue | Q1, Q3, S3, S4, S6 |
| B | The same question answered at the desk first | Q1 |
| C | A tmux child's `Bash` prompt, approved or denied from the phone | Q1, S8 |
| D | Nobody answers a question: deny, Claude decides, runs `decided`, review at Stop | S1, S5, S9, S11 |
| E | Nobody answers a permission prompt | none new |
| F | A second question after the job went unattended | S2, S7 |
| G | A run-job chain: child 1 times out, child 2 starts | S12 |
| H | The user comes back: taps `Wait for me again`, or types at the desk | S13 |
| I | The desk approves a slow command while its card is open | Q1 |
| J | A long Desktop session is compacted or resumed in the middle of a job | Q2 |
| K | Two Desktop sessions in one folder both ask a question | Q3 |
| L | First install: `setup`, then the first broker start | S4, S10 |

## Questions for the user

- **Q1. A card goes out the moment a prompt appears, even when you are at the desk.** Once the hooks are in your real settings (Phase 9), every question and every permission prompt in every session buzzes your phone, including the ones you answer at the desk two seconds later. The card is then edited to `Answered at the desk`, but the notification has already happened. The trace questions at job start make it worse: you have just typed the request, so you are at the desk. The spec never asks whether that is wanted. A delay before sending would fix most of it; it cannot fix a slow command you approved at the desk, which the hook cannot see (V-20).
- **Q2. After a compaction or a resume, `B-START` is printed again in full.** It tells the session to trace the job and ask its questions before starting. In the middle of a job that invites it to trace again and ask the same things twice. The `SessionStart` input says how the session started (`source`: `startup`, `resume`, `clear`, `compact`, `fork`), so the hook could print a shorter form there.
- **Q3. Two Desktop sessions in the same folder send cards with the same first line**, `Question · <folder>`. Only tmux children carry a second tag. On the phone you cannot tell which session is asking. The hook does not get the session's title, only its id.

## Settled in the spec

Small guess points with one sensible answer. Each is now written into the spec.

| # | Guess point | Settled as |
|---|---|---|
| S1 | `session-cards decided` did not settle pending decisions. In auto mode nothing else may run between the deny and that command, so the decision would still be `pending` and the job would not yet count as unattended. | Every `session-cards` command that reads or writes decisions settles first, `decided` included. |
| S2 | The at-once path logs a decision without ever having looked at the transcript, so it has no candidate call ids to settle against. | It reads the transcript for candidates, for up to 2 s, before it logs. |
| S3 | Old updates in the bot's queue (the `/start` message, the setup code) would be answered by the first broker with `Reply to a card to answer it.` | `setup` stores the offset past the last update it read. |
| S4 | Running `setup` a second time: replace the config or refuse? | It replaces `chat_id` and keeps the other keys. |
| S5 | A request with several questions: one decision or one per question? | One decision per request. Its prompt holds every question's text; `decided` records one free-text choice that covers them. |
| S6 | A broker that dies between sending a card and recording it sends the card twice after a restart. | Accepted and stated. The old card stays without live effect: its request id is the same, so a tap on either answers the request once. |
| S7 | A notice card is edited, not re-sent, so later decisions make no sound on the phone. | Intended (it was the fix for one card per decision), and now stated. |
| S8 | A text reply to a notice card. | Treated like stray text: `Reply to a card to answer it.` |
| S9 | A request still waiting when its job turns unattended keeps waiting to its own deadline. | Intended and now stated: its window started before the job went unattended. |
| S10 | The token file's exact format. | One line `TELEGRAM_BOT_TOKEN=<token>`; surrounding quotes and spaces are stripped; other lines are ignored. |
| S11 | Review questions for many decisions: all at once or one at a time? | One question per call, like every other question; the first unanswered one ends the turn (M-REVIEW). |
| S12 | Child 1 of a job is killed between its deny and its next hook event, leaving a `pending` decision. Does child 2 see the job as unattended? | Yes: settling covers every pending decision of the mode key, not only this session's. Already in the spec; the trace confirmed it. |
| S13 | A notice card still open when the user comes back by typing at the desk. | The broker closes it with `Waiting for you again.` when the mode key is attended again. Already in the spec; confirmed. |

## Answers

The user answered on 2026-12-02. Each choice was the recommended option.

| Question | Answer | Where it is in the spec |
|---|---|---|
| Q1, when a card is sent | "After a short delay": 30 seconds by default, adjustable, 0 sends at once. No on/off command. | FR-38, `card_delay_seconds`, handler step 6, DR-22, AC-3.7, AC-9.1 |
| Q2, what is printed after a compaction or a resume | "A short form": do not trace or ask again for the job in progress; trace the next new job. | `B-RESUMED`, FR-21, DR-18, AC-7.1 |
| Q3, the label of a Desktop or one-off session | "Folder plus a short tag": the first four characters of the session id. | FR-26, "Card formats", DR-9, AC-8.1 |

After these changes `check_spec.py` reports 38 FRs, 55 acceptance criteria and 22 decision records, with no gap.
