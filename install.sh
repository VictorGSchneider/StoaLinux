#!/bin/bash
# ╔══════════════════════════════════════════════════════════════╗
# ║  STOA LINUX — Dotfiles Installer                            ║
# ║  "Action is the mark of wisdom." — Seneca                   ║
# ╚══════════════════════════════════════════════════════════════╝

set -e

STOA_DIR="$(cd "$(dirname "$0")" && pwd)"
CONFIG_DIR="${HOME}/.config"

# Colors
B='\033[38;2;196;154;92m'
S='\033[38;2;110;106;98m'
F='\033[38;2;212;207;196m'
O='\033[38;2;138;154;108m'
T='\033[38;2;179;107;90m'
R='\033[0m'

echo ""
echo -e "  ${B}╔══════════════════════════════════════════╗${R}"
echo -e "  ${B}║     STOA LINUX — Installer               ║${R}"
echo -e "  ${B}║     Stoic Dotfiles for Arch / CachyOS     ║${R}"
echo -e "  ${B}╚══════════════════════════════════════════╝${R}"
echo ""

_link() {
    local src="$1"
    local dst="$2"

    # Already a correct symlink — nothing to do
    if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
        return 0
    fi

    mkdir -p "$(dirname "$dst")"

    # Files and symlinks are replaced atomically: back up with `cp` (which
    # leaves the original in place), build the new symlink beside the
    # destination, then rename over it. rename(2) is atomic, so a config
    # watcher never observes a missing file.
    #
    # The previous `mv` + `ln` order left a window where the destination did
    # not exist. Hyprland watches ~/.config/hypr/hyprland.lua and reloads on
    # change, so running install.sh from a live session reliably raised
    #     cannot open /home/<user>/.config/hypr/hyprland.lua
    # even though the link that followed was perfectly good.
    if [ ! -d "$dst" ] || [ -L "$dst" ]; then
        if [ -e "$dst" ] || [ -L "$dst" ]; then
            local backup="${dst}.bak.$(date +%s)"
            echo -e "  ${S}[~] Backup: ${dst} → ${backup}${R}"
            cp -a "$dst" "$backup"
        fi
        local tmp
        tmp="$(mktemp -u "${dst}.stoa-XXXXXX")"
        ln -s "$src" "$tmp"
        mv -T "$tmp" "$dst"
        echo -e "  ${O}[+] ${dst}${R}"
        return 0
    fi

    # A real directory cannot be atomically swapped for a symlink, so it
    # keeps the move-then-link path. No live-watched config is a directory.
    local backup="${dst}.bak.$(date +%s)"
    echo -e "  ${S}[~] Backup: ${dst} → ${backup}${R}"
    mv "$dst" "$backup"
    ln -s "$src" "$dst"
    echo -e "  ${O}[+] ${dst}${R}"
}

# Same semantics as _link, but the destination lives under a root-owned
# path (e.g. /etc/pacman.d/hooks, /usr/local/bin). All destructive ops go
# through `sudo` so we never silently drop a failure.
_sudo_link() {
    local src="$1"
    local dst="$2"

    # Already a correct symlink — nothing to do
    if sudo test -L "$dst" && [ "$(sudo readlink "$dst")" = "$src" ]; then
        return 0
    fi

    if sudo test -e "$dst" || sudo test -L "$dst"; then
        local backup="${dst}.bak.$(date +%s)"
        echo -e "  ${S}[~] Backup: ${dst} → ${backup}${R}"
        sudo mv "$dst" "$backup"
    fi

    sudo mkdir -p "$(dirname "$dst")"
    sudo ln -sf "$src" "$dst"
    echo -e "  ${O}[+] ${dst}${R}"
}

# Root-owned COPY of a file root will execute (pacman hooks and the programs
# they run). A symlink into the checkout would let whoever can write the
# checkout run code as root at the next pacman transaction. Any old symlink
# is removed first: `install` over one would write through it into the repo.
# Updates need another run of this script; stoa-doctor-style drift is the cost.
_sudo_copy() {
    local src="$1" dst="$2" mode="${3:-0644}"
    if sudo test -L "$dst"; then sudo rm -f "$dst"; fi
    if sudo cmp -s "$src" "$dst" 2>/dev/null; then return 0; fi
    sudo install -D -m "$mode" -o root -g root "$src" "$dst"
    echo -e "  ${O}[+] ${dst} (root-owned copy)${R}"
}

echo -e "${F}Creating symlinks...${R}"
echo ""

# ── Window managers ──
_link "${STOA_DIR}/config/hypr/hyprland.lua"    "${CONFIG_DIR}/hypr/hyprland.lua"
_link "${STOA_DIR}/config/hypr/hyprlock.conf"   "${CONFIG_DIR}/hypr/hyprlock.conf"
# niri: same desktop for the scrolling-layout compositor. Linking it is
# harmless when niri is not installed; the session reads it only if started.
_link "${STOA_DIR}/config/niri/config.kdl"       "${CONFIG_DIR}/niri/config.kdl"
mkdir -p "${HOME}/Pictures/screenshots"
# Hyprland 0.55 replaced hyprlang with lua. Hyprland prefers hyprland.lua
# when both exist, but a leftover hyprland.conf symlink pointing at a file
# we no longer ship would just be a dead link — and on a pre-0.55 binary it
# would silently keep serving the stale config. Drop ours; a real file the
# user wrote themselves is left alone.
if [ -L "${CONFIG_DIR}/hypr/hyprland.conf" ] && [[ "$(readlink "${CONFIG_DIR}/hypr/hyprland.conf")" == "${STOA_DIR}/"* ]]; then
    rm -f "${CONFIG_DIR}/hypr/hyprland.conf"
    echo -e "  ${S}[~] Removed stale hyprland.conf symlink (migrated to hyprland.lua).${R}"
fi
# Stoa is Wayland-only now — i3/picom/rofi configs no longer ship, so drop
# any symlinks a previous install left pointing at files we removed.
for stale in "${CONFIG_DIR}/i3/config" "${CONFIG_DIR}/i3/i3status.conf" \
             "${CONFIG_DIR}/picom/picom.conf" "${CONFIG_DIR}/rofi/config.rasi"; do
    if [ -L "$stale" ] && [[ "$(readlink "$stale")" == "${STOA_DIR}/"* ]]; then
        rm -f "$stale"
        echo -e "  ${S}[~] Removed stale ${stale} symlink (i3/Xorg/rofi support dropped).${R}"
    fi
