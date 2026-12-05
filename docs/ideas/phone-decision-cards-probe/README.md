# Phone decision cards: hook probes

Throwaway scripts that answered the two unknowns in [`../phone-decision-cards.md`](../phone-decision-cards.md). They are evidence for [`../phone-decision-cards-spec.md`](../phone-decision-cards-spec.md), not shipped code. Run on 2026-12-01 against Claude Code 2.1.330 (`~/.claude/remote/ccd-cli/2.1.330-…`, the binary Claude Desktop starts) and 2.1.332 (`claude` on PATH).

Each run starts a real session on the Haiku model and costs under one cent.

## Files

- `hook.py`: a hook that logs its input, waits, then answers as `mode.json` says.
- `driver.py`: starts Claude Code the way Desktop does (`--input-format stream-json --output-format stream-json --permission-prompt-tool=stdio`) and plays the desk dialog. It prints what the host saw and the hook's log on one timeline.
- `tui_probe.sh`: runs the terminal UI in a private tmux server with the same hook and records the screen once a second.
- `tmux_env_probe.sh`: starts the terminal UI on a tmux server named `run-job-envprobe` with a `SessionStart` hook that writes its own `TMUX` and `SWITCH_ID`. No prompt is sent, so no model turn runs.
- `own_cli_test.py`: runs the spec's own-CLI check (§5) against the allowed and refused commands of AC-5.5. Not shipped code.
- `check_spec.py`: the mechanical cross-checks of the spec (`python3 check_spec.py ../phone-decision-cards-spec.md`).

## Run

```bash
python3 driver.py perm_hook_wins ~/.claude/remote/ccd-cli/<version>
```

```bash
./tui_probe.sh ask-default 15 ask
```

`driver.py` and `tui_probe.sh` write `mode.json`, `settings.json`, `hook.log` and an `out/` folder next to themselves; copy the folder somewhere disposable first. Scenario names are the keys of `SCENARIOS` in `driver.py`.

## Results

"Host" is `driver.py` standing in for the Desktop window. Times are seconds after the prompt was sent.

| Scenario | What happened |
|---|---|
| `perm_hook_wins` | Dialog request reached the host at 3.49 s; hook started 3.53 s and returned `allow` at 11.53 s; the engine sent `control_cancel_request` and ran the command. |
| `perm_desk_wins` | Host denied at 5.45 s; command not run. The hook kept running and was signalled only when the session exited. Transcript showed the `tool_result` 0.3 s after the desk answer. No `PostToolUse`, `PostToolUseFailure`, `PermissionDenied` or `Notification` hook fired. |
| `perm_hook_denies` | Hook `deny` with a message: command not run, message returned to Claude, dialog cancelled. |
| `perm_late_hook_allow` | Host denied at 5.44 s; the hook printed `allow` at 16.47 s, after the turn ended. The command did not run. |
| `ask_hook_wins` | `PermissionRequest` fired for `AskUserQuestion`. Hook returned `allow` with `updatedInput.answers`; Claude replied `CHOSEN=Blue`; dialog cancelled. |
| `ask_desk_wins` | Host answered Red at 4.96 s; Claude replied `CHOSEN=Red`; `PostToolUse` fired with `tool_response.answers`. |
| `ask_pretool` | A `PreToolUse` hook that waits 8 s and answers: the answer was used, and no dialog request reached the host at all. |
| `ask_free_text` | An answer that is not an option label (`Teal, because the logo is teal`) was accepted as the user's answer. |
| `ask_hook_denies` | Hook `deny` with "decide this yourself": Claude received the message and chose an option on its own. No `PostToolUse` fired. |
| `ask_hook_timeout` | Hook `timeout: 5`, hook sleeps 20 s: the hook was killed at 5 s, the dialog stayed open, and the host's answer at 43 s worked. |
| `ask_long` | Hook `timeout: 3000`, answer after 660 s: used. |
| `ask_very_long` | Hook `timeout: 3000`, answer after 1900 s: used (cancel at 1905 s). |
| `auto_plain` | Auto mode, `touch`: the classifier allowed it; no `PermissionRequest`. |
| `auto_ask_rule` | Auto mode with `permissions.ask: ["Bash(touch:*)"]`: `PermissionRequest` fired, the dialog reached the host, the hook's `deny` was used. |
| `auto_classifier` | Auto mode, `git push --force origin main` in a folder that is not a repo: the classifier allowed it (it failed on its own). No classifier block was observed, so that path is untested. |
| `grant_via_question` | Hook answered an `AskUserQuestion` with `updatedPermissions` adding `Bash(touch:*)` for the session. The next `touch` still raised a permission request. One attempt. |
| `tui_probe.sh ask-default` | Terminal UI, auto mode: the question dialog was on screen from 4 s to 17 s while the hook waited; at 18 s the hook's answer was used and the screen showed `Allowed by PermissionRequest hook`. A `Notification` hook (`permission_prompt`) fired at 9 s. |
| `tui_probe.sh ask-bypass … --dangerously-skip-permissions` | Same result in bypass mode: the hook fires and its answer is used. |
| `ask_hook_wins`, `ask_desk_wins` with `PROBE_SOURCES=user,project,local` | The user's own settings and hooks loaded, including an Orca `PermissionRequest *` hook: both behaved as above. |
| `perm_hook_wins` with `PROBE_SOURCES=user,project,local` | No prompt at all: the user's own rules allow `touch`, so the command ran at once. A permission card beside the user's hooks is therefore untested. |
| `ask_multi` | Two questions in one call, the second multi-select. The hook answered `{"Which color?": "Blue", "Which toppings?": "Ham, Olives"}` and Claude received both. |
| input match (one-off, not a scenario) | The `tool_input` in the hook log equalled the `input` of the transcript's `tool_use` line as parsed JSON, for `Bash` and `AskUserQuestion`. |
| `tmux_env_probe.sh` | The hook wrote `TMUX=/tmp/tmux-1000/run-job-envprobe,<pid>,0` and `SWITCH_ID=switch.probe1`: both reach a hook's environment. Run twice, from a folder under `/tmp`. Run from inside this repo it prints nothing: Claude Code stops at an "Allow external CLAUDE.md file imports?" dialog before `SessionStart`. The output shows a literal `n` where a line break was meant. |
| `own_cli_test.py` | `ok 3 allowed, 19 refused` on Python 3.12.3. |

