#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# SBox terminal UI: Gum widgets with a plain-text fallback.
# Every prompt renders to stderr and returns its value on stdout, so
# callers can capture results with $(...) without swallowing the UI.
# Gum is an enhancement only: SBOX_NO_GUM=1, a pipe, or a failed Gum
# install must never block the menu.

if [[ -n "${_SBOX_UI_LOADED:-}" ]]; then
    return 0
fi
_SBOX_UI_LOADED=1

# ui.sh is usable standalone in tests; pull in common.sh if the entry
# point has not already sourced it.
if [[ -z "${_SBOX_COMMON_LOADED:-}" ]]; then
    _sbox_ui_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    # shellcheck disable=SC1091
    source "$_sbox_ui_dir/../core/common.sh"
    unset _sbox_ui_dir
fi

SBOX_GUM_BIN="${SBOX_GUM_BIN:-gum}"
# Empty means "resolve the latest release at install time"; pinning a
# version here would rot and break fresh installs after each release.
SBOX_GUM_VERSION="${SBOX_GUM_VERSION:-}"

ui_has_gum() {
    [[ -z "${SBOX_NO_GUM:-}" ]] && sbox_command_exists "$SBOX_GUM_BIN"
}

ui_gum_version() {
    ui_has_gum || return 1
    "$SBOX_GUM_BIN" --version 2>/dev/null | awk '{print $3}'
}

# Gum needs a real terminal; under a pipe its widgets would hang or
# corrupt captured output, so fall back to text there.
ui_use_gum() {
    ui_has_gum &&
        { [[ -t 0 && -t 2 ]] || [[ "${SBOX_UI_FORCE_GUM:-}" == "1" ]]; }
}

_ui_gum_latest_version() {
    local location
    location="$(curl -fsSLI --proto '=https' --connect-timeout 10 \
        "https://github.com/charmbracelet/gum/releases/latest" 2>/dev/null |
        grep -i '^location:' | tail -n 1 | tr -d '\r')"
    location="${location##*/v}"
    sbox_validate_version "$location" || return 1
    printf '%s\n' "$location"
}

# Best-effort Gum install. Any failure leaves the text UI in place;
# this function must never abort an install or the menu.
ui_ensure_gum() {
    ui_has_gum && return 0
    [[ -n "${SBOX_NO_GUM:-}" ]] && return 1
    # Do not retry a failed download on every menu launch.
    local stamp="$SBOX_HOME/.gum-install-failed"
    if [[ -e "$stamp" && -z "${SBOX_FORCE_GUM_INSTALL:-}" ]]; then
        return 1
    fi
    [[ -n "$SBOX_ARCH" ]] || _sbox_detect_arch_impl
    local gum_arch=""
    case "$SBOX_ARCH" in
    amd64) gum_arch="x86_64" ;;
    arm64) gum_arch="arm64" ;;
    armv7) gum_arch="armv7" ;;
    *) return 1 ;;
    esac

    local version="${SBOX_GUM_VERSION:-}"
    if [[ -z "$version" ]]; then
        version="$(_ui_gum_latest_version)" || version=""
    fi
    if [[ -z "$version" ]]; then
        sbox_log_debug "无法确定 Gum 版本，使用纯文本界面"
        return 1
    fi

    local asset="gum_${version}_Linux_${gum_arch}.tar.gz"
    local base="https://github.com/charmbracelet/gum/releases/download/v${version}"
    local tmp_dir
    tmp_dir="$(mktemp -d)" || return 1

    local ok=1
    if sbox_download "$base/checksums.txt" "$tmp_dir/checksums.txt" &&
        sbox_download "$base/$asset" "$tmp_dir/$asset"; then
        local expected
        expected="$(awk -v a="$asset" '$2 == a {print $1}' \
            "$tmp_dir/checksums.txt")"
        if [[ -n "$expected" ]] &&
            sbox_verify_sha256 "$tmp_dir/$asset" "$expected" &&
            tar -xzf "$tmp_dir/$asset" -C "$tmp_dir" 2>/dev/null; then
            local binary dest
            binary="$(find "$tmp_dir" -type f -name gum | head -n 1)"
            if [[ -n "$binary" ]]; then
                if [[ -w /usr/local/bin ]]; then
                    dest="/usr/local/bin/gum"
                else
                    dest="$SBOX_HOME/bin/gum"
                    sbox_ensure_dir "$SBOX_HOME/bin" 755
                fi
                if install -m 755 -- "$binary" "$dest" 2>/dev/null; then
                    SBOX_GUM_BIN="$dest"
                    ok=0
                fi
            fi
        fi
    fi
    rm -rf -- "$tmp_dir"

    if ((ok != 0)); then
        sbox_log_debug "Gum 安装失败，使用纯文本界面"
        if [[ -d "$SBOX_HOME" && -w "$SBOX_HOME" ]]; then
            touch "$stamp" 2>/dev/null || true
        fi
        return 1
    fi
    rm -f -- "$stamp"
    sbox_log_debug "Gum $(ui_gum_version) 已就绪"
}

