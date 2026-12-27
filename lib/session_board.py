#!/usr/bin/env python3
"""session-board: one line per Claude Code session on this computer, the ones waiting on you first.

Usage:
  session-board            the table
  session-board --all      also completed background sessions
  session-board --json     the same rows as JSON (it holds your session titles and folders)

It only shows. It never sends a prompt, answers a dialog or stops anything.

Rows come from `claude agents --json`, plus the tmux children `session-relay list` finds.

STATE     needs you   a question, a permission prompt or another dialog is open, or it is blocked
          failed      it ended with an error
          held        paused by session-airspace
          working     a turn runs, or work it started in the background does
          finished    the last turn ended; it is ready for your next prompt
          stopped     it was stopped
          old         no running process, started over a week ago, and never finished or stopped:
                      most likely forgotten
AGE       time since the session started
ACCOUNT   which Claude account the session runs on. `claude agents` doesn't say, so this is read from
          CLAUDE_CODE_ACCOUNT_UUID in the session's processes. "?" means it could not be read: the
          session has no running process, or it was started without the variable. Claude Desktop
          sessions have it; one started in a terminal or by session-switcher may not. It is not
          documented, so an update could remove it.

Names for accounts: ~/.config/session-board/accounts (BOARD_ACCOUNTS), one per line, as
"<end of the account id> <name>". An account without a name shows as "..." and the last 4 characters
of its id. The full id is never printed.
"""
import json
import os
import re
import subprocess
import sys
import time
import unicodedata

import session_panes as panes

ACCOUNT_VAR = "CLAUDE_CODE_ACCOUNT_UUID"
ORDER = ["needs you", "failed", "held", "working", "finished", "stopped", "unknown", "old"]
OLD_AFTER = 7 * 86400   # seconds


def clean(text):
    """One printable line: titles are other sessions' text and must not reach the terminal raw.
    (Cs: half of an emoji, left when a title was cut in the middle of one. It can't be printed.)"""
    text = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", str(text or ""))
    text = "".join(" " if unicodedata.category(c) in ("Cc", "Cf", "Cs", "Zl", "Zp") else c for c in text)
    return " ".join(text.split())


def width(text):
    return sum(0 if unicodedata.combining(c) else 2 if unicodedata.east_asian_width(c) in "WF" else 1
               for c in text)


def fit(text, cols):
    if width(text) <= cols:
        return text + " " * (cols - width(text))
    while width(text) > cols - 1:
        text = text[:-1]
    return text + "…" + " " * (cols - 1 - width(text))


def age(seconds):
    s = max(0, int(seconds))
    if s < 60:
        return f"{s}s"
    if s < 3600:
        return f"{s // 60}m"
    if s < 86400:
        return f"{s // 3600}h{s % 3600 // 60:02}m"
    return f"{s // 86400}d{s % 86400 // 3600}h"


def load_names(path):
    names = []
    for line in panes.read(path).splitlines():
        parts = line.split(None, 1)
        if len(parts) == 2 and not line.lstrip().startswith("#"):
            names.append((parts[0].lower(), clean(parts[1])))
    return names


def account_label(pid, kids, names):
    """The processes a session starts come first: a Desktop session's Bash commands are where the
    variable was seen, and the session's own copy can be left over from whatever launched it."""
    if not pid:
        return "?"
    own = [p for p in kids.get(pid, []) if not panes.is_claude(panes.argv(p))]
    uuid = next((u for u in (panes.env_var(p, ACCOUNT_VAR) for p in own + [pid]) if u), None)
    if not uuid:
        return "?"
    found = [name for end, name in names if uuid.lower().endswith(end)]
    return found[0] if len(found) == 1 else "..." + clean(uuid)[-4:]


def agent_state(a):
    state, status = a.get("state"), a.get("status")
    if status == "waiting" or state == "blocked":
        return "needs you"
    if state in ("failed", "stopped"):
        return state
    if status == "busy" or state == "working":
        return "working"
    if status == "idle" or state == "done":
        return "finished"
    return "unknown"


def claude_agents(everything):
    cmd = ["claude", "agents", "--json"] + (["--all"] if everything else [])
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=30, check=False,
                             stdin=subprocess.DEVNULL)
    except FileNotFoundError:
        raise RuntimeError("`claude` is not on PATH") from None
    except subprocess.TimeoutExpired:
        raise RuntimeError("`claude agents --json` took over 30 s") from None
    try:
        rows = json.loads(out.stdout)
        if out.returncode == 0 and isinstance(rows, list):
            return [r for r in rows if isinstance(r, dict)]
    except ValueError:
        pass
    why = clean(out.stderr)[:200] or f"exit {out.returncode}"
    raise RuntimeError(f"`claude agents --json` gave no list ({why})")


