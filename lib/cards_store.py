"""Shared state for phone decision cards: paths, config, atomic JSON, ids, answer signing.

The hook and the broker meet only in STATE_DIR. Every file there is written whole to a
temp name and renamed, mode 0600, in directories of mode 0700.
"""
import hashlib
import hmac
import json
import os
import re
import secrets
from pathlib import Path

_HOME = Path.home()
STATE_DIR = Path(os.environ.get("CARDS_STATE_DIR")
                 or Path(os.environ.get("XDG_STATE_HOME") or _HOME / ".local/state") / "session-cards")
CONFIG_PATH = Path(os.environ.get("CARDS_CONFIG") or _HOME / ".config/session-cards/config.json")
DEFAULT_TOKEN_FILE = str(_HOME / ".config/secrets/telegram.env")


def test_mode() -> bool:
    """CARDS_API_BASE and CARDS_SETUP_CODE count only beside CARDS_STATE_DIR (tests)."""
    return bool(os.environ.get("CARDS_STATE_DIR"))


def api_base() -> str:
    if test_mode() and os.environ.get("CARDS_API_BASE"):
        return os.environ["CARDS_API_BASE"].rstrip("/")
    return "https://api.telegram.org"


def read_raw_config() -> dict | None:
    try:
        cfg = json.loads(CONFIG_PATH.read_text())
    except (OSError, ValueError):
        return None
    return cfg if isinstance(cfg, dict) else None


def load_config() -> dict | None:
    """The config, clamped, or None when cards are off or not set up."""
    if os.environ.get("SESSION_CARDS") == "off":
        return None
    cfg = read_raw_config()
    if cfg is None or cfg.get("enabled", True) is False:
        return None
    if not isinstance(cfg.get("chat_id"), int) or isinstance(cfg.get("chat_id"), bool):
        return None
    if read_token(cfg) is None:
        return None
    try:
        cfg["wait_minutes"] = min(45, max(1, int(cfg.get("wait_minutes", 30))))
        delay = min(120, max(0, int(cfg.get("card_delay_seconds", 30))))
    except (TypeError, ValueError, OverflowError):  # OverflowError: JSON's 1e999 or Infinity
        return None
    if delay >= wait_seconds(cfg):
        delay = wait_seconds(cfg) // 2
    cfg["card_delay_seconds"] = delay
    return cfg


def wait_seconds(config: dict) -> int:
    override = os.environ.get("CARDS_WAIT_SECONDS")
    if override:
        return int(override)
    return int(config["wait_minutes"]) * 60


def token_file(config: dict) -> Path:
    return Path(os.path.expanduser(config.get("token_file") or DEFAULT_TOKEN_FILE))


def read_token(config: dict) -> str | None:
    try:
        lines = token_file(config).read_text().splitlines()
    except OSError:
        return None
    for line in lines:
        key, sep, value = line.partition("=")
        key = key.strip().removeprefix("export ").strip()
        if sep and key == "TELEGRAM_BOT_TOKEN":
            value = value.strip().strip("'\"").strip()
            # anything else (a comment, a space) would land in the URL, and urllib's error quotes it
            return value if re.fullmatch(r"\d+:[A-Za-z0-9_-]+", value) else None
    return None


def sign(token: str, request_id: str, values: list) -> str:
    msg = request_id + "\n" + json.dumps(values, sort_keys=True, separators=(",", ":"))
    return hmac.new(token.encode(), msg.encode(), hashlib.sha256).hexdigest()


def sig_ok(token: str, request_id: str, values: list, sig) -> bool:
    return isinstance(sig, str) and hmac.compare_digest(sign(token, request_id, values), sig)


def ensure_dir(path: Path) -> None:
    for p in reversed([path, *path.parents]):  # every level it creates is 0700, not just the last
        if not p.exists():
            p.mkdir(mode=0o700, exist_ok=True)
            os.chmod(p, 0o700)
    os.chmod(path, 0o700)


def write_json(path: Path, obj: dict) -> None:
    ensure_dir(path.parent)
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        json.dump(obj, f)
    os.replace(tmp, path)


def read_json(path: Path) -> dict | None:
    try:
        obj = json.loads(Path(path).read_text())
    except (OSError, ValueError):
        return None
    return obj if isinstance(obj, dict) else None


def append_line(path: Path, line: str) -> None:
    ensure_dir(path.parent)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    with os.fdopen(fd, "a") as f:
        f.write(line.rstrip("\n") + "\n")


def new_id(prefix: str) -> str:
    return f"{prefix}-{secrets.token_hex(4)}"


def proc_start(pid: int) -> str | None:
    """Field 22 of /proc/<pid>/stat: the pid-reuse guard."""
    try:
        stat = Path(f"/proc/{pid}/stat").read_text()
    except OSError:
        return None
    return stat.rsplit(") ", 1)[1].split()[19]


def alive(pid, start) -> bool:
    return pid is not None and proc_start(pid) == start


def path(*parts: str) -> Path:
    return STATE_DIR.joinpath(*parts)
