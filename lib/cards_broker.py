"""The broker: the only program that talks to Telegram. At most one runs; any waiting hook starts it.

Outbox thread: sends the cards of new requests and closes the cards of closed ones.
Inbox thread: long-polls getUpdates and turns taps into signed answer files.
It exits once no request has been pending for CARDS_IDLE_SECONDS.
"""
import fcntl
import http.client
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
MAX_BACKOFF = 30
CLOSE_RETRY_SECONDS = 600  # how long a close is retried while Telegram is down


def refused(e: "TelegramError") -> bool:
    """A 4xx other than 429: Telegram will refuse the same call again, so it is not retried."""
    return 400 <= e.error_code < 500 and e.error_code != 429


class TelegramError(Exception):
    def __init__(self, error_code: int, description: str, retry_after: int | None = None):
        super().__init__(f"{error_code} {description}")
        self.error_code, self.description, self.retry_after = error_code, description, retry_after


def api(token: str, method: str, params: dict, timeout: float = 35) -> dict:
    req = urllib.request.Request(f"{store.api_base()}/bot{token}/{method}",
                                 data=json.dumps(params).encode(),
                                 headers={"Content-Type": "application/json"})
    code = 0
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = json.loads(resp.read())
    except urllib.error.HTTPError as e:
        code = e.code
        try:
            body = json.loads(e.read())
        except (ValueError, OSError, http.client.HTTPException):
            raise TelegramError(e.code, str(e.reason)) from None
    except (urllib.error.URLError, OSError, ValueError, http.client.HTTPException) as e:
        raise TelegramError(0, type(e).__name__) from None  # never str(e): it can hold the URL
    if not isinstance(body, dict):
        raise TelegramError(code, "malformed reply")
    if not body.get("ok"):
        raise TelegramError(body.get("error_code", code), body.get("description", ""),
                            (body.get("parameters") or {}).get("retry_after"))
    if "result" not in body:
        raise TelegramError(0, "malformed reply")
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

    def any_open(self) -> bool:
        return any(not store.path("closed", f.name).exists() for f in store.path("requests").glob("r-*.json"))

    def call(self, method: str, params: dict, timeout: float = 35, needed=None) -> dict:
        """The §5 error rules. 429: wait `retry_after`, retry. Other 4xx: log, raise. 5xx or network:
        retry after 1, 2, 4 … 30 s while `needed()` (default: a request is open), else raise."""
        delay = 1
        while True:
            try:
                return api(self.token, method, params, timeout)
            except TelegramError as e:
                log(f"{method}: {e}")
                if refused(e):
                    raise
                if e.error_code == 429:
                    wait = e.retry_after or 1
                elif (needed or self.any_open)():
                    wait, delay = delay, min(delay * 2, MAX_BACKOFF)
                else:
                    raise
                if self.stop.wait(wait):
                    raise

    # --- outbox --------------------------------------------------------------------------
    def send_cards(self, rid: str, req: dict) -> None:
        sent = {"message_ids": [], "values": [None] * len(req["cards"]),
                "ticks": [[] for _ in req["cards"]], "error": None}

        def still_open() -> bool:
            return (store.path("requests", f"{rid}.json").exists()
                    and not store.path("closed", f"{rid}.json").exists())

        try:
            for i, card in enumerate(req["cards"]):
                time.sleep(max(0.0, self.last_send + SEND_GAP - time.monotonic()))
                try:
                    msg = self.call("sendMessage", {"chat_id": self.chat_id, "text": card["text"],
                                                    "reply_markup": {"inline_keyboard": keyboard(rid, i, card)}},
                                    needed=still_open)
                except TelegramError as e:
                    if refused(e):
                        sent["error"] = str(e)  # FR-33: not sent again; the request runs to its deadline
                    break  # else closed while Telegram was down: record what was sent, so it is closed too
                finally:
                    self.last_send = time.monotonic()
                sent["message_ids"].append(msg["message_id"])
        finally:  # whatever happens, never send this request's cards twice
            store.write_json(store.path("sent", f"{rid}.json"), sent)

    def outcome(self, rid: str, req: dict, reason: str, i: int) -> str:
        if reason == "phone":
            ans = store.read_json(store.path("answers", f"{rid}.json")) or {}
            value = (ans.get("values") or [""] * (i + 1))[i]
            value = ", ".join(value) if isinstance(value, list) else str(value)
            cut = value[:200]  # Telegram counts UTF-16 units; the card leaves room for 200 of them
            while len(cut.encode("utf-16-le")) > 400:
                cut = cut[:-1]
            return "Answered: " + (cut if cut == value else cut + "…")
        if reason == "timeout":
            return f"No answer after {self.config['wait_minutes']} min."
        return {"desk": "Answered at the desk", "session-ended": "Session ended",
                "error": "Closed: the hook failed; answer at the desk"}.get(reason, reason)

    def close_card(self, mid: int, text: str) -> bool:
        """False when Telegram is down, so the close is tried again on a later pass."""
        params = {"chat_id": self.chat_id, "message_id": mid, "text": text,
                  "reply_markup": {"inline_keyboard": []}}
        try:
            self.call("editMessageText", params)
        except TelegramError as e:
            if not refused(e):
                return False
            if e.error_code != 400:
                return True  # 401/403: refused for good, so retrying cannot help
            # a refused edit must not leave live buttons on a closed card; tried once, since a card
            # the user deleted refuses this too and the request must still close
            try:
                api(self.token, "editMessageReplyMarkup", {"chat_id": self.chat_id, "message_id": mid,
                                                           "reply_markup": {"inline_keyboard": []}})
            except TelegramError as e2:
                log(f"editMessageReplyMarkup: {e2}")
        return True

    def close_cards(self, rid: str, req: dict, reason: str) -> None:
        sent_path = store.path("sent", f"{rid}.json")
        sent = store.read_json(sent_path) or {}
        done = sent.setdefault("closed_ids", [])
        for i, mid in enumerate(sent.get("message_ids", [])):
            if mid in done:
                continue
            if self.close_card(mid, req["cards"][i]["text"] + "\n\n" + self.outcome(rid, req, reason, i)):
                done.append(mid)
            elif time.time() - store.path("closed", f"{rid}.json").stat().st_mtime < CLOSE_RETRY_SECONDS:
                store.write_json(sent_path, sent)  # Telegram down: keep the files, retry next pass
                return
            # past the bound: give up; the buttons stay, and a tap on them gets "This card is closed."
        for d in ("requests", "closed", "answers", "sent"):  # requests/ first: it is what marks a request
            store.path(d, f"{rid}.json").unlink(missing_ok=True)

    def outbox_pass(self) -> bool:
        """One pass. Returns True while any request is pending."""
        pending = False
        for f in sorted(store.path("requests").glob("r-*.json")):
            rid = f.stem
            req = store.read_json(f)
            if req is None:
                continue
            closed_path = store.path("closed", f"{rid}.json")
            closed = store.read_json(closed_path)
            if closed is None and not store.alive(req.get("hook_pid"), req.get("hook_start")):
                # re-read: the hook may have closed it just before it exited
                closed = store.read_json(closed_path) or {"reason": "session-ended"}
                if not closed_path.exists():  # the hook is gone, so the broker writes it; any_open() then
                    store.write_json(closed_path, closed)  # stops counting this request (FR-25)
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
    def record(self, rid: str, req: dict, sent: dict) -> None:
        """Save progress; once every card has a value, write the signed answer. Caller holds the lock."""
        store.write_json(store.path("sent", f"{rid}.json"), sent)
        store.write_json(store.path("sessions", req["mode_key"], "attended.json"), {"at": time.time()})
        if all(v is not None for v in sent["values"]):
            store.write_json(store.path("answers", f"{rid}.json"), {
                "values": sent["values"], "at": time.time(),
                "sig": store.sign(self.token, rid, sent["values"])})

    def handle_tap(self, cq: dict) -> None:
        rid, _, rest = cq.get("data", "").partition(":")
        idx, _, key = rest.partition(":")
        req = store.read_json(store.path("requests", f"{rid}.json")) if rid.startswith("r-") else None
        with self.lock:
            sent = store.read_json(store.path("sent", f"{rid}.json"))
            open_ = (req is not None and sent is not None and idx.isdigit() and int(idx) < len(req["cards"])
                     and not store.path("closed", f"{rid}.json").exists()
                     and not (cq.get("message") or {}).get("date") == 0)
            card = req["cards"][int(idx)] if open_ else None
            keys = [b["key"] for b in card["buttons"]] + (["done"] if card["mode"] == "multi" else []) if card else []
            if key not in keys:
                self.call("answerCallbackQuery", {"callback_query_id": cq["id"], "text": "This card is closed."})
                return
            i = int(idx)
            if card["mode"] == "multi":
                ticks = sent["ticks"][i]
                if key == "done":
                    if not ticks:
                        self.call("answerCallbackQuery", {"callback_query_id": cq["id"],
                                                          "text": "Tick at least one option, or reply with text."})
                        return
                    sent["values"][i] = [b["value"] for b in card["buttons"] if b["key"] in ticks]  # option order
                else:
                    ticks.remove(key) if key in ticks else ticks.append(key)
            else:
                sent["values"][i] = next(b["value"] for b in card["buttons"] if b["key"] == key)
            self.record(rid, req, sent)
            try:  # best effort: a query too old to answer must not stop the redraw
                self.call("answerCallbackQuery", {"callback_query_id": cq["id"]})
            except TelegramError:
                pass  # call() has logged it
            if card["mode"] == "multi" and key != "done":
                self.call("editMessageReplyMarkup", {
                    "chat_id": self.chat_id, "message_id": sent["message_ids"][i],
                    "reply_markup": {"inline_keyboard": keyboard(rid, i, card, sent["ticks"][i])}})

    def open_card(self, message_id: int) -> tuple | None:
        """(rid, req, sent, card index) of the open card sent as `message_id`."""
        for f in store.path("sent").glob("r-*.json"):
            sent = store.read_json(f)
            if sent and message_id in sent["message_ids"] and not store.path("closed", f.name).exists():
                req = store.read_json(store.path("requests", f.name))
                if req:
                    return f.stem, req, sent, sent["message_ids"].index(message_id)
        return None

    def handle_message(self, msg: dict) -> None:
        target = (msg.get("reply_to_message") or {}).get("message_id")
        with self.lock:
            found = self.open_card(target) if target and msg.get("text") else None
            if found and found[1]["cards"][found[3]].get("accepts_text"):
                rid, req, sent, i = found
                sent["values"][i] = msg["text"]
                self.record(rid, req, sent)
                return
            self.call("sendMessage", {"chat_id": self.chat_id, "text": "Reply to a card to answer it."})

    def from_owner(self, upd: dict) -> dict | None:
        """The update's tap or message when it comes from the configured chat and sender, else None."""
        cq = upd.get("callback_query")
        if cq:
            chat = ((cq.get("message") or {}).get("chat") or {}).get("id")
            return cq if (cq.get("from") or {}).get("id") == self.chat_id == chat else None
        msg = upd.get("message")
        if msg:
            chat = (msg.get("chat") or {}).get("id")
            return msg if (msg.get("from") or {}).get("id") == self.chat_id == chat else None
        return None

    def inbox(self) -> None:
        offset_file = store.path("offset")
        try:
            offset = int(offset_file.read_text())
        except (OSError, ValueError):
            offset = 0
        delay = 1
        while not self.stop.is_set():
            try:
                updates = api(self.token, "getUpdates", {
                    "offset": offset, "timeout": 25, "allowed_updates": ["message", "callback_query"]}, 35)
                if not isinstance(updates, list):
                    raise TelegramError(0, "malformed reply")
                delay = 1
            except TelegramError as e:
                log(f"getUpdates: {e}")
                if e.error_code == 429:
                    self.stop.wait(e.retry_after or 1)
                else:  # until the broker goes idle
                    self.stop.wait(delay)
                    delay = min(delay * 2, MAX_BACKOFF)
                continue
            except Exception as e:  # anything else: back off the same way, never let the thread die
                log(f"getUpdates: {type(e).__name__}")
                self.stop.wait(delay)
                delay = min(delay * 2, MAX_BACKOFF)
                continue
            try:
                for upd in updates:
                    try:
                        item = self.from_owner(upd)
                        if item and "callback_query" in upd:
                            self.handle_tap(item)
                        elif item:
                            self.handle_message(item)
                    except Exception as e:
                        log(f"update {upd.get('update_id')}: {type(e).__name__}: {e}")
                    offset = max(offset, int(upd.get("update_id", -1)) + 1)
                    write_text(offset_file, str(offset))  # per update: a restart must not replay a tick
                store.write_json(store.path("polled.json"), {"at": time.time()})
            except Exception as e:  # never let the inbox thread die quietly
                log(f"inbox: {type(e).__name__}: {e}")
                self.stop.wait(1)


def keyboard(rid: str, i: int, card: dict, ticks: list | tuple = ()) -> list:
    """Card i's inline keyboard: one button per row; a multi card shows ☐/☑ and a Done row."""
    data = f"{rid}:{i}:"
    if card["mode"] != "multi":
        return [[{"text": b["text"], "callback_data": data + b["key"]}] for b in card["buttons"]]
    return ([[{"text": ("☑ " if b["key"] in ticks else "☐ ") + b["text"], "callback_data": data + b["key"]}]
             for b in card["buttons"]] + [[{"text": "Done", "callback_data": data + "done"}]])


def write_text(path, text: str) -> None:
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.replace(tmp, path)


def trim_log(path, keep: int = 1 << 20) -> None:
    """Keep the last `keep` bytes, in place: the broker's own stdout and stderr are already open on
    broker.log, and replacing the file would send this run's log to a deleted inode."""
    try:
        with open(path, "r+b") as f:
            if os.fstat(f.fileno()).st_size > keep:
                f.seek(-keep, os.SEEK_END)
                data = f.read()
                f.seek(0)
                f.write(data)
                f.truncate()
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