# Plain log lines for modules written against ui_info/ui_warn/ui_error.
ui_info() { printf '%s\n' "$*" >&2; }
ui_warn() { printf '警告：%s\n' "$*" >&2; }
ui_error() { printf '错误：%s\n' "$*" >&2; }
ui_success() { printf '%s\n' "$*" >&2; }

ui_clear() {
    if [[ -t 1 && -z "${SBOX_NO_CLEAR:-}" ]]; then
        clear 2>/dev/null || printf '\033[H\033[2J'
    fi
}

ui_title() {
    local text="$1"
    if ui_use_gum; then
        "$SBOX_GUM_BIN" style --bold --foreground 212 "$text" >&2
    else
        printf '%s%s%s\n' "$SBOX_C_BOLD$SBOX_C_CYAN" "$text" \
            "$SBOX_C_RESET" >&2
    fi
}

ui_heading() {
    printf '\n%s%s%s\n' "$SBOX_C_BOLD" "$1" "$SBOX_C_RESET" >&2
}

ui_text() {
    printf '%s\n' "$1" >&2
}

ui_hr() {
    printf '%s\n' "────────────────────────────────────────" >&2
}

# Usage: ui_badge <ok|warn|error|info|muted> <text>
ui_badge() {
    local kind="$1" text="$2" color symbol
    case "$kind" in
    ok) color="$SBOX_C_GREEN" symbol="●" ;;
    warn) color="$SBOX_C_YELLOW" symbol="●" ;;
    error) color="$SBOX_C_RED" symbol="●" ;;
    info) color="$SBOX_C_BLUE" symbol="●" ;;
    *) color="$SBOX_C_DIM" symbol="○" ;;
    esac
    printf '%s%s%s %s\n' "$color" "$symbol" "$SBOX_C_RESET" "$text" >&2
}

ui_kv() {
    printf '  %s: %s\n' "$1" "$2" >&2
}

# Read one line for prompts. Interactive use reads the terminal;
# piped stdin is honored so menus stay scriptable in tests.
_ui_read_line() {
    local var_name="$1" prompt="${2:-}"
    local value=""
    if [[ -t 0 ]]; then
        IFS= read -r -e -p "$prompt" value || return 1
    else
        printf '%s' "$prompt" >&2
        IFS= read -r value || return 1
    fi
    printf -v "$var_name" '%s' "$value"
}