def tmux_children():
    """The rows of `session-relay list`, by claude pid."""
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "session_panes.py")
    out = subprocess.run([sys.executable, script, "list"], capture_output=True, text=True, check=False)
    if out.returncode != 0:
        why = clean((out.stderr.splitlines() or [""])[-1])[:200] or f"exit {out.returncode}"
        raise RuntimeError(f"the tmux scan failed ({why})")
    keys = ("target name pane_pid claude_pid wrapped state rss_mb age_s activity dir socket "
            "pane_id runner job last").split()
    rows = [dict(zip(keys, line.split("\t"))) for line in out.stdout.splitlines()]
    return {int(r["claude_pid"]): r for r in rows}


PANE_STATE = {"held": "held", "failed": "failed", "idle": "finished"}   # the rest is working


def build(agents, children, names, now):
    kids = panes.proc_children()
    rows = []
    for a in agents:
        pid = a.get("pid") if isinstance(a.get("pid"), int) else None
        child = children.pop(pid, None)
        state = agent_state(a)
        # tmux knows two things `claude agents` can't: a hold, and background work after a turn.
        if child and (child["state"] == "held" or state == "finished"):
            state = PANE_STATE.get(child["state"], "working")
        started = a.get("startedAt")
        age_s = int(now - started / 1000) if isinstance(started, (int, float)) else None
        if not pid and state not in ("finished", "stopped") and (age_s or 0) > OLD_AFTER:
            state = "old"
        rows.append({
            "account": account_label(pid, kids, names),
            "state": state,
            "waiting_for": clean(a.get("waitingFor")) if state == "needs you" else "",
            "age_s": age_s,
            "folder": clean(a.get("cwd")),
            "title": clean(a.get("name")) or clean(a.get("id") or a.get("sessionId")) or "-",
            "target": child["target"] if child else "",
        })
    for pid, child in children.items():
        try:
            folder = os.readlink(f"/proc/{pid}/cwd")
        except OSError:
            folder = ""
        rows.append({
            "account": account_label(pid, kids, names),
            "state": PANE_STATE.get(child["state"], "working"),
            "waiting_for": "",
            "age_s": int(child["age_s"]),
            "folder": clean(folder),
            "title": clean(child["name"]),
            "target": child["target"],
        })
    rank = {s: i for i, s in enumerate(ORDER)}
    rows.sort(key=lambda r: (rank[r["state"]], r["age_s"] or 0))
    return rows


def show(rows):
    if not rows:
        print("No Claude Code sessions found on this computer.")
        return
    acc = min(16, max(7, *(width(r["account"]) for r in rows)))
    print(f"{'ACCOUNT':<{acc}}  {'STATE':<9}  {'AGE':>6}  {'FOLDER':<18}  TITLE")
    for r in rows:
        folder = os.path.basename(r["folder"].rstrip("/")) or r["folder"] or "-"
        title = r["title"]
        if r["waiting_for"]:
            title += f"  ({r['waiting_for']})"
        if r["target"]:
            title += f"  [{r['target']}]"
        when = "-" if r["age_s"] is None else age(r["age_s"])
        print(f"{fit(r['account'], acc)}  {r['state']:<9}  {when:>6}  {fit(folder, 18)}  {title}")
    counts = [f"{n} {s}" for s in ORDER if (n := sum(r["state"] == s for r in rows))]
    print("\n" + ", ".join(counts))


def main(argv):
    args = argv[1:]
    sys.stdout.reconfigure(errors="replace")   # a terminal without UTF-8 still gets its table
    if args in (["-h"], ["--help"]):
        print(__doc__.strip())
        return 0
    if [a for a in args if a not in ("--all", "--json")]:
        print("usage: session-board [--all] [--json]   (session-board --help)", file=sys.stderr)
        return 1
    names = load_names(os.environ.get("BOARD_ACCOUNTS")
                       or os.path.expanduser("~/.config/session-board/accounts"))
    problems, agents, children = [], [], {}
    try:
        agents = claude_agents("--all" in args)
    except RuntimeError as e:
        problems.append(f"{e}; every session outside tmux is missing")
    try:
        children = tmux_children()
    except RuntimeError as e:
        problems.append(f"{e}; holds, relay targets and some tmux children are missing")
    rows = build(agents, children, names, time.time())
    if "--json" in args:
        print(json.dumps(rows, indent=2))
    elif rows or not problems:
        show(rows)
    for problem in problems:
        print(f"error: {problem}", file=sys.stderr)
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
