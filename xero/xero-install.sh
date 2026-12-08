#!/bin/bash
#
# ╔═══════════════════════════════════════════════════════════════════════════════╗
# ║                                                                               ║
# ║                   ✨ Featherlite Installer v2.0.0 ✨                          ║
# ║                                                                               ║
# ║    A beautiful, streamlined Arch Linux installer for Featherlite Linux       ║
# ║                                                                               ║
# ╚═══════════════════════════════════════════════════════════════════════════════╝
#
# Author: XeroLinux Team
# License: GPL-3.0
#
# Featherlite system installer (maintained inside the simpbar repo): base
# system + first-boot WM staging (the desktop-shell chooser auto-opens on
# first login), Limine bootloader instead of GRUB. Base-system flow
# otherwise unchanged from upstream v2.0.0.

set -Eeuo pipefail

# ────────────────────────────────────────────────────────────────────────────────
# CONFIGURATION
# ────────────────────────────────────────────────────────────────────────────────

VERSION="2.0.0"
SCRIPT_NAME="Featherlite Installer"
PART_LABEL="Featherlite Linux - Part 1: Pacstrap"

# Mountpoint for installation
MOUNTPOINT="/mnt"

# Colors (fallback)
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
PURPLE='\033[0;35m'
BLUE='\033[0;34m'
NC='\033[0m'

