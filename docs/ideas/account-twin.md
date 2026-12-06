# Account Twin

## Problem Statement
How might we make switching between the vistamarkets and gmail Claude accounts invisible, so nothing needed is missing on the other side, and both accounts work from one queue?

## Recommended Direction
Both accounts already share everything local: the desktop switcher and `/login` on WSL use the same `~/.claude`, so skills, hooks, local plugins, MCP servers and transcripts are identical. The gaps are on the claude.ai side only: account-installed skills and plugins, connectors, cloud routines, artifacts and cloud sessions. So the plan doesn't try to sync everything. It shrinks what lives on an account, catches gaps the moment you switch, and puts the work queue somewhere neither account owns.

**Phase 1, Swap Guard (`session-twin`).** A SessionStart hook reads `oauthAccount.emailAddress` from `~/.claude.json` and compares it with the last email it saw. When the account has changed, it tells Claude to run `/account-twin`. That skill lists the current account's claude.ai skills, plugins, connectors, routines and artifacts (all five can be listed from inside a session, confirmed 2026-12-05) and commits `inventory/<email>.json`. It then diffs against the other account's file. Plugins from your own z0rd0nlander marketplace get a one-click install card. Connectors are reported as "sign in here". Anything that exists on only one account is flagged as "move to neutral ground". The queue is GitHub issues with a `queue` label, which needs no new system.

**Phase 2, Overflow Worker.** Instead of switching your main session, `session-switcher` starts a child session logged in as gmail and hands it a brief from the queue, so both accounts run at once. This needs two simultaneous logins, which means two config dirs. That was the retired cc2 setup, so first find out why it was retired.

Both phases live in `session-stickler` as a fourth tool, `session-twin`, next to `session-switcher`, `session-relay` and `session-airspace`.

## Key Assumptions to Validate
- [ ] A session logged in as gmail can list its own claude.ai items with the same tools (ListSkills, ListPlugins, session_connectors_status, RemoteTrigger list, Artifact list). Test: switch to gmail and run the inventory once by hand.
- [ ] Plugins from the z0rd0nlander marketplace install on the personal gmail account. Test: one install card on gmail.
- [ ] The desktop switcher updates `~/.claude.json` `oauthAccount.emailAddress` the same way `/login` does. Test: switch in the desktop app, read the field.
- [ ] The 13 UUID-named org plugins are vistamarkets-only. Test: the gmail inventory. If they are, the diff marks them "expected, org-only".
- [ ] (Phase 2) Two concurrent logins on one machine are stable. Test: find out why cc2 was retired before writing code.
- [ ] Anthropic's consumer terms allow a second personal account used as overflow. Test: read the terms before investing in Phase 2.

## MVP Scope
In:
- The SessionStart hook (about 20 lines of shell) plus the last-seen-email file.
- `/account-twin` skill: list → write JSON → diff → print gaps → install cards for z0rd0nlander plugins.
- An `inventory/` folder with one JSON file per account.
- The `queue` label in one repo.

Out: everything in Phase 2, and auto-fixing anything except your own plugins.

Done when: you switch to gmail mid-week, the first session shows "N gaps", one click per plugin closes them, and the next switch shows 0 except the expected org-only items.

## Not Doing (and Why)
- **Two-way auto-mirror of everything.** Connectors need a login, artifacts can't move between accounts, and there is no API that installs plugins without a click. A mirror would be mostly error handling.
- **Syncing artifacts (5 today).** They can't move between accounts. If an artifact must exist on both, regenerate it from source files kept in git.
- **Cloud session history.** It belongs to one account. Phase 2 replaces "see the other account's sessions" with "hand work to it".
- **A new queue system.** GitHub issues (or MemPalace tasks) already belong to neither account.
- **A scheduled cron job.** A job runs as one account and sees only that account. Switching accounts is the real trigger, so the hook fires on that.
- **Syncing the local layer.** It is already shared through `~/.claude`.

## Open Questions
- Why was the cc2 profile (`CLAUDE_CONFIG_DIR=/home/alex/.claude-cc2`) retired? This decides whether Phase 2 is possible.
- Should inventories live in the session-stickler repo, or in ClaudeConfig, which already holds the account-wide config?
- Queue repo: `z0rd0n88/Ideas` or a dedicated one?
