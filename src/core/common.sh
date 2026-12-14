#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# SBox core helpers: environment detection, logging, downloads, validation.
# This file only defines variables and functions; it has no side effects
# beyond defaults, so every module can source it safely.

if [[ -n "${_SBOX_COMMON_LOADED:-}" ]]; then
    return 0
fi
_SBOX_COMMON_LOADED=1

# State lives under /etc/sbox so uninstall can remove one directory and
# secrets inherit a single 0700 parent. SBOX_STATE_DIR is canonical;
# SBOX_HOME and SBOX_DIR are aliases kept equal for older modules.
# A pre-existing legacy /etc/s-box is still read when /etc/sbox does
# not exist yet and no override was given.
if [[ -z "${SBOX_STATE_DIR:-}" && -z "${SBOX_HOME:-}" && -z "${SBOX_DIR:-}" &&
    ! -d /etc/sbox && -d /etc/s-box ]]; then
    SBOX_STATE_DIR="/etc/s-box"
fi
SBOX_STATE_DIR="${SBOX_STATE_DIR:-${SBOX_HOME:-${SBOX_DIR:-/etc/sbox}}}"
SBOX_HOME="$SBOX_STATE_DIR"
SBOX_DIR="$SBOX_STATE_DIR"
SBOX_LEGACY_STATE_DIR="${SBOX_LEGACY_STATE_DIR:-/etc/s-box}"
export SBOX_STATE_DIR SBOX_HOME SBOX_DIR SBOX_LEGACY_STATE_DIR
SBOX_CORE_BIN="${SBOX_CORE_BIN:-$SBOX_HOME/sing-box}"
SBOX_SERVER_CONFIG="${SBOX_SERVER_CONFIG:-$SBOX_HOME/server.json}"
SBOX_STATE_FILE="${SBOX_STATE_FILE:-$SBOX_HOME/state.env}"
SBOX_CERT_DIR="${SBOX_CERT_DIR:-$SBOX_HOME/certs}"
SBOX_SUB_DIR="${SBOX_SUB_DIR:-$SBOX_HOME/subscribe}"
SBOX_BACKUP_DIR="${SBOX_BACKUP_DIR:-$SBOX_HOME/backups}"
SBOX_LOG_FILE="${SBOX_LOG_FILE:-$SBOX_HOME/sbox.log}"
SBOX_SERVICE_NAME="${SBOX_SERVICE_NAME:-sing-box}"
SBOX_SHORTCUT_PATH="${SBOX_SHORTCUT_PATH:-/usr/local/bin/sbox}"
SBOX_LIB_DIR="${SBOX_LIB_DIR:-/usr/local/lib/sbox}"
export SBOX_SHORTCUT_PATH SBOX_LIB_DIR

# Canonical project addresses. Defined here, before any feature
# module loads, so self-update and menus share one source of truth
# and a stale default in a module cannot resurrect an old mirror.
SBOX_BRANCH="${SBOX_BRANCH:-main}"
SBOX_PROJECT_URL="${SBOX_PROJECT_URL:-https://github.com/MinimaxFlora/SBox}"
SBOX_RAW_BASE="${SBOX_RAW_BASE:-https://raw.githubusercontent.com/MinimaxFlora/SBox/$SBOX_BRANCH}"
SBOX_UPDATE_URL="${SBOX_UPDATE_URL:-$SBOX_RAW_BASE/sbox.sh}"
SBOX_VERSION_URL="${SBOX_VERSION_URL:-$SBOX_RAW_BASE/VERSION}"
export SBOX_BRANCH SBOX_PROJECT_URL SBOX_RAW_BASE
export SBOX_UPDATE_URL SBOX_VERSION_URL

# The entry point sets SBOX_ROOT; derive it here too so modules and tests
# can source common.sh directly without going through sbox.sh.
if [[ -z "${SBOX_ROOT:-}" ]]; then
    _sbox_common_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    SBOX_ROOT="$(cd -- "$_sbox_common_dir/../.." && pwd)"
    unset _sbox_common_dir
fi

# Colors are decided once: piped output and NO_COLOR must stay plain so
# logs and captured values are never polluted with escape sequences.
if [[ -t 2 && -z "${NO_COLOR:-}" ]]; then
    SBOX_C_RESET=$'\033[0m'
    SBOX_C_RED=$'\033[31m'
    SBOX_C_GREEN=$'\033[32m'
    SBOX_C_YELLOW=$'\033[33m'
    SBOX_C_BLUE=$'\033[34m'
    SBOX_C_CYAN=$'\033[36m'
    SBOX_C_BOLD=$'\033[1m'
    SBOX_C_DIM=$'\033[2m'
