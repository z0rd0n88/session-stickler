"""Sanity test of the spec's own_cli_call algorithm (not shipped code)."""
import shlex

CLI = "/home/me/session-stickler/bin/session-cards"


def own_cli_call(command: str) -> bool:
    if any(c in command for c in "`$\\#\n\r"):
        return False
    lex = shlex.shlex(command, posix=True, punctuation_chars=True)
    lex.whitespace_split = True
    lex.commenters = ""
    try:
        tokens = list(lex)
    except ValueError:
        return False
    if any(t and all(ch in "();<>|&" for ch in t) for t in tokens):
        return False
    return len(tokens) >= 2 and tokens[0] == CLI and tokens[1] in ("decided", "decisions")


good = [
    f'{CLI} decided d-1a2b3c4d "Red" "matches the logo; safest"',
    f"{CLI} decisions --unreviewed",
    f'{CLI} decided d-1a2b3c4d Red "it is (probably) fine & dandy"',
]
bad = [
    f'{CLI} decided d-1 "Red" "why" && rm -rf x',
    f'{CLI} decided d-1 "Red" "why"#;rm -rf x',
    f'{CLI} decided d-1 "Red" why#;rm -rf x',
    f"{CLI} decisions; ls",
    f"{CLI} decisions;ls",
    f"{CLI} decided d-1 $(cat f) x",
    f"{CLI} decided d-1 `id` x",
    f"{CLI} decisions > out",
    f"{CLI} decisions|sh",
    f"FOO=1 {CLI} decisions",
    f"/tmp/evil/bin/session-cards decisions",
    f"{CLI} setup --yes",
    f"{CLI} hook",
    f"{CLI} attend",
    f"{CLI} dismiss d-1a2b3c4d",
    f"{CLI} decisions\nrm -rf x",
    f"sudo {CLI} decisions",
    f'{CLI} decided d-1 "unterminated',
    f"{CLI}",
]
def refused_decided(command: str) -> bool:
    """A `decided` call refused only for a forbidden character: gets the "rewrite it" message."""
    if own_cli_call(command):
        return False
    softened = command
    for ch in "`$\\#":
        softened = softened.replace(ch, "_")
    return own_cli_call(softened) and softened.split()[1] == "decided"


rewrite = [
    f'{CLI} decided d-1 "Red" "saves about $5 a month"',
    f'{CLI} decided d-1 "Red" "matches issue #12"',
    f'{CLI} decided d-1 "Use `ruff`" "it is installed"',
]
logged = [
    f'{CLI} decided d-1 "Red" "why" && rm -rf x',
    f'{CLI} decided d-1 "Red" "why"#;rm -rf x',
    f"{CLI} decided d-1 $(rm -rf x) y",
    f"{CLI} decisions; ls",
    f"{CLI} attend",
    f"{CLI} setup --yes",
    f'{CLI} decided d-1 "Red" "two\nlines"',
]
for c in rewrite:
    assert refused_decided(c), c
for c in logged + good:
    assert not refused_decided(c), c
for c in good:
    assert own_cli_call(c), c
for c in bad:
    assert not own_cli_call(c), c
print("ok", len(good), "allowed,", len(bad), "refused")
