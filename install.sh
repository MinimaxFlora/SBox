#!/usr/bin/env bash
# SBox-233 installer. Independent implementation inspired by 233boy/sing-box
# (GPL-3.0); no reference code is copied. Licensed under GPL-3.0, see LICENSE.

SB233_REPO="MinimaxFlora/SBox-233"
SB233_ETC="${SB233_ETC:-/etc/sing-box}"
SB233_CADDY_ETC="${SB233_CADDY_ETC:-/etc/caddy}"
SB233_LOCAL_BIN="${SB233_LOCAL_BIN:-/usr/local/bin}"
SB233_LOG_DIR="${SB233_LOG_DIR:-/var/log/sing-box}"
SB233_SYSTEMD_DIR="${SB233_SYSTEMD_DIR:-/lib/systemd/system}"
SB233_INITD_DIR="${SB233_INITD_DIR:-/etc/init.d}"
SB233_BASHRC="${SB233_BASHRC:-/root/.bashrc}"
SB233_GITHUB_API="${SB233_GITHUB_API:-https://api.github.com}"
SB233_LANG="${SB233_LANG:-en}"
declare -A SB233_MSG=()

# Only installer strings are embedded so the one-line install stays standalone.
sb233_load_lang() {
    SB233_LANG="$1"
    SB233_MSG=()
    local key fa en zh ru
    while IFS='|' read -r key fa en zh ru; do
        [[ -z "$key" ]] && continue
        case "$SB233_LANG" in
        fa) SB233_MSG["$key"]="$fa" ;;
        zh) SB233_MSG["$key"]="$zh" ;;
        ru) SB233_MSG["$key"]="$ru" ;;
        *) SB233_MSG["$key"]="$en" ;;
        esac
    done <<'SB233_I18N'
channel_stable|پایدار (stable)|Stable|正式版 (stable)|Стабильный (stable)
channel_beta|آزمایشی (beta)|Beta|测试版 (beta)|Тестовый (beta)
prompt_select|لطفاً انتخاب کنید (%s): |Please select (%s): |请选择 (%s): |Выберите (%s): 
failed|ناموفق بود|Failed|失败了|Не удалось
err_root|لطفاً با کاربر root اجرا کنید|Please run as root|请使用 root 用户运行|Запустите от имени root
err_arch|معماری پشتیبانی نمی‌شود: %s|Unsupported architecture: %s|不支持的架构：%s|Неподдерживаемая архитектура: %s
err_pkgmgr|مدیر بسته پشتیبانی‌شده‌ای یافت نشد (apt-get/yum/zypper/apk)|No supported package manager found (apt-get/yum/zypper/apk)|找不到支持的包管理器 (apt-get/yum/zypper/apk)|Не найден поддерживаемый менеджер пакетов (apt-get/yum/zypper/apk)
err_init|systemd یا OpenRC یافت نشد|Neither systemd nor OpenRC was found|找不到 systemd 或 OpenRC|Не найдены ни systemd, ни OpenRC
err_already|قبلاً نصب شده است، برای نصب مجدد از reinstall استفاده کنید|Already installed, use reinstall to install again|已经安装过了，重新安装请用 reinstall|Уже установлено, для переустановки используйте reinstall
err_unknown_arg|آرگومان ناشناخته: %s|Unknown argument: %s|未知参数：%s|Неизвестный аргумент: %s
err_download|دانلود ناموفق بود: %s|Download failed: %s|下载失败：%s|Не удалось скачать: %s
choose_language|لطفاً زبان را انتخاب کنید / Please choose a language:|Please choose a language / لطفاً زبان را انتخاب کنید:|请选择语言 / Please choose a language:|Выберите язык / Please choose a language:
choose_channel|کانال هسته را انتخاب کنید:|Choose the core channel:|请选择核心通道：|Выберите канал ядра:
install_welcome|به نصب‌کننده SBox-233 خوش آمدید!|Welcome to the SBox-233 installer!|欢迎来到 SBox-233 安装脚本世界哒！|Добро пожаловать в установщик SBox-233!
installing|در حال نصب %s...|Installing %s...|正在安装 %s，请稍候...|Установка: %s...
install_done|نصب انجام شد، گره پیش‌فرض Hysteria2 در بالا نشان داده شد|Installation finished, the default Hysteria2 node is shown above|安装完成，默认 Hysteria2 节点见上方|Установка завершена, узел Hysteria2 по умолчанию показан выше
install_help|کاربرد: install.sh [-f core.tar.gz] [-v version] [-l] [-p proxy] [--channel stable/beta] [--beta]|Usage: install.sh [-f core.tar.gz] [-v version] [-l] [-p proxy] [--channel stable/beta] [--beta]|用法: install.sh [-f core.tar.gz] [-v version] [-l] [-p proxy] [--channel stable/beta] [--beta]|Использование: install.sh [-f core.tar.gz] [-v version] [-l] [-p proxy] [--channel stable/beta] [--beta]
SB233_I18N
}

