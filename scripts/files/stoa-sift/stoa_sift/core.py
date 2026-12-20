"""Rules, the plan they make, and moving files so that it can be undone.

A rule: when a file directly inside `folder` meets every condition, rename it
and/or move it. The first enabled rule that fits a file wins. Everything that
runs goes through plan(), the same function the preview shows.

Promises, each with a test in tests/stoa_sift_test.py:
  * never overwrites: a taken name becomes "name (2)";
  * never touches folders, links, hidden files, downloads still in progress,
    or a file changed in the last few seconds;
  * every move is written to the journal before it happens, so undo works
    even after a crash.
"""

from __future__ import annotations

import errno
import fcntl
import fnmatch
import json
import os
import re
import shutil
import time
import uuid
from contextlib import contextmanager
from dataclasses import asdict, dataclass, field
from pathlib import Path

PARTIAL = (".part", ".partial", ".crdownload", ".tmp", ".download", ".aria2", ".!qb", ".opdownload")
SETTLE = 10          # seconds without a change before a file counts as finished

TYPES = {
    "image": "jpg jpeg png gif webp heic avif svg bmp tiff raw cr2 nef",
    "video": "mp4 mkv mov avi webm m4v",
    "audio": "mp3 flac ogg opus wav m4a",
    "document": "pdf doc docx odt rtf txt md epub",
    "spreadsheet": "xls xlsx ods csv",
    "presentation": "ppt pptx odp",
    "archive": "zip tar gz tgz bz2 xz zst 7z rar",
    "disk image": "iso img",
    "package": "deb rpm appimage flatpakref apk exe msi dmg",
}
TYPES = {k: set(v.split()) for k, v in TYPES.items()}


class RuleError(ValueError):
    """What is wrong with a rule, worded for the person who wrote it."""


@dataclass
class Rule:
    name: str
    folder: str
    types: list[str] = field(default_factory=list)       # kinds above, or extensions
    pattern: str = ""        # glob(s) on the name: "invoice*; *receipt*"
    older_days: int = 0      # unchanged for this long
    larger_mb: int = 0
    rename: str = ""         # template without the extension
    move_to: str = ""        # template; relative means inside `folder`
    enabled: bool = False
    id: str = field(default_factory=lambda: uuid.uuid4().hex[:8])

    def check(self) -> None:
        if not self.name.strip():
            raise RuleError("Give the rule a name")
        if not self.folder or not os.path.isabs(expand(self.folder)):
            raise RuleError("Choose the folder to watch")
        if os.path.realpath(expand(self.folder)) in ("/", os.path.realpath(os.path.expanduser("~"))):
            raise RuleError("Your whole home is too wide: choose a folder inside it")
        if not (self.types or self.pattern or self.older_days or self.larger_mb):
            raise RuleError("Add at least one condition, or the rule would take every file")
        if not (self.rename or self.move_to):
            raise RuleError("Say what to do: rename, move, or both")
        if "/" in self.rename:
            raise RuleError("A name cannot have “/”: use “Move to” for folders")
        for text in (self.rename, self.move_to):
            for word in re.findall(r"\{([^}]*)\}", text):
                if word not in FIELDS:
                    raise RuleError(f"{{{word}}} is not a field. Use: " + " ".join(f"{{{f}}}" for f in FIELDS))

    def sentence(self) -> str:
        """The rule as a person would say it."""
        what = " or ".join(self.types) if self.types else "any file"
        parts = [f"When {what} in {tilde(self.folder)}"]
        if self.pattern:
            parts.append(f"is named like {self.pattern}")
        if self.larger_mb:
            parts.append(f"is over {self.larger_mb} MB")
        if self.older_days:
            parts.append(f"has not changed for {self.older_days} days")
        then = []
        if self.rename:
            then.append(f"rename it to {self.rename}")
        if self.move_to:
            then.append(f"move it to {tilde(self.move_to)}")
        return parts[0] + (" " + " and ".join(parts[1:]) if parts[1:] else "") + ": " + " and ".join(then) + "."


FIELDS = ("name", "ext", "type", "year", "month", "day", "date")


def expand(path: str) -> str:
    return os.path.normpath(os.path.expanduser(path)) if path else ""


def tilde(path: str) -> str:
    home = os.path.expanduser("~")
    return "~" + path[len(home):] if path == home or path.startswith(home + "/") else path


# ── Storage ───────────────────────────────────────────────────────────


