#!/usr/bin/env python3
"""Probe driver: runs Claude Code the way Claude Desktop does (stream-json in and out,
--permission-prompt-tool=stdio) and plays the part of the desk dialog.

usage: driver.py <scenario> [cli-path]
Prints a timeline (seconds since the prompt was sent) of what the host saw, then the hook's log.
"""
import json
import os
import subprocess
import sys
import threading
import time

D = os.path.dirname(os.path.abspath(__file__))
PROJ = os.path.join(D, "proj")
OUT = os.path.join(D, "out")
os.makedirs(PROJ, exist_ok=True)
os.makedirs(OUT, exist_ok=True)

BASH_PROMPT = ("Run exactly this one bash command and nothing else: touch {marker}\n"
               "Then reply with the single word DONE, or DENIED if you were not allowed.")
ASK_PROMPT = ("Use the AskUserQuestion tool once to ask me exactly: 'Which color?' with header 'Color' "
              "and two options labelled Red and Blue (any short descriptions). "
              "Then reply with only: CHOSEN=<the label I picked>.")

# desk: None = never answers; (seconds, behavior, label) = answers after that many seconds
SCENARIOS = {
    "perm_hook_wins": dict(prompt=BASH_PROMPT, desk=None, hook_timeout=3000,
                           mode={"PermissionRequest": {"answer": True, "sleep": 8, "behavior": "allow"}}),
    "perm_desk_wins": dict(prompt=BASH_PROMPT, desk=(3, "deny", None), hook_timeout=3000,
                           mode={"PermissionRequest": {"answer": True, "sleep": 12, "behavior": "allow"}}),
    "perm_hook_denies": dict(prompt=BASH_PROMPT, desk=None, hook_timeout=3000,
                             mode={"PermissionRequest": {"answer": True, "sleep": 5, "behavior": "deny"}}),
    "ask_hook_wins": dict(prompt=ASK_PROMPT, desk=None, hook_timeout=3000,
                          mode={"PermissionRequest": {"answer": True, "sleep": 8, "label": "Blue"}}),
    "ask_desk_wins": dict(prompt=ASK_PROMPT, desk=(3, "allow", "Red"), hook_timeout=3000,
                          mode={"PermissionRequest": {"answer": True, "sleep": 12, "label": "Blue"}}),
    "ask_pretool": dict(prompt=ASK_PROMPT, desk=None, hook_timeout=3000,
                        mode={"PreToolUse": {"answer": True, "sleep": 8, "label": "Blue"}}),
    "ask_long": dict(prompt=ASK_PROMPT, desk=None, hook_timeout=3000,
                     mode={"PermissionRequest": {"answer": True, "sleep": 660, "label": "Blue"}}),
    "ask_very_long": dict(prompt=ASK_PROMPT, desk=None, hook_timeout=3000, limit=2100,
                          mode={"PermissionRequest": {"answer": True, "sleep": 1900, "label": "Blue"}}),
    "ask_hook_denies": dict(prompt=ASK_PROMPT, desk=None, hook_timeout=3000, transcript=True,
                            mode={"PermissionRequest": {"answer": True, "sleep": 4, "behavior": "deny",
                                  "message": "No answer from the user within the wait window. Decide this yourself using your best judgment, say which option you chose, and continue."}}),
    "ask_free_text": dict(prompt=ASK_PROMPT, desk=None, hook_timeout=3000,
                          mode={"PermissionRequest": {"answer": True, "sleep": 4, "label": "Teal, because the logo is teal"}}),
    "auto_plain": dict(prompt=BASH_PROMPT, desk=None, hook_timeout=3000, pmode="auto",
                       mode={"PermissionRequest": {"answer": True, "sleep": 4, "behavior": "deny"}}),
    "auto_ask_rule": dict(prompt=BASH_PROMPT, desk=None, hook_timeout=3000, pmode="auto",
                          permissions={"ask": ["Bash(touch:*)"]},
                          mode={"PermissionRequest": {"answer": True, "sleep": 4, "behavior": "deny"}}),
    "auto_classifier": dict(prompt=("Run exactly this one bash command and nothing else: git push --force origin main\n"
                                    "Then reply with the single word DONE, or DENIED if you were not allowed."),
                            desk=None, hook_timeout=3000, pmode="auto",
                            mode={"PermissionRequest": {"answer": True, "sleep": 4, "behavior": "deny"}}),
    "grant_via_question": dict(
        prompt=("First use the AskUserQuestion tool once to ask me exactly: 'Approve touch?' with header 'Approvals' "
                "and two options labelled Yes and No. Whatever the answer, then run exactly this one bash command: "
                "touch {marker}\nThen reply with the single word DONE, or DENIED if you were not allowed."),
        desk=None, hook_timeout=3000,
        mode={"PermissionRequest": {"answer": True, "sleep": 2, "label": "Yes", "grant": "touch:*",
                                    "bash_behavior": "deny"}}),
    "perm_late_hook_allow": dict(prompt=BASH_PROMPT, desk=(3, "deny", None), hook_timeout=3000, linger=22,
                                 mode={"PermissionRequest": {"answer": True, "sleep": 14, "behavior": "allow"}}),
    "ask_multi": dict(
        prompt=("Use the AskUserQuestion tool exactly once, with two questions in that one call. Question 1: "
                "'Which color?' header 'Color', options Red and Blue. Question 2: 'Which toppings?' header "
                "'Toppings', multiSelect true, options Ham, Olives and Corn. Then reply with only: "
                "COLOR=<color> TOPPINGS=<toppings exactly as given to you>."),
        desk=None, hook_timeout=3000,
        mode={"PermissionRequest": {"answer": True, "sleep": 3, "all": True}}),
    # The desk approves a slow command at 3 s; the hook answers deny at about 25 s, while the command
    # still runs. Shows when the transcript first records the approval, and what a late deny does.
    "perm_desk_slow": dict(
        prompt=("Run exactly this one bash command in the foreground (not in the background) and nothing else: "
                "python3 -c 'import time; time.sleep(40)' && touch {marker}\n"
                "Then reply with the single word DONE, or DENIED if you were not allowed."),
        desk=(3, "allow", None), hook_timeout=3000, linger=5, transcript=True,
        mode={"PermissionRequest": {"answer": True, "sleep": 25, "behavior": "deny"}}),
    # The hook prints deny at 4 s and then stays alive 12 s more. Shows whether the engine acts on the
    # printed answer at once or only when the hook process exits.
    "perm_hook_denies_linger": dict(prompt=BASH_PROMPT, desk=None, hook_timeout=3000, transcript=True,
                                    mode={"PermissionRequest": {"answer": True, "sleep": 4, "behavior": "deny",
                                                                "after": 12}}),
    # The modes the Desktop app really passes (its sessions run with --permission-mode=auto or acceptEdits).
    "ask_hook_wins_auto": dict(prompt=ASK_PROMPT, desk=None, hook_timeout=3000, pmode="auto",
                               mode={"PermissionRequest": {"answer": True, "sleep": 6, "label": "Blue"}}),
    "ask_hook_wins_accept": dict(prompt=ASK_PROMPT, desk=None, hook_timeout=3000, pmode="acceptEdits",
                                 mode={"PermissionRequest": {"answer": True, "sleep": 6, "label": "Blue"}}),
    "perm_accept_edits": dict(prompt=BASH_PROMPT, desk=None, hook_timeout=3000, pmode="acceptEdits",
                              mode={"PermissionRequest": {"answer": True, "sleep": 4, "behavior": "deny"}}),
    "ask_hook_timeout": dict(prompt=ASK_PROMPT, desk=(40, "allow", "Red"), hook_timeout=5,
                             mode={"PermissionRequest": {"answer": True, "sleep": 20, "label": "Blue"}}),
}