# ── Screen-size-aware centering ────────────────────────────────────────────────
# Real terminal width, not a hardcoded guess — so centering actually centers on
# whatever console resolution the ISO booted into, not just an assumed 80 cols.
# Ask the CONTROLLING terminal for its size. Never rely on tput's own fd
# probing here: run_step_visual's redraw loop is a background job, and bash
# points a background job's stdin at /dev/null. With stdout captured by $(...)
# and stderr silenced, tput then finds no tty at all and silently reports the
# terminfo default (80x24) -- while the Space Invaders process (stdin =
# /dev/tty) sees the real size. The two then drew with DIFFERENT geometry and
# painted over each other (stacked/duplicated frames, off-center bar).
# stty reading /dev/tty gives every process the same, real answer.
_term_size() {
    local sz=""
    if sz=$(stty size 2>/dev/null </dev/tty) && [[ "$sz" =~ ^[0-9]+\ [0-9]+$ ]]; then
        local r=${sz% *} c=${sz#* }
        if (( r > 0 && c > 0 )); then
            echo "$r $c"
            return 0
        fi
    fi
    return 1
}

term_cols() {
    local sz cols
    if sz=$(_term_size); then
        echo "${sz#* }"
        return 0
    fi
    cols=$(tput cols 2>/dev/null </dev/tty) || cols=80
    [[ "$cols" =~ ^[0-9]+$ ]] || cols=80
    echo "$cols"
}

term_lines() {
    local sz lines
    if sz=$(_term_size); then
        echo "${sz% *}"
        return 0
    fi
    lines=$(tput lines 2>/dev/null </dev/tty) || lines=24
    [[ "$lines" =~ ^[0-9]+$ ]] || lines=24
    echo "$lines"
}

# Number of blank lines to print above a block of $1 lines so it sits
# vertically centered on the real terminal height, instead of pinned to
# the top row.
vpad_for() {
    local content_height="$1"
    local rows; rows=$(term_lines)
    local pad=$(( (rows - content_height) / 2 ))
    [[ $pad -lt 0 ]] && pad=0
    echo "$pad"
}

print_vpad() {
    local n="$1" i
    for (( i = 0; i < n; i++ )); do echo ""; done
}

# Pads $1 with leading spaces to center it within $2 columns (default: real
# terminal width). Used for gum choose/filter lists, which have no native
# alignment flag of their own — gum renders each line's text exactly as
# given, so centering the text itself is what actually centers the list.
center_pad() {
    local text="$1" width="${2:-$(term_cols)}"
    local len=${#text}
    local pad=$(( (width - len) / 2 ))
    [[ $pad -lt 0 ]] && pad=0
    printf '%*s%s' "$pad" '' "$text"
}

# Installation configuration (associative array)
declare -A CONFIG
CONFIG[installer_lang]="English"
CONFIG[locale]="en_US.UTF-8"
CONFIG[keyboard]="us"
CONFIG[timezone]="UTC"
CONFIG[hostname]="featherlite"
CONFIG[username]=""
CONFIG[user_password]=""
CONFIG[root_password]=""
CONFIG[disk]=""
CONFIG[filesystem]="btrfs"
CONFIG[encrypt]="no"
CONFIG[encrypt_boot]="no"
CONFIG[encrypt_password]=""
CONFIG[swap]="zram"
CONFIG[swap_algo]="zstd"
CONFIG[gfx_driver]="mesa"
CONFIG[parallel_downloads]="5"
CONFIG[aur_helper]="paru"
CONFIG[extra_kernel]=""
# Bottom-strip arcade (Space Invaders during install steps): off by default,
# the config menu asks and warns — experimental and glitchy. Pressing q
# mid-game also silences it for the rest of the run (INVADERS_OPTOUT file).
CONFIG[play_invaders]="off"
# First-boot WM (Hyprland/MangoWM/Niri + terminal): chosen here, staged by
# install_firstboot_wm after the user exists. Phase 1 installs ONLY the WM,
# its portal and the terminal — the first-boot terminal then offers a shell
# chooser (Simpbar, Event Horizon, Noctalia, or Dank Material Shell).
# "none" keeps base-only behavior (no trigger files written at all).
# A full desktop environment (GNOME/KDE/COSMIC/XFCE/Budgie/Cinnamon) is
# mutually exclusive with this: DEs use gdm/plasmalogin/cosmic-greeter/lightdm,
# WMs use ly.
CONFIG[desktop_env]="none"
CONFIG[display_manager]="ly"
CONFIG[firstboot_wm]="none"
CONFIG[firstboot_term]="foot"
CONFIG[firstboot_term_e]="-e"
CONFIG[uefi]="no"
CONFIG[boot_part]=""
CONFIG[root_part]=""
CONFIG[root_device]=""
CONFIG[partition_mode]="auto"
CONFIG[reuse_efi]="no"
# Desktop-phase extra packages (picked from the main menu, installed later
# by install_user_packages once the desktop phase runs as the new user).
CONFIG[extra_browser]=""
CONFIG[extra_social]=""
CONFIG[extra_dev]=""
CONFIG[extra_pass]=""
CONFIG[extra_imaging]=""
CONFIG[extra_music]=""
CONFIG[extra_video]=""
CONFIG[extra_gaming]=""
# Featherlite gaming extras (CachyOS-style): the Proton/lib32 runtime +
# overlay stack, and the sched-ext scx_lavd scheduler. Picked in the main
# menu; applied by setup_gaming_tuning.
CONFIG[wants_gaming_stack]="no"
CONFIG[wants_scx]="no"
CONFIG[wants_libreoffice]="no"
CONFIG[lo_locale]=""
CONFIG[lo_hunspell]=""

# ────────────────────────────────────────────────────────────────────────────────
# ERROR HANDLING
# ────────────────────────────────────────────────────────────────────────────────

have_gum() { command -v gum &>/dev/null; }

on_err() {
    local exit_code=$?
    local line_no=${1:-?}
    local cmd=${2:-?}

    # run_step_visual redirects each step's stdout/stderr to a logfile, so
    # without this an error here would vanish into it instead of the user.
    exec > /dev/tty 2>&1 || true
    # Stop the progress redraw loop FIRST: it repaints via `tput cup` every
    # 0.3s, so drawing the error box + prompt while it still runs garbles
    # both into the shredded screen from the bug reports. Tracked globally
    # by run_step_visual (empty outside a step — the :- keeps set -u happy).
    kill "${DISPLAY_PID:-}" 2>/dev/null || true
    wait "${DISPLAY_PID:-}" 2>/dev/null || true
    DISPLAY_PID=""
    clear 2>/dev/null || true
    tput cnorm 2>/dev/null || true
    # run_step_visual turns autowrap off while the progress frame/game share
    # the terminal; restore it before any normal error UI is printed.
    printf '\033[?7h' 2>/dev/null || true

    if have_gum; then
        gum style --foreground 196 --bold --margin "1 2" \
            "❌ ERROR (exit=$exit_code) at line $line_no" \
            "$cmd"
    else
        echo -e "${RED}ERROR (exit=$exit_code) at line $line_no${NC}"
        echo -e "${RED}$cmd${NC}"
    fi

    # The failing command's own output is usually the only useful diagnostic
    # (pacman's "target not found", a mirror timeout, "not enough free space",
    # etc.). Show the tail even when the global ERR trap fires outside
    # run_step_visual's status block.
    if [[ -n "${STEP_LOG:-}" && -s "$STEP_LOG" ]]; then
        echo ""
        echo "Last output from the failed step:"
        tail -n 30 "$STEP_LOG" 2>/dev/null || true
        echo ""
        echo "Full step log: $STEP_LOG"
    fi

    echo ""
    if have_gum; then
        gum style --foreground 245 --margin "0 2" \
            "Tip: Check the last output above. Common causes are no network/mirror, an unavailable package/repo, or too little free space in the target. If this was during formatting, also check partitions/udev timing."
        echo ""
        gum input --placeholder "Press Enter to exit..." --width 50 || true
    else
        echo "Tip: Check the last output above. Common causes are no network/mirror, an unavailable package/repo, or too little free space in the target."
        echo ""
        read -r -p "Press Enter to exit..." _ < /dev/tty || true
    fi

    exit "$exit_code"
}

trap 'on_err "$LINENO" "$BASH_COMMAND"' ERR
# Always restore the cursor and kill run_step_visual's background redraw
# loop (a forked process, not a child that dies on its own) on any exit.
DISPLAY_PID=""
INVADERS_PID=""
# Path to the current visual step's captured output, if any. on_err uses it
# when a failure happens outside run_step_visual's own status handling (for
# example inside the redraw/game cleanup) so the real command error is visible
# instead of only the failing shell line.
STEP_LOG=""
trap 'kill "$DISPLAY_PID" 2>/dev/null || true; invaders_stop; tput cnorm 2>/dev/null || true; printf "\033[?7h" 2>/dev/null || true' EXIT

# ────────────────────────────────────────────────────────────────────────────────
# UTILITY FUNCTIONS
# ────────────────────────────────────────────────────────────────────────────────

# Set up sudo command (empty if running as root/in chroot)
setup_sudo() {
    if [ "${EUID:-0}" -eq 0 ]; then
        SUDO_CMD=""
    else
        SUDO_CMD="sudo"
    fi
}

check_root() {
    if [[ ${EUID:-0} -ne 0 ]]; then
        echo -e "${RED}Error: This script must be run as root${NC}"
        echo "Please run: sudo $0"
        exit 1
    fi
    setup_sudo
}

check_uefi() {
    if [[ -d /sys/firmware/efi/efivars ]]; then
        CONFIG[uefi]="yes"
    else
        CONFIG[uefi]="no"
    fi
}

# Cache so we never "re-check" during the same run
INTERNET_OK="no"

check_internet() {
    [[ "$INTERNET_OK" == "yes" ]] && return 0

    if ping -c 1 -W 3 archlinux.org &>/dev/null; then
        INTERNET_OK="yes"
        return 0
    fi

    echo -e "${RED}Error: No internet connection (or DNS is broken)${NC}"
    echo "Fix networking, then re-run the installer."
    exit 1
}

ensure_dependencies() {
    local deps_needed=()

    command -v gum &>/dev/null || deps_needed+=("gum")
    command -v parted &>/dev/null || deps_needed+=("parted")
    command -v arch-chroot &>/dev/null || deps_needed+=("arch-install-scripts")

    command -v sgdisk &>/dev/null || deps_needed+=("gptfdisk")
    command -v mkfs.btrfs &>/dev/null || deps_needed+=("btrfs-progs")
    command -v mkfs.fat &>/dev/null || deps_needed+=("dosfstools")
    command -v mkfs.ext4 &>/dev/null || deps_needed+=("e2fsprogs")
    command -v mkfs.xfs &>/dev/null || deps_needed+=("xfsprogs")
    command -v cryptsetup &>/dev/null || deps_needed+=("cryptsetup")
    command -v curl &>/dev/null || deps_needed+=("curl")

    if [[ ${#deps_needed[@]} -gt 0 ]]; then
        echo -e "${CYAN}Installing required dependencies...${NC}"
        # Fresh ISOs often have an uninitialized pacman keyring, which
        # fails every install with signature errors. Initializing it here
        # is a harmless no-op when already done and fixes the cold-boot
        # case. `timeout` guards entropy-starved VMs where --init could
        # otherwise sit forever waiting on randomness.
        if ! pacman-key --list-keys &>/dev/null; then
            if command -v timeout &>/dev/null; then
                timeout 120 pacman-key --init &>/dev/null || true
            else
                pacman-key --init &>/dev/null || true
            fi
            pacman-key --populate archlinux &>/dev/null || true
        fi
        # Never swallow pacman's output: a failed dependency install used
        # to die silently here, leaving only a confusing missing binary
        # several steps later.
        local dep_log
        dep_log=$(mktemp)
        if ! pacman -Sy --noconfirm "${deps_needed[@]}" >"$dep_log" 2>&1; then
            echo -e "${RED}Dependency install failed — pacman's output:${NC}"
            tail -n 12 "$dep_log"
        fi
        rm -f "$dep_log"
    fi
}

# ────────────────────────────────────────────────────────────────────────────────
# GUM UI HELPERS
# ────────────────────────────────────────────────────────────────────────────────

show_splash() {
    local cols; cols=$(term_cols)
    clear
    tput civis
    # Content height: title (padding "2 0" = 2+1+2=5) + subtitle (1) +
    # blank (1) + version (1) = 8 lines.
    print_vpad "$(vpad_for 8)"
    gum style --foreground 198 --bold --align center --width "$cols" --padding "2 0" \
        "F E A T H E R L I T E"
    gum style --foreground 45 --align center --width "$cols" \
        "A R C H   I N S T A L L E R"
    echo ""
    gum style --foreground 245 --align center --width "$cols" \
        "v$VERSION"
    sleep 3

    # Discard any keystrokes buffered during the sleep (an impatient Enter
    # meant to skip the splash) so they can't leak into the main menu's
    # gum choose right after and get consumed as a selection before the
    # user ever sees the menu. Drains /dev/tty, never fd0: when launched
    # via `curl | bash` (no file argument), fd0 IS bash's own script
    # source being read incrementally — draining it here could eat bytes
    # of the script itself that bash hasn't consumed yet.
    while read -r -t 0.05 -n 1000 _ < /dev/tty 2>/dev/null; do :; done
}

show_header() {
    clear
    local cols; cols=$(term_cols)
    local box_width=$(( cols - 4 ))
    [[ $box_width -lt 40 ]] && box_width=40
    # Small top margin so the header doesn't sit glued to row 0 on
    # submenu screens (whose own content below varies in height, so it
    # can't be fully vertically centered here without knowing that).
    print_vpad "$(( $(term_lines) / 10 ))"
    gum style \
        --foreground 212 --border-foreground 212 --border double \
        --align center --width "$box_width" --margin "0 2" --padding "1 2" \
        "✨ $SCRIPT_NAME v$VERSION ✨" \
        "" \
        "Installs a base Featherlite system (first-boot WM + shell chooser auto-launch)," \
        "with more configuration options than the ISO installer." \
        "For experienced Arch/Linux users. NOT beginner-friendly."
}

show_submenu_header() {
    local title="$1"
    gum style \
        --foreground 212 --bold --margin "1 2" \
        "$title"
}

# Fall back to plain echo when gum isn't installed yet (true early in the
# desktop phase, which reuses these same helpers before install_packages runs).
show_info() {
    if have_gum; then
        gum style --foreground 81 --margin "0 2" "$1"
    else
        echo "$1"
    fi
}

show_success() {
    if have_gum; then
        gum style --foreground 82 "  ✓ $1"
    else
        echo "  OK: $1"
    fi
}

show_error() {
    if have_gum; then
        gum style --foreground 196 "  ✗ $1"
    else
        echo "  ERROR: $1"
    fi
}

show_warning() {
    if have_gum; then
        gum style --foreground 214 "  ⚠ $1"
    else
        echo "  WARN: $1"
    fi
}

confirm_action() {
    # $2="no" focuses the "No" button by default — used for encryption
    # prompts so an impatient double Enter can't silently turn it on.
    if [[ "${2:-}" == "no" ]]; then
        gum confirm --affirmative "Yes" --negative "No" --default=false "$1"
    else
        gum confirm --affirmative "Yes" --negative "No" "$1"
    fi
}

# Big block-letter "FEATHERLITE" wordmark, 54 cols wide — 11 letters at
# 4 columns each plus one space between them. Drawn with the same U+2588
# FULL BLOCK used by the progress bar itself, so it's exactly as
# console-safe as the bar already proven to render correctly here. Skipped
# entirely on a narrow terminal (see draw_progress_bar) rather than wrapped.
FEATHERLITELOGO=(
    "████ ████ ████ ████ █  █ ████ ████ █    ████ ████ ████"
    "█    █    █  █  ██  █  █ █    █  █ █     ██   ██  █   "
    "███  ███  ████  ██  ████ ███  ███  █     ██   ██  ███ "
    "█    █    █  █  ██  █  █ █    █ █  █     ██   ██  █   "
    "█    ████ █  █  ██  █  █ ████ █  █ ████ ████  ██  ████"
)

# Pure bash/tput/printf, no gum — redrawn many times a second from
# run_step_visual's background loop, and gum (a separate process per call)
# hit real panics there under rapid repeated invocation.
draw_progress_bar() {
    local pct="$1" step_num="$2" total="$3" title="$4"
    # $5 lets the caller pin the column width for the whole redraw loop.
    local cols="${5:-$(term_cols)}"
    # $6 = zero-based top row. When given, EVERY line is placed with its own
    # absolute cursor-position escape (no "\n" at all) and the whole frame is
    # emitted with ONE printf. This is what keeps it from fighting the Space
    # Invaders process: both write to the same terminal, and a shared cursor
    # is shared state -- if the game wrote in the middle of a line-by-line
    # frame, the rest of the frame continued at the game's cursor (bottom of
    # the screen) and each "\n" there scrolled the whole screen, leaving the
    # stacked, duplicated frames. Without $6 (error path) lines end in "\n".
    local top="${6:-}"
    local width=50
    [[ $width -gt $(( cols - 10 )) ]] && width=$(( cols - 10 ))
    [[ $width -lt 10 ]] && width=10
    local filled=$(( pct * width / 100 ))
    local empty=$(( width - filled ))
    local bar=""
    [[ $filled -gt 0 ]] && bar+=$(printf '█%.0s' $(seq 1 "$filled"))
    [[ $empty -gt 0 ]] && bar+=$(printf '░%.0s' $(seq 1 "$empty"))

    local out="" row=0 t patience
    # _pl <sgr-or-empty> <text>: append one frame line to $out.
    _pl() {
        local pre="" post='\n'
        local text="$2"
        if [[ -n "$top" ]]; then
            printf -v pre '\033[%d;1H' $(( top + 1 + row ))
            post=''
        fi
        row=$(( row + 1 ))
        # Clear each row BEFORE writing it rather than after. A line that
        # fills the last column leaves the cursor at the margin with a wrap
        # pending, so a trailing \033[K erased the line's last character --
        # and with autowrap on it ran on the NEXT row and erased whatever
        # lives there (the game header at the minimum height). Pre-clearing
        # cannot touch another row. Clip only text that would overflow.
        if (( ${#text} > cols )); then
            text="${text:0:cols}"
        fi
        if [[ -n "$text" ]]; then
            printf -v t '%s\033[K%b%s\033[0m%b' "$pre" "$1" "$(center_pad "$text" "$cols")" "$post"
        else
            printf -v t '%s\033[K%b' "$pre" "$post"
        fi
        out+="$t"
    }

    if [[ $cols -ge 58 ]]; then
        local logo_line
        for logo_line in "${FEATHERLITELOGO[@]}"; do
            _pl '\033[38;5;198m\033[1m' "$logo_line"
        done
        _pl '' ''
    fi
    _pl '\033[38;5;198m\033[1m' "${pct}%"
    _pl '' ''
    _pl '\033[38;5;45m' "$bar"
    _pl '' ''
    _pl '\033[38;5;45m\033[1m' "$PART_LABEL"
    _pl '\033[38;5;212m\033[1m' "Step $step_num of $total: $title"
    _pl '' ''
    # The full sentence is 66 columns. At narrower widths it used to wrap,
    # and its trailing \033[K then erased the first cells of the game's
    # header on the next row. Pick a sentence that fits instead of wrapping.
    patience="(Be patient while system installs. If it looks stuck it's normal.)"
    if (( ${#patience} > cols )); then
        patience="(Be patient - this can take a while.)"
    fi
    if (( ${#patience} > cols )); then
        patience="(Please wait...)"
    fi
    _pl '\033[38;5;245m' "$patience"
    printf '%s' "$out"
}

# ─── Space Invaders (bottom strip while a step runs) ─────────────────────────
# Pure-bash invaders occupying the bottom 12 rows during run_step_visual — but
# strictly opt-in: the game only runs when the user enabled the arcade in the
# config menu (off by default), and pressing q during play opts out for the
# rest of the session. Still experimental — expect visual oddities at odd
# terminal sizes.
# Mechanics: the progress frame is vertically centered (vpad_for) and its loop only ever
# repaints those centered rows via cup, so the bottom strip belongs to the game
# — the two loops never write the same rows and never scroll the screen (the
# frame's last print has no trailing newline). The game loop forks NOTHING per
# frame: `read -t` is the frame timer, $RANDOM drives the bombs, geometry
# re-checks happen every 8th tick (~0.45 s) or on WINCH where delivered. Colors
# reuse the 198/45/212 set the
# progress bar already prints on this console. Ends when the step ends (stop
# file vanishes / SIGTERM) or on q; a breach spills into a fresh wave (score
# keeps, ship respawns) so it always stays playable during a long install.
# set -Eeuo pipefail is ON everywhere — every conditional here is an `if`
# statement, never a bare `cond && action` chain that could kill the subshell
# with the installer's ERR trap.

INVADERS_PID=""
# Fixed paths: a crashed installer (ERR trap / Ctrl-C mid-step) leaves an
# orphaned game behind — the next start finds the pidfile and kills it first.
INVADERS_STOP="/tmp/featherlite-invaders.stop"
INVADERS_PIDFILE="/tmp/featherlite-invaders.pid"
# Forensics log: one line per EVENT (start / geometry change / exit), never
# per frame — lets a post-mortem reconstruct the strip's geometry timeline.
INVADERS_LOG="/tmp/featherlite-invaders.log"
# Per-session kill switch: pressing q during a game touches this file and
# invaders_start then refuses every subsequent start (until the next installer
# run on a fresh /tmp). Off-by-default opt-in lives in CONFIG[play_invaders].
INVADERS_OPTOUT="/tmp/featherlite-invaders.optout"

# Background main loop. $1 = stop file; playing while it exists.
invaders_play() {
    local stopfile="$1"
    local FW=33 SHIP_R=8 BOTTOM_PAD=2   # field width; ship row (0..8); rows kept clear at the bottom
    # Real parent pid for the orphan check: in a subshell $PPID is only a
    # preserved copy of the parent's own parent, so read /proc/<BASHPID>/stat
    # (field 4) once — no fork; $PPID stays as the fallback.
    local myppid
    read -r _ _ _st myppid _ < "/proc/$BASHPID/stat" 2>/dev/null || myppid=$PPID

    # Hold the terminal in cbreak+noecho for the WHOLE game: bash's `read -s`
    # only silences echo for the lifetime of each individual read call, so
    # between frames a keypress would echo itself at the render cursor and
    # paint stray characters into the strip. One save + set at start, one
    # restore at exit: three forks total, none per frame. On a non-tty stdin
    # (tests) stty fails and the game falls back silently.
    local tty_saved=""
    tty_saved=$(stty -g <&0 2>/dev/null) || tty_saved=""
    if [[ -n "$tty_saved" ]]; then
        stty -echo -icanon <&0 2>/dev/null || tty_saved=""
    fi

    # Event logger: EPOCHREALTIME is a bash builtin, so an event costs no fork.
    ilog() {
        printf '%s %s\n' "${EPOCHREALTIME:-}" "$*" >> "$INVADERS_LOG" 2>/dev/null || true
    }
    # emit: append to the frame buffer instead of writing. The whole frame is
    # flushed with ONE printf at the end of the render block, so the progress
    # bar process can never land its cursor moves in the middle of it.
    local OUT=""
    emit() { local _t; printf -v _t "$@"; OUT+="$_t"; }
    : > "$INVADERS_LOG" 2>/dev/null || true
    ilog "start pid=$BASHPID parent=$myppid tty_saved=$([[ -n "$tty_saved" ]] && echo yes || echo no)"
    # Seed geometry from the real terminal instead of the old 24x80 placeholder:
    # if the stop file vanishes before the first geometry poll, cleanup still
    # has to clear the real strip. The placeholder's bottom (22) made an early
    # farewell clear rows 10-22, which is exactly where the logo lives on a
    # taller console.
    local lines cols bottom rows_base left
    lines=$(term_lines) 2>/dev/null || lines=24
    cols=$(term_cols) 2>/dev/null || cols=80
    (( cols < 40 )) && cols=40
    bottom=$(( lines - BOTTOM_PAD ))
    rows_base=$(( bottom - 11 ))
    local frame=0 cleaned=0 painted=0 geo_dirty=1 refuse_last=""
    local score=0 wave=1 lives=3
    local origin=2 dirn=1 drop=0 step=0 step_every=6
    local spawn_every=12 spawn_at=12
    local phase=0 ship_x=16 flash=0
    local p1x=-1 p1y=-1 p2x=-1 p2y=-1
    local b1x=-1 b1y=-1 b2x=-1 b2y=-1
    local i pick any_alive lowest r c breed fy
    declare -a ALIVE=() FLASH=()

    reseed() {
        ALIVE=(); FLASH=()
        # 3 alien rows x 6 aliens, 4-col spacing (3-wide sprites)
        for (( i = 0; i < 18; i++ )); do
            ALIVE[i]=1; FLASH[i]=-1000
        done
        origin=2; dirn=1; drop=0; step=0
        spawn_every=$(( 16 - 2 * wave ))
        if (( spawn_every < 7 )); then spawn_every=7; fi
        spawn_at=$spawn_every
    }
    reseed

    quiet_exit() {
        # Clear only the 12 rows the game owns (rows_base..bottom). The old
        # version started one row above the strip for the farewell message;
        # at the minimum height that extra row is the progress frame's last
        # line, so stopping the game erased part of the loading screen.
        (( painted != 0 )) || return 0
        local i
        for (( i = 0; i < 12; i++ )); do
            printf '\033[%d;1H\033[K' "$(( rows_base + i ))" 2>/dev/null || true
        done
        painted=0
    }
    farewell() {
        # If the terminal was too small to ever paint a frame, there is no
        # strip to write over -- and rows_base may be inside the progress
        # frame. Stay silent rather than damage the loading screen.
        (( painted != 0 )) || return 0
        local msg="${1:-arcade closed}"
        quiet_exit
        # rows_base is inside the strip, below the progress frame at every
        # size where the game was allowed to run.
        printf '\033[%d;1H\033[K\033[38;5;245m        %s\033[0m' \
            "$rows_base" "$msg"
    }
    finish() {
        if [[ -n "$tty_saved" ]]; then
            stty "$tty_saved" <&0 2>/dev/null || true
            tty_saved=""
        fi
        if (( cleaned == 0 )); then
            quiet_exit
            tput cnorm 2>/dev/null || true
        fi
    }
    trap 'ilog "exit trap (TERM/INT/EXIT)"; finish; exit 0' TERM INT EXIT

    # Terminal resizes: non-interactive bash inherits SIGWINCH as ignored and
    # refuses to trap it, so the poll below is the real mechanism; keep the
    # trap anyway for shells that do deliver WINCH. On any change the OLD
    # (stale) strip is erased at its previous coordinates first — a mid-step
    # resize can never leave ghosts or scroll the screen.
    trap 'geo_dirty=1' WINCH

    # Swallow stale bytes queued from pre-step gum prompts (1ms drain).
    while read -rsN1 -t 0.001 -u 0 pick; do :; done 2>/dev/null

    while :; do
        # Orphan-proof: if the installer shell died (Ctrl-C / ERR trap), no one
        # will ever remove the stop file — bail out instead of haunting the
        # console with a stale-geometry strip. kill -0 is a builtin: no fork.
        if ! kill -0 "$myppid" 2>/dev/null; then
            cleaned=1
            ilog "exit orphan parent=$myppid died geo=${lines}x${cols}"
            quiet_exit
            break
        fi
        if [[ ! -e "$stopfile" ]]; then
            cleaned=1
            ilog "exit stopfile geo=${lines}x${cols}"
            farewell
            tput cnorm 2>/dev/null || true
            break
        fi

        # ── input ──
        pick=""
        ttrc=0
        read -rsN1 -t 0.055 pick 2>/dev/null || ttrc=$?
        if [[ $ttrc == 1 ]]; then
            # stdin closed (Renamed pipe tee'd out mid-step): yield instead of
            # spinning; a real TTY never EOFs while the installer owns it.
            sleep 0.25 2>/dev/null || true
        fi
        if [[ "$pick" == $'\e' ]]; then
            read -rsN2 -t 0.05 pick 2>/dev/null || true
            if [[ "$pick" == "[C" ]]; then
                if (( ship_x < FW - 3 )); then ship_x=$(( ship_x + 1 )); fi
            elif [[ "$pick" == "[D" ]]; then
                if (( ship_x > 3 )); then ship_x=$(( ship_x - 1 )); fi
            fi
        elif [[ "$pick" == "d" ]]; then
            if (( ship_x < FW - 3 )); then ship_x=$(( ship_x + 1 )); fi
        elif [[ "$pick" == "a" ]]; then
            if (( ship_x > 3 )); then ship_x=$(( ship_x - 1 )); fi
        elif [[ "$pick" == " " ]]; then
            if [[ $p1y -lt 0 ]]; then
                p1x=$ship_x; p1y=$(( SHIP_R - 1 ))
            elif [[ $p2y -lt 0 ]]; then
                p2x=$ship_x; p2y=$(( SHIP_R - 1 ))
            fi
        elif [[ "$pick" == "q" ]]; then
            cleaned=1
            # Per-session kill switch: q opts out of the arcade for every
            # remaining step (invaders_start checks INVADERS_OPTOUT).
            : > "$INVADERS_OPTOUT" 2>/dev/null || true
            ilog "exit q — arcade opted out for the session geo=${lines}x${cols}"
            farewell "arcade off for this session"
            tput cnorm 2>/dev/null || true
            break
        fi

        # ── geometry: cheap poll every 8 ticks (~0.45s), repaint + erase
        # the old strip only when the terminal actually changed ──
        if (( frame % 8 == 0 )) || (( geo_dirty != 0 )); then
            geo_dirty=0
            local nl nc
            nl=$(term_lines) 2>/dev/null || nl=24
            nc=$(term_cols)  2>/dev/null || nc=80
            if [[ "$nl/$nc" != "$lines/$cols" ]]; then
                ilog "geo ${lines}x${cols} -> ${nl}x${nc} frame=$frame"
                if (( painted != 0 )); then quiet_exit; fi
                lines=$nl
                cols=$nc
                if (( cols < 40 )); then cols=40; fi
            fi
        fi
        frame=$(( frame + 1 ))
        if (( frame > 1000 )); then frame=0; fi
        # The progress frame owns (lines-h)/2 .. +h where h is 8 (or 14 with
        # the logo at cols >= 58); the strip (rows_base..bottom) needs the row
        # below the frame clear: minimum height = h + 28, else the game idles
        # until the terminal grows.
        local content_h=8
        if [[ $cols -ge 58 ]]; then content_h=14; fi
        if (( lines < content_h + 28 )); then
            if [[ "$lines/$cols" != "${refuse_last:-}" ]]; then
                refuse_last="$lines/$cols"
                ilog "idle ${lines}x${cols} too small, need h=${content_h}+28 rows of air"
            fi
            continue
        fi
        refuse_last=""
        bottom=$(( lines - BOTTOM_PAD ))
        rows_base=$(( bottom - 11 ))
        left=$(( (cols - FW) / 2 ))
        if (( left < 1 )); then left=1; fi

        # ── aliens: next wave on wipeout, march + bounce otherwise ──
        any_alive=0
        for (( i = 0; i < 18; i++ )); do
            if [[ ${ALIVE[i]} -eq 1 ]]; then any_alive=1; fi
        done
        if (( any_alive == 0 )); then
            score=$(( score + 50 * wave ))
            wave=$(( wave + 1 ))
            reseed
        else
            step=$(( step + 1 ))
            if (( step >= step_every )); then
                step=0
                phase=$(( 1 - phase ))
                origin=$(( origin + dirn ))
                if (( origin < 1 )) || (( origin + 23 > FW )); then
                    dirn=$(( -dirn ))
                    drop=$(( drop + 1 ))
                    if (( drop > 5 )); then drop=5; fi
                fi
            fi
        fi

        # ── breach: an invader reached the ship line ──
        lowest=-1
        for (( i = 17; i >= 0; i-- )); do
            if [[ ${ALIVE[i]} -eq 1 ]]; then
                lowest=$(( i / 6 + drop ))
                break
            fi
        done
        if (( lowest >= SHIP_R - 1 )); then
            lives=$(( lives - 1 ))
            flash=6
            if (( lives <= 0 )); then
                lives=3
                score=$(( score / 2 ))
            fi
            reseed
        fi

        # ── player bullets: rise 1 row/tick (2 would skip alien lanes) ──
        if (( p1y >= 0 )); then
            p1y=$(( p1y - 1 ))
            if (( p1y < 0 )); then p1y=-1; fi
        fi
        if (( p2y >= 0 )); then
            p2y=$(( p2y - 1 ))
            if (( p2y < 0 )); then p2y=-1; fi
        fi
        for (( i = 0; i < 18; i++ )); do
            if [[ ${ALIVE[i]} -eq 0 ]]; then continue; fi
            fy=$(( i / 6 + drop ))
            c=$(( origin + (i % 6) * 4 ))
            if (( p1y == fy )) && (( p1x >= c && p1x <= c + 2 )); then
                ALIVE[i]=0; FLASH[i]=$frame; p1y=-1; score=$(( score + 10 ))
            elif (( p2y == fy )) && (( p2x >= c && p2x <= c + 2 )); then
                ALIVE[i]=0; FLASH[i]=$frame; p2y=-1; score=$(( score + 10 ))
            fi
        done

        # ── invader bombs: spawn on cadence from a live column, drop 1/tick ──
        spawn_at=$(( spawn_at - 1 ))
        if (( spawn_at <= 0 )); then
            spawn_at=$spawn_every
            pick=-1
            for (( i = 0; i < 8; i++ )); do
                pick=$(( RANDOM % 18 ))
                if [[ ${ALIVE[pick]} -eq 1 ]]; then break; fi
                pick=-1
            done
            if (( pick >= 0 )); then
                # re-aim at the lowest alien in that column so drops look fair
                fy=$(( pick % 6 ))
                local col
                col=$(( pick % 6 ))
                for (( i = pick; i < 18; i += 6 )); do
                    if [[ ${ALIVE[i]} -eq 1 ]]; then pick=$i; fi
                done
                # if the column died mid-aim, skip this cadence instead of
                # bombing from a dead alien's dust
                if [[ ${ALIVE[pick]} -eq 1 ]]; then
                    if (( b1y < 0 )); then
                        b1x=$(( origin + col * 4 + 1 ))
                        b1y=$(( pick / 6 + drop + 1 ))
                    elif (( b2y < 0 )); then
                        b2x=$(( origin + col * 4 + 1 ))
                        b2y=$(( pick / 6 + drop + 1 ))
                    fi
                fi
            fi
        fi
        if (( b1y >= 0 )); then
            b1y=$(( b1y + 1 ))
            if (( b1y > SHIP_R )); then b1y=-1; b1x=-1; fi
        fi
        if (( b2y >= 0 )); then
            b2y=$(( b2y + 1 ))
            if (( b2y > SHIP_R )); then b2y=-1; b2x=-1; fi
        fi
        if [[ $b1y == $SHIP_R ]] && (( b1x >= ship_x - 1 && b1x <= ship_x + 1 )); then
            b1y=-1; lives=$(( lives - 1 )); flash=6
            if (( lives <= 0 )); then lives=3; score=$(( score / 2 )); fi
        elif [[ $b2y == $SHIP_R ]] && (( b2x >= ship_x - 1 && b2x <= ship_x + 1 )); then
            b2y=-1; lives=$(( lives - 1 )); flash=6
            if (( lives <= 0 )); then lives=3; score=$(( score / 2 )); fi
        fi
        if (( flash > 0 )); then flash=$(( flash - 1 )); fi

        # ── render: 12 rows, top to bottom, everything erased each pass ──
        painted=1
        OUT=""
        # header: rows_base. Build the widest help text that actually fits,
        # keeping the banner aligned with the field's left edge. The old line
        # was 60 cols wide with "(beta)"; at 80 cols it overflowed by two
        # characters, and the wrapped "op" landed on the first alien row
        # (where the field clear, which starts at $left, never erased it).
        # Keep the whole banner on one row at every width.
        local beta_tag="" title="FEATHERLITE INVADERS" help=""
        if (( cols >= 80 )); then beta_tag=" (beta)"; fi
        title+="$beta_tag"
        local help_full="  · ◀ ▶ a/d move · space shoot · q stop"
        local help_short="  · a/d move · space shoot · q"
        local help_tiny="  · a/d · space · q"
        local avail=$(( cols - left + 1 ))
        if (( ${#title} + ${#help_full} + 2 <= avail )); then
            help="$help_full"   # +2: the two arrow glyphs can be wide
        elif (( ${#title} + ${#help_short} <= avail )); then
            help="$help_short"
        elif (( ${#title} + ${#help_tiny} <= avail )); then
            help="$help_tiny"
        fi
        emit '\033[%d;1H\033[K\033[%d;%dH\033[38;5;198m%s\033[38;5;245m%s\033[0m' \
            "$rows_base" "$rows_base" "$left" "$title" "$help" 2>/dev/null || true
        # alien field rows 0..SHIP_R: rows_base+1..rows_base+9
        for (( i = 0; i <= SHIP_R; i++ )); do
            emit '\033[%d;%dH\033[K' "$(( rows_base + 1 + i ))" "$left" 2>/dev/null || true
        done
        # aliens / recent explosions
        for (( i = 0; i < 18; i++ )); do
            fy=$(( i / 6 + drop ))
            c=$(( origin + (i % 6) * 4 ))
            r=$(( rows_base + 1 + fy ))
            if [[ ${ALIVE[i]} -eq 1 ]]; then
                if (( fy >= SHIP_R )); then continue; fi   # guard: never past ship
                breed="38;5;212"
                case $(( i / 6 )) in
                    1) breed="38;5;141" ;;
                    2) breed="38;5;45" ;;
                esac
                if (( phase == 1 )); then
                    emit '\033[%d;%dH\033[%sm▀▄▀\033[0m' "$r" "$(( left + c ))" "$breed" 2>/dev/null || true
                else
                    emit '\033[%d;%dH\033[%sm▄▀▄\033[0m' "$r" "$(( left + c ))" "$breed" 2>/dev/null || true
                fi
            elif (( (frame - FLASH[i]) < 3 )); then
                emit '\033[%d;%dH\033[38;5;196m✶✶✶\033[0m' "$r" "$(( left + c ))" 2>/dev/null || true
            fi
        done
        # player bullets
        if (( p1y >= 0 )); then
            emit '\033[%d;%dH\033[38;5;231m│\033[0m' \
                "$(( rows_base + 1 + p1y ))" "$(( left + p1x ))" 2>/dev/null || true
        fi
        if (( p2y >= 0 )); then
            emit '\033[%d;%dH\033[38;5;231m│\033[0m' \
                "$(( rows_base + 1 + p2y ))" "$(( left + p2x ))" 2>/dev/null || true
        fi
        # bombs
        if (( b1y >= 0 )); then
            emit '\033[%d;%dH\033[38;5;208m◆\033[0m' \
                "$(( rows_base + 1 + b1y ))" "$(( left + b1x ))" 2>/dev/null || true
        fi
        if (( b2y >= 0 )); then
            emit '\033[%d;%dH\033[38;5;208m◆\033[0m' \
                "$(( rows_base + 1 + b2y ))" "$(( left + b2x ))" 2>/dev/null || true
        fi
        # ship (red + BREACH! while flashing)
        if (( flash > 0 )); then
            local ship_txt="┬▲┬ BREACH!"
            # A ship at the right edge would otherwise wrap "BREACH!" onto
            # the HUD row; drop the word rather than let it escape the field.
            if (( left + ship_x - 1 + ${#ship_txt} - 1 > cols )); then
                ship_txt="┬▲┬"
            fi
            emit '\033[%d;%dH\033[1m\033[38;5;196m%s\033[0m' \
                "$(( rows_base + 1 + SHIP_R ))" "$(( left + ship_x - 1 ))" "$ship_txt" 2>/dev/null || true
        else
            emit '\033[%d;%dH\033[38;5;45m┬▲┬\033[0m' \
                "$(( rows_base + 1 + SHIP_R ))" "$(( left + ship_x - 1 ))" 2>/dev/null || true
        fi
        # hud: rows_base + 10
        emit '\033[%d;%dH\033[K\033[38;5;45m SCORE %06d\033[38;5;245m   WAVE %d   LIVES ' \
            "$(( rows_base + 10 ))" "$left" "$score" "$wave" 2>/dev/null || true
        emit '\033[38;5;212m'
        for (( i = 0; i < lives; i++ )); do
            emit '▲ ' 2>/dev/null || true
        done
        emit '\033[0m' 2>/dev/null || true
        # One write for the whole frame (see emit above).
        printf '%s' "$OUT" 2>/dev/null || true
    done
    finish || true
}

# Starts the game in a background subshell (stdout = this terminal).
invaders_start() {
    if [[ -n "$INVADERS_PID" ]]; then return 0; fi

    # Strictly opt-in: no spawn unless the user enabled the arcade in the
    # config menu. Pressing q during play also touched the opt-out file, and
    # that silences every remaining step of this session.
    if [[ "${CONFIG[play_invaders]:-off}" != "on" ]]; then return 0; fi
    if [[ -e "$INVADERS_OPTOUT" ]]; then return 0; fi

    # Kill any orphan left behind by a dead installer (fixed pidfile):
    # strip races and double-headers never get a chance to exist.
    if [[ -e "$INVADERS_PIDFILE" ]]; then
        local oldpid
        oldpid=$(cat "$INVADERS_PIDFILE" 2>/dev/null) || oldpid=""
        if [[ "$oldpid" =~ ^[0-9]+$ ]] && kill -0 "$oldpid" 2>/dev/null; then
            rm -f "$INVADERS_STOP"
            kill "$oldpid" 2>/dev/null || true
            wait_or_timeout() {   # bounded: never wedge the installer on a zombie
                local n=0
                while (( n < 20 )); do
                    kill -0 "$oldpid" 2>/dev/null || return 0
                    n=$(( n + 1 ))
                    sleep 0.05
                done
                kill -9 "$oldpid" 2>/dev/null || true
            }
            wait_or_timeout
            printf '%s killed stale game pid=%s\n' "${EPOCHREALTIME:-}" "$oldpid" >> "$INVADERS_LOG" 2>/dev/null || true
            rm -f "$INVADERS_PIDFILE"
        fi
    fi

    if ! : > "$INVADERS_STOP" 2>/dev/null; then return 0; fi
    : > "$INVADERS_PIDFILE" 2>/dev/null || return 0

    # POSIX redirects a background job's stdin to /dev/null when job control
    # is off (how the installer's bash runs) — without an explicit source the
    # game would read nothing: no keys, tty hold measures /dev/null and the
    # console would echo every keystroke raw while the game renders. The
    # explicit source wins; the controlling terminal drives the game.
    local stdin_src=/dev/tty
    if ! { : < /dev/tty; } 2>/dev/null; then
        stdin_src=/dev/null
        printf '%s no controlling tty — game input disabled\n' "${EPOCHREALTIME:-}" >> "$INVADERS_LOG" 2>/dev/null || true
    fi
    invaders_play "$INVADERS_STOP" < "$stdin_src" &
    INVADERS_PID=$!
    echo "$INVADERS_PID" > "$INVADERS_PIDFILE" 2>/dev/null || true
}

# Ends the current game (if any): stop file vanishes, one SIGTERM backup,
# quiet re-join. Safe to call repeatedly.
invaders_stop() {
    if [[ -n "$INVADERS_PID" ]]; then
        rm -f "$INVADERS_STOP" 2>/dev/null || true
        kill "$INVADERS_PID" 2>/dev/null || true
        wait "$INVADERS_PID" 2>/dev/null || true
        INVADERS_PID=""
        printf '%s installer stop\n' "${EPOCHREALTIME:-}" >> "$INVADERS_LOG" 2>/dev/null || true
    fi
    rm -f "$INVADERS_PIDFILE" 2>/dev/null || true
    return 0
}
run_step_visual() {
    # Runs a function/command in the CURRENT shell (no subshell), so CONFIG
    # changes persist. Additionally shows a live percent bar + step title +
    # a live-scrolling box of the step's own command output while it runs.
    local step_num="$1" total="$2" title="$3"
    shift 3
    local func="$1"; shift

    local logfile
    logfile=$(mktemp)
    STEP_LOG="$logfile"

    # Percent range this step owns, from where the previous step left off to
    # where the next starts. Progress within it is approximated from how
    # much log output has appeared so far, capped short of the next step's
    # value so it never overshoots before the step actually finishes.
    local base_pct=$(( (step_num - 1) * 100 / total ))
    local next_pct=$(( step_num * 100 / total ))
    local range=$(( next_pct - base_pct ))
    [[ $range -lt 1 ]] && range=1

    # Redraws reposition to the top (`tput cup`) instead of re-clearing —
    # frames are a fixed size, so this avoids visible flicker. Content
    # height must match what draw_progress_bar prints at this width: 6
    # extra lines for the logo when the terminal is wide enough to show it.
    local cols; cols=$(term_cols)
    local content_height=8
    [[ $cols -ge 58 ]] && content_height=$(( content_height + 6 ))
    local top_row; top_row=$(vpad_for "$content_height")

    clear
    tput civis
    # The progress frame and the game are independent writers sharing one
    # terminal. Turn autowrap off for the duration so a line that is one cell
    # too wide (a long title, a font that measures a glyph differently) clips
    # at the right edge instead of wrapping and scrolling the screen. The
    # explicit clipping in both renderers is the primary fix; this is the
    # belt-and-suspenders guard. Restored before any normal UI/error output.
    printf '\033[?7l' 2>/dev/null || true
    (
        # Geometry is re-checked every frame, not pinned: a mid-step
        # terminal resize otherwise leaves cup repositioning stale
        # coordinates and shreds overlapping frames across the screen.
        # A real size change clears and rebuilds; identical geometry
        # keeps the flicker-free cup repositioning. Both dimensions are
        # watched — columns alone missed height-only resizes, which stale
        # top_row the same way.
        last_cols="$cols"
        last_rows=$(term_lines)
        while true; do
            cols=$(term_cols)
            rows_now=$(term_lines)
            if [[ "$cols" != "$last_cols" || "$rows_now" != "$last_rows" ]]; then
                clear
                content_height=8
                [[ $cols -ge 58 ]] && content_height=$(( content_height + 6 ))
                # Anchor the banner across resizes instead of re-centering it
                # on every size change (which made it visibly jump while the
                # game was running). Keep the current top row unless the new
                # height can no longer fit both the frame and the game strip.
                local reserve=0
                if [[ "${CONFIG[play_invaders]:-off}" == "on" \
                      && ! -e "$INVADERS_OPTOUT" ]] \
                   && (( rows_now >= content_height + 28 )); then
                    reserve=14   # frame must end above rows_base (rows-13)
                fi
                local max_top=$(( rows_now - content_height - reserve ))
                if (( max_top < 0 )); then max_top=0; fi
                if (( top_row > max_top )); then
                    top_row=$max_top
                fi
                last_cols=$cols
                last_rows=$rows_now
            fi
            local lines sub live_pct
            lines=$(wc -l < "$logfile" 2>/dev/null || echo 0)
            sub=$(( lines / 4 ))
            [[ $sub -gt $(( range - 1 )) ]] && sub=$(( range - 1 ))
            [[ $sub -lt 0 ]] && sub=0
            live_pct=$(( base_pct + sub ))
            draw_progress_bar "$live_pct" "$step_num" "$total" "$title" "$cols" "$top_row"
            sleep 0.3
        done
    ) &
    local display_pid=$!
    DISPLAY_PID="$display_pid"

    # Bottom-strip Space Invaders for the duration of the step (may take
    # many minutes on slow disks). Strictly opt-in — invaders_start returns
    # immediately unless the user enabled the arcade in the config menu (and
    # hasn't opted out mid-session with q). The progress frame never paints
    # below its centered block, so the strip belongs to the game exclusively.
    # Stopped right after the step function returns, below.
    invaders_start

    # Capture the status instead of letting `set -e`/the global ERR trap abort
    # before we can show the step's actual output. This is what turns a bare
    # "ERROR at line N" into pacman's real diagnostic ("target not found",
    # mirror timeout, not enough space, signature failure, ...).
    #
    # IMPORTANT: calling the function as the left side of `||` disables
    # `set -e` for everything inside it (a Bash rule, not a bug here). Steps
    # must therefore explicitly fail on the commands whose failure matters —
    # see the pacstrap/kernel checks in install_base_system and
    # install_extra_kernels. Without that, a failed base install sailed
    # through and only surfaced later as a misleading bootloader error.
    local status=0
    "$func" "$@" > "$logfile" 2>&1 || status=$?

    invaders_stop

    # `wait` on a job we just killed reports its SIGTERM exit status (143) —
    # that's expected, not a real failure, but under `set -e` a bare nonzero
    # return here would trigger the global ERR trap and kill the whole
    # installer. `|| true` on both is required, not cosmetic.
    kill "$display_pid" 2>/dev/null || true
    wait "$display_pid" 2>/dev/null || true
    DISPLAY_PID=""
    tput cnorm
    printf '\033[?7h' 2>/dev/null || true

    if [[ $status -ne 0 ]]; then
        clear
        if have_gum; then
            gum style --foreground 196 --bold --margin "1 2" \
                "❌ Step failed: $title" \
                "Exit status: $status"
        else
            echo -e "${RED}ERROR: Step failed: $title (exit $status)${NC}"
        fi
        # The live output box is gone by design, but on an actual failure
        # "Step failed: X" with no detail at all is worse than the box —
        # show what the step actually printed before it died.
        if [[ -s "$logfile" ]]; then
            echo ""
            echo "Last 30 lines of output:"
            tail -n 30 "$logfile" 2>/dev/null || true
        else
            echo ""
            echo "The step produced no output."
        fi
        # Keep the complete log: the tail above is often enough, but a long
        # pacman/transaction error can have the useful line farther back.
        local failed_log="/tmp/featherlite-install-failed.log"
        if cp "$logfile" "$failed_log" 2>/dev/null; then
            echo ""
            echo "Full step log saved to: $failed_log"
        fi
        rm -f "$logfile"
        STEP_LOG=""
        echo ""
        if have_gum; then
            gum input --placeholder "Press Enter to exit..." --width 50 || true
        else
            read -r -p "Press Enter to exit..." _ < /dev/tty || true
        fi
        # Exit explicitly. Returning nonzero here would go through the global
        # ERR trap, clear the screen, and replace the useful output above with
        # the generic "ERROR at line N" box.
        exit "$status"
    fi

    # Step functions print warnings into the captured log, which is deleted
    # on success. Surface them so "failed — continuing" messages are not lost.
    if grep -qE 'WARN:|⚠' "$logfile" 2>/dev/null; then
        echo ""
        grep -E 'WARN:|⚠' "$logfile" | tail -n 8
        echo ""
    fi

    rm -f "$logfile"
    STEP_LOG=""
    return 0
}

# ────────────────────────────────────────────────────────────────────────────────
# 1. INSTALLER LANGUAGE
# ────────────────────────────────────────────────────────────────────────────────

select_installer_language() {
    show_header
    show_submenu_header "🌐 Installer Language"
    echo ""
    show_info "Select the language for this installer interface"
    echo ""

    local languages=(
        "English"
        "Deutsch (German)"
        "Español (Spanish)"
        "Français (French)"
        "Italiano (Italian)"
        "Português (Portuguese)"
        "Русский (Russian)"
        "日本語 (Japanese)"
        "中文 (Chinese)"
        "한국어 (Korean)"
        "العربية (Arabic)"
        "Polski (Polish)"
        "Nederlands (Dutch)"
        "Türkçe (Turkish)"
    )

    local selection=""
    selection=$(printf '%s\n' "${languages[@]}" | gum choose --height 15 --header "Choose language:") || true

    if [[ -n "$selection" ]]; then
        CONFIG[installer_lang]="$selection"
        show_success "Language set to: $selection"
    fi

    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# 2. LOCALES (System Language + Keyboard)
# ────────────────────────────────────────────────────────────────────────────────

select_locales() {
    show_header
    show_submenu_header "🗺️ System Locales"
    echo ""

    show_info "Select your system locale (language & encoding)"
    echo ""

    local locales=(
        "en_US.UTF-8"
        "en_GB.UTF-8"
        "de_DE.UTF-8"
        "fr_FR.UTF-8"
        "es_ES.UTF-8"
        "it_IT.UTF-8"
        "pt_BR.UTF-8"
        "pt_PT.UTF-8"
        "ru_RU.UTF-8"
        "ja_JP.UTF-8"
        "ko_KR.UTF-8"
        "zh_CN.UTF-8"
        "zh_TW.UTF-8"
        "ar_SA.UTF-8"
        "pl_PL.UTF-8"
        "nl_NL.UTF-8"
        "tr_TR.UTF-8"
        "vi_VN.UTF-8"
        "sv_SE.UTF-8"
        "da_DK.UTF-8"
        "fi_FI.UTF-8"
        "nb_NO.UTF-8"
        "cs_CZ.UTF-8"
        "hu_HU.UTF-8"
        "el_GR.UTF-8"
        "he_IL.UTF-8"
        "th_TH.UTF-8"
        "id_ID.UTF-8"
        "uk_UA.UTF-8"
        "ro_RO.UTF-8"
    )

    local locale_selection=""
    locale_selection=$(printf '%s\n' "${locales[@]}" | gum filter --placeholder "Search locale..." --height 12) || true

    if [[ -n "$locale_selection" ]]; then
        CONFIG[locale]="$locale_selection"
        show_success "System locale: $locale_selection"
    fi

    echo ""

    show_info "Select your keyboard layout"
    echo ""

    local keyboards=(
        "us"
        "uk"
        "de"
        "fr"
        "es"
        "it"
        "pt-latin9"
        "br-abnt2"
        "ru"
        "pl"
        "cz"
        "hu"
        "se"
        "no"
        "dk"
        "fi"
        "nl"
        "be"
        "ch"
        "at"
        "jp106"
        "kr"
        "ara"
        "tr"
        "gr"
        "il"
        "latam"
        "dvorak"
        "colemak"
    )

    local kb_selection=""
    kb_selection=$(printf '%s\n' "${keyboards[@]}" | gum filter --placeholder "Search keyboard layout..." --height 12) || true

    if [[ -n "$kb_selection" ]]; then
        CONFIG[keyboard]="$kb_selection"
        loadkeys "$kb_selection" 2>/dev/null || true
        show_success "Keyboard layout: $kb_selection"
    fi

    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# 3. DISK CONFIGURATION
# ────────────────────────────────────────────────────────────────────────────────

# ────────────────────────────────────────────────────────────────────────────────
# 3a. PARTITIONING MODE SELECTION
# ────────────────────────────────────────────────────────────────────────────────

select_partitioning_mode() {
    show_header
    show_submenu_header "💾 Disk Configuration"
    echo ""

    local mode_options=(
        "Auto    │ Wipe entire disk and partition automatically (Recommended)"
        "Manual  │ Choose existing partitions (dual-boot, custom layouts)"
    )

    local mode_sel="" mode_status=0
    mode_sel=$(printf '%s\n' "${mode_options[@]}" | gum choose --height 4 \
        --header "Select partitioning mode:") || mode_status=$?

    if [[ $mode_status -ne 0 ]]; then
        show_info "Partitioning mode unchanged"
        sleep 0.5
        return 0
    fi

    if [[ "$mode_sel" == "Manual"* ]]; then
        CONFIG[partition_mode]="manual"
        manual_partitioning
    else
        if select_disk; then
            CONFIG[partition_mode]="auto"
        fi
    fi
}

# ────────────────────────────────────────────────────────────────────────────────
# 3b. MANUAL PARTITIONING
# ────────────────────────────────────────────────────────────────────────────────

manual_partitioning() {
    show_header
    show_submenu_header "💾 Manual Partitioning"
    echo ""

    gum style --foreground 226 --bold --margin "0 2" \
        "ℹ️  Your partitions will not be wiped — only the ones you assign will be formatted."
    echo ""

    # Show current layout
    gum style --foreground 245 --margin "0 2" \
        "$(lsblk -o NAME,SIZE,FSTYPE,LABEL,TYPE,MOUNTPOINT 2>/dev/null)"
    echo ""

    # Optionally launch cfdisk so the user can create partitions first
    if confirm_action "Launch cfdisk to create or modify partitions first?"; then
        local disks=()
        while IFS= read -r line; do
            [[ -n "$line" ]] && disks+=("$line")
        done < <(lsblk -dpno NAME,SIZE,MODEL 2>/dev/null \
            | { grep -E '^/dev/(sd|nvme|vd|mmcblk)' || true; } | sed 's/  */ /g')

        if [[ ${#disks[@]} -gt 0 ]]; then
            local disk_sel=""
            disk_sel=$(printf '%s\n' "${disks[@]}" | gum choose --height 10 \
                --header "Select disk to open in cfdisk:") || true
            if [[ -n "$disk_sel" ]]; then
                local target_disk
                target_disk=$(echo "$disk_sel" | awk '{print $1}')
                cfdisk "$target_disk" || true
                partprobe "$target_disk" || true
                udevadm settle
            fi
        fi

        # Refresh view after cfdisk
        show_header
        show_submenu_header "💾 Manual Partitioning"
        echo ""
        gum style --foreground 245 --margin "0 2" "Updated disk layout:"
        echo ""
        gum style --foreground 245 --margin "0 2" \
            "$(lsblk -o NAME,SIZE,FSTYPE,LABEL,TYPE,MOUNTPOINT 2>/dev/null)"
        echo ""
    fi

    # Build list of all available partitions
    local partitions=()
    while IFS= read -r line; do
        [[ -n "$line" ]] && partitions+=("$line")
    done < <(lsblk -lpno NAME,SIZE,FSTYPE,LABEL,TYPE 2>/dev/null \
        | { awk '$NF == "part" && $1 ~ /^\/dev\/(sd|nvme|vd|mmcblk)/' || true; } \
        | sed 's/  */ /g')

    if [[ ${#partitions[@]} -eq 0 ]]; then
        show_error "No partitions found. Create partitions first and try again."
        gum input --placeholder "Press Enter to continue..." --width 50 || true
        return
    fi

    # ── Boot / EFI partition ──────────────────────────────────────────────────
    echo ""
    if [[ "${CONFIG[uefi]}" == "yes" ]]; then
        show_info "Select EFI System Partition (ESP) — required for UEFI"
    else
        show_info "Select boot partition  (or skip to keep /boot on the root partition)"
    fi
    echo ""

    # UEFI must have an ESP: firmware cannot read kernels/configs from a
    # btrfs/ext4 root, so do not offer the BIOS "skip" option there.
    local boot_options=()
    if [[ "${CONFIG[uefi]}" != "yes" ]]; then
        boot_options+=("-- Skip (no separate boot partition) --")
    fi
    for p in "${partitions[@]}"; do boot_options+=("$p"); done

    local boot_sel="" boot_status=0
    boot_sel=$(printf '%s\n' "${boot_options[@]}" | gum choose --height 14 \
        --header "Boot / EFI partition:") || boot_status=$?

    if [[ $boot_status -ne 0 ]]; then
        show_info "Boot partition selection cancelled"
        return
    fi

    if [[ "$boot_sel" == "-- Skip"* ]]; then
        CONFIG[boot_part]=""
        CONFIG[reuse_efi]="no"
        show_info "No separate boot partition — /boot will live on the root partition"
    elif [[ -z "$boot_sel" ]]; then
        show_error "No boot/EFI partition selected."
        gum input --placeholder "Press Enter to continue..." --width 50 || true
        return
    else
        CONFIG[boot_part]=$(echo "$boot_sel" | awk '{print $1}')
        show_success "Boot/EFI partition: ${CONFIG[boot_part]}"

        if [[ "${CONFIG[uefi]}" == "yes" ]]; then
            echo ""
            gum style --foreground 226 --bold --margin "0 2" \
                "Dual-boot tip: If this ESP already contains Windows boot files, choose 'Reuse'." \
                "Choosing 'Format' will wipe the ESP and break the Windows boot entry."
            echo ""

            local efi_action=""
            efi_action=$(printf '%s\n' \
                "Format  │ Wipe and format as FAT32  (single-OS or new ESP)" \
                "Reuse   │ Mount without formatting   (Windows dual-boot)" \
                | gum choose --height 4 --header "What to do with this EFI partition:") || true

            if [[ -z "$efi_action" || "$efi_action" == "Reuse"* ]]; then
                CONFIG[reuse_efi]="yes"
                if [[ -z "$efi_action" ]]; then
                    show_warning "EFI action cancelled — reusing the existing ESP without formatting"
                else
                    show_success "EFI partition will be reused — dual-boot safe"
                fi
            else
                CONFIG[reuse_efi]="no"
                show_success "EFI partition will be formatted as FAT32"
            fi
        fi
    fi

    # ── Root partition ────────────────────────────────────────────────────────
    echo ""
    show_info "Select root partition"
    echo ""

    local root_sel=""
    root_sel=$(printf '%s\n' "${partitions[@]}" | gum choose --height 14 \
        --header "Root ( / ) partition:") || true

    if [[ -z "$root_sel" ]]; then
        show_error "No root partition selected."
        gum input --placeholder "Press Enter to continue..." --width 50 || true
        return
    fi

    CONFIG[root_part]=$(echo "$root_sel" | awk '{print $1}')
    show_success "Root partition: ${CONFIG[root_part]}"

    # Derive parent disk for the bootloader install
    local parent_disk
    parent_disk=$(lsblk -no PKNAME "${CONFIG[root_part]}" 2>/dev/null | head -1)
    if [[ -n "$parent_disk" ]]; then
        CONFIG[disk]="/dev/$parent_disk"
    else
        CONFIG[disk]="${CONFIG[root_part]}"
    fi

    # ── Filesystem ───────────────────────────────────────────────────────────
    echo ""
    show_info "Select filesystem for root partition"
    echo ""

    local filesystems=(
        "btrfs    │ Modern CoW filesystem with snapshots (Recommended)"
        "ext4     │ Traditional reliable filesystem"
        "xfs      │ High-performance filesystem"
    )

    local fs_selection=""
    fs_selection=$(printf '%s\n' "${filesystems[@]}" | gum choose --height 5 \
        --header "Filesystem:") || true

    if [[ -z "$fs_selection" ]]; then
        show_error "No filesystem selected."
        gum input --placeholder "Press Enter to continue..." --width 50 || true
        return
    fi

    CONFIG[filesystem]=$(echo "$fs_selection" | awk '{print $1}')
    show_success "Filesystem: ${CONFIG[filesystem]}"

    # ── Encryption ───────────────────────────────────────────────────────────
    echo ""
    show_info "Root Partition Encryption (LUKS2)"
    echo ""

    if confirm_action "Enable encryption on the root partition?" "no"; then
        CONFIG[encrypt]="yes"
        CONFIG[encrypt_boot]="no"   # manual mode: root-only encryption only

        echo ""
        local enc_pass1="" enc_pass2=""
        enc_pass1=$(gum input --password --placeholder "Enter encryption password" --width 50) || true
        enc_pass2=$(gum input --password --placeholder "Confirm encryption password" --width 50) || true

        if [[ "$enc_pass1" == "$enc_pass2" && -n "$enc_pass1" ]]; then
            CONFIG[encrypt_password]="$enc_pass1"
            show_success "Root encryption enabled"
        else
            show_error "Passwords don't match or empty. Encryption disabled."
            CONFIG[encrypt]="no"
            CONFIG[encrypt_password]=""
        fi
    else
        CONFIG[encrypt]="no"
        CONFIG[encrypt_boot]="no"
        CONFIG[encrypt_password]=""
        show_info "Encryption disabled"
    fi

    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# 3c. AUTO DISK SELECTION (original select_disk)
# ────────────────────────────────────────────────────────────────────────────────

select_disk() {
    show_header
    show_submenu_header "💾 Disk Configuration"
    echo ""

    gum style --foreground 196 --bold --margin "0 2" \
        "⚠️  WARNING: The selected disk will be COMPLETELY ERASED!"
    echo ""

    show_info "Select the target disk for installation"
    echo ""

    local disks=()
    while IFS= read -r line; do
        [[ -n "$line" ]] && disks+=("$line")
    done < <(lsblk -dpno NAME,SIZE,MODEL 2>/dev/null | { grep -E '^/dev/(sd|nvme|vd|mmcblk)' || true; } | sed 's/  */ /g')

    if [[ ${#disks[@]} -eq 0 ]]; then
        show_error "No suitable disks found!"
        gum input --placeholder "Press Enter to exit..." --width 50 || true
        exit 1
    fi

    local disk_selection="" disk_status=0
    disk_selection=$(printf '%s\n' "${disks[@]}" | gum choose --height 10 --header "Available disks:") || disk_status=$?

    if [[ $disk_status -ne 0 || -z "$disk_selection" ]]; then
        show_info "Disk selection cancelled — keeping current configuration"
        sleep 0.5
        return 1
    fi

    CONFIG[disk]=$(echo "$disk_selection" | awk '{print $1}')
    show_success "Selected disk: ${CONFIG[disk]}"

    echo ""
    gum style --foreground 245 --margin "0 2" \
        "$(lsblk "${CONFIG[disk]}" 2>/dev/null)"

    echo ""

    show_info "Select filesystem type"
    echo ""

    local filesystems=(
        "btrfs    │ Modern CoW filesystem with snapshots (Recommended)"
        "ext4     │ Traditional reliable filesystem"
        "xfs      │ High-performance filesystem"
    )

    local fs_selection=""
    fs_selection=$(printf '%s\n' "${filesystems[@]}" | gum choose --height 5 --header "Filesystem:") || true

    if [[ -n "$fs_selection" ]]; then
        CONFIG[filesystem]=$(echo "$fs_selection" | awk '{print $1}')
        show_success "Filesystem: ${CONFIG[filesystem]}"
    fi

    echo ""

    show_info "Disk Encryption (LUKS2)"
    echo ""

    if confirm_action "Enable full disk encryption?" "no"; then
        CONFIG[encrypt]="yes"

        echo ""
        local enc_pass1="" enc_pass2=""
        enc_pass1=$(gum input --password --placeholder "Enter encryption password" --width 50) || true
        enc_pass2=$(gum input --password --placeholder "Confirm encryption password" --width 50) || true

        if [[ "$enc_pass1" == "$enc_pass2" && -n "$enc_pass1" ]]; then
            CONFIG[encrypt_password]="$enc_pass1"
            show_success "Disk encryption enabled"

            # No separate boot-encryption scope: Limine boots kernels from
            # an unencrypted ESP at /boot in every layout, so there is only
            # ever one LUKS password, asked by the initramfs — never by the
            # bootloader. CONFIG[encrypt_boot] stays "no".
        else
            show_error "Passwords don't match or empty. Encryption disabled."
            CONFIG[encrypt]="no"
            CONFIG[encrypt_boot]="no"
            CONFIG[encrypt_password]=""
        fi
    else
        CONFIG[encrypt]="no"
        CONFIG[encrypt_boot]="no"
        CONFIG[encrypt_password]=""
        show_info "Disk encryption disabled"
    fi

    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# 4. SWAP CONFIGURATION
# ────────────────────────────────────────────────────────────────────────────────

configure_swap() {
    show_header
    show_submenu_header "🔄 Swap Configuration"
    echo ""

    show_info "Select swap type for your system"
    echo ""

    local swap_options=(
        "zram     │ Compressed RAM swap (Recommended, fast)"
        "file     │ Traditional swap file on disk"
        "none     │ No swap (not recommended)"
    )

    local swap_selection=""
    swap_selection=$(printf '%s\n' "${swap_options[@]}" | gum choose --height 5 --header "Swap type:") || true

    if [[ -n "$swap_selection" ]]; then
        CONFIG[swap]=$(echo "$swap_selection" | awk '{print $1}')
        show_success "Swap type: ${CONFIG[swap]}"

        if [[ "${CONFIG[swap]}" == "zram" ]]; then
            echo ""
            show_info "Select zram compression algorithm"
            echo ""

            local algos=(
                "zstd     │ Best compression ratio (Recommended)"
                "lz4      │ Fastest compression"
                "lzo      │ Balanced speed/ratio"
            )

            local algo_selection=""
            algo_selection=$(printf '%s\n' "${algos[@]}" | gum choose --height 5 --header "Algorithm:") || true

            if [[ -n "$algo_selection" ]]; then
                CONFIG[swap_algo]=$(echo "$algo_selection" | awk '{print $1}')
                show_success "Compression: ${CONFIG[swap_algo]}"
            fi
        fi
    fi

    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# 5. HOSTNAME
# ────────────────────────────────────────────────────────────────────────────────

configure_hostname() {
    show_header
    show_submenu_header "💻 Hostname"
    echo ""

    show_info "Enter a hostname for your system"
    show_info "(lowercase letters, numbers, and hyphens only)"
    echo ""

    local hostname=""
    hostname=$(gum input --placeholder "featherlite" --value "${CONFIG[hostname]}" --width 40 --header "Hostname:") || true

    if [[ "$hostname" =~ ^[a-z][a-z0-9-]*$ && ${#hostname} -le 63 ]]; then
        CONFIG[hostname]="$hostname"
        show_success "Hostname: ${CONFIG[hostname]}"
    else
        show_warning "Invalid hostname, using default: featherlite"
        CONFIG[hostname]="featherlite"
    fi

    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# 6. GRAPHICS DRIVER
# ────────────────────────────────────────────────────────────────────────────────

select_graphics_driver() {
    show_header
    show_submenu_header "🎮 Graphics Driver"
    echo ""

    local is_vm="no"
    if systemd-detect-virt -q 2>/dev/null; then
        is_vm="yes"
        gum style --foreground 82 --margin "0 2" "🔍 Virtual Machine detected."
        echo ""
    fi

    show_info "Select the graphics driver configuration for your system"
    echo ""

    # If VM, put "vm" first (better UX)
    local drivers=()
    if [[ "$is_vm" == "yes" ]]; then
        drivers+=("vm                   │ Virtual Machine")
    fi
    drivers+=(
        "intel                │ Intel Graphics"
        "amd                  │ AMD Graphics"
        "nvidia-turing        │ NVIDIA Turing+ (GTX 16 / RTX 20–50 series)"
        "nvidia-legacy        │ NVIDIA Maxwell–Volta (GTX 750–10, Titan V)"
        "intel-amd            │ Intel + AMD (Hybrid)"
        "intel-nvidia-turing  │ Intel + NVIDIA Turing+ (Optimus)"
        "intel-nvidia-legacy  │ Intel + NVIDIA Legacy (Optimus)"
        "amd-nvidia-turing    │ AMD + NVIDIA Turing+ (Hybrid)"
        "amd-nvidia-legacy    │ AMD + NVIDIA Legacy (Hybrid)"
    )
    if [[ "$is_vm" != "yes" ]]; then
        drivers+=("vm                   │ Virtual Machine")
    fi

    local driver_selection=""
    driver_selection=$(printf '%s\n' "${drivers[@]}" | gum choose --height 12 --header "Graphics driver:") || true

    if [[ -n "$driver_selection" ]]; then
        CONFIG[gfx_driver]=$(echo "$driver_selection" | awk '{print $1}')
        show_success "Graphics driver: ${CONFIG[gfx_driver]}"

        echo ""
        case "${CONFIG[gfx_driver]}" in
            "intel")
                gum style --foreground 245 --margin "0 2" "Packages: intel-drv"
                ;;
            "amd")
                gum style --foreground 245 --margin "0 2" "Packages: amd-drv"
                ;;
            "nvidia-turing")
                gum style --foreground 245 --margin "0 2" "Packages: nvidia-open-dkms nvidia-utils + extras"
                gum style --foreground 214 --margin "0 2" "⚠ Will configure: mkinitcpio modules + Limine kernel parameters"
                ;;
            "nvidia-legacy")
                gum style --foreground 245 --margin "0 2" "Packages: nvidia-580xx-dkms nvidia-580xx-utils + extras"
                gum style --foreground 214 --margin "0 2" "⚠ Will configure: mkinitcpio modules + Limine kernel parameters"
                ;;
            "intel-amd")
                gum style --foreground 245 --margin "0 2" "Packages: intel-drv + amd-drv"
                ;;
            "intel-nvidia-turing")
                gum style --foreground 245 --margin "0 2" "Packages: intel-drv + nvidia-open-dkms + extras"
                gum style --foreground 214 --margin "0 2" "⚠ Will configure: mkinitcpio modules + Limine kernel parameters"
                ;;
            "intel-nvidia-legacy")
                gum style --foreground 245 --margin "0 2" "Packages: intel-drv + nvidia-580xx-dkms + extras"
                gum style --foreground 214 --margin "0 2" "⚠ Will configure: mkinitcpio modules + Limine kernel parameters"
                ;;
            "amd-nvidia-turing")
                gum style --foreground 245 --margin "0 2" "Packages: amd-drv + nvidia-open-dkms + extras"
                gum style --foreground 214 --margin "0 2" "⚠ Will configure: mkinitcpio modules + Limine kernel parameters"
                ;;
            "amd-nvidia-legacy")
                gum style --foreground 245 --margin "0 2" "Packages: amd-drv + nvidia-580xx-dkms + extras"
                gum style --foreground 214 --margin "0 2" "⚠ Will configure: mkinitcpio modules + Limine kernel parameters"
                ;;
            "vm")
                gum style --foreground 245 --margin "0 2" "Packages: Foss"
                ;;
        esac
    fi

    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# 7. AUTHENTICATION (Users & Root)
# ────────────────────────────────────────────────────────────────────────────────

configure_authentication() {
    show_header
    show_submenu_header "👤 User Account Setup"
    echo ""

    show_info "Create your user account"
    echo ""

    local username=""
    username=$(gum input --placeholder "username" --width 40 --header "Username (lowercase):") || true

    if [[ ! "$username" =~ ^[a-z_][a-z0-9_-]*$ || ${#username} -gt 32 || -z "$username" ]]; then
        show_warning "Invalid username. Using 'user'"
        username="user"
    fi
    CONFIG[username]="$username"
    show_success "Username: ${CONFIG[username]}"

    echo ""

    local user_pass1="" user_pass2=""
    user_pass1=$(gum input --password --placeholder "Password for $username" --width 50) || true
    user_pass2=$(gum input --password --placeholder "Confirm password" --width 50) || true

    if [[ "$user_pass1" == "$user_pass2" && ${#user_pass1} -ge 1 ]]; then
        CONFIG[user_password]="$user_pass1"
        show_success "User password set"
    else
        show_error "Passwords don't match. Please reconfigure."
        sleep 1
        configure_authentication
        return
    fi

    echo ""
    show_submenu_header "🔐 Root Password"
    echo ""

    if confirm_action "Use same password for root?"; then
        CONFIG[root_password]="${CONFIG[user_password]}"
        show_success "Root password set (same as user)"
    else
        local root_pass1="" root_pass2=""
        root_pass1=$(gum input --password --placeholder "Root password" --width 50) || true
        root_pass2=$(gum input --password --placeholder "Confirm root password" --width 50) || true

        if [[ "$root_pass1" == "$root_pass2" && -n "$root_pass1" ]]; then
            CONFIG[root_password]="$root_pass1"
            show_success "Root password set"
        else
            show_warning "Passwords don't match. Using user password for root."
            CONFIG[root_password]="${CONFIG[user_password]}"
        fi
    fi

    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# 8. TIMEZONE
# ────────────────────────────────────────────────────────────────────────────────

select_timezone() {
    show_header
    show_submenu_header "🕐 Timezone"
    echo ""

    show_info "Select your timezone"
    echo ""

    # Auto-detect first (installer is online for packages anyway); the manual
    # picker below is the fallback and stays fully usable on its own.
    local mode=""
    mode=$(printf '%s\n' \
        "Auto-detect from internet (recommended)" \
        "Choose manually" \
        | gum choose --height 3 --header "Timezone:") || true

    if [[ "$mode" == "Auto-detect"* ]]; then
        local detected=""
        detected=$(curl -sfL --max-time 5 "https://ipinfo.io/timezone") \
            || detected=$(curl -sfL --max-time 5 "https://ipapi.co/timezone") \
            || true
        if [[ "$detected" == */* ]] && [[ -e "/usr/share/zoneinfo/$detected" ]]; then
            CONFIG[timezone]="$detected"
            show_success "Timezone: ${CONFIG[timezone]}"
            sleep 0.5
            return
        fi
        show_warning "Auto-detect failed — choose manually"
    fi

    local regions=""
    regions=$(find /usr/share/zoneinfo -maxdepth 1 -type d -printf '%f\n' 2>/dev/null | \
              grep -vE '^(\+|posix|right|zoneinfo)$' | sort) || true

    local region=""
    region=$(echo "$regions" | gum filter --placeholder "Search region..." --height 12 --header "Select region:") || true

    if [[ -n "$region" ]]; then
        local cities=""
        cities=$(find "/usr/share/zoneinfo/$region" -type f -printf '%f\n' 2>/dev/null | sort) || true

        if [[ -n "$cities" ]]; then
            echo ""
            local city=""
            city=$(echo "$cities" | gum filter --placeholder "Search city..." --height 12 --header "Select city:") || true

            # Note: tzdata lists state aliases alongside cities (e.g. Australia
            # shows Victoria -> Melbourne, which observes DST; Queensland ->
            # Brisbane does not). Validate before storing so nothing invalid
            # reaches /etc/localtime via the chroot below.
            if [[ -n "$city" ]] && [[ -e "/usr/share/zoneinfo/$region/$city" ]]; then
                CONFIG[timezone]="$region/$city"
                show_success "Timezone: ${CONFIG[timezone]}"
            else
                show_warning "No valid zone picked — keeping ${CONFIG[timezone]}"
            fi
        else
            show_warning "No zones under $region — keeping ${CONFIG[timezone]}"
        fi
    fi

    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# 9. PARALLEL DOWNLOADS
# ────────────────────────────────────────────────────────────────────────────────

configure_parallel_downloads() {
    show_header
    show_submenu_header "⚡ Parallel Downloads"
    echo ""

    show_info "Set number of parallel package downloads (speeds up installation)"
    echo ""

    local options=(
        "3      │ Conservative (slow connections)"
        "5      │ Default (recommended)"
        "10     │ Fast (good connections)"
        "15     │ Maximum (excellent connections)"
    )

    local selection=""
    selection=$(printf '%s\n' "${options[@]}" | gum choose --height 6 --header "Parallel downloads:") || true

    if [[ -n "$selection" ]]; then
        CONFIG[parallel_downloads]=$(echo "$selection" | awk '{print $1}')
        show_success "Parallel downloads: ${CONFIG[parallel_downloads]}"
    fi

    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# 10. AUR HELPER
# ────────────────────────────────────────────────────────────────────────────────

select_aur_helper() {
    show_header
    show_submenu_header "📦 AUR Helper"
    echo ""
    show_info "Select the AUR helper to install with the base system"
    echo ""

    local helpers=(
        "paru   │ Rust-based, feature-rich (Recommended)"
        "yay    │ Go-based, popular choice"
    )

    local selection=""
    selection=$(printf '%s\n' "${helpers[@]}" | gum choose --height 4 --header "AUR Helper:") || true

    if [[ -n "$selection" ]]; then
        CONFIG[aur_helper]=$(echo "$selection" | awk '{print $1}')
        show_success "AUR helper: ${CONFIG[aur_helper]}"
    fi

    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# 11. ADDITIONAL KERNEL
# ────────────────────────────────────────────────────────────────────────────────

select_extra_kernel() {
    show_header
    show_submenu_header "🐧 Additional Kernel"
    echo ""

    gum style --foreground 220 --bold --border normal --border-foreground 220 \
        --align left --margin "0 2" --padding "0 1" \
        "These kernels install ALONGSIDE the default linux kernel." \
        "The first extra kernel selected becomes the Limine default boot entry." \
        "Do NOT select too many — each takes ~100 MB on the boot partition."
    echo ""

    local options=(
        "None"
        "linux-cachyos      │ CachyOS optimized kernel  (Chaotic-AUR)"
        "linux-cachyos-rc   │ CachyOS RC kernel — testing, may break GPU/boot (Chaotic-AUR)"
        "linux-cachyos-bore │ CachyOS BORE kernel — gaming/desktop responsiveness (Chaotic-AUR)"
        "linux-cachyos-lts  │ CachyOS LTS kernel — optimized long-term stability (Chaotic-AUR)"
        "linux-lts          │ Long Term Support kernel   (official repos)"
        "linux-zen          │ Linux Zen — desktop/gaming responsiveness (official repos)"
        "linux-hardened     │ Linux Hardened — security-focused (official repos)"
    )

    local selections=""
    selections=$(printf '%s\n' "${options[@]}" | gum choose --no-limit \
        --header "Additional kernels (Space to toggle, Enter to confirm):") || true

    CONFIG[extra_kernel]=""
    if [[ -z "$selections" ]] || echo "$selections" | grep -q "^None$"; then
        show_success "No additional kernel selected"
        sleep 0.5
        return
    fi

    while IFS= read -r line; do
        case "$line" in
            # Most-specific CachyOS variants first: the plain
            # linux-cachyos* pattern would also match rc/bore/lts.
            "linux-cachyos-rc"*)   CONFIG[extra_kernel]+="linux-cachyos-rc linux-cachyos-rc-headers " ;;
            "linux-cachyos-bore"*) CONFIG[extra_kernel]+="linux-cachyos-bore linux-cachyos-bore-headers " ;;
            "linux-cachyos-lts"*)  CONFIG[extra_kernel]+="linux-cachyos-lts linux-cachyos-lts-headers " ;;
            "linux-cachyos"*)      CONFIG[extra_kernel]+="linux-cachyos linux-cachyos-headers " ;;
            "linux-lts"*)          CONFIG[extra_kernel]+="linux-lts linux-lts-headers " ;;
            "linux-zen"*)          CONFIG[extra_kernel]+="linux-zen linux-zen-headers " ;;
            "linux-hardened"*)     CONFIG[extra_kernel]+="linux-hardened linux-hardened-headers " ;;
        esac
    done <<< "$selections"

    CONFIG[extra_kernel]="${CONFIG[extra_kernel]% }"
    show_success "Extra kernels queued: ${CONFIG[extra_kernel]}"
    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# 15. BOTTOM-STRIP ARCADE (opt-in, experimental)
# ────────────────────────────────────────────────────────────────────────────────

select_arcade() {
    show_header
    show_submenu_header "🎮 Bottom-strip Arcade"
    echo ""

    show_info "A little Space Invaders renders in the bottom rows while each install step runs"
    echo ""

    local options=(
        "off │ Recommended (keep the console clean)"
        "on  │ Experimental and still glitchy — expect visual oddities"
    )

    local selection=""
    selection=$(printf '%s\n' "${options[@]}" | gum choose --height 4 --header "Play the arcade during the install?") || true

    case "$selection" in
        "on "*)
            CONFIG[play_invaders]="on"
            show_success "Arcade: on (experimental — press q during play to turn it off for the rest of the install)"
            ;;
        "off "*)
            CONFIG[play_invaders]="off"
            show_success "Arcade: off"
            ;;
    esac

    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# DESKTOP ENVIRONMENTS (GNOME/KDE/COSMIC/XFCE/Budgie/Cinnamon + login manager)
# ────────────────────────────────────────────────────────────────────────────────
# A full DE is mutually exclusive with the first-boot WM path below: DEs
# install gdm/plasmalogin/cosmic-greeter/lightdm, while the WM path uses ly + install.sh.

select_desktop_environment() {
    show_header
    show_submenu_header "🖥️ Desktop Environment"
    echo ""

    gum style --foreground 245 --margin "0 2" \
        "Choose a full desktop environment."
    echo ""

    local options=(
        "none     │ No desktop environment (use a window manager)"
        "gnome    │ GNOME + GDM"
        "kde      │ KDE Plasma + plasmalogin"
        "cosmic   │ COSMIC + cosmic-greeter"
        "xfce     │ XFCE + LightDM"
        "budgie   │ Budgie + GDM"
        "cinnamon │ Cinnamon + LightDM"
    )

    local selection="" status=0
    selection=$(printf '%s\n' "${options[@]}" | gum choose --height 9 \
        --header "Desktop environment:") || status=$?
    if [[ $status -ne 0 ]]; then
        show_info "Desktop environment unchanged"
        sleep 0.5
        return 0
    fi

    case "$selection" in
        "gnome"*)
            CONFIG[desktop_env]="gnome"
            CONFIG[display_manager]="gdm"
            CONFIG[firstboot_wm]="none"
            show_success "Desktop: GNOME"
            ;;
        "kde"*)
            CONFIG[desktop_env]="kde"
            CONFIG[display_manager]="plasmalogin"
            CONFIG[firstboot_wm]="none"
            show_success "Desktop: KDE Plasma"
            ;;
        "cosmic"*)
            CONFIG[desktop_env]="cosmic"
            CONFIG[display_manager]="cosmic-greeter"
            CONFIG[firstboot_wm]="none"
            show_success "Desktop: COSMIC"
            ;;
        "xfce"*)
            CONFIG[desktop_env]="xfce"
            CONFIG[display_manager]="lightdm"
            CONFIG[firstboot_wm]="none"
            show_success "Desktop: XFCE"
            ;;
        "budgie"*)
            CONFIG[desktop_env]="budgie"
            CONFIG[display_manager]="gdm"
            CONFIG[firstboot_wm]="none"
            show_success "Desktop: Budgie"
            ;;
        "cinnamon"*)
            CONFIG[desktop_env]="cinnamon"
            CONFIG[display_manager]="lightdm"
            CONFIG[firstboot_wm]="none"
            show_success "Desktop: Cinnamon"
            ;;
        *)
            CONFIG[desktop_env]="none"
            CONFIG[display_manager]="ly"
            show_success "Desktop: none"
            ;;
    esac
    sleep 0.5
}

# ────────────────────────────────────────────────────────────────────────────────
# FIRST-BOOT WINDOW MANAGER (choice staged in phase 1, desktop via install.sh)
# ────────────────────────────────────────────────────────────────────────────────
# Records which WM (and terminal) the installed system boots into the
# first time. install_firstboot_wm (run in install order, after the user
# exists) installs just the WM + portal + terminal and writes a one-shot
# trigger; on first graphical login that trigger opens the terminal with
# install.sh running inside it. The full bar/widgets/configs stay
# install.sh's job — deliberately NOT built here (see the revert note in
# git history: chroot-built desktops fail in ways a live user session
# doesn't, and two scripts each running where their assumptions hold is
# the safer design).

select_firstboot_wm() {
    show_header
    show_submenu_header "🖥️ Window Managers"
    echo ""

    gum style --foreground 245 --margin "0 2" \
        "Phase 1 installs only a window manager + a terminal." \
        "On first login the terminal opens with a chooser for" \
        "Simpbar, Event Horizon, Noctalia, or Dank Material Shell." \
        "Choosing a WM clears any selected desktop environment."
    echo ""

    local options=(
        "none      │ Base system only (no auto-launch — run install.sh yourself)"
        "hyprland  │ Hyprland (terminal opens the shell chooser on login)"
        "mango     │ MangoWM (terminal opens the shell chooser on login)"
        "niri      │ Niri (terminal opens the shell chooser on login)"
    )

    local selection="" status=0
    selection=$(printf '%s\n' "${options[@]}" | gum choose --height 6 --header "Window manager:") || status=$?
    if [[ $status -ne 0 ]]; then
        show_info "Window manager unchanged"
        sleep 0.5
        return 0
    fi

    case "$selection" in
        "hyprland"*)
            CONFIG[firstboot_wm]="hyprland"
            CONFIG[desktop_env]="none"
            CONFIG[display_manager]="ly"
            show_success "Window manager: Hyprland"
            ;;
        "mango"*)
            CONFIG[firstboot_wm]="mango"
            CONFIG[desktop_env]="none"
            CONFIG[display_manager]="ly"
            show_success "Window manager: MangoWM"
            ;;
        "niri"*)
            CONFIG[firstboot_wm]="niri"
            CONFIG[desktop_env]="none"
            CONFIG[display_manager]="ly"
            show_success "Window manager: Niri"
            ;;
        *)
            CONFIG[firstboot_wm]="none"
            show_success "Window manager: none"
            sleep 0.5
            return
            ;;
    esac
    echo ""

    # Terminal to auto-open: same 7 install.sh offers, same default
    # (Alacritty). install.sh later detects the installed one and skips
    # its own question, so the picks stay consistent automatically.
    local term_options=(
        "kitty     │ Kitty"
        "foot      │ Foot"
        "ghostty   │ Ghostty"
        "alacritty │ Alacritty"
        "wezterm   │ WezTerm"
        "konsole   │ Konsole"
        "ptyxis    │ Ptyxis"
    )
    local term_sel=""
    term_sel=$(printf '%s\n' "${term_options[@]}" | gum choose --height 9 --header "Terminal:") || true
    # -e flag: kitty runs its command bare, the rest take -e (same mapping
    # install.sh uses for its keybind viewer).
    case "$term_sel" in
        "kitty"*)   CONFIG[firstboot_term]="kitty";     CONFIG[firstboot_term_e]="" ;;
        "foot"*)    CONFIG[firstboot_term]="foot";      CONFIG[firstboot_term_e]="-e" ;;
        "ghostty"*) CONFIG[firstboot_term]="ghostty";   CONFIG[firstboot_term_e]="-e" ;;
        "wezterm"*) CONFIG[firstboot_term]="wezterm";   CONFIG[firstboot_term_e]="-e" ;;
        "konsole"*) CONFIG[firstboot_term]="konsole";   CONFIG[firstboot_term_e]="-e" ;;
        "ptyxis"*)  CONFIG[firstboot_term]="ptyxis";    CONFIG[firstboot_term_e]="-e" ;;
        *)          CONFIG[firstboot_term]="alacritty"; CONFIG[firstboot_term_e]="-e" ;;
    esac
    show_success "Terminal: ${CONFIG[firstboot_term]}"
    sleep 0.5
}

# One-line summary labels for the menu and the install summary.
desktop_env_label() {
    case "${CONFIG[desktop_env]}" in
        gnome)    echo "GNOME + GDM" ;;
        kde)      echo "KDE Plasma + plasmalogin" ;;
        cosmic)   echo "COSMIC + cosmic-greeter" ;;
        xfce)     echo "XFCE + LightDM" ;;
        budgie)   echo "Budgie + GDM" ;;
        cinnamon) echo "Cinnamon + LightDM" ;;
        *)        echo "none" ;;
    esac
}

firstboot_wm_label() {
    if [[ "${CONFIG[desktop_env]}" != "none" ]]; then
        echo "not used (desktop environment selected)"
        return
    fi
    case "${CONFIG[firstboot_wm]}" in
        hyprland) echo "Hyprland + ${CONFIG[firstboot_term]}" ;;
        mango)    echo "MangoWM + ${CONFIG[firstboot_term]}" ;;
        niri)     echo "Niri + ${CONFIG[firstboot_term]}" ;;
        *)        echo "none (base only)" ;;
    esac
}
# ────────────────────────────────────────────────────────────────────────────────
# EXTRA PACKAGES (desktop-phase optional apps, picked up front like every
# other setting instead of deferring to a desktop phase — the actual `pacman -S` calls
# for these happen later, in install_user_packages, once the desktop phase
# is running as the target user with a real chroot pacman database; nothing
# here queries package existence, it only records the choice)
# ────────────────────────────────────────────────────────────────────────────────

LO_LANG_MENU=(
    "Use system locale|SYSTEM|"
    "English (US)|en_US|hunspell-en_us"
    "English (GB)|en_GB|hunspell-en_gb"
    "English (AU)|en_AU|hunspell-en_au"
    "English (CA)|en_CA|hunspell-en_ca"
    "German|de_DE|hunspell-de"
    "Greek|el_GR|hunspell-el"
    "French|fr_FR|hunspell-fr"
    "Hebrew|he_IL|hunspell-he"
    "Hungarian|hu_HU|hunspell-hu"
    "Italian|it_IT|hunspell-it"
    "Dutch|nl_NL|hunspell-nl"
    "Polish|pl_PL|hunspell-pl"
    "Romanian|ro_RO|hunspell-ro"
    "Russian|ru_RU|hunspell-ru"
    "Spanish (generic)|es|hunspell-es_any"
    "Spanish (Argentina)|es_AR|hunspell-es_ar"
    "Spanish (Bolivia)|es_BO|hunspell-es_bo"
    "Spanish (Chile)|es_CL|hunspell-es_cl"
    "Spanish (Colombia)|es_CO|hunspell-es_co"
    "Spanish (Costa Rica)|es_CR|hunspell-es_cr"
    "Spanish (Cuba)|es_CU|hunspell-es_cu"
    "Spanish (Dominican Republic)|es_DO|hunspell-es_do"
    "Spanish (Ecuador)|es_EC|hunspell-es_ec"
    "Spanish (Spain)|es_ES|hunspell-es_es"
    "Spanish (Guatemala)|es_GT|hunspell-es_gt"
    "Spanish (Honduras)|es_HN|hunspell-es_hn"
    "Spanish (Mexico)|es_MX|hunspell-es_mx"
    "Spanish (Nicaragua)|es_NI|hunspell-es_ni"
    "Spanish (Panama)|es_PA|hunspell-es_pa"
    "Spanish (Peru)|es_PE|hunspell-es_pe"
    "Spanish (Puerto Rico)|es_PR|hunspell-es_pr"
    "Spanish (Paraguay)|es_PY|hunspell-es_py"
    "Spanish (El Salvador)|es_SV|hunspell-es_sv"
    "Spanish (Uruguay)|es_UY|hunspell-es_uy"
    "Spanish (Venezuela)|es_VE|hunspell-es_ve"
    "Custom (enter locale code)|CUSTOM|"
)

configure_extra_packages() {
    show_header
    show_submenu_header "📦 Extra Packages"
    echo ""
    show_info "To select hit x, to save hit Enter key."
    echo ""

    # Label -> package lookup, scoped per category below.
    declare -A PKG_MAP=(
        # Firefox selection also installs the official uBlock Origin add-on.
        ["Firefox"]="firefox firefox-ublock-origin"
        ["Brave"]="brave-bin"
        ["LibreWolf"]="librewolf" ["Vivaldi"]="vivaldi-meta"
        ["Helium Browser"]="helium-browser-bin" ["Zen Browser"]="zen-browser-bin"
        ["Microsoft Edge"]="microsoft-edge-stable-bin"
        ["Discord"]="discord" ["Vesktop"]="vesktop"
        ["Equibop"]="equibop" ["Fluxer"]="fluxer-bin"
        ["Hugo"]="hugo" ["Meld (diff viewer)"]="meld" ["VSCodium"]="vscodium" ["GitHub Desktop"]="github-desktop"
        ["Godot"]="godot" ["Obsidian"]="obsidian" ["GitHub CLI"]="github-cli" ["OpenCode"]="opencode"
        ["KeePassXC"]="keepassxc" ["Bitwarden"]="bitwarden" ["pass"]="pass"
        ["GIMP"]="gimp" ["Krita"]="krita" ["Inkscape"]="inkscape"
        ["MPV"]="mpv" ["Amarok"]="amarok" ["Spotify"]="spotify"
        ["JamesDSP"]="jamesdsp"
        # EasyEffects ships with its full plugin set (same set the Welcome
        # app installs): the app alone is useless without effects to load.
        # Multi-word values flow through fine — every downstream user
        # word-splits (picker echo, wc -w counts, install loop).
        ["EasyEffects"]="easyeffects calf lsp-plugins-lv2 mda.lv2 x42-plugins-lv2 zam-plugins-lv2"
        ["Kdenlive"]="kdenlive"
        ["OBS Studio"]="obs-studio" ["Audacity"]="audacity"
        # GPU Screen Recorder: include the overlay UI, notification helper and
        # Intel VA-API drivers so hardware capture works out of the box. AMD
        # (mesa/libva-mesa-driver) and NVIDIA (nvidia-utils) drivers come from
        # the Graphics Driver selection.
        ["GPU Screen Recorder"]="gpu-screen-recorder gpu-screen-recorder-ui gpu-screen-recorder-notification intel-media-driver libva-intel-driver"
        ["Steam"]="steam" ["Lutris"]="lutris" ["Heroic"]="heroic-games-launcher-bin"
        ["DOSBox-X"]="dosbox-x" ["RetroArch"]="retroarch"
    )

    # Checkbox picker for one category; echoes chosen package names. Header
    # goes through gum's own --header, not a plain echo above it — gum
    # choose repaints its draw region on start and would wipe that.
    pick_category() {
        local color="$1" label="$2"; shift 2
        local sel line out="" pick_status=0
        sel=$(printf '%s\n' "$@" | gum choose --no-limit --height 12 \
            --header="-- ${label} --" --header.foreground "$color" \
            --selected-prefix "[x] " --unselected-prefix "[ ] " \
            --selected.foreground "198") || pick_status=$?
        # A cancelled picker (Esc/Ctrl-C) returns nonzero. Signal the caller
        # so it can keep the previous selection instead of clearing it.
        if [[ $pick_status -ne 0 ]]; then
            return 1
        fi
        while IFS= read -r line; do
            [[ -n "$line" ]] && out="$out ${PKG_MAP[$line]-}"
        done <<< "$sel"
        echo ""
        echo "$out"
    }

    local browser social dev pass imaging music video gaming wants_lo=""

    if ! browser=$(pick_category 6 "WEB BROWSERS" \
        "Firefox" "Brave" "LibreWolf" "Vivaldi" "Helium Browser" "Zen Browser" \
        "Microsoft Edge"); then
        browser="${CONFIG[extra_browser]}"
    fi

    if ! social=$(pick_category 2 "SOCIAL & COMMUNICATION" \
        "Discord" "Vesktop" "Equibop" "Fluxer"); then
        social="${CONFIG[extra_social]}"
    fi

    if ! dev=$(pick_category 5 "DEVELOPMENT TOOLS" \
        "Hugo" "Meld (diff viewer)" "VSCodium" "GitHub Desktop" \
        "Godot" "Obsidian" "GitHub CLI" "OpenCode"); then
        dev="${CONFIG[extra_dev]}"
    fi

    if ! pass=$(pick_category 3 "PASSWORD MANAGERS" \
        "KeePassXC" "Bitwarden" "pass"); then
        pass="${CONFIG[extra_pass]}"
    fi

    if ! imaging=$(pick_category 4 "CREATIVE & IMAGING" \
        "GIMP" "Krita" "Inkscape"); then
        imaging="${CONFIG[extra_imaging]}"
    fi

    if ! music=$(pick_category 1 "MUSIC & AUDIO" \
        "MPV" "Amarok" "Spotify" "JamesDSP" "EasyEffects"); then
        music="${CONFIG[extra_music]}"
    fi

    if ! video=$(pick_category 2 "CONTENT CREATION" \
        "OBS Studio" "Audacity" "Kdenlive" "GPU Screen Recorder"); then
        video="${CONFIG[extra_video]}"
    fi

    if ! gaming=$(pick_category 2 "GAMING" \
        "Steam" "Lutris" "Heroic" \
        "DOSBox-X" "RetroArch"); then
        gaming="${CONFIG[extra_gaming]}"
    fi

    local gaming_extras="" gaming_status=0
    gaming_extras=$(printf '%s\n' "Proton runtime + overlays" "scx_lavd scheduler" \
        | gum choose --no-limit --height 2 \
            --header="-- GAMING EXTRAS (Featherlite) --" --header.foreground 6 \
            --selected-prefix "[x] " --unselected-prefix "[ ] " \
            --selected.foreground "198") || gaming_status=$?
    echo ""
    # Only rewrite the flags on a completed picker pass. This both clears a
    # deselected option on a later pass and preserves the old choice when the
    # picker is cancelled.
    if [[ $gaming_status -eq 0 ]]; then
        CONFIG[wants_gaming_stack]="no"
        CONFIG[wants_scx]="no"
        [[ "$gaming_extras" == *"Proton runtime"* ]] && CONFIG[wants_gaming_stack]="yes"
        [[ "$gaming_extras" == *"scx_lavd"* ]]       && CONFIG[wants_scx]="yes"
    fi

    local office_sel="" office_status=0
    office_sel=$(printf '%s\n' "LibreOffice" | gum choose --no-limit --height 3 \
        --header="-- OFFICE --" --header.foreground 6 \
        --selected-prefix "[x] " --unselected-prefix "[ ] " \
        --selected.foreground "198") || office_status=$?
    echo ""
    if [[ $office_status -ne 0 ]]; then
        wants_lo="${CONFIG[wants_libreoffice]}"
    elif [[ "$office_sel" == "LibreOffice" ]]; then
        wants_lo="yes"
    else
        wants_lo="no"
    fi

    CONFIG[extra_browser]="$(echo $browser)"
    CONFIG[extra_social]="$(echo $social)"
    CONFIG[extra_dev]="$(echo $dev)"
    CONFIG[extra_pass]="$(echo $pass)"
    CONFIG[extra_imaging]="$(echo $imaging)"
    CONFIG[extra_music]="$(echo $music)"
    CONFIG[extra_video]="$(echo $video)"
    CONFIG[extra_gaming]="$(echo $gaming)"
    CONFIG[wants_libreoffice]="${wants_lo:-no}"
    CONFIG[lo_locale]=""
    CONFIG[lo_hunspell]=""

    if [[ "${CONFIG[wants_libreoffice]}" == "yes" ]]; then
        echo ""
        show_info "LibreOffice selected — choose your language (UI + spellcheck):"
        echo ""

        local i idx label loc sys_loc
        for i in "${!LO_LANG_MENU[@]}"; do
            idx=$((i + 1))
            IFS='|' read -r label loc _ <<< "${LO_LANG_MENU[$i]}"
            if [[ "$loc" == "SYSTEM" ]]; then
                sys_loc="$(locale 2>/dev/null | awk -F= '/^LANG=/{print $2}' | tr -d '"')"
                sys_loc="${sys_loc:-en_US}"
                echo -e "  ${BLUE}${idx})${NC} ${label} (${sys_loc})"
            elif [[ "$loc" == "CUSTOM" ]]; then
                echo -e "  ${BLUE}${idx})${NC} ${label}"
            else
                echo -e "  ${BLUE}${idx})${NC} ${label} (${loc})"
            fi
        done
        echo ""

        local lang_choice=""
        read -r -p "Enter choice (default: English US): " lang_choice < /dev/tty || true
        [[ -z "$lang_choice" ]] && lang_choice=2
        if ! [[ "$lang_choice" =~ ^[0-9]+$ ]] || (( lang_choice < 1 || lang_choice > ${#LO_LANG_MENU[@]} )); then
            lang_choice=2
        fi

        local hunspell_selected=""
        IFS='|' read -r _ loc hunspell_selected <<< "${LO_LANG_MENU[$((lang_choice - 1))]}"

        if [[ "$loc" == "SYSTEM" ]]; then
            loc="$(locale 2>/dev/null | awk -F= '/^LANG=/{print $2}' | tr -d '"')"
            loc="${loc:-en_US}"
        elif [[ "$loc" == "CUSTOM" ]]; then
            read -r -p "Enter locale code (examples: en_US, en_GB, fr_FR, es_MX, ru_RU, zh_CN): " loc < /dev/tty || true
            loc="${loc:-en_US}"
            hunspell_selected=""
        fi

        CONFIG[lo_locale]="$loc"
        CONFIG[lo_hunspell]="$hunspell_selected"
    fi

    echo ""
    echo -e "${PURPLE}═══════════════════════════════════════════════════════════════════════${NC}"
    echo -e "${GREEN}Selection Summary:${NC}"
    [[ -n "${CONFIG[extra_browser]}" ]]  && echo -e "  Browsers:    ${CYAN}${CONFIG[extra_browser]}${NC}"
    [[ -n "${CONFIG[extra_social]}" ]]   && echo -e "  Social:      ${CYAN}${CONFIG[extra_social]}${NC}"
    [[ -n "${CONFIG[extra_dev]}" ]]      && echo -e "  Dev Tools:   ${CYAN}${CONFIG[extra_dev]}${NC}"
    [[ -n "${CONFIG[extra_pass]}" ]]     && echo -e "  Passwords:   ${CYAN}${CONFIG[extra_pass]}${NC}"
    [[ -n "${CONFIG[extra_imaging]}" ]]  && echo -e "  Creative:    ${CYAN}${CONFIG[extra_imaging]}${NC}"
    [[ -n "${CONFIG[extra_music]}" ]]    && echo -e "  Music/Audio: ${CYAN}${CONFIG[extra_music]}${NC}"
    [[ -n "${CONFIG[extra_video]}" ]]    && echo -e "  Video:       ${CYAN}${CONFIG[extra_video]}${NC}"
    [[ -n "${CONFIG[extra_gaming]}" ]]   && echo -e "  Gaming:      ${CYAN}${CONFIG[extra_gaming]}${NC}"
    [[ "${CONFIG[wants_gaming_stack]}" == "yes" ]] && echo -e "  Gaming:      ${CYAN}+ Proton runtime & overlays${NC}"
    [[ "${CONFIG[wants_scx]}" == "yes" ]]           && echo -e "  Gaming:      ${CYAN}+ scx_lavd scheduler${NC}"
    [[ "${CONFIG[wants_libreoffice]}" == "yes" ]] && echo -e "  LibreOffice: ${CYAN}yes (${CONFIG[lo_locale]})${NC}"
    if [[ -z "${CONFIG[extra_browser]}${CONFIG[extra_social]}${CONFIG[extra_dev]}${CONFIG[extra_pass]}${CONFIG[extra_imaging]}${CONFIG[extra_music]}${CONFIG[extra_video]}${CONFIG[extra_gaming]}" && "${CONFIG[wants_libreoffice]}" != "yes" && "${CONFIG[wants_gaming_stack]}" != "yes" && "${CONFIG[wants_scx]}" != "yes" ]]; then
        echo -e "  ${YELLOW}(no extra packages selected)${NC}"
    fi
    echo -e "${PURPLE}═══════════════════════════════════════════════════════════════════════${NC}"
    echo ""
    gum input --placeholder "Press Enter to continue..." --width 50 || true
}

# ────────────────────────────────────────────────────────────────────────────────
# PACMAN HELPERS
# ────────────────────────────────────────────────────────────────────────────────

apply_parallel_downloads() {
    local conf="$1"
    local count="${CONFIG[parallel_downloads]}"
    if grep -q '^#*ParallelDownloads' "$conf"; then
        sed -i "s/^#*ParallelDownloads.*/ParallelDownloads = $count/" "$conf"
    else
        sed -i '/^\[options\]/a ParallelDownloads = '"$count" "$conf"
    fi
}

configure_pacman_options() {
    local conf="$1"
    local simple_opts=(Color ILoveCandy VerbosePkgLists DisableDownloadTimeout)

    for opt in "${simple_opts[@]}"; do
        if grep -q "^#\s*${opt}" "$conf"; then
            sed -i "s/^#\s*${opt}.*/${opt}/" "$conf"
        elif ! grep -q "^${opt}" "$conf"; then
            sed -i '/^\[options\]/a '"${opt}" "$conf"
        fi
    done

    if grep -q '^#*DownloadUser' "$conf"; then
        sed -i 's/^#*DownloadUser.*/DownloadUser = alpm/' "$conf"
    elif ! grep -q '^DownloadUser' "$conf"; then
        sed -i '/^\[options\]/a DownloadUser = alpm' "$conf"
    fi
}

# ────────────────────────────────────────────────────────────────────────────────
# MAIN MENU
# ────────────────────────────────────────────────────────────────────────────────

show_main_menu() {
    while true; do
        clear
        local cols; cols=$(term_cols)
        local box_width=$(( cols - 4 ))
        [[ $box_width -lt 40 ]] && box_width=40

        # Vertically center the WHOLE screen (header + boot mode line +
        # the choose list) as one block, instead of centering the header
        # alone and leaving everything below it pinned under it — header
        # (border 2 + padding 2 + 5 text lines = 9) + boot-mode line (1)
        # + blank (1) + the choose widget's fixed --height 20 = 31.
        print_vpad "$(vpad_for 31)"

        gum style \
            --foreground 212 --border-foreground 212 --border double \
            --align center --width "$box_width" --margin "0 2" --padding "1 2" \
            "✨ $SCRIPT_NAME v$VERSION ✨" \
            "" \
            "Installs a base Featherlite system (first-boot WM + shell chooser auto-launch)," \
            "with more configuration options than the ISO installer." \
            "For experienced Arch/Linux users. NOT beginner-friendly."

        local boot_mode="BIOS"
        [[ "${CONFIG[uefi]}" == "yes" ]] && boot_mode="UEFI"

        gum style --foreground 245 --align center --width "$cols" \
            "Boot Mode: $boot_mode"
        echo ""

        # Build disk info line for menu display
        local disk_info=""
        if [[ "${CONFIG[partition_mode]}" == "manual" ]]; then
            if [[ -n "${CONFIG[root_part]}" ]]; then
                disk_info="Manual: root=${CONFIG[root_part]}"
                [[ -n "${CONFIG[boot_part]}" ]] && disk_info+=" boot=${CONFIG[boot_part]}"
                disk_info+=" (${CONFIG[filesystem]}"
                [[ "${CONFIG[encrypt]}" == "yes" ]] && disk_info+=", encrypted"
                disk_info+=")"
            else
                disk_info="Manual: Not configured"
            fi
        else
            disk_info="${CONFIG[disk]:-Not configured}"
            if [[ -n "${CONFIG[disk]}" ]]; then
                disk_info+=" (${CONFIG[filesystem]}"
                if [[ "${CONFIG[encrypt]}" == "yes" ]]; then
                    disk_info+=", encrypted root"
                fi
                disk_info+=")"
            fi
        fi

        local kernel_label="None"
        # Build from exact package tokens: substring checks would confuse
        # linux-cachyos with its rc/bore/lts variants.
        local _kl_parts=()
        local _kl_pkg
        # shellcheck disable=SC2086
        for _kl_pkg in ${CONFIG[extra_kernel]}; do
            case "$_kl_pkg" in
                linux-cachyos)      _kl_parts+=("CachyOS") ;;
                linux-cachyos-rc)   _kl_parts+=("CachyOS-RC") ;;
                linux-cachyos-bore) _kl_parts+=("CachyOS-BORE") ;;
                linux-cachyos-lts)  _kl_parts+=("CachyOS-LTS") ;;
                linux-lts)          _kl_parts+=("LTS") ;;
                linux-zen)          _kl_parts+=("Zen") ;;
                linux-hardened)     _kl_parts+=("Hardened") ;;
            esac
        done
        if [[ ${#_kl_parts[@]} -gt 0 ]]; then
            kernel_label="${_kl_parts[*]}"
            kernel_label="${kernel_label// / + }"
        fi

        local extra_pkg_count=0
        for _grp in extra_browser extra_social extra_dev extra_pass extra_imaging extra_music extra_video extra_gaming; do
            [[ -n "${CONFIG[$_grp]}" ]] && (( extra_pkg_count += $(wc -w <<< "${CONFIG[$_grp]}") ))
        done
        [[ "${CONFIG[wants_libreoffice]}" == "yes" ]] && (( ++extra_pkg_count ))
        local extra_pkg_label="None"
        [[ $extra_pkg_count -gt 0 ]] && extra_pkg_label="$extra_pkg_count selected"

        local firstboot_item_label
        firstboot_item_label=$(firstboot_wm_label)
        local desktop_env_item_label
        desktop_env_item_label=$(desktop_env_label)

        local menu_items=(
            ""
            "1.  Installer Language    │ ${CONFIG[installer_lang]}"
            "2.  Locales               │ ${CONFIG[locale]} / ${CONFIG[keyboard]}"
            "3.  Disk Configuration    │ $disk_info"
            "4.  Swap                  │ ${CONFIG[swap]}"
            "5.  Hostname              │ ${CONFIG[hostname]}"
            "6.  Graphics Driver       │ ${CONFIG[gfx_driver]}"
            "7.  Authentication        │ ${CONFIG[username]:-Not configured}"
            "8.  Timezone              │ ${CONFIG[timezone]}"
            "9.  Parallel Downloads    │ ${CONFIG[parallel_downloads]}"
            "10. AUR Helper            │ ${CONFIG[aur_helper]}"
            "11. Additional Kernel     │ $kernel_label"
            "12. Extra Packages        │ $extra_pkg_label"
            "13. Desktop Environment   │ $desktop_env_item_label"
            "14. Window Managers       │ $firstboot_item_label"
            "15. Bottom-strip Arcade   │ ${CONFIG[play_invaders]}"
            "──────────────────────────────────────────────"
            "16. Start Installation"
            "0.  Exit"
        )

        # gum choose has no alignment/centering flag, but --padding wraps
        # the WHOLE widget (header, every item, footer help text) in a
        # uniform box — unlike padding each item's own text, this also
        # doesn't get stripped off the highlighted cursor line the way
        # manual leading-space padding does (a genuine gum quirk: the
        # cursor line's own leading whitespace gets trimmed, so a manually
        # left-padded item snaps back to column 0 the moment it's
        # selected; verified empirically).
        local max_len=0 item
        for item in "${menu_items[@]}"; do
            [[ ${#item} -gt $max_len ]] && max_len=${#item}
        done
        local block_pad=$(( ($(term_cols) - max_len) / 2 ))
        [[ $block_pad -lt 0 ]] && block_pad=0

        local selection=""
        selection=$(printf '%s\n' "${menu_items[@]}" | gum choose --height 20 \
            --padding "0 $block_pad" --header "Configure your installation:"$'\n') || true

        case "$selection" in
            "1."*)  select_installer_language ;;
            "2."*)  select_locales ;;
            "3."*)  select_partitioning_mode ;;
            "4."*)  configure_swap ;;
            "5."*)  configure_hostname ;;
            "6."*)  select_graphics_driver ;;
            "7."*)  configure_authentication ;;
            "8."*)  select_timezone ;;
            "9."*)  configure_parallel_downloads ;;
            "10."*) select_aur_helper ;;
            "11."*) select_extra_kernel ;;
            "12."*) configure_extra_packages ;;
            "13."*) select_desktop_environment ;;
            "14."*) select_firstboot_wm ;;
            "15."*) select_arcade ;;
            "16."*)
                if validate_config; then
                    show_summary
                    local confirm_msg=""
                    if [[ "${CONFIG[partition_mode]}" == "manual" ]]; then
                        confirm_msg="Start installation? ${CONFIG[root_part]} will be formatted as root"
                    else
                        confirm_msg="Start installation? THIS WILL ERASE ${CONFIG[disk]}"
                    fi
                    if confirm_action "$confirm_msg"; then
                        perform_installation
                        break
                    fi
                fi
                ;;
            "0."*)
                if confirm_action "Exit installer?"; then
                    echo "Installation cancelled."
                    exit 0
                fi
                ;;
        esac
    done
}

# ────────────────────────────────────────────────────────────────────────────────
# VALIDATION
# ────────────────────────────────────────────────────────────────────────────────

validate_config() {
    local errors=()

    if [[ "${CONFIG[partition_mode]}" == "manual" ]]; then
        [[ -z "${CONFIG[root_part]}" ]] && errors+=("Root partition not configured (Manual mode)")
        [[ -n "${CONFIG[root_part]}" && ! -b "${CONFIG[root_part]}" ]] && \
            errors+=("Root partition '${CONFIG[root_part]}' is not a valid block device")
        [[ -n "${CONFIG[boot_part]}" && ! -b "${CONFIG[boot_part]}" ]] && \
            errors+=("Boot partition '${CONFIG[boot_part]}' is not a valid block device")
        [[ -n "${CONFIG[root_part]}" && "${CONFIG[root_part]}" == "${CONFIG[boot_part]}" ]] && \
            errors+=("Root and boot/EFI partition must be different")
        [[ "${CONFIG[uefi]}" == "yes" && -z "${CONFIG[boot_part]}" ]] && \
            errors+=("UEFI requires an EFI System Partition (boot partition)")
    else
        [[ -z "${CONFIG[disk]}" ]] && errors+=("Disk not configured")
    fi

    [[ -z "${CONFIG[username]}" ]] && errors+=("User account not configured")
    [[ -z "${CONFIG[user_password]}" ]] && errors+=("User password not set")
    [[ -z "${CONFIG[root_password]}" ]] && errors+=("Root password not set")

    if [[ "${CONFIG[desktop_env]}" != "none" && "${CONFIG[firstboot_wm]}" != "none" ]]; then
        errors+=("Choose either a desktop environment or a first-boot window manager, not both")
    fi

    if [[ ${#errors[@]} -gt 0 ]]; then
        show_header
        gum style --foreground 196 --bold --margin "1 2" \
            "❌ Configuration Incomplete"
        echo ""
        for error in "${errors[@]}"; do
            show_error "$error"
        done
        echo ""
        gum input --placeholder "Press Enter to continue..." --width 50 || true
        return 1
    fi

    return 0
}

# ────────────────────────────────────────────────────────────────────────────────
# SUMMARY
# ────────────────────────────────────────────────────────────────────────────────

show_summary() {
    show_header
    show_submenu_header "📋 Installation Summary"
    echo ""

    local encrypt_status="No"
    if [[ "${CONFIG[encrypt]}" == "yes" ]]; then
        encrypt_status="Yes (LUKS2, root only)"
    fi

    local boot_mode="BIOS/Legacy"
    [[ "${CONFIG[uefi]}" == "yes" ]] && boot_mode="UEFI"

    local extra_pkg_summary="None"
    local _epc=0 _grp
    for _grp in extra_browser extra_social extra_dev extra_pass extra_imaging extra_music extra_video extra_gaming; do
        [[ -n "${CONFIG[$_grp]}" ]] && (( _epc += $(wc -w <<< "${CONFIG[$_grp]}") ))
    done
    [[ "${CONFIG[wants_libreoffice]}" == "yes" ]] && (( ++_epc ))
    [[ $_epc -gt 0 ]] && extra_pkg_summary="$_epc selected"

    local desktop_env_summary firstboot_summary
    desktop_env_summary=$(desktop_env_label)
    firstboot_summary=$(firstboot_wm_label)
    if [[ "${CONFIG[desktop_env]}" == "none" ]]; then
        if [[ "${CONFIG[firstboot_wm]}" != "none" ]]; then
            firstboot_summary+=" (shell chooser opens on login)"
        else
            firstboot_summary+=" — run install.sh yourself post-reboot"
        fi
    fi

    local arcade_summary="off"
    if [[ "${CONFIG[play_invaders]}" == "on" ]]; then arcade_summary="on (experimental)"; fi

    if [[ "${CONFIG[partition_mode]}" == "manual" ]]; then
        local efi_note=""
        [[ "${CONFIG[reuse_efi]}" == "yes" ]] && efi_note=" (reused, not formatted)"
        local boot_line="None (boot on root)"
        [[ -n "${CONFIG[boot_part]}" ]] && boot_line="${CONFIG[boot_part]}$efi_note"

        gum style --border rounded --border-foreground 212 --padding "1 2" --margin "0 2" \
            "Locale:           ${CONFIG[locale]}" \
            "Keyboard:         ${CONFIG[keyboard]}" \
            "Timezone:         ${CONFIG[timezone]}" \
            "Hostname:         ${CONFIG[hostname]}" \
            "" \
            "Username:         ${CONFIG[username]}" \
            "" \
            "Partition mode:   Manual" \
            "Root partition:   ${CONFIG[root_part]}" \
            "Boot partition:   $boot_line" \
            "Filesystem:       ${CONFIG[filesystem]}" \
            "Encryption:       $encrypt_status" \
            "Swap:             ${CONFIG[swap]}" \
            "" \
            "Desktop Env:      $desktop_env_summary" \
            "Window Manager:   $firstboot_summary" \
            "AUR Helper:       ${CONFIG[aur_helper]}" \
            "Graphics:         ${CONFIG[gfx_driver]}" \
            "Boot Mode:        $boot_mode" \
            "Bootloader:       Limine (on ${CONFIG[disk]})" \
            "Downloads:        ${CONFIG[parallel_downloads]} parallel" \
            "Extra Packages:   $extra_pkg_summary" \
            "Arcade:           $arcade_summary"

        echo ""
        gum style --foreground 196 --bold --margin "0 2" \
            "⚠️  ${CONFIG[root_part]} will be FORMATTED as the root partition!"
        [[ "${CONFIG[reuse_efi]}" != "yes" && -n "${CONFIG[boot_part]}" ]] && \
            gum style --foreground 196 --bold --margin "0 2" \
                "⚠️  ${CONFIG[boot_part]} will be FORMATTED as the boot/EFI partition!"
    else
        gum style --border rounded --border-foreground 212 --padding "1 2" --margin "0 2" \
            "Locale:           ${CONFIG[locale]}" \
            "Keyboard:         ${CONFIG[keyboard]}" \
            "Timezone:         ${CONFIG[timezone]}" \
            "Hostname:         ${CONFIG[hostname]}" \
            "" \
            "Username:         ${CONFIG[username]}" \
            "" \
            "Partition mode:   Auto (whole disk)" \
            "Target Disk:      ${CONFIG[disk]}" \
            "Filesystem:       ${CONFIG[filesystem]}" \
            "Encryption:       $encrypt_status" \
            "Swap:             ${CONFIG[swap]}" \
            "" \
            "Desktop Env:      $desktop_env_summary" \
            "Window Manager:   $firstboot_summary" \
            "AUR Helper:       ${CONFIG[aur_helper]}" \
            "Graphics:         ${CONFIG[gfx_driver]}" \
            "Boot Mode:        $boot_mode" \
            "Bootloader:       Limine" \
            "Downloads:        ${CONFIG[parallel_downloads]} parallel" \
            "Extra Packages:   $extra_pkg_summary" \
            "Arcade:           $arcade_summary"

        echo ""
        gum style --foreground 196 --bold --margin "0 2" \
            "⚠️  ALL DATA ON ${CONFIG[disk]} WILL BE PERMANENTLY ERASED!"
    fi
    echo ""
}

# ────────────────────────────────────────────────────────────────────────────────
# INSTALLATION
# ────────────────────────────────────────────────────────────────────────────────

install_extra_kernels() {
    # A failed extra-kernel transaction used to be swallowed ("...continuing")
    # and only surfaced later as a bogus Limine/initramfs failure. The user
    # picked this kernel on purpose, so fail HERE with pacman's own output.
    # One retry absorbs the usual transient CDN/mirror hiccup without hiding
    # a real failure.
    local _ok=0 _attempt
    # shellcheck disable=SC2086
    for _attempt in 1 2; do
        if arch-chroot "$MOUNTPOINT" pacman -S --needed --noconfirm ${CONFIG[extra_kernel]}; then
            _ok=1
            break
        fi
        if (( _attempt < 2 )); then
            show_warning "Extra kernel install attempt $_attempt failed — retrying in 5s..."
            sleep 5
        fi
    done
    if (( _ok == 0 )); then
        echo "ERROR: extra kernel installation failed — see the pacman output above."
        echo "The target is incomplete; re-run the installer after fixing the cause."
        return 1
    fi
    # No grub-mkconfig: limine.conf entries are static paths (written by
    # install_bootloader below) that stay valid across kernel upgrades,
    # and limine-snapper-sync keeps snapshot entries current.
}

# Extra software picked in the main menu (browsers, social, dev, office,
# ...). Upstream installed these in the post-reboot Part 2; with no Part 2
# they go in here via the target's own pacman. Repo packages install
# directly; AUR-only names are collected into ~/AUR-EXTRAS.txt with the
# exact install command (AUR helpers refuse to run as root, so building
# them inside the install chroot is not an option). OpenCode is the one
# exception: it uses its upstream curl installer, run as the new user so
# the binary lands in that user's home. Nothing here aborts the install —
# every package is best-effort with a warning.
install_extra_software() {
    local pkgs="${CONFIG[extra_browser]} ${CONFIG[extra_social]} ${CONFIG[extra_dev]}"
    pkgs+=" ${CONFIG[extra_pass]} ${CONFIG[extra_imaging]} ${CONFIG[extra_music]} ${CONFIG[extra_video]} ${CONFIG[extra_gaming]}"
    # Featherlite gaming extras (CachyOS-inspired). The lib32 half is what
    # actually makes Windows/Proton titles launch — the 64-bit soup alone
    # is not enough. Repo names install directly; anything missing falls
    # through to ~/AUR-EXTRAS.txt via the loop below (protontricks usually).
    [[ "${CONFIG[wants_gaming_stack]}" == "yes" ]] && pkgs+=" gamemode lib32-gamemode mangohud lib32-mangohud goverlay gamescope power-profiles-daemon alsa-plugins lib32-alsa-plugins giflib lib32-giflib glfw gst-plugins-base-libs lib32-gst-plugins-base-libs lib32-gtk3 libjpeg-turbo lib32-libjpeg-turbo libva lib32-libva libxslt mpg123 lib32-mpg123 openal lib32-openal ocl-icd lib32-ocl-icd vulkan-tools ttf-liberation umu-launcher protontricks winetricks"
    # The scheduler package rides the same best-effort loop; its config and
    # service land in setup_gaming_tuning.
    [[ "${CONFIG[wants_scx]}" == "yes" ]] && pkgs+=" scx-scheds"
    local aur_left=""
    local wants_opencode="no"
    local p
    # shellcheck disable=SC2086
    for p in $pkgs; do
        [[ -z "$p" ]] && continue
        # OpenCode is installed by its upstream curl script, not pacman, even
        # though an official repo package now exists. The picker still stores
        # the plain "opencode" token so the selection summary stays readable.
        if [[ "$p" == "opencode" ]]; then
            wants_opencode="yes"
            continue
        fi
        if arch-chroot "$MOUNTPOINT" pacman -Si "$p" >/dev/null 2>&1; then
            arch-chroot "$MOUNTPOINT" pacman -S --needed --noconfirm "$p" \
                || show_warning "Extra package $p failed — continuing"
        else
            aur_left+=" $p"
        fi
    done
    if [[ "$wants_opencode" == "yes" ]]; then
        # Run as the new user so the binary lands in ~/.opencode/bin and the
        # installer can update that user's shell rc files. pipefail keeps a
        # failed download from being masked by bash exiting 0 on empty input.
        show_info "Installing OpenCode via upstream installer as ${CONFIG[username]}"
        arch-chroot "$MOUNTPOINT" su - "${CONFIG[username]}" -c \
            'set -o pipefail; curl -fsSL https://opencode.ai/v2/install | bash' \
            || show_warning "OpenCode install failed — continuing"
    fi
    if [[ "${CONFIG[wants_libreoffice]}" == "yes" ]]; then
        arch-chroot "$MOUNTPOINT" pacman -S --needed --noconfirm libreoffice-fresh \
            || show_warning "libreoffice-fresh failed — continuing"
        # UI language pack is best-effort: derive the short code from the
        # menu's locale (de_DE -> de) and try it; spellcheck below is exact.
        local loc="${CONFIG[lo_locale]}"
        if [[ "$loc" == "SYSTEM" ]]; then
            loc="$(locale 2>/dev/null | awk -F= '/^LANG=/{print $2}' | tr -d '\"')"
            loc="${loc:-en_US}"
        fi
        local short=""
        short="$(echo "$loc" | tr '[:upper:]' '[:lower:]' | cut -d_ -f1)"
        if [[ -n "$short" && "$short" != "en" && "$short" != "c" ]]; then
            arch-chroot "$MOUNTPOINT" pacman -S --needed --noconfirm "libreoffice-fresh-$short" \
                || show_warning "libreoffice-fresh-$short not found — UI stays English"
        fi
        if [[ -n "${CONFIG[lo_hunspell]}" ]]; then
            arch-chroot "$MOUNTPOINT" pacman -S --needed --noconfirm "${CONFIG[lo_hunspell]}" \
                || show_warning "${CONFIG[lo_hunspell]} failed — spellcheck may miss that language"
        fi
    fi
    aur_left="$(echo "$aur_left")"
    if [[ -n "$aur_left" ]]; then
        local user_home="$MOUNTPOINT/home/${CONFIG[username]}"
        echo "${CONFIG[aur_helper]:-paru} -S --needed$aur_left" > "$user_home/AUR-EXTRAS.txt"
        arch-chroot "$MOUNTPOINT" chown "${CONFIG[username]}:${CONFIG[username]}" \
            "/home/${CONFIG[username]}/AUR-EXTRAS.txt" 2>/dev/null \
            || show_warning "Could not set ownership on ~/AUR-EXTRAS.txt"
        show_warning "AUR-only extras saved to ~/AUR-EXTRAS.txt — install after reboot"
    fi
}

# GNOME defaults applied system-wide: Ptyxis as the default terminal and the
# installed shell extensions enabled for new users. User dconf settings still
# override these defaults.
setup_gnome_defaults() {
    local profile="$MOUNTPOINT/etc/dconf/profile/user"
    local term_keyfile="$MOUNTPOINT/etc/dconf/db/local.d/00-gnome-default-terminal"
    local ext_keyfile="$MOUNTPOINT/etc/dconf/db/local.d/00-gnome-shell-extensions"
    local have_terminal=0 have_extensions=0

    mkdir -p "$MOUNTPOINT/etc/dconf/profile" "$MOUNTPOINT/etc/dconf/db/local.d"
    if [[ -f "$profile" ]]; then
        grep -qxF 'system-db:local' "$profile" || printf 'system-db:local\n' >> "$profile"
    else
        printf 'user-db:user\nsystem-db:local\n' > "$profile"
    fi

    if [[ -x "$MOUNTPOINT/usr/bin/ptyxis" ]]; then
        cat > "$term_keyfile" << 'EOF'
[org/gnome/desktop/default-applications/terminal]
exec='ptyxis'
exec-arg='--'
EOF
        have_terminal=1
    else
        rm -f "$term_keyfile"
        show_warning "Ptyxis is missing — default terminal unchanged"
    fi

    local -a uuids=()
    [[ -f "$MOUNTPOINT/usr/share/gnome-shell/extensions/blur-my-shell@aunetx/metadata.json" ]] \
        && uuids+=("blur-my-shell@aunetx")
    [[ -f "$MOUNTPOINT/usr/share/gnome-shell/extensions/ubuntu-dock@ubuntu.com/metadata.json" ]] \
        && uuids+=("ubuntu-dock@ubuntu.com")
    [[ -f "$MOUNTPOINT/usr/share/gnome-shell/extensions/appindicatorsupport@rgcjonas.gmail.com/metadata.json" ]] \
        && uuids+=("appindicatorsupport@rgcjonas.gmail.com")

    if [[ ${#uuids[@]} -gt 0 ]]; then
        local list="" u
        for u in "${uuids[@]}"; do
            [[ -n "$list" ]] && list+=", "
            list+="'$u'"
        done
        {
            echo '[org/gnome/shell]'
            echo "enabled-extensions=[$list]"
            echo 'disable-user-extensions=false'
        } > "$ext_keyfile"
        have_extensions=1
    else
        rm -f "$ext_keyfile"
        show_warning "GNOME shell extensions missing — extension enabling skipped"
    fi

    if [[ $have_terminal -eq 0 && $have_extensions -eq 0 ]]; then
        return 0
    fi

    if arch-chroot "$MOUNTPOINT" dconf update 2>/dev/null; then
        local msg=""
        [[ $have_terminal -eq 1 ]] && msg="Ptyxis default terminal"
        if [[ $have_extensions -eq 1 ]]; then
            [[ -n "$msg" ]] && msg+=" + "
            msg+="GNOME extensions enabled"
        fi
        show_success "$msg"
    else
        show_warning "Could not apply the GNOME default settings"
    fi
}

# Full desktop environments are the alternative to the first-boot WM path:
# GNOME and Budgie use GDM, KDE Plasma uses plasmalogin, COSMIC uses
# cosmic-greeter, XFCE/Cinnamon use LightDM, and ly stays exclusive to
# Hyprland/MangoWM/Niri. Only one display manager is
# enabled at a time; on any failure we fall back to ly so the machine still
# has a login screen.
configure_lightdm_greeter() {
    local confdir="$MOUNTPOINT/etc/lightdm/lightdm.conf.d"
    mkdir -p "$confdir" || return 1
    cat > "$confdir/50-featherlite-greeter.conf" << 'LIGHTDMGREETER'
[Seat:*]
greeter-session=lightdm-gtk-greeter
LIGHTDMGREETER
}

configure_flathub() {
    arch-chroot "$MOUNTPOINT" pacman -Q flatpak >/dev/null 2>&1 || return 0
    arch-chroot "$MOUNTPOINT" flatpak remote-add --system --if-not-exists flathub \
        https://flathub.org/repo/flathub.flatpakrepo 2>/dev/null \
        || show_warning "Could not add the Flathub remote — add it from GNOME Software or manually"
}

install_desktop_environment() {
    [[ "${CONFIG[desktop_env]}" != "none" ]] || return 0

    local de_label="GNOME"
    local dm_unit="gdm.service"
    local -a de_pkgs=(gnome gdm)
    local -a de_extras=(
        extension-manager gnome-software gnome-tweaks ptyxis
        gnome-shell-extension-blur-my-shell
        gnome-shell-extension-ubuntu-dock-git
        gnome-shell-extension-appindicator
    )
    if [[ "${CONFIG[desktop_env]}" == "kde" ]]; then
        de_label="KDE Plasma"
        dm_unit="plasmalogin.service"
        de_pkgs=(plasma-meta plasma-login-manager)
        de_extras=(konsole)
    elif [[ "${CONFIG[desktop_env]}" == "cosmic" ]]; then
        de_label="COSMIC"
        dm_unit="cosmic-greeter.service"
        # The official group pulls the full COSMIC desktop and app suite:
        # session, compositor, panel, settings, files, terminal, store,
        # text editor, media player, image viewer, screenshots, wallpapers,
        # portals and the cosmic-greeter/greetd login stack.
        de_pkgs=(cosmic)
        de_extras=()
    elif [[ "${CONFIG[desktop_env]}" == "xfce" ]]; then
        de_label="XFCE"
        dm_unit="lightdm.service"
        # xfce4 carries the session, panel, window manager, Thunar and
        # xfce4-terminal. goodies adds the archive/media plugins and the
        # usual XFCE utilities.
        de_pkgs=(xfce4 lightdm lightdm-gtk-greeter)
        de_extras=(xfce4-goodies gnome-software flatpak xdg-desktop-portal-gtk)
    elif [[ "${CONFIG[desktop_env]}" == "budgie" ]]; then
        de_label="Budgie"
        # Budgie's Arch session is Wayland-only (labwc), so use GDM rather
        # than LightDM, which cannot start that session.
        dm_unit="gdm.service"
        de_pkgs=(budgie gdm)
        de_extras=(gnome-terminal nautilus gnome-software flatpak xdg-desktop-portal-gtk)
    elif [[ "${CONFIG[desktop_env]}" == "cinnamon" ]]; then
        de_label="Cinnamon"
        dm_unit="lightdm.service"
        de_pkgs=(cinnamon lightdm lightdm-gtk-greeter)
        de_extras=(gnome-terminal nemo gnome-software flatpak xdg-desktop-portal-gtk)
    fi

    show_info "Installing $de_label..."
    if ! arch-chroot "$MOUNTPOINT" pacman -S --needed --noconfirm "${de_pkgs[@]}"; then
        show_warning "$de_label install failed — falling back to ly"
        arch-chroot "$MOUNTPOINT" pacman -S --needed --noconfirm ly 2>/dev/null \
            || show_warning "Could not install ly fallback"
        arch-chroot "$MOUNTPOINT" systemctl set-default graphical.target 2>/dev/null || true
        arch-chroot "$MOUNTPOINT" systemctl enable ly@tty1 2>/dev/null \
            || show_warning "Could not re-enable ly@tty1"
        return 0
    fi

    # Keep the optional desktop extras separate from the core DE transaction:
    # one missing extension should not take the whole desktop down with it.
    if [[ ${#de_extras[@]} -gt 0 ]]; then
        if ! arch-chroot "$MOUNTPOINT" pacman -S --needed --noconfirm "${de_extras[@]}"; then
            show_warning "$de_label extra packages failed — retrying per package"
            local p
            for p in "${de_extras[@]}"; do
                arch-chroot "$MOUNTPOINT" pacman -S --needed --noconfirm "$p" \
                    || show_warning "Could not install $p"
            done
        fi
    fi

    if [[ "${CONFIG[desktop_env]}" == "gnome" ]]; then
        setup_gnome_defaults
    fi

    configure_flathub
    if [[ "$dm_unit" == "lightdm.service" ]]; then
        configure_lightdm_greeter \
            || show_warning "Could not write the LightDM greeter config — the default greeter may still work"
    fi

    # Exactly one display manager may own tty1. ly is the WM/base path.
    if [[ -f "$MOUNTPOINT/usr/lib/systemd/system/ly@.service" ]]; then
        arch-chroot "$MOUNTPOINT" systemctl disable ly@tty1 2>/dev/null || true
    fi
    if arch-chroot "$MOUNTPOINT" systemctl enable "$dm_unit" 2>/dev/null; then
        arch-chroot "$MOUNTPOINT" systemctl set-default graphical.target 2>/dev/null || true
        show_success "$de_label installed — $dm_unit enabled"
    else
        show_warning "Could not enable $dm_unit — falling back to ly"
        arch-chroot "$MOUNTPOINT" pacman -S --needed --noconfirm ly 2>/dev/null \
            || show_warning "Could not install ly fallback"
        arch-chroot "$MOUNTPOINT" systemctl set-default graphical.target 2>/dev/null || true
        arch-chroot "$MOUNTPOINT" systemctl enable ly@tty1 2>/dev/null \
            || show_warning "Could not enable a login manager — fix it from a TTY after reboot"
    fi
}
# ────────────────────────────────────────────────────────────────────────────────
# FIRST-BOOT WM STAGING (packages + shell chooser trigger, nothing built)
# ────────────────────────────────────────────────────────────────────────────────
# Installs the chosen WM, its portal and the terminal into the target,
# then writes the trigger that opens the desktop-shell chooser on first
# graphical login: a WM autostart stub calling /usr/local/bin/simpbar-firstboot.
#
# Exactly-once mechanics (install.sh merges configs, never deletes, so the
# trigger must clean up after itself):
#   * every stub file carries a `# simpbar-firstboot stub` marker;
#   * the launcher fires the shell chooser while no done-file exists;
#   * the first run WITH the done-file present (written when the chosen shell
#     install succeeds — including a manual TTY run before any graphical
#     login) removes every marker-bearing stub and exits silently.
# A user who never wants the auto-launch just runs
# `touch ~/.config/simpbar/.firstboot-done` once.
#
# Failure policy matches the rest of phase 1: warn, never abort.
install_firstboot_wm() {
    local tu="${CONFIG[username]}"
    local th="$MOUNTPOINT/home/$tu"
    [[ -d "$th" ]] || { show_warning "Home $th missing — skipping first-boot setup"; echo "WARN: home $th missing" >> "$th/firstboot-install.log" 2>/dev/null || true; return 0; }

    # ── 1. WM + portal + terminal (repo packages only) ──────────────
    # Pacman output goes to firstboot-install.log in the new user's home
    # (appended, never truncated), NOT /dev/null: this step runs inside
    # run_step_visual, whose logfile swallows show_warning text, so a
    # silent failure here used to mean a dead blank screen post-reboot
    # with nothing to diagnose it. The final chown -R already covers it.
    local pkgs=()
    if [[ "${CONFIG[firstboot_wm]}" == "mango" ]]; then
        pkgs+=(mangowm xdg-desktop-portal-wlr xdg-desktop-portal-gtk)
    elif [[ "${CONFIG[firstboot_wm]}" == "niri" ]]; then
        pkgs+=(niri xdg-desktop-portal-gtk xwayland-satellite)
    else
        pkgs+=(hyprland xdg-desktop-portal-hyprland)
    fi
    pkgs+=("${CONFIG[firstboot_term]}")

    arch-chroot "$MOUNTPOINT" pacman -Sy >>"$th/firstboot-install.log" 2>&1 \
        || { show_warning "Database sync failed — package installs may fail below"; echo "WARN: database sync failed" >> "$th/firstboot-install.log"; }
    if ! arch-chroot "$MOUNTPOINT" pacman -S --noconfirm --needed "${pkgs[@]}" >>"$th/firstboot-install.log" 2>&1; then
        show_warning "First-boot batch install failed — retrying per package"
        echo "WARN: batch install failed, retrying per package: ${pkgs[*]}" >> "$th/firstboot-install.log"
        local p
        for p in "${pkgs[@]}"; do
            arch-chroot "$MOUNTPOINT" pacman -S --noconfirm --needed "$p" >>"$th/firstboot-install.log" 2>&1 \
                || { show_warning "Could not install $p — install post-reboot: sudo pacman -S $p"; echo "WARN: could not install $p" >> "$th/firstboot-install.log"; }
        done
    fi

    # ── 2. ly session entries ────────────────────────────────────────
    # ly offers whatever sits in wayland-sessions. Hyprland's package
    # ships its entry; Mango's might not — without one there is no Mango
    # login at all, so derive the binary and write a minimal entry.
    if [[ "${CONFIG[firstboot_wm]}" == "mango" ]]; then
        if ! ls "$MOUNTPOINT/usr/share/wayland-sessions/" 2>/dev/null | grep -qi mango; then
            local mbin=""
            mbin=$(ls "$MOUNTPOINT/usr/bin/" 2>/dev/null | grep -i "^mango" | head -n1)
            if [[ -n "$mbin" ]]; then
                mkdir -p "$MOUNTPOINT/usr/share/wayland-sessions"
                cat > "$MOUNTPOINT/usr/share/wayland-sessions/mango.desktop" << MANGOSESSIONEOF
[Desktop Entry]
Name=Mango
Comment=Mango Wayland compositor
Exec=$mbin
Type=Application
DesktopNames=mango
MANGOSESSIONEOF
                show_success "Mango ly session written (Exec=$mbin)"
            else
                show_warning "No mango binary in /usr/bin and no session file — ly cannot offer Mango; check the mangowm install post-reboot"
                echo "WARN: no mango binary and no session file" >> "$th/firstboot-install.log"
            fi
        fi
    elif [[ "${CONFIG[firstboot_wm]}" == "niri" ]]; then
        if ! ls "$MOUNTPOINT/usr/share/wayland-sessions/" 2>/dev/null | grep -qi niri; then
            show_warning "No Niri session file in wayland-sessions — ly may not offer Niri"
            echo "WARN: no Niri session file" >> "$th/firstboot-install.log"
        fi
    else
        if ! ls "$MOUNTPOINT/usr/share/wayland-sessions/" 2>/dev/null | grep -qi hyprland; then
            show_warning "No Hyprland session file in wayland-sessions — ly may not offer Hyprland"
            echo "WARN: no Hyprland session file" >> "$th/firstboot-install.log"
        fi
    fi

    # ── 3. terminal choice + launcher ───────────────────────────────
    # Choice file mirrors the browser-choice pattern (data, not code).
    mkdir -p "$th/.config/simpbar"
    printf '%s\n' "${CONFIG[firstboot_term]}" > "$th/.config/simpbar/terminal-choice" 2>/dev/null \
        || { show_warning "terminal-choice not recorded"; echo "WARN: terminal-choice not recorded" >> "$th/firstboot-install.log"; }

    cat > "$MOUNTPOINT/usr/local/bin/simpbar-firstboot" << 'FIRSTBOOTEOF'
#!/bin/sh
# Featherlite first-boot: open the desktop-shell chooser in the user's
# terminal. Fires on every graphical login until the selected shell is
# installed and records success (~/.config/simpbar/.firstboot-done); the
# first run past that point removes the stub autostart files (marker-checked
# below, so real configs are never touched) and exits silently. To opt out:
# touch ~/.config/simpbar/.firstboot-done
# Everything below logs to ~/.cache/simpbar-firstboot.log — autostart
# failures are otherwise invisible (no terminal exists yet to show them).
set -u
mkdir -p "$HOME/.cache" 2>/dev/null || true
exec >>"$HOME/.cache/simpbar-firstboot.log" 2>&1
MARKER="simpbar-firstboot stub"
DONE="$HOME/.config/simpbar/.firstboot-done"
if [ -f "$DONE" ]; then
    # Done: retract the stubs (only files still carrying our marker) and go
    # quiet. The shell chooser overwrites the stubs without the marker, so
    # those real configs are left alone.
    if [ -f "$HOME/.config/hypr/hyprland.lua" ] && grep -q "$MARKER" "$HOME/.config/hypr/hyprland.lua" 2>/dev/null; then
        rm -f "$HOME/.config/hypr/hyprland.lua"
        rmdir "$HOME/.config/hypr" 2>/dev/null || true
    fi
    if [ -f "$HOME/.config/hypr/hyprland.conf" ] && grep -q "$MARKER" "$HOME/.config/hypr/hyprland.conf" 2>/dev/null; then
        rm -f "$HOME/.config/hypr/hyprland.conf"
        rmdir "$HOME/.config/hypr" 2>/dev/null || true
    fi
    if [ -f "$HOME/.config/niri/config.kdl" ] && grep -q "$MARKER" "$HOME/.config/niri/config.kdl" 2>/dev/null; then
        rm -f "$HOME/.config/niri/config.kdl"
        rmdir "$HOME/.config/niri" 2>/dev/null || true
    fi
    if [ -f "$HOME/.config/mango/cfg/autostart.conf" ] && grep -q "$MARKER" "$HOME/.config/mango/cfg/autostart.conf" 2>/dev/null; then
        rm -f "$HOME/.config/mango/cfg/autostart.conf"
        rmdir -p "$HOME/.config/mango/cfg" 2>/dev/null || true
    fi
    if [ -f "$HOME/.config/mango/config.conf" ] && grep -q "$MARKER" "$HOME/.config/mango/config.conf" 2>/dev/null; then
        rm -f "$HOME/.config/mango/config.conf"
        rmdir -p "$HOME/.config/mango" 2>/dev/null || true
    fi
    exit 0
fi
TERM_BIN="$(cat "$HOME/.config/simpbar/terminal-choice" 2>/dev/null)"
[ -n "$TERM_BIN" ] || TERM_BIN="foot"
echo "firstboot start $(date) term=$TERM_BIN"
if ! command -v "$TERM_BIN" >/dev/null 2>&1; then
    echo "terminal $TERM_BIN not found — cannot open shell chooser"
    exit 0
fi
SHELL_CHOICE_CMD='/usr/local/bin/simpbar-shell-choice'
if [ "$TERM_BIN" = "kitty" ]; then
    exec "$TERM_BIN" bash -c "$SHELL_CHOICE_CMD; exec bash"
elif [ "$TERM_BIN" = "wezterm" ]; then
    exec wezterm start -- bash -c "$SHELL_CHOICE_CMD; exec bash"
else
    exec "$TERM_BIN" -e bash -c "$SHELL_CHOICE_CMD; exec bash"
fi
FIRSTBOOTEOF
    cat > "$MOUNTPOINT/usr/local/bin/simpbar-shell-choice" << 'SHELLCHOICE'
#!/bin/bash
# Featherlite first-boot shell chooser. Runs inside the terminal opened by
# simpbar-firstboot and installs the chosen desktop shell.
set -u

TERM_BIN="$(cat "$HOME/.config/simpbar/terminal-choice" 2>/dev/null || true)"
[ -n "$TERM_BIN" ] || TERM_BIN="foot"

mark_done() {
    mkdir -p "$HOME/.config/simpbar"
    touch "$HOME/.config/simpbar/.firstboot-done"
}

# Replace the first-boot autostart stub with a minimal real WM config that
# starts the chosen shell. The stubs carry a marker; these files do not, so
# simpbar-firstboot's later cleanup leaves them alone.
set_autostart() {
    local cmd="$1"
    if [ -f "$HOME/.config/mango/config.conf" ]; then
        mkdir -p "$HOME/.config/mango/cfg" || return 1
        cat > "$HOME/.config/mango/config.conf" << EOF
source=~/.config/mango/cfg/autostart.conf
bind=SUPER,Return,spawn,$TERM_BIN
EOF
        cat > "$HOME/.config/mango/cfg/autostart.conf" << EOF
exec_once = $cmd
EOF
    elif [ -f "$HOME/.config/niri/config.kdl" ]; then
        mkdir -p "$HOME/.config/niri" || return 1
        if grep -q "simpbar-firstboot stub" "$HOME/.config/niri/config.kdl" 2>/dev/null; then
            # Replace the marker-bearing stub so simpbar-firstboot's later
            # cleanup does not delete the chosen shell's autostart.
            cat > "$HOME/.config/niri/config.kdl" << EOF
spawn-at-startup "$cmd"
binds {
    Mod+Return { spawn "$TERM_BIN"; }
    Mod+O { toggle-overview; }
}
EOF
        elif ! grep -Fq "spawn-at-startup \"$cmd\"" "$HOME/.config/niri/config.kdl"; then
            printf '\nspawn-at-startup "%s"\n' "$cmd" >> "$HOME/.config/niri/config.kdl"
        fi
    else
        mkdir -p "$HOME/.config/hypr" || return 1
        cat > "$HOME/.config/hypr/hyprland.lua" << EOF
hl.on("hyprland.start", function()
    hl.exec_cmd("$cmd")
end)
hl.bind("SUPER + Return", hl.dsp.exec_cmd("$TERM_BIN"))
EOF
        cat > "$HOME/.config/hypr/hyprland.conf" << EOF
exec-once = $cmd
bind = SUPER, Return, exec, $TERM_BIN
EOF
    fi
}

run_installer() {
    local choice="$1"
    case "$choice" in
        simpbar)
            echo "Installing Simpbar..."
            curl -sSL https://raw.githubusercontent.com/jaytheoutpatient/simpbar/main/install.sh | bash
            ;;
        horizon)
            local src="$HOME/.local/src/Event-Horizon"
            mkdir -p "$HOME/.local/src"
            if [ -d "$src/.git" ]; then
                git -C "$src" pull --ff-only || true
            else
                git clone https://github.com/Event-Horizon-desktop-environment/Event-Horizon.git "$src" || return 1
            fi
            ( cd "$src" && ./build.sh ) || return 1
            set_autostart horizon || return 1
            mark_done
            echo "Event Horizon installed. Log out and back in to start it."
            ;;
        noctalia)
            sudo pacman -S --needed --noconfirm noctalia || return 1
            set_autostart noctalia || return 1
            mark_done
            echo "Noctalia installed. Log out and back in to start it."
            ;;
        dms)
            sudo pacman -S --needed --noconfirm dux-shell || return 1
            set_autostart "dms run" || return 1
            mark_done
            echo "Dank Material Shell (Dux) installed. Log out and back in to start it."
            ;;
        *)
            return 1
            ;;
    esac
}

while true; do
    clear 2>/dev/null || true
    echo "=============================================="
    echo "        Featherlite Desktop Shell"
    echo "=============================================="
    echo ""
    echo "  1) Simpbar"
    echo "  2) Event Horizon"
    echo "  3) Noctalia"
    echo "  4) Dank Material Shell (Dux)"
    echo ""
    read -r -p "Choose a shell [1-4]: " choice
    case "$choice" in
        1) run_installer simpbar; break ;;
        2) run_installer horizon; break ;;
        3) run_installer noctalia; break ;;
        4) run_installer dms; break ;;
        *) echo "Invalid choice."; sleep 1 ;;
    esac
done

echo ""
echo "Press Enter to close this shell."
read -r _
SHELLCHOICE
    chmod 755 "$MOUNTPOINT/usr/local/bin/simpbar-firstboot" 2>/dev/null \
        || { show_warning "/usr/local/bin/simpbar-firstboot not installed"; echo "WARN: simpbar-firstboot not installed" >> "$th/firstboot-install.log"; }
    chmod 755 "$MOUNTPOINT/usr/local/bin/simpbar-shell-choice" 2>/dev/null \
        || { show_warning "simpbar-shell-choice not installed"; echo "WARN: simpbar-shell-choice not installed" >> "$th/firstboot-install.log"; }

    # ── 4. WM autostart stubs (marker-bearing, retracted above) ─────
    if [[ "${CONFIG[firstboot_wm]}" == "mango" ]]; then
        # Mango reads ONLY ~/.config/mango/config.conf (else /etc/mango's),
        # and sub-configs load solely via `source=` lines in it — a lone
        # cfg/autostart.conf is never touched. So the stub is a minimal
        # main config sourcing a stub autostart. Both share their paths
        # with the real config, which overwrites them when install.sh runs
        # (same filename merge).
        mkdir -p "$th/.config/mango/cfg"
        cat > "$th/.config/mango/config.conf" << MANGOCONFSTUBEOF
# simpbar-firstboot stub — opens the shell chooser once, then
# retracts itself (see /usr/local/bin/simpbar-firstboot). Overwritten by
# the real config when install.sh runs.
source=~/.config/mango/cfg/autostart.conf
bind=SUPER,Return,spawn,${CONFIG[firstboot_term]}
MANGOCONFSTUBEOF
        cat > "$th/.config/mango/cfg/autostart.conf" << 'MANGOSTUBEOF'
# simpbar-firstboot stub — opens the shell chooser once, then
# retracts itself (see /usr/local/bin/simpbar-firstboot). Overwritten by
# the real config when install.sh runs.
exec_once = /usr/local/bin/simpbar-firstboot
MANGOSTUBEOF
    elif [[ "${CONFIG[firstboot_wm]}" == "niri" ]]; then
        mkdir -p "$th/.config/niri"
        cat > "$th/.config/niri/config.kdl" << NIRISTUBEOF
// simpbar-firstboot stub — opens the shell chooser once, then
// retracts itself (see /usr/local/bin/simpbar-firstboot). Overwritten by
// the real config when install.sh runs.
spawn-at-startup "/usr/local/bin/simpbar-firstboot"
binds {
    Mod+Return { spawn "${CONFIG[firstboot_term]}"; }
    Mod+O { toggle-overview; }
}
NIRISTUBEOF
    else
        # Hyprland 0.55+ loads hyprland.lua when present and otherwise falls
        # back to the legacy hyprland.conf (which upstream is dropping), so
        # the stub ships BOTH: the lua form carries the autostart + keybind,
        # the conf covers pre-0.55. The repo ships neither filename, so
        # nothing here collides — and the launcher retracts both files once
        # install.sh records success (marker-gated; the real hyprland.lua
        # that install.sh deploys has no marker and is left alone).
        mkdir -p "$th/.config/hypr"
        cat > "$th/.config/hypr/hyprland.lua" << HYPRLUASTUBEOF
-- simpbar-firstboot stub — opens the shell chooser once, then
-- retracts itself (see /usr/local/bin/simpbar-firstboot). Overwritten by
-- the real config when install.sh runs.
hl.on("hyprland.start", function()
    hl.exec_cmd("/usr/local/bin/simpbar-firstboot")
end)
hl.bind("SUPER + Return", hl.dsp.exec_cmd("${CONFIG[firstboot_term]}"))
HYPRLUASTUBEOF
        cat > "$th/.config/hypr/hyprland.conf" << HYPRCONFSTUBEOF
# simpbar-firstboot stub — opens the shell chooser once, then
# retracts itself (see /usr/local/bin/simpbar-firstboot).
exec-once = /usr/local/bin/simpbar-firstboot
bind = SUPER, Return, exec, ${CONFIG[firstboot_term]}
HYPRCONFSTUBEOF
    fi

    arch-chroot "$MOUNTPOINT" chown -R "$tu:$tu" "/home/$tu" 2>/dev/null \
        || { show_warning "Could not chown home dir — check ownership after reboot"; echo "WARN: chown home failed" >> "$th/firstboot-install.log"; }
    show_success "First-boot trigger staged — shell chooser opens on login"
    return 0
}

configure_default_wallpaper() {
    case "${CONFIG[desktop_env]}" in
        gnome|kde|budgie|cinnamon|xfce) ;;
        *) return 0 ;;
    esac

    local wall_dir="/usr/share/backgrounds/featherlite"
    local wall="$MOUNTPOINT$wall_dir/featherlite-default.jpg"
    local wallpaper_url="https://raw.githubusercontent.com/jaytheoutpatient/simpbar/main/wallpapers/featherlite-default.jpg"
    # The URI is stored inside the installed system, so it must not include
    # the live ISO's mountpoint.
    local wall_uri="file://$wall_dir/featherlite-default.jpg"
    mkdir -p "$MOUNTPOINT$wall_dir"

    show_info "Downloading the Featherlite default wallpaper..."
    if ! curl -fsSL --retry 2 --max-time 30 -o "$wall" "$wallpaper_url"; then
        show_warning "Could not download the default wallpaper — leaving the desktop's stock wallpaper"
        return 0
    fi
    chmod 644 "$wall"

    # System dconf defaults cover GNOME, Budgie and Cinnamon immediately,
    # before the first-login helper has a chance to run.
    local dconf_profile="$MOUNTPOINT/etc/dconf/profile/user"
    mkdir -p "$MOUNTPOINT/etc/dconf/profile" "$MOUNTPOINT/etc/dconf/db/local.d"
    if [[ -f "$dconf_profile" ]]; then
        grep -qxF 'system-db:local' "$dconf_profile" \
            || printf 'system-db:local\n' >> "$dconf_profile"
    else
        printf 'user-db:user\nsystem-db:local\n' > "$dconf_profile"
    fi
    cat > "$MOUNTPOINT/etc/dconf/db/local.d/00-featherlite-wallpaper" << EOF
[org/gnome/desktop/background]
picture-uri='$wall_uri'
picture-uri-dark='$wall_uri'
picture-options='zoom'
primary-color='#000000'
color-shading-type='solid'

[org/cinnamon/desktop/background]
picture-uri='$wall_uri'
picture-options='zoom'
EOF
    if [[ -x "$MOUNTPOINT/usr/bin/dconf" ]]; then
        arch-chroot "$MOUNTPOINT" dconf update 2>/dev/null \
            || show_warning "dconf update failed — wallpaper defaults may not apply until next login"
    fi

    # One-shot first-login helper. KDE and XFCE have no practical system-wide
    # wallpaper database, so this applies the image inside their session; it
    # also reinforces the dconf desktops. The marker preserves later changes.
    cat > "$MOUNTPOINT/usr/local/bin/featherlite-wallpaper" << 'WALLPAPERSCRIPT'
#!/bin/sh
set -u
WALL="/usr/share/backgrounds/featherlite/featherlite-default.jpg"
STATE="${XDG_CONFIG_HOME:-$HOME/.config}/featherlite/wallpaper-set"
[ -f "$WALL" ] || exit 0
[ -f "$STATE" ] && exit 0
handled=0
case "${XDG_CURRENT_DESKTOP:-}:${DESKTOP_SESSION:-}" in
    *Cinnamon*|*cinnamon*)
        if command -v gsettings >/dev/null 2>&1; then
            gsettings set org.cinnamon.desktop.background picture-uri "file://$WALL" >/dev/null 2>&1 && handled=1
            gsettings set org.cinnamon.desktop.background picture-options 'zoom' >/dev/null 2>&1 || true
        fi
        ;;
    *GNOME*|*Budgie*|*budgie*)
        if command -v gsettings >/dev/null 2>&1; then
            gsettings set org.gnome.desktop.background picture-uri "file://$WALL" >/dev/null 2>&1 && handled=1
            gsettings set org.gnome.desktop.background picture-uri-dark "file://$WALL" >/dev/null 2>&1 || true
            gsettings set org.gnome.desktop.background picture-options 'zoom' >/dev/null 2>&1 || true
        fi
        ;;
    *XFCE*|*xfce*)
        if command -v xfconf-query >/dev/null 2>&1; then
            props="$(xfconf-query -c xfce4-desktop -l 2>/dev/null | grep '/backdrop/.*/workspace0/last-image$' || true)"
            for prop in $props; do
                xfconf-query -c xfce4-desktop -p "$prop" -s "$WALL" >/dev/null 2>&1 && handled=1
                style="${prop%/last-image}/image-style"
                xfconf-query -c xfce4-desktop -p "$style" -s 5 >/dev/null 2>&1 || true
            done
            if [ "$handled" -eq 0 ]; then
                for out in $(xrandr --query 2>/dev/null | awk '/ connected/{print $1}'); do
                    prop="/backdrop/screen0/monitor${out}/workspace0/last-image"
                    xfconf-query -c xfce4-desktop -p "$prop" -n -t string -s "$WALL" >/dev/null 2>&1 && handled=1
                    xfconf-query -c xfce4-desktop -p "${prop%/last-image}/image-style" -n -t int -s 5 >/dev/null 2>&1 || true
                done
            fi
        fi
        ;;
    *KDE*|*Plasma*|*plasma*)
        if command -v plasma-apply-wallpaperimage >/dev/null 2>&1; then
            for _ in 1 2 3 4 5; do
                if plasma-apply-wallpaperimage "$WALL" >/dev/null 2>&1; then
                    handled=1
                    break
                fi
                sleep 2
            done
        fi
        ;;
esac
if [ "$handled" -eq 1 ]; then
    mkdir -p "$(dirname "$STATE")" 2>/dev/null || true
    : > "$STATE"
fi
WALLPAPERSCRIPT
    chmod 755 "$MOUNTPOINT/usr/local/bin/featherlite-wallpaper" \
        || show_warning "Could not make the wallpaper helper executable"

    mkdir -p "$MOUNTPOINT/etc/xdg/autostart"
    cat > "$MOUNTPOINT/etc/xdg/autostart/featherlite-wallpaper.desktop" << 'WALLPAPERDESKTOP'
[Desktop Entry]
Type=Application
Name=Featherlite Wallpaper
Comment=Apply the Featherlite default wallpaper on first login
Exec=/usr/local/bin/featherlite-wallpaper
Terminal=false
NoDisplay=true
X-GNOME-Autostart-enabled=true
OnlyShowIn=GNOME;KDE;XFCE;X-Cinnamon;Budgie;
WALLPAPERDESKTOP
    chmod 644 "$MOUNTPOINT/etc/xdg/autostart/featherlite-wallpaper.desktop" \
        || show_warning "Could not install the wallpaper autostart entry"

    show_success "Default wallpaper installed for ${CONFIG[desktop_env]}"
}

configure_login_logo() {
    case "${CONFIG[desktop_env]}" in
        gnome|budgie) ;;
        *) return 0 ;;
    esac

    local logo_dir="/usr/share/pixmaps"
    local logo="$MOUNTPOINT$logo_dir/featherlite-emblem.png"
    local logo_url="https://raw.githubusercontent.com/jaytheoutpatient/simpbar/main/assets/featherlite-emblem-128.png"
    mkdir -p "$MOUNTPOINT$logo_dir"

    show_info "Downloading the Featherlite login logo..."
    if ! curl -fsSL --retry 2 --max-time 30 -o "$logo" "$logo_url"; then
        show_warning "Could not download the login logo — leaving the stock GDM logo"
        return 0
    fi
    chmod 644 "$logo"

    # Arch ships 30_org.archlinux.gdm.gschema.override, which points GDM at
    # the Arch logo. A later-sorting override wins when schemas are compiled.
    local schema_dir="$MOUNTPOINT/usr/share/glib-2.0/schemas"
    mkdir -p "$schema_dir"
    cat > "$schema_dir/99-featherlite-gdm.gschema.override" << EOF
[org.gnome.login-screen]
logo='$logo_dir/featherlite-emblem.png'
EOF

    if [[ -x "$MOUNTPOINT/usr/bin/glib-compile-schemas" ]]; then
        arch-chroot "$MOUNTPOINT" glib-compile-schemas /usr/share/glib-2.0/schemas \
            || show_warning "glib-compile-schemas failed — GDM may keep the Arch logo"
    else
        show_warning "glib-compile-schemas not found — GDM may keep the Arch logo"
    fi

    show_success "GDM login logo set to the Featherlite emblem"
}

perform_installation() {
    # Build the ordered step list dynamically based on config, so the
    # percent bar's total always matches what will actually run.
    local step_labels=() step_funcs=()

    step_labels+=("Partitioning disk");            step_funcs+=("partition_disk")
    if [[ "${CONFIG[encrypt]}" == "yes" ]]; then
        step_labels+=("Setting up encryption");    step_funcs+=("setup_encryption")
    fi
    step_labels+=("Formatting partitions");         step_funcs+=("format_partitions")
    step_labels+=("Mounting filesystems");          step_funcs+=("mount_filesystems")
    step_labels+=("Installing base system");        step_funcs+=("install_base_system")
    step_labels+=("Adding repositories");           step_funcs+=("add_repos")
    if [[ -n "${CONFIG[extra_kernel]}" ]]; then
        step_labels+=("Installing additional kernels"); step_funcs+=("install_extra_kernels")
    fi
    step_labels+=("Configuring system");            step_funcs+=("configure_system")
    step_labels+=("Installing Limine bootloader");    step_funcs+=("install_bootloader")
    step_labels+=("Configuring Btrfs snapshots");   step_funcs+=("setup_snapper")
    step_labels+=("Creating user account");         step_funcs+=("create_user")
    if [[ "${CONFIG[desktop_env]}" != "none" ]]; then
        step_labels+=("Installing desktop environment"); step_funcs+=("install_desktop_environment")
        case "${CONFIG[desktop_env]}" in
            gnome|kde|budgie|cinnamon|xfce)
                step_labels+=("Setting default wallpaper"); step_funcs+=("configure_default_wallpaper")
                ;;
        esac
        case "${CONFIG[desktop_env]}" in
            gnome|budgie)
                step_labels+=("Setting login logo"); step_funcs+=("configure_login_logo")
                ;;
        esac
    fi
    # Extra software only gets a step when something was actually picked —
    # otherwise this would flash a no-op line in the progress bar. Registered
    # HERE (not up with the other optionals) because install_extra_software
    # writes ~/AUR-EXTRAS.txt for AUR-only picks — the home directory must
    # exist first, or the redirect fails and the ERR trap kills the install
    # mid-step. (That ordering bug shredded the progress screen outright.)
    {
        local _has_extra=0 _grp
        for _grp in extra_browser extra_social extra_dev extra_pass extra_imaging extra_music extra_video extra_gaming; do
            [[ -n "${CONFIG[$_grp]}" ]] && _has_extra=1
        done
        [[ "${CONFIG[wants_libreoffice]}" == "yes" ]] && _has_extra=1
        [[ "${CONFIG[wants_gaming_stack]}" == "yes" ]] && _has_extra=1
        [[ "${CONFIG[wants_scx]}" == "yes" ]] && _has_extra=1
        if [[ "$_has_extra" == "1" ]]; then
            step_labels+=("Installing extra software"); step_funcs+=("install_extra_software")
        fi
    }
    # First-boot staging needs the user + home to exist (choice file and
    # WM stubs land in the new user's home), so it runs right after
    # create_user. Base-only installs skip it entirely.
    if [[ "${CONFIG[firstboot_wm]}" != "none" ]]; then
        local _fb_step="Hyprland"
        [[ "${CONFIG[firstboot_wm]}" == "mango" ]] && _fb_step="MangoWM"
        [[ "${CONFIG[firstboot_wm]}" == "niri" ]] && _fb_step="Niri"
        step_labels+=("Staging first-boot WM ($_fb_step)"); step_funcs+=("install_firstboot_wm")
    fi
    step_labels+=("Installing graphics drivers");   step_funcs+=("install_graphics")
    step_labels+=("Configuring swap");              step_funcs+=("setup_swap_system")
    # Gaming tuning needs the swap choice (zram branch) and the packages
    # from install_extra_software, so it runs last of the system steps.
    if [[ "${CONFIG[wants_gaming_stack]}" == "yes" || "${CONFIG[wants_scx]}" == "yes" ]]; then
        step_labels+=("Applying gaming tuning");    step_funcs+=("setup_gaming_tuning")
    fi

    local total=${#step_labels[@]}
    local i
    for i in "${!step_labels[@]}"; do
        run_step_visual "$((i + 1))" "$total" "${step_labels[$i]}" "${step_funcs[$i]}"
    done

    # No desktop phase here by design (there is no Part 2 in this fork):
    # the base system above is the whole job, plus either a full desktop
    # environment or the first-boot WM trigger. After rebooting, the WM
    # path lets install.sh build the Hyprland/MangoWM/Niri desktop, bar, widgets
    # and theming — opened automatically in the terminal on first login.
    show_header
    if [[ "${CONFIG[desktop_env]}" != "none" ]]; then
        local _de_done="GNOME"
        [[ "${CONFIG[desktop_env]}" == "kde" ]] && _de_done="KDE Plasma"
        [[ "${CONFIG[desktop_env]}" == "cosmic" ]] && _de_done="COSMIC"
        [[ "${CONFIG[desktop_env]}" == "xfce" ]] && _de_done="XFCE"
        [[ "${CONFIG[desktop_env]}" == "budgie" ]] && _de_done="Budgie"
        [[ "${CONFIG[desktop_env]}" == "cinnamon" ]] && _de_done="Cinnamon"
        gum style --foreground 82 --bold --border double --border-foreground 82 \
            --align center --width 60 --margin "1 2" --padding "1 2" \
            "✨ Base System Installed! ✨" \
            "" \
            "$_de_done is installed with ${CONFIG[display_manager]}." \
            "" \
            "Remove the installation media and reboot." \
            "Sign in at the ${CONFIG[display_manager]} login screen."
    elif [[ "${CONFIG[firstboot_wm]}" != "none" ]]; then
        local _fb_done="Hyprland"
        [[ "${CONFIG[firstboot_wm]}" == "mango" ]] && _fb_done="MangoWM"
        [[ "${CONFIG[firstboot_wm]}" == "niri" ]] && _fb_done="Niri"
        gum style --foreground 82 --bold --border double --border-foreground 82 \
            --align center --width 60 --margin "1 2" --padding "1 2" \
            "✨ Base System Installed! ✨" \
            "" \
            "$_fb_done + terminal staged for first boot." \
            "" \
            "Remove the installation media and reboot, log in" \
            "via ly — a terminal opens with the desktop-shell" \
            "chooser running." \
            "" \
            "If it doesn't open, run post-reboot:" \
            "  curl -sSL https://raw.githubusercontent.com/jaytheoutpatient/simpbar/main/install.sh | bash"
    else
        gum style --foreground 82 --bold --border double --border-foreground 82 \
            --align center --width 60 --margin "1 2" --padding "1 2" \
            "✨ Base System Installed! ✨" \
            "" \
            "No desktop environment was installed — that is intentional." \
            "" \
            "Remove the installation media and reboot, then set up" \
            "the simpbar desktop:" \
            "  curl -sSL https://raw.githubusercontent.com/jaytheoutpatient/simpbar/main/install.sh | bash"
    fi
    echo ""
    # Auto-reboot: the base install is complete and the ISO environment is
    # done — unmount, sync, and reboot so first boot lands in the new system
    # (gdm/plasmalogin/cosmic-greeter/lightdm desktop login, or ly → first-boot WM staging). The
    # countdown is cancellable with Ctrl+C.
    echo "Rebooting in 10 seconds (press Ctrl+C to cancel)..."
    for _rb in 10 9 8 7 6 5 4 3 2 1; do
        printf '\r  Rebooting in %ss... ' "$_rb"
        sleep 1
    done
    printf '\n'
    sync
    umount -R "$MOUNTPOINT" 2>/dev/null || true
    swapoff -a 2>/dev/null || true
    if command -v systemctl >/dev/null 2>&1; then
        systemctl reboot
    else
        reboot
    fi
}

# ────────────────────────────────────────────────────────────────────────────────
# DISK OPERATIONS
# ────────────────────────────────────────────────────────────────────────────────

partition_disk() {
    # Manual mode: user already selected partitions — nothing to partition
    [[ "${CONFIG[partition_mode]}" == "manual" ]] && return 0

    local disk="${CONFIG[disk]}"

    # A prior run against this same disk (aborted, retried without reboot)
    # can leave its old partitions mounted under $MOUNTPOINT — the kernel
    # then refuses to re-read the partition table ("... unable to inform
    # the kernel of the change, probably because it/they are in use"),
    # failing `parted mklabel` outright. Clear that state before wiping.
    swapoff -a 2>/dev/null || true
    umount -R "$MOUNTPOINT" 2>/dev/null || true
    [[ -e /dev/mapper/cryptroot ]] && cryptsetup close cryptroot 2>/dev/null || true

    [[ -n "$disk" ]] || { echo "ERROR: CONFIG[disk] is empty"; return 1; }

    wipefs -af "$disk" 2>/dev/null || true
    sgdisk -Z "$disk" &>/dev/null || true

    if [[ "${CONFIG[uefi]}" == "yes" ]]; then
        parted -s "$disk" mklabel gpt
        parted -s "$disk" mkpart ESP fat32 1MiB 2049MiB
        parted -s "$disk" set 1 esp on
        parted -s "$disk" mkpart primary 2049MiB 100%
    else
        # BIOS always gets a separate ext4 /boot: Limine reads kernels and
        # stages from a plain partition and cannot unlock an encrypted
        # /boot the way GRUB's cryptodisk did.
        parted -s "$disk" mklabel msdos
        parted -s "$disk" mkpart primary ext4 1MiB 2049MiB
        parted -s "$disk" set 1 boot on
        parted -s "$disk" mkpart primary 2049MiB 100%
    fi

    # Make sure kernel/udev creates partition nodes (common VM timing issue)
    partprobe "$disk" || true
    udevadm settle
    sleep 1

    if [[ "$disk" == *"nvme"* || "$disk" == *"mmcblk"* ]]; then
        CONFIG[boot_part]="${disk}p1"
        CONFIG[root_part]="${disk}p2"
    else
        CONFIG[boot_part]="${disk}1"
        CONFIG[root_part]="${disk}2"
    fi

    # Validate partitions exist as block devices BEFORE formatting
    if [[ -n "${CONFIG[boot_part]}" && ! -b "${CONFIG[boot_part]}" ]]; then
        echo "ERROR: Boot partition not ready after partitioning."
        echo "  boot_part='${CONFIG[boot_part]}' block? no"
        lsblk -f "$disk" || true
        return 1
    fi
    if [[ ! -b "${CONFIG[root_part]}" ]]; then
        echo "ERROR: Root partition not ready after partitioning."
        echo "  root_part='${CONFIG[root_part]}' block? no"
        lsblk -f "$disk" || true
        return 1
    fi
}

setup_encryption() {
    [[ "${CONFIG[encrypt]}" == "yes" ]] || return 0

    [[ -n "${CONFIG[encrypt_password]}" ]] || { echo "ERROR: Encryption enabled but password is empty"; return 1; }
    [[ -b "${CONFIG[root_part]}" ]] || { echo "ERROR: root_part '${CONFIG[root_part]}' is not a block device"; return 1; }

    echo -n "${CONFIG[encrypt_password]}" | cryptsetup luksFormat --type luks2 "${CONFIG[root_part]}" - 2>/dev/null
    echo -n "${CONFIG[encrypt_password]}" | cryptsetup open "${CONFIG[root_part]}" cryptroot -

    CONFIG[root_device]="/dev/mapper/cryptroot"

    [[ -b "${CONFIG[root_device]}" ]] || { echo "ERROR: cryptroot mapper not created"; return 1; }
}

format_partitions() {
    local root_device="${CONFIG[root_part]}"
    [[ "${CONFIG[encrypt]}" == "yes" ]] && root_device="${CONFIG[root_device]}"

    [[ -b "$root_device" ]] || { echo "ERROR: root device '$root_device' is not a block device"; return 1; }

    # Never format one device as both the ESP/boot partition and the root
    # filesystem — the second mkfs would destroy the first filesystem.
    if [[ -n "${CONFIG[boot_part]}" && "${CONFIG[root_part]}" == "${CONFIG[boot_part]}" ]]; then
        echo "ERROR: root and boot/EFI partitions must be different"
        return 1
    fi

    # Format boot partition (skipped for BIOS encrypted boot or when reusing existing EFI)
    if [[ -n "${CONFIG[boot_part]}" ]]; then
        [[ -b "${CONFIG[boot_part]}" ]] || { echo "ERROR: boot_part '${CONFIG[boot_part]}' is not a block device"; return 1; }

        if [[ "${CONFIG[reuse_efi]}" == "yes" ]]; then
            echo "Reusing existing EFI partition ${CONFIG[boot_part]} — skipping format"
        elif [[ "${CONFIG[uefi]}" == "yes" ]]; then
            wipefs -af "${CONFIG[boot_part]}" &>/dev/null
            mkfs.fat -F32 "${CONFIG[boot_part]}"
        else
            wipefs -af "${CONFIG[boot_part]}" &>/dev/null
            mkfs.ext4 -F "${CONFIG[boot_part]}"
        fi
    fi

    wipefs -af "$root_device" &>/dev/null
    case "${CONFIG[filesystem]}" in
        btrfs) mkfs.btrfs -f "$root_device" ;;
        ext4)  mkfs.ext4 -F "$root_device" ;;
        xfs)   mkfs.xfs -f "$root_device" ;;
        *)     echo "ERROR: Unknown filesystem '${CONFIG[filesystem]}'"; return 1 ;;
    esac
}

mount_filesystems() {
    local root_device="${CONFIG[root_part]}"
    [[ "${CONFIG[encrypt]}" == "yes" ]] && root_device="${CONFIG[root_device]}"

    [[ -b "$root_device" ]] || { echo "ERROR: root device '$root_device' is not a block device"; return 1; }

    if [[ "${CONFIG[filesystem]}" == "btrfs" ]]; then
        mount "$root_device" "$MOUNTPOINT"
        btrfs subvolume create "$MOUNTPOINT/@"
        btrfs subvolume create "$MOUNTPOINT/@home"
        btrfs subvolume create "$MOUNTPOINT/@var"
        btrfs subvolume create "$MOUNTPOINT/@tmp"
        # @snapshots NOT created here — snapper creates /.snapshots as a nested
        # child subvolume of @ in setup_snapper(). A top-level sibling subvolume
        # breaks snapper's subvolume relationship check and prevents snapshot creation.
        umount "$MOUNTPOINT"

        mount -o noatime,compress=zstd,subvol=@ "$root_device" "$MOUNTPOINT"
        mkdir -p "$MOUNTPOINT"/{home,var,tmp,boot}
        mount -o noatime,compress=zstd,subvol=@home "$root_device" "$MOUNTPOINT/home"
        mount -o noatime,compress=zstd,subvol=@var "$root_device" "$MOUNTPOINT/var"
        mount -o noatime,compress=zstd,subvol=@tmp "$root_device" "$MOUNTPOINT/tmp"
    else
        mount "$root_device" "$MOUNTPOINT"
        mkdir -p "$MOUNTPOINT/boot"
    fi

    if [[ "${CONFIG[uefi]}" == "yes" ]]; then
        # Limine reads kernels straight off the ESP, so it IS /boot in
        # every UEFI layout (encrypted or not) — kernels stay unencrypted
        # and the initramfs alone handles LUKS unlock.
        mkdir -p "$MOUNTPOINT/boot"
        mount "${CONFIG[boot_part]}" "$MOUNTPOINT/boot"
    elif [[ -n "${CONFIG[boot_part]}" ]]; then
        # BIOS: separate ext4 boot partition holds kernels + Limine stages
        mount "${CONFIG[boot_part]}" "$MOUNTPOINT/boot"
    fi
}

# ────────────────────────────────────────────────────────────────────────────────
# SYSTEM INSTALLATION
# ────────────────────────────────────────────────────────────────────────────────

# Import chaotic-aur key with fallback keyservers and retries
import_chaotic_key() {
    local keyid="3056513887B78AEB"
    local keyservers=(
        "keyserver.ubuntu.com"
        "keys.openpgp.org"
        "pgp.mit.edu"
    )
    local imported=0

    for ks in "${keyservers[@]}"; do
        if timeout 20 pacman-key --recv-key "$keyid" --keyserver "$ks" 2>/dev/null; then
            imported=1
            break
        fi
        show_warning "Keyserver $ks failed, trying next..."
    done

    if [[ $imported -eq 0 ]]; then
        show_warning "All keyservers failed — trying hkps fallback..."
        timeout 20 pacman-key --recv-key "$keyid" \
            --keyserver hkps://keyserver.ubuntu.com 2>/dev/null || true
    fi

    pacman-key --lsign-key "$keyid" || true
}

add_temp_repo() {
    sed -i '/^#\[multilib\]/{N;s/#\[multilib\]\n#Include/[multilib]\nInclude/}' /etc/pacman.conf

    if ! grep -q "\[xerolinux\]" /etc/pacman.conf; then
        echo -e '\n[xerolinux]\nSigLevel = Optional TrustAll\nServer = https://repos.xerolinux.xyz/$repo/$arch' >> /etc/pacman.conf
    fi

    if ! grep -q "\[chaotic-aur\]" /etc/pacman.conf; then
        import_chaotic_key
        pacman -U --noconfirm 'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-keyring.pkg.tar.zst' \
            || show_warning "chaotic-keyring install failed — repo may not work fully"
        pacman -U --noconfirm 'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-mirrorlist.pkg.tar.zst' \
            || show_warning "chaotic-mirrorlist install failed"
        # chaotic-aur is a bonus repo — a transient CDN outage on either
        # package above must not wire pacman.conf to a nonexistent Include
        # file, which would hard-fail every subsequent pacman call.
        if [[ -f /etc/pacman.d/chaotic-mirrorlist ]]; then
            echo -e '\n[chaotic-aur]\nInclude = /etc/pacman.d/chaotic-mirrorlist' >> /etc/pacman.conf
        else
            show_warning "chaotic-mirrorlist missing — skipping chaotic-aur repo for this install"
        fi
    fi

    apply_parallel_downloads /etc/pacman.conf
    configure_pacman_options /etc/pacman.conf
    pacman -Sy || show_warning "pacman -Sy had errors — continuing"
}

install_base_system() {
    # The generic ERR box used to say "check partitions" even when pacstrap
    # failed for a completely different reason. Check the two things that make
    # pacstrap fail before it downloads anything, and leave enough context in
    # the step log to diagnose them.
    if ! mountpoint -q "$MOUNTPOINT"; then
        show_error "$MOUNTPOINT is not a mountpoint — the target filesystems were not mounted."
        lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINTS 2>/dev/null || true
        return 1
    fi

    # The critical package set is ~4.5 GiB installed plus ~1.6 GiB of pacman
    # cache; require 8 GiB free so a small VM/root doesn't die mid-download.
    local avail_kb
    avail_kb=$(df -Pk "$MOUNTPOINT" 2>/dev/null | awk 'NR == 2 { print $4 }')
    if [[ "$avail_kb" =~ ^[0-9]+$ ]] && (( avail_kb < 8 * 1024 * 1024 )); then
        show_error "Only $(( avail_kb / 1024 / 1024 )) GiB free on $MOUNTPOINT; the base package set needs about 8 GiB."
        df -h "$MOUNTPOINT" 2>/dev/null || true
        return 1
    fi

    add_temp_repo

    # ── Critical base (pacstrap aborts if these fail) ─────────────────────────
    # mkinitcpio is pinned explicitly: if it were left to satisfy linux's
    # virtual "initramfs" dependency, pacman could pick dracut instead.
    # mkinitcpio-fw is NOT here — it lives in the Xerolinux repo and pulls
    # firmware from Chaotic-AUR, and a transient CDN/keyring problem there
    # must not abort the whole base install (it is installed separately,
    # best-effort, below).
    local critical="base base-devel linux linux-headers mkinitcpio linux-atm"

    # Microcode (auto-detect)
    if grep -q "GenuineIntel" /proc/cpuinfo 2>/dev/null; then
        critical+=" intel-ucode"
    elif grep -q "AuthenticAMD" /proc/cpuinfo 2>/dev/null; then
        critical+=" amd-ucode"
    fi

    # Boot & filesystems
    critical+=" limine efibootmgr"
    critical+=" btrfs-progs dosfstools e2fsprogs xfsprogs gptfdisk"

    # Base utilities
    critical+=" sudo nano vim git wget curl xdg-user-dirs"

    # Network stack
    critical+=" networkmanager iw iwd ppp lftp ldns avahi samba netctl dhcpcd openssh"
    critical+=" openvpn dnsmasq dhclient openldap nss-mdns smbclient net-tools"
    critical+=" darkhttpd reflector pptpclient cloud-init openconnect traceroute"
    critical+=" b43-fwcutter nm-cloud-setup wireless-regdb wireless_tools wpa_supplicant"
    critical+=" modemmanager-qt openpgp-card-tools xl2tpd"

    # Bluetooth
    critical+=" bluez bluez-libs bluez-utils bluez-tools bluez-hid2hci"

    # Audio (PipeWire)
    critical+=" pipewire wireplumber pipewire-jack pipewire-support lib32-pipewire-jack"
    critical+=" alsa-utils alsa-plugins alsa-firmware pavucontrol-qt libdvdcss"

    # GStreamer
    critical+=" gstreamer gst-libav gst-plugins-bad gst-plugins-base gst-plugins-ugly"
    critical+=" gst-plugins-good gst-plugins-espeak gst-plugin-pipewire"

    # Printing & scanning
    critical+=" cups hplip print-manager scanner-support printer-support"

    # Xorg & input
    critical+=" xorg-apps xorg-xinit xorg-server xorg-xwayland"
    critical+=" libinput xf86-input-void xf86-input-libinput"

    # ly is the login manager for the base/window-manager paths only.
    # GNOME/KDE/COSMIC/XFCE/Budgie/Cinnamon install their own display manager instead.
    if [[ "${CONFIG[desktop_env]}" == "none" ]]; then
        critical+=" ly"
    fi

    # Install critical packages — abort on failure. --noconfirm is explicit
    # here (not just relying on pacstrap's own default) so nothing can ever
    # block waiting on stdin; stdbuf forces line-buffered output since
    # pacman fully-buffers once it detects stdout isn't a real terminal,
    # which otherwise made output arrive in large delayed chunks instead of
    # scrolling live in the progress display.
    # shellcheck disable=SC2086
    local _pac_ok=0 _attempt
    for _attempt in 1 2; do
        if stdbuf -oL -eL pacstrap -K "$MOUNTPOINT" --noconfirm $critical; then
            _pac_ok=1
            break
        fi
        if (( _attempt < 2 )); then
            show_warning "Base install attempt $_attempt failed — retrying in 5s..."
            sleep 5
        fi
    done
    if (( _pac_ok == 0 )); then
        echo "ERROR: pacstrap failed to install the base system."
        echo "The target is incomplete — fix the error above and re-run the installer."
        return 1
    fi

    # pacstrap's exit status alone is not enough: verify the pieces every
    # later step assumes. A half-built target used to sail through this step
    # and only surfaced much later as a misleading "Installing Limine
    # bootloader" failure, so fail here with the real context instead.
    local _missing="" _req
    for _req in usr/bin/pacman etc/pacman.conf; do
        [[ -e "$MOUNTPOINT/$_req" ]] || _missing+=" /$_req"
    done
    # linux depends on the virtual "initramfs"; accept either provider.
    if [[ ! -x "$MOUNTPOINT/usr/bin/mkinitcpio" && ! -x "$MOUNTPOINT/usr/bin/dracut" ]]; then
        _missing+=" mkinitcpio-or-dracut"
    fi
    if [[ -n "$_missing" ]]; then
        echo "ERROR: base install is incomplete — missing:$_missing"
        echo "The target is not bootable; re-run the installer after fixing the cause above."
        return 1
    fi

    # ── Optional packages (failures logged, install continues) ────────────────
    local optional=""

    # Extra input / accessibility
    optional+=" orca onboard xf86-input-evdev iio-sensor-proxy"
    optional+=" game-devices-udev xf86-input-vmmouse xf86-input-synaptics"
    optional+=" xf86-input-elographics"

    # Firmware (some may not apply to all hardware)
    # Realtek firmware matters for the common TP-Link/Realtek USB Bluetooth
    # dongles: without linux-firmware-realtek the adapter enumerates but
    # rtl8761bu/rtl8761b firmware never loads, so bluetoothctl sees no
    # controller. The Intel package is here for the same reason.
    optional+=" fwupd sof-firmware linux-firmware-intel linux-firmware-realtek"

    # Secrets service — Ligma and other file managers' remote shares, plus
    # anything using the secret-service D-Bus API, want it; the PAM
    # auto-unlock lines are install.sh's job (this step only carries the
    # package). Optional not critical: a failed fetch here has no business
    # aborting the whole base install.
    optional+=" gnome-keyring"

    show_info "Installing optional base packages (failures non-fatal)..."
    # shellcheck disable=SC2086
    stdbuf -oL -eL pacstrap -K "$MOUNTPOINT" --noconfirm $optional 2>/dev/null || \
        show_warning "Some optional base packages failed — continuing"

    # Xerolinux's firmware meta-package lives in the Xerolinux repo but pulls
    # its payload from Chaotic-AUR. Keep it in its own transaction: a
    # transient CDN/keyring outage there must not take gnome-keyring or the
    # other optional packages down with it. It only silences missing-firmware
    # warnings at initramfs build time.
    stdbuf -oL -eL pacstrap -K "$MOUNTPOINT" --noconfirm mkinitcpio-fw 2>/dev/null || \
        show_warning "mkinitcpio-fw failed — firmware warnings may appear, continuing"

    # Btrfs snapshot support — only when btrfs is selected
    if [[ "${CONFIG[filesystem]}" == "btrfs" ]]; then
        show_info "Installing Btrfs snapshot support..."
        # snap-pac omitted here — its pacman hooks would fire on every package install
        # during the chroot setup phase, creating unwanted snapshots before first login.
        # It gets installed by featherlite-snapper-init on first boot instead.
        stdbuf -oL -eL pacstrap -K "$MOUNTPOINT" --noconfirm snapper limine-snapper-sync 2>/dev/null || \
            show_warning "Some Btrfs snapshot packages failed — continuing"
        # Provides the btrfs-overlayfs / sd-btrfs-overlayfs mkinitcpio hooks
        # used below. Kept in its own transaction so a missing hook package
        # cannot take snapper and limine-snapper-sync down with it.
        stdbuf -oL -eL pacstrap -K "$MOUNTPOINT" --noconfirm limine-mkinitcpio-hook 2>/dev/null || \
            show_warning "limine-mkinitcpio-hook failed — snapshot boot entries may not work"
    fi

    if ! genfstab -U "$MOUNTPOINT" >> "$MOUNTPOINT/etc/fstab"; then
        echo "ERROR: genfstab failed — cannot write the target's /etc/fstab."
        return 1
    fi

    # The kernel's mkinitcpio pacman hook copies vmlinuz-* into /boot. If
    # that hook was skipped or failed, the initramfs generator cannot build
    # an image and Limine would have nothing to boot, so catch it here while
    # the step still carries the useful context.
    if ! compgen -G "$MOUNTPOINT/boot/vmlinuz-*" >/dev/null; then
        echo "ERROR: no kernel image was deployed to $MOUNTPOINT/boot."
        echo "The kernel's mkinitcpio hook did not run; the target would not boot."
        return 1
    fi
}

add_repos() {
    sed -i '/^#\[multilib\]/{N;s/#\[multilib\]\n#Include/[multilib]\nInclude/}' "$MOUNTPOINT/etc/pacman.conf"

    if ! grep -q "\[xerolinux\]" "$MOUNTPOINT/etc/pacman.conf"; then
        echo -e '\n[xerolinux]\nSigLevel = Optional TrustAll\nServer = https://repos.xerolinux.xyz/$repo/$arch' >> "$MOUNTPOINT/etc/pacman.conf"
    fi

    if ! grep -q "\[chaotic-aur\]" "$MOUNTPOINT/etc/pacman.conf"; then
        local keyid="3056513887B78AEB"
        local keyservers=("keyserver.ubuntu.com" "keys.openpgp.org" "pgp.mit.edu")
        local imported=0

        for ks in "${keyservers[@]}"; do
            if timeout 20 arch-chroot "$MOUNTPOINT" pacman-key --recv-key "$keyid" --keyserver "$ks" 2>/dev/null; then
                imported=1
                break
            fi
            show_warning "Keyserver $ks failed, trying next..."
        done

        [[ $imported -eq 0 ]] && \
            timeout 20 arch-chroot "$MOUNTPOINT" pacman-key --recv-key "$keyid" \
                --keyserver hkps://keyserver.ubuntu.com 2>/dev/null || true

        arch-chroot "$MOUNTPOINT" pacman-key --lsign-key "$keyid" || true

        arch-chroot "$MOUNTPOINT" pacman -U --noconfirm \
            'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-keyring.pkg.tar.zst' \
            || show_warning "chaotic-keyring install failed — repo may not work fully"

        arch-chroot "$MOUNTPOINT" pacman -U --noconfirm \
            'https://cdn-mirror.chaotic.cx/chaotic-aur/chaotic-mirrorlist.pkg.tar.zst' \
            || show_warning "chaotic-mirrorlist install failed"

        # chaotic-aur is a bonus repo, not required for the install to
        # succeed — a transient CDN outage on either package above (a real
        # 503 from cdn-mirror.chaotic.cx has been observed live) must not
        # wire pacman.conf to an Include file that doesn't exist, which
        # would hard-fail every subsequent `pacman -Sy`/-S for the rest of
        # the install over a repo nobody asked to depend on.
        if [[ -f "$MOUNTPOINT/etc/pacman.d/chaotic-mirrorlist" ]]; then
            echo -e '\n[chaotic-aur]\nInclude = /etc/pacman.d/chaotic-mirrorlist' >> "$MOUNTPOINT/etc/pacman.conf"
        else
            show_warning "chaotic-mirrorlist missing — skipping chaotic-aur repo for this install"
        fi
    fi

    apply_parallel_downloads "$MOUNTPOINT/etc/pacman.conf"
    configure_pacman_options "$MOUNTPOINT/etc/pacman.conf"
    arch-chroot "$MOUNTPOINT" pacman -Sy || show_warning "pacman -Sy had errors — continuing"

    # The AUR helper chosen in the menu ("to install with the base
    # system") — upstream installed it in the post-reboot Part 2, which
    # this fork dropped, so it never actually landed. Chaotic-AUR ships
    # prebuilt paru and yay, so it's one chroot pacman away; failure is
    # non-fatal (repo could have been skipped above).
    local helper="${CONFIG[aur_helper]}"
    if [[ -n "$helper" ]] && ! arch-chroot "$MOUNTPOINT" pacman -Q "$helper" &>/dev/null; then
        show_info "Installing AUR helper: $helper (from Chaotic-AUR)"
        arch-chroot "$MOUNTPOINT" pacman -S --needed --noconfirm "$helper" 2>/dev/null \
            || show_warning "$helper not installed — after reboot run: sudo pacman -S $helper"
    fi
}

# Make sure the target can build an initramfs at all. The installer pins
# mkinitcpio in the base set, but a partial base install (or a target where
# pacman resolved the "initramfs" virtual to dracut) can leave neither.
# Recover by installing mkinitcpio into the target instead of surfacing a
# cryptic "neither mkinitcpio nor dracut" error at the bootloader step.
ensure_initramfs_generator() {
    if [[ -x "$MOUNTPOINT/usr/bin/mkinitcpio" || -x "$MOUNTPOINT/usr/bin/dracut" ]]; then
        return 0
    fi
    if [[ ! -x "$MOUNTPOINT/usr/bin/pacman" ]]; then
        echo "ERROR: no pacman in the target — the base system install did not complete." >&2
        return 1
    fi
    echo "No initramfs generator in the target — installing mkinitcpio..."
    # No --needed: if the DB claims mkinitcpio is installed but the binary
    # is missing (a half-committed package), force the reinstall that repairs it.
    arch-chroot "$MOUNTPOINT" pacman -S --noconfirm mkinitcpio || {
        echo "ERROR: could not install mkinitcpio in the target" >&2
        return 1
    }
}

generate_initramfs() {
    # linux depends on the virtual "initramfs"; pacman can satisfy that with
    # either mkinitcpio or dracut. The installer normally pins mkinitcpio in
    # the critical set, but keep a dracut fallback for existing/broken targets
    # and for images where the provider resolved the other way.
    ensure_initramfs_generator || return 1
    if [[ -x "$MOUNTPOINT/usr/bin/mkinitcpio" ]]; then
        # Absolute path on purpose: limine-mkinitcpio-hook (btrfs installs)
        # shadows `mkinitcpio` with a /usr/local/bin wrapper that prompts
        # "run limine-mkinitcpio now?" on -P. That prompt reads the live
        # terminal from inside a step whose output is captured, so it would
        # hang invisibly. The installer writes limine.conf itself.
        arch-chroot "$MOUNTPOINT" /usr/bin/mkinitcpio -P
        return
    fi
    if [[ -x "$MOUNTPOINT/usr/bin/dracut" ]]; then
        show_warning "mkinitcpio is missing; regenerating initramfs with dracut"
        arch-chroot "$MOUNTPOINT" /usr/bin/dracut --force --regenerate-all
        return
    fi
    echo "ERROR: neither mkinitcpio nor dracut is installed in the target" >&2
    return 1
}

configure_system() {
    arch-chroot "$MOUNTPOINT" ln -sf "/usr/share/zoneinfo/${CONFIG[timezone]}" /etc/localtime
    arch-chroot "$MOUNTPOINT" hwclock --systohc
    arch-chroot "$MOUNTPOINT" systemctl enable systemd-timesyncd

    echo "${CONFIG[locale]} UTF-8" >> "$MOUNTPOINT/etc/locale.gen"
    echo "en_US.UTF-8 UTF-8" >> "$MOUNTPOINT/etc/locale.gen"
    arch-chroot "$MOUNTPOINT" locale-gen
    echo "LANG=${CONFIG[locale]}" > "$MOUNTPOINT/etc/locale.conf"

    echo "KEYMAP=${CONFIG[keyboard]}" > "$MOUNTPOINT/etc/vconsole.conf"

    # Map console keymap names to X11 layout names where they differ
    local xkb_layout="${CONFIG[keyboard]}"
    local xkb_variant=""
    case "${CONFIG[keyboard]}" in
        pt-latin9) xkb_layout="pt" ;;
        br-abnt2)  xkb_layout="br" ;;
        jp106)     xkb_layout="jp" ;;
        dvorak)    xkb_layout="us"; xkb_variant="dvorak" ;;
        colemak)   xkb_layout="us"; xkb_variant="colemak" ;;
    esac

    # X11/Wayland keyboard config — read by systemd-localed (used by KWin via D-Bus)
    mkdir -p "$MOUNTPOINT/etc/X11/xorg.conf.d"
    cat > "$MOUNTPOINT/etc/X11/xorg.conf.d/00-keyboard.conf" << EOF
Section "InputClass"
    Identifier "system-keyboard"
    MatchIsKeyboard "on"
    Option "XkbLayout" "${xkb_layout}"
$([ -n "$xkb_variant" ] && echo "    Option \"XkbVariant\" \"${xkb_variant}\"")
EndSection
EOF

    # Wayland-native XKB env vars — read directly by libxkbcommon / KWin Wayland
    {
        echo "XKB_DEFAULT_LAYOUT=${xkb_layout}"
        [ -n "$xkb_variant" ] && echo "XKB_DEFAULT_VARIANT=${xkb_variant}"
    } >> "$MOUNTPOINT/etc/environment"

    echo "${CONFIG[hostname]}" > "$MOUNTPOINT/etc/hostname"
    cat > "$MOUNTPOINT/etc/hosts" << EOF
127.0.0.1   localhost
::1         localhost
127.0.1.1   ${CONFIG[hostname]}.localdomain ${CONFIG[hostname]}
EOF

    # Distro branding: this is Featherlite, not Arch — but it IS Arch
    # under the hood, so ID_LIKE=arch stays. That one line keeps every
    # Arch-aware tool working: the bar/drawer distro badges (direct ID
    # miss → ID_LIKE → Arch glyph), AUR helpers, installer scripts.
    # Overwritten here (not shipped as a file) because the `filesystem`
    # package owns /etc/os-release and a packaged file would fight it.
    cat > "$MOUNTPOINT/etc/os-release" << 'FEATHEROS'
NAME="Featherlite Linux"
PRETTY_NAME="Featherlite Linux"
ID=featherlite
ID_LIKE=arch
BUILD_ID=rolling
ANSI_COLOR="0;36"
HOME_URL="https://github.com/jaytheoutpatient/simpbar"
DOCUMENTATION_URL="https://wiki.archlinux.org/"
SUPPORT_URL="https://github.com/jaytheoutpatient/simpbar"
BUG_REPORT_URL="https://github.com/jaytheoutpatient/simpbar/issues"
LOGO=archlinux
FEATHEROS

    arch-chroot "$MOUNTPOINT" systemctl enable NetworkManager

    # bluez is already in the critical base set, but Arch ships
    # bluetooth.service disabled. Enable it so the adapter is ready at login:
    # the simpbar drawer's Bluetooth tab talks to bluez over D-Bus and would
    # otherwise show "No adapter" until the service is started by hand.
    arch-chroot "$MOUNTPOINT" systemctl enable bluetooth.service \
        || show_warning "Could not enable bluetooth.service — enable it manually after reboot: systemctl enable --now bluetooth"

    # ly owns tty1 only for the base/window-manager path: the package ships
    # only the template ly@.service, so it is enabled as an instance
    # (ly@tty1) — a plain "ly.service" does not exist and would fail.
    # With a full DE, gdm/plasmalogin/cosmic-greeter/lightdm must own tty1 instead; ly is installed
    # but left disabled. getty@tty1 stands down in both cases.
    if [[ "${CONFIG[desktop_env]}" == "none" ]]; then
        arch-chroot "$MOUNTPOINT" systemctl enable ly@tty1 \
            || show_warning "Could not enable ly@tty1 — enable it manually after reboot: systemctl enable ly@tty1"
    else
        if [[ -f "$MOUNTPOINT/usr/lib/systemd/system/ly@.service" ]]; then
            arch-chroot "$MOUNTPOINT" systemctl disable ly@tty1 2>/dev/null || true
        fi
    fi
    arch-chroot "$MOUNTPOINT" systemctl disable getty@tty1.service 2>/dev/null || true

    # Force NetworkManager to use wpa_supplicant for WiFi (not iwd)
    mkdir -p "$MOUNTPOINT/etc/NetworkManager/conf.d"
    cat > "$MOUNTPOINT/etc/NetworkManager/conf.d/wifi-backend.conf" << EOF
[device]
wifi.backend=wpa_supplicant
EOF

    # The HOOKS edits below need mkinitcpio's config. If a partial base
    # install left a generator out, install it NOW: installing it later
    # (inside generate_initramfs) would build the initramfs from the stock
    # HOOKS and produce an unbootable encrypted/btrfs system.
    if [[ "${CONFIG[encrypt]}" == "yes" || "${CONFIG[filesystem]}" == "btrfs" ]]; then
        ensure_initramfs_generator || return 1
    fi

    if [[ "${CONFIG[encrypt]}" == "yes" ]]; then
        if [[ -f "$MOUNTPOINT/etc/mkinitcpio.conf" ]]; then
            sed -i 's/^HOOKS=.*/HOOKS=(base systemd autodetect microcode modconf kms keyboard sd-vconsole block sd-encrypt filesystems fsck)/' "$MOUNTPOINT/etc/mkinitcpio.conf"
            if [[ "${CONFIG[filesystem]}" == "btrfs" ]]; then
                # Snapshot booting needs the overlay hook (provided by
                # limine-mkinitcpio-hook): without it a snapshot entry boots
                # read-only or not at all. Only add the hook when the package
                # actually installed; a missing hook makes mkinitcpio fail.
                if [[ -f "$MOUNTPOINT/usr/lib/initcpio/install/sd-btrfs-overlayfs" ]]; then
                    sed -i 's/ filesystems/ filesystems sd-btrfs-overlayfs/' "$MOUNTPOINT/etc/mkinitcpio.conf"
                else
                    show_warning "sd-btrfs-overlayfs hook missing — snapshot boot entries disabled"
                fi
            fi
        elif [[ -x "$MOUNTPOINT/usr/bin/dracut" ]]; then
            show_warning "dracut is the target's initramfs generator — skipping mkinitcpio HOOKS edits"
        else
            echo "ERROR: /etc/mkinitcpio.conf is missing — cannot configure the encryption hooks." >&2
            return 1
        fi
        generate_initramfs || return 1
    elif [[ "${CONFIG[filesystem]}" == "btrfs" ]]; then
        if [[ -f "$MOUNTPOINT/etc/mkinitcpio.conf" ]]; then
            # Same overlay hook for the stock (udev-style) HOOKS line.
            if [[ -f "$MOUNTPOINT/usr/lib/initcpio/install/btrfs-overlayfs" ]]; then
                sed -i 's/ filesystems/ filesystems btrfs-overlayfs/' "$MOUNTPOINT/etc/mkinitcpio.conf"
            else
                show_warning "btrfs-overlayfs hook missing — snapshot boot entries disabled"
            fi
        elif [[ -x "$MOUNTPOINT/usr/bin/dracut" ]]; then
            show_warning "dracut is the target's initramfs generator — skipping mkinitcpio HOOKS edits"
        else
            echo "ERROR: /etc/mkinitcpio.conf is missing — cannot configure the btrfs boot hooks." >&2
            return 1
        fi
        generate_initramfs || return 1
    fi
}

# Limine config writer: one entry per installed kernel (+fallback),
# shared by install_bootloader (initial write) and install_graphics
# (re-write when NVIDIA appends kernel parameters). Idempotent — safe to
# run repeatedly. Kernels, microcode and initramfs live on the boot
# partition, so every path is boot():/-relative and entries stay valid
# across kernel upgrades (files are replaced in place).
write_limine_conf() {
    local boot_mnt="$MOUNTPOINT/boot"
    [[ -d "$boot_mnt" ]] || { echo "ERROR: $boot_mnt missing"; return 1; }

    # Root device line: LUKS mapper when encrypted (unlocked by the
    # initramfs sd-encrypt hook — same rd.luks.name form GRUB used), plain
    # UUID otherwise; btrfs roots name their subvolume explicitly.
    local uuid=""
    uuid=$(blkid -s UUID -o value "${CONFIG[root_part]}")
    [[ -n "$uuid" ]] || { echo "ERROR: no UUID for ${CONFIG[root_part]}"; return 1; }
    local rootline=""
    if [[ "${CONFIG[encrypt]}" == "yes" ]]; then
        rootline="rd.luks.name=${uuid}=cryptroot root=/dev/mapper/cryptroot"
    else
        rootline="root=UUID=${uuid}"
    fi
    if [[ "${CONFIG[filesystem]}" == "btrfs" ]]; then
        rootline+=" rootflags=subvol=@"
    fi
    local cmdline="rw quiet splash loglevel=3 nvme_load=yes $rootline"
    if [[ -f "$MOUNTPOINT/etc/limine-cmdline-extra" ]]; then
        # shellcheck disable=SC2086
        cmdline+=" $(cat "$MOUNTPOINT/etc/limine-cmdline-extra")"
    fi

    # Microcode first, like every other bootloader: whichever ucode the
    # base install laid down (exactly one of these exists).
    local ucode=""
    if [[ -f "$boot_mnt/intel-ucode.img" ]]; then
        ucode="    module_path: boot():/intel-ucode.img"$'\n'
    elif [[ -f "$boot_mnt/amd-ucode.img" ]]; then
        ucode="    module_path: boot():/amd-ucode.img"$'\n'
    fi

    # Default to the first selected extra kernel that actually installed.
    # Entries are written base-first, so its index must include the base
    # entry and the base fallback image when present. With no available
    # extra kernel, the base kernel remains entry 1.
    local default_entry=1
    local base_entries=0
    if [[ -f "$boot_mnt/vmlinuz-linux" ]]; then
        base_entries=1
        [[ -f "$boot_mnt/initramfs-linux-fallback.img" ]] && base_entries=2
    fi
    local _def_k
    # shellcheck disable=SC2086
    for _def_k in ${CONFIG[extra_kernel]}; do
        [[ "$_def_k" == *-headers ]] && continue
        if [[ -f "$boot_mnt/vmlinuz-$_def_k" ]]; then
            default_entry=$((base_entries + 1))
            break
        fi
    done

    {
        echo "timeout: 5"
        echo "default_entry: $default_entry"
        # Menu footer branding — simpbar-config's Boot tab picks this up as
        # its default and restyles it (colors/wallpaper) on demand.
        echo "interface_branding: Featherlite"
        echo ""
        local k stem title entries=0
        # Base kernel first, then every extra (headers skipped). Missing
        # files warn-and-skip instead of aborting the whole install — but
        # zero entries at all is a hard failure, not a bootloader.
        # shellcheck disable=SC2086
        for k in linux ${CONFIG[extra_kernel]}; do
            [[ "$k" == *-headers ]] && continue
            stem="$k"
            if [[ ! -f "$boot_mnt/vmlinuz-$stem" ]]; then
                # Keep diagnostics out of limine.conf: this loop's stdout is
                # redirected to the config file, so a plain echo here used to
                # put WARNING text *inside* limine.conf and hide it from the
                # installer log.
                echo "WARNING: $boot_mnt/vmlinuz-$stem missing — skipping entry" >&2
                continue
            fi
            entries=$((entries + 1))
            title="Featherlite Linux"
            [[ "$stem" != "linux" ]] && title="Featherlite Linux ($stem)"
            printf '%s\n' "/$title"
            echo "    protocol: linux"
            echo "    path: boot():/vmlinuz-$stem"
            echo "    cmdline: $cmdline"
            printf '%s' "$ucode"
            echo "    module_path: boot():/initramfs-$stem.img"
            echo ""
            if [[ -f "$boot_mnt/initramfs-$stem-fallback.img" ]]; then
                printf '%s\n' "/$title (fallback)"
                echo "    protocol: linux"
                echo "    path: boot():/vmlinuz-$stem"
                echo "    cmdline: $cmdline"
                printf '%s' "$ucode"
                echo "    module_path: boot():/initramfs-$stem-fallback.img"
                echo ""
            fi
        done
    } > "$boot_mnt/limine.conf"
    if [[ "$entries" -eq 0 ]]; then
        echo "ERROR: no kernel entries written to $boot_mnt/limine.conf"
        echo "  $boot_mnt contents:" >&2
        ls -la "$boot_mnt" >&2 2>/dev/null || true
        echo "  installed kernel modules:" >&2
        ls -1 "$MOUNTPOINT/usr/lib/modules" >&2 2>/dev/null || true
        return 1
    fi
    # Limine probes several standard paths; the ESP copy covers UEFI
    # fallback boots that never look at /boot/limine.conf.
    if [[ "${CONFIG[uefi]}" == "yes" ]]; then
        mkdir -p "$boot_mnt/EFI/BOOT"
        cp "$boot_mnt/limine.conf" "$boot_mnt/EFI/BOOT/limine.conf"
    fi
}

install_bootloader() {
    # Limine: kernels, microcode and config all live on the boot
    # partition, so deployment is copying files, not generating them —
    # entries stay valid across kernel upgrades (paths are stable) and
    # limine-snapper-sync keeps snapshot entries current.
    local boot_mnt="$MOUNTPOINT/boot"
    [[ -d "$boot_mnt" ]] || { echo "ERROR: $boot_mnt missing"; return 1; }
    if [[ -n "${CONFIG[boot_part]}" ]] && ! mountpoint -q "$boot_mnt"; then
        echo "ERROR: $boot_mnt is not a mountpoint — the boot/EFI partition is not mounted"
        return 1
    fi

    # Do not rely solely on the linux package's pacman hook to populate /boot:
    # in a pacstrap transaction the mkinitcpio hook can be skipped or fail
    # while pacstrap still reports success. Without /boot/vmlinuz-linux and
    # initramfs-linux.img write_limine_conf has nothing to write entries for.
    # Running the target's generator here also covers extra kernels and makes
    # the initramfs match the mkinitcpio.conf changes made by configure_system.
    echo "Generating initramfs for installed kernels..."
    if ! generate_initramfs; then
        echo "ERROR: initramfs generation failed — no kernel/initramfs in $boot_mnt"
        echo "The base install did not produce a usable kernel/generator."
        echo "Do not reboot into this target — re-run the installer after fixing the cause above."
        return 1
    fi

    write_limine_conf || return 1

    if [[ "${CONFIG[uefi]}" == "yes" ]]; then
        # Fallback bootloader path: boots with or without an NVRAM entry.
        mkdir -p "$boot_mnt/EFI/BOOT"
        if [[ -f "$MOUNTPOINT/usr/share/limine/BOOTX64.EFI" ]]; then
            cp "$MOUNTPOINT/usr/share/limine/BOOTX64.EFI" "$boot_mnt/EFI/BOOT/BOOTX64.EFI"
        else
            echo "ERROR: BOOTX64.EFI missing from the limine package"
            return 1
        fi
        # Plus a named NVRAM entry where firmware allows it. Derive both the
        # ESP's parent disk and partition number from boot_part: in manual
        # dual-boot layouts the ESP can live on a different disk than root.
        local esp_disk="${CONFIG[disk]}" esp_parent=""
        esp_parent=$(lsblk -no PKNAME "${CONFIG[boot_part]}" 2>/dev/null | head -1)
        [[ -n "$esp_parent" ]] && esp_disk="/dev/${esp_parent#/dev/}"
        local esp_part="${CONFIG[boot_part]#${esp_disk}}"
        esp_part="${esp_part#p}"
        [[ "$esp_part" =~ ^[0-9]+$ ]] || esp_part=1
        arch-chroot "$MOUNTPOINT" efibootmgr --create             --disk "$esp_disk" --part "$esp_part"             --label "Featherlite"             --loader /EFI/BOOT/BOOTX64.EFI 2>/dev/null             || show_warning "NVRAM boot entry failed — the fallback EFI path still boots on most firmware"
    else
        # BIOS: stage onto the ext4 /boot partition + MBR of the disk.
        # Runs in chroot so the target's limine version deploys itself.
        arch-chroot "$MOUNTPOINT" limine bios-install "${CONFIG[disk]}"             || { echo "ERROR: limine bios-install failed"; return 1; }
    fi

    # limine-snapper-sync targets the OS entry by name: pin it to ours so
    # snapshot entries attach even if os-release ever says otherwise. The
    # ESP is auto-detected (/boot here), so no path config is needed.
    # Must match the entry titles written by write_limine_conf above.
    if [[ -f "$MOUNTPOINT/etc/limine-snapper-sync.conf" ]]; then
        if grep -q '^#*TARGET_OS_NAME=' "$MOUNTPOINT/etc/limine-snapper-sync.conf"; then
            sed -i 's/^#*TARGET_OS_NAME=.*/TARGET_OS_NAME="Featherlite Linux"/' "$MOUNTPOINT/etc/limine-snapper-sync.conf"
        else
            echo 'TARGET_OS_NAME="Featherlite Linux"' >> "$MOUNTPOINT/etc/limine-snapper-sync.conf"
        fi
    fi
}

setup_snapper() {
    [[ "${CONFIG[filesystem]}" != "btrfs" ]] && return 0

    show_info "Configuring Snapper for Btrfs..."

    # snapper create-config requires dbus/PolicyKit — not available in a bare chroot.
    # Write the config file and create the subvolume directly instead; functionally
    # identical to what snapper create-config produces.

    # 1. Write snapper config file directly into the mounted system
    mkdir -p "$MOUNTPOINT/etc/snapper/configs"
    cat > "$MOUNTPOINT/etc/snapper/configs/root" << 'SNAPCFG'
SUBVOLUME="/"
FSTYPE="btrfs"
QGROUP=""
SPACE_LIMIT="0.5"
FREE_LIMIT="0.2"
ALLOW_USERS=""
ALLOW_GROUPS=""
SYNC_ACL="no"
BACKGROUND_COMPARISON="yes"
NUMBER_CLEANUP="yes"
NUMBER_MIN_AGE="1800"
NUMBER_LIMIT="50"
NUMBER_LIMIT_IMPORTANT="10"
TIMELINE_CREATE="yes"
TIMELINE_CLEANUP="yes"
TIMELINE_MIN_AGE="1800"
TIMELINE_LIMIT_HOURLY="5"
TIMELINE_LIMIT_DAILY="7"
TIMELINE_LIMIT_WEEKLY="0"
TIMELINE_LIMIT_MONTHLY="0"
TIMELINE_LIMIT_QUARTERLY="0"
TIMELINE_LIMIT_YEARLY="0"
EMPTY_PRE_POST_CLEANUP="yes"
EMPTY_PRE_POST_MIN_AGE="1800"
SNAPCFG

    # 2. Register config name with snapper's conf.d so it knows it exists
    mkdir -p "$MOUNTPOINT/etc/conf.d"
    if [[ -f "$MOUNTPOINT/etc/conf.d/snapper" ]]; then
        sed -i 's/^SNAPPER_CONFIGS=.*/SNAPPER_CONFIGS="root"/' "$MOUNTPOINT/etc/conf.d/snapper"
    else
        echo 'SNAPPER_CONFIGS="root"' > "$MOUNTPOINT/etc/conf.d/snapper"
    fi

    # 3. Create /.snapshots as a btrfs subvolume nested inside @ from the host side —
    #    no dbus needed, no chroot needed, just a direct btrfs command on the mountpoint.
    if ! btrfs subvolume create "$MOUNTPOINT/.snapshots" 2>/dev/null; then
        show_warning "Could not create /.snapshots subvolume — snapshot support may not work"
        return 0
    fi
    chmod 750 "$MOUNTPOINT/.snapshots"

    # 4. Add /.snapshots to fstab so rollbacks don't swallow the snapshots dir.
    #    The subvolume path inside the btrfs pool is @/.snapshots.
    local root_uuid=""
    if [[ "${CONFIG[encrypt]}" == "yes" ]]; then
        root_uuid=$(blkid -s UUID -o value /dev/mapper/cryptroot 2>/dev/null)
    else
        root_uuid=$(blkid -s UUID -o value "${CONFIG[root_part]}" 2>/dev/null)
    fi
    if [[ -n "$root_uuid" ]]; then
        echo "UUID=$root_uuid  /.snapshots  btrfs  noatime,compress=zstd,subvol=@/.snapshots  0  0" \
            >> "$MOUNTPOINT/etc/fstab"
    fi

    # 5. Defer snapper timers + limine-snapper-sync to first desktop login
    # via a oneshot service. Enabling them here (in a bare chroot) causes
    # them to fire before the user's filesystem is fully settled.
    mkdir -p "$MOUNTPOINT/usr/local/bin"
    cat > "$MOUNTPOINT/usr/local/bin/featherlite-snapper-init" << 'SNAPINIT'
#!/bin/bash
# Install snap-pac now — its pacman hooks will fire on the NEXT package operation,
# which is the first real user-initiated install, not during system setup.
# If the network is not up yet, fail without touching the marker so the
# enabled service retries on the next boot.
if ! pacman -S --needed --noconfirm snap-pac; then
    echo "WARNING: could not install snap-pac — will retry on next boot"
    exit 1
fi
systemctl enable --now snapper-timeline.timer
systemctl enable --now snapper-cleanup.timer
# Snapshot boot entries for Limine (warns instead of failing: the main
# entries in limine.conf boot fine with or without it).
systemctl enable --now limine-snapper-sync.service \
    || echo "WARNING: could not enable limine-snapper-sync.service"
touch /var/lib/featherlite-snapper-initialized
systemctl disable featherlite-snapper-init.service
SNAPINIT
    chmod +x "$MOUNTPOINT/usr/local/bin/featherlite-snapper-init"

    cat > "$MOUNTPOINT/etc/systemd/system/featherlite-snapper-init.service" << 'SVCEOF'
[Unit]
Description=Initialize Snapper timers on first boot (Featherlite Linux)
ConditionPathExists=!/var/lib/featherlite-snapper-initialized
After=sysinit.target local-fs.target network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/featherlite-snapper-init

[Install]
WantedBy=multi-user.target
SVCEOF

    arch-chroot "$MOUNTPOINT" systemctl enable featherlite-snapper-init.service 2>/dev/null || true

    show_success "Snapper configured — timers activate on first boot."
}

create_user_home_dirs() {
    local user="$1"
    local home="$MOUNTPOINT/home/$user"
    [[ -d "$home" ]] || return 0

    # useradd only copies /etc/skel, which has no XDG folders on a stock
    # Arch target. Create the standard set up front so GNOME, KDE, COSMIC
    # and the WM-only path all start with usable folders instead of an empty
    # home. Projects is a Featherlite convention (not an XDG key).
    local dirs=(Desktop Downloads Templates Public Documents Music Pictures Videos Projects)
    local dir
    for dir in "${dirs[@]}"; do
        mkdir -p "$home/$dir" \
            || show_warning "Could not create $home/$dir"
    done
    mkdir -p "$home/.config" || show_warning "Could not create $home/.config"

    # Explicit English XDG names keep the layout stable regardless of the
    # target locale. xdg-user-dirs reads this file and will not rename the
    # folders when the DE starts.
    cat > "$home/.config/user-dirs.dirs" << 'USERDIRSEOF'
# Written by Featherlite xero-install.
XDG_DESKTOP_DIR="$HOME/Desktop"
XDG_DOWNLOAD_DIR="$HOME/Downloads"
XDG_TEMPLATES_DIR="$HOME/Templates"
XDG_PUBLICSHARE_DIR="$HOME/Public"
XDG_DOCUMENTS_DIR="$HOME/Documents"
XDG_MUSIC_DIR="$HOME/Music"
XDG_PICTURES_DIR="$HOME/Pictures"
XDG_VIDEOS_DIR="$HOME/Videos"
USERDIRSEOF
    printf 'en_US\n' > "$home/.config/user-dirs.locale"

    arch-chroot "$MOUNTPOINT" chown -R "$user:$user" "/home/$user" 2>/dev/null \
        || show_warning "Could not set ownership on /home/$user — check it after reboot"
    show_success "Home folders ready: Desktop, Downloads, Documents, Music, Pictures, Videos, Projects"
}

create_user() {
    echo "root:${CONFIG[root_password]}" | arch-chroot "$MOUNTPOINT" chpasswd

    local groups_to_create="sys network scanner power cups realtime sambashare rfkill lp users video storage kvm optical audio wheel adm falcond"
    for grp in $groups_to_create; do
        arch-chroot "$MOUNTPOINT" groupadd -f "$grp" 2>/dev/null || true
    done

    arch-chroot "$MOUNTPOINT" useradd -m -G sys,network,scanner,power,cups,realtime,sambashare,rfkill,lp,users,video,storage,kvm,optical,audio,wheel,adm,falcond -s /bin/bash "${CONFIG[username]}"
    echo "${CONFIG[username]}:${CONFIG[user_password]}" | arch-chroot "$MOUNTPOINT" chpasswd
    create_user_home_dirs "${CONFIG[username]}"

    sed -i 's/^# %wheel ALL=(ALL:ALL) ALL/%wheel ALL=(ALL:ALL) ALL/' "$MOUNTPOINT/etc/sudoers"
}

install_graphics() {
    local packages=""
    local needs_nvidia_config="no"

    # Base mesa/VM drivers (installed for all configurations).
    # libva-nvidia-driver: VA-API/NVDEC backend — browsers do hardware video
    # decode through VA-API, not VDPAU; works on both the open (Turing+) and
    # 580xx (Maxwell–Volta) branches.
    local base_drivers="mesa autorandr mesa-utils lib32-mesa xf86-video-qxl xf86-video-fbdev lib32-mesa-utils"

    case "${CONFIG[gfx_driver]}" in
        "intel")
            packages="intel-drv $base_drivers"
            ;;
        "amd")
            packages="amd-drv $base_drivers"
            ;;
        "nvidia-turing")
            packages="libvdpau nvidia-utils opencl-nvidia libvdpau-va-gl nvidia-settings nvidia-open-dkms vulkan-icd-loader lib32-nvidia-utils lib32-opencl-nvidia linux-firmware-nvidia libva-nvidia-driver lib32-vulkan-icd-loader $base_drivers"
            needs_nvidia_config="yes"
            ;;
        "nvidia-legacy")
            packages="nvidia-580xx-dkms nvidia-580xx-utils nvidia-580xx-settings opencl-nvidia-580xx lib32-opencl-nvidia-580xx lib32-nvidia-580xx-utils libva-nvidia-driver $base_drivers"
            needs_nvidia_config="yes"
            ;;
        "intel-amd")
            packages="intel-drv amd-drv $base_drivers"
            ;;
        "intel-nvidia-turing")
            packages="intel-drv libvdpau nvidia-utils opencl-nvidia libvdpau-va-gl nvidia-settings nvidia-open-dkms vulkan-icd-loader lib32-nvidia-utils lib32-opencl-nvidia linux-firmware-nvidia libva-nvidia-driver lib32-vulkan-icd-loader $base_drivers"
            needs_nvidia_config="yes"
            ;;
        "intel-nvidia-legacy")
            packages="intel-drv nvidia-580xx-dkms nvidia-580xx-utils nvidia-580xx-settings opencl-nvidia-580xx lib32-opencl-nvidia-580xx lib32-nvidia-580xx-utils libva-nvidia-driver $base_drivers"
            needs_nvidia_config="yes"
            ;;
        "amd-nvidia-turing")
            packages="amd-drv libvdpau nvidia-utils opencl-nvidia libvdpau-va-gl nvidia-settings nvidia-open-dkms vulkan-icd-loader lib32-nvidia-utils lib32-opencl-nvidia linux-firmware-nvidia libva-nvidia-driver lib32-vulkan-icd-loader $base_drivers"
            needs_nvidia_config="yes"
            ;;
        "amd-nvidia-legacy")
            packages="amd-drv nvidia-580xx-dkms nvidia-580xx-utils nvidia-580xx-settings opencl-nvidia-580xx lib32-opencl-nvidia-580xx lib32-nvidia-580xx-utils libva-nvidia-driver $base_drivers"
            needs_nvidia_config="yes"
            ;;
        "vm")
            packages="$base_drivers xorg-server xorg-xinit"
            # Auto-detect VM type and install appropriate guest utilities
            local vm_type=""
            vm_type=$(systemd-detect-virt 2>/dev/null || echo "unknown")
            case "$vm_type" in
                "qemu"|"kvm")
                    packages+=" spice-vdagent qemu-guest-agent"
                    ;;
                "vmware")
                    packages+=" open-vm-tools"
                    ;;
                "oracle")
                    packages+=" virtualbox-guest-utils"
                    ;;
                *)
                    # Install all if we can't detect
                    packages+=" spice-vdagent qemu-guest-agent open-vm-tools virtualbox-guest-utils"
                    ;;
            esac
            ;;
    esac

    if [[ -n "$packages" ]]; then
        # shellcheck disable=SC2086
        arch-chroot "$MOUNTPOINT" pacman -S --noconfirm --needed $packages \
            || show_warning "Some graphics packages failed — system may still work with basic drivers"
    fi

    if [[ "$needs_nvidia_config" == "yes" ]]; then
        sed -i 's/^MODULES=(\(.*\))/MODULES=(\1 nvidia nvidia_modeset nvidia_uvm nvidia_drm)/' "$MOUNTPOINT/etc/mkinitcpio.conf"
        sed -i 's/MODULES=( /MODULES=(/' "$MOUNTPOINT/etc/mkinitcpio.conf"
        if generate_initramfs; then
            # Kernel parameters live in limine.conf now (no /etc/default/grub):
            # stash them where write_limine_conf picks them up, then rewrite it
            # (install_bootloader already ran earlier in the step order).
            echo "nvidia_drm.modeset=1 nvidia_drm.fbdev=1" > "$MOUNTPOINT/etc/limine-cmdline-extra"
            write_limine_conf || show_warning "Could not refresh limine.conf with NVIDIA parameters"
        else
            show_warning "initramfs generation failed after NVIDIA setup — check the driver/initramfs after reboot"
        fi
    fi
}

