# Phone decision cards: confirmed intent

Status: intent confirmed by the user on 2026-12-01. Spec: [`phone-decision-cards-spec.md`](phone-decision-cards-spec.md), which resolves both unknowns below by test. Front-loaded approvals (step 3 under "Fewer permission prompts") are deferred to a later spec by the user's decision of 2026-12-01. No code yet.

Origin: the "decision cards" feature of [icons8/hub](https://github.com/icons8/hub), rebuilt on our own tooling so we don't take on Hub's risks (always-on `bypassPermissions`, self-updating from one upstream, its own Claude Code copy that skips our hooks and rules).

## Intent

- **Outcome:** every Claude session, in the desktop app and in background tmux (Session Stickler, big-next-job, blast-off), sends a Telegram card when it is blocked on the user. The user's answer goes straight back into that session.
- **Ask early:** at job start, Claude asks every question it can foresee, plus the approvals the job will need, all up front. Questions that come up later are asked as soon as they appear, not saved for the end.
- **Buzzes on:**
  - blocking questions: option buttons, or a typed reply passed back word for word
  - permission prompts still left after the steps below: approve or deny
- **Unattended mode:** after a long wait with no answer (default 30 minutes, adjustable), the session decides on its own and keeps going. Questions get its best judgment, and permissions are denied as the safe default. Every decision made this way is logged.
- **The job isn't done until the user reviews:** at the end, Claude walks the user through each unattended decision, and the user accepts it or has it redone. Only then does the job count as complete.
- **Constraint:** our own tooling only: hooks, a new Telegram bot, a permissions allowlist. No Hub code, and no bypassing permissions. Only the question text leaves the machine.
- **Out of scope:** group chats, voice, an "I'm away" summary, stuck-session watching, finished or failed pings.

## Fewer permission prompts (to do before or alongside the cards)

1. Auto mode: its checker approves routine actions, so most prompts never appear.
2. An allowlist in tracked `settings.json`: run the `fewer-permission-prompts` skill once to add the read-only commands that keep being approved.
3. Front-loaded approvals: at job start, Claude lists the risky actions the job will need (push, install, delete) and the user approves them in one go.
4. Deny rules and guard hooks (Windows-side guard, merge guard) stay on.

## Unknowns to test first (tracer bullet)

1. Can a hook (`PreToolUse` on `AskUserQuestion`, and `PermissionRequest`) wait for a Telegram answer and hand it back to Claude in a **desktop app** session? Desktop sessions are not in tmux, so `session-relay send` cannot reach them. The answer has to come back through the hook.
2. While that hook waits, does the desk dialog still appear, so "the first answer wins, phone or desk" is possible? If not, decide how a desk answer cancels the phone card.

Tracer bullet: one session, one question, one Telegram button tap that gets back to the session.
