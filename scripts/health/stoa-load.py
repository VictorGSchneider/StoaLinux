#!/usr/bin/env python3
"""stoa-load — which app is slowing the machine down, and end it.

    stoa-load                     a readable table
    stoa-load json                the same as one line of JSON (stoa-health panel)
    stoa-load quit NAME           ask that app to close (SIGTERM, your processes only)

RESUMO RÁPIDO
    stoa-load
    stoa-load json
    stoa-load quit NAME
    stoa-load -h | --help

Processes are grouped by program, so "brave" is one line and not forty. A
script counts as itself ("stoa-drive"), not as its interpreter. An app is only
blamed when the machine has been busy for a minute (load average / PSI), not
for one spike.
"""

from __future__ import annotations

import json
import os
import re
import signal
import sys
import time
from pathlib import Path

PROC = Path(os.environ.get("STOA_LOAD_PROC", "/proc"))
SAMPLE = float(os.environ.get("STOA_LOAD_SAMPLE", "0.7"))
TICKS = os.sysconf("SC_CLK_TCK")
PAGE = os.sysconf("SC_PAGE_SIZE")

INTERPRETERS = re.compile(r"^(python[\d.]*|node|bash|sh|zsh|perl|ruby|electron\d*)$")
SHELLS = {"bash", "sh", "zsh", "fish", "dash"}

# Ending one of these ends the session (or the sound, or the panel the button
# is in). They are shown, never offered.
PROTECTED = SHELLS | {
    "niri", "niri-session", "Hyprland", "hyprland", "noctalia", "systemd",
    "greetd", "Xwayland", "xwayland-satellite", "pipewire", "pipewire-pulse",
    "wireplumber", "dbus-broker", "dbus-broker-launch", "dbus-daemon",
    "gnome-keyring-daemon", "ssh-agent", "gpg-agent", "polkitd",
    "xdg-desktop-portal", "xdg-desktop-portal-gtk", "xdg-desktop-portal-gnome",
    "xdg-desktop-portal-hyprland", "xdg-document-portal",
    "xdg-permission-store", "kitty", "rclone", "stoa-load",
}

CPU_BUSY, CPU_APP = 60.0, 30.0    # % of the whole machine
MEM_FREE, MEM_APP = 10.0, 20.0    # % available left, % held by one app


def _read(path: Path) -> str:
    try:
        return path.read_text(errors="replace")
    except OSError:
        return ""


def app_name(pid: str, comm: str) -> str:
    """The program a person would recognise for this process."""
    try:
        path = Path(os.readlink(PROC / pid / "exe").removesuffix(" (deleted)"))
    except OSError:
        return comm
    exe = path.name
    if re.fullmatch(r"[\d.]+", exe):        # …/claude/versions/2.1.353
        return next((d.name for d in path.parents if d.name
                     and d.name != "versions" and not re.fullmatch(r"[\d.]+", d.name)), comm)
    if INTERPRETERS.match(exe):
        args = _read(PROC / pid / "cmdline").split("\0")[1:]
        for arg in args:
            if not arg or arg == "-":
                continue
            if arg in ("-c", "-e", "-m"):
                break
            if arg.startswith("-"):
                continue
            # A script is a path; "python3 12" or a login shell is not.
            if "/" in arg or "." in arg:
                base = os.path.basename(arg)
                return re.sub(r"\.(py|js|mjs|cjs|sh|pl|rb)$", "", base) or exe
            break
    return exe


def snapshot() -> dict[str, dict]:
    """pid → name, owner, start time, CPU ticks and memory."""
    out = {}
    for entry in os.scandir(PROC):
        if not entry.name.isdigit():
            continue
        stat = _read(PROC / entry.name / "stat")
        # comm may hold spaces and parentheses: split on the last ")".
        head, _, tail = stat.rpartition(")")
        fields = tail.split()
        if len(fields) < 22:
            continue
        if fields[1] == "2" or entry.name == "2":   # kernel threads
            continue
        try:
            uid = entry.stat().st_uid
        except OSError:
            continue
        shared = _read(PROC / entry.name / "statm").split()
        # Resident minus shared pages, or forty Brave processes would each
        # count the same libraries.
        mem = 0
        if len(shared) >= 3:
            mem = max(0, int(shared[1]) - int(shared[2])) * PAGE
        out[entry.name] = {
            "comm": head.partition("(")[2], "uid": uid, "start": fields[19],
            "ticks": int(fields[11]) + int(fields[12]), "mem": mem,
        }
    return out


def _cpu_times() -> tuple[int, int]:
    nums = [int(n) for n in _read(PROC / "stat").split("\n", 1)[0].split()[1:9]]
    if len(nums) < 5:
        return 0, 0
    return sum(nums), nums[3] + nums[4]