done
# eww is gone: the Memento Mori widget and the text-prediction popup are
# Noctalia plugins now, and Shift+Print opens the Screen Toolkit plugin
# instead of stoa-capture. Drop the links we made for them; anything that
# is not our symlink is left alone.
for stale in "${CONFIG_DIR}/eww/eww.yuck" "${CONFIG_DIR}/eww/eww.scss" \
             "${HOME}/.local/bin/stoa-capture" "${HOME}/.local/bin/stoa-memento"; do
    if [ -L "$stale" ] && [[ "$(readlink "$stale")" == "${STOA_DIR}/"* ]]; then
        rm -f "$stale"
        echo -e "  ${S}[~] Removed stale ${stale} symlink (eww support dropped).${R}"
    fi
done
rmdir "${CONFIG_DIR}/eww" 2>/dev/null || true
# ── Noctalia v5 ──
# v5 is configured from ~/.config/noctalia/*.toml (all merged, hot-reloaded)
# plus palettes/<name>.json. Both are symlinked so a `git pull` propagates,
# matching how every other Stoa config is wired.
mkdir -p "${CONFIG_DIR}/noctalia/palettes"
_link "${STOA_DIR}/config/noctalia/config.toml" \
      "${CONFIG_DIR}/noctalia/config.toml"
_link "${STOA_DIR}/config/noctalia/palettes/Stoa.json" \
      "${CONFIG_DIR}/noctalia/palettes/Stoa.json"

# Local (unpublished) v5 plugins. Noctalia scans $XDG_DATA_HOME/noctalia/
# plugins for directories holding a plugin.toml; symlinking keeps them
# tracked in the repo the way every other Stoa config is.
NOCTALIA_PLUGINS="${XDG_DATA_HOME:-$HOME/.local/share}/noctalia/plugins"
mkdir -p "$NOCTALIA_PLUGINS"
_link "${STOA_DIR}/theme/noctalia-plugins/stoa-drive" \
      "${NOCTALIA_PLUGINS}/stoa-drive"
_link "${STOA_DIR}/theme/noctalia-plugins/stoa-health" \
      "${NOCTALIA_PLUGINS}/stoa-health"
_link "${STOA_DIR}/theme/noctalia-plugins/stoa-keybinds" \
      "${NOCTALIA_PLUGINS}/stoa-keybinds"
_link "${STOA_DIR}/theme/noctalia-plugins/stoa-launcher" \
      "${NOCTALIA_PLUGINS}/stoa-launcher"
_link "${STOA_DIR}/theme/noctalia-plugins/stoa-memento" \
      "${NOCTALIA_PLUGINS}/stoa-memento"
_link "${STOA_DIR}/theme/noctalia-plugins/stoa-predict" \
      "${NOCTALIA_PLUGINS}/stoa-predict"

# config/noctalia/config.toml lists these under [plugins].enabled, but a
# list in settings.toml (written the first time a plugin is toggled in the
# GUI) replaces that one wholesale — Noctalia merges arrays by overwriting.
# On a live shell, enable each through IPC instead; it appends to whatever
# the user already has and is a no-op for one already enabled.
if command -v noctalia &>/dev/null && noctalia msg plugins list &>/dev/null; then
    for plugin in stoa/drive stoa/health stoa/keybinds stoa/launcher stoa/memento stoa/predict alexander/screen-toolkit; do
        noctalia msg plugins enable "$plugin" &>/dev/null || \
            echo -e "  ${S}[~] Could not enable ${plugin} (enable it in Settings → Plugins).${R}"
    done
    echo -e "  ${O}[+] Noctalia plugins enabled${R}"
fi

# ── Apps ──
_link "${STOA_DIR}/config/kitty/kitty.conf" "${CONFIG_DIR}/kitty/kitty.conf"
# Ctrl+Shift+I: explain the last command's output (kitten, see the file)
_link "${STOA_DIR}/config/kitty/stoa_explain.py" "${CONFIG_DIR}/kitty/stoa_explain.py"
_link "${STOA_DIR}/config/nvim/init.vim"            "${CONFIG_DIR}/nvim/init.vim"
_link "${STOA_DIR}/config/nvim/colors/stoa.vim"     "${CONFIG_DIR}/nvim/colors/stoa.vim"
_link "${STOA_DIR}/config/zathura/zathurarc"        "${CONFIG_DIR}/zathura/zathurarc"
_link "${STOA_DIR}/config/mpv/mpv.conf"             "${CONFIG_DIR}/mpv/mpv.conf"
_link "${STOA_DIR}/config/btop/btop.conf"           "${CONFIG_DIR}/btop/btop.conf"
_link "${STOA_DIR}/config/lf/lfrc"                  "${CONFIG_DIR}/lf/lfrc"
_link "${STOA_DIR}/config/imv/config"               "${CONFIG_DIR}/imv/config"
_link "${STOA_DIR}/config/thunar/uca.xml"           "${CONFIG_DIR}/Thunar/uca.xml"
_link "${STOA_DIR}/config/zed/settings.json"        "${CONFIG_DIR}/zed/settings.json"
_link "${STOA_DIR}/config/fastfetch/config.jsonc"      "${CONFIG_DIR}/fastfetch/config.jsonc"
_link "${STOA_DIR}/config/fastfetch/stoa-temple.txt"   "${CONFIG_DIR}/fastfetch/stoa-temple.txt"
# EB Garamond lives in texlive-fontsextra's texmf tree; this makes fontconfig see it.
_link "${STOA_DIR}/config/fontconfig/conf.d/50-stoa-ebgaramond.conf" \
      "${CONFIG_DIR}/fontconfig/conf.d/50-stoa-ebgaramond.conf"

# ── Theme (GTK + Qt + Steam + Calibre + YACReader + OnlyOffice + Betterbird + Zed) ──
_link "${STOA_DIR}/theme/gtk-3.0/settings.ini"  "${CONFIG_DIR}/gtk-3.0/settings.ini"
_link "${STOA_DIR}/theme/gtk-3.0/stoa-gtk.css"  "${CONFIG_DIR}/gtk-3.0/gtk.css"
_link "${STOA_DIR}/theme/gtk-4.0/settings.ini"  "${CONFIG_DIR}/gtk-4.0/settings.ini"
_link "${STOA_DIR}/theme/gtk-4.0/stoa-gtk.css"  "${CONFIG_DIR}/gtk-4.0/gtk.css"
_link "${STOA_DIR}/theme/qt5ct/qt5ct.conf"      "${CONFIG_DIR}/qt5ct/qt5ct.conf"
_link "${STOA_DIR}/theme/qt6ct/qt6ct.conf"      "${CONFIG_DIR}/qt6ct/qt6ct.conf"

