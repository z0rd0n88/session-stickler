#!/usr/bin/env python3
"""Probe hook: logs its input, optionally sleeps, then answers. Behaviour comes from mode.json."""
import json
import os
import signal
import sys
import time

D = os.path.dirname(os.path.abspath(__file__))
LOG = os.path.join(D, "hook.log")


def log(**kw):
    kw["t"] = round(time.time(), 3)
    kw["pid"] = os.getpid()
    with open(LOG, "a") as f:
        f.write(json.dumps(kw) + "\n")


ev = json.load(sys.stdin)
mode = json.load(open(os.path.join(D, "mode.json")))
name = ev.get("hook_event_name")
tool = ev.get("tool_name")
log(what="start", event=name, tool=tool, input=ev,
    env={k: v for k, v in os.environ.items() if k.startswith("CLAUDE") and "TOKEN" not in k and "KEY" not in k})


def on_signal(sig, _frame):
    log(what="signalled", sig=sig, event=name, tool=tool)
    sys.exit(143)


for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
    signal.signal(s, on_signal)

cfg = mode.get(name, {})
if not cfg.get("answer"):
    log(what="passthrough", event=name, tool=tool)
    sys.exit(0)

_end = time.time() + cfg.get("sleep", 0)
_seen = False
while time.time() < _end:
    time.sleep(0.25)
    if not _seen:
        try:
            if '"tool_result"' in open(ev["transcript_path"]).read():
                _seen = True
                log(what="transcript-shows-tool_result", event=name, tool=tool)
        except OSError:
            pass
behavior = cfg.get("behavior", "allow")
if tool == "Bash" and cfg.get("bash_behavior"):
    behavior = cfg["bash_behavior"]
ti = ev.get("tool_input", {})
updated = None
if tool == "AskUserQuestion" and behavior == "allow":
    q = ti["questions"][0]
    updated = dict(ti, answers={q["question"]: cfg.get("label", q["options"][-1]["label"])})
    if cfg.get("all"):  # answer every question; a multi-select gets its first two labels joined with ", "
        updated["answers"] = {
            x["question"]: ", ".join(o["label"] for o in x["options"][:2]) if x.get("multiSelect")
            else x["options"][-1]["label"] for x in ti["questions"]}

if name == "PermissionRequest":
    decision = {"behavior": behavior}
    if updated:
        decision["updatedInput"] = updated
    if tool == "AskUserQuestion" and cfg.get("grant"):
        decision["updatedPermissions"] = [{"type": "addRules", "behavior": "allow", "destination": "session",
                                           "rules": [{"toolName": "Bash", "ruleContent": cfg["grant"]}]}]
    if behavior == "deny":
        decision["message"] = cfg.get("message", "denied by probe hook")
    out = {"hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": decision}}
else:
    hso = {"hookEventName": "PreToolUse", "permissionDecision": behavior,
           "permissionDecisionReason": "probe hook"}
    if updated:
        hso["updatedInput"] = updated
    out = {"hookSpecificOutput": hso}

log(what="end", event=name, tool=tool, output=out)
try:
    print(json.dumps(out), flush=True)
    log(what="printed", event=name, tool=tool)
except Exception as e:  # stdout closed: the engine stopped listening
    log(what="print-failed", error=repr(e))
if cfg.get("after"):  # stay alive after answering, to see whether the engine waits for the exit
    time.sleep(cfg["after"])
    log(what="exit-after-linger", event=name, tool=tool)