else
    SBOX_C_RESET="" SBOX_C_RED="" SBOX_C_GREEN="" SBOX_C_YELLOW=""
    SBOX_C_BLUE="" SBOX_C_CYAN="" SBOX_C_BOLD="" SBOX_C_DIM=""
fi
# Exported for child scripts and modules that render their own output.
export SBOX_C_RESET SBOX_C_RED SBOX_C_GREEN SBOX_C_YELLOW
export SBOX_C_BLUE SBOX_C_CYAN SBOX_C_BOLD SBOX_C_DIM

sbox_version() {
    if [[ -r "$SBOX_ROOT/VERSION" ]]; then
        local version
        version="$(head -n 1 "$SBOX_ROOT/VERSION")"
        printf '%s\n' "${version:-0.0.0}"
    else
        printf '%s\n' "0.0.0"
    fi
}

# Logging goes to stderr: stdout is reserved for return values that
# callers capture with $(...), e.g. random ports and backup paths.
_sbox_log() {
    local level="$1" color="$2"
    shift 2
    local message="$*"
    printf '%s[%s]%s %s\n' "$color" "$level" "$SBOX_C_RESET" "$message" >&2
    # Best effort only: logging must never fail the operation it describes.
    if [[ -d "$SBOX_HOME" && -w "$SBOX_HOME" ]]; then
        printf '%s [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" \
            "$message" >>"$SBOX_LOG_FILE" 2>/dev/null || true
    fi
}

sbox_log_info() { _sbox_log "INFO" "$SBOX_C_BLUE" "$@"; }
sbox_log_success() { _sbox_log " OK " "$SBOX_C_GREEN" "$@"; }
sbox_log_warn() { _sbox_log "WARN" "$SBOX_C_YELLOW" "$@"; }
sbox_log_error() { _sbox_log "ERR " "$SBOX_C_RED" "$@"; }

sbox_log_debug() {
    [[ -n "${SBOX_DEBUG:-}" ]] || return 0
    _sbox_log "DBG " "$SBOX_C_DIM" "$@"
}

sbox_die() {
    local message="$1" code="${2:-1}"
    sbox_log_error "$message"
    exit "$code"
}

sbox_command_exists() {
    command -v "$1" >/dev/null 2>&1
}

sbox_require_commands() {
    local missing=() cmd
    for cmd in "$@"; do
        sbox_command_exists "$cmd" || missing+=("$cmd")
    done
    if ((${#missing[@]} > 0)); then
        sbox_die "缺少必需命令: ${missing[*]}"
    fi
}

sbox_require_root() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        sbox_die "此操作需要 root 权限，请使用 sudo 或切换到 root 后重试"
    fi
}

sbox_is_root() {
    [[ "${EUID:-$(id -u)}" -eq 0 ]]
}

# Detection results are cached in globals because the dashboard, the
# installer and the core manager all need them in one run.
SBOX_OS_ID="" SBOX_OS_NAME="" SBOX_OS_VERSION=""
SBOX_ARCH="" SBOX_ARCH_RAW="" SBOX_PKG_MANAGER=""
SBOX_INIT="" SBOX_VIRT="" SBOX_KERNEL_VERSION=""

sbox_detect_os() {
    SBOX_OS_ID="unknown" SBOX_OS_NAME="Unknown" SBOX_OS_VERSION=""
    if [[ -r /etc/os-release ]]; then
        # Parse instead of sourcing: os-release is data, not code we trust.
        local key value
        while IFS='=' read -r key value; do
            value="${value%\"}"
            value="${value#\"}"
            case "$key" in
            ID) SBOX_OS_ID="$value" ;;
            NAME) SBOX_OS_NAME="$value" ;;
            VERSION_ID) SBOX_OS_VERSION="$value" ;;
            esac
        done </etc/os-release
    fi
    SBOX_KERNEL_VERSION="$(uname -r)"
}

_sbox_detect_arch_impl() {
    SBOX_ARCH_RAW="$(uname -m)"
    case "$SBOX_ARCH_RAW" in
    x86_64 | amd64) SBOX_ARCH="amd64" ;;
    aarch64 | arm64) SBOX_ARCH="arm64" ;;
    armv7l | armv7) SBOX_ARCH="armv7" ;;
    *) SBOX_ARCH="" ;;
    esac
}

