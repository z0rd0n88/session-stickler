# Session Guardian

Idea, 2026-12-11. A fleet of small agents that keeps every Claude Code session healthy from start to end. A new layer for session-stickler: the guardian decides when this repository's tools run.

## Where it sits in session-stickler

session-stickler already ships tools that *act* on sessions when asked. The guardian is the *policy* layer: it watches hook events and decides when to call them.

| Guardian duty | Stickler piece today | Status |
|---|---|---|
| Handoffs, spin-off to a new session | `session-switcher` (brief in, first reply back) | built |
| Steer and read the fleet | `session-relay` (`list`, `send --wait`, `last`, `kill`) | built |
| Sessions killed by memory pressure (new duty, see below) | `session-airspace` (`guard` holds the largest child near the RAM cap) | built |
| Two sessions on the same files | `session-worktree` (worktree per session, auto-reap) | Safe Pick in [`session-management-nebula.md`](session-management-nebula.md), not built |
| Cross-session messages (lease notices) | `session-mailbox` | Safe Pick, not built |
| No errors / no fake "done" | `session-escrow` (test proof in `done.json`) | Safe Pick, not built |
| Seeing every session at once | [`session-board.md`](session-board.md) | idea |

Consequence: the lease desk may be unnecessary if `session-worktree` is built first; one worktree per session makes most collisions impossible.

## Duties (from the original voice note)

| # | Duty | Lifecycle point | Kind |
|---|---|---|---|
| 1 | Correct working directory / repo / branch | start, every tool call | deterministic |
| 2 | Session has a name | start | deterministic (LLM suggests the name) |
| 3 | Work survives if the session dies | checkpoints, pre-compact, end | deterministic |
| 4 | No errors going unnoticed | after each tool call | deterministic |
| 5 | Two sessions never edit the same files | before each write | deterministic |
| 6 | Summarize and help me recall | on demand, end | LLM |
| 7 | Retrospective with the Hindsight 2020 skill | end | LLM |
| 8 | One topic per session; spin off new sessions | each prompt | LLM |
| 9 | Handoffs between sessions | end, spin-off | deterministic + LLM |

Most duties are cheap checks. Only 6, 7, 8 and the handoff text need a model. Same split as Harness Helper: deterministic checks run always and free; LLM judges run on clear triggers, never silently.

## Shape

```mermaid
flowchart LR
  S[SessionStart] --> D1[Locator: cwd, repo, branch]
  S --> D2[Namer]
  S --> D5[Lease desk: claim files]
  P[UserPromptSubmit] --> D8[Topic keeper]
  W[PreToolUse write] --> D5
  W --> D1
  T[PostToolUse] --> D4[Error watcher]
  C[PreCompact / timer] --> D3[Checkpointer]
  E[Stop / SessionEnd] --> D3
  E --> D9[Handoff writer]
  E --> D7[Retro / hindsight]
  D8 -- topic drift --> N[Spin-off: new session + handoff]
  D6[Recall] -. on demand .- D3
```

Agents map to existing Claude Code hook events. A thin coordinator owns shared state (session registry, file leases, checkpoints) so the agents stay stateless.

## Concrete examples

- **Locator:** session starts in `~/Ideas` but the prompt says "fix the trap-pr scoreboard". Guardian warns: "This looks like `hackathon/trap-pr`; switch?" before the first edit.
- **Lease desk:** session A holds a lease on `harness-helper.md`. Session B tries to write it. The write is blocked with "Held by session *mod-mgmt spec* since 14:02; message it or wait."
- **Topic keeper:** a session about the memory budget drifts into Telegram bot design. Guardian offers: "New topic. Open a session for it and hand off?" One click writes the handoff and starts the session.
- **Checkpointer:** the container is reclaimed mid-task. The next session finds the last checkpoint: goal, decisions, failed attempts, uncommitted diff.

## Reuse, don't rebuild

| Duty | Already exists |
|---|---|
| Handoff, checkpoint | `zizi-skills:handoff`, `zord-workflow:baton-pass`, `claude-damn:checkpoint-save` / `checkpoint-resume`, `claude-damn:pause` |
| Recall, summary | `lil-pstack:recall`, `zord-workflow:outline-transcript`, `zizi-skills:status-update` |
| Session close-out | `zizi-skills:done` |
| Store for snapshots, handoffs, failed attempts | [`shared-context-mcp-wsl-spec.md`](https://github.com/z0rd0n88/Ideas/blob/main/claude-level-up/shared-context-mcp-wsl-spec.md) in the Ideas repo, "Automatic session handoffs" section |
| Multi-session control | `zord-workflow:remote-session-orchestration` |

The guardian is the scheduler and policy layer that calls these at the right moment. It adds two new pieces: the **lease desk** (file locks across sessions) and the **topic keeper**.

## Open questions

- Hindsight 2020 lives in the user's local skills. It is not in the cloud session's synced plugins or claude.ai skills. Link its path here once known.
- Build `session-worktree` before the lease desk? If every session gets its own worktree, leases only matter for files outside the repo.
- Block or warn? Blocking writes is safe but annoying; warn-only is easy to ignore.
- Local only, or cloud sessions too? Cloud containers die without a `SessionEnd`, so checkpoints must be time-based there.

## What else goes wrong (brainstorm seeds, unvetted)

- Session killed by the OOM killer on a capped WSL VM (`session-airspace` covers this)
- Wrong git branch, or work committed to `main`
- Uncommitted or unpushed work when the session ends
- Context nearly full; compaction loses decisions
- Same failed approach retried (ties to the failed-attempt ledger)
- Agent loops: same tool call or error repeating
- Runaway cost or token burn
- Stale handoff read as current fact
- Background tasks or subagents left running
- Secrets about to be committed
- Permission-prompt fatigue leading to blind approvals
- Scope creep inside one topic (task grows, no new session)

## Not Doing (and Why)

- One monolithic agent: each duty must fail alone without killing the session
- Silent LLM calls: they spend tokens unseen
- Blocking on hook failure: a broken guardian must never stop work
- Rewriting existing handoff/recall skills: wrap them