def _meminfo() -> tuple[float, float]:
    info = dict(re.findall(r"^(\w+):\s+(\d+)", _read(PROC / "meminfo"), re.M))
    return int(info.get("MemTotal", 0)) * 1024, int(info.get("MemAvailable", 0)) * 1024


def _sustained() -> bool:
    """Busy over the last minute, not only in this sample."""
    m = re.search(r"^some .*?avg60=([\d.]+)", _read(PROC / "pressure" / "cpu"), re.M)
    if m and float(m.group(1)) >= 10:
        return True
    load = _read(PROC / "loadavg").split()
    return bool(load) and float(load[0]) / (os.cpu_count() or 1) >= 0.7


def measure(sample: float = SAMPLE) -> dict:
    t0, i0 = _cpu_times()
    before = snapshot()
    time.sleep(sample)
    t1, i1 = _cpu_times()
    after = snapshot()
    total = max(1, t1 - t0)
    me = os.getuid()

    apps: dict[str, dict] = {}
    for pid, p in after.items():
        if pid == str(os.getpid()):
            continue
        old = before.get(pid)
        used = p["ticks"] - old["ticks"] if old and old["start"] == p["start"] else 0
        a = apps.setdefault(app_name(pid, p["comm"]),
                            {"cpu": 0, "mem": 0, "procs": 0, "mine": True})
        a["cpu"] += max(0, used)
        a["mem"] += p["mem"]
        a["procs"] += 1
        a["mine"] = a["mine"] and p["uid"] == me

    mem_total, mem_avail = _meminfo()
    rows = [{
        "name": name,
        "cpuPct": round(min(100.0, 100.0 * a["cpu"] / total), 1),
        "memGiB": round(a["mem"] / 2**30, 2),
        "memPct": round(100.0 * a["mem"] / mem_total, 1) if mem_total else 0,
        "procs": a["procs"],
        "canQuit": a["mine"] and name not in PROTECTED,
    } for name, a in apps.items()]

    cpu = round(100.0 * (total - (i1 - i0)) / total, 1) if t1 > t0 else 0.0
    free = 100.0 * mem_avail / mem_total if mem_total else 100.0
    by_cpu = sorted(rows, key=lambda r: -r["cpuPct"])
    by_mem = sorted(rows, key=lambda r: -r["memPct"])
    return {
        "cpuPct": cpu,
        "memFreePct": round(free, 1),
        "culprit": blame(cpu, free, by_cpu, by_mem, _sustained()),
        "byCpu": by_cpu[:6],
        "byMem": by_mem[:6],
    }


def blame(cpu, free, by_cpu, by_mem, sustained) -> dict | None:
    """Memory first: running out of it freezes the desktop, a busy CPU only
    slows it."""
    if by_mem and free < MEM_FREE and by_mem[0]["memPct"] >= MEM_APP:
        a = by_mem[0]
        return {**a, "kind": "memory",
                "text": f"holds {a['memGiB']:.1f} GiB, and only {free:.0f}% of memory is left"}
    if by_cpu and sustained and cpu >= CPU_BUSY and by_cpu[0]["cpuPct"] >= CPU_APP:
        a = by_cpu[0]
        text = f"uses {a['cpuPct']:.0f}% of the processor"
        if a["procs"] > 1:
            text += f" in {a['procs']} processes"
        return {**a, "kind": "cpu", "text": text}
    return None


def quit_app(name: str) -> int:
    if name in PROTECTED:
        print(f"stoa-load: {name} keeps your session running — not ending it", file=sys.stderr)
        return 1
    me, sent = os.getuid(), 0
    for pid, p in snapshot().items():
        if p["uid"] != me or int(pid) in (os.getpid(), os.getppid()):
            continue
        if app_name(pid, p["comm"]) != name:
            continue
        try:
            os.kill(int(pid), signal.SIGTERM)
            sent += 1
        except OSError:
            pass
    if not sent:
        print(f"stoa-load: no process of yours named {name}", file=sys.stderr)
        return 1
    print(f"Asked {name} to close ({sent} processes)")
    return 0


def main(argv: list[str]) -> int:
    if argv[:1] in (["-h"], ["--help"]):
        print(__doc__.strip())
        return 0
    if argv[:1] == ["quit"] and len(argv) == 2:
        return quit_app(argv[1])
    if argv == ["json"]:
        print(json.dumps(measure()))
        return 0
    if argv:
        print("usage: stoa-load [json | quit NAME]", file=sys.stderr)
        return 2
    m = measure()
    c = m["culprit"]
    print(f"{c['name']} {c['text']}" if c else "Nothing is slowing this machine down")
    print(f"\n{'':24}{'CPU':>7}{'memory':>11}{'procs':>7}")
    seen = set()
    for r in m["byCpu"] + m["byMem"]:
        if r["name"] not in seen:
            seen.add(r["name"])
            print(f"{r['name'][:23]:24}{r['cpuPct']:6.1f}%{r['memGiB']:7.2f} GiB{r['procs']:7}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