if [ -f "${STOA_DIR}/theme/calibre/stoa-calibre.py" ]; then
    python3 "${STOA_DIR}/theme/calibre/stoa-calibre.py" 2>/dev/null && \
        echo -e "  ${O}[+] Calibre Stoa theme applied${R}" || true
fi

mkdir -p "${CONFIG_DIR}/YACReader"
if [ -f "${STOA_DIR}/theme/yacreader/stoa-yacreader.qss" ]; then
    _link "${STOA_DIR}/theme/yacreader/stoa-yacreader.qss" "${CONFIG_DIR}/YACReader/stoa-yacreader.qss"
fi

# OnlyOffice theme — only seed settings.json when absent to preserve user prefs
ONLYOFFICE_DIR="${HOME}/.config/onlyoffice/desktopeditors"
if [ -d "${HOME}/.config/onlyoffice" ] || command -v onlyoffice-desktopeditors &>/dev/null; then
    mkdir -p "$ONLYOFFICE_DIR"
    if [ ! -f "${ONLYOFFICE_DIR}/settings.json" ]; then
        cp "${STOA_DIR}/theme/onlyoffice/stoa-onlyoffice.json" "${ONLYOFFICE_DIR}/settings.json" 2>/dev/null && \
            echo -e "  ${O}[+] OnlyOffice Stoa theme applied${R}" || true
    else
        echo -e "  ${S}[~] OnlyOffice settings.json preserved${R}"
    fi
fi

STEAM_CSS_DIR="${HOME}/.steam/steam/steamui"
if [ -d "${HOME}/.steam" ]; then
    _link "${STOA_DIR}/theme/steam/stoa-steam.css" "${STEAM_CSS_DIR}/libraryroot.custom.css"
    echo -e "  ${O}[+] Steam Stoa CSS linked${R}"
fi

# OnlyOffice — install Stoa theme JSON (read-only theme file, safe to link)
ONLYOFFICE_THEME_DIR="${HOME}/.local/share/onlyoffice/desktopeditors/themes"
if command -v desktopeditors &>/dev/null || [ -d "/opt/onlyoffice" ]; then
    _link "${STOA_DIR}/theme/onlyoffice/stoa-onlyoffice.json" \
          "${ONLYOFFICE_THEME_DIR}/stoa-onlyoffice.json"
    echo -e "  ${O}[+] OnlyOffice Stoa theme linked${R}"
    echo -e "  ${S}    To activate: File → Advanced Settings → Interface theme → Stoa${R}"
fi

# Div Acer Manager Max — apply Stoa theme (if installed)
if command -v div-acer-manager &>/dev/null || [ -d "/opt/div-acer-manager-max" ] || [ -d "/opt/DivAcerManagerMax" ]; then
    bash "${STOA_DIR}/theme/div-acer-manager/stoa-damx-apply.sh" apply 2>/dev/null && \
        echo -e "  ${O}[+] Div Acer Manager Stoa theme applied${R}" || true
fi

# Betterbird / Thunderbird — apply Stoa CSS to all profiles via symlink
_link_mail_profiles() {
    local label="$1" root="$2"
    [ -d "$root" ] || return 0
    for profile_dir in "${root}/"*.default*; do
        [ -d "$profile_dir" ] || continue
        _link "${STOA_DIR}/theme/betterbird/stoa-betterbird.css" \
              "${profile_dir}/chrome/userChrome.css"
        _link "${STOA_DIR}/theme/betterbird/stoa-betterbird.css" \
              "${profile_dir}/chrome/userContent.css"
        # Enable toolkit.legacyUserProfileCustomizations.stylesheets
        local prefs_file="${profile_dir}/user.js"
        if ! grep -q 'legacyUserProfileCustomizations' "$prefs_file" 2>/dev/null; then
            echo 'user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);' >> "$prefs_file"
        fi
        echo -e "  ${O}[+] ${label} Stoa CSS linked ($(basename "$profile_dir"))${R}"
    done
}
if [ -d "${HOME}/.betterbird" ]; then
    _link_mail_profiles "Betterbird" "${HOME}/.betterbird"
elif [ -d "${HOME}/.thunderbird" ]; then
    _link_mail_profiles "Thunderbird" "${HOME}/.thunderbird"
fi

# ── Pacman hook (auto-apply theme after installs) ──
# stoa-theme.hook and the stoa-theme-enforce program it runs are both
# linked in the "Pacman hooks" section below, with the other sudo steps.
if ! sudo test -d /etc/pacman.d/hooks; then
    sudo mkdir -p /etc/pacman.d/hooks 2>/dev/null || \
        echo -e "  ${S}[~] Pacman hook skipped (no sudo)${R}"
fi

# Zed — the Stoa theme is a theme family file Zed loads from its themes
# dir; settings.json (linked above) already selects it.
_link "${STOA_DIR}/theme/zed/stoa.json" "${CONFIG_DIR}/zed/themes/stoa.json"
echo -e "  ${O}[+] Zed Stoa theme installed${R}"

# VS Code was the editor before Zed. Its Stoa links point at files that no
# longer exist, so drop them; anything VS Code itself wrote stays.
for _old in "${HOME}/.vscode/extensions/stoa-theme/package.json" \
            "${HOME}/.vscode/extensions/stoa-theme/themes/stoa-color-theme.json" \
            "${CONFIG_DIR}/Code/User/settings.json"; do
    if [ -L "$_old" ] && [[ "$(readlink "$_old")" == "${STOA_DIR}/"* ]]; then
        rm -f "$_old"
    fi
done
rmdir "${HOME}/.vscode/extensions/stoa-theme/themes" \
      "${HOME}/.vscode/extensions/stoa-theme" 2>/dev/null || true

# ── Stoa data dirs ──
mkdir -p "${HOME}/Pictures/Wallpapers" "${CONFIG_DIR}/stoa"
# Local AI model files (stoa-walls setup-ai); a plain home folder like Pictures.
mkdir -p "${HOME}/Models"
# Wallpapers used to live in ~/.config/stoa/wallpapers. Move what is there
# and leave a symlink so anything still pointing at the old path works.
_old_walls="${CONFIG_DIR}/stoa/wallpapers"
if [ -d "$_old_walls" ] && [ ! -L "$_old_walls" ]; then
    find "$_old_walls" -maxdepth 1 -type f -exec mv -n {} "${HOME}/Pictures/Wallpapers/" \;
    rmdir "$_old_walls" 2>/dev/null || true
fi
if [ ! -e "$_old_walls" ]; then
    ln -s "${HOME}/Pictures/Wallpapers" "$_old_walls"
fi
mkdir -p "${HOME}/Pictures/screenshots"

# ── GLSL shaders (stoa-walls + stoa-screensaver) ──
_link "${STOA_DIR}/theme/shaders" "${CONFIG_DIR}/stoa/shaders"

