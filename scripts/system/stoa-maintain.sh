#!/bin/bash
# ╔══════════════════════════════════════════════════════════════╗
# ║  STOA LINUX — System Maintenance (BRCS)                     ║
# ║  "Order your mind, order your world." — Marcus Aurelius      ║
# ║                                                              ║
# ║  Backup, Restore, Cleanup & Schedule.                        ║
# ║  Based on BRCS.sh by Victor G. Schneider (GPL-3.0)          ║
# ╚══════════════════════════════════════════════════════════════╝
#
# USAGE:
#   stoa-maintain                          # Interactive menu
#   stoa-maintain --backup                 # Backup all configs
#   stoa-maintain --restore backup.zip     # Restore all from backup
#   stoa-maintain --restore-interactive backup.zip  # Restore with prompts
#   stoa-maintain --cleanup                # Full system cleanup
#   stoa-maintain --dry-run --cleanup      # Preview cleanup actions
#   stoa-maintain --cleanup --unattended   # Safe subset (what the boot job runs)
#   stoa-maintain --cleanup --cache-days 30  # Stale caches: idle 30+ days (default 14)
#   stoa-maintain --list backup.zip        # Show backup contents
#   stoa-maintain --schedule               # Schedule cleanup at boot

# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.

VERSION="2.3.0-stoa"

# ── Colors (Stoa palette) ──
B='\033[38;2;196;154;92m'    # Bronze
S='\033[38;2;110;106;98m'    # Stone
F='\033[38;2;212;207;196m'   # Foreground
O='\033[38;2;138;154;108m'   # Olive
T='\033[38;2;179;107;90m'    # Terracotta
R='\033[0m'                   # Reset

# ── Globals ──
MY_HOSTNAME="${HOSTNAME:-$(hostname 2>/dev/null || cat /etc/hostname 2>/dev/null || echo unknown)}"
TODAY=$(date +%Y%m%d)
# Anchored to $HOME like the log below it: unanchored, the backup landed
# in whatever directory you happened to run from — and stoa-settings'
# restore browser and the health widget both only ever look in $HOME,
# so those backups were invisible to the rest of the system.
# Resolve through the install-time symlink so ~/.local/bin/stoa-maintain
# still finds the shared path definitions in-tree — same trick stoa-store
# uses for its modules.
_STOA_LIB="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../lib"
if [ ! -r "$_STOA_LIB/stoa-paths.sh" ]; then
    echo "stoa-maintain: missing $_STOA_LIB/stoa-paths.sh" >&2
    exit 1
fi
# shellcheck source=lib/stoa-paths.sh
source "$_STOA_LIB/stoa-paths.sh"

arq="$STOA_BACKUP_DIR/$MY_HOSTNAME.confs.$TODAY.zip"
log="$STOA_LOG_DIR/backup_$TODAY.log"
USER_DIR="$HOME"
DRY_RUN=0

# ── Detect package manager ──
detect_pkg_manager() {
    if command -v pacman >/dev/null 2>&1; then
        echo "pacman"
    elif command -v apt-get >/dev/null 2>&1; then
        echo "apt"
    elif command -v dnf >/dev/null 2>&1; then
        echo "dnf"
    elif command -v yum >/dev/null 2>&1; then
        echo "yum"
    elif command -v zypper >/dev/null 2>&1; then
        echo "zypper"
    elif command -v apk >/dev/null 2>&1; then
        echo "apk"
    else
        echo "unknown"
    fi
}

PKG_MANAGER=$(detect_pkg_manager)

# ── Helpers ──

log_msg() {
    local level="$1"; shift
    local ts
    ts=$(date '+%Y-%m-%d %H:%M:%S')
    local color=""
    case "$level" in
        INFO)  color="$O" ;;
        WARN)  color="$B" ;;
        ERROR) color="$T" ;;
    esac
    printf "${color}  [%s] [%s]${R} %s\n" "$ts" "$level" "$*"
    echo "[$ts] [$level] $*" >> "$log" 2>/dev/null
}

run_cmd() {
    if [ "$DRY_RUN" -eq 1 ]; then
        log_msg INFO "[DRY-RUN] Would execute: $*"
        return 0
    else
        "$@"
    fi
}

# ── Cleanup scope ──
# "full" is every step, for a person watching it run. "safe" is what a
# scheduled, unattended run is allowed to do on its own: delete garbage and
# change nothing else. It leaves out the system upgrade and orphan removal
# (those alter what is installed, unwatched), old-kernel removal, docker
# prune (stopped containers are someone's work), and the Steam step —
# the shader cache is regenerable, but rebuilding it costs a stuttering
# first launch per game, so wiping it every boot is worse than useless.
#
# "user" is for a machine you do not administer: no sudo at all. Only the
# steps that touch your own files, plus the per-user variants of the two
# that have one — flatpak's user installation and your own journal. The
# package manager, snap, the kernels and the system journal are not yours
# to clean, so they are skipped rather than attempted.
# The scratch directories the temp step sweeps. Overridable so the step
# can be exercised against a sandbox: it deletes files, and a test suite
# pointed at the real /tmp is one broken guard away from sweeping the
# developer's machine.
STOA_TMP_DIRS="${STOA_TMP_DIRS:-/tmp /var/tmp}"

# ── Stale caches ──
# A cache directory nothing has touched in this long belongs to a program
# you stopped using, or removed and whose cache outlived it. Age is the
# only honest signal: a directory name under ~/.cache rarely matches a
# binary name, so "is it still installed" cannot be asked reliably, but
# "has anything written here since April" can.
STOA_STALE_CACHE_DAYS="${STOA_STALE_CACHE_DAYS:-14}"

# Regenerable but *expensive* — model weights, browser binaries, compiler
# output. Age alone is not reason enough to throw away gigabytes of
# re-download, the same reasoning that keeps the Go module cache out.
_STALE_CACHE_KEEP=" huggingface torch ms-playwright pre-commit go-build bazel ccache "

CLEANUP_SCOPE="full"
_SAFE_STEPS=" clean flatpak journal stoa tmp "
_USER_STEPS=" flatpak journal docker steam usercache stalecache stoa tmp "

_step() {
    case "$CLEANUP_SCOPE" in
        full) return 0 ;;
        safe) case "$_SAFE_STEPS" in *" $1 "*) return 0 ;; esac ;;
        user) case "$_USER_STEPS" in *" $1 "*) return 0 ;; esac ;;
    esac
    return 1
}

# True when this run must not invoke sudo even once.
_user_scope() { [ "$CLEANUP_SCOPE" = "user" ]; }

_explain_user_scope() {
    log_msg INFO "Unprivileged run: skipping the package manager, snap, old kernels"
    log_msg INFO "and the system journal — those need root. Cleaning your own files."
}

check_root() {
    [ "$(id -u)" -eq 0 ] && return 0

    if ! command -v sudo >/dev/null 2>&1; then
        log_msg ERROR "Needs root and sudo is not installed."
        log_msg ERROR "To clean only your own files instead: --cleanup --user"
        return 1
    fi

    # --dry-run executes nothing, so there is no sudo to fail and no
    # faillock counter to trip. Let a piped preview through: refusing it
    # would make the one mode that is safe to run unattended the one mode
    # you could not.
    [ "$DRY_RUN" -eq 1 ] && return 0

    # Unattended and unprivileged is the dangerous combination. Every sudo
    # below would be a PAM auth attempt with no terminal to prompt on; PAM
    # logs each as "conversation failed" and pam_faillock counts it. Three
    # is the Arch default, and the account is then locked for ten minutes
    # — at the login screen, on the next boot. Refuse once, loudly, rather
    # than trip that.
    if ! sudo -n true 2>/dev/null && [ ! -t 0 ]; then
        log_msg ERROR "Needs root, but there is no terminal to ask for a password."
        log_msg ERROR "Run it as root, or grant this user a NOPASSWD sudoers rule."
        log_msg ERROR "To clean only your own files instead: --cleanup --user"
        return 1
    fi
    return 0
}

