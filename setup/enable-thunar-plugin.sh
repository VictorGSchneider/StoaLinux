#!/bin/bash
# ╔══════════════════════════════════════════════════════════════╗
# ║  STOA LINUX — Thunar extension (Stoa page + Space Map/Rules) ║
# ║  "Look within things; let neither their quality nor their    ║
# ║   worth escape you."                     — Marcus Aurelius   ║
# ║                                                              ║
# ║  Builds scripts/files/thunar-stoa as you, then copies the    ║
# ║  .so into /usr/lib/thunarx-3 — the only folder Thunar reads  ║
# ║  extensions from, hence the one sudo. A copy, not a link:    ║
# ║  nothing root-owned may point into your checkout.            ║
# ║                                                              ║
# ║  Adds to Thunar:                                             ║
# ║    Properties → Stoa   signature, byte histogram, first      ║
# ║                        look, checksums; a folder's biggest   ║
# ║    right click         What Fills This Folder (footprint),   ║
# ║                        Folder Rules… / Rule for Files Like   ║
# ║                        This… (stoa-sift)                     ║
# ║                                                              ║
# ║  Re-run after a Thunar update or a change to the plugin.     ║
# ║  --disable removes it.                                       ║
# ╚══════════════════════════════════════════════════════════════╝

set -e

STOA_DIR="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
SRC="${STOA_DIR}/scripts/files/thunar-stoa"
DEST="/usr/lib/thunarx-3/thunar-stoa.so"

B='\033[38;2;196;154;92m'
O='\033[38;2;138;154;108m'
T='\033[38;2;179;107;90m'
R='\033[0m'
_ok()   { echo -e "  ${O}[✓] $*${R}"; }
_fail() { echo -e "  ${T}[✗] $*${R}" >&2; exit 1; }

_restart_thunar() {
    # The daemon keeps the old plugin loaded until it quits.
    if pgrep -u "$USER" -x thunar >/dev/null; then
        thunar -q 2>/dev/null || true
        _ok "Thunar closed — the next window loads the change"
    fi
}

if [ "$1" = "--disable" ]; then
    if [ -e "$DEST" ]; then
        sudo rm -f "$DEST"
        _ok "removed $DEST"
        _restart_thunar
    else
        _ok "not installed"
    fi
    exit 0
fi

echo -e "${B}Thunar extension${R}"
command -v pkg-config >/dev/null && pkg-config --exists thunarx-3 \
    || _fail "thunarx-3 headers not found (they come with the thunar package)"
command -v cc >/dev/null || command -v gcc >/dev/null || _fail "no C compiler: sudo pacman -S --needed base-devel"
for bin in stoa-inspect stoa-footprint stoa-sift; do
    [ -x "${HOME}/.local/bin/${bin}" ] || _fail "${bin} is not in ~/.local/bin — run install.sh first"
done

BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT
# Into a temp dir, so the checkout keeps no build output.
read -ra PKG_FLAGS <<< "$(pkg-config --cflags --libs thunarx-3)"
cc -std=gnu11 -O2 -Wall -Wextra -fPIC -shared -o "$BUILD/thunar-stoa.so" \
    "$SRC/thunar-stoa.c" "${PKG_FLAGS[@]}" \
    || _fail "build failed"
_ok "built"

echo "  Copying into /usr/lib/thunarx-3 (asks for your password)"
sudo install -m 0644 -o root -g root "$BUILD/thunar-stoa.so" "$DEST"
_ok "installed $DEST"
_restart_thunar