# ── Daily memento refresh (systemd --user timer) ──
_link "${STOA_DIR}/config/systemd/user/stoa-memento-refresh.service" "${CONFIG_DIR}/systemd/user/stoa-memento-refresh.service"
_link "${STOA_DIR}/config/systemd/user/stoa-memento-refresh.timer"   "${CONFIG_DIR}/systemd/user/stoa-memento-refresh.timer"
_link "${STOA_DIR}/scripts/ai/data/stoa-models-llama.service"              "${CONFIG_DIR}/systemd/user/stoa-models-llama.service"
_link "${STOA_DIR}/scripts/ai/data/stoa-mcp-web.service"             "${CONFIG_DIR}/systemd/user/stoa-mcp-web.service"
_link "${STOA_DIR}/scripts/ai/data/stoa-models-ollama.service"   "${CONFIG_DIR}/systemd/user/stoa-models-ollama.service"
_link "${STOA_DIR}/scripts/ai/data/stoa-models-watch.service"       "${CONFIG_DIR}/systemd/user/stoa-models-watch.service"
_link "${STOA_DIR}/scripts/localai/data/stoa-localai.service"      "${CONFIG_DIR}/systemd/user/stoa-localai.service"
_link "${STOA_DIR}/scripts/unsloth/data/stoa-unsloth.service"      "${CONFIG_DIR}/systemd/user/stoa-unsloth.service"
# Not enabled here: stoa-sift enables it when you turn a rule on.
_link "${STOA_DIR}/config/systemd/user/stoa-sift.service"          "${CONFIG_DIR}/systemd/user/stoa-sift.service"
_link "${STOA_DIR}/config/localai/models.yaml"                  "${CONFIG_DIR}/localai/models.yaml"
if systemctl --user show-environment >/dev/null 2>&1; then
    systemctl --user daemon-reload 2>/dev/null || true
    systemctl --user enable --now stoa-memento-refresh.timer 2>/dev/null || true
fi

# ── Environment ──
_link "${STOA_DIR}/shell/stoa-env.sh" "${CONFIG_DIR}/stoa/stoa-env.sh"

# ── Stoa config (preserves user settings) ──
if [ ! -f "${CONFIG_DIR}/stoa/stoa.conf" ]; then
    cp "${STOA_DIR}/stoa.conf" "${CONFIG_DIR}/stoa/stoa.conf"
    echo -e "  ${O}[+] ${CONFIG_DIR}/stoa/stoa.conf${R}"
else
    echo -e "  ${S}[~] stoa.conf already exists (preserved)${R}"
fi

# stoa-sync manifest (same copy-seed semantics — user uncomments paths)
if [ ! -f "${CONFIG_DIR}/stoa/sync.list" ]; then
    cp "${STOA_DIR}/config/stoa/sync.list" "${CONFIG_DIR}/stoa/sync.list"
    echo -e "  ${O}[+] ${CONFIG_DIR}/stoa/sync.list${R}"
else
    echo -e "  ${S}[~] stoa/sync.list already exists (preserved)${R}"
fi

# Personal files stoa-sync mirrored into dotfiles/ on the old machine. In a
# terminal this asks before touching anything and backs up what it replaces;
# without one (a pipe, CI) it only lists. `stoa-restore --help` has the rest.
bash "${STOA_DIR}/scripts/tools/stoa-restore.sh" || true

# ── Scripts ──
mkdir -p "${HOME}/.local/bin"
_link "${STOA_DIR}/scripts/tools/stoa-fetch.sh"           "${HOME}/.local/bin/stoa-fetch"
_link "${STOA_DIR}/scripts/wallpaper/stoa-walls.sh"           "${HOME}/.local/bin/stoa-walls"
_link "${STOA_DIR}/scripts/wallpaper/stoa-walls-ai.py"        "${HOME}/.local/bin/stoa-walls-ai"
_link "${STOA_DIR}/scripts/wallpaper/stoa-memento-data.sh"    "${HOME}/.local/bin/stoa-memento-data"
_link "${STOA_DIR}/scripts/desktop/stoa-keybinds-bar.sh"    "${HOME}/.local/bin/stoa-keybinds-bar"
_link "${STOA_DIR}/scripts/desktop/stoa-keybinds-toggle.sh" "${HOME}/.local/bin/stoa-keybinds-toggle"
_link "${STOA_DIR}/scripts/desktop/stoa-osd.sh"             "${HOME}/.local/bin/stoa-osd"
_link "${STOA_DIR}/scripts/wallpaper/stoa-quotes-sync.sh"     "${HOME}/.local/bin/stoa-quotes-sync"
_link "${STOA_DIR}/scripts/system/stoa-locksmith.sh"       "${HOME}/.local/bin/stoa-locksmith"
_link "${STOA_DIR}/scripts/files/stoa-resize.sh"          "${HOME}/.local/bin/stoa-resize"
_link "${STOA_DIR}/scripts/input/stoa-paste.sh"           "${HOME}/.local/bin/stoa-paste"
_link "${STOA_DIR}/scripts/input/stoa-ocr.sh"             "${HOME}/.local/bin/stoa-ocr"
_link "${STOA_DIR}/scripts/files/stoa-rename.sh"          "${HOME}/.local/bin/stoa-rename"
_link "${STOA_DIR}/scripts/files/stoa-archive.sh"         "${HOME}/.local/bin/stoa-archive"
_link "${STOA_DIR}/scripts/desktop/stoa-settings.sh"        "${HOME}/.local/bin/stoa-settings"
_link "${STOA_DIR}/scripts/packages/stoa-store.sh"           "${HOME}/.local/bin/stoa-store"
_link "${STOA_DIR}/scripts/drive/stoa-drive.sh"           "${HOME}/.local/bin/stoa-drive"
_link "${STOA_DIR}/scripts/drive/stoa-drive-status"      "${HOME}/.local/bin/stoa-drive-status"
_link "${STOA_DIR}/scripts/drive/stoa-drive-pin"         "${HOME}/.local/bin/stoa-drive-pin"
_link "${STOA_DIR}/scripts/drive/stoa-drive-unpin"       "${HOME}/.local/bin/stoa-drive-unpin"
_link "${STOA_DIR}/scripts/drive/stoa-drive-emblems"     "${HOME}/.local/bin/stoa-drive-emblems"
_link "${STOA_DIR}/scripts/system/stoa-firewall.sh"       "${HOME}/.local/bin/stoa-firewall"
_link "${STOA_DIR}/scripts/desktop/stoa-screensaver.sh"   "${HOME}/.local/bin/stoa-screensaver"
_link "${STOA_DIR}/scripts/desktop/stoa-wm.sh"            "${HOME}/.local/bin/stoa-wm"
_link "${STOA_DIR}/scripts/health/stoa-doctor.sh"        "${HOME}/.local/bin/stoa-doctor"
_link "${STOA_DIR}/scripts/health/stoa-doctor-status"    "${HOME}/.local/bin/stoa-doctor-status"
_link "${STOA_DIR}/scripts/health/stoa-vitals-status"    "${HOME}/.local/bin/stoa-vitals-status"
_link "${STOA_DIR}/scripts/health/stoa-health.sh"        "${HOME}/.local/bin/stoa-health"
_link "${STOA_DIR}/scripts/health/stoa-hardware.py"      "${HOME}/.local/bin/stoa-hardware"
_link "${STOA_DIR}/scripts/system/stoa-snapshot.sh"      "${HOME}/.local/bin/stoa-snapshot"
# Snapshot browser (GTK4): what is inside each package snapshot and config
# backup. Opened from the stoa-health panel; also in the app launcher.
_link "${STOA_DIR}/scripts/system/stoa-snapshots/stoa-snapshots" "${HOME}/.local/bin/stoa-snapshots"
# What is slowing the machine down (Stoa Health → Load).
_link "${STOA_DIR}/scripts/health/stoa-load.py"          "${HOME}/.local/bin/stoa-load"
# Disk map (GTK4), folder rules (GTK4 + watcher), and the byte-level look
# behind Thunar's Properties → Stoa page (setup/enable-thunar-plugin.sh).
_link "${STOA_DIR}/scripts/system/stoa-footprint/stoa-footprint" "${HOME}/.local/bin/stoa-footprint"
_link "${STOA_DIR}/scripts/files/stoa-sift/stoa-sift"    "${HOME}/.local/bin/stoa-sift"
_link "${STOA_DIR}/scripts/files/stoa-inspect.py"        "${HOME}/.local/bin/stoa-inspect"
mkdir -p "${HOME}/.local/share/applications"
_link "${STOA_DIR}/scripts/system/stoa-snapshots/data/stoa-snapshots.desktop" \
      "${HOME}/.local/share/applications/stoa-snapshots.desktop"