def _config() -> Path:
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "stoa" / "sift.json"


def _state() -> Path:
    return Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "stoa" / "sift"


def load() -> list[Rule]:
    try:
        data = json.loads(_config().read_text())
    except FileNotFoundError:
        return []
    known = Rule.__dataclass_fields__
    return [Rule(**{k: v for k, v in r.items() if k in known}) for r in data.get("rules", [])]


def save(rules: list[Rule]) -> None:
    f = _config()
    f.parent.mkdir(parents=True, exist_ok=True)
    tmp = f.with_suffix(".tmp")
    tmp.write_text(json.dumps({"rules": [asdict(r) for r in rules]}, indent=2, ensure_ascii=False) + "\n")
    tmp.replace(f)


@contextmanager
def _lock():
    """The watcher and the window may act at the same moment."""
    _state().mkdir(parents=True, exist_ok=True, mode=0o700)
    with open(_state() / "lock", "w") as f:
        fcntl.flock(f, fcntl.LOCK_EX)
        yield


# ── Deciding ──────────────────────────────────────────────────────────


@dataclass
class Step:
    source: str
    rule: Rule | None
    target: str = ""
    why_not: str = ""       # when no rule takes it


def kind_of(name: str) -> str:
    ext = os.path.splitext(name)[1].lower().lstrip(".")
    return next((k for k, exts in TYPES.items() if ext in exts), "file")


def mismatch(rule: Rule, name: str, st: os.stat_result, now: float) -> str:
    """Why the rule does not take this file; empty when it does."""
    ext = os.path.splitext(name)[1].lower().lstrip(".")
    if rule.types and not any(t == kind_of(name) or t.lower().lstrip(".") == ext for t in rule.types):
        return "not " + " or ".join(rule.types)
    globs = [g.strip().lower() for g in rule.pattern.split(";") if g.strip()]
    if globs and not any(fnmatch.fnmatchcase(name.lower(), g if set(g) & set("*?[") else f"*{g}*")
                         for g in globs):
        return f"name is not like {rule.pattern}"
    if rule.larger_mb and st.st_size <= rule.larger_mb * 1000 * 1000:
        return f"under {rule.larger_mb} MB"
    if rule.older_days and now - st.st_mtime < rule.older_days * 86400:
        return f"changed in the last {rule.older_days} days"
    return ""


def destination(rule: Rule, source: str, mtime: float) -> str:
    folder, name = os.path.split(source)
    stem, ext = os.path.splitext(name)
    if stem.endswith(".tar"):
        stem, ext = stem[:-4], ".tar" + ext
    t = time.localtime(mtime)
    values = {"name": stem, "ext": ext.lstrip(".").lower(), "type": kind_of(name),
              "year": f"{t.tm_year}", "month": f"{t.tm_mon:02}", "day": f"{t.tm_mday:02}",
              "date": time.strftime("%Y-%m-%d", t)}

    def fill(text: str) -> str:
        return re.sub(r"\{(\w+)\}", lambda m: values.get(m.group(1), m.group(0)), text)

    if rule.move_to:
        # Fields come from the file, so a name holding "../" must not steer
        # the folder: a file name cannot contain "/", and ".." alone is kept
        # out here.
        to = os.path.join(folder, expand(fill(rule.move_to)))
        folder = os.path.normpath(to)
    if rule.rename:
        stem = fill(rule.rename).strip().replace("/", "-").lstrip(".") or stem
    return os.path.join(folder, stem + ext)


def free_name(path: str, taken: set[str] = frozenset()) -> str:
    """`path`, or "name (2).ext" and so on when something is there."""
    if path not in taken and not os.path.lexists(path):
        return path
    folder, name = os.path.split(path)
    stem, ext = os.path.splitext(name)
    if stem.endswith(".tar"):
        stem, ext = stem[:-4], ".tar" + ext
    n = 2
    while (p := os.path.join(folder, f"{stem} ({n}){ext}")) in taken or os.path.lexists(p):
        n += 1
    return p


