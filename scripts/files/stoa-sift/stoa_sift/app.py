"""Stoa Sift — GTK4/libadwaita front end over core.py.

Left: the rules and the activity. Right: the rule as a sentence, its fields,
and what it would do right now to the files already there. A rule starts off;
turning on the first one enables the stoa-sift user service.
"""

from __future__ import annotations

import os
import subprocess
import sys
import threading
import time

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Adw", "1")
from gi.repository import Adw, Gdk, Gio, GLib, Gtk, Pango  # noqa: E402

from . import core  # noqa: E402

sys.path.insert(0, os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "..", "..", "lib"))
import stoa_ask  # noqa: E402

APP_ID = "org.stoa.Sift"

CSS = """
@define-color accent_bg_color #c49a5c;
@define-color accent_fg_color #1a1714;
@define-color accent_color    #c49a5c;
@define-color window_bg_color #211e19;
@define-color window_fg_color #d4cfc4;
@define-color view_bg_color   #1a1714;
@define-color card_bg_color   #2d2921;
@define-color dialog_bg_color #211e19;
window.background, dialog > sheet { background-color: #211e19; color: #d4cfc4; }
headerbar { background: #1a1714; color: #d4cfc4; }
.boxed-list, .card { background-color: #2d2921; color: #d4cfc4; }
.sidebar { background-color: #1a1714; }
switch:checked { background-color: #c49a5c; }
.hint     { color: #a89f91; }
.sentence { font-size: 1.35em; }
.goes     { color: #c49a5c; }
"""


def label(text="", *css, **props) -> Gtk.Label:
    return Gtk.Label(label=text, xalign=0, css_classes=list(css), **props)


def service(rules) -> str:
    """Run the watcher exactly while some rule is on. Returns a problem."""
    verb = "enable" if any(r.enabled for r in rules) else "disable"
    try:
        r = subprocess.run(["systemctl", "--user", verb, "--now", "stoa-sift.service"],
                           capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.SubprocessError) as e:
        return str(e)
    return "" if r.returncode == 0 else (r.stderr.strip() or f"systemctl {verb} failed")


