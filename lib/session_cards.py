"""session-cards: hook handlers and CLI for phone decision cards.

Phases 1-2: a PermissionRequest for AskUserQuestion (one to four questions, single or multi-select)
becomes one Telegram card per question; taps or typed replies answer it. Everything else exits 0
with no output.
"""
import fcntl
import json
import os
import secrets
import signal
import sys
import time
import traceback
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cards_store as store  # noqa: E402

CLI = str(Path(__file__).resolve().parent.parent / "bin" / "session-cards")
BROKER = str(Path(__file__).resolve().parent / "cards_broker.py")
POLL = 0.5


class SessionEnded(Exception):
    pass


def log_error(text: str) -> None:
    try:
        store.append_line(store.path("hook-errors.log"), time.strftime("%Y-%m-%d %H:%M:%S ") + text)
    except OSError:
        pass


# --- broker -------------------------------------------------------------------------------
def broker_running() -> bool:
    try:
        fd = os.open(store.path("broker.lock"), os.O_RDONLY)
    except FileNotFoundError:
        return False
    try:
        fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
        return False
    except BlockingIOError:
        return True
    finally:
        os.close(fd)


def ensure_broker() -> None:
    """Start a detached broker (double fork + setsid) unless one holds broker.lock."""
    if broker_running():
        return
    store.ensure_dir(store.STATE_DIR)
    pid = os.fork()
    if pid:
        os.waitpid(pid, 0)
        return
    try:
        os.setsid()
        if os.fork():
            os._exit(0)
        logfd = os.open(store.path("broker.log"), os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        nullfd = os.open(os.devnull, os.O_RDONLY)
        os.dup2(nullfd, 0)
        os.dup2(logfd, 1)
        os.dup2(logfd, 2)
        os.execv(sys.executable, [sys.executable, BROKER])
    finally:
        os._exit(1)


# --- the session's engine process ---------------------------------------------------------
def _ppid(pid: int) -> int | None:
    try:
        return int(Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()[1])
    except (OSError, IndexError, ValueError):
        return None


def engine_process() -> tuple[int, str | None]:
    """Nearest ancestor that is `claude` (argv[0], or argv[1] under an interpreter, as
    lib/session_panes.py:is_claude reads it) or under a `ccd-cli` folder; else the hook's parent."""
    pid = os.getppid()
    while pid and pid > 1:
        try:
            args = [a.decode(errors="replace") for a in Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0") if a]
        except OSError:
            break
        if args and ("claude" in [os.path.basename(a) for a in args[:2]] or "ccd-cli" in Path(args[0]).parts):
            return pid, store.proc_start(pid)
        pid = _ppid(pid)
    return os.getppid(), store.proc_start(os.getppid())


# --- the desk ------------------------------------------------------------------------------
class DeskWatch:
    """Watches the session's transcript for the desk's answer to this call (V-11, V-16, V-20).

    A candidate is a `tool_use` with this tool name and this input (as parsed JSON) that has no
    `tool_result` yet. The desk has answered once a candidate gets a `tool_result` by its id."""

    def __init__(self, transcript_path: str, session_id: str, agent_id: str | None,
                 tool_name: str, tool_input: dict):
        path = transcript_path or ""
        if agent_id and path:
            path = os.path.join(os.path.dirname(path), session_id, "subagents", f"agent-{agent_id}.jsonl")
        self.path, self.tool_name, self.tool_input = path, tool_name, tool_input
        self.offset, self.tail = 0, b""
        self.candidate_ids: list[str] = []
        self.open: set[str] = set()
        self.done, self.first_read = False, True

    def answered(self) -> bool | None:
        """Reads only the bytes appended since the last call. None while no candidate is found."""
        if not self.done:
            try:
                with open(self.path, "rb") as f:
                    f.seek(self.offset)
                    data = f.read()
            except OSError:
                data = b""
            self.offset += len(data)
            *lines, self.tail = (self.tail + data).split(b"\n")
            for line in lines:
                self._line(line)
            self.first_read = False
        return True if self.done else (False if self.candidate_ids else None)

    def _line(self, line: bytes) -> None:
        try:
            obj = json.loads(line)
            content = obj["message"]["content"]
        except (ValueError, KeyError, TypeError):
            return
        for block in content if isinstance(content, list) else []:
            if not isinstance(block, dict):
                continue
            if (block.get("type") == "tool_use" and block.get("name") == self.tool_name
                    and block.get("input") == self.tool_input and isinstance(block.get("id"), str)):
                self.candidate_ids.append(block["id"])
                self.open.add(block["id"])
            elif (block.get("type") == "tool_result" and isinstance(block.get("tool_use_id"), str)
                  and block["tool_use_id"] in self.open):
                if self.first_read:  # an earlier identical call, answered before this hook started
                    self.open.discard(block["tool_use_id"])
                    self.candidate_ids.remove(block["tool_use_id"])
                else:
                    self.done = True


# --- cards --------------------------------------------------------------------------------
def cut(text: str, n: int) -> str:
    text = str(text)
    return text if len(text) <= n else text[:n] + "…"


def u16(text: str) -> int:
    """Length in UTF-16 code units: the larger count, since the Bot API does not name its unit."""
    return len(text.encode("utf-16-le")) // 2


def question_card(first_line: str, q: dict) -> dict:
    multi = bool(q.get("multiSelect"))
    head = f"{q['header']}: " if q.get("header") else ""
    body, buttons = [""], []
    for i, opt in enumerate(q["options"]):
        desc = f" - {cut(opt['description'], 200)}" if opt.get("description") else ""
        body.append(f"{i + 1}. {cut(opt['label'], 100)}{desc}")
        buttons.append({"key": str(i), "text": cut(opt["label"], 39), "value": opt["label"]})
    body += ["", "Tick options and tap Done, or reply to this message with your own answer." if multi
             else "Tap a button, or reply to this message with your own answer."]
    rest = "\n".join(body)
    limit = 3000
    while True:  # FR-24: cut the question further until the card fits in 3800, leaving room to close
        text = f"{first_line}\n{head}{cut(q['question'], limit)}\n{rest}"
        if u16(text) <= 3800 or limit == 0:
            break
        limit = max(0, limit - (u16(text) - 3800))
    return {"text": text, "mode": "multi" if multi else "choice", "accepts_text": True, "buttons": buttons}


def build_question_cards(tool_input: dict, label: str, kind: str) -> list[dict]:
    """One card per question; `kind` (question or review) sets the first line."""
    return [question_card(f"{kind.capitalize()} · {label}", q) for q in tool_input["questions"]]


def handle_permission_request(ev: dict, config: dict) -> dict | None:
    tool_input = ev.get("tool_input") or {}
    questions = tool_input.get("questions") or []
    if (ev.get("tool_name") != "AskUserQuestion" or not 1 <= len(questions) <= 4
            or not all(q.get("options") for q in questions)):
        return None  # ponytail: permission cards arrive in Phase 4

    started = time.time()
    token = store.read_token(config)
    engine_pid, engine_start = engine_process()
    session_id = str(ev.get("session_id") or "")
    label = os.path.basename(str(ev.get("cwd") or "").rstrip("/")) or "?"
    desk = DeskWatch(str(ev.get("transcript_path") or ""), session_id, ev.get("agent_id"),
                     ev["tool_name"], tool_input)
    rid = None
    no_candidate_logged = False

    def close(reason: str) -> None:
        if rid:
            store.write_json(store.path("closed", f"{rid}.json"), {"reason": reason, "at": time.time()})

    def set_attended() -> None:  # the mode key is the session id until Phase 5
        store.write_json(store.path("sessions", session_id, "attended.json"), {"at": time.time()})

    def desk_answered() -> bool:
        """True once the desk has answered; raises SessionEnded when the session's engine is gone."""
        nonlocal no_candidate_logged
        if not store.alive(engine_pid, engine_start):
            raise SessionEnded()
        found = desk.answered()
        if found is None and not no_candidate_logged and time.time() - started >= 15:
            no_candidate_logged = True
            log_error(f"{rid or 'request'}: no matching tool_use in {desk.path or 'the transcript'} after 15 s")
        return found is True

    def on_signal(signum, frame):
        raise SessionEnded()

    for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
        signal.signal(sig, on_signal)

    try:
        # FR-38: during the card delay only the desk is watched; nothing reaches Telegram
        while time.time() < started + config["card_delay_seconds"]:
            if desk_answered():
                set_attended()
                return None
            time.sleep(POLL)

        rid = store.new_id("r")
        store.write_json(store.path("requests", f"{rid}.json"), {
            "id": rid, "kind": "question", "session_id": session_id, "mode_key": session_id,
            "label": label, "created": started, "deadline": started + store.wait_seconds(config),
            "hook_pid": os.getpid(), "hook_start": store.proc_start(os.getpid()),
            "cards": build_question_cards(tool_input, label, "question"),
        })
        ensure_broker()
        answer_file = store.path("answers", f"{rid}.json")
        rejected = None  # (mtime, size) of the last answer file found invalid, so it is logged once
        last_broker_check = time.monotonic()
        while True:
            ans = store.read_json(answer_file)
            if ans is not None:
                if (store.sig_ok(token, rid, ans.get("values"), ans.get("sig"))
                        and len(ans["values"]) == len(questions)):
                    close("phone")
                    answers = {q["question"]: ", ".join(v) if isinstance(v, list) else v  # V-18
                               for q, v in zip(questions, ans["values"])}
                    return {"behavior": "allow", "updatedInput": {**tool_input, "answers": answers}}
                st = answer_file.stat()
                if rejected != (st.st_mtime_ns, st.st_size):
                    rejected = (st.st_mtime_ns, st.st_size)
                    log_error(f"{rid}: ignored an answer file without a valid signature")
            if desk_answered():
                close("desk")
                set_attended()
                return None
            if time.time() >= started + store.wait_seconds(config):
                close("timeout")  # ponytail: Phase 5 turns this into an unattended decision
                return None
            if time.monotonic() - last_broker_check >= 5:
                ensure_broker()
                last_broker_check = time.monotonic()
            time.sleep(POLL)
    except SessionEnded:
        close("session-ended")
        return None
    except Exception:
        close("error")  # else the broker would call a live session's card "Session ended"
        raise


def hook() -> int:
    try:
        config = store.load_config()
        if config is None:
            return 0
        ev = json.loads(sys.stdin.read() or "{}")
        if ev.get("hook_event_name") != "PermissionRequest":
            return 0
        decision = handle_permission_request(ev, config)
        if decision is not None:
            sys.stdout.write(json.dumps({"hookSpecificOutput": {
                "hookEventName": "PermissionRequest", "decision": decision}}))
            sys.stdout.flush()
    except Exception:
        log_error(traceback.format_exc())
    return 0


# --- setup --------------------------------------------------------------------------------
SNIPPET = """{"permissions": {"deny": ["Edit(~/.local/state/session-cards/**)", "Edit(~/.config/session-cards/**)"]},
 "hooks": {
  "PermissionRequest": [{"matcher": "*", "hooks": [{"type": "command", "command": "<cli> hook", "timeout": 3000}]}],
  "PostToolUse": [{"matcher": "AskUserQuestion", "hooks": [{"type": "command", "command": "<cli> hook", "timeout": 10}]}],
  "Stop": [{"hooks": [{"type": "command", "command": "<cli> hook", "timeout": 10}]}],
  "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "<cli> hook", "timeout": 10}]}],
  "SessionStart": [{"matcher": "startup|resume|clear|compact|fork", "hooks": [{"type": "command", "command": "<cli> hook", "timeout": 10}]}]
}}"""


def setup(args: list[str]) -> int:
    from cards_broker import TelegramError, api, write_text

    yes = "--yes" in args
    if yes and not (store.test_mode() and os.environ.get("CARDS_API_BASE")):
        print("setup: --yes is for tests only (needs CARDS_API_BASE)", file=sys.stderr)
        return 1
    cfg = store.read_raw_config() or {}
    token = store.read_token(cfg)
    if not token:
        print(f"setup: no valid TELEGRAM_BOT_TOKEN in {store.token_file(cfg)}\n"
              f"Create a bot with @BotFather and put the line TELEGRAM_BOT_TOKEN=<token> in that file "
              f"(mode 0600).", file=sys.stderr)
        return 1
    store.ensure_dir(store.STATE_DIR)
    fd = os.open(store.path("broker.lock"), os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        pid = Path(store.path("broker.lock")).read_text().strip() or "?"
        print(f"setup: a broker is running (pid {pid}); try again once it exits", file=sys.stderr)
        return 1
    try:
        bot = api(token, "getMe", {})
    except TelegramError as e:
        print(f"setup: the token was refused by Telegram ({e.error_code} {e.description})", file=sys.stderr)
        return 1

    code = (os.environ.get("CARDS_SETUP_CODE") if store.test_mode() else None) or f"{secrets.randbelow(10**6):06d}"
    if yes:
        print(f"Send any private message to @{bot.get('username')}.", flush=True)
    else:
        print(f"Open a private chat with @{bot.get('username')}, send /start, then send this code: {code}",
              flush=True)
    offset_file = store.path("offset")
    try:
        offset = int(offset_file.read_text())
    except (OSError, ValueError):
        offset = 0
    deadline = time.time() + 600
    chat_id = None
    while chat_id is None and time.time() < deadline:
        updates = api(token, "getUpdates", {"offset": offset, "timeout": 25, "allowed_updates": ["message"]}, 35)
        for upd in updates:
            offset = max(offset, upd["update_id"] + 1)
            msg = upd.get("message") or {}
            chat = msg.get("chat") or {}
            if chat_id is None and chat.get("type") == "private" and (yes or msg.get("text", "").strip() == code):
                chat_id = chat["id"]
        write_text(offset_file, str(offset))
    if chat_id is None:
        print("setup: no code arrived in 10 minutes", file=sys.stderr)
        return 1

    cfg["chat_id"] = chat_id
    cfg["enabled"] = True
    cfg.setdefault("wait_minutes", 30)
    store.write_json(store.CONFIG_PATH, cfg)
    print(f"Chat {chat_id} confirmed. Config written to {store.CONFIG_PATH}.")
    print("Add this to the settings.json that should send cards:\n")
    print(SNIPPET.replace("<cli>", CLI))
    return 0


def main(argv: list[str]) -> int:
    cmd = argv[1] if len(argv) > 1 else ""
    if cmd == "hook":
        return hook()
    if cmd == "setup":
        return setup(argv[2:])
    print("usage: session-cards hook | setup [--yes]", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