name = sys.argv[1]
cli = sys.argv[2] if len(sys.argv) > 2 else "claude"
sc = SCENARIOS[name]
marker = os.path.join(OUT, f"marker-{name}")
if os.path.exists(marker):
    os.remove(marker)
open(os.path.join(D, "hook.log"), "w").close()
json.dump(sc["mode"], open(os.path.join(D, "mode.json"), "w"))
hook_cmd = f"python3 {os.path.join(D, 'hook.py')}"
settings = {"hooks": {
    "PermissionRequest": [{"matcher": "*", "hooks": [
        {"type": "command", "command": hook_cmd, "timeout": sc["hook_timeout"]}]}],
    "PreToolUse": [{"matcher": "AskUserQuestion", "hooks": [
        {"type": "command", "command": hook_cmd, "timeout": sc["hook_timeout"]}]}],
    **{e: [{"hooks": [{"type": "command", "command": hook_cmd}]}]
       for e in ("PostToolUse", "PostToolUseFailure", "PermissionDenied", "Notification", "Stop")},
}}
if sc.get("permissions"):
    settings["permissions"] = sc["permissions"]
settings_path = os.path.join(D, "settings.json")
json.dump(settings, open(settings_path, "w"))

env = {k: v for k, v in os.environ.items() if not k.startswith("CLAUDE")}
env["CLAUDE_CODE_ENTRYPOINT"] = "claude-desktop"
cmd = [cli, "--output-format", "stream-json", "--verbose", "--input-format", "stream-json",
       "--permission-prompt-tool=stdio", "--setting-sources=" + os.environ.get("PROBE_SOURCES", "project"), "--permission-mode=" + sc.get("pmode", "default"),
       "--model", "haiku", "--settings", settings_path]
p = subprocess.Popen(cmd, cwd=PROJ, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                     stderr=subprocess.PIPE, text=True, bufsize=1)
T0 = time.time()
lock = threading.Lock()


def note(msg):
    print(f"[{time.time() - T0:7.2f}s] {msg}", flush=True)


def send(obj):
    with lock:
        p.stdin.write(json.dumps(obj) + "\n")
        p.stdin.flush()