msg() {
    local key="$1"
    shift
    local fmt="${SB233_MSG[$key]:-$key}"
    # shellcheck disable=SC2059
    printf "$fmt" "$@"
}

print_separator() {
    echo -e "\033[34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
}
ui_info() { echo -e "\033[36m$*\033[0m"; }
ui_ok() { echo -e "\033[1;32m✔ $*\033[0m"; }
ui_warn() { echo -e "\033[33m⚠ $*\033[0m"; }
ui_err() { echo -e "\033[31m✘ $*\033[0m" >&2; }
ui_menu_item() { printf '\033[33m%2s. %s %s\033[0m\n' "$1" "$2" "$3"; }
ui_prompt() { echo -n -e "\033[36m$1\033[0m"; }

CORE_FILE="" CORE_VERSION="" LOCAL_INSTALL=0 CHANNEL="stable" CHANNEL_SET=0

usage() {
    msg install_help
    echo
    echo "  -f, --core-file <path>     local sing-box tar.gz"
    echo "  -v, --core-version <ver>   core version, e.g. v1.14.9"
    echo "  -l, --local-install        use script files from the current directory"
    echo "  -p, --proxy <addr>         http/socks5 proxy for downloads"
    echo "      --channel stable/beta  core channel (default stable)"
    echo "      --beta                 same as --channel beta"
    echo "  -h, --help                 this help"
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
        -f | --core-file)
            CORE_FILE="${2:-}"
            shift 2
            ;;
        -v | --core-version)
            CORE_VERSION="${2:-}"
            shift 2
            ;;
        -l | --local-install)
            LOCAL_INSTALL=1
            shift
            ;;
        -p | --proxy)
            export https_proxy="${2:-}" http_proxy="${2:-}"
            shift 2
            ;;
        --channel)
            CHANNEL="${2:-}"
            CHANNEL_SET=1
            shift 2
            ;;
        --beta)
            CHANNEL="beta"
            CHANNEL_SET=1
            shift
            ;;
        --stable)
            CHANNEL="stable"
            CHANNEL_SET=1
            shift
            ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            ui_err "$(msg err_unknown_arg "$1")"
            usage
            exit 1
            ;;
        esac
    done
    if [[ -n "$CORE_FILE" && -n "$CORE_VERSION" ]]; then
        ui_err "$(msg err_unknown_arg "-f + -v")"
        exit 1
    fi
    case "$CHANNEL" in
    stable | beta) ;;
    *)
        ui_err "$(msg err_unknown_arg "$CHANNEL")"
        exit 1
        ;;
    esac
}

choose_language() {
    ui_info "$(msg choose_language)"
    ui_menu_item 1 "🇮🇷" "فارسی (fa)"
    ui_menu_item 2 "🇬🇧" "English (en)"
    ui_menu_item 3 "🇨🇳" "中文 (zh)"
    ui_menu_item 4 "🇷🇺" "Русский (ru)"
    local choice
    ui_prompt "$(msg prompt_select "1-4")"
    IFS= read -r choice || choice=""
    case "$choice" in
    1) sb233_load_lang fa ;;
    3) sb233_load_lang zh ;;
    4) sb233_load_lang ru ;;
    *) sb233_load_lang en ;;
    esac
}