_link "${STOA_DIR}/scripts/system/stoa-footprint/data/stoa-footprint.desktop" \
      "${HOME}/.local/share/applications/stoa-footprint.desktop"
_link "${STOA_DIR}/scripts/files/stoa-sift/data/stoa-sift.desktop" \
      "${HOME}/.local/share/applications/stoa-sift.desktop"
_link "${STOA_DIR}/scripts/ai/data/stoa-models.desktop" \
      "${HOME}/.local/share/applications/stoa-models.desktop"
_link "${STOA_DIR}/scripts/localai/data/stoa-localai.desktop" \
      "${HOME}/.local/share/applications/stoa-localai.desktop"
_link "${STOA_DIR}/scripts/unsloth/data/stoa-unsloth.desktop" \
      "${HOME}/.local/share/applications/stoa-unsloth.desktop"
# Unsloth's own installer writes unsloth-studio.desktop, which opens a terminal
# and picks any free port in 8888-8908; hide it so only the Stoa entry shows.
_us_desktop="${HOME}/.local/share/applications/unsloth-studio.desktop"
if [ -f "$_us_desktop" ] && ! grep -q '^NoDisplay=true' "$_us_desktop"; then
    printf 'NoDisplay=true\n' >> "$_us_desktop"
fi
_link "${STOA_DIR}/scripts/desktop/data/stoa-settings.desktop" \
      "${HOME}/.local/share/applications/stoa-settings.desktop"
_link "${STOA_DIR}/scripts/desktop/data/stoa-keybinds.desktop" \
      "${HOME}/.local/share/applications/stoa-keybinds.desktop"
_link "${STOA_DIR}/scripts/packages/data/stoa-store.desktop" \
      "${HOME}/.local/share/applications/stoa-store.desktop"
_link "${STOA_DIR}/scripts/drive/data/stoa-drive.desktop" \
      "${HOME}/.local/share/applications/stoa-drive.desktop"
_link "${STOA_DIR}/scripts/health/data/stoa-health.desktop" \
      "${HOME}/.local/share/applications/stoa-health.desktop"
_link "${STOA_DIR}/scripts/health/data/stoa-hardware.desktop" \
      "${HOME}/.local/share/applications/stoa-hardware.desktop"
_link "${STOA_DIR}/scripts/system/data/stoa-locksmith.desktop" \
      "${HOME}/.local/share/applications/stoa-locksmith.desktop"
_link "${STOA_DIR}/scripts/system/data/stoa-maintain.desktop" \
      "${HOME}/.local/share/applications/stoa-maintain.desktop"
_link "${STOA_DIR}/config/android-studio/android-studio.desktop" \
      "${HOME}/.local/share/applications/android-studio.desktop"
_link "${STOA_DIR}/config/brave/brave-browser.desktop" \
      "${HOME}/.local/share/applications/brave-browser.desktop"
_link "${STOA_DIR}/config/z-library/z-library.desktop" \
      "${HOME}/.local/share/applications/z-library.desktop"