# Featherlite gaming tuning — tier 1–2 of the CachyOS playbook, no distro
# infra required. Runs only when something was picked under GAMING EXTRAS:
#   - "Proton runtime + overlays": the packages went through
#     install_extra_software; this writes the system half — the
#     game-performance wrapper, gaming sysctls, the NOFILE limits CachyOS
#     ships, and (when zram was selected) a zswap-off oneshot so zram is
#     the only compression layer.
#   - "scx_lavd scheduler": scx_loader config defaulting to CachyOS's
#     gaming scheduler (scx_lavd, Auto mode → --performance flags),
#     enabled only when the unit exists, with a condition drop-in so it
#     no-ops safely on kernels built without sched-ext.
# Everything is best-effort — nothing here aborts the install.
setup_gaming_tuning() {
    if [[ "${CONFIG[wants_gaming_stack]}" != "yes" && "${CONFIG[wants_scx]}" != "yes" ]]; then
        return 0
    fi
    if [[ "${CONFIG[wants_gaming_stack]}" == "yes" ]]; then
        # game-performance wrapper (CachyOS's, trimmed): holds the CPU on
        # the "performance" power profile while the game runs, restores the
        # previous profile on exit. Steam launch option:
        #   game-performance %command%
        mkdir -p "$MOUNTPOINT/usr/local/bin"
        cat > "$MOUNTPOINT/usr/local/bin/game-performance" << 'EOF'
#!/usr/bin/env bash
# game-performance — Featherlite port of CachyOS's wrapper: pin the CPU
# power profile to "performance" while a game runs, restore afterwards.
# Needs power-profiles-daemon; without it, just runs the game as-is.
set -euo pipefail
if ! command -v powerprofilesctl >/dev/null 2>&1; then
    exec "$@"
fi
prev="$(powerprofilesctl get 2>/dev/null || true)"
if ! powerprofilesctl set performance 2>/dev/null; then
    exec "$@"
fi
restore() { powerprofilesctl set "${prev:-balanced}" 2>/dev/null || true; }
trap restore EXIT
"$@"
EOF
        chmod 755 "$MOUNTPOINT/usr/local/bin/game-performance"
        # Latency sysctls (values from CachyOS-Settings; swappiness follows
        # the swap choice — 150 with zram like CachyOS's rule, 60 otherwise).
        local swappiness=60
        [[ "${CONFIG[swap]}" == "zram" ]] && swappiness=150
        cat > "$MOUNTPOINT/etc/sysctl.d/99-featherlite-gaming.conf" << EOF
# Featherlite gaming/latency tuning (from CachyOS-Settings)
vm.swappiness = ${swappiness}
vm.page-cluster = 0
vm.vfs_cache_pressure = 50
vm.dirty_writeback_centisecs = 1500
kernel.nmi_watchdog = 0
kernel.split_lock_mitigate = 0
EOF
        # CachyOS-size NOFILE limits (game servers, emulators, modpacks).
        mkdir -p "$MOUNTPOINT/etc/systemd/system.conf.d" "$MOUNTPOINT/etc/systemd/user.conf.d"
        printf '[Manager]\nDefaultLimitNOFILE=2048:2097152\n' \
            > "$MOUNTPOINT/etc/systemd/system.conf.d/90-featherlite-limits.conf"
        printf '[Manager]\nDefaultLimitNOFILE=1024:1048576\n' \
            > "$MOUNTPOINT/etc/systemd/user.conf.d/90-featherlite-limits.conf"
        # With zram: stop zswap from double-compressing zram pages.
        if [[ "${CONFIG[swap]}" == "zram" ]]; then
            cat > "$MOUNTPOINT/etc/systemd/system/featherlite-zswap-off.service" << 'EOF'
[Unit]
Description=Disable zswap (zram already compresses)
DefaultDependencies=no
After=systemd-remount-fs.service
Before=sysinit.target
ConditionPathExists=/sys/module/zswap
ConditionPathExists=/sys/devices/virtual/block/zram0

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo N > /sys/module/zswap/parameters/enabled'

[Install]
WantedBy=sysinit.target
EOF
            arch-chroot "$MOUNTPOINT" systemctl enable featherlite-zswap-off.service 2>/dev/null \
                || show_warning "Could not enable featherlite-zswap-off.service"
        fi
        # game-performance is useless unless power-profiles-daemon runs.
        if [[ -f "$MOUNTPOINT/usr/lib/systemd/system/power-profiles-daemon.service" ]]; then
            arch-chroot "$MOUNTPOINT" systemctl enable power-profiles-daemon.service 2>/dev/null \
                || show_warning "Could not enable power-profiles-daemon.service"
        fi
    fi
    if [[ "${CONFIG[wants_scx]}" == "yes" ]]; then
        mkdir -p "$MOUNTPOINT/etc/scx_loader"
        cat > "$MOUNTPOINT/etc/scx_loader/config.toml" << 'EOF'
# Featherlite: CachyOS-style sched-ext defaults — scx_lavd in Auto mode.
default_sched = "scx_lavd"
default_mode = "Auto"

[scheds.scx_lavd]
auto_mode = ["--performance"]
EOF
        mkdir -p "$MOUNTPOINT/etc/systemd/system/scx_loader.service.d"
        cat > "$MOUNTPOINT/etc/systemd/system/scx_loader.service.d/featherlite-guard.conf" << 'EOF'
[Unit]
ConditionPathIsDirectory=/sys/kernel/sched_ext
EOF
        # Enable whichever loader unit scx-scheds shipped (the packaging
        # moved between scx_loader.service and the older scx.service).
        if [[ -f "$MOUNTPOINT/usr/lib/systemd/system/scx_loader.service" ]]; then
            arch-chroot "$MOUNTPOINT" systemctl enable scx_loader.service 2>/dev/null \
                || show_warning "Could not enable scx_loader.service"
        elif [[ -f "$MOUNTPOINT/usr/lib/systemd/system/scx.service" ]]; then
            mkdir -p "$MOUNTPOINT/etc/systemd/system/scx.service.d"
            cp "$MOUNTPOINT/etc/systemd/system/scx_loader.service.d/featherlite-guard.conf" \
               "$MOUNTPOINT/etc/systemd/system/scx.service.d/featherlite-guard.conf"
            printf 'SCX_SCHEDULER=scx_lavd\nSCX_FLAGS=--performance\n' > "$MOUNTPOINT/etc/default/scx"
            arch-chroot "$MOUNTPOINT" systemctl enable scx.service 2>/dev/null \
                || show_warning "Could not enable scx.service"
        else
            # Plain Arch's scx-scheds ships only the scheduler binaries —
            # no loader units (verified against scx-scheds 1.1.3-2). Ship
            # our own minimal one instead: scx_lavd, gaming-tuned. The
            # condition keeps it a no-op on kernels without sched-ext.
            cat > "$MOUNTPOINT/etc/systemd/system/featherlite-scx.service" << 'EOF'
[Unit]
Description=Featherlite sched-ext scheduler (scx_lavd)
ConditionPathIsDirectory=/sys/kernel/sched_ext
ConditionPathExists=/usr/bin/scx_lavd

[Service]
Type=simple
ExecStart=/usr/bin/scx_lavd --performance
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
            arch-chroot "$MOUNTPOINT" systemctl enable featherlite-scx.service 2>/dev/null \
                || show_warning "Could not enable featherlite-scx.service"
        fi
    fi
}