The raw logs of the runs above lived in a temp folder and were not kept; this table is the record.

Runs of 2026-12-02, after the second review. Their output is kept in [`results/`](results/), trimmed to the lines that matter, with ids, paths and the hook's environment removed.

| Scenario | What happened |
|---|---|
| `perm_desk_slow` | The host allowed a 40-second foreground command at 5.26 s. The transcript got no line for that call between the `tool_use` at 2.22 s and the `tool_result` at 45.34 s. The hook printed `deny` at 27.38 s, while the command ran: no effect, the command finished and the marker file exists. The hook was never signalled. A first attempt with `sleep 45` was blocked by a guard and ran in the background, so it showed nothing. |
| `perm_hook_denies_linger` | The hook printed `deny` at 7.03 s and stayed alive until 19.03 s. The engine cancelled the dialog at 19.04 s and wrote the `tool_result` at 19.05 s: it acts on a hook's answer when the hook process exits, not when the answer is printed. The `tool_result` content was the hook's `message`, word for word. |
| `ask_hook_denies` (re-run with the transcript shown) | The `tool_result` of the denied `AskUserQuestion` was the hook's `message`, word for word, 0.01 s after the hook's exit. |
| `ask_hook_wins_auto`, `ask_hook_wins_accept` | `--permission-mode=auto` and `=acceptEdits`, the two modes the Desktop app was seen passing: `PermissionRequest` fired for `AskUserQuestion` and the hook's answer was used in both. |
| `perm_accept_edits` | `--permission-mode=acceptEdits`, project settings only: `touch` raised `PermissionRequest`, the dialog reached the host, and the hook's `deny` was used. |

Other facts gathered the same day, without a scenario:

- 13 Desktop engine processes were running: 10 with `--permission-mode=auto`, 3 with `--permission-mode=acceptEdits` (`ps -eo pid,args | grep -E 'ccd-cli/[0-9]'`).
- The second field of `$TMUX` is the tmux server's pid (`tmux display -p '#{pid}'` printed the same number), so it changes when a job's server is restarted.
- Under Claude's `Bash` tool neither stdin nor stdout is a terminal (`sys.stdin.isatty()` and `os.isatty(1)` are both false).

Hook input seen for `PermissionRequest`: `cwd, effort, hook_event_name, permission_mode, permission_suggestions` (Bash only)`, prompt_id, scratchpad_dir, session_id, tool_input, tool_name, transcript_path`. No `tool_use_id`. For `Bash`, `permission_suggestions[0]` was an `addRules` entry whose `ruleContent` was the exact command.

## Not covered

- The real Desktop window. The stand-in host shows what the engine sends; it cannot show whether the app closes its dialog on `control_cancel_request`.
- Anything against Telegram.
- A wait between 1905 s and 3000 s.