_link "${STOA_DIR}/scripts/packages/stoa-pkg-snapshot.sh"  "${HOME}/.local/bin/stoa-pkg-snapshot"
_link "${STOA_DIR}/scripts/system/stoa-gpu-setup.sh"    "${HOME}/.local/bin/stoa-gpu-setup"
_link "${STOA_DIR}/scripts/desktop/stoa-display.sh"      "${HOME}/.local/bin/stoa-display"
_link "${STOA_DIR}/scripts/system/stoa-maintain.sh"      "${HOME}/.local/bin/stoa-maintain"
_link "${STOA_DIR}/scripts/tools/stoa-history.py"     "${HOME}/.local/bin/stoa-history"
_link "${STOA_DIR}/scripts/desktop/stoa-bar.sh"           "${HOME}/.local/bin/stoa-bar"
_link "${STOA_DIR}/scripts/desktop/stoa-bar-toggle.sh"   "${HOME}/.local/bin/stoa-bar-toggle"
_link "${STOA_DIR}/scripts/tools/stoa-sync.sh"          "${HOME}/.local/bin/stoa-sync"
_link "${STOA_DIR}/scripts/tools/stoa-restore.sh"       "${HOME}/.local/bin/stoa-restore"
_link "${STOA_DIR}/scripts/ai/stoa-models-llama.sh"        "${HOME}/.local/bin/stoa-models-llama"
_link "${STOA_DIR}/scripts/ai/stoa-mcp-web.py"       "${HOME}/.local/bin/stoa-mcp-web"
_link "${STOA_DIR}/scripts/ai/stoa-models.sh"               "${HOME}/.local/bin/stoa-models"
_link "${STOA_DIR}/scripts/ai/stoa-models-ollama.py"       "${HOME}/.local/bin/stoa-models-ollama"
_link "${STOA_DIR}/scripts/ai/stoa-models-watch.py"           "${HOME}/.local/bin/stoa-models-watch"
_link "${STOA_DIR}/scripts/localai/stoa-localai.sh"            "${HOME}/.local/bin/stoa-localai"
_link "${STOA_DIR}/scripts/unsloth/stoa-unsloth.sh"            "${HOME}/.local/bin/stoa-unsloth"
_link "${STOA_DIR}/config/llama/presets.ini"          "${CONFIG_DIR}/llama/presets.ini"
_link "${STOA_DIR}/scripts/input/stoa-predict.sh"      "${HOME}/.local/bin/stoa-predict"
_link "${STOA_DIR}/scripts/input/stoa-predict.py"      "${HOME}/.local/bin/stoa-predict.py"
# Text prediction languages: start with Brazilian Portuguese and English
# (the keyboard is br/abnt2) unless a choice was already made in Stoa
# Settings. Offline, nothing is saved and prediction falls back to the
# system word list until a language is added there.
if [ ! -f "${CONFIG_DIR}/stoa/predict-languages" ]; then
    if "${STOA_DIR}/scripts/input/stoa-predict.sh" set-languages pt_br en 2>/dev/null; then
        echo -e "  ${O}[+] Text prediction languages: pt_br en${R}"
    else
        echo -e "  ${S}[~] Text prediction languages skipped (offline) — add them in Super+S → Keyboard${R}"
    fi
fi
_link "${STOA_DIR}/scripts/packages/stoa-bauh.py"          "${HOME}/.local/bin/stoa-bauh"
# Also shadow the plain `bauh` command: ~/.local/bin precedes /usr/bin in
# PATH (see shell/.zshrc, shell/.bashrc), so anyone typing `bauh` directly
# — not just Stoa Store's "Search & install" — gets the patched launcher
# instead of the AUR package's broken /usr/bin/bauh entry point.
_link "${STOA_DIR}/scripts/packages/stoa-bauh.py"          "${HOME}/.local/bin/bauh"

# Bauh config (preserves user settings): seed the default config once so
# the snap gem — which errors in the background on any machine without
# snapd installed, StoaLinux's default — starts out disabled. See
# config/bauh/config.yml for the full rationale.
BAUH_CONFIG_DIR="${CONFIG_DIR}/bauh"
mkdir -p "$BAUH_CONFIG_DIR"
if [ ! -f "${BAUH_CONFIG_DIR}/config.yml" ]; then
    cp "${STOA_DIR}/config/bauh/config.yml" "${BAUH_CONFIG_DIR}/config.yml"
    echo -e "  ${O}[+] ${BAUH_CONFIG_DIR}/config.yml${R}"
else
    echo -e "  ${S}[~] bauh/config.yml already exists (preserved)${R}"
fi

# The bins above are all symlinks to source files tracked in-tree with +x
# already set, so no chmod loop is needed here. If a source ever loses +x,
# fix it in the repo rather than papering over it at install time.

# ── DFM — Dotfile Manager (installed from the in-tree Stoa fork) ──
# The Stoa fork lives at scripts/files/stoa-dfm/ (see scripts/vendor/README.md).
# Install it editable so a `git pull` on StoaLinux propagates changes to the
# running binary, matching the symlink semantics used for every other stoa-*
# script. pipx is preferred (PEP 668 friendly); fall back to a user-local
# venv when pipx is unavailable.
DFM_SRC="${STOA_DIR}/scripts/files/stoa-dfm"
DFM_VENV="${HOME}/.local/share/dfm-venv"
DFM_BIN="${HOME}/.local/bin/dfm"

if [ -d "$DFM_SRC" ] && [ -f "${DFM_SRC}/setup.py" ]; then
    if command -v pipx &>/dev/null; then
        pipx install --force --editable "$DFM_SRC" >/dev/null
        echo -e "  ${O}[+] dfm (pipx, editable from scripts/files/stoa-dfm)${R}"
    elif command -v python3 &>/dev/null; then
        python3 -m venv "$DFM_VENV"
        "$DFM_VENV/bin/pip" install --upgrade pip >/dev/null
        "$DFM_VENV/bin/pip" install -e "$DFM_SRC" >/dev/null
        ln -sf "$DFM_VENV/bin/dfm" "$DFM_BIN"
        echo -e "  ${O}[+] dfm (venv, editable from scripts/files/stoa-dfm)${R}"
    else
        echo -e "  ${S}[!] python3 not found — skipping dfm install${R}"
    fi

    # Desktop entry so the Noctalia launcher / app grids pick it up.
    if [ -f "${DFM_SRC}/data/dfm.desktop" ]; then
        _link "${DFM_SRC}/data/dfm.desktop" \
              "${HOME}/.local/share/applications/dfm.desktop"
    fi
fi

# ── Pacman hooks (require sudo) ──
echo ""
echo -e "${F}Pacman hooks:${R}"
echo ""
HOOK_DIR="/etc/pacman.d/hooks"
if [ -d "$HOOK_DIR" ] || sudo mkdir -p "$HOOK_DIR" 2>/dev/null; then
    _sudo_copy "${STOA_DIR}/theme/pacman-hooks/stoa-pkg-snapshot.hook" "${HOOK_DIR}/stoa-pkg-snapshot.hook"
    _sudo_copy "${STOA_DIR}/theme/pacman-hooks/stoa-theme.hook"        "${HOOK_DIR}/stoa-theme.hook"
    # Both hooks run as root out of /usr/local/bin, so the programs they
    # name are installed here as root-owned copies (see _sudo_copy).
    _sudo_copy "${STOA_DIR}/scripts/packages/stoa-pkg-snapshot.sh" /usr/local/bin/stoa-pkg-snapshot 0755
    _sudo_copy "${STOA_DIR}/theme/pacman-hooks/stoa-theme-enforce" \
               /usr/local/bin/stoa-theme-enforce 0755
else
    echo -e "  ${S}[!] Could not create ${HOOK_DIR} (need sudo)${R}"
fi

