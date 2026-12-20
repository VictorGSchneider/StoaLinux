"""Measuring, remembering and suggesting — no GTK here, so tests can run it."""

from __future__ import annotations

import hashlib
import json
import os
import time
from dataclasses import dataclass, field
from pathlib import Path

SMALL = 1 << 20          # files under 1 MiB are summed per folder, not listed
KEEP_SCANS = 10
DEPTH_REMEMBERED = 4     # deep enough to say where it grew, small on disk


@dataclass(slots=True)
class Node:
    path: str
    size: int = 0
    is_dir: bool = False
    mtime: float = 0.0
    children: list["Node"] = field(default_factory=list)
    small: int = 0          # bytes in the files too small to list
    unreadable: int = 0     # folders we were not allowed into, below here
    parent: "Node | None" = None

    @property
    def name(self) -> str:
        return os.path.basename(self.path) or self.path


class Cancelled(Exception):
    pass


def scan(top: str, progress=None, cancelled=None) -> Node:
    """Measure `top`. Iterative, because node_modules nests past any sane
    recursion limit; hard links are counted once."""
    top = os.path.abspath(top)
    st = os.lstat(top)
    root = Node(top, st.st_blocks * 512, True, st.st_mtime)
    seen: set[tuple[int, int]] = set()
    stack = [root]
    order = []
    count = 0
    while stack:
        node = stack.pop()
        order.append(node)
        if cancelled and cancelled():
            raise Cancelled
        try:
            entries = os.scandir(node.path)
        except OSError:
            node.unreadable += 1
            continue
        with entries:
            for e in entries:
                try:
                    s = e.stat(follow_symlinks=False)
                    is_dir = e.is_dir(follow_symlinks=False)
                except OSError:
                    continue
                if s.st_dev != st.st_dev:
                    # A Btrfs subvolume has its own st_dev but is the same
                    # disk; a mount point is someone else's.
                    if not is_dir or os.path.ismount(e.path):
                        continue
                size = s.st_blocks * 512
                count += 1
                if progress and count % 20000 == 0:
                    progress(count, node.path)
                if is_dir:
                    child = Node(e.path, size, True, s.st_mtime, parent=node)
                    node.children.append(child)
                    stack.append(child)
                    continue
                if s.st_nlink > 1:
                    if (s.st_dev, s.st_ino) in seen:
                        continue
                    seen.add((s.st_dev, s.st_ino))
                if size >= SMALL:
                    node.children.append(Node(e.path, size, False, s.st_mtime, parent=node))
                else:
                    node.small += size
    # Children come after their parent in `order`: add up from the end.
    for node in reversed(order):
        node.size += node.small + sum(c.size for c in node.children)
        node.unreadable += sum(c.unreadable for c in node.children)
        node.children.sort(key=lambda c: -c.size)
    return root


def forget(node: Node) -> None:
    """Take a node that went to the Trash out of the tree and the totals."""
    up = node.parent
    if up is None or node not in up.children:
        return
    up.children.remove(node)
    while up is not None:
        up.size -= node.size
        up.children.sort(key=lambda c: -c.size)
        up = up.parent


# ── What grew ─────────────────────────────────────────────────────────


def _store(path: str) -> Path:
    base = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
    return base / "stoa" / "footprint" / (hashlib.sha256(path.encode()).hexdigest()[:16] + ".json")


def _load(path: str) -> list[dict]:
    try:
        data = json.loads(_store(path).read_text())
        return data["scans"] if data.get("path") == path else []
    except (OSError, ValueError, KeyError, AttributeError):
        return []


def remember(root: Node, now: float | None = None) -> None:
    sizes, level = {}, [root]
    for _ in range(DEPTH_REMEMBERED):
        for n in level:
            sizes[os.path.relpath(n.path, root.path)] = n.size
        level = [c for n in level for c in n.children if c.is_dir and c.size >= 10 * SMALL]
    scans = _load(root.path)
    now = now or time.time()
    # Re-scanning ten times in an afternoon must not push last week's out.
    if len(scans) > 1 and now - scans[-1]["at"] < 12 * 3600:
        scans.pop()
    scans.append({"at": now, "sizes": sizes})
    f = _store(root.path)
    f.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    tmp = f.with_suffix(".tmp")
    tmp.write_text(json.dumps({"path": root.path, "scans": scans[-KEEP_SCANS:]}))
    tmp.replace(f)


def previous(path: str) -> dict | None:
    """The scan to compare with: the newest from another day (12 h or more
    ago), or failing that the oldest there is."""
    scans = _load(os.path.abspath(path))
    if not scans:
        return None
    old = [s for s in scans if time.time() - s["at"] >= 12 * 3600]
    return {**(old[-1] if old else scans[0]), "path": os.path.abspath(path)}


def change(node: Node, then: dict | None) -> int | None:
    if not then or not node.is_dir:
        return None
    was = then["sizes"].get(os.path.relpath(node.path, then["path"]))
    return None if was is None else node.size - was


# ── Kinds and suggestions ─────────────────────────────────────────────

MEDIA = {".mp4", ".mkv", ".mov", ".avi", ".webm", ".jpg", ".jpeg", ".png", ".heic",
         ".raw", ".flac", ".mp3", ".wav", ".ogg", ".gif"}
