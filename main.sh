#!/usr/bin/env bash

set -Eeuo pipefail

readonly ZSHRC="/root/.zshrc"
readonly ZSHENV="/root/.zshenv"
readonly OMZ_DIR="/root/.oh-my-zsh"
readonly OMZ_CUSTOM="${OMZ_DIR}/custom"
readonly BLOCK_START="# >>> vps-setup >>>"
readonly BLOCK_END="# <<< vps-setup <<<"
readonly OMZ_PLUGINS="git docker docker-compose zsh-autosuggestions zsh-syntax-highlighting"
readonly AUTH_KEYS="/root/.ssh/authorized_keys"
readonly SSHD_DROPIN="/etc/ssh/sshd_config.d/00-vps-setup.conf"
readonly SYSCTL_DROPIN="/etc/sysctl.d/99-vps-setup.conf"
readonly JOURNALD_DROPIN="/etc/systemd/journald.conf.d/00-vps-setup.conf"
readonly SWAPFILE="/swapfile"
readonly BOOTCALL_INSTALLER="https://raw.githubusercontent.com/realChriss/bootcall/main/install.sh"
readonly BOOTCALL_CONF="/etc/bootcall.conf"
readonly LOGIN_THEMES=(rose frost ember mono)
readonly STOCK_MOTD="00-header 10-help-text 10-uname 50-landscape-sysinfo 50-motd-news 80-livepatch \
88-esm-announce 90-updates-available 91-contract-ua-esm-status 95-hwe-eol 98-reboot-required"

readonly PROTECTED_PKGS="\
openssh-server openssh-client openssh-sftp-server sudo systemd systemd-sysv systemd-resolved \
dbus cloud-init netplan.io ifupdown rsyslog cron apt dpkg bash coreutils util-linux mount \
login passwd e2fsprogs initramfs-tools grub-common grub-pc grub-efi-amd64 grub2-common \
iproute2 iputils-ping ca-certificates curl git zsh unzip tar"

DO_DEBLOAT=true
PROMPT_NAME=""
NEW_KEYS=()
SSH_KEYS_ONLY=false
TZ_NEW=""
INSTALL_BOOTCALL=false
BOOTCALL_TOKEN=""
BOOTCALL_CHAT_ID=""
LOGIN_THEME=""

WARNINGS=()
LOG=""
SPIN_PID=""

if [[ -t 1 && "${TERM:-dumb}" != "dumb" ]]; then
    FANCY=true
    C_RESET=$'\033[0m';        C_B=$'\033[1m';            C_DIM=$'\033[2m'
    C_PINK=$'\033[38;5;211m';  C_MAUVE=$'\033[38;5;141m'; C_CYAN=$'\033[38;5;116m'
    C_MINT=$'\033[38;5;114m';  C_PEACH=$'\033[38;5;216m'; C_ROSE=$'\033[38;5;210m'
    C_GREY=$'\033[38;5;245m'
else
    FANCY=false
    C_RESET=""; C_B=""; C_DIM=""; C_PINK=""; C_MAUVE=""; C_CYAN=""
    C_MINT=""; C_PEACH=""; C_ROSE=""; C_GREY=""
fi

if [[ "${LANG:-}${LC_ALL:-}${LC_CTYPE:-}" == *[Uu][Tt][Ff]* ]]; then
    S_OK="✔"; S_ERR="✖"; S_WARN="▲"; S_SKIP="·"; S_NO="✗"
    S_ARROW="❯"; S_STAR="✦"; S_PIPE="│"; S_TIP="›"
    SPIN=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
    RULE="────────────────────────────────────────"
    BOX_TL="╭"; BOX_TR="╮"; BOX_BL="╰"; BOX_BR="╯"; BOX_H="─"; BOX_V="│"
else
    S_OK="+"; S_ERR="x"; S_WARN="!"; S_SKIP="-"; S_NO="x"
    S_ARROW=">"; S_STAR="*"; S_PIPE="|"; S_TIP=">"
    SPIN=('|' '/' '-' '\')
    RULE="----------------------------------------"
    BOX_TL="+"; BOX_TR="+"; BOX_BL="+"; BOX_BR="+"; BOX_H="-"; BOX_V="|"
fi

journal() {
    [[ -n "$LOG" ]] || return 0
    printf '%s\n' "$*" | sed -E 's/\x1b\[[0-9;?]*[a-zA-Z]//g' >> "$LOG" 2>/dev/null || true
}

step() {
    printf '\n  %s%s%s %s%s%s\n' "$C_MAUVE" "$S_ARROW" "$C_RESET" "$C_B" "$*" "$C_RESET"
    journal "== $*"
}
ok()   { printf '    %s%s%s %s\n' "$C_MINT" "$S_OK" "$C_RESET" "$*"; journal "  ok   $*"; }
skip() { printf '    %s%s %s%s\n' "$C_DIM" "$S_SKIP" "$*" "$C_RESET"; journal "  skip $*"; }
warn() { printf '    %s%s%s %s\n' "$C_PEACH" "$S_WARN" "$C_RESET" "$*"; journal "  warn $*"; WARNINGS+=("$*"); }
bad()  { printf '    %s%s%s %s\n' "$C_ROSE" "$S_ERR" "$C_RESET" "$*"; journal "  FAIL $*"; }
note() { printf '    %s%s%s\n' "$C_DIM" "$*" "$C_RESET"; journal "  .    $*"; }

die() {
    spin_stop
    printf '\n  %s%s  %s%s\n' "$C_ROSE" "$S_ERR" "$*" "$C_RESET" >&2
    [[ -n "$LOG" ]] && printf '  %slog: %s%s\n\n' "$C_DIM" "$LOG" "$C_RESET" >&2
    exit 1
}

on_error() {
    local rc=$1 line=$2
    spin_stop
    printf '\n  %s%s  stopped at line %s (exit %s)%s\n' "$C_ROSE" "$S_ERR" "$line" "$rc" "$C_RESET" >&2
    [[ -n "$LOG" ]] && printf '  %slog: %s%s\n\n' "$C_DIM" "$LOG" "$C_RESET" >&2
    exit "$rc"
}
trap 'on_error $? $LINENO' ERR
trap 'spin_stop; [[ "$FANCY" == true ]] && printf "\033[?25h" || true' EXIT

spin_start() {
    [[ "$FANCY" == true ]] || { printf '    %s%s %s…%s\n' "$C_DIM" "$S_SKIP" "$*" "$C_RESET"; return 0; }
    local msg="$1"
    printf '\033[?25l'
    (
        local i=0
        while :; do
            printf '\r    %s%s%s %s%s%s' "$C_CYAN" "${SPIN[i++ % ${#SPIN[@]}]}" "$C_RESET" "$C_GREY" "$msg" "$C_RESET"
            sleep 0.08
        done
    ) &
    SPIN_PID=$!
}

spin_stop() {
    [[ -n "$SPIN_PID" ]] || return 0
    kill "$SPIN_PID" 2>/dev/null || true
    wait "$SPIN_PID" 2>/dev/null || true
    SPIN_PID=""
    printf '\r\033[2K\033[?25h'
}

fmt_dur() {
    local s=$1
    if (( s < 60 )); then printf '%ds' "$s"; else printf '%dm%02ds' $((s / 60)) $((s % 60)); fi
}

run() {
    local msg="$1"; shift
    local t0=$SECONDS rc=0 out
    out="$(mktemp "${TMPDIR:-/tmp}/vps-setup.XXXXXX")"

    spin_start "$msg"
    "$@" >"$out" 2>&1 </dev/null || rc=$?
    spin_stop

    if [[ -n "$LOG" ]]; then
        { printf '\n----- %s (exit %s) -----\n' "$msg" "$rc"; cat "$out"; } >> "$LOG" 2>/dev/null || true
    fi

    if [[ $rc -eq 0 ]]; then
        printf '    %s%s%s %-44s %s%s%s\n' \
            "$C_MINT" "$S_OK" "$C_RESET" "$msg" "$C_DIM" "$(fmt_dur $((SECONDS - t0)))" "$C_RESET"
        journal "  ok   $msg"
    else
        bad "$msg  (exit $rc)"
        show_why "$out"
    fi

    rm -f "$out"
    return "$rc"
}

show_why() {
    local line
    while IFS= read -r line; do
        printf '      %s%s%s %s%s%s\n' "$C_ROSE" "$S_PIPE" "$C_RESET" "$C_DIM" "$line" "$C_RESET"
        journal "       | $line"
    done < <(
        grep -vE '^[[:space:]]*$' "$1" \
        | grep -viE '^(get:|hit:|ign:|reading |building |selecting |preparing |unpacking |setting up |processing triggers|extracting |\(reading database)' \
        | tail -n 8 || true
    )
}

ask() {
    local prompt="$1" default="$2" reply=""
    if [[ -r /dev/tty ]]; then
        read -r -p "$prompt" reply < /dev/tty || reply=""
    elif [[ -t 0 ]]; then
        read -r -p "$prompt" reply || reply=""
    else
        die "no terminal to ask on — run this script from an interactive shell"
    fi
    printf '%s\n' "${reply:-$default}"
}

confirm() {
    local prompt="$1" default="${2:-y}" hint="Y/n" answer=""
    [[ "${default,,}" == "n" ]] && hint="y/N"
    while true; do
        answer="$(ask "$(printf '    %s%s%s %s %s[%s] %s' \
            "$C_PINK" "$S_TIP" "$C_RESET" "$prompt" "$C_DIM" "$hint" "$C_RESET")" "$default")"
        case "${answer,,}" in
            y|yes) return 0 ;;
            n|no)  return 1 ;;
            *)     printf '      %sy or n, cutie%s\n' "$C_DIM" "$C_RESET" >&2 ;;
        esac
    done
}