sbox_detect_arch() { _sbox_detect_arch_impl; }

sbox_require_supported_arch() {
    [[ -n "$SBOX_ARCH" ]] || _sbox_detect_arch_impl
    if [[ -z "$SBOX_ARCH" ]]; then
        sbox_die "不支持的处理器架构: $SBOX_ARCH_RAW（仅支持 amd64/arm64/armv7）"
    fi
}

sbox_detect_init() {
    # /run/systemd/system exists only when systemd is PID 1; a systemctl
    # binary alone also ships in containers that never boot systemd.
    if [[ -d /run/systemd/system ]] && sbox_command_exists systemctl; then
        SBOX_INIT="systemd"
    elif sbox_command_exists rc-service; then
        SBOX_INIT="openrc"
    else
        SBOX_INIT="unknown"
    fi
}

sbox_has_systemd() {
    [[ -n "$SBOX_INIT" ]] || sbox_detect_init
    [[ "$SBOX_INIT" == "systemd" ]]
}

sbox_detect_pkg_manager() {
    local manager
    for manager in apt-get dnf yum apk; do
        if sbox_command_exists "$manager"; then
            SBOX_PKG_MANAGER="${manager%-get}"
            return 0
        fi
    done
    SBOX_PKG_MANAGER=""
}

_sbox_detect_virt_impl() {
    if sbox_command_exists systemd-detect-virt; then
        SBOX_VIRT="$(systemd-detect-virt 2>/dev/null || true)"
    fi
    [[ -n "$SBOX_VIRT" ]] || SBOX_VIRT="unknown"
}

sbox_detect_virt() { _sbox_detect_virt_impl; }

# Private impls above keep this working even if a feature module
# redefines the public sbox_detect_* names for its own globals.
sbox_detect_all() {
    sbox_detect_os
    _sbox_detect_arch_impl
    sbox_detect_init
    sbox_detect_pkg_manager
    _sbox_detect_virt_impl
    # Exported so feature modules and child scripts share one probe.
    export SBOX_OS_ID SBOX_OS_NAME SBOX_OS_VERSION SBOX_KERNEL_VERSION
    export SBOX_ARCH SBOX_ARCH_RAW SBOX_PKG_MANAGER SBOX_INIT SBOX_VIRT
}

sbox_detect_system() { sbox_detect_all; }

sbox_pkg_update() {
    [[ -n "$SBOX_PKG_MANAGER" ]] || sbox_detect_pkg_manager
    case "$SBOX_PKG_MANAGER" in
    apt) apt-get update -qq ;;
    dnf) dnf makecache -q ;;
    yum) yum makecache -q ;;
    apk) apk update -q ;;
    *) sbox_die "未识别的包管理器，无法更新软件源" ;;
    esac
}

sbox_pkg_install() {
    (($# > 0)) || return 0
    [[ -n "$SBOX_PKG_MANAGER" ]] || sbox_detect_pkg_manager
    case "$SBOX_PKG_MANAGER" in
    apt) DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@" ;;
    dnf) dnf install -y -q "$@" ;;
    yum) yum install -y -q "$@" ;;
    apk) apk add --no-cache -q "$@" ;;
    *) sbox_die "未识别的包管理器，无法安装依赖: $*" ;;
    esac
}

sbox_ensure_dir() {
    local dir="$1" mode="${2:-755}"
    mkdir -p -- "$dir" || return 1
    chmod "$mode" -- "$dir" || return 1
}

sbox_ensure_state_dirs() {
    # 0700 on the parent keeps UUIDs, tokens and keys private even if a
    # module forgets to tighten an individual file.
    sbox_ensure_dir "$SBOX_HOME" 700 || return 1
    sbox_ensure_dir "$SBOX_CERT_DIR" 700 || return 1
    sbox_ensure_dir "$SBOX_SUB_DIR" 700 || return 1
    sbox_ensure_dir "$SBOX_BACKUP_DIR" 700 || return 1
}