# ── Polkit rules ──
# Copied, not symlinked — the one exception to how everything else here is
# installed. polkitd drops privileges to the unprivileged "polkitd" user
# before reading /etc/polkit-1/rules.d, and that user cannot follow a link
# into $HOME. Symlinked, the rule loads for nobody:
#     polkitd[N]: Error loading script /etc/polkit-1/rules.d/50-stoa-wheel.rules
# and it fails silently — the file is there, the agent answers, and not one
# wheel-group grant applies, so polkit quietly asks for a password on
# everything this rule means to allow. Confirmed on a real machine with
#     sudo -u polkitd cat /etc/polkit-1/rules.d/50-stoa-wheel.rules
#
# The cost of copying is that editing the rule no longer takes effect on a
# `git pull`; it needs another run of this script. stoa-doctor reports when
# the installed copy has drifted from the repo, so that does not go unnoticed.
POLKIT_RULES_DIR="/etc/polkit-1/rules.d"
POLKIT_RULE_SRC="${STOA_DIR}/config/polkit/50-stoa-wheel.rules"
POLKIT_RULE_DST="${POLKIT_RULES_DIR}/50-stoa-wheel.rules"
if [ -d "$POLKIT_RULES_DIR" ] || sudo mkdir -p "$POLKIT_RULES_DIR" 2>/dev/null; then
    # Remove first: `install` over a symlink would follow it and write
    # straight back into the repo checkout.
    if sudo test -L "$POLKIT_RULE_DST"; then
        sudo rm -f "$POLKIT_RULE_DST"
        echo -e "  ${S}[~] Replaced the polkit rule symlink — polkitd could not read it.${R}"
    fi
    if sudo cmp -s "$POLKIT_RULE_SRC" "$POLKIT_RULE_DST" 2>/dev/null; then
        echo -e "  ${S}[~] Polkit wheel rules already current.${R}"
    else
        sudo install -m 0644 -o root -g root "$POLKIT_RULE_SRC" "$POLKIT_RULE_DST"
        echo -e "  ${O}[+] Polkit wheel rules installed${R}"
    fi
else
    echo -e "  ${S}[!] Could not install polkit rules (need sudo)${R}"
fi

# ── Polkit PAM service ──
# On some Arch installs — confirmed live on a real machine, not
# theoretical — the polkit package does not ship /etc/pam.d/polkit-1 at
# all (pacman -Qkk polkit agrees nothing is missing from its own
# manifest: it genuinely never lists that file, so reinstalling the
# package changes nothing). Without a service file, PAM routes every
# polkit authentication through /etc/pam.d/other, which on a stock Arch
# install is `pam_deny.so` across the board — a deliberate deny-
# everything fallback for services with no config of their own. Trying to
# interactively authenticate against a stack that is unconditional denial
# has no real conversation to have, so libpam reports it as a conversation
# failure regardless of the password typed — indistinguishable from a
# broken prompt, not a wrong password.
#
# A real file (not a symlink into this repo, unlike the wheel rules
# above) for the same reason /etc/pam.d/greetd is a real file: PAM
# resolution happens too early/broadly to depend on a symlink resolving
# into a user's home directory, which is one more thing that can be
# unavailable at exactly the moment authentication needs it. Only created
# when missing — an existing file (a future Arch update shipping one, or
# a deliberate local customization) is left alone.
POLKIT_PAM="/etc/pam.d/polkit-1"
if [ ! -f "$POLKIT_PAM" ]; then
    sudo tee "$POLKIT_PAM" >/dev/null <<'EOF'
#%PAM-1.0
auth        include      system-auth
account     include      system-auth
password    include      system-auth
session     include      system-auth
EOF
    echo -e "  ${O}[+] ${POLKIT_PAM} created (was missing — polkit auth was silently falling back to deny-all)${R}"
fi

# ── Repair: boot cleanup left in the user's crontab ──
# A @reboot cleanup line in *this user's* crontab runs unprivileged with
# no terminal attached. Every sudo inside it is then a PAM authentication
# attempt with no way to prompt, which PAM logs as "conversation failed"
# and pam_faillock counts as a failed login. Arch's default deny=3 with
# unlock_time=600 means three of them lock the account for ten minutes —
# and since they fire at boot, the lock is waiting at the login screen
# before you have typed anything. Confirmed on a real machine: nine sudo
# calls per boot, greetd answering pam_authenticate: AUTH_ERR.
#
# The scheduler in scripts/system/stoa-maintain.sh no longer writes such a line
# (it installs a root systemd unit instead), but an entry written by an
# older release — or by the vendored BRCS.sh this repo derives from,
# which named its own path — survives every upgrade untouched. Strip it
# here, where it costs one grep per install and heals a machine whose
# owner has no reason to suspect their crontab.
#
# Deliberately narrow: only lines naming one of these three cleanup
# entry points are removed, so anything else in the crontab is left
# exactly as it was.
LEGACY_CRON_RE='stoa-maintain|BRCS\.sh|brcs-cleanup'
if command -v crontab >/dev/null 2>&1 \
   && crontab -l 2>/dev/null | grep -qE "$LEGACY_CRON_RE"; then
    crontab -l 2>/dev/null | grep -vE "$LEGACY_CRON_RE" | crontab -
    echo -e "  ${O}[+] Removed a boot-cleanup entry from your crontab — it could not${R}"
    echo -e "  ${O}    authenticate and was locking the login screen every boot.${R}"
    if command -v faillock >/dev/null 2>&1; then
        faillock --user "$(id -un)" --reset 2>/dev/null \
            && echo -e "  ${O}[+] Cleared the pam_faillock counter it had run up.${R}"
    fi
fi

# ── Default terminal for "Terminal=true" apps ──
# Opening a text file from Thunar picks an editor through GIO; when that is
# a terminal app (nvim), GIO needs a terminal and only knows a fixed list
# that has no kitty — hence "Unable to find terminal required for
# application". GIO asks xdg-terminal-exec first, and this file tells it to
# use kitty. Left alone when it already exists.
if [ ! -f "${CONFIG_DIR}/xdg-terminals.list" ]; then
    echo "kitty.desktop" > "${CONFIG_DIR}/xdg-terminals.list"
    echo -e "  ${O}[+] xdg-terminals.list (kitty)${R}"
fi

# ── XDG MIME defaults ──
MIME_DIR="${HOME}/.local/share/applications"
mkdir -p "$MIME_DIR"
if [ ! -f "${MIME_DIR}/mimeapps.list" ]; then
    cat > "${MIME_DIR}/mimeapps.list" <<'MIME'
