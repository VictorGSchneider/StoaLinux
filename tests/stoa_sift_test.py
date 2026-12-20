#!/usr/bin/env python3
"""stoa-sift's promises: no overwrite, no half download, undo, same plan as
preview. Run by tests/test_sift.sh."""
import os
import re
import sys
import tempfile
import time
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts/files/stoa-sift"))
from stoa_sift import core  # noqa: E402


class Sift(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        base = Path(self.tmp.name)
        os.environ["XDG_CONFIG_HOME"], os.environ["XDG_STATE_HOME"] = str(base / "c"), str(base / "s")
        self.dir = base / "in"
        self.dir.mkdir()
        self.later = time.time() + 60

    def file(self, name, text="x", folder=None):
        p = (folder or self.dir) / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)
        return p

    def rule(self, **kw):
        kw = {"name": "r", "folder": str(self.dir), "types": ["pdf"], "move_to": "Docs", "enabled": True} | kw
        return core.Rule(**kw)

    def targets(self, *rules):
        return {os.path.basename(s.source): os.path.relpath(s.target, self.dir)
                for s in core.plan(list(rules), str(self.dir), self.later) if s.rule}

    def test_matches_only_what_fits(self):
        for n in ("a.pdf", "b.PDF", "c.txt", ".hidden.pdf"):
            self.file(n)
        (self.dir / "folder.pdf").mkdir()
        (self.dir / "link.pdf").symlink_to(self.dir / "a.pdf")
        self.assertEqual(self.targets(self.rule()), {"a.pdf": "Docs/a.pdf", "b.PDF": "Docs/b.PDF"})

    def test_never_overwrites(self):
        self.file("a.pdf", "new")
        self.file("Docs/a.pdf", "old")
        done, problems = core.run(core.plan([self.rule()], str(self.dir), self.later))
        self.assertEqual((len(done), problems), (1, []))
        self.assertEqual((self.dir / "Docs/a.pdf").read_text(), "old")
        self.assertEqual((self.dir / "Docs/a (2).pdf").read_text(), "new")

    def test_two_files_one_name(self):
        self.file("a.pdf")
        self.file("b.pdf")
        self.assertEqual(set(self.targets(self.rule(rename="same")).values()),
                         {"Docs/same.pdf", "Docs/same (2).pdf"})

    def test_renamed_in_place_stays_put(self):
        self.file("a.pdf")
        self.file("b.pdf")
        r = self.rule(rename="same", move_to="")
        core.run(core.plan([r], str(self.dir), self.later))
        self.assertEqual(self.targets(r), {})

    def test_leaves_unfinished_files(self):
        self.file("a.pdf")
        self.file("a.pdf.part")
        self.file("b.pdf.crdownload")
        self.assertEqual(self.targets(self.rule(types=[], pattern="*")), {})
        self.file("fresh.pdf")
        now = [s for s in core.plan([self.rule()], str(self.dir)) if s.rule]
        self.assertEqual(now, [])

    def test_undo_and_stays_undone(self):
        p = self.file("a.pdf", "mine")
        core.save([self.rule()])
        done, _ = core.run(core.plan(core.load(), str(self.dir), self.later))
        self.assertFalse(p.exists())
        core.undo(done[0]["id"])
        self.assertEqual(p.read_text(), "mine")
        with self.assertRaises(core.RuleError):
            core.undo(done[0]["id"])
        os.utime(p, (1, 1))
        settle, core.SETTLE = core.SETTLE, -1
        try:
            self.assertEqual(core.run_enabled()[0], [])
            self.assertTrue(p.exists())
            # … but a new download under the same name is filed.
            log = core._journal()
            log.write_text(re.sub(r'("do": "undo".*"at": )[\d.]+', r"\g<1>1", log.read_text()))
            self.assertEqual(len(core.run_enabled()[0]), 1)
        finally:
            core.SETTLE = settle

    def test_copy_path_for_other_disks(self):
        p, q = self.file("a.pdf", "data"), self.dir / "b.pdf"
        link = os.link

        def no_links(*a, **k):
            raise OSError(core.errno.EXDEV, "cross-device")
        os.link = no_links
        try:
            core._move(str(p), str(q))
            self.assertEqual(q.read_text(), "data")
            self.assertFalse(p.exists())
            p.write_text("other")
            with self.assertRaises(FileExistsError):
                core._move(str(p), str(q))
            self.assertEqual((p.read_text(), q.read_text()), ("other", "data"))
        finally:
            os.link = link

    def test_fields_and_tarballs(self):
        p = self.file("src.tar.gz")
        os.utime(p, (1700000000, 1700000000))
        t = self.targets(self.rule(types=["archive"], rename="{date} {name}", move_to="{type}/{year}"))
        self.assertRegex(t["src.tar.gz"], r"^archive/2023/2023-11-1\d src\.tar\.gz$")

    def test_bad_rules_are_refused(self):
        for kw in ({"types": []}, {"move_to": ""}, {"folder": "~"}, {"folder": "/"}, {"rename": "a/b"},
                   {"move_to": "{vendor}"}, {"name": " "}):
            with self.assertRaises(core.RuleError, msg=kw):
                self.rule(**kw).check()

    def test_draft_is_checked_and_off(self):
        r = core.from_draft('Sure:\n{"name":"P","folder":"~/Downloads","types":["pdf"],"move_to":"~/Documents",'
                            '"enabled":true}')
        self.assertFalse(r.enabled)
        for bad in ("no idea", '{"error":"cannot"}', '{"name":"x","folder":"/","types":["pdf"],"move_to":"a"}'):
            with self.assertRaises(core.RuleError):
                core.from_draft(bad)


if __name__ == "__main__":
    unittest.main()