# Write stdin to a file atomically: readers (the running core, the
# subscription server) must never observe a half-written config.
sbox_write_file() {
    local dest="$1" mode="${2:-644}"
    local dir tmp
    dir="$(dirname -- "$dest")"
    sbox_ensure_dir "$dir" 755 || return 1
    tmp="$(mktemp "$dir/.sbox-tmp.XXXXXX")" || return 1
    if ! cat >"$tmp"; then
        rm -f -- "$tmp"
        return 1
    fi
    chmod "$mode" -- "$tmp" || {
        rm -f -- "$tmp"
        return 1
    }
    mv -f -- "$tmp" "$dest"
}

# State is a plain key=value file that is parsed, never sourced, so a
# hostile or corrupted value cannot execute as shell code.
sbox_state_get() {
    local key="$1" default="${2:-}"
    if [[ -r "$SBOX_STATE_FILE" ]]; then
        local line
        line="$(grep -m 1 "^${key}=" "$SBOX_STATE_FILE" 2>/dev/null || true)"
        if [[ -n "$line" ]]; then
            printf '%s\n' "${line#*=}"
            return 0
        fi
    fi
    printf '%s\n' "$default"
}

sbox_state_set() {
    local key="$1" value="$2"
    if [[ ! "$key" =~ ^[A-Z][A-Z0-9_]*$ ]]; then
        sbox_log_error "非法状态键名: $key"
        return 1
    fi
    if [[ "$value" == *$'\n'* ]]; then
        sbox_log_error "状态值不能包含换行: $key"
        return 1
    fi
    sbox_ensure_dir "$SBOX_HOME" 700 || return 1
    local tmp
    tmp="$(mktemp "$SBOX_HOME/.state.XXXXXX")" || return 1
    if [[ -r "$SBOX_STATE_FILE" ]]; then
        grep -v "^${key}=" "$SBOX_STATE_FILE" >"$tmp" || true
    fi
    printf '%s=%s\n' "$key" "$value" >>"$tmp"
    chmod 600 -- "$tmp"
    mv -f -- "$tmp" "$SBOX_STATE_FILE"
}

sbox_state_unset() {
    local key="$1"
    [[ -r "$SBOX_STATE_FILE" ]] || return 0
    local tmp
    tmp="$(mktemp "$SBOX_HOME/.state.XXXXXX")" || return 1
    grep -v "^${key}=" "$SBOX_STATE_FILE" >"$tmp" || true
    chmod 600 -- "$tmp"
    mv -f -- "$tmp" "$SBOX_STATE_FILE"
}

sbox_backup_file() {
    local file="$1" backup_dir="${2:-$SBOX_BACKUP_DIR}"
    if [[ ! -e "$file" ]]; then
        sbox_log_warn "备份跳过，文件不存在: $file"
        return 1
    fi
    sbox_ensure_dir "$backup_dir" 700 || return 1
    local dest
    dest="$backup_dir/$(basename -- "$file").bak.$(date '+%Y%m%d%H%M%S')"
    # Same-second backups (install + restart) must not overwrite each other.
    local suffix=1
    while [[ -e "$dest" ]]; do
        dest="$backup_dir/$(basename -- "$file").bak.$(date '+%Y%m%d%H%M%S').$suffix"
        suffix=$((suffix + 1))
    done
    cp -a -- "$file" "$dest" || return 1
    printf '%s\n' "$dest"
}

sbox_prune_backups() {
    local keep="${1:-10}" backup_dir="${2:-$SBOX_BACKUP_DIR}"
    [[ -d "$backup_dir" ]] || return 0
    # GNU find -printf sorts by mtime; on busybox it fails and we skip
    # pruning rather than guess an order and delete the wrong backup.
    local listing
    listing="$(find "$backup_dir" -maxdepth 1 -type f -name '*.bak.*' \
        -printf '%T@ %p\n' 2>/dev/null | sort -rn)" || return 0
    [[ -n "$listing" ]] || return 0
    local count=0 path
    while read -r _ path; do
        count=$((count + 1))
        if ((count > keep)); then
            rm -f -- "$path"
        fi
    done <<<"$listing"
}

sbox_sha256_file() {
    local file="$1"
    if sbox_command_exists sha256sum; then
        sha256sum -- "$file" | awk '{print $1}'
    elif sbox_command_exists shasum; then
        shasum -a 256 -- "$file" | awk '{print $1}'
    elif sbox_command_exists openssl; then
        openssl dgst -sha256 -r "$file" | awk '{print $1}'
    else
        sbox_log_error "缺少 SHA-256 工具（sha256sum/shasum/openssl）"
        return 1
    fi
}