valid_hostname() {
    local h="$1" label
    [[ ${#h} -le 253 ]] || return 1
    [[ "$h" != *".."* ]] || return 1
    [[ "$h" =~ ^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$ ]] || return 1
    while IFS= read -r label; do
        [[ ${#label} -ge 1 && ${#label} -le 63 ]] || return 1
    done < <(tr '.' '\n' <<< "$h")
    return 0
}

have_systemd() { [[ -d /run/systemd/system ]]; }

sysd() {
    if have_systemd; then
        systemctl "$@" >/dev/null 2>&1 || true
    fi
    return 0
}

apt_get() {
    DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1 NEEDRESTART_MODE=a \
        apt-get -y -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef "$@"
}

pkg_installed() {
    dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q '^install ok installed$'
}

would_remove() {
    DEBIAN_FRONTEND=noninteractive apt-get -s "$@" 2>/dev/null | awk '/^(Remv|Purg) /{print $2}' || true
}

protected_hits() {
    local p hits=""
    for p in $1; do
        case " $PROTECTED_PKGS " in
            *" $p "*) hits+=" $p"; continue ;;
        esac
        case "$p" in
            linux-image-*|linux-headers-*|linux-generic*|linux-virtual*) hits+=" $p" ;;
        esac
    done
    printf '%s' "$hits"
}

short_list() {
    local -a items=("$@")
    if [[ ${#items[@]} -le 3 ]]; then
        printf '%s' "${items[*]}"
    else
        printf '%s +%d more' "${items[*]:0:3}" $(( ${#items[@]} - 3 ))
    fi
}

purge_if_installed() {
    local pkgs=() p
    for p in "$@"; do
        if pkg_installed "$p"; then pkgs+=("$p"); fi
    done
    if [[ ${#pkgs[@]} -eq 0 ]]; then
        return 0
    fi
    run "purge $(short_list "${pkgs[@]}")" apt_get purge "${pkgs[@]}" \
        || warn "could not purge: ${pkgs[*]}"
}

as_root_home() {
    env HOME=/root USER=root LOGNAME=root SHELL=/bin/bash "$@"
}

detect_distro() {
    [[ $EUID -eq 0 ]] || die "run this as root (sudo -i, then ./main.sh)"
    [[ -r /etc/os-release ]] || die "/etc/os-release not found — unsupported system"

    # shellcheck disable=SC1091
    . /etc/os-release

    DISTRO_ID="${ID:-unknown}"
    DISTRO_NAME="${PRETTY_NAME:-$DISTRO_ID}"

    case "$DISTRO_ID" in
        ubuntu) DOCKER_DISTRO="ubuntu"; IS_UBUNTU=true ;;
        debian) DOCKER_DISTRO="debian"; IS_UBUNTU=false ;;
        *)
            if [[ " ${ID_LIKE:-} " == *" ubuntu "* ]]; then
                DOCKER_DISTRO="ubuntu"; IS_UBUNTU=true
            elif [[ " ${ID_LIKE:-} " == *" debian "* ]]; then
                DOCKER_DISTRO="debian"; IS_UBUNTU=false
            else
                die "unsupported distro '$DISTRO_ID' — this script targets Ubuntu and Debian"
            fi
            ;;
    esac

    DOCKER_CODENAME="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
    [[ -n "$DOCKER_CODENAME" ]] || warn "no release codename found; Docker repo setup may fail"
}

banner() {
    local title="  ${S_STAR}  v p s   s e t u p  ${S_STAR}  " bar
    printf -v bar '%*s' "${#title}" ''
    bar="${bar// /$BOX_H}"

    printf '\n  %s%s%s%s%s\n' "$C_PINK" "$BOX_TL" "$bar" "$BOX_TR" "$C_RESET"
    printf '  %s%s%s%s%s%s%s%s%s\n' \
        "$C_PINK" "$BOX_V" "$C_RESET" "$C_B" "$C_MAUVE" "$title" "$C_RESET" \
        "$C_PINK" "${BOX_V}${C_RESET}"
    printf '  %s%s%s%s%s\n' "$C_PINK" "$BOX_BL" "$bar" "$BOX_BR" "$C_RESET"
    printf '   %s%s %s%s\n' "$C_DIM" "$S_STAR" "$DISTRO_NAME" "$C_RESET"
}

gather_answers() {
    local current answer

    current="$(prompt_name_now)"
    [[ -n "$current" ]] || current="$(real_host)"

    step "a few questions"
    printf '\n'

    while true; do
        answer="$(ask "$(printf '    %s%s%s server name %s[%s] %s' \
            "$C_PINK" "$S_TIP" "$C_RESET" "$C_DIM" "$current" "$C_RESET")" "$current")"
        if valid_hostname "$answer"; then
            PROMPT_NAME="$answer"; break
        else
            printf '      %sletters, digits, hyphens and dots only%s\n' "$C_DIM" "$C_RESET" >&2
        fi
    done

    ask_timezone

    if [[ "$IS_UBUNTU" == true ]]; then
        confirm "kill snap, telemetry and pro ads?" y && DO_DEBLOAT=true || DO_DEBLOAT=false
    else
        DO_DEBLOAT=false
    fi

    ask_login_theme

    confirm "zoxide?" y && INSTALL_ZOXIDE=true || INSTALL_ZOXIDE=false
    confirm "eza (takes over ls)?" y && INSTALL_EZA=true || INSTALL_EZA=false
    confirm "docker + compose?" y && INSTALL_DOCKER=true || INSTALL_DOCKER=false
    confirm "bun?" y && INSTALL_BUN=true || INSTALL_BUN=false
    confirm "btop?" y && INSTALL_BTOP=true || INSTALL_BTOP=false
    confirm "dtop?" y && INSTALL_DTOP=true || INSTALL_DTOP=false
    confirm "fail2ban for ssh?" y && INSTALL_F2B=true || INSTALL_F2B=false

    local have
    have="$(key_count)"
    printf '      %sroot has %s ssh key(s) authorized%s\n' "$C_DIM" "$have" "$C_RESET" >&2
    if confirm "add ssh public keys for root?" "$([[ $have -eq 0 ]] && echo y || echo n)"; then
        collect_keys
    fi
    if (( have + ${#NEW_KEYS[@]} > 0 )); then
        confirm "ssh keys only (turn password login off)?" y && SSH_KEYS_ONLY=true || SSH_KEYS_ONLY=false
    else
        SSH_KEYS_ONLY=false
        printf '      %sno keys, so ssh password login stays on%s\n' "$C_DIM" "$C_RESET" >&2
    fi

    ask_bootcall

    step "the plan"
    printf '\n'
    plan_row true "full system upgrade"
    plan_row true "kernel tweaks (ping, udp buffers, overcommit, swappiness)"
    plan_row true "2 GB swap file (unless swap exists)"
    plan_row true "journal capped at 200 MB"
    plan_row "$DO_DEBLOAT" "snap, telemetry & pro ads out"
    plan_row "$([[ -n "$LOGIN_THEME" ]] && echo true || echo false)" "custom login screen${LOGIN_THEME:+, $LOGIN_THEME theme}"
    plan_row true "zsh + oh my zsh + plugins"
    plan_row "$INSTALL_ZOXIDE" "zoxide"
    plan_row "$INSTALL_EZA" "eza (aliased over ls, dotfiles shown)"
    plan_row "$INSTALL_DOCKER" "docker + compose"
    plan_row "$INSTALL_BUN" "bun"
    plan_row "$INSTALL_BTOP" "btop"
    plan_row "$INSTALL_DTOP" "dtop"
    plan_row "$INSTALL_F2B" "fail2ban guarding ssh"
    plan_row "$INSTALL_BOOTCALL" "bootcall telegram ping on boot${BOOTCALL_CHAT_ID:+ (chat $BOOTCALL_CHAT_ID)}"
    plan_row "$([[ ${#NEW_KEYS[@]} -gt 0 ]] && echo true || echo false)" "add ${#NEW_KEYS[@]} ssh key(s) for root"
    plan_row "$SSH_KEYS_ONLY" "ssh keys only, password login off"
    plan_row true "server name $C_B$PROMPT_NAME$C_RESET (prompt${LOGIN_THEME:+ + login screen})"
    plan_row "$([[ -n "$TZ_NEW" ]] && echo true || echo false)" "timezone ${TZ_NEW:-unchanged}"
    printf '\n'

    confirm "let's go?" y || { printf '\n    %suntouched. bye ♡%s\n\n' "$C_DIM" "$C_RESET"; exit 0; }
}

plan_row() {
    if [[ "$1" == true ]]; then
        printf '    %s%s%s %s\n' "$C_MINT" "$S_OK" "$C_RESET" "$2"
    else
        printf '    %s%s %s%s\n' "$C_DIM" "$S_NO" "$2" "$C_RESET"
    fi
}

real_host() { hostname 2>/dev/null || cat /etc/hostname 2>/dev/null || echo localhost; }

prompt_name_now() {
    [[ -f "$ZSHENV" ]] || return 0
    sed -n "s/^HOST='\(.*\)'$/\1/p" "$ZSHENV" 2>/dev/null | tail -n1
}

set_prompt_name() {
    step "server name"
    if [[ -f "$ZSHENV" ]]; then sed -i "/^HOST='.*'$/d" "$ZSHENV"; fi
    if [[ "$PROMPT_NAME" != "$(real_host)" ]]; then
        printf "HOST='%s'\n" "$PROMPT_NAME" >> "$ZSHENV"
    fi
    ok "server name $C_B$PROMPT_NAME$C_RESET in the prompt${LOGIN_THEME:+ and login screen}"
}

valid_tz() {
    local tz="$1"
    [[ -n "$tz" && ${#tz} -le 64 ]] || return 1
    [[ "$tz" =~ ^[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*$ ]] || return 1
    if [[ -d /usr/share/zoneinfo ]]; then
        [[ -f "/usr/share/zoneinfo/$tz" ]] || return 1
    fi
    return 0
}

fetch() {
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --max-time 4 "$1" 2>/dev/null
    elif command -v wget >/dev/null 2>&1; then
        wget -qO- -T 4 "$1" 2>/dev/null
    else
        return 1
    fi
}

ssh_client_ip() {
    local v="${SSH_CONNECTION:-${SSH_CLIENT:-}}" pid=$$ ppid i
    if [[ -z "$v" ]]; then
        for i in $(seq 1 30); do
            v="$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | sed -n 's/^SSH_CONNECTION=//p' | head -n1 || true)"
            [[ -z "$v" ]] || break
            ppid="$(awk '/^PPid:/ {print $2}' "/proc/$pid/status" 2>/dev/null || true)"
            [[ -n "$ppid" && "$ppid" -gt 1 ]] || break
            pid="$ppid"
        done
    fi
    if [[ -z "$v" ]]; then
        v="$(who -m 2>/dev/null | sed -n 's/.*(\([^)]*\)).*/\1/p' | head -n1 || true)"
    fi
    v="${v%% *}"
    v="${v#::ffff:}"
    v="${v%%\%*}"
    [[ "$v" =~ ^[0-9.]+$ || "$v" =~ ^[0-9A-Fa-f:]+$ ]] || return 0
    printf '%s' "$v"
}

is_public_ip() {
    local ip="${1,,}"
    [[ -n "$ip" ]] || return 1
    case "$ip" in
        10.*|127.*|0.*|169.254.*|192.168.*) return 1 ;;
        172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 1 ;;
        100.6[4-9].*|100.[7-9][0-9].*|100.1[01][0-9].*|100.12[0-7].*) return 1 ;;
        ::1|fe80:*|fc*|fd*) return 1 ;;
    esac
    return 0
}

geo_tz() {
    local ip="$1" url tz
    for url in \
        "https://ipinfo.io/${ip:+$ip/}timezone" \
        "https://ipapi.co/${ip:+$ip/}timezone/" \
        "http://ip-api.com/line/${ip}?fields=timezone"; do
        tz="$(fetch "$url" | head -n1 | tr -d '[:space:]' || true)"
        if valid_tz "$tz"; then printf '%s' "$tz"; return 0; fi
    done
    return 0
}

guess_tz() {
    local ip tz=""
    ip="$(ssh_client_ip)"
    if is_public_ip "$ip"; then tz="$(geo_tz "$ip")"; fi
    [[ -n "$tz" ]] || tz="$(geo_tz "")"
    printf '%s' "$tz"
}

ask_timezone() {
    local guess
    spin_start "finding your timezone"
    guess="$(guess_tz)"
    spin_stop
    [[ -n "$guess" ]] || return 0
    if confirm "set timezone to $C_B$guess$C_RESET?" y; then TZ_NEW="$guess"; fi
}

set_timezone() {
    step "timezone"
    if [[ -z "$TZ_NEW" ]]; then
        skip "skipped"; return 0
    fi

    if ! pkg_installed tzdata; then
        run "tzdata" apt_get install tzdata || { warn "tzdata missing, timezone unchanged"; return 0; }
    fi
    if [[ ! -f "/usr/share/zoneinfo/$TZ_NEW" ]]; then
        warn "no zoneinfo for $TZ_NEW, timezone unchanged"; return 0
    fi

    if ! { have_systemd && timedatectl set-timezone "$TZ_NEW" >/dev/null 2>&1; }; then
        ln -sf "/usr/share/zoneinfo/$TZ_NEW" /etc/localtime \
            || { warn "could not set the timezone — run: timedatectl set-timezone $TZ_NEW"; return 0; }
    fi
    printf '%s\n' "$TZ_NEW" > /etc/timezone

    sysd try-restart cron.service
    sysd try-restart rsyslog.service
    ok "$TZ_NEW, clock reads $(date '+%H:%M %Z')"
}

key_count() {
    { ssh-keygen -l -f "$AUTH_KEYS" 2>/dev/null || true; } | wc -l
}

collect_keys() {
    local line fp
    printf '      %spaste one public key per line, empty line when done%s\n' "$C_DIM" "$C_RESET" >&2
    while true; do
        line="$(ask "$(printf '      %s%s%s ' "$C_PINK" "$S_TIP" "$C_RESET")" "")"
        line="${line//$'\r'/}"
        [[ -n "${line// /}" ]] || break
        if fp="$(ssh-keygen -l -f - <<< "$line" 2>/dev/null)"; then
            NEW_KEYS+=("$line")
            printf '        %s%s%s %s\n' "$C_MINT" "$S_OK" "$C_RESET" "$fp" >&2
        else
            printf '        %snot a public key — want: ssh-ed25519 AAAA… comment%s\n' "$C_DIM" "$C_RESET" >&2
        fi
    done
}

add_keys() {
    local k fp have added=0
    if [[ ${#NEW_KEYS[@]} -eq 0 ]]; then
        skip "no new keys ($(key_count) authorized)"; return 0
    fi
    install -d -m 700 /root/.ssh
    touch "$AUTH_KEYS"
    chmod 600 "$AUTH_KEYS"
    if [[ -s "$AUTH_KEYS" && -n "$(tail -c1 "$AUTH_KEYS")" ]]; then printf '\n' >> "$AUTH_KEYS"; fi

    have="$({ ssh-keygen -l -f "$AUTH_KEYS" 2>/dev/null || true; } | awk '{print $2}')"
    for k in "${NEW_KEYS[@]}"; do
        fp="$(ssh-keygen -l -f - <<< "$k" | awk '{print $2}')"
        if grep -qxF "$fp" <<< "$have"; then continue; fi
        printf '%s\n' "$k" >> "$AUTH_KEYS"
        have+=$'\n'"$fp"
        added=$((added + 1))
    done
    ok "$added key(s) added, $(key_count) authorized for root"
}

harden_sshd() {
    local cfg=/etc/ssh/sshd_config eff
    if ! command -v sshd >/dev/null 2>&1; then
        warn "sshd not found — ssh config untouched"; return 0
    fi
    grep -qiE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' "$cfg" \
        || sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' "$cfg"
    mkdir -p /etc/ssh/sshd_config.d /run/sshd

    {
        printf 'X11Forwarding no\nLoginGraceTime 30\n'
        if [[ "$SSH_KEYS_ONLY" == true ]]; then
            printf 'PubkeyAuthentication yes\nPasswordAuthentication no\n'
            printf 'KbdInteractiveAuthentication no\nPermitRootLogin prohibit-password\n'
        fi
    } > "$SSHD_DROPIN"

    if ! sshd -t >/dev/null 2>&1; then
        rm -f "$SSHD_DROPIN"
        warn "sshd rejected the new config, ssh left as it was: $(sshd -t 2>&1 | head -n1)"
        return 0
    fi
    if have_systemd; then
        systemctl reload ssh.service >/dev/null 2>&1 || systemctl reload sshd.service >/dev/null 2>&1 || true
    fi
    ok "x11 forwarding off, 30s to finish logging in"

    [[ "$SSH_KEYS_ONLY" == true ]] || return 0
    eff="$(sshd -T 2>/dev/null || true)"
    if grep -qx 'passwordauthentication no' <<< "$eff"; then
        ok "password login off, keys only"
        note "keep this session open and test a fresh ssh login before closing it"
    else
        warn "something still turns passwords on — check: sshd -T | grep -i password"
    fi
}

setup_ssh() {
    step "ssh"
    add_keys
    harden_sshd
}

tune_sysctl() {
    step "kernel tweaks"
    cat > "$SYSCTL_DROPIN" <<'EOF'
net.ipv4.ping_group_range = 1 65535
net.core.rmem_max = 8388608
net.core.wmem_max = 8388608
vm.overcommit_memory = 1
vm.swappiness = 10
EOF

    local failed
    failed="$(sysctl -p "$SYSCTL_DROPIN" 2>&1 >/dev/null || true)"
    if [[ -z "$failed" ]]; then
        ok "unprivileged ping, 8 MB socket buffers, overcommit on, swappiness 10"
    else
        warn "some kernel settings were refused: $(head -n1 <<< "$failed")"
    fi
}

setup_swap() {
    step "swap"
    if [[ -n "$(swapon --show --noheadings 2>/dev/null || true)" ]]; then
        skip "swap already active ($(free -h | awk '/^Swap:/ {print $2}'))"
        return 0
    fi

    local avail_kb
    avail_kb="$(df -Pk / | awk 'NR==2 {print $4}')"
    if (( avail_kb < 4 * 1024 * 1024 )); then
        warn "less than 4 GB free on / — no swap file created"
        return 0
    fi

    local existed=false
    [[ -e "$SWAPFILE" ]] && existed=true

    if ! { fallocate -l 2G "$SWAPFILE" 2>/dev/null || dd if=/dev/zero of="$SWAPFILE" bs=1M count=2048 status=none; } \
        || ! chmod 600 "$SWAPFILE" \
        || ! mkswap "$SWAPFILE" >/dev/null 2>&1 \
        || ! swapon "$SWAPFILE" 2>/dev/null; then
        swapoff "$SWAPFILE" 2>/dev/null || true
        [[ "$existed" == true ]] || rm -f "$SWAPFILE"
        warn "could not create a swap file — this vps type may not allow swap"
        return 0
    fi

    grep -qE "^${SWAPFILE}[[:space:]]" /etc/fstab || printf '%s none swap sw 0 0\n' "$SWAPFILE" >> /etc/fstab
    ok "2 GB swap at $SWAPFILE, only used under memory pressure"
}

tune_journald() {
    step "journal"
    mkdir -p "${JOURNALD_DROPIN%/*}"
    cat > "$JOURNALD_DROPIN" <<'EOF'
[Journal]
SystemMaxUse=200M
EOF
    sysd restart systemd-journald.service
    ok "journal capped at 200 MB"
}

install_fail2ban() {
    if [[ "$INSTALL_F2B" != true ]]; then
        step "fail2ban"; skip "skipped"; return 0
    fi
    step "fail2ban"

    run "fail2ban" apt_get install fail2ban python3-systemd \
        || { warn "fail2ban could not be installed"; return 0; }

    cat > /etc/fail2ban/jail.d/vps-setup.local <<'EOF'
[DEFAULT]
bantime = 1h
bantime.increment = true
findtime = 10m
maxretry = 5

[sshd]
enabled = true
backend = systemd
EOF

    sysd enable fail2ban.service
    sysd restart fail2ban.service
    local i up=false
    for i in 1 2 3 4 5 6 7 8 9 10; do
        if fail2ban-client status sshd >/dev/null 2>&1; then up=true; break; fi
        sleep 1
    done
    if [[ "$up" == true ]]; then
        ok "watching ssh: 5 misses in 10m = 1h ban, doubling for repeat offenders"
    else
        warn "fail2ban is not watching ssh — check: systemctl status fail2ban"
    fi
}

valid_bot_token() { [[ "$1" =~ ^[0-9]{5,}:[A-Za-z0-9_-]{20,}$ ]]; }
valid_chat_id()   { [[ "$1" =~ ^-?[0-9]{1,20}$ || "$1" =~ ^@[A-Za-z0-9_]{5,32}$ ]]; }

ask_bootcall() {
    local label="bootcall?" default=y t c
    if [[ -f "$BOOTCALL_CONF" ]]; then
        label="bootcall is already set up — reinstall with a new token and chat id?"
        default=n
    fi
    confirm "$label" "$default" || return 0

    while true; do
        t="$(ask "$(printf '      %s%s%s bot token ' "$C_PINK" "$S_TIP" "$C_RESET")" "")"
        t="${t//[[:space:]]/}"
        if [[ -z "$t" ]]; then
            printf '      %sno token, bootcall skipped%s\n' "$C_DIM" "$C_RESET" >&2; return 0
        fi
        valid_bot_token "$t" && break
        printf '        %snot a bot token — want: 123456789:AAH…%s\n' "$C_DIM" "$C_RESET" >&2
    done

    while true; do
        c="$(ask "$(printf '      %s%s%s chat id ' "$C_PINK" "$S_TIP" "$C_RESET")" "")"
        c="${c//[[:space:]]/}"
        if [[ -z "$c" ]]; then
            printf '      %sno chat id, bootcall skipped%s\n' "$C_DIM" "$C_RESET" >&2; return 0
        fi
        valid_chat_id "$c" && break
        printf '        %snot a chat id — want a number like 123456789 (or -100… for groups)%s\n' "$C_DIM" "$C_RESET" >&2
    done

    BOOTCALL_TOKEN="$t"
    BOOTCALL_CHAT_ID="$c"
    INSTALL_BOOTCALL=true
}

bootcall_install() {
    local tmp rc=0
    tmp="$(mktemp)"
    curl -fsSL "$BOOTCALL_INSTALLER" -o "$tmp" || { rm -f "$tmp"; return 1; }
    bash "$tmp" --token "$BOOTCALL_TOKEN" --chat-id "$BOOTCALL_CHAT_ID" || rc=$?
    rm -f "$tmp"
    return "$rc"
}

install_bootcall() {
    if [[ "$INSTALL_BOOTCALL" != true ]]; then
        step "bootcall"; skip "skipped"; return 0
    fi
    step "bootcall"

    if ! have_systemd; then
        warn "bootcall needs systemd, which is not running here — skipped"; return 0
    fi

    if run "bootcall (args installer)" bootcall_install; then
        ok "bootcall $(tr -d '[:space:]' < /opt/bootcall/VERSION 2>/dev/null || true) pings chat $BOOTCALL_CHAT_ID on every boot"
        if run "sending a test message" systemctl start bootcall.service; then
            note "check telegram — if nothing arrived, send /start to your bot and run: systemctl start bootcall"
        else
            warn "bootcall test message failed — check token and chat id in $BOOTCALL_CONF"
        fi
    else
        warn "bootcall could not be installed — retry later from https://github.com/realChriss/bootcall"
    fi
    BOOTCALL_TOKEN=""
}

update_system() {
    step "system"
    run "refreshing package lists" apt_get update \
        || die "apt could not reach the archives — check DNS and networking"
    run "upgrading everything (slow part)" apt_get dist-upgrade \
        || die "dist-upgrade failed"
    run "base packages (curl, git, zsh, unzip…)" apt_get install ca-certificates curl gnupg git zsh unzip tar \
        || die "could not install the base packages"
}

protect_core_packages() {
    local keep=(
        openssh-server openssh-client openssh-sftp-server sudo cloud-init netplan.io ifupdown
        systemd systemd-sysv systemd-resolved dbus rsyslog cron ufw unattended-upgrades
        ubuntu-release-upgrader-core
        ca-certificates curl wget gnupg git zsh unzip tar less nano vim-tiny
        iproute2 iputils-ping net-tools initramfs-tools e2fsprogs
        linux-generic linux-image-generic linux-image-virtual linux-virtual
        grub-pc grub-efi-amd64 grub2-common software-properties-common
    )
    local present=() p
    for p in "${keep[@]}"; do
        if pkg_installed "$p"; then present+=("$p"); fi
    done
    if [[ ${#present[@]} -gt 0 ]]; then
        apt-mark manual "${present[@]}" >/dev/null 2>&1 || true
        ok "${#present[@]} core packages pinned so nothing eats them"
    fi
}

snap_purge_all() {
    local pass snaps=() name
    command -v snap >/dev/null 2>&1 || return 0
    for pass in 1 2 3; do
        mapfile -t snaps < <(snap list 2>/dev/null | awk 'NR>1 {print $1}' || true)
        [[ ${#snaps[@]} -gt 0 ]] || break
        for name in "${snaps[@]}"; do
            case "$name" in core*|snapd|bare) continue ;; esac
            timeout 180 snap remove --purge "$name" || true
        done
        for name in "${snaps[@]}"; do
            case "$name" in
                core*|snapd|bare) timeout 180 snap remove --purge "$name" || true ;;
            esac
        done
    done
    return 0
}

remove_snap() {
    if command -v snap >/dev/null 2>&1; then
        run "yeeting every installed snap" snap_purge_all || warn "some snaps refused to go"
    fi

    sysd disable --now snapd.service
    sysd disable --now snapd.socket
    sysd disable --now snapd.seeded.service
    sysd disable --now snapd.snap-repair.timer

    purge_if_installed snapd
    apt-mark hold snapd >/dev/null 2>&1 || true

    cat > /etc/apt/preferences.d/no-snap.pref <<'EOF'
Package: snapd
Pin: release a=*
Pin-Priority: -10
EOF

    rm -rf /snap /var/snap /var/lib/snapd /var/cache/snapd /root/snap
    ok "snap purged, held and pinned at -10"
    note "lxd and other snap-backed packages will refuse to install now"
}

remove_telemetry() {
    purge_if_installed popularity-contest ubuntu-report apport apport-symptoms whoopsie
    if [[ -f /etc/default/apport ]]; then
        sed -i 's/^enabled=.*/enabled=0/' /etc/default/apport
    fi
    sysd disable --now apport.service
    sysd disable --now whoopsie.service
    purge_if_installed landscape-client
    ok "crash reporting, popcon and landscape client gone"
}

hide_motd_ads() {
    local f
    if [[ -f /etc/default/motd-news ]]; then
        sed -i 's/^ENABLED=.*/ENABLED=0/' /etc/default/motd-news
    fi
    sysd disable --now motd-news.timer
    sysd disable --now motd-news.service
    # pro, livepatch and landscape plugs; the rest of the stock login screen stays
    for f in 10-help-text 50-motd-news 80-livepatch 88-esm-announce 91-contract-ua-esm-status; do
        if [[ -f "/etc/update-motd.d/$f" ]]; then chmod -x "/etc/update-motd.d/$f" || true; fi
    done
    ok "login screen ads off"
}

welcome_script() {
    cat <<'EOF'
#!/bin/sh
# login screen from vps-setup — themes: rose frost ember mono
theme=${VPS_MOTD_THEME:-__THEME__}
name=$(sed -n "s/^HOST='\(.*\)'$/\1/p" /root/.zshenv 2>/dev/null | tail -n1)
[ -n "$name" ] || name=$(hostname)
. /etc/os-release

read -r load _ < /proc/loadavg
read -r up _ < /proc/uptime
up=${up%.*}
disk=$(df -Pk / | awk 'NR == 2 { print $3, $3 + $4 }')
ip=$(hostname -I 2>/dev/null | cut -d' ' -f1)

awk -v theme="$theme" -v name="$name" -v os="$PRETTY_NAME" \
    -v loadavg="$load" -v cpus="$(getconf _NPROCESSORS_ONLN)" \
    -v up="$up" -v disk="$disk" -v ip="$ip" '
function rep(s, n,   o) { o = ""; while (n-- > 0) o = o s; return o }
function h(k) { return k >= 1048576 ? sprintf("%.1fG", k / 1048576) : sprintf("%dM", k / 1024) }
function pct(used, all) { return all > 0 ? used * 100 / all : 0 }
function c(n) { return E "[38;5;" n "m" }
function tone(p) { return p >= 85 ? BAD : p >= 60 ? WARN : OK }
function bar(p,   n) {
    n = int(p * BW / 100 + 0.5); if (n > BW) n = BW
    return tone(p) rep(FULL, n) R EMPTYC rep(EMPTY, BW - n) R "  "
}
function meter(label, p, detail) {
    printf "%s%s%-7s%s %s%s%3d%%%s  %s%s%s\n", IND, LABC, label, R, (BW > 0 ? bar(p) : ""), tone(p), p, R, DIM, detail, R
}
function usage(label, used, all) { meter(label, pct(used, all), h(used) " / " h(all)) }

function rose(   P, L, I, il, w) {
    P = c(211)
    L = length("welcome to " name); I = length(ip); il = length(os " . up " upt)
    w = L + (I > 0 ? I + 2 : 0) + 7; if (il + 7 > w) w = il + 7; if (w < 46) w = 46
    printf "\n  %s╭%s╮%s\n", P, rep("─", w), R
    printf "  %s│%s  %s✦%s  %swelcome to%s %s%s%s%s%s%s%s  %s│%s\n", P, R, c(141), R, LABC, R, B P, name, R, rep(" ", w - L - I - 7), DIM, ip, R, P, R
    printf "  %s│%s     %s%s · up %s%s%s%s│%s\n", P, R, DIM, os, upt, R, rep(" ", w - il - 5), P, R
    printf "  %s╰%s╯%s\n", P, rep("─", w), R
}
function frost(   A, pad) {
    A = c(110); OK = c(116); WARN = c(222); BAD = c(210)
    FULL = "▰"; EMPTY = "▱"; EMPTYC = c(238); BW = 12; LABC = c(246)
    pad = 40 - length(name) - length(ip); if (pad < 2) pad = 2
    printf "\n  %s▍%s %s%s%s%s%s%s\n", A, R, B c(255), name, R, rep(" ", pad), DIM ip, R
    printf "  %s▍%s %s%s · up %s%s\n\n", A, R, LABC, os, upt, R
}
function ember(   F, pad) {
    F = c(173); OK = c(150); WARN = c(215); BAD = c(203)
    FULL = EMPTY = "●"; EMPTYC = c(238); BW = 10; LABC = c(180); IND = "     "
    pad = 40 - length(name); if (pad < 4) pad = 4
    printf "\n  %s──%s %s%s%s %s%s%s\n", F, R, B c(223), name, R, F, rep("─", pad), R
    printf "     %s%s · up %s%s%s\n\n", DIM, os, upt, (ip != "" ? " · " ip : ""), R
}
function mono() {
    OK = WARN = ""; BAD = B; BW = 0; LABC = DIM; IND = "  "
    printf "\n  %s%s%s  %s%s · up %s%s%s\n\n", B, name, R, DIM, os, upt, (ip != "" ? " · " ip : ""), R
}

/^MemTotal:/     { mt = $2 }
/^MemAvailable:/ { ma = $2 }
/^SwapTotal:/    { st = $2 }
/^SwapFree:/     { sf = $2 }
END {
    E = sprintf("%c", 27); R = E "[0m"; B = E "[1m"; DIM = E "[2m"
    d = int(up / 86400); hr = int(up % 86400 / 3600); m = int(up % 3600 / 60)
    upt = d > 0 ? d "d " hr "h" : hr > 0 ? hr "h " m "m" : m "m"

    # rose look by default, each theme overrides what it changes
    OK = c(114); WARN = c(216); BAD = c(210); LABC = c(245); IND = "    "
    FULL = EMPTY = "━"; EMPTYC = DIM; BW = 16
    if (theme == "frost") frost(); else if (theme == "ember") ember(); else if (theme == "mono") mono(); else rose()

    meter("cpu", pct(loadavg, cpus), cpus " cores")
    usage("memory", mt - ma, mt)
    split(disk, dk, " "); usage("disk", dk[1], dk[2])
    if (st > 0) usage("swap", st - sf, st)
    print ""
}' /proc/meminfo

exit 0
EOF
}

pick_theme_keys() {
    local n=${#LOGIN_THEMES[@]} i=0 lines=0 key rest frame t previews=()
    for t in "${LOGIN_THEMES[@]}"; do
        previews+=("$(welcome_script | VPS_MOTD_THEME="$t" sh 2>/dev/null || true)")
    done

    printf '\033[?25l'
    while true; do
        if (( lines > 0 )); then printf '\033[%dA\033[J' "$lines"; fi
        frame="$(printf '\n    %s‹%s %s%s%s %s›%s  %s%d/%d%s\n%s\n\n    %s← → to switch, enter to pick%s' \
            "$C_DIM" "$C_RESET" "$C_B$C_PINK" "${LOGIN_THEMES[i]}" "$C_RESET" "$C_DIM" "$C_RESET" \
            "$C_DIM" $((i + 1)) "$n" "$C_RESET" "${previews[i]}" "$C_DIM" "$C_RESET")"
        printf '%s\n' "$frame"
        lines=$(printf '%s\n' "$frame" | wc -l)

        IFS= read -rsn1 key < /dev/tty || key=""
        if [[ "$key" == $'\e' ]]; then
            IFS= read -rsn2 -t 0.1 rest < /dev/tty || rest=""
            key+="$rest"
        fi
        case "$key" in
            $'\e[C'|$'\eOC'|l|d) i=$(( (i + 1) % n )) ;;
            $'\e[D'|$'\eOD'|h|a) i=$(( (i + n - 1) % n )) ;;
            '') break ;;
        esac
    done
    printf '\033[%dA\033[J\033[?25h' "$lines"

    LOGIN_THEME="${LOGIN_THEMES[i]}"
    printf '    %s%s%s theme %s%s%s\n' "$C_PINK" "$S_TIP" "$C_RESET" "$C_B" "$LOGIN_THEME" "$C_RESET"
}

pick_theme_list() {
    local t i=0 pick
    for t in "${LOGIN_THEMES[@]}"; do
        i=$((i + 1))
        printf '\n      %s%d%s %s%s%s' "$C_PINK" "$i" "$C_RESET" "$C_B" "$t" "$C_RESET"
        welcome_script | VPS_MOTD_THEME="$t" sh || true
    done
    while true; do
        pick="$(ask "$(printf '    %s%s%s theme %s[1-%d, default 1] %s' \
            "$C_PINK" "$S_TIP" "$C_RESET" "$C_DIM" "$i" "$C_RESET")" 1)"
        if [[ "$pick" =~ ^[0-9]+$ ]] && (( pick >= 1 && pick <= i )); then
            LOGIN_THEME="${LOGIN_THEMES[pick - 1]}"; return 0
        fi
        printf '      %sa number from 1 to %d%s\n' "$C_DIM" "$i" "$C_RESET" >&2
    done
}

ask_login_theme() {
    confirm "custom login screen? (no keeps the default one)" y || return 0
    if [[ "$FANCY" == true && -r /dev/tty ]]; then pick_theme_keys; else pick_theme_list; fi
}

setup_login_screen() {
    local f d=/etc/update-motd.d
    step "login screen"
    if [[ ! -d "$d" ]]; then
        warn "no $d here — login screen untouched"; return 0
    fi

    if [[ -z "$LOGIN_THEME" ]]; then
        if [[ ! -f "$d/00-vps-welcome" ]]; then
            skip "default kept"; return 0
        fi
        rm -f "$d/00-vps-welcome" "$d/90-vps-updates" /etc/apt/apt.conf.d/99vps-updates-count /var/cache/vps-updates-count
        for f in $STOCK_MOTD; do
            if [[ -f "$d/$f" ]]; then chmod +x "$d/$f" || true; fi
        done
        ok "custom login screen removed, the default one is back"
        return 0
    fi

    for f in $STOCK_MOTD; do
        if [[ -f "$d/$f" ]]; then chmod -x "$d/$f" || true; fi
    done
    if [[ -f "$d/91-release-upgrade" ]]; then
        chmod +x "$d/91-release-upgrade" || true
    fi

    welcome_script | sed "s/__THEME__/$LOGIN_THEME/" > "$d/00-vps-welcome"
    chmod +x "$d/00-vps-welcome"

    # count pending updates after apt runs, not at login: apt-get -s takes seconds on a cold cache
    local count_cmd="apt-get -s -o Debug::NoLocking=1 dist-upgrade 2>/dev/null | grep -c '^Inst ' > /var/cache/vps-updates-count || true"
    printf 'APT::Update::Post-Invoke-Success { "%s"; };\nDPkg::Post-Invoke { "%s"; };\n' \
        "$count_cmd" "$count_cmd" > /etc/apt/apt.conf.d/99vps-updates-count
    sh -c "$count_cmd"

    cat > "$d/90-vps-updates" <<'EOF'
#!/bin/sh
n=$(cat /var/cache/vps-updates-count 2>/dev/null)
[ "${n:-0}" -gt 0 ] && printf '\n%s update(s) can be applied: apt upgrade\n' "$n"
[ -f /var/run/reboot-required ] && printf '\n*** System restart required ***\n'
exit 0
EOF
    chmod +x "$d/90-vps-updates"
    ok "$LOGIN_THEME theme with live stats, pending updates and reboot notice"
    note "switch later: change theme= in $d/00-vps-welcome (rose frost ember mono)"
}

remove_ubuntu_pro() {
    local candidates=(ubuntu-advantage-tools ubuntu-pro-client ubuntu-advantage-desktop-daemon ubuntu-pro-auto-attach)
    local present=() p removals bad

    for p in "${candidates[@]}"; do
        if pkg_installed "$p"; then present+=("$p"); fi
    done
    if [[ ${#present[@]} -eq 0 ]]; then
        skip "ubuntu pro client not installed"
        return 0
    fi

    if command -v pro >/dev/null 2>&1; then
        pro config set apt_news=false >/dev/null 2>&1 || true
    fi

    removals="$(would_remove purge "${present[@]}")"
    bad="$(protected_hits "$removals")"
    if [[ -n "$bad" ]]; then
        warn "left ubuntu pro alone — removing it would also take:$bad"
        return 0
    fi

    purge_if_installed "${present[@]}"
    rm -f /etc/apt/apt.conf.d/20apt-esm-hook.conf
    ok "ubuntu pro / esm ads removed"
}

debloat() {
    if [[ "$IS_UBUNTU" != true ]]; then
        step "de-bloat"; skip "not ubuntu, nothing to do"; return 0
    fi
    if [[ "$DO_DEBLOAT" != true ]]; then
        step "de-bloat"; skip "skipped"; return 0
    fi

    step "taking out the trash"
    protect_core_packages
    remove_snap
    remove_telemetry
    hide_motd_ads
    remove_ubuntu_pro
}

omz_install() {
    local tmp rc=0
    tmp="$(mktemp)"
    curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh -o "$tmp" \
        || { rm -f "$tmp"; return 1; }
    env HOME=/root USER=root LOGNAME=root SHELL=/bin/bash RUNZSH=no CHSH=no KEEP_ZSHRC=no \
        sh "$tmp" --unattended || rc=$?
    rm -f "$tmp"
    return "$rc"
}

install_omz() {
    step "zsh dressing room"

    if [[ -d "$OMZ_DIR" ]]; then
        skip "oh my zsh already here"
    else
        run "oh my zsh" omz_install || die "oh my zsh install failed"
    fi
    [[ -f "$ZSHRC" ]] || die "oh my zsh did not create $ZSHRC"

    local name url
    mkdir -p "$OMZ_CUSTOM/plugins"
    for name in zsh-autosuggestions zsh-syntax-highlighting; do
        url="https://github.com/zsh-users/${name}.git"
        if [[ -d "$OMZ_CUSTOM/plugins/$name/.git" ]]; then
            run "updating $name" git -C "$OMZ_CUSTOM/plugins/$name" pull --ff-only \
                || warn "could not update $name"
        else
            run "plugin $name" git clone --depth=1 "$url" "$OMZ_CUSTOM/plugins/$name" \
                || warn "could not install $name"
        fi
    done

    if grep -qE '^[[:space:]]*plugins=\(' "$ZSHRC"; then
        sed -i -E "s|^[[:space:]]*plugins=\(.*\)[[:space:]]*$|plugins=($OMZ_PLUGINS)|" "$ZSHRC"
    else
        printf 'plugins=(%s)\n' "$OMZ_PLUGINS" >> "$ZSHRC"
    fi
    if grep -qE "^plugins=\(${OMZ_PLUGINS// /[[:space:]]}\)$" "$ZSHRC"; then
        ok "plugins wired up"
    else
        warn "could not rewrite plugins=() — set it by hand in $ZSHRC to: plugins=($OMZ_PLUGINS)"
    fi
}

zoxide_upstream() {
    as_root_home sh -c 'curl -sSfL https://raw.githubusercontent.com/ajeetdsouza/zoxide/main/install.sh | sh' || return 1
    [[ -x /root/.local/bin/zoxide ]]
}

install_zoxide() {
    if [[ "$INSTALL_ZOXIDE" != true ]]; then
        step "zoxide"; skip "skipped"; return 0
    fi
    step "zoxide"
    if pkg_installed zoxide; then
        skip "already installed from apt ($(zoxide --version 2>/dev/null))"
        return 0
    fi

    local up=/root/.local/bin/zoxide have=""
    if [[ -x "$up" ]]; then have="$("$up" --version 2>/dev/null | awk '{print $2}' || true)"; fi

    # older apt builds (0.4.3 on ubuntu 22.04 / debian 12) are years stale, so upstream wins there
    if apt_wins zoxide 0.9.0 "${have:-0}" && run "zoxide (apt)" apt_get install zoxide; then
        # the upstream copy comes first in PATH and would shadow apt's
        rm -f "$up"
        ok "$(/usr/bin/zoxide --version 2>/dev/null || echo zoxide) from apt"
    elif [[ -x "$up" ]]; then
        skip "already installed in ~/.local/bin (${have:-unknown version}, apt has nothing newer)"
    elif run "zoxide (upstream installer)" zoxide_upstream; then
        ok "$(/root/.local/bin/zoxide --version 2>/dev/null || echo zoxide) in ~/.local/bin"
    else
        warn "zoxide could not be installed"
    fi
}

eza_arch() {
    case "$(dpkg --print-architecture)" in
        amd64) printf 'x86_64-unknown-linux-musl' ;;
        arm64) printf 'aarch64-unknown-linux-gnu' ;;
        armhf) printf 'arm-unknown-linux-gnueabihf' ;;
        *)     return 1 ;;
    esac
}

eza_upstream() {
    local arch tmp bin rc=0
    arch="$(eza_arch)" || return 1
    tmp="$(mktemp -d)"
    {
        curl -fsSL "https://github.com/eza-community/eza/releases/latest/download/eza_${arch}.tar.gz" \
            -o "$tmp/eza.tar.gz" \
        && tar -xzf "$tmp/eza.tar.gz" -C "$tmp"
    } || rc=1

    if [[ $rc -eq 0 ]]; then
        bin="$(find "$tmp" -type f -name eza -perm -u+x 2>/dev/null | head -n1)"
        [[ -n "$bin" ]] || bin="$(find "$tmp" -type f -name eza 2>/dev/null | head -n1)"
        if [[ -n "$bin" ]]; then
            install -m 0755 "$bin" /usr/local/bin/eza || rc=1
        else
            rc=1
        fi
    fi

    rm -rf "$tmp"
    return "$rc"
}

eza_version() {
    "${1:-eza}" --version 2>/dev/null | grep -oE 'v?[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true
}

install_eza() {
    if [[ "$INSTALL_EZA" != true ]]; then
        step "eza"; skip "skipped"; return 0
    fi
    step "eza"
    if pkg_installed eza; then
        skip "already installed from apt ($(eza_version))"
        return 0
    fi

    local up=/usr/local/bin/eza have=""
    if [[ -x "$up" ]]; then have="$(eza_version "$up")"; have="${have#v}"; fi

    # the ls aliases use --classify=auto, which eza only has since 0.18
    if apt_wins eza 0.18.0 "${have:-0}" && run "eza (apt)" apt_get install eza; then
        # the github build comes first in PATH and would shadow apt's
        rm -f "$up"
        ok "eza $(eza_version /usr/bin/eza) from apt"
    elif [[ -x "$up" ]]; then
        skip "already installed (${have:-unknown version}, apt has nothing newer)"
    elif run "eza (static build from github)" eza_upstream; then
        ok "eza $(eza_version /usr/local/bin/eza) in /usr/local/bin"
    else
        die "eza could not be installed — asked for, so stopping here"
    fi
}

docker_repo() {
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL "https://download.docker.com/linux/${DOCKER_DISTRO}/gpg" -o /etc/apt/keyrings/docker.asc || return 1
    chmod a+r /etc/apt/keyrings/docker.asc
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/%s %s stable\n' \
        "$(dpkg --print-architecture)" "$DOCKER_DISTRO" "$DOCKER_CODENAME" \
        > /etc/apt/sources.list.d/docker.list
}

install_docker() {
    if [[ "$INSTALL_DOCKER" != true ]]; then
        step "docker"; skip "skipped"; return 0
    fi
    step "docker"

    if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        skip "docker and compose already here"
    else
        purge_if_installed docker.io docker-doc docker-compose docker-compose-v2 podman-docker containerd runc

        run "adding docker's apt repo" docker_repo || die "could not fetch docker's signing key"
        run "refreshing package lists" apt_get update || die "apt update failed after adding the docker repo"
        run "docker-ce, containerd, buildx, compose" \
            apt_get install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin \
            || die "docker packages failed to install"
    fi

    sysd enable --now containerd.service
    sysd enable --now docker.service

    if docker --version >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        ok "$(docker --version | sed 's/,.*//')"
        ok "compose $(docker compose version --short)"
    else
        warn "docker installed but not answering — check 'systemctl status docker'"
    fi
}

bun_install() {
    as_root_home bash -c 'curl -fsSL https://bun.sh/install | bash' || return 1
    [[ -x /root/.bun/bin/bun ]]
}

install_bun() {
    if [[ "$INSTALL_BUN" != true ]]; then
        step "bun"; skip "skipped"; return 0
    fi
    step "bun"

    if [[ -x /root/.bun/bin/bun ]]; then
        local before after
        before="$(/root/.bun/bin/bun --version 2>/dev/null || true)"
        if ! run "checking for a newer bun" as_root_home /root/.bun/bin/bun upgrade; then
            warn "bun upgrade failed — retry later with: bun upgrade"; return 0
        fi
        after="$(/root/.bun/bin/bun --version 2>/dev/null || true)"
        if [[ "$before" == "$after" ]]; then skip "already on the latest ($after)"; else ok "bun $before → $after"; fi
        return 0
    fi

    pkg_installed unzip || run "unzip (bun needs it)" apt_get install unzip || true
    if run "bun" bun_install; then
        ok "bun $(/root/.bun/bin/bun --version)"
    else
        warn "bun failed — retry later with: curl -fsSL https://bun.sh/install | bash"
    fi
}

btop_arch() {
    case "$(dpkg --print-architecture)" in
        amd64) printf 'x86_64-unknown-linux-musl' ;;
        arm64) printf 'aarch64-unknown-linux-musl' ;;
        armhf) printf 'armv7-unknown-linux-musleabi' ;;
        i386)  printf 'i686-unknown-linux-musl' ;;
        *)     return 1 ;;
    esac
}

btop_upstream() {
    local arch tmp rc=0
    arch="$(btop_arch)" || return 1
    tmp="$(mktemp -d)"
    {
        curl -fsSL "https://github.com/aristocratos/btop/releases/latest/download/btop-${arch}.tar.gz" \
            -o "$tmp/btop.tar.gz" \
        && tar -xzf "$tmp/btop.tar.gz" -C "$tmp" \
        && install -m 0755 "$tmp/btop/bin/btop" /usr/local/bin/btop
    } || rc=1
    if [[ $rc -eq 0 && -d "$tmp/btop/themes" ]]; then
        mkdir -p /usr/local/share/btop
        cp -r "$tmp/btop/themes" /usr/local/share/btop/ || true
    fi
    rm -rf "$tmp"
    return "$rc"
}

apt_has() {
    local cand
    cand="$(apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/{print $2}')"
    [[ -n "$cand" && "$cand" != "(none)" ]]
}

# apt's build of $1 wins if it is at least $2 and not older than an installed upstream copy ($3)
apt_wins() {
    apt_has "$1" || return 1
    local cand
    cand="$(apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/{print $2}')"
    dpkg --compare-versions "$cand" ge "$2" && dpkg --compare-versions "$cand" ge "${3:-0}"
}

strip_ansi() { sed -E 's/\x1b\[[0-9;?]*[a-zA-Z]//g; s/[[:cntrl:]]//g'; }

btop_version() {
    "${1:-btop}" --version 2>/dev/null | awk 'NR==1 {print $NF; exit}' | strip_ansi || true
}

install_btop() {
    if [[ "$INSTALL_BTOP" != true ]]; then
        step "btop"; skip "skipped"; return 0
    fi
    step "btop"

    if command -v btop >/dev/null 2>&1; then
        skip "already installed ($(btop_version))"
        return 0
    fi

    if apt_has btop && run "btop (apt)" apt_get install btop; then
        ok "btop $(btop_version)"
    elif run "btop (static build from github)" btop_upstream; then
        ok "btop $(btop_version /usr/local/bin/btop) in /usr/local/bin"
    else
        warn "btop could not be installed"
    fi
}

dtop_version() {
    "${1:-dtop}" --version 2>/dev/null | awk 'NR==1 {print $NF; exit}' | strip_ansi || true
}

dtop_install() {
    as_root_home env DTOP_NO_MODIFY_PATH=1 sh -c \
        "curl --proto '=https' --tlsv1.2 -LsSf https://github.com/amir20/dtop/releases/latest/download/dtop-installer.sh | sh" \
        || return 1
    [[ -x /root/.local/bin/dtop ]]
}

# dtop update asks before replacing itself and has no --yes flag
dtop_update() { printf 'y\n' | as_root_home /root/.local/bin/dtop update; }

install_dtop() {
    if [[ "$INSTALL_DTOP" != true ]]; then
        step "dtop"; skip "skipped"; return 0
    fi
    step "dtop"

    if [[ -x /root/.local/bin/dtop ]]; then
        local before after
        before="$(dtop_version /root/.local/bin/dtop)"
        if ! run "checking for a newer dtop" dtop_update; then
            warn "dtop update failed — retry later with: dtop update"; return 0
        fi
        after="$(dtop_version /root/.local/bin/dtop)"
        if [[ "$before" == "$after" ]]; then skip "already on the latest ($after)"; else ok "dtop $before → $after"; fi
        return 0
    fi
    if command -v dtop >/dev/null 2>&1; then
        skip "already installed outside ~/.local/bin ($(dtop_version)), left alone"
        return 0
    fi

    if run "dtop (upstream installer)" dtop_install; then
        ok "$(/root/.local/bin/dtop --version 2>/dev/null | head -n1 | strip_ansi || echo dtop) in ~/.local/bin"
        command -v docker >/dev/null 2>&1 || note "it needs a docker daemon to show anything"
    else
        warn "dtop could not be installed — retry later from https://dtop.dev"
    fi
}

write_zshrc_block() {
    step "wiring up .zshrc"

    sed -i "\|^${BLOCK_START}$|,\|^${BLOCK_END}$|d" "$ZSHRC"

    cat >> "$ZSHRC" <<EOF
${BLOCK_START}
export PATH="\$HOME/.local/bin:\$PATH"

export BUN_INSTALL="\$HOME/.bun"
[ -d "\$BUN_INSTALL/bin" ] && export PATH="\$BUN_INSTALL/bin:\$PATH"
[ -s "\$BUN_INSTALL/_bun" ] && source "\$BUN_INSTALL/_bun"
EOF

    if [[ "$INSTALL_ZOXIDE" == true ]]; then
        cat >> "$ZSHRC" <<EOF

command -v zoxide >/dev/null 2>&1 && eval "\$(zoxide init zsh)"
EOF
    fi

    if [[ "$INSTALL_EZA" == true ]]; then
        local eza_short="--all --group-directories-first --classify=auto"
        local eza_long="--all --long --header --group --group-directories-first --classify=auto"
        local eza_tree="${eza_short} --tree --ignore-glob=.git"
        cat >> "$ZSHRC" <<EOF

if command -v eza >/dev/null 2>&1; then
    alias ls='eza ${eza_short}'
    alias l='eza ${eza_long}'
    alias ll='eza ${eza_long}'
    alias lsa='eza ${eza_long}'
    alias la='eza --all ${eza_long}'
    alias lt='eza ${eza_tree} --level=2'
    alias tree='eza ${eza_tree}'
fi
EOF
    fi

    if [[ "$INSTALL_DTOP" == true ]]; then
        cat >> "$ZSHRC" <<'EOF'

unalias dtop 2>/dev/null || true
EOF
    fi

    printf '%s\n' "$BLOCK_END" >> "$ZSHRC"

    local wrote="path and bun"
    [[ "$INSTALL_ZOXIDE" == true ]] && wrote="$wrote, zoxide"
    [[ "$INSTALL_EZA" == true ]] && wrote="$wrote, eza"
    [[ "$INSTALL_DTOP" == true ]] && wrote="$wrote, dtop"
    ok "$wrote hooks written"
    [[ "$INSTALL_EZA" == true ]] && note "ls, l, ll, la, lsa, lt and tree are eza now; \\ls gets you coreutils back"
    return 0
}

set_default_shell() {
    step "login shell"
    local zsh_bin
    zsh_bin="$(command -v zsh || true)"
    if [[ -z "$zsh_bin" ]]; then
        warn "zsh not found — login shell unchanged"
        return 0
    fi

    grep -qxF "$zsh_bin" /etc/shells || printf '%s\n' "$zsh_bin" >> /etc/shells

    if chsh -s "$zsh_bin" root >/dev/null 2>&1 || usermod -s "$zsh_bin" root >/dev/null 2>&1; then
        ok "root now lands in $(getent passwd root 2>/dev/null | cut -d: -f7 || true)"
    else
        warn "could not change root's shell — run: chsh -s $zsh_bin root"
    fi
}

apt_tidy() {
    apt_get autoclean || true
    apt-get clean
    rm -f /root/install.sh /root/bun.zip
    if have_systemd; then
        journalctl --vacuum-time=3d || true
    fi
    return 0
}

cleanup() {
    step "tidying up"

    local removals bad
    removals="$(would_remove autoremove --purge)"
    if [[ -z "$removals" ]]; then
        skip "nothing orphaned"
    else
        bad="$(protected_hits "$removals")"
        if [[ -n "$bad" ]]; then
            warn "skipped autoremove — it wanted to take:$bad (check 'apt autoremove' yourself)"
        else
            run "removing orphaned packages" apt_get autoremove --purge || warn "autoremove failed"
        fi
    fi

    run "clearing apt caches and old journals" apt_tidy || true
}

row() {
    printf '    %s%-9s%s %s\n' "$C_GREY" "$1" "$C_RESET" "$2"
    journal "  $1 $2"
}

summary() {
    local zsh_v zoxide_v eza_v docker_v bun_v btop_v dtop_v f2b_v bootcall_v shell_now
    shell_now="$(getent passwd root 2>/dev/null | cut -d: -f7 || true)"
    zsh_v="$(zsh --version 2>/dev/null | awk '{print $2}' || true)"
    zoxide_v="$(zoxide --version 2>/dev/null || /root/.local/bin/zoxide --version 2>/dev/null || true)"
    eza_v="$(eza_version)"
    [[ -n "$eza_v" ]] || eza_v="$(eza_version /usr/local/bin/eza)"
    docker_v="$(docker --version 2>/dev/null | awk '{print $3}' | tr -d ',' || true)"
    bun_v="$(/root/.bun/bin/bun --version 2>/dev/null || true)"
    btop_v="$(btop_version)"
    [[ -n "$btop_v" ]] || btop_v="$(btop_version /usr/local/bin/btop)"
    f2b_v="$(fail2ban-client version 2>/dev/null | head -n1 || true)"
    dtop_v="$(dtop_version)"
    [[ -n "$dtop_v" ]] || dtop_v="$(dtop_version /root/.local/bin/dtop)"
    bootcall_v="$(tr -d '[:space:]' < /opt/bootcall/VERSION 2>/dev/null || true)"

    printf '\n  %s%s%s\n' "$C_MINT" "$RULE" "$C_RESET"
    printf '  %s%s  all done%s\n' "$C_MINT" "$S_STAR" "$C_RESET"
    printf '  %s%s%s\n\n' "$C_MINT" "$RULE" "$C_RESET"

    row "name" "$PROMPT_NAME"
    row "shell" "${shell_now:-—}"
    row "zsh" "${zsh_v:-—}"
    row "zoxide" "${zoxide_v:-—}"
    row "eza" "${eza_v:-—}"
    row "docker" "${docker_v:-—}"
    row "bun" "${bun_v:-—}"
    row "btop" "${btop_v:-—}"
    row "dtop" "${dtop_v:-—}"
    row "fail2ban" "${f2b_v:-—}"
    row "bootcall" "${bootcall_v:-—}"
    if [[ "$SSH_KEYS_ONLY" == true ]]; then
        row "ssh" "keys only, $(key_count) authorized"
    else
        row "ssh" "passwords allowed, $(key_count) key(s)"
    fi

    if [[ ${#WARNINGS[@]} -gt 0 ]]; then
        local w
        printf '\n  %s%s %d thing(s) want a look%s\n' "$C_PEACH" "$S_WARN" "${#WARNINGS[@]}" "$C_RESET"
        for w in "${WARNINGS[@]}"; do
            printf '    %s%s %s%s\n' "$C_DIM" "$S_SKIP" "$w" "$C_RESET"
        done
    fi

    printf '\n  %s%s%s  %sexec zsh%s to jump in\n' "$C_PINK" "$S_STAR" "$C_RESET" "$C_B" "$C_RESET"
    if [[ -f /var/run/reboot-required ]]; then
        printf '  %s%s%s  reboot required to finish the upgrade\n' "$C_PEACH" "$S_WARN" "$C_RESET"
    else
        printf '  %s%s%s  a reboot is a good idea after a full upgrade\n' "$C_DIM" "$S_SKIP" "$C_RESET"
    fi
    printf '  %s%s  log: %s%s\n\n' "$C_DIM" "$S_SKIP" "$LOG" "$C_RESET"
    return 0
}

main() {
    [[ $# -eq 0 ]] || die "this script takes no arguments — it asks what to do when you run it"
    detect_distro

    banner
    gather_answers

    LOG="/var/log/vps-setup-$(date +%F-%H%M%S).log"
    journal "vps-setup $(date -Is) on $DISTRO_NAME"

    set_prompt_name
    setup_ssh
    update_system
    set_timezone
    tune_sysctl
    setup_swap
    tune_journald
    install_fail2ban
    install_bootcall
    setup_login_screen
    debloat
    install_omz
    install_zoxide
    install_eza
    install_docker
    install_bun
    install_btop
    install_dtop
    write_zshrc_block
    set_default_shell
    cleanup
    summary
}

main "$@"