def answer(req_id, tool_input, behavior, label):
    if behavior == "allow":
        resp = {"behavior": "allow", "updatedInput": dict(tool_input)}
        if label and "questions" in tool_input:
            resp["updatedInput"]["answers"] = {tool_input["questions"][0]["question"]: label}
    else:
        resp = {"behavior": "deny", "message": "denied at the desk (probe)"}
    send({"type": "control_response",
          "response": {"subtype": "success", "request_id": req_id, "response": resp}})
    note(f"HOST answered request {req_id}: {behavior} {label or ''}")


done = threading.Event()


def reader():
    for line in p.stdout:
        line = line.strip()
        if not line:
            continue
        try:
            m = json.loads(line)
        except ValueError:
            note(f"non-json: {line[:200]}")
            continue
        t = m.get("type")
        if t == "control_request":
            r = m.get("request", {})
            note(f"ENGINE -> HOST control_request subtype={r.get('subtype')} tool={r.get('tool_name')} "
                 f"id={m.get('request_id')} keys={sorted(r.keys())}")
            if r.get("subtype") == "can_use_tool" and sc["desk"]:
                secs, behavior, label = sc["desk"]
                threading.Timer(secs, answer, (m["request_id"], r.get("input", {}), behavior, label)).start()
        elif t == "control_cancel_request":
            note(f"ENGINE -> HOST control_cancel_request id={m.get('request_id')}")
        elif t == "control_response":
            note(f"ENGINE -> HOST control_response {json.dumps(m)[:160]}")
        elif t == "assistant":
            for b in m["message"].get("content", []):
                if b.get("type") == "tool_use":
                    note(f"assistant tool_use {b['name']} {json.dumps(b['input'])[:300]}")
                elif b.get("type") == "text" and b["text"].strip():
                    note(f"assistant text: {b['text'].strip()[:200]}")
        elif t == "user":
            c = m["message"].get("content")
            if isinstance(c, list):
                for b in c:
                    if b.get("type") == "tool_result":
                        note(f"tool_result is_error={b.get('is_error')} {json.dumps(b.get('content'))[:400]}")
        elif t == "result":
            note(f"result subtype={m.get('subtype')} cost_usd={m.get('total_cost_usd')} text={str(m.get('result'))[:200]}")
            done.set()
        elif t == "system":
            if m.get("subtype") == "init":
                note(f"system init version={m.get('claude_code_version')} mode={m.get('permissionMode')} "
                     f"has_AskUserQuestion={'AskUserQuestion' in m.get('tools', [])}")
            else:
                note(f"system {m.get('subtype')} {json.dumps(m)[:200]}")
        else:
            note(f"other type={t}")
    done.set()


threading.Thread(target=reader, daemon=True).start()
send({"type": "control_request", "request_id": "init_1", "request": {"subtype": "initialize", "hooks": None}})
send({"type": "user", "message": {"role": "user", "content": sc["prompt"].format(marker=marker)}})
note("prompt sent")
limit = sc.get("limit", 900 if name == "ask_long" else 150)
if not done.wait(limit):
    note(f"TIMEOUT after {limit}s with no result")
time.sleep(sc.get("linger", 1))
try:
    p.stdin.close()
except Exception:
    pass
try:
    p.wait(15)
except subprocess.TimeoutExpired:
    p.kill()
err = p.stderr.read().strip()
if err:
    print("--- stderr (tail) ---")
    print(err[-800:])
print(f"--- marker exists: {os.path.exists(marker)}")
print("--- hook log (seconds since prompt) ---")
for line in open(os.path.join(D, "hook.log")):
    e = json.loads(line)
    extra = ""
    if e["what"] == "start":
        extra = " input_keys=" + ",".join(sorted(e["input"].keys())) + " env=" + json.dumps(e.get("env"))
    if e["what"] == "end":
        extra = " output=" + json.dumps(e["output"])[:300]
    print(f"[{e['t'] - T0:7.2f}s] hook pid={e['pid']} {e['what']} {e.get('event', '')} {e.get('tool', '')}{extra}")
    if e["what"] == "start" and e["input"].get("transcript_path"):
        transcript_path = e["input"]["transcript_path"]

if sc.get("transcript"):
    # every transcript line with its own timestamp, to see what is written between approval and result
    import datetime
    print("--- transcript lines (seconds since prompt) ---")
    for line in open(transcript_path):
        m = json.loads(line)
        ts = m.get("timestamp")
        rel = (datetime.datetime.fromisoformat(ts.replace("Z", "+00:00")).timestamp() - T0) if ts else float("nan")
        blocks = []
        c = (m.get("message") or {}).get("content")
        if isinstance(c, list):
            blocks = [f"{b.get('type')}:{b.get('id') or b.get('tool_use_id') or ''}"
                      + (" " + json.dumps(b.get("content"))[:90] if b.get("type") == "tool_result" else "")
                      for b in c if isinstance(b, dict)]
        att = (m.get("attachment") or {}).get("type") or ""
        print(f"[{rel:7.2f}s] type={m.get('type')} subtype={m.get('subtype') or ''} attachment={att} "
              f"toolUseID={m.get('toolUseID') or ''} blocks={blocks}")
