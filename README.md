# session-stickler

**Hand work from one Claude Code session to a fresh one, get its reply back, and keep a fleet of background sessions steerable and inside your RAM budget. Built from `claude`, `tmux`, and a shell.**

> The repository is **session-stickler**. Its handoff command keeps the name `session-switcher`, alongside `session-relay` and `session-airspace`.

**How this differs from Agent Armada (a separate, private repo):** session-stickler is the plumbing: it runs Claude Code sessions and passes messages between them. Agent Armada is the agents, such as a watcher that reads job logs and files issues. The agents are meant to use this plumbing, but today they run without it. [`session-board`](bin/session-board) lists the sessions on one computer; cloud sessions are not on it yet.

![Bash](https://img.shields.io/badge/bash-strict%20mode-4EAA25?logo=gnubash&logoColor=white)
![Platform](https://img.shields.io/badge/platform-Linux%20%7C%20WSL2-informational?logo=linux&logoColor=white)
![tmux](https://img.shields.io/badge/runtime-tmux-1BB91F?logo=tmux&logoColor=white)
![Claude Code](https://img.shields.io/badge/Claude%20Code-hooks%20%2B%20skills-D97757)
![Dependencies](https://img.shields.io/badge/daemons-none-lightgrey)

---

## Why this exists

Once you run several Claude Code sessions in parallel, the friction moves from the model to the plumbing around it:

- **Handing off is manual.** You open a terminal, `cd`, start `claude`, and paste a prompt. Then you check back to see whether it answered.
- **Background sessions are opaque.** From Claude Desktop (WSL backend) stdin is not a TTY, so `tmux attach` is not an option.
- **Parallel agents run out of memory.** Several Node-based CLI agents on a capped WSL2 VM can trigger the kernel OOM killer and lose hours of context.

This repo answers each problem with a small, readable Bash tool. There is no daemon, no MCP server, and no UI. Each tool is also packaged as a **Claude Code skill**, so the agent can run it on its own.

```console
$ session-switcher examples/brief.md
launched  window=sw-Xa91Qd (handoff:1.0)  workdir=/home/me/project  dir=/run/user/1000/switch.Xa91Qd
watch:    session-relay read sw-Xa91Qd   (in a terminal: tmux attach -t handoff)
accepted trust dialog for /home/me/project
child session: <child-session-uuid>
transcript:    /home/me/.claude/projects/<slug>/<child-session-uuid>.jsonl
--- child's last message ---
PONG
--- follow up: session-relay send sw-Xa91Qd --wait "<prompt>"   close: session-relay kill sw-Xa91Qd

$ session-relay send sw-Xa91Qd --wait "Now run the tests and summarise failures"
sent to handoff:1 (sw-Xa91Qd): Now run the tests and summarise failures
--- reply from handoff:1 ---
<the child's reply>
```

*The shape of the output follows the script's `echo` and `print` lines. IDs and paths are placeholders. The trust-dialog line appears only when the child opens a folder it has never seen.*

## The toolkit

| Tool | Purpose | Interface |
|---|---|---|
| [`bin/session-switcher`](bin/session-switcher) | Start a new Claude Code session with a brief. Three kinds, picked by mode: **tmux** (terminal; starts the child in tmux and prints its first reply), **desktop** (a Claude Desktop chat; opens a new Desktop session with the prompt pre-filled, no reply back), **inapp** (the app's Code tab; stages the request and exits 3 so the agent calls `mcp__ccd_session__start_session`) | `session-switcher <brief.md> [workdir]`<br>env: `SWITCH_MODE` (`tmux`/`desktop`/`inapp`; unset = detect: `CLAUDE_CODE_HOST_SESSION_ID` → inapp, `CLAUDE_CODE_ENTRYPOINT=claude-desktop` → desktop, else tmux), `CLAUDE_FLAGS`, `SWITCH_TIMEOUT` (180s), `SWITCH_SESSION` (`handoff`), `SWITCH_RAM_WARN` (85), `SWITCH_ALLOW_TEMP`, `SWITCH_BG_SETTLE` (10s)<br>exit: 0 launched or opened, 1 error (also when tmux or claude is missing; the message names the other modes), 2 tmux timeout, 3 in-app handoff |
| [`bin/session-relay`](bin/session-relay) | See and steer child sessions without a TTY or `tmux attach` | `list` · `send <target> [--wait[=SECS]] [--force] "<prompt>"` · `last <target>` · `read <target> [lines=25]` · `kill <target>` |
| [`bin/session-board`](bin/session-board) | Show every Claude Code session on this computer, whichever account it runs on, the ones waiting on you first. Show-only | `session-board [--all] [--json]`<br>env: `BOARD_ACCOUNTS` (`~/.config/session-board/accounts`) |
| [`bin/session-airspace`](bin/session-airspace) | Hold the largest children under memory pressure and release them when memory frees up | `status` · `hold [--force] <target>` · `release <target>` · `guard [--threshold 85] [--interval 5] [--once]` |

A `<target>` is the TARGET column of `session-relay list`: `session:index` on the default tmux server, or `socket/session:index` on another one (a blast-off child is `blast-off-<job>/job-<job>:3`). The window name `session-switcher` prints (`sw-Xa91Qd`) and a bare window index in `$SWITCH_SESSION` (default server only) also work. `session-relay` and `session-airspace` find children in **every** session on **every** tmux server you own (each socket in `${TMUX_TMPDIR:-/tmp}/tmux-$UID/`) by their return channel (`claude --settings <dir>/settings.json`), so children of big-next-job's `run-job` (its private `tmux -L run-job-<name>` servers, or `job-*` sessions in older versions) and of [blast-off](https://github.com/z0rd0n88/blast-off) (its private `tmux -L blast-off-<job>` servers) show up next to handoffs. The RUNNER column says which tool started each one. Nothing else on the machine can be targeted: a typo or a stray PID is refused.

## How it works

### The handoff protocol

In tmux mode, `session-switcher` copies the mechanism of Orca's `worktree create --agent claude --prompt`. The brief travels as **one shell argument**. The child's identity travels in **environment variables**. The reply comes back through Claude's **`Stop` hook**.

```mermaid
sequenceDiagram
    autonumber
    participant P as Parent Claude session
    participant S as session-switcher
    participant T as tmux session handoff
    participant C as Child claude
    participant F as Rendezvous dir (0700)

    P->>S: session-switcher brief.md [workdir]
    S->>S: validate tools, brief non-empty, first byte not '-'
    S->>F: write settings.json with Stop hook "cat > done.json"
    S->>T: create session if absent, with CLAUDE* vars unset
    S->>T: new-window -e SWITCH_ID / SWITCH_DIR / SWITCH_PARENT
    T->>C: sh -c "env -u ... claude $CLAUDE_FLAGS --settings settings.json 'brief'; :"
    loop every 1s until done.json or SWITCH_TIMEOUT
        S->>T: capture-pane, look for trust dialog
        opt workdir is the parent's own $PWD
            S->>C: send-keys Down Enter
        end
    end
    C->>F: Stop event JSON piped to done.json
    S->>P: session_id, transcript_path, last_assistant_message
```

Step by step:

1. **Private rendezvous directory.** `mktemp -d` under `$XDG_RUNTIME_DIR` (falling back to `/tmp`) creates a mode `0700` directory. Its basename becomes `SWITCH_ID`.
2. **Return channel.** A generated `settings.json` registers a `Stop` hook that pipes the event JSON into `done.json`. The child is started with `--settings`, so the user's own config is left untouched.
3. **Brief as a single argv.** The file is POSIX single-quoted (`'` becomes `'\''`). Quotes, `$VARS`, backticks, `;` and newlines therefore reach `claude` literally, as one argument.
4. **Clean child environment.** When the script creates the tmux session, it unsets every `CLAUDE*` variable first. Each launch also unsets `CLAUDECODE`, `CLAUDE_CODE_SESSION_ID`, `CLAUDE_CODE_HOST_SESSION_ID` and `CLAUDE_CODE_ENTRYPOINT`, in case something else started the tmux server. So the child does not think it is nested. It receives `SWITCH_ID`, `SWITCH_DIR` and `SWITCH_PARENT` (the parent's `CLAUDE_CODE_SESSION_ID`, or `$PPID` as a fallback).
5. **A shell stays between tmux and `claude`.** The window runs `env -u ... claude ...; :`. The trailing `:` stops the shell from `exec`-ing `claude`, so `claude` is the shell's child, not the pane's own process. That matters for holds: tmux sends `SIGCONT` to any pane process that stops (`server_child_stopped` in tmux's `server.c`), which silently undid every `SIGSTOP` before this change. The window is named `sw-<id>`, so it keeps one stable name while other windows open and close.
6. **Bounded wait.** The script polls once per second for up to `SWITCH_TIMEOUT` seconds (default 180: a child that reads a long brief and starts subagents can take over two minutes to reply), then parses `done.json` with `python3`. Run from Claude Code's Bash tool, give that call a longer timeout than `SWITCH_TIMEOUT` (for example `240000` ms); the tool's own default is 120 s and would cut the wait short. On timeout it exits `2`, and the child keeps running. The child stays alive in its tmux window afterwards; continue the conversation with `session-relay send sw-<id> --wait "..."`. Before launching, it warns when RAM use is already at `SWITCH_RAM_WARN` percent or more. If the first turn leaves work running in the background (a shell, a monitor or a subagent), it keeps waiting, within `SWITCH_TIMEOUT`, for the turn Claude starts when that work finishes, and prints that reply (still working at the timeout: exit `2`, with the reply so far). It also refuses a brief that points into a Claude session's scratchpad or task-output dirs (`<tmp>/claude-<uid>/<project>/<session-uuid>/...`), naming each path: those dirs belong to the launching session and can be gone by the time the child reads them. Copy the files somewhere durable and point the brief there, or set `SWITCH_ALLOW_TEMP=1` to launch anyway.

**Exit codes in tmux mode:** `0` means the reply was printed. `1` means a precondition failed (missing `claude`/`tmux`, or a bad brief). `2` means the wait timed out; the child is still running.

### Operating the fleet

```mermaid
flowchart LR
    SW["session-switcher<br/>(spawn + first reply)"] -->|new-window| H[("tmux session<br/>'handoff'")]
    H --> W1["window 1: claude"]
    H --> W2["window 2: claude"]
    H --> W3["window N: claude"]
    BO["blast-off runner"] -->|new-window| J[("tmux -L blast-off-&lt;job&gt;<br/>session 'job-&lt;job&gt;'")]
    J --> W4["window n: systemd-run --scope claude"]
    R["session-relay<br/>list / send / last / read / kill"] -->|"tmux -L &lt;socket&gt;: paste-buffer, capture-pane"| H
    R -->|"list, read, last; send --force only"| J
    R -. "reads" .-> D["done.json / failed.json<br/>(each child's Stop / StopFailure event)"]
    A["session-airspace<br/>status / hold / release / guard"] -->|"SIGSTOP / SIGCONT on claude + its process tree"| H
    A -. "reads" .-> M["/proc/meminfo<br/>/proc/PID/status"]
```

- **Discovery.** Both tools ask every tmux server in `${TMUX_TMPDIR:-/tmp}/tmux-$UID/` (`tmux -L <socket> list-panes -a`) and keep the panes whose process tree holds `claude ... --settings <dir>/settings.json`. Every later tmux call goes to that child's own server with `-L <socket>` and its pane id. The runner comes from the server and the dir: a `blast-off-*` socket or a `blast-off-<job>-child.*` dir is **blast-off**, a `switch.*` dir is **switcher**, a `run-job-*` socket or any other child in a `job-*` session is **run-job**, the rest **other**. A socket file with no server behind it is skipped quietly.
- **run-job children** take every command without `--force`. `kill` warns that run-job treats a killed child as a crash and starts the next one. `hold` is fine: run-job stops its timeout clock while a child is held.
- **blast-off children belong to their runner.** It feeds each child the job's brief, waits for its `done.json` or `failed.json`, then closes the window and deletes the dir, so a blast-off child is normally listed only while it works (unless `JOB_KEEP_WINDOWS`). `list`, `read` and `last` work as for any child. `send` refuses (exit `4`) unless you pass `--force`, because a typed prompt can derail the job. `kill` refuses (exit `4`) and prints `blast-off stop <job-dir>`: a closed window looks like a dead child to the runner, which logs it and starts another. `session-airspace hold` refuses unless `--force`, and `guard` never holds one, because blast-off times a child with wall-clock seconds (`JOB_CHILD_TIMEOUT`, default 2 h): time held still counts, and a child that runs out is killed and replaced, losing its work. `blast-off.slice` already caps those children's memory (`MemoryHigh`, `MemoryMax`, systemd-oomd).
- **`session-relay`** reads each child's `done.json`, the same `Stop` event `session-switcher` waits on, and `failed.json`, which blast-off's `StopFailure` hook writes when an API error ends a turn. `list` shows one line per child: target, runner, state (`starting`, `working`, `background`, `idle`, `failed`, `held`; `background` means the turn ended but work it started in the background, a shell, a monitor or a subagent, still runs, and Claude Code starts a new turn when it finishes), memory, age, time since its last activity, and its last reply (or the failure). A child reads `working` while Claude Code's `esc to interrupt` footer is on its screen (read from its own server and pane), or for the first few seconds after its transcript changes with no `Stop` event since (a turn starting, before the footer is drawn). So a turn that starts within a second of the last one is not shown `idle`, and a slash command such as `/model`, which writes to the transcript but fires no `Stop`, does not leave it `working`. `send` pastes the prompt with `tmux paste-buffer -p` (bracketed paste) and then presses Enter, so a multi-line prompt arrives as one message and words like `Enter` or `C-c` arrive as text. With `--wait`, a busy child is waited out first (its state, plus Claude Code's `esc to interrupt` footer), then the prompt is sent and `send` blocks until the next `Stop` (or `StopFailure`) event and prints the reply, so the reply is always to this prompt. A turn that ends with work still running in the background (a shell, a monitor or a subagent) is followed through to the turn Claude starts when that work finishes, whose reply is the one printed; background work that never ends (a dev server) is capped by the `--wait` deadline, and `send` then prints the reply so far and exits `2`; work left running by earlier prompts doesn't count. While a subagent from an earlier prompt is still running, its work and this prompt's can't be told apart in the status line (subagents have no process to tell them by), so only surely new work is waited on (a new subagent row, or a new Bash-tool shell once no subagent row shows), and the reply ends with a note saying so. Background work is read from Claude Code's status line under the input box (`· 1 shell ·`, `· 1 shell, 1 monitor ·`, or `· 3 background tasks ·` while a subagent runs; shown during a turn too and never for a foreground command), from the `◯` subagent rows under it, and from the process tree between turns (Bash-tool shells, whose argv sources `.claude/shell-snapshots/snapshot-*`). A subagent's own foreground commands look the same in the tree, so the tree is not read while a subagent row shows (the row is counted anyway). It exits `2` on timeout, saying whether the prompt was sent. `last` prints the latest full reply, `read` the pane including scrollback, and `kill` closes the child's pane (and with it the window, unless you split another pane into it), resumes a held child first, and waits for `claude` to exit.
- **`session-airspace`** uses the airspace metaphor. A child whose `claude` is in state `T` is **HOLDING**; anything else is **FLYING**. `hold` stops `claude` and every process under it (Bash-tool commands, MCP servers), parents first; `release` resumes them, children first. `guard` gets system RAM from `MemTotal − MemAvailable`. At or above the threshold, it holds the flying child with the largest total RSS, but always leaves one child flying so the fleet keeps moving. At 10 points or more below the threshold, it releases one child it held itself; a hold you placed by hand stays until you release it. However it stops (`Ctrl-C`, `SIGTERM`, a hangup or an error), it releases its own holds; only `SIGKILL` can strand one. It takes at most one action per tick, and the 10-point gap keeps it from flapping. Children launched before the wrapped-launch change cannot be held; `status` marks them `not holdable`.

### The board

```console
$ session-board
ACCOUNT  STATE         AGE  FOLDER              TITLE
work     needs you     12m  shop                Fix order rounding  (permission prompt)
home     working        1m  phone-cards         Phone cards phase 4
...3c4d  finished    1h30m  notes               Tidy the reading list
?        finished    3h00m  shop                sw-Xa91Qd  [handoff:1]

1 needs you, 1 working, 2 finished
```

*Made-up sessions.* Rows come from `claude agents --json`, joined by process id with the tmux children `session-relay list` finds, which adds what only tmux shows (a hold, background work after a turn) and the relay target in `[brackets]`. If `claude agents` or the tmux scan fails, the rest still shows, with an error and exit `1`. `finished` means the last turn ended, not that the work is done. `old` means no running process, started over a week ago, and never finished or stopped: Claude Code keeps listing such background sessions as waiting for you, so the board puts them last.

`claude agents` doesn't say which account a session runs on. The board reads `CLAUDE_CODE_ACCOUNT_UUID` from `/proc/<pid>/environ`: first from the processes the session started, then from the session itself, whose own copy can be left over from whatever launched it. Claude Desktop sessions have it; a session started in a terminal or by `session-switcher` (which clears `CLAUDE*` variables) may not, and then its account is `?`. The variable is not documented, so an update could remove it. To name accounts, put one `<end of the account id> <name>` per line in `~/.config/session-board/accounts`; an unnamed one shows as the last 4 characters of its id.

It covers one computer and one Claude Code folder: accounts that share `~/.claude` all show, cloud sessions don't, and WSL and native Windows each see only their own.

## Engineering highlights

- **Input is checked before anything starts.** `session-switcher` refuses a brief that is missing or empty, or whose first byte is `-`. Such a brief would reach `claude` as a flag rather than a prompt. In tmux mode it also confirms that `claude` and `tmux` are on `PATH` before creating any state.
- **Quoting is tested, not assumed.** A brief that contains `It's`, `"…"`, `$HOME`, `` `cmd` ``, `; rm -rf x` and several lines arrives as exactly one argument (`argc = 1`), with its content unchanged.
- **Trust dialog: auto-answered only for the parent's own folder.** Claude asks for confirmation before working in an unseen folder. The script answers that dialog by screen-scraping the pane, the same trick Orca's daemon uses, **only when `workdir` equals the parent's `$PWD`**. A folder the parent is already working in is implicitly trusted. Any other folder times out with exit `2`, and a human answers by hand. A source comment marks the scrape for removal if `claude` gains a `--trust` flag.
- **Hooks instead of polling the screen for results.** The reply is the structured `Stop` event (`session_id`, `transcript_path`, `last_assistant_message`). It is not scraped terminal text.
- **No daemon, no extra services.** Three Bash scripts in `set -euo pipefail` plus a small shared helper (`lib/`). They need `python3` only for JSON and `/proc` parsing, and keep all state in tmux plus one temp directory per handoff (and one file listing the guard's own holds).
- **Holds are tested on real sessions, not assumed.** A live `claude` child was held for 90 seconds in the middle of a streaming reply, and for 40 seconds during a foreground Bash-tool command (the command's own `sleep` was held too). Both turns completed normally after release, with no error or retry; the API connection survived the pause. `tests/smoke.sh` covers the rest of the behaviour with a fake `claude`: 166 checks, no account needed. Every command was also run against live `claude` children (switcher, run-job and blast-off-style), including holds mid-turn and the dialog refusal on `/model`, `/config` and `/permissions`.
- **Desktop-aware.** `session-relay` exists because a parent hosted by Claude Desktop has no TTY. The design notes record the evidence: `tty` reports `not a tty`, and `CLAUDE_CODE_DESKTOP_APP_VERSION` is set.
- **Skills-first.** Each tool has a `SKILL.md` that tells Claude when and how to call it, so "hand this off" becomes something the agent does by itself.

## Requirements

- Linux or WSL2. `session-airspace` reads `/proc`.
- `bash`, `tmux`, `python3`
- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) CLI (`claude`) on `PATH`, signed in

## Install

```bash
git clone https://github.com/z0rd0n88/session-stickler ~/session-stickler
export PATH="$HOME/session-stickler/bin:$PATH"       # for your own terminal: add to your shell rc

# Optional: add the skills and commands to Claude Code as a plugin
claude plugin marketplace add ~/session-stickler
claude plugin install session-stickler@session-stickler
```

Claude Code reads the plugin from that folder, so `git pull` updates it at the next session start (the version in `claude plugin list` can lag behind). If you linked the skills into `~/.claude/skills` before, remove those links first, or each skill loads twice. Don't list it in a marketplace that claude.ai syncs: claude.ai refuses plugins with a top-level `bin/` folder.

## Usage

**Hand off a task**

```bash
cat > handoff.md <<'EOF'
# Fix flaky test
Run pytest in tests/api, find the flaky test, fix it, and summarise the root cause.
EOF
CLAUDE_FLAGS="--dangerously-skip-permissions" SWITCH_TIMEOUT=300 session-switcher handoff.md
```

Write the brief so it stands alone, because the child shares no context with the parent. Start it with a heading, not a `-`. Use `CLAUDE_FLAGS` only when the child must use tools unattended. Close one child with `session-relay kill sw-<id>`, or everything with `tmux kill-session -t handoff`.

**Steer background sessions (works from Claude Desktop)**

```bash
session-relay list                                   # every child on every tmux server: runner, state, memory, last reply
session-relay send sw-Xa91Qd --wait "Run pytest and summarize failures"   # prints the reply
session-relay send sw-Xa91Qd -f followup.md          # prompt from a file (or - for stdin)
session-relay last sw-Xa91Qd                         # the latest full reply
session-relay read sw-Xa91Qd 40                      # last 40 lines of its screen
session-relay kill sw-Xa91Qd

# blast-off children live on the job's own server; the target names it
session-relay read blast-off-api/job-api:3           # watch it work
session-relay last blast-off-api/job-api:3           # its last reply, or "turn failed: rate_limit"
session-relay send --force blast-off-api/job-api:3 "..."   # refused without --force; kill is refused
```

A child can end its turn while work it started keeps running in the background: a command ("waiting for the tests to finish"), a monitor, or a subagent. `--wait` follows it to the turn Claude starts when that work finishes and prints that reply; work that never finishes (a dev server) is capped by the `--wait` deadline (exit 2, with the reply so far), and work left running by an earlier prompt doesn't hold up later replies.

**Keep the fleet within memory**

```bash
session-airspace status            # system RAM + each child FLYING/HOLDING and its memory
session-airspace hold sw-Xa91Qd    # SIGSTOP claude and everything under it
session-airspace release sw-Xa91Qd # SIGCONT
session-airspace guard --threshold 85 --interval 5   # watch continuously: 85%, check every 5s
session-airspace guard 85 5                          # same, positional form
session-airspace guard --threshold 90 --once         # a single check at 90%, then exit
```

## Testing

```bash
tests/smoke.sh      # 166 checks; prints "166 passed, 0 failed"
```

It runs in a private tmux socket dir with a fake `claude` (`tests/fake-bin/claude`) and a fake `systemd-run` (`tests/fake-bin/systemd-run`, which execs its command as `--scope` does), so it needs only `tmux` and `python3` and leaves your real sessions alone. It also starts a blast-off-style private server (`tmux -f /dev/null -L blast-off-smoke`) and checks listing, `failed`, `read`, `last`, and the `send`/`kill`/`hold`/`guard` rules for blast-off children. `tests/board-smoke.sh` tests `session-board` the same way, with made-up sessions and account ids. The smoke test covers the handoff, every relay command (including multi-line prompts and key names sent as text), holds across a process tree, the guard's hold/release rules, and refusing a target that is not a managed child.

`tests/live.sh` checks the screen reading against the real Claude Code, with a stand-in for the model API (no account needed).

## Skills

| Skill | Triggers on | Teaches Claude to |
|---|---|---|
| [`session-switcher`](skills/session-switcher/SKILL.md) | "hand this off", "start a new session with this", "switch sessions" | write a self-contained brief, launch, and in tmux mode pass the child's reply on to the user |
| [`session-relay`](skills/session-relay/SKILL.md) | checking on or following up with a handed-off session, including from Claude Desktop | list children, send a follow-up and wait for the reply, read, close |
| [`session-board`](skills/session-board/SKILL.md) | "what's running", "which sessions need me", "which account is that on" | show the table, lead with what waits on the user |
| [`session-airspace`](skills/session-airspace/SKILL.md) | high RAM with parallel sessions, or "pause / resume that session" | inspect states, hold, release, or run the guard |

## Security considerations

These trade-offs are deliberate and documented in the code and skills:

- **The brief is visible in argv.** Any process running as the same user can read it from `/proc/<pid>/cmdline`. That is acceptable on a single-user machine. For secrets, put a *file path* in the brief, not the secret itself.
- **`--dangerously-skip-permissions` is opt-in.** You enable it only through `CLAUDE_FLAGS`; it is never on by default.
- **The trust dialog is auto-accepted for one folder only**, the parent's own working directory. Every other folder still needs a human.
- **Handoff state is private.** The rendezvous directory is created by `mktemp -d` (mode `0700`) under `$XDG_RUNTIME_DIR` when that is set.
- **`SIGSTOP` has limits.** A held session keeps any git lock or file it holds open until it is released. A held process also keeps its memory: holding stops new allocation and CPU use but frees no RAM (the kernel can swap it out). An open API connection survived 90 seconds held in testing; much longer holds are untested.
- **`session-relay send` writes into the pane as if you typed it**, so only send prompts you would type yourself. It refuses a held child, since nothing would read the prompt, and a blast-off child unless you pass `--force`, and a child showing a dialog (exit `5`), since its Enter would pick the dialog's highlighted option: on a permission prompt, "Yes". Enter is pressed only when the screen shows the normal input box and no dialog footer (a line with `esc to cancel`, `esc to close` or `esc to go back`, in either case, among its `·`-separated hints: a permission prompt, `/model`, whose Enter saves a new default model, `/config`, `/permissions`, `/resume`). A screen it does not know is refused too, as is bash mode. Before pasting it also wants the box empty (the "Press up to edit queued messages" placeholder counts as empty), so a draft already there (yours, or one an earlier exit `5` left) is never sent along with the prompt. A permission prompt or question that Claude Code 2.1.356 and later draw above a drafted box, with the hint "Send or clear your message to answer", is refused before and after the paste, even when a narrow pane wraps that hint. A prompt starting with `!` or ending in `\` is refused (exit `1`): the first would run as a shell command, the second would not be submitted. The check and the Enter are a fraction of a second apart, so a dialog that opens in exactly that gap can still take the Enter. The input box check needs Claude Code 2.1.0 or later.

## Repository layout

```text
session-stickler/
├── .claude-plugin/           # plugin and local marketplace manifests
├── .claude/skills/           # project-local verification skills (verify-live-child, verify-session-stickler)
├── bin/
│   ├── session-switcher      # open a child session; tmux mode returns its first reply
│   ├── session-relay         # list / send / read / kill tmux-hosted sessions
│   ├── session-board         # every session on this computer, waiting ones first
│   ├── session-cards         # phone decision cards: a blocked question becomes a Telegram card (in progress)
│   └── session-airspace      # RAM monitor + SIGSTOP/SIGCONT holding patterns
├── lib/
│   ├── session_board.py      # the board's rows, accounts and table
│   ├── session_panes.py      # finds Claude children in tmux, process trees, RAM, done.json
│   ├── session-common.sh     # target resolution and hold/release, shared by relay and airspace
│   ├── session_cards.py      # the cards hook: turns a question into a card and waits for the answer
│   ├── cards_broker.py       # the only Telegram client: sends cards, reads taps
│   └── cards_store.py        # state shared by hook and broker: paths, config, answer signing
├── tests/
│   ├── board-smoke.sh        # session-board checks (tmux + python3, no account)
│   ├── smoke.sh              # 166 checks across all three tools (tmux + python3, no account)
│   ├── cards-smoke.sh        # session-cards checks against a fake Telegram (no network, no bot)
│   ├── live.sh               # drives the real Claude Code to check how the tools read its screen
│   └── fake-bin/             # stand-ins: claude, fake-telegram, systemd-run
├── skills/
│   ├── session-switcher/SKILL.md
│   ├── session-relay/SKILL.md
│   ├── session-board/SKILL.md
│   └── session-airspace/SKILL.md
├── docs/ideas/
│   ├── phone-decision-cards.md       # intent: answer a session's questions from the phone
│   ├── phone-decision-cards-spec.md  # the cards spec, built in 9 phases
│   ├── phone-decision-cards-spec-review*.md  # the spec's two reviews
│   ├── phone-decision-cards-trace.md # the job trace behind the spec
│   ├── phone-decision-cards-probe/   # the probe that checked the spec's facts
│   ├── session-board.md              # design handoff: board, child inbox, native --bg spike
│   └── session-management-nebula.md  # ranked idea exploration behind airspace and relay
├── docs/plans/
│   └── session-switcher-modes.md     # plan for the switcher's tmux, desktop and in-app modes
└── examples/
    └── brief.md              # smoke-test brief: expects the reply "PONG"
```

## Roadmap and status

The roadmap and the status of each track live in one page: [session-stickler roadmap and status](https://claude.ai/artifact/6uVtZqwTCSqnoHc63WrJF4). The design docs behind it are in [`docs/ideas/`](docs/ideas/).

Phone decision cards (`session-cards`) is the first part of **Switchboard**: one tool to start, watch and answer agent sessions from anywhere, on Claude Code and other agent CLIs. [Issue 66](https://github.com/z0rd0n88/session-stickler/issues/66) tracks the features that come after the cards.

## Credits and license

Written by [@z0rd0n88](https://github.com/z0rd0n88). The handoff mechanism is adapted from Orca's `worktree create --agent claude --prompt`.

Released under the [MIT License](LICENSE).
