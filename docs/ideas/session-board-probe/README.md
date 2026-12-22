# Two-account messaging test

A throwaway test, not a shipped tool. It is step 1 of the multi-account session board plan and answers three questions:

1. Can a Claude Code session on one account list and message a session on another account, on the same computer?
2. Can both accounts be signed in at once?
3. Can both accounts read one private GitHub repo from the cloud?

`probe.sh` answers the first two. The third is a check by hand.

**Status: not run yet.** The script was tried only against a stand-in for `claude`, because the cloud session that wrote it is not signed in to Claude Code.

## Run it

In a WSL terminal (not inside a Claude session), from this folder:

```bash
./probe.sh check
./probe.sh signin
./probe.sh run
```

- `check` only looks. It shows which accounts are signed in and names any hook that looks like an account guard.
- `signin` opens the browser. Sign in to the second account there. It gets its own folder, `~/.claude-board-probe`, so your normal login does not change.
- `run` starts six short Haiku sessions in total, each capped at $0.50.

When you are finished, `./probe.sh clean` signs the second account out and deletes that folder.

Your account guard stays on: `run` passes the hooks from your normal settings to the second account's sessions too. If the guard blocks them, that is a result worth writing down, not something to switch off.

## Read the result

`run` first sends a message between two sessions on the same account. If that fails, the test itself is not working on this computer, and it stops there. Then it tries both directions between the accounts:

| Result | What it means for the board |
|---|---|
| Both directions say `message arrived: yes` | No messaging needs to be built for sessions on one computer |
| `listed: no` but the message arrived | The board has to list each account separately, as planned |
| Both directions say `message arrived: no` | The accounts can't talk directly. The board can still show both |
| Only one direction works | Read the `send-*.log` file for the other one |

`message arrived` is checked with a random code word that only the sending session is told.

Results are saved in `~/session-board-probe/`. They hold session names and folder paths, and this repo is public, so do not commit them.

## Check the GitHub repo by hand

On [claude.ai/code](https://claude.ai/code), signed in to the second account, start a session on the private repo `z0rd0n88/agent-armada` and ask it to read the README. If the repo is not offered, that account's GitHub connection can't reach it, and step 3 of the plan needs that fixed first.
