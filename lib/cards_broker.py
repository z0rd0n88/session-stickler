"""The broker: the only program that talks to Telegram. At most one runs; any waiting hook starts it.

Outbox thread: sends the cards of new requests and closes the cards of closed ones.
Inbox thread: long-polls getUpdates and turns taps into signed answer files.
It exits once no request has been pending for CARDS_IDLE_SECONDS.
"""
import fcntl
import json
import os
import sys
import threading
import time
import urllib.error
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cards_store as store  # noqa: E402

SEND_GAP = 1.05  # NFR-3: at most one message per 1.05 s
RETRY_DELAY = 2  # ponytail: fixed retry for every error; Phase 3 adds 429/4xx/5xx rules


class TelegramError(Exception):
    def __init__(self, error_code: int, description: str, retry_after: int | None = None):
        super().__init__(f"{error_code} {description}")
        self.error_code, self.description, self.retry_after = error_code, description, retry_after


def api(token: str, method: str, params: dict, timeout: float = 35) -> dict:
    req = urllib.request.Request(f"{store.api_base()}/bot{token}/{method}",
                                 data=json.dumps(params).encode(),
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = json.loads(resp.read())
    except urllib.error.HTTPError as e:
        try:
            body = json.loads(e.read())
        except ValueError:
            raise TelegramError(e.code, e.reason) from None
    except (urllib.error.URLError, OSError, ValueError) as e:
        raise TelegramError(0, type(e).__name__) from None  # never str(e): it can hold the URL
    if not body.get("ok"):
        raise TelegramError(body.get("error_code", 0), body.get("description", ""),
                            (body.get("parameters") or {}).get("retry_after"))
    return body["result"]


def log(msg: str) -> None:
    print(time.strftime("%Y-%m-%d %H:%M:%S"), msg, flush=True)


class Broker:
    def __init__(self, token: str, config: dict):
        self.token, self.config = token, config
        self.chat_id = config["chat_id"]
        self.lock = threading.Lock()  # one Telegram write path at a time, and sent/ files
        self.last_send = 0.0
        self.stop = threading.Event()

    def call(self, method: str, params: dict, timeout: float = 35) -> dict:
        while True:
            try:
                return api(self.token, method, params, timeout)
            except TelegramError as e:
                log(f"{method}: {e}")
                if self.stop.wait(RETRY_DELAY):
                    raise

    # --- outbox --------------------------------------------------------------------------
    def send_cards(self, rid: str, req: dict) -> None:
        sent = {"message_ids": [], "values": [None] * len(req["cards"]),
                "ticks": [[] for _ in req["cards"]], "error": None}
        for i, card in enumerate(req["cards"]):
            time.sleep(max(0.0, self.last_send + SEND_GAP - time.monotonic()))
            keyboard = [[{"text": b["text"], "callback_data": f"{rid}:{i}:{b['key']}"}]
                        for b in card["buttons"]]
            msg = self.call("sendMessage", {"chat_id": self.chat_id, "text": card["text"],
                                            "reply_markup": {"inline_keyboard": keyboard}})
            self.last_send = time.monotonic()
            sent["message_ids"].append(msg["message_id"])
        store.write_json(store.path("sent", f"{rid}.json"), sent)

    def outcome(self, rid: str, req: dict, reason: str, i: int) -> str:
        if reason == "phone":
            ans = store.read_json(store.path("answers", f"{rid}.json")) or {}
            value = str((ans.get("values") or [""] * (i + 1))[i])
            return "Answered: " + (value if len(value) <= 200 else value[:200] + "…")
        if reason == "timeout":
            return f"No answer after {self.config['wait_minutes']} min."
        return {"desk": "Answered at the desk", "session-ended": "Session ended"}.get(reason, reason)

    def close_cards(self, rid: str, req: dict, reason: str) -> None:
        sent = store.read_json(store.path("sent", f"{rid}.json")) or {}
        for i, mid in enumerate(sent.get("message_ids", [])):
            text = req["cards"][i]["text"] + "\n\n" + self.outcome(rid, req, reason, i)
            self.call("editMessageText", {"chat_id": self.chat_id, "message_id": mid, "text": text,
                                          "reply_markup": {"inline_keyboard": []}})
        for d in ("closed", "answers", "sent", "requests"):
            store.path(d, f"{rid}.json").unlink(missing_ok=True)

    def outbox_pass(self) -> bool:
        """One pass. Returns True while any request is pending."""
        pending = False
        for f in sorted(store.path("requests").glob("r-*.json")):
            rid = f.stem
            req = store.read_json(f)
            if req is None:
                continue
            closed = store.read_json(store.path("closed", f"{rid}.json"))
            if closed is None and not store.alive(req.get("hook_pid"), req.get("hook_start")):
                closed = {"reason": "session-ended"}
            with self.lock:
                if closed is not None:
                    self.close_cards(rid, req, closed["reason"])
                    continue
                pending = True
                if not store.path("sent", f"{rid}.json").exists():
                    self.send_cards(rid, req)
        return pending

    def outbox(self) -> None:
        idle_for = float(os.environ.get("CARDS_IDLE_SECONDS", 60))
        idle_since = time.monotonic()
        while not self.stop.is_set():
            try:
                if self.outbox_pass():
                    idle_since = time.monotonic()
            except Exception as e:  # keep the broker up; the next pass retries
                log(f"outbox: {type(e).__name__}: {e}")
            if time.monotonic() - idle_since >= idle_for:
                self.stop.set()
            self.stop.wait(0.5)

    # --- inbox ---------------------------------------------------------------------------
    def handle_tap(self, cq: dict) -> None:
        rid, _, rest = cq.get("data", "").partition(":")
        idx, _, key = rest.partition(":")
        req = store.read_json(store.path("requests", f"{rid}.json")) if rid.startswith("r-") else None
        with self.lock:
            sent = store.read_json(store.path("sent", f"{rid}.json"))
            open_ = (req is not None and sent is not None and idx.isdigit() and int(idx) < len(req["cards"])
                     and not store.path("closed", f"{rid}.json").exists()
                     and not (cq.get("message") or {}).get("date") == 0)
            button = next((b for b in req["cards"][int(idx)]["buttons"] if b["key"] == key), None) if open_ else None
            if button is None:
                self.call("answerCallbackQuery", {"callback_query_id": cq["id"], "text": "This card is closed."})
                return
            sent["values"][int(idx)] = button["value"]
            store.write_json(store.path("sent", f"{rid}.json"), sent)
            store.write_json(store.path("sessions", req["mode_key"], "attended.json"), {"at": time.time()})
            self.call("answerCallbackQuery", {"callback_query_id": cq["id"]})
            if all(v is not None for v in sent["values"]):
                store.write_json(store.path("answers", f"{rid}.json"), {
                    "values": sent["values"], "at": time.time(),
                    "sig": store.sign(self.token, rid, sent["values"])})

    def from_owner(self, upd: dict) -> dict | None:
        cq = upd.get("callback_query")
        if cq:
            chat = ((cq.get("message") or {}).get("chat") or {}).get("id")
            return cq if (cq.get("from") or {}).get("id") == self.chat_id == chat else None
        return None  # ponytail: text messages are ignored until Phase 2 adds typed replies

    def inbox(self) -> None:
        offset_file = store.path("offset")
        try:
            offset = int(offset_file.read_text())
        except (OSError, ValueError):
            offset = 0
        while not self.stop.is_set():
            try:
                updates = api(self.token, "getUpdates", {
                    "offset": offset, "timeout": 25, "allowed_updates": ["message", "callback_query"]}, 35)
            except TelegramError as e:
                log(f"getUpdates: {e}")
                self.stop.wait(RETRY_DELAY)
                continue
            try:
                for upd in updates:
                    try:
                        cq = self.from_owner(upd)
                        if cq:
                            self.handle_tap(cq)
                    except Exception as e:
                        log(f"update {upd.get('update_id')}: {type(e).__name__}: {e}")
                    offset = max(offset, int(upd.get("update_id", -1)) + 1)
                write_text(offset_file, str(offset))
                store.write_json(store.path("polled.json"), {"at": time.time()})
            except Exception as e:  # never let the inbox thread die quietly
                log(f"inbox: {type(e).__name__}: {e}")
                self.stop.wait(RETRY_DELAY)


def write_text(path, text: str) -> None:
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.replace(tmp, path)


def trim_log(path, keep: int = 1 << 20) -> None:
    try:
        if path.stat().st_size > keep:
            data = path.read_bytes()[-keep:]
            write_text(path, data.decode(errors="replace"))
    except OSError:
        pass


def main() -> int:
    store.ensure_dir(store.STATE_DIR)
    fd = os.open(store.path("broker.lock"), os.O_RDWR | os.O_CREAT, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return 0
    os.ftruncate(fd, 0)
    os.write(fd, str(os.getpid()).encode())
    for name in ("broker.log", "hook-errors.log"):
        trim_log(store.path(name))
    config = store.load_config()
    token = store.read_token(config) if config else None
    if not token:
        log("no config or token; exiting")
        return 0
    for d in ("requests", "sent", "answers", "closed", "sessions"):
        store.ensure_dir(store.path(d))
    broker = Broker(token, config)
    threading.Thread(target=broker.inbox, daemon=True).start()
    log(f"broker {os.getpid()} up")
    broker.outbox()
    log("idle; exiting")
    return 0


if __name__ == "__main__":
    sys.exit(main())