PACKED = {".zip", ".tar", ".gz", ".xz", ".zst", ".7z", ".rar", ".iso", ".img", ".qcow2", ".bz2"}
MODELS = {".gguf", ".safetensors", ".ckpt", ".pt", ".pth", ".onnx"}
CODE_DIRS = {"node_modules", "target", ".git", ".venv", "venv", ".cargo", ".rustup", ".npm",
             ".gradle", "Development", "build", ".dart_tool", ".nvm", "flutter", "site-packages"}


def kind(node: Node, inherited: str = "other") -> str:
    name, low = node.name, node.name.lower()
    if not node.is_dir:
        ext = os.path.splitext(low)[1]
        for exts, k in ((MODELS, "models"), (MEDIA, "media"), (PACKED, "archives")):
            if ext in exts:
                return k
        return inherited
    if low in (".cache", "cache", "caches", "cacheddata") or node.path.endswith("/share/Trash"):
        return "cache"
    if name in CODE_DIRS:
        return "code"
    if name == "Models":
        return "models"
    if name in ("Pictures", "Videos", "Music", "Imagens", "Vídeos", "Músicas"):
        return "media"
    if inherited == "other" and name.startswith("."):
        return "apps"
    return inherited


@dataclass
class Tip:
    title: str
    why: str
    size: int
    nodes: list[Node]
    command: str = ""       # shown to copy, when a tool does it better than the Trash


def suggestions(root: Node) -> list[Tip]:
    """Only what the owning tool can make again, or is already in the Trash."""
    rebuilt: list[Node] = []
    caches: list[Node] = []
    trash: list[Node] = []
    stack = [root]
    while stack:
        n = stack.pop()
        for c in n.children:
            if not c.is_dir:
                continue
            names = {x.name for x in c.children}
            if c.name == "node_modules" and os.path.isfile(os.path.join(n.path, "package.json")):
                rebuilt.append(c)
            elif c.name == "target" and os.path.isfile(os.path.join(n.path, "Cargo.toml")):
                rebuilt.append(c)
            elif c.path.endswith("/.local/share/Trash"):
                trash.append(c)
            elif n.name == ".cache" and c.size >= 200 * SMALL and "huggingface" not in c.name:
                caches.append(c)
            elif names or c.small:
                stack.append(c)
    tips = []
    month = time.time() - 30 * 86400
    idle = [n for n in rebuilt if n.mtime < month and n.size >= 50 * SMALL]
    if trash and trash[0].size >= 50 * SMALL:
        tips.append(Tip("Empty the Trash", "Already thrown away; emptying it is final.",
                        trash[0].size, [], "gio trash --empty"))
    if caches:
        tips.append(Tip("Application caches", "Made again when the app needs them. Close the app first.",
                        sum(n.size for n in caches), caches))
    if idle:
        tips.append(Tip("Build folders of idle projects",
                        "node_modules and target untouched for a month; installing or building brings them back.",
                        sum(n.size for n in idle), idle))
    return sorted(tips, key=lambda t: -t.size)


def protected(path: str, root: str) -> str:
    """Why this must not go to the Trash, or ""."""
    path, home = os.path.abspath(path), os.path.expanduser("~")
    if path == os.path.abspath(root):
        return "the folder being looked at"
    if path == home or home.startswith(path + "/"):
        return "your home folder is inside it"
    if not path.startswith(home + "/"):
        return "outside your home folder"
    rel = os.path.relpath(path, home)
    if rel in (".config", ".local", ".local/share", ".local/state", ".local/bin", ".ssh", ".gnupg",
               ".local/share/Trash", ".local/share/keyrings", "Drive") or rel.startswith("Drive/"):
        return "your session or accounts depend on it"
    return ""


# ── Treemap and numbers ───────────────────────────────────────────────


def squarify(sizes: list[float], x: float, y: float, w: float, h: float) -> list[tuple]:
    """Rectangles (x, y, w, h) for sizes sorted large to small, as square as
    they get (Bruls, Huizing and van Wijk)."""
    total = sum(sizes)
    if total <= 0 or w <= 0 or h <= 0:
        return [(x, y, 0, 0)] * len(sizes)
    areas = [s * w * h / total for s in sizes]
    out, i = [], 0

    def worst(row_sum, biggest, smallest, side):
        return max(side * side * biggest / row_sum**2, row_sum**2 / (side * side * smallest))

    while i < len(areas):
        if areas[i] <= 0:
            out += [(x, y, 0, 0)] * (len(areas) - i)
            break
        side = min(w, h)
        j, row = i + 1, areas[i]
        while j < len(areas) and areas[j] > 0 and side > 0 and \
                worst(row + areas[j], areas[i], areas[j], side) <= worst(row, areas[i], areas[j - 1], side):
            row += areas[j]
            j += 1
        thick = row / side if side else 0
        at = 0.0
        for a in areas[i:j]:
            length = a / thick if thick else 0
            out.append((x, y + at, thick, length) if w >= h else (x + at, y, length, thick))
            at += length
        if w >= h:
            x, w = x + thick, max(0.0, w - thick)
        else:
            y, h = y + thick, max(0.0, h - thick)
        i = j
    return out


def human(n: float) -> str:
    n = abs(n)
    for unit in ("B", "KiB", "MiB", "GiB"):
        if n < 1024:
            return f"{n:.0f} {unit}" if unit in ("B", "KiB") or n >= 100 else f"{n:.1f} {unit}"
        n /= 1024
    return f"{n:.1f} TiB"


def signed(n: int | None) -> str:
    """+1.2 GiB; empty when it moved too little to matter."""
    return "" if n is None or abs(n) < 10 * SMALL else ("+" if n > 0 else "−") + human(n)