sbox_verify_sha256() {
    local file="$1" expected="$2"
    local actual
    actual="$(sbox_sha256_file "$file")" || return 1
    # Checksums are published in both cases; compare case-insensitively.
    [[ "${actual,,}" == "${expected,,}" ]]
}

# Download to a temp file and rename only after verification, so a
# truncated or tampered download never replaces a working binary.
# Usage: sbox_download <url> <dest> [sha256]
sbox_download() {
    local url="$1" dest="$2" expected_sha="${3:-}"
    if [[ "$url" != https://* && -z "${SBOX_ALLOW_HTTP_DOWNLOAD:-}" ]]; then
        sbox_log_error "拒绝非 HTTPS 下载: $url"
        return 1
    fi
    local dir tmp
    dir="$(dirname -- "$dest")"
    sbox_ensure_dir "$dir" 755 || return 1
    tmp="$(mktemp "$dir/.download.XXXXXX")" || return 1

    local ok=1
    if sbox_command_exists curl; then
        local proto="=https"
        [[ -n "${SBOX_ALLOW_HTTP_DOWNLOAD:-}" ]] && proto="=http,https"
        curl -fsSL --proto "$proto" --tlsv1.2 --retry 3 \
            --connect-timeout 15 -o "$tmp" "$url" && ok=0
    elif sbox_command_exists wget; then
        wget -q -O "$tmp" "$url" && ok=0
    else
        sbox_log_error "缺少下载工具（curl/wget）"
    fi
    if ((ok != 0)); then
        rm -f -- "$tmp"
        sbox_log_error "下载失败: $url"
        return 1
    fi
    if [[ -n "$expected_sha" ]] && ! sbox_verify_sha256 "$tmp" "$expected_sha"; then
        rm -f -- "$tmp"
        sbox_log_error "SHA-256 校验失败，已丢弃下载文件: $url"
        return 1
    fi
    mv -f -- "$tmp" "$dest"
}

sbox_validate_port() {
    local port="$1"
    [[ "$port" =~ ^[0-9]+$ ]] || return 1
    # 10# forces decimal so "08" is not read as invalid octal.
    ((10#$port >= 1 && 10#$port <= 65535))
}

sbox_validate_domain() {
    local domain="$1"
    ((${#domain} <= 253)) || return 1
    [[ "$domain" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]] || return 1
    # A bare TLD or numeric last label cannot be a certifiable domain.
    local tld="${domain##*.}"
    [[ "$tld" =~ ^[A-Za-z]{2,}$ ]]
}

sbox_validate_ipv4() {
    local ip="$1" octet
    local -a parts
    IFS='.' read -r -a parts <<<"$ip"
    ((${#parts[@]} == 4)) || return 1
    for octet in "${parts[@]}"; do
        [[ "$octet" =~ ^[0-9]{1,3}$ ]] || return 1
        ((10#$octet <= 255)) || return 1
    done
}

sbox_validate_ipv6() {
    local ip="$1"
    [[ "$ip" == *:* ]] || return 1
    [[ "$ip" != *:::* ]] || return 1
    # At most one "::" compression is legal.
    local rest="${ip//::/}"
    ((${#ip} - ${#rest} <= 2)) || return 1
    [[ "$ip" =~ ^[0-9A-Fa-f:]+$ ]] || return 1
    local -a groups
    IFS=':' read -r -a groups <<<"$ip"
    local group count=0
    for group in "${groups[@]}"; do
        [[ -z "$group" ]] && continue
        ((${#group} <= 4)) || return 1
        count=$((count + 1))
    done
    if [[ "$ip" == *::* ]]; then
        ((count <= 7))
    else
        ((count == 8))
    fi
}

sbox_validate_uuid() {
    [[ "$1" =~ ^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$ ]]
}

sbox_validate_version() {
    [[ "$1" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.-]+)?$ ]]
}

sbox_validate_email() {
    [[ "$1" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]]
}

# Subscription path tokens and similar values end up in URLs and file
# paths, so they are restricted to a traversal-proof alphabet.
sbox_validate_token() {
    local token="$1"
    [[ "$token" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 1
    [[ "$token" != *".."* ]]
}

sbox_is_yes() {
    case "${1,,}" in
    y | yes | true | 1 | on) return 0 ;;
    *) return 1 ;;
    esac
}

# Usage: sbox_port_in_use <port> [tcp|udp|both]
sbox_port_in_use() {
    local port="$1" proto="${2:-both}"
    sbox_validate_port "$port" || return 2
    if sbox_command_exists ss; then
        local -a flags=(-Hln)
        case "$proto" in
        tcp) flags=(-Hltn) ;;
        udp) flags=(-Hlun) ;;
        both) flags=(-Hltun) ;;
        *) return 2 ;;
        esac
        # Match the local address column only; a remote port with the
        # same number must not count as occupied.
        ss "${flags[@]}" 2>/dev/null | awk '{print $4}' |
            grep -Eq "[:.]${port}$"
        return $?
    fi
    if sbox_command_exists netstat; then
        netstat -ln 2>/dev/null | awk '{print $4}' |
            grep -Eq "[:.]${port}$"
        return $?
    fi
    # Last resort: a successful TCP connect proves a listener exists.
    # UDP cannot be probed this way and is reported as free.
    if [[ "$proto" != "udp" ]]; then
        (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && return 0
    fi
    return 1
}

# Usage: sbox_random_port [min] [max] [excluded-port ...]
# Exclusions let callers allocate several protocol ports that are
# unique among themselves, not just free right now.
sbox_random_port() {
    local min="${1:-10000}" max="${2:-65535}"
    shift 2 2>/dev/null || shift $#
    local -a excluded=("$@")
    if ! sbox_validate_port "$min" || ! sbox_validate_port "$max" ||
        ((10#$min > 10#$max)); then
        sbox_log_error "随机端口范围非法: $min-$max"
        return 1
    fi
    local span=$((10#$max - 10#$min + 1))
    local attempt port skip ex
    for ((attempt = 0; attempt < 100; attempt++)); do
        if [[ -r /dev/urandom ]] && sbox_command_exists od; then
            local raw
            raw="$(od -An -N2 -tu2 /dev/urandom | tr -d ' ')"
            port=$((10#$min + raw % span))
        else
            port=$((10#$min + RANDOM % span))
        fi
        skip=0
        for ex in "${excluded[@]}"; do
            [[ "$ex" == "$port" ]] && skip=1
        done
        ((skip == 1)) && continue
        if ! sbox_port_in_use "$port" both; then
            printf '%s\n' "$port"
            return 0
        fi
    done
    sbox_log_error "在 $min-$max 范围内未找到空闲端口"
    return 1
}

sbox_core_version() {
    if [[ -x "$SBOX_CORE_BIN" ]]; then
        # Output is "sing-box version X.Y.Z ..."; field 3 is the version.
        "$SBOX_CORE_BIN" version 2>/dev/null | head -n 1 | awk '{print $3}'
    fi
}

sbox_service_is_active() {
    local name="${1:-$SBOX_SERVICE_NAME}"
    if sbox_has_systemd; then
        systemctl is-active --quiet "$name" 2>/dev/null
    elif [[ "$SBOX_INIT" == "openrc" ]]; then
        rc-service "$name" status 2>/dev/null | grep -q "started"
    else
        return 1
    fi
}

# Usage: sbox_service_action <start|stop|restart|enable|disable> [name]
sbox_service_action() {
    local action="$1" name="${2:-$SBOX_SERVICE_NAME}"
    if sbox_has_systemd; then
        systemctl "$action" "$name"
    elif [[ "$SBOX_INIT" == "openrc" ]]; then
        case "$action" in
        enable) rc-update add "$name" default ;;
        disable) rc-update del "$name" default ;;
        *) rc-service "$name" "$action" ;;
        esac
    else
        sbox_log_error "未检测到 systemd/OpenRC，无法管理服务 $name"
        return 1
    fi
}

# The shortcut must resolve through the symlink so sbox.sh can find its
# src/ modules next to the real file, wherever it was installed.
sbox_install_shortcut() {
    local target="${1:-$SBOX_ROOT/sbox.sh}"
    local dir
    dir="$(dirname -- "$SBOX_SHORTCUT_PATH")"
    sbox_ensure_dir "$dir" 755 || return 1
    chmod +x -- "$target" 2>/dev/null || true
    ln -sfn -- "$target" "$SBOX_SHORTCUT_PATH"
}

sbox_remove_shortcut() {
    # Only remove our own symlink, never a foreign file named sbox.
    if [[ -L "$SBOX_SHORTCUT_PATH" ]]; then
        rm -f -- "$SBOX_SHORTCUT_PATH"
    fi
}