setup_swap_system() {
    case "${CONFIG[swap]}" in
        "zram")
            if arch-chroot "$MOUNTPOINT" pacman -S --needed --noconfirm zram-generator; then
                cat > "$MOUNTPOINT/etc/systemd/zram-generator.conf" << EOF
[zram0]
zram-size = ram / 2
compression-algorithm = ${CONFIG[swap_algo]}
EOF
            else
                show_warning "zram-generator failed to install — skipping zram configuration"
            fi
            ;;
        "file")
            if [[ "${CONFIG[filesystem]}" == "btrfs" ]]; then
                arch-chroot "$MOUNTPOINT" truncate -s 0 /swapfile
                arch-chroot "$MOUNTPOINT" chattr +C /swapfile
                arch-chroot "$MOUNTPOINT" fallocate -l 4G /swapfile
            else
                arch-chroot "$MOUNTPOINT" dd if=/dev/zero of=/swapfile bs=1M count=4096 status=progress
            fi
            arch-chroot "$MOUNTPOINT" chmod 600 /swapfile
            arch-chroot "$MOUNTPOINT" mkswap /swapfile
            echo "/swapfile none swap defaults 0 0" >> "$MOUNTPOINT/etc/fstab"
            ;;
        "none")
            ;;
    esac
}


# ────────────────────────────────────────────────────────────────────────────────
# MAIN ENTRY POINT
# ────────────────────────────────────────────────────────────────────────────────

main() {
    check_root
    # Dependencies BEFORE any gum call: show_splash is all gum, and with
    # set -Eeuo pipefail the first missing-gum call is instantly fatal
    # (exit 127 before a single menu renders). check_internet and
    # ensure_dependencies use no gum themselves, so they are safe here.
    if ! command -v gum &>/dev/null; then
        check_internet
        ensure_dependencies
    fi
    if ! command -v gum &>/dev/null; then
        echo "ERROR: 'gum' is required but could not be installed (pacman -S gum) — re-run once it is." >&2
        exit 1
    fi
    show_splash
    check_uefi
    show_main_menu
}

main "$@"
