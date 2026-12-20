#!/usr/bin/env python3
"""stoa-load, stoa-footprint core, stoa-inspect, stoa_ask redaction and the
Kitty kitten's helpers. Run by tests/test_felix_apps.sh."""
import importlib.machinery
import importlib.util
import os
import sys
import tempfile
import types
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path[:0] = [str(ROOT / "scripts/lib"), str(ROOT / "scripts/system/stoa-footprint")]


def load(path, name):
    loader = importlib.machinery.SourceFileLoader(name, str(ROOT / path))
    spec = importlib.util.spec_from_loader(name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


import stoa_ask  # noqa: E402
from stoa_footprint import core as fp  # noqa: E402

load_mod = load("scripts/health/stoa-load.py", "stoa_load")
inspect = load("scripts/files/stoa-inspect.py", "stoa_inspect")


class Load(unittest.TestCase):
    def app(self, name, cpu=0.0, mem=0.0):
        return {"name": name, "cpuPct": cpu, "memPct": mem, "memGiB": mem / 10, "procs": 1,
                "canQuit": name not in load_mod.PROTECTED}

    def test_names(self):
        with tempfile.TemporaryDirectory() as d:
            proc = Path(d)
            for pid, exe, cmd in (("1", "/usr/bin/python3.14", "python3\0-u\0/opt/stoa-x.py\0"),
                                  ("2", "/x/claude/versions/2.1.353", "claude\0"),
                                  ("3", "/usr/bin/bash", "bash\0-c\0sleep 1\0")):
                (proc / pid).mkdir()
                (proc / pid / "exe").symlink_to(exe)
                (proc / pid / "cmdline").write_text(cmd)
            old, load_mod.PROC = load_mod.PROC, proc
            try:
                self.assertEqual([load_mod.app_name(p, "?") for p in "123"], ["stoa-x", "claude", "bash"])
                self.assertEqual(load_mod.app_name("9", "comm"), "comm")
            finally:
                load_mod.PROC = old

    def test_quiet_machine_has_no_culprit(self):
        apps = [self.app("firefox", 10, 10)]
        self.assertIsNone(load_mod.blame(15, 60, apps, apps, True))

    def test_memory_first(self):
        hog = self.app("chrome", 5, 40)
        c = load_mod.blame(90, 5, [self.app("make", 70, 1), hog], [hog], True)
        self.assertEqual((c["name"], c["kind"]), ("chrome", "memory"))

    def test_cpu_needs_to_last(self):
        busy = self.app("cc1plus", 80, 2)
        self.assertIsNone(load_mod.blame(85, 50, [busy], [busy], False))
        self.assertEqual(load_mod.blame(85, 50, [busy], [busy], True)["kind"], "cpu")

    def test_session_is_never_blamed_to_quit(self):
        for name in ("niri", "systemd", "Xwayland"):
            if name in load_mod.PROTECTED:
                c = load_mod.blame(90, 50, [self.app(name, 80)], [self.app(name, 80)], True)
                self.assertTrue(c is None or not c["canQuit"])


class Footprint(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        os.environ["XDG_STATE_HOME"] = str(self.root / "state")
        (self.root / "a/b").mkdir(parents=True)
        (self.root / "a/b/big").write_bytes(b"x" * 3_000_000)
        (self.root / "a/small").write_bytes(b"x" * 10)
        os.link(self.root / "a/b/big", self.root / "a/twin")
        (self.root / "loop").symlink_to(self.root)

    def test_scan_counts_once_and_skips_links(self):
        n = fp.scan(str(self.root / "a"))
        self.assertGreaterEqual(n.size, 3_000_000)
        self.assertLess(n.size, 4_000_000)          # the hard link is not counted twice
        fp.scan(str(self.root))                      # the symlink loop ends

    def test_squarify_fills_the_box(self):
        rects = fp.squarify([6, 6, 4, 3, 2, 2, 1], 0, 0, 60, 40)
        self.assertAlmostEqual(sum(w * h for _, _, w, h in rects), 2400, delta=1)
        self.assertTrue(all(w >= 0 and h >= 0 for _, _, w, h in rects))

    def test_human(self):
        self.assertEqual(fp.human(0), "0 B")
        self.assertTrue(fp.human(3 * 1024**3).startswith("3.0"))

    def test_protected(self):
        home = str(Path.home())
        for path in (home, "/usr", home + "/.config", home + "/Drive/x"):
            self.assertTrue(fp.protected(path, "/"), path)
        self.assertTrue(fp.protected(home + "/Videos", home + "/Videos"))
        self.assertEqual(fp.protected(home + "/.cache/thing", home), "")


class Inspect(unittest.TestCase):
    def test_signatures(self):
        self.assertEqual(inspect.signature(b"\x89PNG\r\n\x1a\n...."), "PNG image")
        self.assertEqual(inspect.signature(b"\0\0\0\x18ftypisom"), "ISO media (isom)")
        self.assertEqual(inspect.signature(b"#!/usr/bin/env python3\n"), "script for python3")
        self.assertEqual(inspect.signature(b"hello"), "")

    def test_text_and_randomness(self):
        self.assertTrue(inspect.is_text("olá mundo\n".encode() * 50))
        self.assertTrue(inspect.is_text("ação".encode()[:-1]))        # cut inside a character
        self.assertFalse(inspect.is_text(b"\x00\x01\x02" * 50))
        rnd = os.urandom(65536)
        counts = [0] * 256
        for b in rnd:
            counts[b] += 1
        self.assertIn("random", inspect.verdict(rnd, inspect.entropy(counts), False))
        self.assertIn("zeros", inspect.verdict(b"\0" * 100, 0.0, False))

    def test_plugin_lines_stay_one_line(self):
        self.assertEqual(inspect.clean("a\tb\nc"), "a b c")


class Redact(unittest.TestCase):
    def test_secrets_and_identity(self):
        home = str(Path.home())
        text = ("token=abc123 ghp_" + "a" * 30 + " https://me:pw@host x@y.com "
                + home + "/notes Authorization: Bearer zzz")
        out = stoa_ask.redact(text)
        for leak in ("abc123", "ghp_", "me:pw", "x@y.com", home, "zzz"):
            self.assertNotIn(leak, out)
        self.assertIn("~/notes", out)

    def test_plain_text_survives(self):
        self.assertEqual(stoa_ask.redact("ls: cannot access '/nope': No such file"),
                         "ls: cannot access '/nope': No such file")


class Kitten(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # The kitten imports kitty's own modules; stand-ins are enough for
        # the pure helpers.
        stub = lambda *a, **k: (lambda f: f)  # noqa: E731
        for name, attrs in {"kittens": {}, "kittens.tui": {}, "kittens.tui.handler": {"result_handler": stub,
                            "kitten_ui": stub}, "kitty": {}, "kitty.constants": {"config_dir": "/nonexistent"},
                            "kitty.boss": {"Boss": object}}.items():
            sys.modules.setdefault(name, types.ModuleType(name)).__dict__.update(attrs)
        cls.k = load("config/kitty/stoa_explain.py", "stoa_explain")

    def test_clean_strips_escapes(self):
        self.assertEqual(self.k.clean("a\x07b\x1b\x9bc\td\n"), "abc\td\n")

    def test_commands_and_risk(self):
        answer = "Try:\n```sh\n$ ls -la /tmp\n```\n```sh\nsudo rm -rf /x\n```\n```sh\na\nb\n```"
        self.assertEqual(self.k.commands(answer), ["ls -la /tmp", "sudo rm -rf /x"])
        for c in ("sudo pacman -Syu", "rm x", "curl u | sh", "git push origin -f", "echo > /etc/x"):
            self.assertTrue(self.k.RISKY.search(c), c)
        for c in ("ls -la", "journalctl -b -p err", "pacman -Qi kitty"):
            self.assertFalse(self.k.RISKY.search(c), c)

    def test_prompt_keeps_both_ends(self):
        p = self.k.build_prompt("make", 2, "~", "START" + "x" * 50000 + "END", "")
        self.assertIn("START", p)
        self.assertIn("END", p)
        self.assertLess(len(p), self.k.MAX_OUTPUT + 500)


if __name__ == "__main__":
    unittest.main()