[Default Applications]
text/html=brave-browser.desktop
x-scheme-handler/http=brave-browser.desktop
x-scheme-handler/https=brave-browser.desktop
x-scheme-handler/about=brave-browser.desktop
x-scheme-handler/unknown=brave-browser.desktop
x-scheme-handler/mailto=betterbird.desktop
message/rfc822=betterbird.desktop
text/plain=dev.zed.Zed.desktop
text/x-python=dev.zed.Zed.desktop
text/x-csrc=dev.zed.Zed.desktop
text/x-chdr=dev.zed.Zed.desktop
text/x-c++src=dev.zed.Zed.desktop
text/x-java=dev.zed.Zed.desktop
text/x-shellscript=dev.zed.Zed.desktop
text/x-script.python=dev.zed.Zed.desktop
application/javascript=dev.zed.Zed.desktop
application/json=dev.zed.Zed.desktop
application/x-yaml=dev.zed.Zed.desktop
application/xml=dev.zed.Zed.desktop
application/toml=dev.zed.Zed.desktop
text/x-rust=dev.zed.Zed.desktop
text/x-go=dev.zed.Zed.desktop
text/markdown=obsidian.desktop
application/vnd.openxmlformats-officedocument.wordprocessingml.document=onlyoffice-desktopeditors.desktop
application/vnd.openxmlformats-officedocument.spreadsheetml.sheet=onlyoffice-desktopeditors.desktop
application/vnd.openxmlformats-officedocument.presentationml.presentation=onlyoffice-desktopeditors.desktop
application/msword=onlyoffice-desktopeditors.desktop
application/vnd.ms-excel=onlyoffice-desktopeditors.desktop
application/vnd.ms-powerpoint=onlyoffice-desktopeditors.desktop
application/vnd.oasis.opendocument.text=onlyoffice-desktopeditors.desktop
application/vnd.oasis.opendocument.spreadsheet=onlyoffice-desktopeditors.desktop
application/vnd.oasis.opendocument.presentation=onlyoffice-desktopeditors.desktop
application/pdf=org.pwmt.zathura.desktop
image/png=imv.desktop
image/jpeg=imv.desktop
image/gif=imv.desktop
image/webp=imv.desktop
video/mp4=mpv.desktop
video/x-matroska=mpv.desktop
video/webm=mpv.desktop
audio/mpeg=mpv.desktop
audio/flac=mpv.desktop
audio/ogg=mpv.desktop
application/epub+zip=calibre-ebook-viewer.desktop
application/x-mobipocket-ebook=calibre-ebook-viewer.desktop
application/x-fictionbook+xml=calibre-ebook-viewer.desktop
application/x-cbz=YACReader.desktop
application/x-cbr=YACReader.desktop
application/x-cb7=YACReader.desktop
application/vnd.comicbook+zip=YACReader.desktop
application/vnd.comicbook-rar=YACReader.desktop
inode/directory=thunar.desktop
MIME
    echo -e "  ${O}[+] mimeapps.list${R}"
fi

# Zed replaced VS Code as the code editor. A mimeapps.list written before
# that still sends source files to code.desktop; repoint just those entries.
# ~/.config/mimeapps.list wins over the one above, so fix it too.
for _mime in "${MIME_DIR}/mimeapps.list" "${CONFIG_DIR}/mimeapps.list"; do
    if [ -f "$_mime" ] && grep -qE '(=|;)code\.desktop(;|$)' "$_mime"; then
        sed -i -E 's/(=|;)code\.desktop(;|$)/\1dev.zed.Zed.desktop\2/g' "$_mime"
        echo -e "  ${O}[+] ${_mime/#$HOME/\~}: code files now open in Zed${R}"
    fi
done

# Brave override — bypass libsecret/gnome-keyring so the browser never
# prompts for the keyring password. The local override shadows the system
# brave-browser.desktop in the Noctalia launcher, mimeapps, and xdg-open.
# Written every run
# so a Brave package update can't silently reintroduce the prompt.
#
# Icon=brave-desktop, NOT brave-browser: brave-bin installs its PNGs as
# /usr/share/icons/hicolor/<size>/apps/brave-desktop.png and its own desktop
# entry points at that name. Because this override shadows the packaged entry,
# the wrong name here is the only thing the launcher ever sees — which is why
# Brave rendered the generic placeholder tile in Noctalia.
BRAVE_DESKTOP="${MIME_DIR}/brave-browser.desktop"
cat > "$BRAVE_DESKTOP" <<'BRAVE'
[Desktop Entry]
Version=1.0
Name=Brave Web Browser
GenericName=Web Browser
Comment=Access the Internet
Exec=brave --password-store=basic --enable-features=UseOzonePlatform --ozone-platform=wayland --enable-wayland-ime --wayland-text-input-version=3 %U
StartupNotify=true
Terminal=false
Icon=brave-desktop
Type=Application
Categories=Network;WebBrowser;
MimeType=application/pdf;application/rdf+xml;application/rss+xml;application/xhtml+xml;application/xhtml_xml;application/xml;image/gif;image/jpeg;image/png;image/webp;text/html;text/xml;x-scheme-handler/http;x-scheme-handler/https;
Actions=new-window;new-private-window;

[Desktop Action new-window]
Name=New Window
Exec=brave --password-store=basic --enable-features=UseOzonePlatform --ozone-platform=wayland --enable-wayland-ime --wayland-text-input-version=3

[Desktop Action new-private-window]
Name=New Incognito Window
Exec=brave --password-store=basic --enable-features=UseOzonePlatform --ozone-platform=wayland --enable-wayland-ime --wayland-text-input-version=3 --incognito
BRAVE
echo -e "  ${O}[+] brave-browser.desktop (--password-store=basic)${R}"
# --enable-wayland-ime --wayland-text-input-version=3 (above, and in the
# Super+B binds): Chromium only talks to a Wayland input method through
# text-input-v3 with these, and stoa-predict is one. Obsidian is Electron;
# Arch's launcher appends ~/.config/obsidian/user-flags.conf to its argv.
OBSIDIAN_FLAGS="${CONFIG_DIR}/obsidian/user-flags.conf"
if ! grep -qs -- "--enable-wayland-ime" "$OBSIDIAN_FLAGS"; then
    mkdir -p "$(dirname "$OBSIDIAN_FLAGS")"
    printf '%s\n' "--enable-wayland-ime" "--wayland-text-input-version=3" >> "$OBSIDIAN_FLAGS"
    echo -e "  ${O}[+] obsidian user-flags.conf (Wayland input method)${R}"
fi

echo ""
echo -e "${F}Shell configuration:${R}"
echo ""

echo -e "  ${S}Shell files are not linked automatically.${R}"
echo -e "  ${S}To use, add to the end of your .zshrc or .bashrc:${R}"
echo ""
echo -e "  ${B}Zsh:${R}  source ${STOA_DIR}/shell/.zshrc"
echo -e "  ${B}Bash:${R} source ${STOA_DIR}/shell/.bashrc"
echo ""

echo -e "  ${O}Done! The path of the wise is prepared.${R}"
echo ""