# Signal trap for temp file cleanup
_BRCS_TEMPFILES=()
_brcs_cleanup() {
    for f in "${_BRCS_TEMPFILES[@]}"; do
        [ -e "$f" ] && rm -rf "$f"
    done
}

collect_files() {
    local dir="$1" owner="${2:-}"
    _collected_files=()
    # With an owner, only that user's files. /tmp is shared: without root
    # someone else's files are not ours to delete, and trying just prints
    # a permission error per file.
    local -a pred=(-type f)
    [ -n "$owner" ] && pred+=(-user "$owner")
    while IFS= read -r -d '' f; do
        _collected_files+=("$f")
    done < <(find "$dir" "${pred[@]}" -print0 2>/dev/null)
}

progress_bar() {
    local total=$1
    local current=$2
    local bar_length=30

    if [ "$total" -eq 0 ]; then
        percent=100
        filled=$bar_length
        empty=0
    else
        percent=$((current * 100 / total))
        filled=$((bar_length * percent / 100))
        empty=$((bar_length - filled))
    fi

    local bar_fill="" bar_empty=""
    local i
    for ((i = 0; i < filled; i++)); do bar_fill+="█"; done
    for ((i = 0; i < empty; i++)); do bar_empty+="░"; done

    printf "\r  ${B}[${O}%s${S}%s${B}]${R} %3d%%" "$bar_fill" "$bar_empty" "$percent"
    [ "$current" -eq "$total" ] && echo
}

search_files() {
    local pattern="$1"
    if command -v locate >/dev/null 2>&1; then
        locate "$pattern" 2>/dev/null
    else
        find /etc "$USER_DIR" -xdev -name "*${pattern}" -type f 2>/dev/null
    fi
}

get_repo_patterns() {
    case "$PKG_MANAGER" in
        apt)    echo "/etc/apt/sources.list /etc/apt/sources.list.d" ;;
        dnf|yum) echo "/etc/yum.repos.d" ;;
        pacman) echo "/etc/pacman.conf /etc/pacman.d" ;;
        zypper) echo "/etc/zypp/repos.d" ;;
        apk)    echo "/etc/apk/repositories" ;;
        *)      echo "" ;;
    esac
}

get_disk_used_kb() {
    # Measure the filesystem holding what we are about to clean. An
    # unprivileged run only ever touches $HOME, which on a managed machine
    # is very often a different mount from / — reporting on / there would
    # have said "no measurable space freed" every time.
    df "${1:-/}" 2>/dev/null | awk 'NR==2{print $3}'
}

# ── Backup ──

backup_configs() {
    stoa_paths_init
    log_msg INFO "Starting backup..."

    if ! command -v zip >/dev/null 2>&1; then
        log_msg ERROR "'zip' is not installed. Please install it first."
        return 1
    fi

    local repo_patterns
    repo_patterns=$(get_repo_patterns)

    local total=0 count=0
    local all_files=""

    for ext in .conf .ini .rules; do
        local found
        found=$(search_files "$ext" | grep '/etc/')
        [ -n "$found" ] && all_files+="$found"$'\n'
    done

    local found_sh
    found_sh=$(search_files ".sh" | grep '\.sh$' | grep "$USER_DIR")
    [ -n "$found_sh" ] && all_files+="$found_sh"$'\n'

    for sysfile in /etc/fstab /etc/default/grub /etc/default/limine /boot/limine.conf /boot/limine/limine.conf /boot/efi/limine.conf /boot/loader/loader.conf /efi/loader/loader.conf /etc/kernel/cmdline /etc/hostname /etc/resolv.conf /etc/hosts /etc/locale.conf /etc/vconsole.conf /etc/environment; do
        [ -f "$sysfile" ] && all_files+="$sysfile"$'\n'
    done

    for repo_path in $repo_patterns; do
        if [ -f "$repo_path" ]; then
            all_files+="$repo_path"$'\n'
        elif [ -d "$repo_path" ]; then
            local repo_files
            repo_files=$(find "$repo_path" -type f 2>/dev/null)
            [ -n "$repo_files" ] && all_files+="$repo_files"$'\n'
        fi
    done

    for dotfile in .bashrc .bash_profile .bash_aliases .profile .zshrc .zprofile .vimrc .nanorc .gitconfig .tmux.conf .inputrc .wgetrc .curlrc; do
        [ -f "$USER_DIR/$dotfile" ] && all_files+="$USER_DIR/$dotfile"$'\n'
    done

    if [ -d "$USER_DIR/.config" ]; then
        local cfg_files
        cfg_files=$(find "$USER_DIR/.config" -maxdepth 3 -type f \( -name '*.conf' -o -name '*.ini' -o -name '*.yml' -o -name '*.yaml' \) 2>/dev/null)
        [ -n "$cfg_files" ] && all_files+="$cfg_files"$'\n'
    fi

    for crontab_path in "/var/spool/cron/crontabs/$(whoami)" "/var/spool/cron/$(whoami)" /etc/crontab; do
        [ -f "$crontab_path" ] && all_files+="$crontab_path"$'\n'
    done
    if [ -d /etc/cron.d ]; then
        local cron_files
        cron_files=$(find /etc/cron.d -type f 2>/dev/null)
        [ -n "$cron_files" ] && all_files+="$cron_files"$'\n'
    fi

    for unit_dir in /etc/systemd/system /etc/systemd/user "$USER_DIR/.config/systemd/user"; do
        if [ -d "$unit_dir" ]; then
            local unit_files
            unit_files=$(find "$unit_dir" -maxdepth 2 -type f \( -name '*.service' -o -name '*.timer' -o -name '*.mount' -o -name '*.target' -o -name '*.socket' \) 2>/dev/null)
            [ -n "$unit_files" ] && all_files+="$unit_files"$'\n'
        fi
    done

    for ssh_file in "$USER_DIR/.ssh/config" "$USER_DIR/.ssh/authorized_keys" /etc/ssh/sshd_config /etc/ssh/ssh_config; do
        [ -f "$ssh_file" ] && all_files+="$ssh_file"$'\n'
    done

    for fw_file in /etc/iptables/rules.v4 /etc/iptables/rules.v6 /etc/nftables.conf /etc/firewalld/firewalld.conf /etc/ufw/ufw.conf; do
        [ -f "$fw_file" ] && all_files+="$fw_file"$'\n'
    done
    if [ -d /etc/firewalld/zones ]; then
        local fwz
        fwz=$(find /etc/firewalld/zones -type f 2>/dev/null)
        [ -n "$fwz" ] && all_files+="$fwz"$'\n'
    fi

    for net_dir in /etc/NetworkManager/system-connections /etc/netplan /etc/sysconfig/network-scripts /etc/systemd/network; do
        if [ -d "$net_dir" ]; then
            local net_files
            net_files=$(find "$net_dir" -type f 2>/dev/null)
            [ -n "$net_files" ] && all_files+="$net_files"$'\n'
        fi
    done

    # Credentials stay out of an archive that is world-readable by default and
    # gets copied around: cloud tokens (rclone), the GitHub login, Wi-Fi keys.
    all_files=$(echo "$all_files" | sort -u | sed '/^$/d' \
        | grep -vE '/rclone/rclone\.conf$|/gh/hosts\.yml$|/NetworkManager/system-connections/')

    if [ -z "$all_files" ]; then
        log_msg WARN "No configuration files found."
        return 1
    fi

    local line_count
    line_count=$(echo "$all_files" | wc -l)
    total=$line_count

    local _old_umask
    _old_umask=$(umask)
    umask 077   # the archive is for its owner only
    echo "$all_files" | while IFS= read -r filepath; do
        echo "$filepath"
        count=$((count + 1))
        progress_bar "$total" "$count" >&2
    done | zip "$arq" -r -9 -@ >> "$log" 2>&1
    umask "$_old_umask"

    local file_count
    file_count=$(echo "$all_files" | wc -l)
    local archive_size
    archive_size=$(du -h "$arq" 2>/dev/null | cut -f1)

    log_msg INFO "Backup saved as: $arq ($file_count files, $archive_size)"
}