def plan(rules: list[Rule], folder: str, now: float | None = None) -> list[Step]:
    """What these rules would do to the files in `folder`, in name order."""
    now = now or time.time()
    folder = expand(folder)
    mine = [r for r in rules if expand(r.folder) == folder]
    steps, taken = [], set()
    try:
        entries = sorted(os.scandir(folder), key=lambda e: e.name.lower())
    except OSError:
        return []
    names = {e.name for e in entries}
    for e in entries:
        if e.name.startswith(".") or not e.is_file(follow_symlinks=False):
            continue
        try:
            st = e.stat(follow_symlinks=False)
        except OSError:
            continue
        step = Step(e.path, None)
        steps.append(step)
        # Firefox keeps "x.pdf" (empty) next to "x.pdf.part" while it works.
        if e.name.lower().endswith(PARTIAL) or any(e.name + p in names for p in PARTIAL):
            step.why_not = "still downloading"
            continue
        if now - max(st.st_mtime, st.st_ctime) < SETTLE:
            step.why_not = "just changed"
            continue
        for r in mine:
            why = mismatch(r, e.name, st, now)
            if why:
                step.why_not = step.why_not or why
                continue
            target = destination(r, e.path, st.st_mtime)
            if target == e.path or _numbered(e.path, target):
                step.why_not = "already in place"
                break
            step.rule, step.why_not = r, ""
            step.target = free_name(target, taken)
            taken.add(step.target)
            break
    return steps


def _numbered(path: str, target: str) -> bool:
    """path is "x (2).pdf" for target "x.pdf": filed before, not again."""
    (d1, n1), (d2, n2) = os.path.split(path), os.path.split(target)
    (s1, e1), (s2, e2) = os.path.splitext(n1), os.path.splitext(n2)
    return d1 == d2 and e1 == e2 and re.fullmatch(re.escape(s2) + r" \(\d+\)", s1) is not None


# ── Doing and undoing ─────────────────────────────────────────────────