choose_channel() {
    ui_info "$(msg choose_channel)"
    ui_menu_item 1 "🚀" "$(msg channel_stable)"
    ui_menu_item 2 "🧪" "$(msg channel_beta)"
    local choice
    ui_prompt "$(msg prompt_select "1-2")"
    IFS= read -r choice || choice=""
    if [[ "$choice" == 2 ]]; then
        CHANNEL="beta"
    else
        CHANNEL="stable"
    fi
}

fetch() {
    local url="$1" dest="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 -o "$dest" "$url"
    elif command -v wget >/dev/null 2>&1; then
        wget -q -t 3 -O "$dest" "$url"
    else
        return 1
    fi
}

fetch_stdout() {
    local url="$1"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 3 "$url"
    elif command -v wget >/dev/null 2>&1; then
        wget -q -t 3 -O - "$url"
    else
        return 1
    fi
}

pkg_manager() {
    local pm
    for pm in apt-get yum zypper apk; do
        if command -v "$pm" >/dev/null 2>&1; then
            echo "$pm"
            return 0
        fi
    done
    return 1
}

install_deps() {
    local pm="$1"
    ui_info "$(msg installing "wget tar bash jq")"
    case "$pm" in
    apt-get)
        if ! apt-get update -qq || ! apt-get install -y -qq wget tar bash jq curl; then
            apt-get update -qq
            apt-get install -y wget tar bash jq curl
        fi
        ;;
    yum)
        yum install -y epel-release >/dev/null 2>&1 || true
        yum install -y wget tar bash jq curl
        ;;
    zypper)
        zypper refresh >/dev/null 2>&1 || true
        zypper install -y wget tar bash jq curl
        ;;
    apk)
        apk add --no-cache wget tar bash jq curl gcompat
        ;;
    esac
}

channel_tag() {
    local channel="$1" tag
    if [[ "$channel" == beta ]]; then
        tag="$(fetch_stdout "$SB233_GITHUB_API/repos/SagerNet/sing-box/releases?per_page=30" 2>/dev/null |
            jq -r '[.[] | select(.prerelease==true)][0].tag_name // empty')"
    else
        tag="$(fetch_stdout "$SB233_GITHUB_API/repos/SagerNet/sing-box/releases/latest" 2>/dev/null |
            jq -r '.tag_name // empty')"
    fi
    [[ -n "$tag" ]] || return 1
    echo "$tag"
}

write_service() {
    local exec_cmd="$SB233_ETC/bin/sing-box run -c $SB233_ETC/config.json -C $SB233_ETC/conf"
    if command -v systemctl >/dev/null 2>&1 || [[ "${SB233_INIT:-}" == systemd ]]; then
        mkdir -p "$SB233_SYSTEMD_DIR"
        cat >"$SB233_SYSTEMD_DIR/sing-box.service" <<EOF
[Unit]
Description=sing-box service
After=network.target nss-lookup.target

[Service]
Type=simple
User=root
ExecStart=$exec_cmd
Restart=on-failure
RestartPreventExitStatus=23
LimitNOFILE=1048576
PrivateTmp=true
ProtectSystem=full

[Install]
WantedBy=multi-user.target
EOF
        if [[ "${SB233_NO_SERVICE:-0}" != 1 ]]; then
            systemctl daemon-reload >/dev/null 2>&1 || true
            systemctl enable sing-box >/dev/null 2>&1 || true
        fi
    else
        mkdir -p "$SB233_INITD_DIR"
        cat >"$SB233_INITD_DIR/sing-box" <<EOF
#!/sbin/openrc-run
name="sing-box"
description="sing-box service"
command="$SB233_ETC/bin/sing-box"
command_args="run -c $SB233_ETC/config.json -C $SB233_ETC/conf"
command_background=true
pidfile="/run/\${RC_SVCNAME}.pid"
output_log="$SB233_LOG_DIR/sing-box.log"
error_log="$SB233_LOG_DIR/sing-box-error.log"
depend() { need net; }
EOF
        chmod +x "$SB233_INITD_DIR/sing-box"
        if [[ "${SB233_NO_SERVICE:-0}" != 1 ]]; then
            rc-update add sing-box default >/dev/null 2>&1 || true
        fi
    fi
}