# Usage: choice="$(ui_choose "标题" "选项一" "选项二" ...)"
# Prints the selected option text; returns 1 on cancel/EOF.
ui_choose() {
    local prompt="$1"
    shift
    (($# > 0)) || return 1
    if ui_use_gum; then
        local selected height=$(($# + 2))
        [[ $height -gt 22 ]] && height=22
        selected="$("$SBOX_GUM_BIN" choose \
            --header "${prompt}（↑↓ 选择，Enter 确认，Esc 返回）" \
            --cursor "❯ " --height "$height" \
            --cursor.foreground 212 --selected.foreground 212 \
            --header.foreground 99 --item.foreground 252 "$@")" ||
            return 1
        printf '%s\n' "$selected"
        return 0
    fi
    local -a options=("$@")
    local i answer
    ui_heading "$prompt"
    printf '%s\n' "────────────────────────────────────────" >&2
    for i in "${!options[@]}"; do
        printf '  %s%2d.%s %s\n' "$SBOX_C_BOLD$SBOX_C_CYAN" \
            "$((i + 1))" "$SBOX_C_RESET" "${options[$i]}" >&2
    done
    printf '%s\n' "────────────────────────────────────────" >&2
    while true; do
        _ui_read_line answer "请输入序号: " || return 1
        if [[ "$answer" =~ ^[0-9]+$ ]] &&
            ((10#$answer >= 1 && 10#$answer <= ${#options[@]})); then
            printf '%s\n' "${options[$((10#$answer - 1))]}"
            return 0
        fi
        sbox_log_warn "输入无效，请输入 1-${#options[@]}"
    done
}

# Usage: ui_multi_choose "标题" "选项..." — one selected option per line.
ui_multi_choose() {
    local prompt="$1"
    shift
    (($# > 0)) || return 1
    if ui_use_gum; then
        "$SBOX_GUM_BIN" choose --no-limit \
            --header "${prompt}（空格多选，Enter 确认）" \
            --cursor "❯ " --cursor.foreground 212 \
            --selected.foreground 212 --header.foreground 99 \
            --item.foreground 252 "$@"
        return $?
    fi
    local -a options=("$@")
    local i answer token
    ui_heading "$prompt"
    for i in "${!options[@]}"; do
        printf '  %d) %s\n' "$((i + 1))" "${options[$i]}" >&2
    done
    while true; do
        _ui_read_line answer "请输入序号（空格分隔，回车确认）: " || return 1
        [[ -z "${answer// /}" ]] && return 0
        local valid=1
        local -a picked=()
        for token in $answer; do
            if [[ "$token" =~ ^[0-9]+$ ]] &&
                ((10#$token >= 1 && 10#$token <= ${#options[@]})); then
                picked+=("${options[$((10#$token - 1))]}")
            else
                valid=0
            fi
        done
        if ((valid == 1)); then
            printf '%s\n' "${picked[@]}"
            return 0
        fi
        sbox_log_warn "输入无效，请输入 1-${#options[@]} 内的序号"
    done
}

# Usage: value="$(ui_input "提示" [默认值])"
ui_input() {
    local prompt="$1" default="${2:-}"
    if ui_use_gum; then
        local value
        if [[ -n "$default" ]]; then
            value="$("$SBOX_GUM_BIN" input --header "$prompt" \
                --value "$default" --prompt "> ")" || return 1
        else
            value="$("$SBOX_GUM_BIN" input --header "$prompt" \
                --prompt "> ")" || return 1
        fi
        printf '%s\n' "${value:-$default}"
        return 0
    fi
    local answer label="$prompt"
    [[ -n "$default" ]] && label="$prompt [$default]"
    _ui_read_line answer "$label: " || return 1
    printf '%s\n' "${answer:-$default}"
}

# Usage: secret="$(ui_input_password "提示")"
ui_input_password() {
    local prompt="$1"
    if ui_use_gum; then
        "$SBOX_GUM_BIN" input --password --header "$prompt" --prompt "> "
        return $?
    fi
    local answer=""
    if [[ -t 0 ]]; then
        IFS= read -r -s -p "$prompt: " answer || return 1
        printf '\n' >&2
    else
        printf '%s: ' "$prompt" >&2
        IFS= read -r answer || return 1
    fi
    printf '%s\n' "$answer"
}

# Usage: ui_confirm "提示" [yes|no] — returns 0 for yes, 1 for no.
ui_confirm() {
    local prompt="$1" default="${2:-no}"
    if ui_use_gum; then
        if [[ "$default" == "yes" ]]; then
            "$SBOX_GUM_BIN" confirm --default=true "$prompt"
        else
            "$SBOX_GUM_BIN" confirm --default=false "$prompt"
        fi
        return $?
    fi
    local hint="[y/N]" answer
    [[ "$default" == "yes" ]] && hint="[Y/n]"
    while true; do
        _ui_read_line answer "$prompt $hint " || return 1
        if [[ -z "$answer" ]]; then
            [[ "$default" == "yes" ]]
            return $?
        fi
        case "${answer,,}" in
        y | yes) return 0 ;;
        n | no) return 1 ;;
        *) sbox_log_warn "请输入 y 或 n" ;;
        esac
    done
}

# Usage: ui_spin "标题" -- command args...
# The command's exit code is preserved; its output stays visible
# because install failures are undebuggable behind a spinner.
ui_spin() {
    local title="$1"
    shift
    [[ "${1:-}" == "--" ]] && shift
    (($# > 0)) || return 1
    if ui_use_gum; then
        "$SBOX_GUM_BIN" spin --show-output --title "$title" -- "$@"
        return $?
    fi
    printf '%s…\n' "$title" >&2
    "$@"
    local code=$?
    if ((code == 0)); then
        ui_badge ok "$title 完成"
    else
        ui_badge error "$title 失败（退出码 $code）"
    fi
    return "$code"
}

ui_pause() {
    local prompt="${1:-按回车返回}"
    [[ -t 0 ]] || return 0
    local _
    _ui_read_line _ "$prompt" || true
}

# Dashboard is rendered from local state only. Probing the network on
# every menu redraw made the reference script slow and flaky offline.
# Extra lines may be passed as arguments for module status.
ui_dashboard() {
    [[ -n "$SBOX_OS_ID" && -n "$SBOX_ARCH_RAW" ]] || sbox_detect_all
    local core_version service_state
    core_version="$(sbox_core_version)"
    if sbox_service_is_active; then
        service_state="运行中"
    elif [[ -e "$SBOX_SERVER_CONFIG" ]]; then
        service_state="已安装，未运行"
    else
        service_state="未安装"
    fi

    local content=""
    content+="SBox v$(sbox_version)  ·  sing-box 一键管理"$'\n'
    content+="系统: $SBOX_OS_NAME $SBOX_OS_VERSION ($SBOX_ARCH_RAW)"
    content+="  内核: $SBOX_KERNEL_VERSION"$'\n'
    content+="初始化: $SBOX_INIT  虚拟化: $SBOX_VIRT"
    content+="  状态目录: $SBOX_HOME"$'\n'
    content+="sing-box: ${core_version:-未安装}  服务: $service_state"
    local line
    for line in "$@"; do
        content+=$'\n'"$line"
    done

    if ui_use_gum; then
        "$SBOX_GUM_BIN" style --border rounded --border-foreground 212 \
            --padding "0 1" "$content" >&2
    else
        # Left border only: padding CJK text to a right border would
        # need display-width math that printf cannot do correctly.
        printf '%s╭─ SBox%s\n' "$SBOX_C_CYAN" "$SBOX_C_RESET" >&2
        while IFS= read -r line; do
            printf '%s│%s %s\n' "$SBOX_C_CYAN" "$SBOX_C_RESET" "$line" >&2
        done <<<"$content"
        printf '%s╰─%s\n' "$SBOX_C_CYAN" "$SBOX_C_RESET" >&2
    fi
}