# ── List backup contents ──

list_backup_contents() {
    local backup_file="${1:-}"
    [ -z "$backup_file" ] && read -r -p "  Enter the path to the backup file (.zip): " backup_file
    [ ! -f "$backup_file" ] && log_msg ERROR "File not found: $backup_file" && return 1

    if ! unzip -t "$backup_file" >/dev/null 2>&1; then
        log_msg ERROR "Invalid or corrupted zip file: $backup_file"
        return 1
    fi

    log_msg INFO "Contents of: $backup_file"
    unzip -l "$backup_file"
}

# Put one extracted file back. Files under $HOME are the user's own: copy them
# as the user, keeping the mode. Anything else (/etc…) needs root.
_restore_file() {
    local src="$1" dest="$2"
    case "$dest" in
        "$HOME"/*) mkdir -p "$(dirname "$dest")" && cp -p "$src" "$dest" ;;
        *)         sudo mkdir -p "$(dirname "$dest")" && sudo cp -p "$src" "$dest" ;;
    esac
}

# ── Restore (interactive) ──

restore_interactive() {
    check_root || return 1

    local backup_file="${1:-}"
    [ -z "$backup_file" ] && read -r -p "  Enter the path to the backup file (.zip): " backup_file
    [ ! -f "$backup_file" ] && log_msg ERROR "File not found." && return 1

    if ! command -v unzip >/dev/null 2>&1; then
        log_msg ERROR "'unzip' is not installed. Please install it first."
        return 1
    fi

    if ! unzip -t "$backup_file" >/dev/null 2>&1; then
        log_msg ERROR "Invalid or corrupted zip file."
        return 1
    fi

    local TMPDIR_RESTORE
    TMPDIR_RESTORE=$(mktemp -d)
    _BRCS_TEMPFILES+=("$TMPDIR_RESTORE")
    unzip -o "$backup_file" -d "$TMPDIR_RESTORE" >/dev/null

    collect_files "$TMPDIR_RESTORE"
    local files=("${_collected_files[@]}")
    local total=${#files[@]}
    local count=0

    stoa_paths_init
    local pre_restore_backup="$STOA_BACKUP_DIR/pre_restore_$(date +%Y%m%d_%H%M%S).zip"
    local existing_targets=()
    for FILE in "${files[@]}"; do
        local DEST="/${FILE#"$TMPDIR_RESTORE"/}"
        [ -f "$DEST" ] && existing_targets+=("$DEST")
    done
    if [ ${#existing_targets[@]} -gt 0 ] && command -v zip >/dev/null 2>&1; then
        log_msg INFO "Creating safety backup: $pre_restore_backup"
        zip -q "$pre_restore_backup" "${existing_targets[@]}" 2>/dev/null || true
    fi

    log_msg INFO "Restoring files (interactive)..."
    for FILE in "${files[@]}"; do
        DEST="/${FILE#"$TMPDIR_RESTORE"/}"

        if [ -f "$DEST" ]; then
            echo -e "  ${S}--- Changes for $DEST ---${R}"
            diff --color=auto "$DEST" "$FILE" 2>/dev/null && echo -e "  ${S}(no changes)${R}" || true
            echo -e "  ${S}---${R}"
        else
            echo -e "  ${B}--- New file: $DEST ---${R}"
        fi

        echo -e "  ${F}Restore $DEST? [y/N]${R}"
        read -r CONF
        if [[ "$CONF" =~ ^[Yy]$ ]]; then
            if _restore_file "$FILE" "$DEST"; then
                log_msg INFO "Restored: $DEST"
            else
                log_msg ERROR "Could not restore: $DEST"
            fi
        else
            log_msg INFO "Skipped: $DEST"
        fi
        count=$((count+1))
        progress_bar "$total" "$count"
    done
    rm -rf "$TMPDIR_RESTORE"
    log_msg INFO "Restore complete."
}

# Backward-compatible alias
restaurar_configs() { restore_interactive "$@"; }

# ── Restore all (no prompt) ──

restore_all() {
    check_root || return 1

    local backup_file="${1:-}"
    [ -z "$backup_file" ] && read -r -p "  Enter the path to the backup file (.zip): " backup_file
    [ ! -f "$backup_file" ] && log_msg ERROR "File not found." && return 1

    if ! command -v unzip >/dev/null 2>&1; then
        log_msg ERROR "'unzip' is not installed. Please install it first."
        return 1
    fi

    if ! unzip -t "$backup_file" >/dev/null 2>&1; then
        log_msg ERROR "Invalid or corrupted zip file."
        return 1
    fi

    local TMPDIR_RESTORE
    TMPDIR_RESTORE=$(mktemp -d)
    _BRCS_TEMPFILES+=("$TMPDIR_RESTORE")
    unzip -o "$backup_file" -d "$TMPDIR_RESTORE" >/dev/null

    collect_files "$TMPDIR_RESTORE"
    local files=("${_collected_files[@]}")
    local total=${#files[@]}
    local count=0

    stoa_paths_init
    local pre_restore_backup="$STOA_BACKUP_DIR/pre_restore_$(date +%Y%m%d_%H%M%S).zip"
    local existing_targets=()
    for FILE in "${files[@]}"; do
        local DEST="/${FILE#"$TMPDIR_RESTORE"/}"
        [ -f "$DEST" ] && existing_targets+=("$DEST")
    done
    if [ ${#existing_targets[@]} -gt 0 ] && command -v zip >/dev/null 2>&1; then
        log_msg INFO "Creating safety backup: $pre_restore_backup"
        zip -q "$pre_restore_backup" "${existing_targets[@]}" 2>/dev/null || true
    fi

    log_msg INFO "Restoring all files..."
    for FILE in "${files[@]}"; do
        DEST="/${FILE#"$TMPDIR_RESTORE"/}"
        if _restore_file "$FILE" "$DEST"; then
            log_msg INFO "Restored: $DEST"
        else
            log_msg ERROR "Could not restore: $DEST"
        fi
        count=$((count+1))
        progress_bar "$total" "$count"
    done
    rm -rf "$TMPDIR_RESTORE"
    log_msg INFO "Full restore complete."
}

# Backward-compatible alias
restaurar_tudo() { restore_all "$@"; }

# ── Package manager wrappers ──

pkg_update() {
    case "$PKG_MANAGER" in
        apt)    run_cmd sudo apt-get update && run_cmd sudo apt-get upgrade -y ;;
        dnf)    run_cmd sudo dnf upgrade --refresh -y ;;
        yum)    run_cmd sudo yum update -y ;;
        pacman) run_cmd sudo pacman -Syu --noconfirm ;;
        zypper) run_cmd sudo zypper refresh && run_cmd sudo zypper update -y ;;
        apk)    run_cmd sudo apk update && run_cmd sudo apk upgrade ;;
        *)      log_msg WARN "Unknown package manager, skipping update." ;;
    esac
}

pkg_clean() {
    case "$PKG_MANAGER" in
        apt)
            run_cmd sudo apt-get clean
            run_cmd sudo apt-get autoclean
            ;;
        dnf)    run_cmd sudo dnf clean all ;;
        yum)    run_cmd sudo yum clean all ;;
        pacman)
            if command -v paccache >/dev/null 2>&1; then
                run_cmd sudo paccache -rk1
            else
                run_cmd sudo pacman -Sc --noconfirm
            fi
            ;;
        zypper) run_cmd sudo zypper clean --all ;;
        apk)    run_cmd sudo apk cache clean 2>/dev/null ;;
        *)      log_msg WARN "Unknown package manager, skipping clean." ;;
    esac
}

pkg_autoremove() {
    case "$PKG_MANAGER" in
        apt)
            run_cmd sudo apt-get autoremove -y
            if command -v deborphan >/dev/null 2>&1; then
                # run_cmd is a shell function, so it cannot be exec'd by
                # xargs — collect the names and pass them as arguments.
                local orphaned
                mapfile -t orphaned < <(deborphan 2>/dev/null)
                [ "${#orphaned[@]}" -gt 0 ] && \
                    run_cmd sudo apt-get -y remove --purge "${orphaned[@]}"
                mapfile -t orphaned < <(deborphan --guess-data 2>/dev/null)
                [ "${#orphaned[@]}" -gt 0 ] && \
                    run_cmd sudo apt-get -y remove --purge "${orphaned[@]}"
            fi
            if command -v localepurge >/dev/null 2>&1; then
                run_cmd sudo localepurge
            fi
            ;;
        dnf)    run_cmd sudo dnf autoremove -y ;;
        yum)    run_cmd sudo yum autoremove -y 2>/dev/null || run_cmd sudo package-cleanup --leaves -y 2>/dev/null ;;
        pacman)
            local orphans
            orphans=$(pacman -Qdtq 2>/dev/null)
            if [ -n "$orphans" ]; then
                echo "$orphans" | run_cmd sudo pacman -Rns --noconfirm - 2>/dev/null
            fi
            ;;
        zypper)
            local unneeded
            mapfile -t unneeded < <(zypper packages --unneeded 2>/dev/null \
                | awk -F'|' 'NR>4 {gsub(/ /, "", $3); if ($3 != "") print $3}')
            [ "${#unneeded[@]}" -gt 0 ] && run_cmd sudo zypper remove -y "${unneeded[@]}"
            ;;
        apk)    : ;;
        *)      log_msg WARN "Unknown package manager, skipping autoremove." ;;
    esac
}

# ── Full cleanup ──

full_cleanup() {
    # An unprivileged run never calls sudo, so there is nothing to
    # authenticate and nothing for pam_faillock to count.
    if ! _user_scope; then
        check_root || return 1
    fi
    log_msg INFO "Starting ${CLEANUP_SCOPE} cleanup..."
    _user_scope && _explain_user_scope

    # Only $HOME is touched unprivileged, and it is often its own mount.
    local measure="/"
    _user_scope && measure="$HOME"
    local space_before
    space_before=$(get_disk_used_kb "$measure")

    local steps
    case "$CLEANUP_SCOPE" in
        safe) steps=("clean" "flatpak" "journal" "stoa" "tmp") ;;
        user) steps=("flatpak" "journal" "docker" "steam" "usercache" \
                     "stalecache" "stoa" "tmp") ;;
        *)    steps=("update" "clean" "autoremove" "snap" "flatpak" "journal" \
                     "kernels" "docker" "steam" "usercache" "stalecache" \
                     "stoa" "tmp") ;;
    esac
    local total=${#steps[@]}
    local count=0

    if _step update; then
        pkg_update
        count=$((count+1)); progress_bar "$total" "$count"
    fi

    if _step clean; then
        pkg_clean
        count=$((count+1)); progress_bar "$total" "$count"
    fi

    if _step autoremove; then
        pkg_autoremove
        count=$((count+1)); progress_bar "$total" "$count"
    fi

    if _step snap; then
      if command -v snap >/dev/null 2>&1; then
        run_cmd sudo snap set system refresh.retain=2 2>/dev/null
        if [ "$DRY_RUN" -eq 0 ]; then
            snap list --all 2>/dev/null | awk '/disabled/{print $1, $2}' | while read -r snapname revision; do
                sudo snap remove "$snapname" --revision="$revision" --purge 2>/dev/null || \
                sudo snap remove "$snapname" --purge 2>/dev/null
            done
        else
            log_msg INFO "[DRY-RUN] Would clean disabled snap revisions"
        fi
      fi
      count=$((count+1)); progress_bar "$total" "$count"
    fi

    if _step flatpak; then
        if command -v flatpak >/dev/null 2>&1; then
            if _user_scope; then
                # --user confines this to the per-user installation. Without
                # it flatpak targets the system one and raises a polkit
                # prompt there is nobody to answer.
                run_cmd flatpak uninstall --user --unused -y 2>/dev/null
            else
                run_cmd flatpak uninstall --unused -y 2>/dev/null
            fi
        fi
        count=$((count+1)); progress_bar "$total" "$count"
    fi

    if _step journal; then
        if command -v journalctl >/dev/null 2>&1; then
            if _user_scope; then
                # Your own journal, which you own and may vacuum freely.
                run_cmd journalctl --user --vacuum-time=7d 2>/dev/null
                run_cmd journalctl --user --vacuum-size=100M 2>/dev/null
            else
                run_cmd sudo journalctl --vacuum-time=7d 2>/dev/null
                run_cmd sudo journalctl --vacuum-size=100M 2>/dev/null
            fi
        fi
        count=$((count+1)); progress_bar "$total" "$count"
    fi

    if _step kernels && [ "$PKG_MANAGER" = "apt" ]; then
        local current_kernel
        current_kernel=$(uname -r)
        if [ "$DRY_RUN" -eq 0 ]; then
            dpkg -l 'linux-image-*' 2>/dev/null | awk '/^ii/{print $2}' | grep -v "$current_kernel" | grep -v 'linux-image-generic' | while read -r pkg; do
                sudo apt-get remove -y "$pkg" 2>/dev/null
            done
        else
            local old_kernels
            old_kernels=$(dpkg -l 'linux-image-*' 2>/dev/null | awk '/^ii/{print $2}' | grep -v "$current_kernel" | grep -v 'linux-image-generic')
            [ -n "$old_kernels" ] && log_msg INFO "[DRY-RUN] Would remove old kernels: $old_kernels"
        fi
    elif _step kernels && [ "$PKG_MANAGER" = "dnf" ]; then
        run_cmd sudo dnf remove --oldinstallonly -y 2>/dev/null
    fi
    _step kernels && { count=$((count+1)); progress_bar "$total" "$count"; }

    if _step docker; then
        command -v docker >/dev/null 2>&1 && \
            run_cmd docker system prune -f 2>/dev/null
        count=$((count+1)); progress_bar "$total" "$count"
    fi

    if _step steam; then
      if [ -d "$HOME/.steam/steam/steamapps" ]; then
        # shadercache only. compatdata next to it holds the Proton
        # prefixes — a game's saves live there unless it uses Steam Cloud,
        # so it is not cache and is never deleted here.
        if [ "$DRY_RUN" -eq 0 ]; then
            rm -rf "$HOME/.steam/steam/steamapps/shadercache/"* 2>/dev/null
        else
            log_msg INFO "[DRY-RUN] Would clean the Steam shader cache"
        fi
      fi
      count=$((count+1)); progress_bar "$total" "$count"
    fi

    # Regenerable caches under $HOME. Everything here comes back on its
    # own the next time the tool that made it runs — the only cost of
    # deleting it is the time to rebuild. Nothing here is a preference, a
    # credential or a piece of work, which is why it can go without asking.
    #
    # Deliberately NOT here: ~/.cache wholesale (applications keep real
    # state in there, not just cache), the trash (you may still want those
    # files back), and the Go module cache (regenerable, but gigabytes of
    # re-download, not seconds of rebuild).
    if _step usercache; then
        local freed_any=0

        if [ -d "$HOME/.cache/thumbnails" ]; then
            if [ "$DRY_RUN" -eq 0 ]; then
                rm -rf "${HOME:?}/.cache/thumbnails/"* 2>/dev/null
            else
                log_msg INFO "[DRY-RUN] Would clear the thumbnail cache"
            fi
            freed_any=1
        fi

        if command -v pip >/dev/null 2>&1; then
            run_cmd pip cache purge >/dev/null 2>&1 && freed_any=1
        elif command -v pip3 >/dev/null 2>&1; then
            run_cmd pip3 cache purge >/dev/null 2>&1 && freed_any=1
        fi

        if command -v npm >/dev/null 2>&1; then
            run_cmd npm cache clean --force >/dev/null 2>&1 && freed_any=1
        fi

        if command -v yarn >/dev/null 2>&1; then
            run_cmd yarn cache clean >/dev/null 2>&1 && freed_any=1
        fi

        [ "$freed_any" -eq 0 ] && log_msg INFO "No user caches found to clear."
        count=$((count+1)); progress_bar "$total" "$count"
    fi

    # Whole caches belonging to programs you no longer use. Distinct from
    # the step above, which trims the caches of tools you *do* use.
    if _step stalecache; then
        local swept_dirs=0 cdir cname csize
        if [ -d "$HOME/.cache" ]; then
            while IFS= read -r cdir; do
                [ -n "$cdir" ] || continue
                cname=$(basename "$cdir")
                case "$_STALE_CACHE_KEEP" in *" $cname "*) continue ;; esac

                # A directory's own mtime only moves when entries are added
                # or removed at its top level — a cache written deep inside
                # would look untouched for years. Ask whether anything
                # anywhere underneath is recent, and stop at the first hit.
                if find "$cdir" -newermt "-${STOA_STALE_CACHE_DAYS} days" \
                        -print -quit 2>/dev/null | grep -q .; then
                    continue
                fi

                csize=$(du -sh "$cdir" 2>/dev/null | cut -f1)
                if [ "$DRY_RUN" -eq 0 ]; then
                    rm -rf "$cdir" 2>/dev/null
                    log_msg INFO "Stale cache removed: ~/.cache/$cname (${csize:-?})"
                else
                    log_msg INFO "[DRY-RUN] Would remove stale cache: ~/.cache/$cname (${csize:-?})"
                fi
                swept_dirs=$((swept_dirs + 1))
            done < <(find "$HOME/.cache" -mindepth 1 -maxdepth 1 -type d 2>/dev/null)
        fi
        if [ "$swept_dirs" -eq 0 ]; then
            log_msg INFO "No caches idle for ${STOA_STALE_CACHE_DAYS}+ days."
        fi
        count=$((count+1)); progress_bar "$total" "$count"
    fi

    # Leftovers: our own archives, and the .bak/.log debris that any tool
    # leaves behind. Everything here is age-gated at 30 days except the
    # archive pruning, which is count-gated — a file nothing has written to
    # in a month is not in use by anything, which is what makes sweeping
    # *.log safe at all.
    #
    # Deliberately NOT touched: /var/log. Those belong to services that
    # hold them open, and the journal has its own step above.
    if _step stoa; then
        local pruned=0 swept=0 f
        [ "$DRY_RUN" -eq 0 ] && stoa_paths_init

        # Keep the two most recent of each archive kind; older ones are
        # superseded by definition — the newest is what you would restore.
        local pattern old
        for pattern in '*.confs.*.zip' 'pre_restore_*.zip'; do
            while IFS= read -r old; do
                [ -n "$old" ] || continue
                if [ "$DRY_RUN" -eq 0 ]; then rm -f "$old" 2>/dev/null; fi
                pruned=$((pruned + 1))
            done < <(find "$STOA_BACKUP_DIR" -maxdepth 1 -type f -name "$pattern" \
                        -printf '%T@ %p\n' 2>/dev/null | sort -rn | tail -n +3 \
                        | cut -d' ' -f2-)
        done

        # $HOME's top level: a stray .log or .bak there is debris, never a
        # program's working file. ~/.cache is debris by definition. Under
        # ~/.config and ~/.local/share only .bak is swept — a .log there
        # may well be an application's real log.
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            if [ "$DRY_RUN" -eq 0 ]; then rm -f "$f" 2>/dev/null; fi
            swept=$((swept + 1))
        done < <(
            {
                find "$USER_DIR" -maxdepth 1 -type f \
                    \( -name '*.log' -o -name '*.bak' -o -name '*.bak.*' \) -mtime +30
                find "$USER_DIR/.cache" "$STOA_LOG_DIR" -type f \
                    \( -name '*.log' -o -name '*.bak' -o -name '*.bak.*' \) -mtime +30
                find "$USER_DIR/.config" "$USER_DIR/.local/share" -type f \
                    -name '*.bak.[0-9]*' -mtime +30
            } 2>/dev/null
        )

        if [ "$DRY_RUN" -eq 0 ]; then
            log_msg INFO "Leftovers: pruned ${pruned} old archive(s), swept ${swept} stale .log/.bak"
        else
            log_msg INFO "[DRY-RUN] Would prune ${pruned} old archive(s) and sweep ${swept} stale .log/.bak"
        fi
        count=$((count + 1)); progress_bar "$total" "$count"
    fi

    # Unprivileged, only your own files: /tmp is shared, and the rest is
    # not ours to delete.
    local tmp_owner=""
    if _user_scope; then
        tmp_owner=$(id -un 2>/dev/null)
        log_msg INFO "Cleaning your own files in ${STOA_TMP_DIRS}..."
    else
        log_msg INFO "Cleaning temporary files in ${STOA_TMP_DIRS}..."
    fi
    if [ "$DRY_RUN" -eq 0 ]; then
        local tmp_files=() tmp_dir
        # shellcheck disable=SC2086
        for tmp_dir in $STOA_TMP_DIRS; do
            [ -d "$tmp_dir" ] || continue
            collect_files "$tmp_dir" "$tmp_owner"
            tmp_files+=("${_collected_files[@]}")
        done
        local total_tmp=${#tmp_files[@]}

        for file in "${tmp_files[@]}"; do
            if command -v lsof >/dev/null 2>&1; then
                lsof "$file" >/dev/null 2>&1 || rm -f "$file" 2>/dev/null
            elif command -v fuser >/dev/null 2>&1; then
                fuser "$file" >/dev/null 2>&1 || rm -f "$file" 2>/dev/null
            else
                rm -f "$file" 2>/dev/null
            fi
        done
        [ "$total_tmp" -gt 0 ] && progress_bar "$total_tmp" "$total_tmp"
    else
        log_msg INFO "[DRY-RUN] Would clean temporary files in ${STOA_TMP_DIRS}"
    fi
    count=$((count+1)); progress_bar "$total" "$count"

    local space_after freed_kb
    space_after=$(get_disk_used_kb "$measure")
    freed_kb=$((space_before - space_after))
    if [ "$freed_kb" -gt 0 ] 2>/dev/null; then
        if command -v numfmt >/dev/null 2>&1; then
            log_msg INFO "Disk space freed: $(numfmt --to=iec --suffix=B $((freed_kb * 1024)))"
        else
            log_msg INFO "Disk space freed: ${freed_kb} KB"
        fi
    else
        log_msg INFO "Cleanup complete (no measurable space freed or running in dry-run mode)."
    fi

    log_msg INFO "${CLEANUP_SCOPE^} cleanup completed."
}

# Backward-compatible alias
limpeza_completa() { full_cleanup "$@"; }

# ── Schedule cleanup at boot ──

# Schedule the unprivileged cleanup, with no root anywhere in the path.
#
# A systemd --user manager exists only once you have a session, so this
# cannot key off boot the way the system timer does: it runs a few minutes
# after you log in, then weekly. Surviving logout needs
# `loginctl enable-linger`, which is privileged — the whole premise here is
# that you do not have that, so it is mentioned and not attempted.
_schedule_user_cleanup() {
    local script_path="$1"

    if command -v systemctl >/dev/null 2>&1 && \
       systemctl --user show-environment >/dev/null 2>&1; then
        local unit_dir="$HOME/.config/systemd/user"
        mkdir -p "$unit_dir" || return 1

        cat > "$unit_dir/stoa-maintain-cleanup.service" <<SVCEOF
[Unit]
Description=Stoa Maintain unprivileged cleanup

[Service]
Type=oneshot
ExecStart=/bin/bash $script_path --cleanup --user
SVCEOF

        cat > "$unit_dir/stoa-maintain-cleanup.timer" <<TMREOF
[Unit]
Description=Run the Stoa Maintain unprivileged cleanup

[Timer]
OnStartupSec=5min
OnUnitActiveSec=1w

[Install]
WantedBy=timers.target
TMREOF

        # Report what actually happened. A user manager can answer
        # show-environment and still refuse to enable a timer, and saying
        # "scheduled" when nothing was is worse than saying nothing.
        if systemctl --user daemon-reload 2>/dev/null && \
           systemctl --user enable --now stoa-maintain-cleanup.timer 2>/dev/null; then
            log_msg INFO "Unprivileged cleanup scheduled via a systemd --user timer."
            log_msg INFO "It runs 5 minutes after you log in, then weekly."
            log_msg INFO "To undo: systemctl --user disable --now stoa-maintain-cleanup.timer"
            log_msg INFO "To keep it running when logged out: loginctl enable-linger \$USER (needs an admin)."
            return 0
        fi

        # Half-installed units are worse than none: leave nothing behind
        # for a later daemon-reload to pick up.
        rm -f "$unit_dir/stoa-maintain-cleanup.service" \
              "$unit_dir/stoa-maintain-cleanup.timer"
        log_msg WARN "A systemd --user timer could not be enabled; falling back to cron."
    fi

    if command -v crontab >/dev/null 2>&1; then
        # Your own crontab, and here that is the right place: this job
        # calls no sudo at all, so there is nothing to authenticate and
        # nothing for pam_faillock to count. That is exactly what made the
        # privileged version of this line a bug and this one not.
        local cron_line="@daily bash $script_path --cleanup --user"
        local current
        current=$(crontab -l 2>/dev/null)
        printf '%s\n' "$current" \
            | grep -vF -- "$script_path --cleanup --user" \
            | grep -v '^$' \
            | { cat; printf '%s\n' "$cron_line"; } \
            | crontab -
        log_msg INFO "Unprivileged cleanup scheduled daily via your own crontab."
        log_msg INFO "To undo: crontab -e, and delete the --cleanup --user line."
        return 0
    fi

    log_msg ERROR "Neither a systemd user manager nor crontab found. Cannot schedule."
    return 1
}

schedule_cleanup() {
    local script_path
    script_path="$(readlink -f "$0" 2>/dev/null || realpath "$0" 2>/dev/null || echo "$0")"

    if [ "$DRY_RUN" -eq 1 ]; then
        if _user_scope; then
            log_msg INFO "[DRY-RUN] Would schedule '--cleanup --user' as a systemd --user timer (or your crontab)."
        else
            log_msg INFO "[DRY-RUN] Would schedule '--cleanup --unattended' as a root systemd timer (or root's crontab)."
        fi
        return 0
    fi

    log_msg INFO "Scheduling cleanup..."

    if _user_scope; then
        _unschedule_user_crontab
        _schedule_user_cleanup "$script_path"
        return $?
    fi

    # systemd first, deliberately. The cleanup runs pacman, paccache and
    # journalctl: it needs root. A @reboot line in *this user's* crontab
    # would run it unprivileged with no terminal, so each sudo inside would
    # fail as a PAM "conversation failed" and pam_faillock would lock the
    # account for ten minutes — locking you out of your own login screen on
    # every boot. The systemd unit runs as root, so nothing has to ask.
    _unschedule_user_crontab
    if command -v systemctl >/dev/null 2>&1; then
        local unit_dir="/etc/systemd/system"
        if ! check_root; then
            log_msg ERROR "To schedule it without root instead: --schedule --user"
            return 1
        fi

        # The unit runs as root at every boot, so it must not run a file the
        # user can rewrite: install a root-owned copy of the script and of the
        # library it sources (it finds ../lib relative to itself).
        local root_dir=/usr/local/lib/stoa/maintain
        sudo install -D -m 0755 -o root -g root "$script_path" "$root_dir/bin/stoa-maintain"
        sudo install -D -m 0644 -o root -g root "$_STOA_LIB/stoa-paths.sh" "$root_dir/lib/stoa-paths.sh"

        sudo tee "$unit_dir/stoa-maintain-cleanup.service" >/dev/null <<SVCEOF
[Unit]
Description=Stoa Maintain system cleanup at boot
After=network.target

[Service]
Type=oneshot
ExecStart=/bin/bash $root_dir/bin/stoa-maintain --cleanup --unattended
SVCEOF

        sudo tee "$unit_dir/stoa-maintain-cleanup.timer" >/dev/null <<TMREOF
[Unit]
Description=Run Stoa Maintain cleanup on boot

[Timer]
OnBootSec=2min

[Install]
WantedBy=timers.target
TMREOF

        sudo systemctl daemon-reload
        sudo systemctl enable stoa-maintain-cleanup.timer
        log_msg INFO "Cleanup scheduled at boot via systemd timer."
        log_msg INFO "To undo: sudo systemctl disable --now stoa-maintain-cleanup.timer"
    elif command -v crontab >/dev/null 2>&1; then
        # No systemd: root's crontab, so the job is already privileged.
        # Filter on the whole family, not the literal "stoa-maintain" —
        # a root entry left by BRCS.sh under its own name is the same
        # duplicate, and grepping for our filename walked past it.
        check_root || return 1
        local root_dir=/usr/local/lib/stoa/maintain
        sudo install -D -m 0755 -o root -g root "$script_path" "$root_dir/bin/stoa-maintain"
        sudo install -D -m 0644 -o root -g root "$_STOA_LIB/stoa-paths.sh" "$root_dir/lib/stoa-paths.sh"
        local CRON_CMD="@reboot bash $root_dir/bin/stoa-maintain --cleanup --unattended"
        (sudo crontab -l 2>/dev/null | grep -vE "$_LEGACY_CRON_RE" ; echo "$CRON_CMD") \
            | sudo crontab -
        log_msg INFO "Cleanup scheduled at boot via root crontab."
    else
        log_msg ERROR "Neither systemctl nor crontab found. Cannot schedule cleanup."
        return 1
    fi
}

# Older releases scheduled the cleanup in the *user's* crontab, where it
# could never authenticate. Drop that entry wherever it is still installed.
#
# Matching on the literal string "stoa-maintain" was not enough: this
# script is derived from BRCS.sh, which shipped the same @reboot line
# naming *its own* path. A crontab carrying
#   @reboot bash ~/StoaLinux/scripts/vendor/brcs/BRCS.sh --cleanup
# is the same defect under a different filename, and grepping for
# "stoa-maintain" walked straight past it — confirmed on a real machine,
# where nine sudo calls per boot kept the login screen locked. Match the
# whole family.
_LEGACY_CRON_RE='stoa-maintain|BRCS\.sh|brcs-cleanup'

# ...but a line scheduling the *unprivileged* cleanup is not that defect.
# --cleanup --user calls no sudo at all, so there is nothing to
# authenticate and nothing for faillock to count: the user's crontab is
# exactly where it belongs. Without this, --schedule --user would delete
# its own entry on the next run.
_LEGACY_CRON_KEEP='--user'

_unschedule_user_crontab() {
    command -v crontab >/dev/null 2>&1 || return 0
    # Read it once. Reading it twice — once to test, once to rewrite —
    # drops anything added in between, and it puts the read on the same
    # pipeline as the write.
    local current stale
    current=$(crontab -l 2>/dev/null) || return 0
    stale=$(printf '%s\n' "$current" | grep -E "$_LEGACY_CRON_RE" \
                | grep -vF -- "$_LEGACY_CRON_KEEP")
    [ -n "$stale" ] || return 0
    # Drop the ones that are ours *and* privileged, keep everything else
    # exactly where it was. awk rather than a second grep: "matches A but
    # not B" needs a negative lookahead, which is not portable.
    printf '%s\n' "$current" | awk -v re="$_LEGACY_CRON_RE" -v keep="$_LEGACY_CRON_KEEP" '
        $0 ~ re && index($0, keep) == 0 { next }
        { print }
    ' | crontab -
    log_msg INFO "Removed the legacy user-crontab cleanup entry (it could not authenticate)."
}

# ── Skip menu when sourced ──
[[ "${BASH_SOURCE[0]}" != "${0}" ]] && return

# Register signal trap
trap _brcs_cleanup EXIT INT TERM HUP

# ── CLI argument parser ──

show_help() {
    echo ""
    echo -e "  ${B}stoa-maintain${R} v${VERSION} — Backup · Restore · Cleanup · Schedule"
    echo ""
    echo -e "  ${F}Usage:${R} stoa-maintain [OPTION]"
    echo -e "         stoa-maintain            ${S}opens the interactive menu${R}"
    echo ""

    echo -e "  ${B}BACKUP${R}"
    echo -e "    ${F}--backup${R}"
    echo -e "${S}        Collects how this machine is set up into${R}"
    echo -e "${S}        ~/.local/state/stoa/backups/<host>.confs.<date>.zip, with${R}"
    echo -e "${S}        the log under ~/.local/state/stoa/logs/. Anything an older${R}"
    echo -e "${S}        release left at the top of \$HOME is moved there on first${R}"
    echo -e "${S}        run.${R}"
    echo -e "${S}        Takes /etc (*.conf, *.ini, *.rules), the package manager's${R}"
    echo -e "${S}        repo config, the usual dotfiles, ~/.config three levels${R}"
    echo -e "${S}        deep, your crontab, systemd units and network profiles.${R}"
    echo -e "${S}        Your documents are not in it — this is configuration${R}"
    echo -e "${S}        only, not a data backup.${R}"
    echo ""

    echo -e "  ${B}RESTORE${R}"
    echo -e "    ${F}--restore FILE${R}"
    echo -e "${S}        Writes every file in FILE back where it came from, without${R}"
    echo -e "${S}        asking. Saves what it is about to overwrite first, to${R}"
    echo -e "${S}        ~/.local/state/stoa/backups/pre_restore_<timestamp>.zip.${R}"
    echo ""
    echo -e "    ${F}--restore-interactive FILE${R}"
    echo -e "${S}        The same, one file at a time: shows a coloured diff between${R}"
    echo -e "${S}        disk and backup and asks before each. Use this to pull a${R}"
    echo -e "${S}        single config out of an old archive.${R}"
    echo ""
    echo -e "    ${F}--list FILE${R}"
    echo -e "${S}        Verifies the archive and prints what is inside. Changes${R}"
    echo -e "${S}        nothing.${R}"
    echo ""

    echo -e "  ${B}CLEANUP${R}"
    echo -e "    ${F}--cleanup${R}"
    echo -e "${S}        Eleven steps, reporting the space freed at the end:${R}"
    echo -e "${S}          1  upgrade every package${R}         ${T}changes what is installed${R}"
    echo -e "${S}          2  trim the package cache to one version per package${R}"
    echo -e "${S}          3  remove orphaned packages${R}       ${T}changes what is installed${R}"
    echo -e "${S}          4  drop disabled snap revisions${R}"
    echo -e "${S}          5  uninstall unused flatpak runtimes${R}"
    echo -e "${S}          6  vacuum the journal to 7 days / 100M${R}"
    echo -e "${S}          7  remove old kernels${R}             ${T}apt and dnf only${R}"
    echo -e "${S}          8  docker system prune${R}            ${T}drops stopped containers${R}"
    echo -e "${S}          9  clear the Steam shader cache${R}"
    echo -e "${S}         10  leftovers: keep the 2 newest archives of each kind,${R}"
    echo -e "${S}             and sweep, over 30 days old, .log/.bak at the top${R}"
    echo -e "${S}             of \$HOME and in ~/.cache, plus .bak under${R}"
    echo -e "${S}             ~/.config and ~/.local/share. Never /var/log.${R}"
    echo -e "${S}         11  clear /tmp and /var/tmp, skipping files in use${R}"
    echo -e "${S}        compatdata is never touched: Proton keeps game saves there.${R}"
    echo -e "${S}        Run this when you can watch it.${R}"
    echo ""
    echo -e "    ${F}--cleanup --unattended${R}"
    echo -e "${S}        Only steps 2, 5, 6, 10 and 11 — delete garbage, change${R}"
    echo -e "${S}        nothing else. No upgrade, no package removal, no Steam.${R}"
    echo -e "${S}        This is what the scheduled boot job runs.${R}"
    echo ""
    echo -e "    ${F}--cleanup --user${R}"
    echo -e "${S}        For a machine you do not administer: never calls sudo,${R}"
    echo -e "${S}        not once. Runs only the seven steps that touch your own${R}"
    echo -e "${S}        files — flatpak's per-user installation, your own${R}"
    echo -e "${S}        journal, docker if you are in the group, the Steam${R}"
    echo -e "${S}        shader cache, regenerable caches, leftovers, and the${R}"
    echo -e "${S}        files you own in /tmp. The package manager, snap, old${R}"
    echo -e "${S}        kernels and the system journal are skipped: they need${R}"
    echo -e "${S}        root. Space freed is measured on \$HOME's filesystem.${R}"
    echo ""
    echo -e "    ${F}--dry-run${R}"
    echo -e "${S}        Use with --cleanup. Prints each command it would run${R}"
    echo -e "${S}        instead of running it.${R}"
    echo ""
    echo -e "    ${F}--cache-days N${R}"
    echo -e "${S}        Use with --cleanup. A whole cache in ~/.cache is removed${R}"
    echo -e "${S}        when nothing in it changed for N days (default 14).${R}"
    echo -e "${S}        Also settable with STOA_STALE_CACHE_DAYS=N.${R}"
    echo ""

    echo -e "  ${B}SCHEDULE${R}"
    echo -e "    ${F}--schedule${R}"
    echo -e "${S}        Runs the unattended cleanup two minutes after each boot,${R}"
    echo -e "${S}        as a systemd timer owned by root — it needs root, and a${R}"
    echo -e "${S}        job that has to ask for a password at boot has nobody to${R}"
    echo -e "${S}        ask. To undo:${R}"
    echo -e "${S}          sudo systemctl disable --now stoa-maintain-cleanup.timer${R}"
    echo -e "${S}        or Super+S → Maintenance → Schedule Cleanup at Boot.${R}"
    echo ""

    echo -e "    ${F}--help, -h${R}   ${S}this text${R}"
    echo ""

    echo -e "  ${S}Package manager detected:${R} ${B}${PKG_MANAGER}${R}"
    echo ""
    echo -e "  ${B}RESUMO RÁPIDO${R}"
    echo -e "    ${F}stoa-maintain${R}"
    echo -e "    ${F}stoa-maintain --backup${R}"
    echo -e "    ${F}stoa-maintain --restore FILE${R}"
    echo -e "    ${F}stoa-maintain --restore-interactive FILE${R}"
    echo -e "    ${F}stoa-maintain --list FILE${R}"
    echo -e "    ${F}stoa-maintain --cleanup [--dry-run | --unattended | --user | --cache-days N]${R}"
    echo -e "    ${F}stoa-maintain --schedule [--dry-run | --user]${R}"
    echo -e "    ${F}stoa-maintain -h | --help${R}"
    echo ""
}

ACTION=""
CLI_FILE=""

while [ $# -gt 0 ]; do
    case "$1" in
        --backup)               ACTION="backup"; shift ;;
        --restore)              ACTION="restore"; CLI_FILE="${2:-}"; shift; [ -n "$CLI_FILE" ] && shift ;;
        --restore-interactive)  ACTION="restore_interactive"; CLI_FILE="${2:-}"; shift; [ -n "$CLI_FILE" ] && shift ;;
        --cleanup)              ACTION="cleanup"; shift ;;
        --list)                 ACTION="list"; CLI_FILE="${2:-}"; shift; [ -n "$CLI_FILE" ] && shift ;;
        --schedule)             ACTION="schedule"; shift ;;
        --dry-run)              DRY_RUN=1; shift ;;
        --unattended)           CLEANUP_SCOPE="safe"; shift ;;
        --user)                 CLEANUP_SCOPE="user"; shift ;;
        --cache-days)           STOA_STALE_CACHE_DAYS="${2:-}"; shift; [ $# -gt 0 ] && shift ;;
        --cache-days=*)         STOA_STALE_CACHE_DAYS="${1#*=}"; shift ;;
        --help|-h)              show_help; exit 0 ;;
        *)
            echo -e "  ${T}Unknown option: $1${R}"
            show_help
            exit 1
            ;;
    esac
done

case "$STOA_STALE_CACHE_DAYS" in
    ''|*[!0-9]*|0)
        echo -e "  ${T}--cache-days / STOA_STALE_CACHE_DAYS needs a positive whole number, got: '${STOA_STALE_CACHE_DAYS}'${R}"
        exit 1 ;;
esac

# One-time housekeeping, after the parser so --dry-run stays a preview:
# it must not move anything either.
[ "$DRY_RUN" -eq 0 ] && stoa_paths_migrate

case "$ACTION" in
    backup)
        backup_configs
        exit $?
        ;;
    restore)
        [ -z "$CLI_FILE" ] && { log_msg ERROR "No file specified for --restore"; show_help; exit 1; }
        restore_all "$CLI_FILE"
        exit $?
        ;;
    restore_interactive)
        [ -z "$CLI_FILE" ] && { log_msg ERROR "No file specified for --restore-interactive"; show_help; exit 1; }
        restore_interactive "$CLI_FILE"
        exit $?
        ;;
    cleanup)
        full_cleanup
        exit $?
        ;;
    list)
        [ -z "$CLI_FILE" ] && { log_msg ERROR "No file specified for --list"; show_help; exit 1; }
        list_backup_contents "$CLI_FILE"
        exit $?
        ;;
    schedule)
        schedule_cleanup
        exit $?
        ;;
esac

# ── Interactive Menu ──
echo ""
echo -e "  ${B}╔══════════════════════════════════════════════════════════╗${R}"
echo -e "  ${B}║     STOA MAINTAIN — System Maintenance                  ║${R}"
echo -e "  ${B}║     Backup · Restore · Cleanup · Schedule               ║${R}"
echo -e "  ${B}╚══════════════════════════════════════════════════════════╝${R}"
echo ""

while true; do
    echo -e "  ${F}═══ Maintenance v${VERSION} ═══${R}"
    echo -e "  ${S}1)${F} Backup configurations${R}"
    echo -e "  ${S}2)${F} Restore configurations${R}"
    echo -e "  ${S}3)${F} Full system cleanup${R}"
    echo -e "  ${S}4)${F} Full system cleanup (dry-run)${R}"
    echo -e "  ${S}5)${F} Cleanup without sudo (your own files only)${R}"
    echo -e "  ${S}6)${F} List backup contents${R}"
    echo -e "  ${S}7)${F} Schedule cleanup at boot${R}"
    echo -e "  ${S}8)${F} Exit${R}"
    echo -e "  ${S}Package manager: ${B}$PKG_MANAGER${R}"
    echo ""
    read -r -p "  Choose an option: " option

    case "$option" in
        1) backup_configs ;;
        2)
            echo ""
            echo -e "  ${F}═══ Restore Options ═══${R}"
            echo -e "  ${S}1)${F} Interactive restore (review each file)${R}"
            echo -e "  ${S}2)${F} Restore all (no prompt)${R}"
            echo -e "  ${S}3)${F} Back${R}"
            read -r -p "  Choose an option: " restopt
            case "$restopt" in
                1) restore_interactive ;;
                2) restore_all ;;
                *) echo -e "  ${S}Returning...${R}" ;;
            esac
            ;;
        3) DRY_RUN=0; full_cleanup ;;
        4) DRY_RUN=1; full_cleanup; DRY_RUN=0 ;;
        5) DRY_RUN=0; CLEANUP_SCOPE="user"; full_cleanup; CLEANUP_SCOPE="full" ;;
        6) list_backup_contents ;;
        7) schedule_cleanup ;;
        8) echo -e "  ${O}\"The wise man prepares.\" — Seneca${R}"; exit 0 ;;
        *) log_msg ERROR "Invalid option." ;;
    esac
done
