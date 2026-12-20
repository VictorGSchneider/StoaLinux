#!/usr/bin/env python3
"""stoa-inspect — what a file really is, down to its bytes.

    stoa-inspect PATH           signature, byte statistics and a first look
                                (a folder: its biggest items)
    stoa-inspect --sums FILE    MD5, SHA-1, SHA-256 and BLAKE2b
    stoa-inspect --plugin PATH  the same as tab-separated lines (Thunar page)

RESUMO RÁPIDO
    stoa-inspect PATH
    stoa-inspect --sums FILE
    stoa-inspect -h | --help

Reads the first 64 KiB only, except for the checksums.
"""

from __future__ import annotations

import hashlib
import math
import os
import re
import stat
import sys

HEAD = 65536

# offset, bytes, name. Longer and more specific first.
MAGIC = [
    (0, b"\x7fELF", "ELF program or library"), (0, b"\x89PNG\r\n\x1a\n", "PNG image"),
    (0, b"\xff\xd8\xff", "JPEG image"), (0, b"GIF8", "GIF image"), (0, b"%PDF-", "PDF document"),
    (257, b"ustar", "tar archive"), (0, b"PK\x03\x04", "ZIP container"), (0, b"7z\xbc\xaf\x27\x1c", "7-Zip archive"),
    (0, b"Rar!\x1a\x07", "RAR archive"), (0, b"\x1f\x8b", "gzip data"), (0, b"BZh", "bzip2 data"),
    (0, b"\xfd7zXZ\x00", "XZ data"), (0, b"\x28\xb5\x2f\xfd", "Zstandard data"),
    (0, b"SQLite format 3\x00", "SQLite database"), (0, b"GGUF", "GGUF model"),
    (0, b"\x1aE\xdf\xa3", "Matroska/WebM video"), (0, b"fLaC", "FLAC audio"), (0, b"OggS", "Ogg media"),
    (0, b"ID3", "MP3 audio"), (0, b"\x00asm", "WebAssembly module"), (0, b"MZ", "Windows program (PE/DOS)"),
    (0, b"LUKS\xba\xbe", "LUKS encrypted volume"), (0, b"hsqs", "SquashFS image"),
    (0, b"\xca\xfe\xba\xbe", "Java class or Mach-O"), (0, b"wOF2", "WOFF2 font"), (0, b"OTTO", "OpenType font"),
    (0, b"\x00\x01\x00\x00\x00", "TrueType font"), (0, b"-----BEGIN ", "PEM key or certificate"),
    (0, b"#!", "script"), (0, b"<?xml", "XML"),
]


def signature(head: bytes) -> str:
    if head[4:8] == b"ftyp":
        return f"ISO media ({head[8:12].decode('ascii', 'replace').strip()})"
    if head[:4] == b"RIFF":
        return {b"WEBP": "WebP image", b"WAVE": "WAV audio", b"AVI ": "AVI video"}.get(head[8:12], "RIFF media")
    if head[:4] == b"PK\x03\x04":
        # OpenDocument/EPUB store their type first; OOXML is told by a folder.
        m = re.match(rb"mimetype([\x20-\x7e]{5,80}?)PK", head[30:200])
        if m:
            return f"ZIP container ({m.group(1).decode()})"
        for mark, what in ((b"word/", "Word document"), (b"xl/", "Excel workbook"), (b"ppt/", "PowerPoint")):
            if mark in head:
                return f"ZIP container ({what})"
    for offset, magic, name in MAGIC:
        if head[offset:offset + len(magic)] == magic:
            if name == "script":
                return "script for " + os.path.basename(
                    (head.split(b"\n", 1)[0][2:].decode("utf-8", "replace").split() or ["?"])[-1])
            return name
    return ""


def is_text(head: bytes) -> bool:
    if b"\0" in head:
        return False
    try:
        # The cut at 64 KiB may fall inside a character.
        head.decode("utf-8", "strict")
    except UnicodeDecodeError as e:
        if e.start < len(head) - 4:
            return False
    return sum(b < 32 and b not in (9, 10, 12, 13, 27) for b in head) <= len(head) // 100


def entropy(counts: list[int]) -> float:
    n = sum(counts)
    return -sum(c / n * math.log2(c / n) for c in counts if c) if n else 0.0


def verdict(head: bytes, bits: float, text: bool) -> str:
    if not head:
        return "The file is empty"
    if not any(head):
        return "Only zeros so far: a blank image or an unfinished download"
    if text:
        return "Plain text"
    if len(head) >= 4096 and bits > 7.9:
        return "Near-random bytes: compressed or encrypted"
    if bits > 7:
        return "Dense binary data, partly compressed"
    return "Structured binary data"