class Window(Adw.ApplicationWindow):
    def __init__(self, app, folder="", like=""):
        super().__init__(application=app, title="Stoa Sift", default_width=1020, default_height=720)
        self.rules = core.load()
        self.folder = folder or "~/Downloads"
        self.rule: core.Rule | None = None
        self.filling = False
        self.pending = 0

        self.list = Gtk.ListBox(css_classes=["navigation-sidebar"], vexpand=True)
        self.list.connect("row-selected", self._picked)
        new = Gtk.Button(label="New rule")
        new.connect("clicked", lambda *_: self.create())
        activity = Gtk.Button(label="Activity")
        activity.connect("clicked", lambda *_: self.activity())
        side = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6, width_request=250, css_classes=["sidebar"])
        side.append(Gtk.ScrolledWindow(child=self.list, vexpand=True, hscrollbar_policy=Gtk.PolicyType.NEVER))
        foot = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6, margin_start=10, margin_end=10,
                       margin_bottom=10)
        for w in (label("Rules work while you are logged in.", "hint", wrap=True), new, activity):
            foot.append(w)
        side.append(foot)

        self.page = Adw.Bin(hexpand=True)
        body = Gtk.Box()
        body.append(side)
        body.append(Gtk.Separator(orientation=Gtk.Orientation.VERTICAL))
        body.append(self.page)
        self.toasts = Adw.ToastOverlay(child=body)
        view = Adw.ToolbarView(content=self.toasts)
        view.add_top_bar(Adw.HeaderBar())
        self.set_content(view)

        self.sidebar()
        here = next((r for r in self.rules if folder and core.expand(r.folder) == core.expand(folder)), None)
        if like or (folder and here is None):
            self.create(like)
        elif self.rules:
            self.choose(here or self.rules[0])
        else:
            self.create()

    def say(self, text):
        self.toasts.add_toast(Adw.Toast(title=GLib.markup_escape_text(text)))

    # ── Rules list ──

    def sidebar(self):
        self.filling = True
        self.list.remove_all()
        for r in self.rules:
            row = Gtk.ListBoxRow()
            row.rule = r
            b = Gtk.Box(spacing=8, margin_top=6, margin_bottom=6)
            text = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, hexpand=True)
            text.append(label(r.name or "New rule", ellipsize=Pango.EllipsizeMode.END))
            text.append(label(f"{'On' if r.enabled else 'Off'} · {core.tilde(r.folder)}", "hint",
                              ellipsize=Pango.EllipsizeMode.START))
            b.append(text)
            row.set_child(b)
            self.list.append(row)
            if r is self.rule:
                self.list.select_row(row)
        self.filling = False

    def _picked(self, _l, row):
        if row is not None and not self.filling and row.rule is not self.rule:
            self.choose(row.rule)

    def create(self, like=""):
        folder, types, pattern = self.folder, [], ""
        if like:
            folder = os.path.dirname(os.path.abspath(like))
            ext = os.path.splitext(like)[1].lstrip(".").lower()
            kind = core.kind_of(like)
            types = [ext] if ext else []
            pattern = "" if types or kind != "file" else os.path.basename(like)
        rule = core.Rule(name=f"{types[0].upper()} files" if types else "", folder=core.tilde(core.expand(folder)),
                         types=types, pattern=pattern)
        self.rules.append(rule)
        self.choose(rule)

    def store(self):
        """Write the rules that are complete; a half-made one stays here."""
        good = []
        for r in self.rules:
            try:
                r.check()
                good.append(r)
            except core.RuleError:
                pass
        core.save(good)

    # ── One rule ──

    def choose(self, rule):
        self.rule = rule
        self.filling = True
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=16, margin_top=18, margin_bottom=24,
                      margin_start=22, margin_end=22)
        top = Gtk.Box(spacing=12)
        self.sentence = label("", "sentence", wrap=True, hexpand=True, wrap_mode=Pango.WrapMode.WORD_CHAR)
        top.append(self.sentence)
        self.switch = Gtk.Switch(active=rule.enabled, valign=Gtk.Align.START, tooltip_text="Turn this rule on")
        self.switch.connect("state-set", self._toggle)
        top.append(self.switch)
        box.append(top)

        ai = stoa_ask.backend()
        if ai not in ("", "off"):
            say = Adw.EntryRow(title="Or describe it: “PDFs older than a month go to Documents/Archive”",
                               show_apply_button=True)
            say.connect("apply", lambda e: self._draft(e, ai))
            g = Adw.PreferencesGroup(description=f"Only your sentence goes to {stoa_ask.destination(ai)}, "
                                                 "never the files.")
            g.add(say)
            box.append(g)

        when = Adw.PreferencesGroup(title="When")
        self.fields = {}

        def entry(group, key, title, value, tip=""):
            e = Adw.EntryRow(title=title, text=value, tooltip_text=tip or None)
            e.connect("changed", self._edited)
            self.fields[key] = e
            group.add(e)
            return e

        entry(when, "name", "Rule name", rule.name)
        f = entry(when, "folder", "Folder to watch", rule.folder)
        pick = Gtk.Button(icon_name="folder-open-symbolic", valign=Gtk.Align.CENTER, css_classes=["flat"])
        pick.connect("clicked", lambda *_: self._folder("folder"))
        f.add_suffix(pick)
        entry(when, "types", "Types, with commas", ", ".join(rule.types),
              "An extension (pdf) or a kind: " + ", ".join(core.TYPES))
        entry(when, "pattern", "Name contains, or pattern with *", rule.pattern, "Several: separate with ;")
        for key, title, value, top_value in (("older_days", "Unchanged for this many days", rule.older_days, 3650),
                                             ("larger_mb", "Larger than (MB)", rule.larger_mb, 1000000)):
            spin = Adw.SpinRow.new_with_range(0, top_value, 1)
            spin.set_title(title)
            spin.set_subtitle("0 means any")
            spin.set_value(value)
            spin.connect("notify::value", self._edited)
            self.fields[key] = spin
            when.add(spin)
        box.append(when)

        then = Adw.PreferencesGroup(title="Then", description="Fields: " + "  ".join(
            f"{{{n}}}" for n in core.FIELDS) + ". Dates are the file's own.")
        entry(then, "rename", "Rename to (without the extension)", rule.rename)
        m = entry(then, "move_to", "Move to (empty keeps it here)", rule.move_to)
        pick = Gtk.Button(icon_name="folder-open-symbolic", valign=Gtk.Align.CENTER, css_classes=["flat"])
        pick.connect("clicked", lambda *_: self._folder("move_to"))
        m.add_suffix(pick)
        box.append(then)

        self.preview = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        box.append(self.preview)
        remove = Gtk.Button(label="Delete rule", halign=Gtk.Align.START, css_classes=["destructive-action"])
        remove.connect("clicked", lambda *_: self._delete())
        box.append(remove)
        self.page.set_child(Gtk.ScrolledWindow(
            child=Adw.Clamp(child=box, maximum_size=860), hscrollbar_policy=Gtk.PolicyType.NEVER))
        self.filling = False
        self.sidebar()
        self.refresh()

    def _read(self):
        r, f = self.rule, self.fields
        r.name, r.folder = f["name"].get_text().strip(), f["folder"].get_text().strip()
        r.types = [t.strip().lstrip(".") for t in f["types"].get_text().split(",") if t.strip()]
        r.pattern = f["pattern"].get_text().strip()
        r.older_days, r.larger_mb = int(f["older_days"].get_value()), int(f["larger_mb"].get_value())
        r.rename, r.move_to = f["rename"].get_text().strip(), f["move_to"].get_text().strip()

    def _edited(self, *_):
        if self.filling:
            return
        self._read()
        # A rule changed under a running watcher would act on half-typed
        # text: editing turns it off, and you turn it on after the preview.
        if self.rule.enabled:
            self.rule.enabled = False
            self.filling = True
            self.switch.set_active(False)
            self.filling = False
            self.say("Turned off while you edit: check the preview and turn it back on")
            self.store()
            self._service()
        if self.pending:
            GLib.source_remove(self.pending)
        self.pending = GLib.timeout_add(400, self._later)

    def _later(self):
        self.pending = 0
        self.store()
        self.sidebar()
        self.refresh()
        return False

    def refresh(self):
        while (c := self.preview.get_first_child()) is not None:
            self.preview.remove(c)
        try:
            self.rule.check()
        except core.RuleError as e:
            self.sentence.set_label(f"{e}.")
            self.switch.set_sensitive(False)
            return
        self.switch.set_sensitive(True)
        self.sentence.set_label(self.rule.sentence())
        steps = core.plan([self.rule], self.rule.folder)
        fit = [s for s in steps if s.rule]
        head = Gtk.Box(spacing=10)
        head.append(label(f"Right now in {core.tilde(core.expand(self.rule.folder))}", "heading"))
        head.append(label(f"{len(fit)} of {len(steps)} files fit", "hint", hexpand=True))
        if fit:
            b = Gtk.Button(label=f"File {len(fit)} now")
            b.connect("clicked", lambda *_: self._run())
            head.append(b)
        self.preview.append(head)
        if not os.path.isdir(core.expand(self.rule.folder)):
            self.preview.append(label("That folder does not exist.", "hint"))
            return
        box = Gtk.ListBox(css_classes=["boxed-list"], selection_mode=Gtk.SelectionMode.NONE)
        for s in (fit + [s for s in steps if not s.rule])[:40]:
            row = Gtk.Box(spacing=12, margin_top=7, margin_bottom=7, margin_start=12, margin_end=12,
                          homogeneous=True)
            css = () if s.rule else ("hint",)
            row.append(label(os.path.basename(s.source), *css, ellipsize=Pango.EllipsizeMode.MIDDLE))
            row.append(label(("→ " + core.tilde(s.target)) if s.rule else s.why_not,
                             "goes" if s.rule else "hint", ellipsize=Pango.EllipsizeMode.START))
            box.append(row)
        if steps:
            self.preview.append(box)
        if len(steps) > 40:
            self.preview.append(label(f"… and {len(steps) - 40} more", "hint"))
        self.preview.append(label("Nothing has moved. Taken names get a number; every move can be undone.",
                                  "hint", wrap=True))

    def _toggle(self, _s, on):
        if self.filling:
            return False
        self._read()
        self.rule.enabled = on
        self.store()
        self.sidebar()
        self._service()
        if on:
            self.say("On: files already here that fit are filed within seconds")
            GLib.timeout_add_seconds(8, lambda: self.rule is not None and self.refresh() and False)
        return False

    def _service(self):
        rules = list(self.rules)

        def work():
            problem = service(rules)
            if problem:
                GLib.idle_add(self.say, f"The watcher did not change: {problem[:120]}")
        threading.Thread(target=work, daemon=True).start()

    def _run(self):
        # Plan again: what you saw may have changed since.
        done, problems = core.run(core.plan([self.rule], self.rule.folder))
        self.say(f"{len(done)} filed" + (f" · {problems[0]}" if problems else " · undo in Activity"))
        self.refresh()

    def _delete(self):
        if self.rule in self.rules:
            self.rules.remove(self.rule)
        self.store()
        self._service()
        if self.rules:
            self.choose(self.rules[0])
        else:
            self.create()

    def _folder(self, key):
        def chosen(dlg, res):
            try:
                f = dlg.select_folder_finish(res)
            except GLib.Error:
                return
            if f and f.get_path():
                self.fields[key].set_text(core.tilde(f.get_path()))
        Gtk.FileDialog(title="Choose a folder").select_folder(self, None, chosen)

    def _draft(self, entry, ai):
        text, rule = entry.get_text().strip(), self.rule
        if not text:
            return
        entry.set_sensitive(False)
        self.say("Asking…")

        def work():
            try:
                draft = core.from_draft("".join(stoa_ask.ask(core.draft_prompt(rule.folder), text, ai)))
                GLib.idle_add(ready, draft, "")
            except (core.RuleError, stoa_ask.AskError) as e:
                GLib.idle_add(ready, None, str(e))

        def ready(draft, problem):
            entry.set_sensitive(True)
            if problem:
                self.say(problem)
                return
            if rule not in self.rules:
                return
            was_on = rule.enabled
            draft.id = rule.id
            self.rules[self.rules.index(rule)] = draft
            self.store()
            if was_on:
                self._service()
            self.choose(draft)
        threading.Thread(target=work, daemon=True).start()

    # ── Activity ──

    def activity(self):
        self.rule = None
        self.list.unselect_all()
        box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12, margin_top=18, margin_bottom=24,
                      margin_start=22, margin_end=22)
        box.append(label("Activity", "sentence"))
        moves = [m for m in core.history(100) if not m["failed"]]
        if not moves:
            box.append(label("No file has been moved yet.", "hint"))
        else:
            rows = Gtk.ListBox(css_classes=["boxed-list"], selection_mode=Gtk.SelectionMode.NONE)
            for m in moves:
                row = Adw.ActionRow(title=GLib.markup_escape_text(os.path.basename(m["to"])),
                                    subtitle=GLib.markup_escape_text(
                                        f"{core.tilde(m['from'])} → {core.tilde(m['to'])}\n"
                                        f"{m['rule']} · {time.strftime('%d/%m %H:%M', time.localtime(m['at']))}"))
                if m["undone"]:
                    row.add_suffix(label("undone", "hint"))
                else:
                    b = Gtk.Button(label="Undo", valign=Gtk.Align.CENTER)
                    b.connect("clicked", lambda _b, i=m["id"]: self._undo(i))
                    row.add_suffix(b)
                rows.append(row)
            box.append(rows)
        self.page.set_child(Gtk.ScrolledWindow(
            child=Adw.Clamp(child=box, maximum_size=860), hscrollbar_policy=Gtk.PolicyType.NEVER))

    def _undo(self, move_id):
        try:
            self.say("Back at " + core.tilde(core.undo(move_id)))
        except core.RuleError as e:
            self.say(str(e))
        self.activity()


def main(argv: list[str]) -> int:
    like = os.path.abspath(argv[1]) if argv[:1] == ["--like"] and len(argv) > 1 else ""
    folder = os.path.abspath(argv[0]) if argv and not argv[0].startswith("-") else ""
    if argv and not like and not os.path.isdir(folder):
        print("usage: stoa-sift [FOLDER | --like FILE | list | preview | run | undo | watch]", file=sys.stderr)
        return 2
    app = Adw.Application(application_id=APP_ID, flags=Gio.ApplicationFlags.NON_UNIQUE)

    def activate(a):
        Adw.StyleManager.get_default().set_color_scheme(Adw.ColorScheme.FORCE_DARK)
        css = Gtk.CssProvider()
        css.load_from_string(CSS)
        Gtk.StyleContext.add_provider_for_display(Gdk.Display.get_default(), css,
                                                  Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)
        Window(a, folder, like).present()
    app.connect("activate", activate)
    return app.run([])