main() {
    sb233_load_lang "$SB233_LANG"
    parse_args "$@"
    if [[ -t 0 && -z "${SB233_LANG_SET:-}" ]]; then
        choose_language
    fi
    if [[ -t 0 && "$CHANNEL_SET" != 1 && -z "$CORE_VERSION" && -z "$CORE_FILE" ]]; then
        choose_channel
    fi
    if [[ -t 0 ]]; then
        clear
    fi
    print_separator
    echo -e "\033[1;35m(☆ω☆)✧*｡ $(msg install_welcome) ✧*｡(☆ω☆)\033[0m"
    print_separator

    if [[ "$EUID" != 0 && "${SB233_ALLOW_NONROOT:-0}" != 1 ]]; then
        ui_err "$(msg err_root)"
        exit 1
    fi
    local arch
    case "$(uname -m)" in
    x86_64 | amd64) arch=amd64 ;;
    aarch64 | arm64 | armv8*) arch=arm64 ;;
    *)
        ui_err "$(msg err_arch "$(uname -m)")"
        exit 1
        ;;
    esac
    local pm=""
    if [[ "${SB233_SKIP_DEPS:-0}" != 1 ]]; then
        pm="$(pkg_manager)" || {
            ui_err "$(msg err_pkgmgr)"
            exit 1
        }
    fi
    if [[ "${SB233_SKIP_DEPS:-0}" != 1 ]] &&
        ! command -v systemctl >/dev/null 2>&1 &&
        ! command -v rc-service >/dev/null 2>&1; then
        ui_err "$(msg err_init)"
        exit 1
    fi
    if [[ -e "$SB233_LOCAL_BIN/sing-box" && -d "$SB233_ETC/bin" &&
        -d "$SB233_ETC/sh" && -d "$SB233_ETC/conf" &&
        "${SB233_FORCE_INSTALL:-0}" != 1 ]]; then
        ui_err "$(msg err_already)"
        exit 1
    fi
    if [[ "$LOCAL_INSTALL" == 1 && (! -f ./src/core.sh && ! -f ./sing-box.sh) ]]; then
        ui_err "$(msg err_unknown_arg "--local-install")"
        exit 1
    fi

    local tmp
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT

    # Without NTP the core clock can drift and TLS/Reality handshakes fail.
    local ntp_fallback=0
    if command -v timedatectl >/dev/null 2>&1 && [[ "${SB233_NO_SERVICE:-0}" != 1 ]]; then
        timedatectl set-ntp true >/dev/null 2>&1 || ntp_fallback=1
    fi

    if [[ "${SB233_SKIP_DEPS:-0}" != 1 ]]; then
        install_deps "$pm" || ui_warn "$(msg failed)"
    fi

    # Core: local package, pinned version, or the selected channel's latest.
    ui_info "$(msg installing "sing-box core ($CHANNEL)")"
    if [[ -n "$CORE_FILE" ]]; then
        if ! tar -tzf "$CORE_FILE" | grep -q 'sing-box$'; then
            ui_err "$(msg err_download "$CORE_FILE")"
            exit 1
        fi
        cp "$CORE_FILE" "$tmp/core.tar.gz"
    else
        local version="$CORE_VERSION"
        if [[ -z "$version" ]]; then
            version="$(channel_tag "$CHANNEL")" || {
                ui_err "$(msg err_download sing-box)"
                exit 1
            }
        fi
        [[ "$version" == v* ]] || version="v$version"
        if ! fetch "https://github.com/SagerNet/sing-box/releases/download/${version}/sing-box-${version#v}-linux-${arch}.tar.gz" "$tmp/core.tar.gz"; then
            ui_err "$(msg err_download sing-box)"
            exit 1
        fi
    fi

    # Script package: local directory, release asset, or branch archive.
    ui_info "$(msg installing "SBox-233 script")"
    if [[ "$LOCAL_INSTALL" == 1 ]]; then
        mkdir -p "$tmp/script"
        cp -r ./sing-box.sh ./install.sh ./src "$tmp/script/" 2>/dev/null || true
        [[ -f "$tmp/script/README.md" ]] || cp ./README.md ./LICENSE "$tmp/script/" 2>/dev/null || true
    else
        local tag=""
        tag="$(fetch_stdout "$SB233_GITHUB_API/repos/${SB233_REPO}/releases/latest" 2>/dev/null |
            jq -r '.tag_name // empty')"
        if [[ -n "$tag" ]] &&
            fetch "https://github.com/${SB233_REPO}/releases/download/${tag}/code.tar.gz" "$tmp/code.tar.gz"; then
            mkdir -p "$tmp/script"
            if tar -tzf "$tmp/code.tar.gz" | grep -qE '^[^/]+/sing-box\.sh$'; then
                tar -xzf "$tmp/code.tar.gz" -C "$tmp/script" --strip-components 1
            else
                tar -xzf "$tmp/code.tar.gz" -C "$tmp/script"
            fi
        elif fetch "https://github.com/${SB233_REPO}/archive/refs/heads/main.tar.gz" "$tmp/code.tar.gz"; then
            mkdir -p "$tmp/script"
            tar -xzf "$tmp/code.tar.gz" -C "$tmp/script" --strip-components 1
        else
            ui_err "$(msg err_download script)"
            exit 1
        fi
    fi

    # jq is a hard dependency of every config operation; fetch a pinned build if absent.
    if ! command -v jq >/dev/null 2>&1; then
        ui_info "$(msg installing jq)"
        if fetch "https://github.com/jqlang/jq/releases/download/jq-1.7.1/jq-linux-${arch}" "$tmp/jq"; then
            install -m 755 "$tmp/jq" /usr/bin/jq
        else
            ui_err "$(msg err_download jq)"
            exit 1
        fi
    fi

    local public_ip=""
    public_ip="$(curl -fsSL -4 --max-time 5 https://one.one.one.one/cdn-cgi/trace 2>/dev/null |
        sed -n 's/^ip=//p' | head -1)"
    if [[ -z "$public_ip" && -z "${SB233_PUBLIC_IP:-}" && "${SB233_SKIP_IP_CHECK:-0}" != 1 ]]; then
        ui_warn "$(msg err_download IP)"
    fi

    mkdir -p "$SB233_ETC/bin" "$SB233_ETC/sh" "$SB233_ETC/conf" "$SB233_LOG_DIR" "$SB233_LOCAL_BIN"
    tar -xzf "$tmp/core.tar.gz" -C "$SB233_ETC/bin" --strip-components 1
    chmod +x "$SB233_ETC/bin/sing-box" 2>/dev/null || true
    cp -r "$tmp/script/." "$SB233_ETC/sh/"
    chmod +x "$SB233_ETC/sh/sing-box.sh" "$SB233_ETC/sh/install.sh" 2>/dev/null || true
    printf '%s\n' "$SB233_LANG" >"$SB233_ETC/lang"
    printf '%s\n' "$CHANNEL" >"$SB233_ETC/channel"

    ln -sf "$SB233_ETC/sh/sing-box.sh" "$SB233_LOCAL_BIN/sing-box"
    ln -sf "$SB233_ETC/sh/sing-box.sh" "$SB233_LOCAL_BIN/sb"
    touch "$SB233_BASHRC"
    grep -q 'alias sb=' "$SB233_BASHRC" 2>/dev/null ||
        echo "alias sb='$SB233_LOCAL_BIN/sing-box'" >>"$SB233_BASHRC"
    grep -q 'alias sing-box=' "$SB233_BASHRC" 2>/dev/null ||
        echo "alias sing-box='$SB233_LOCAL_BIN/sing-box'" >>"$SB233_BASHRC"

    write_service
    SB233_NTP_FALLBACK="$ntp_fallback" "$SB233_ETC/sh/sing-box.sh" fix-config.json >/dev/null
    # Default node matches the reference: one Hysteria2 node, ready to share.
    # First direct-TLS node also asks the certificate type when interactive.
    "$SB233_ETC/sh/sing-box.sh" add hy2
    ui_ok "$(msg install_done)"
}

main "$@"