def look(head: bytes, text: bool) -> list[str]:
    if text:
        lines = head.decode("utf-8", "replace").splitlines()[:14]
        return [re.sub(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]", "", ln.expandtabs(4))[:96] for ln in lines]
    return [f"{i:04x}  {head[i:i + 16].hex(' '):47}  "
            + "".join(chr(b) if 32 <= b < 127 else "·" for b in head[i:i + 16])
            for i in range(0, min(len(head), 160), 16)]


def human(n: float) -> str:
    for unit in ("B", "KiB", "MiB", "GiB"):
        if n < 1024:
            return f"{n:.0f} {unit}" if unit == "B" else f"{n:.1f} {unit}"
        n /= 1024
    return f"{n:.1f} TiB"


def inspect_file(path: str) -> list[tuple[str, ...]]:
    with open(path, "rb") as f:
        head = f.read(HEAD)
    counts = [0] * 256
    for b in head:
        counts[b] += 1
    bits, text = entropy(counts), is_text(head)
    out = [("row", "Signature", signature(head) or ("none — text" if text else "not a known one")),
           ("row", "Bytes", f"{verdict(head, bits, text)} ({bits:.2f} bits per byte, first {human(len(head))})"),
           ("hist", ",".join(map(str, counts)))]
    return out + [("text", line) for line in look(head, text)]


def inspect_folder(path: str) -> list[tuple[str, ...]]:
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "system", "stoa-footprint"))
    from stoa_footprint import core
    root = core.scan(path)
    out = [("row", "On disk", core.human(root.size))]
    if root.unreadable:
        out.append(("row", "Not counted", f"{root.unreadable} folders that could not be read"))
    for c in root.children[:10]:
        out.append(("bar", f"{c.size / max(root.size, 1):.4f}", core.human(c.size), c.name + ("/" if c.is_dir else "")))
    if root.small:
        out.append(("bar", f"{root.small / max(root.size, 1):.4f}", core.human(root.small), "files under 1 MiB"))
    return out


def sums(path: str) -> list[tuple[str, ...]]:
    hashes = {"MD5": hashlib.md5(usedforsecurity=False), "SHA-1": hashlib.sha1(usedforsecurity=False),
              "SHA-256": hashlib.sha256(), "BLAKE2b": hashlib.blake2b()}
    with open(path, "rb") as f:
        while chunk := f.read(1 << 20):
            for h in hashes.values():
                h.update(chunk)
    return [("row", name, h.hexdigest()) for name, h in hashes.items()]


def clean(field: str) -> str:
    """One line of valid UTF-8, whatever the file name holds."""
    return re.sub(r"[\t\n\r\x00]", " ", field.encode("utf-8", "replace").decode())


def main(argv: list[str]) -> int:
    if argv[:1] in (["-h"], ["--help"]):
        print(__doc__.strip())
        return 0
    flags, paths = {a for a in argv if a in ("--sums", "--plugin")}, [a for a in argv if a not in ("--sums", "--plugin")]
    if len(paths) != 1:
        print("usage: stoa-inspect [--sums] PATH", file=sys.stderr)
        return 2
    path = os.path.abspath(paths[0])
    try:
        mode = os.stat(path).st_mode
        if stat.S_ISDIR(mode) and "--sums" not in flags:
            rows = inspect_folder(path)
        elif stat.S_ISREG(mode):        # a FIFO or device would hang the read
            rows = sums(path) if "--sums" in flags else inspect_file(path)
        else:
            raise OSError(0, "not a regular file")
    except OSError as e:
        print(f"stoa-inspect: {e.strerror}", file=sys.stderr)
        return 1
    if "--plugin" in flags:
        for r in rows:
            print("\t".join(clean(x) for x in r))
        return 0
    for kind, *v in rows:
        if kind == "row":
            print(f"{v[0] + ':':<12} {clean(v[1])}")
        elif kind == "bar":
            print(f"{v[1]:>10}  {clean(v[2])}")
        elif kind == "text":
            print("  " + clean(v[0]))
        elif kind == "hist":
            c = [int(x) for x in v[0].split(",")]
            cells = [sum(c[i:i + 4]) for i in range(0, 256, 4)]
            top = max(cells) or 1
            print("  00 " + "".join("▁▂▃▄▅▆▇█"[min(7, 8 * x // top)] if x else " " for x in cells) + " ff")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