def _move(source: str, target: str) -> None:
    """Move without ever replacing an existing file."""
    try:
        os.link(source, target, follow_symlinks=False)   # fails if target exists, atomically
        os.unlink(source)
        return
    except FileExistsError:
        raise
    except OSError as e:
        if e.errno not in (errno.EXDEV, errno.EPERM, errno.EOPNOTSUPP, errno.ENOSYS, errno.EMLINK):
            raise
    # Another disk, or one without hard links (exFAT, rclone): claim the name
    # first, then copy over our own empty file.
    os.close(os.open(target, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
    try:
        shutil.copy2(source, target)
        if os.path.getsize(source) != os.path.getsize(target):
            raise OSError(errno.EIO, "the copy came out incomplete")
    except BaseException:
        os.unlink(target)
        raise
    os.unlink(source)


def _journal() -> Path:
    return _state() / "journal.jsonl"


def _log(entry: dict) -> None:
    with open(_journal(), "a") as f:
        f.write(json.dumps(entry, ensure_ascii=False) + "\n")
        f.flush()
        os.fsync(f.fileno())


def history(limit: int = 200) -> list[dict]:
    """Moves, newest first, each with "undone" and "failed"."""
    moves: dict[str, dict] = {}
    try:
        lines = _journal().read_text().splitlines()
    except OSError:
        return []
    for line in lines:
        try:
            e = json.loads(line)
        except ValueError:
            continue        # a line cut short by a crash
        if e.get("do") == "move":
            moves[e["id"]] = {**e, "undone": False, "failed": ""}
        elif e.get("id") in moves:
            if e["do"] == "undo":
                moves[e["id"]]["undone"] = True
                moves[e["id"]]["undone_at"] = e.get("at", 0)
            elif e["do"] == "failed":
                moves[e["id"]]["failed"] = e.get("why", "")
    return list(reversed(moves.values()))[:limit]


def run(steps: list[Step]) -> tuple[list[dict], list[str]]:
    """Carry out a plan. Returns (moves done, problems)."""
    done, problems = [], []
    with _lock():
        for s in steps:
            if s.rule is None:
                continue
            entry = {"do": "move", "id": uuid.uuid4().hex[:12], "at": time.time(),
                     "rule": s.rule.name, "from": s.source}
            for _ in range(5):
                entry["to"] = free_name(s.target)
                try:
                    os.makedirs(os.path.dirname(entry["to"]), exist_ok=True)
                    _log(entry)
                    _move(s.source, entry["to"])
                    done.append(entry)
                    break
                except FileExistsError:     # someone took the name just now
                    _log({"do": "failed", "id": entry["id"], "why": "name taken"})
                    entry["id"] = uuid.uuid4().hex[:12]
                except OSError as e:
                    _log({"do": "failed", "id": entry["id"], "why": e.strerror or str(e)})
                    problems.append(f"{os.path.basename(s.source)}: {e.strerror or e}")
                    break
    return done, problems


def undo(move_id: str) -> str:
    """Put a file back. Returns where it went; raises RuleError if it cannot."""
    with _lock():
        entry = next((m for m in history(10**9) if m["id"] == move_id), None)
        if entry is None or entry["undone"] or entry["failed"]:
            raise RuleError("Nothing to undo there")
        if not os.path.isfile(entry["to"]):
            raise RuleError(f"{tilde(entry['to'])} is not there any more")
        back = free_name(entry["from"])
        try:
            os.makedirs(os.path.dirname(back), exist_ok=True)
            _move(entry["to"], back)
        except OSError as e:
            raise RuleError(f"Could not move it back: {e.strerror or e}") from e
        _log({"do": "undo", "id": move_id, "at": time.time()})
        return back


def run_enabled() -> tuple[list[dict], list[str]]:
    rules = [r for r in load() if r.enabled]
    done, problems = [], []
    for folder in dict.fromkeys(expand(r.folder) for r in rules):
        # An undone file went back on purpose: leave it there. A later file
        # with the same name is another matter, and its ctime says so.
        undone = {m["from"]: m["undone_at"] for m in reversed(history(10**9)) if m["undone"]}
        steps = []
        for s in plan(rules, folder):
            try:
                kept = s.source in undone and os.lstat(s.source).st_ctime <= undone[s.source] + 2
            except OSError:
                continue
            if not kept:
                steps.append(s)
        d, p = run(steps)
        done += d
        problems += p
    return done, problems


def watch(every: float = 5.0) -> None:
    """Run the enabled rules when a watched folder changes. Looks at the
    folder's mtime instead of inotify, which says nothing on rclone mounts."""
    last: dict[str, int] = {}
    again = 0.0
    told: set[str] = set()
    while True:
        try:
            folders = {expand(r.folder) for r in load() if r.enabled}
        except (ValueError, TypeError):
            folders = set()      # the file is being edited by hand
        now = {}
        for f in folders:
            try:
                now[f] = os.stat(f).st_mtime_ns
            except OSError:
                pass
        # A change needs a second look once the file settled; the hourly one
        # is for "not changed for N days".
        if now != last or (again and time.time() >= again):
            again = time.time() + (SETTLE + 2 if now != last else 3600)
            last = now
            done, problems = run_enabled()
            for m in done:
                print(f"{m['from']} → {m['to']}  ({m['rule']})", flush=True)
            for p in set(problems) - told:
                print(p, flush=True)
            told |= set(problems)
        time.sleep(every)


# ── Drafting from a description ───────────────────────────────────────

DRAFT = """Turn the user's request into one folder rule, as JSON only, with these keys:
name (short), folder (absolute or ~ path), types (list, from: {types}; or bare extensions such as "pdf"),
pattern (globs on the file name separated by ";", or ""), older_days (integer or 0), larger_mb (integer or 0),
rename (new name without extension, or ""), move_to (folder, or ""; relative means inside the folder).
rename and move_to may use {fields}. Dates are the file's modification date.
The rule sees only name, size and date, not contents. If the request needs something else, answer
{{"error": "one sentence, in the user's language"}}. Default folder: {folder}"""


def draft_prompt(folder: str) -> str:
    return DRAFT.format(types=", ".join(TYPES), fields=" ".join(f"{{{f}}}" for f in FIELDS), folder=folder)


def from_draft(answer: str) -> Rule:
    """The model's answer as a rule — always off, and checked like any other."""
    m = re.search(r"\{.*\}", answer, re.S)
    try:
        data = json.loads(m.group(0)) if m else None
    except ValueError:
        data = None
    if not isinstance(data, dict):
        raise RuleError("The answer was not a rule. Try saying it another way")
    if data.get("error"):
        raise RuleError(str(data["error"]))
    try:
        rule = Rule(name=str(data.get("name") or ""), folder=tilde(expand(str(data.get("folder") or ""))),
                    types=[str(t) for t in data.get("types") or []], pattern=str(data.get("pattern") or ""),
                    older_days=max(0, int(data.get("older_days") or 0)),
                    larger_mb=max(0, int(data.get("larger_mb") or 0)),
                    rename=str(data.get("rename") or ""), move_to=str(data.get("move_to") or ""))
    except (TypeError, ValueError) as e:
        raise RuleError("The answer was not a rule. Try saying it another way") from e
    rule.check()
    return rule
