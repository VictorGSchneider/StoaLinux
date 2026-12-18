#!/usr/bin/env python3
"""Visual invariants: palette contrast, card legibility, colour roles.

docs/DESIGN.md §3 and §4 written down as checks, so a palette tweak or a new
panel cannot quietly drop text below what can be read. Pure python3, no
dependencies: it runs in CI and in the git hooks under .githooks/.

  V1  Stoa.json, dark and light: every text role on its surface reaches
      WCAG AA (4.5:1); every on_X on X reaches 4.5:1; outline, which never
      carries text, reaches the 3:1 non-text floor.
  V2  Plugin panels: each panel.luau (or its lib/*.luau) declares CARD_FILL = "surface/<alpha>",
      and with that card composited over the worst wallpaper the bar region
      has (bright for dark mode, dark for light mode) the text roles still
      reach 4.5:1 and the status colours 3:1 (they colour icons and badges).
  V3  Colour roles used in config/noctalia/*.toml and the plugins exist in
      the Stoa palette. Noctalia accepts every Material role name, but
      Stoa.json defines no *_container except the surface ones, and an
      undefined role falls back to a low-contrast default — that is how
      capsule_fill = "primary_container" ended up at 2:1. Plugins also must
      not hard-code hex colours: they would ignore the palette and presets.
  V4  Presets in stoa-settings.sh: fg on bg and on bg_light reach 4.5:1,
      fg_dim and the accent 3:1, red/green/blue 3:1.

Known shortfalls are listed in KNOWN, each with its reason. A shortfall not
listed fails; a listed one that no longer falls short fails too, so the list
cannot outlive the problem it excuses.
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PALETTE = ROOT / "config" / "noctalia" / "palettes" / "Stoa.json"
PLUGINS = ROOT / "theme" / "noctalia-plugins"
NOCTALIA_CONF = ROOT / "config" / "noctalia"
SETTINGS = ROOT / "scripts" / "desktop" / "stoa-settings.sh"

AA_TEXT = 4.5
NON_TEXT = 3.0

# Worst wallpaper behind the bar, as luma. Measured over the top 8 % of the 52
# wallpapers in ~/Pictures/Wallpapers (2026-12-16): brightest p95 = 197, darkest
# p5 = 11. Dark mode is tested against 212 (#d4d4d4, the margin the panel cards
# were tuned for), light mode against 11.
WORST_BEHIND = {"dark": "#d4d4d4", "light": "#0b0b0b"}

TEXT_ROLES = ["on_surface", "on_surface_variant", "primary", "secondary", "tertiary", "error"]
STATUS_ROLES = ["primary", "secondary", "tertiary", "error"]

# Roles Noctalia derives from the surface colours of any palette, so they
# exist even though Stoa.json does not spell them out.
DERIVED_ROLES = {
    "surface_container", "surface_container_low", "surface_container_lowest",
    "surface_container_high", "surface_container_highest",
    "surface_dim", "surface_bright", "outline_variant", "shadow",
}
COLOUR_KEYS = r"(?:color|colour|fill|foreground|background|border|capsule_fill|capsule_foreground|capsule_border|[A-Z_]*FILL)"

# check id -> reason. Keep each entry honest: the check fails once it passes.
KNOWN = {
    "V2 light card: on_surface_variant": (
        "light mode over a dark wallpaper; the card would need ~0.9 alpha "
        "or a darker on_surface_variant in the light palette — open, see DESIGN.md §6"
    ),
    "V4 Nord: red": "Nord's own #bf616a; upstream's choice, kept verbatim",
    "V4 Solarized Dark: red": "Solarized's own #dc322f; upstream's choice",
    "V4 Nord: blue": "Nord's own frost #5e81ac; upstream's choice",
    "V4 Base16 Default: red": "Base16's own #ab4642; upstream's choice",
}


def rgb(h: str) -> tuple[float, float, float]:
    h = h.lstrip("#")
    return tuple(int(h[i:i + 2], 16) / 255 for i in (0, 2, 4))  # type: ignore[return-value]


def luminance(c) -> float:
    lin = [x / 12.92 if x <= 0.03928 else ((x + 0.055) / 1.055) ** 2.4 for x in c]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]


def ratio(a, b) -> float:
    la, lb = luminance(a), luminance(b)
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)


def over(fg, alpha: float, bg):
    return tuple(alpha * f + (1 - alpha) * b for f, b in zip(fg, bg))


def snake(key: str) -> str:
    """mOnSurfaceVariant -> on_surface_variant"""
    return re.sub(r"(?<!^)([A-Z])", r"_\1", key[1:]).lower()


def roles(mode: str) -> dict[str, tuple]:
    data = json.loads(PALETTE.read_text())[mode]
    return {snake(k): rgb(v) for k, v in data.items() if k.startswith("m")}


class Results:
    def __init__(self):
        self.fail: list[str] = []
        self.short: set[str] = set()

    def need(self, check: str, value: float, floor: float, detail: str = ""):
        if value >= floor:
            return
        self.short.add(check)
        if check not in KNOWN:
            self.fail.append(f"{check}: {value:.2f}:1 < {floor}:1 {detail}".rstrip())


def v1(r: Results):
    for mode in ("dark", "light"):
        c = roles(mode)
        for t in TEXT_ROLES:
            r.need(f"V1 {mode}: {t} on surface", ratio(c[t], c["surface"]), AA_TEXT)
        for t in ("on_surface", "on_surface_variant"):
            r.need(f"V1 {mode}: {t} on surface_variant", ratio(c[t], c["surface_variant"]), AA_TEXT)
        for base in ("primary", "secondary", "tertiary", "error", "hover"):
            r.need(f"V1 {mode}: on_{base} on {base}", ratio(c[f"on_{base}"], c[base]), AA_TEXT)
        r.need(f"V1 {mode}: outline on surface", ratio(c["outline"], c["surface"]), NON_TEXT)


def v2(r: Results):
    panels = sorted(PLUGINS.glob("*/panel.luau"))
    if not panels:
        r.fail.append("V2: no plugin panels found")
    alphas = {}
    for p in panels:
        # A panel may be a thin entry point that loads its UI from lib/.
        sources = [p, *sorted(p.parent.glob("lib/*.luau"))]
        m = next((m for f in sources
                  if (m := re.search(r'^local\s+CARD_FILL\s*=\s*"surface/([0-9.]+)"',
                                     f.read_text(), re.M))), None)
        name = p.parent.name
        if not m:
            r.fail.append(f'V2 {name}: neither panel.luau nor lib/*.luau has '
                          '`local CARD_FILL = "surface/<alpha>"` '
                          "— text would sit straight on the transparent panel")
            continue
        alphas[name] = float(m.group(1))
    if not alphas:
        return
    alpha = min(alphas.values())  # the thinnest card is the one that decides
    for mode, behind in WORST_BEHIND.items():
        c = roles(mode)
        card = over(c["surface"], alpha, rgb(behind))
        for t in ("on_surface", "on_surface_variant"):
            r.need(f"V2 {mode} card: {t}", ratio(c[t], card), AA_TEXT,
                   f"(surface/{alpha} over {behind})")
        for t in STATUS_ROLES:
            r.need(f"V2 {mode} card: {t}", ratio(c[t], card), NON_TEXT,
                   f"(surface/{alpha} over {behind})")


def v3(r: Results):
    allowed = set(roles("dark")) | DERIVED_ROLES
    files = sorted(NOCTALIA_CONF.glob("*.toml")) + sorted(PLUGINS.glob("*/*.luau"))
    pat = re.compile(rf'\b{COLOUR_KEYS}\s*=\s*"([^"]+)"')
    for f in files:
        rel = f.relative_to(ROOT)
        for n, line in enumerate(f.read_text(errors="replace").splitlines(), 1):
            code = line.split("--", 1)[0] if f.suffix == ".luau" else line.split("#", 1)[0]
            # `local text, color = "healthy", nil` assigns a label, not a colour
            if re.match(r"\s*local\s+\w+\s*,", code):
                continue
            for value in pat.findall(code):
                role = value.split("/", 1)[0]
                if f.suffix == ".luau" and re.fullmatch(r"#?[0-9a-fA-F]{6,8}", role):
                    r.fail.append(f"V3 {rel}:{n}: hex colour {value!r} — use a palette role")
                elif re.fullmatch(r"[a-z_]+", role) and role not in allowed:
                    r.fail.append(f"V3 {rel}:{n}: colour role {role!r} is not in the Stoa palette "
                                  f"(Noctalia falls back to a default for it)")


def v4(r: Results):
    for line in SETTINGS.read_text(errors="replace").splitlines():
        f = line.strip().split("|")
        if len(f) != 12 or not all(re.fullmatch(r"#[0-9a-fA-F]{6}", x) for x in f[:11]):
            continue
        _bd, bg, bgl, fg, dim, acc, _acc2, green, red, blue, _grey, name = f
        name = name.replace(" (default)", "")
        c = {k: rgb(v) for k, v in dict(bg=bg, bgl=bgl, fg=fg, dim=dim, acc=acc,
                                        green=green, red=red, blue=blue).items()}
        r.need(f"V4 {name}: fg/bg", ratio(c["fg"], c["bg"]), AA_TEXT)
        r.need(f"V4 {name}: fg/bg_light", ratio(c["fg"], c["bgl"]), AA_TEXT)
        r.need(f"V4 {name}: fg_dim", ratio(c["dim"], c["bg"]), NON_TEXT)
        r.need(f"V4 {name}: accent", ratio(c["acc"], c["bg"]), NON_TEXT)
        for k in ("red", "green", "blue"):
            r.need(f"V4 {name}: {k}", ratio(c[k], c["bg"]), NON_TEXT)


def main() -> int:
    r = Results()
    for check in (v1, v2, v3, v4):
        check(r)
    stale = sorted(set(KNOWN) - r.short)
    for s in stale:
        r.fail.append(f"{s}: listed in KNOWN but passes now — remove it from the list")
    if r.fail:
        print("\n".join(r.fail))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
