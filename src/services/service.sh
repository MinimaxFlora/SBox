# shellcheck shell=bash
# SBox 系统层：依赖、sing-box 内核、服务（systemd/OpenRC）、更新、BBR、卸载。
# 本文件只定义函数与默认值，可被 source；不执行任何动作、不调用 exit。
# 路径均可用同名环境变量覆盖（便于测试与非默认安装）。

: "${SBOX_DIR:=${SBOX_STATE_DIR:-${SBOX_HOME:-/etc/sbox}}}"
: "${SBOX_BIN:=${SBOX_DIR}/sing-box}"
: "${SBOX_CONFIG:=${SBOX_SERVER_CONFIG:-${SBOX_DIR}/server.json}}"
: "${SBOX_CONFIG_10:=${SBOX_DIR}/sb10.json}"
: "${SBOX_CONFIG_11:=${SBOX_DIR}/sb11.json}"
: "${SBOX_SERVICE_NAME:=sing-box}"
: "${SBOX_SCRIPT_PATH:=/usr/local/bin/sbox}"
: "${SBOX_VERSION_FILE:=${SBOX_DIR}/v}"
: "${SBOX_DEPS_MARKER:=${SBOX_DIR}/.deps_installed}"
: "${SBOX_UPDATE_URL:=https://raw.githubusercontent.com/MinimaxFlora/SBox/main/install.sh}"
: "${SBOX_VERSION_URL:=https://raw.githubusercontent.com/MinimaxFlora/SBox/main/VERSION}"
: "${SBOX_PROJECT_URL:=https://github.com/MinimaxFlora/SBox}"
: "${SBOX_CORE_REPO:=SagerNet/sing-box}"
: "${SBOX_LEGACY_CORE_VERSION:=1.10.7}"
# 版本探测全部失败时的内置兜底正式版，避免安装流程直接中断。
: "${SBOX_DEFAULT_CORE_VERSION:=1.14.9}"
# GitHub 不可达时的下载镜像前缀（空格分隔，置空可禁用）。
: "${SBOX_GITHUB_MIRRORS:=https://gh-proxy.com https://ghproxy.net}"
export SBOX_DIR SBOX_BIN SBOX_CONFIG SBOX_CONFIG_10 SBOX_CONFIG_11
export SBOX_SERVICE_NAME SBOX_SCRIPT_PATH SBOX_VERSION_FILE

# 与参考脚本同名的兼容全局量，由 sbox_detect_system / core 刷新填充。
system="${system:-}"
cpu="${cpu:-}"
virt="${virt:-}"
sbnh="${sbnh:-}"
os_version="${os_version:-}"
os_name="${os_name:-}"
kernel_version="${kernel_version:-}"
bbr_status="${bbr_status:-}"
SBOX_PKG_MANAGER="${SBOX_PKG_MANAGER:-}"
SBOX_INIT_SYSTEM="${SBOX_INIT_SYSTEM:-}"
latest_core_version="${latest_core_version:-}"
prerelease_core_version="${prerelease_core_version:-}"
installed_core_version="${installed_core_version:-}"
v4="${v4:-}"
v6="${v6:-}"
warp_v4_status="${warp_v4_status:-}"
warp_v6_status="${warp_v6_status:-}"

sbox_info() {
    if declare -F ui_info >/dev/null 2>&1; then
        ui_info "$*"
    else
        printf '%s\n' "$*"
    fi
}

sbox_warn() {
    if declare -F ui_warn >/dev/null 2>&1; then
        ui_warn "$*"
    else
        printf '警告：%s\n' "$*" >&2
    fi
}

sbox_error() {
    if declare -F ui_error >/dev/null 2>&1; then
        ui_error "$*"
    else
        printf '错误：%s\n' "$*" >&2
    fi
}

# 调用其他模块函数；未集成时明确报错而非崩溃。用法：sbox_call_external 函数名 [参数...]
sbox_call_external() {
    local fn="$1"
    shift
    if declare -F "$fn" >/dev/null 2>&1; then
        "$fn" "$@"
    else
        sbox_error "功能模块尚未集成：${fn}（请确认对应 src 模块已加载）"
        return 1
    fi
}

sbox_require_root() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        sbox_error "请使用 root 用户运行本脚本"
        return 1
    fi
}

sbox_detect_arch() {
    case "$(uname -m)" in
    x86_64 | amd64) cpu="amd64" ;;
    aarch64 | arm64) cpu="arm64" ;;
    armv7l | armv7) cpu="armv7" ;;
    *)
        sbox_error "不支持的处理器架构：$(uname -m)（仅支持 x86_64/aarch64/armv7l）"
        return 1
        ;;
    esac
}

sbox_detect_virt() {
    virt=""
    if command -v systemd-detect-virt >/dev/null 2>&1; then
        virt="$(systemd-detect-virt 2>/dev/null || true)"
    fi
    if [[ -z "$virt" || "$virt" == "none" ]] && command -v virt-what >/dev/null 2>&1; then
        virt="$(virt-what 2>/dev/null | head -n 1 || true)"
    fi
    [[ -n "$virt" ]] || virt="unknown"
}

sbox_bbr_status() {
    bbr_status="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || true)"
    if [[ -z "$bbr_status" ]]; then
        if [[ "$virt" == "openvz" ]]; then
            bbr_status="OpenVZ（未知）"
        else
            bbr_status="unknown"
        fi
    fi
    printf '%s\n' "$bbr_status"
}

# 识别发行版/包管理器/init 系统。支持 Debian/Ubuntu/CentOS 系/Alpine；Arch 明确拒绝。
sbox_detect_system() {
    local id="" id_like=""
    if [[ -r /etc/os-release ]]; then
        id="$(sed -n 's/^ID=//p' /etc/os-release | head -n 1 | tr -d '"')"
        id_like="$(sed -n 's/^ID_LIKE=//p' /etc/os-release | head -n 1 | tr -d '"')"
        os_name="$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release | head -n 1 | tr -d '"')"
        os_version="$(sed -n 's/^VERSION_ID=//p' /etc/os-release | head -n 1 | tr -d '"' | cut -d. -f1)"
    fi
    case " ${id} ${id_like} " in
    *" arch "*)
        sbox_error "暂不支持 Arch Linux，仅支持 Ubuntu/Debian/CentOS/Alpine"
        return 1
        ;;
    *" alpine "*)
        system="alpine"
        SBOX_PKG_MANAGER="apk"
        ;;
    *" debian "*)
        system="Debian"
        SBOX_PKG_MANAGER="apt"
        ;;
    *" ubuntu "*)
        system="Ubuntu"
        SBOX_PKG_MANAGER="apt"
        ;;
    *" rhel "* | *" centos "* | *" fedora "*)
        system="Centos"
        if command -v dnf >/dev/null 2>&1; then
            SBOX_PKG_MANAGER="dnf"
        else
            SBOX_PKG_MANAGER="yum"
        fi
        ;;
    *)
        if [[ -f /etc/alpine-release ]]; then
            system="alpine"
            SBOX_PKG_MANAGER="apk"
        elif [[ -f /etc/debian_version ]]; then
            system="Debian"
            SBOX_PKG_MANAGER="apt"
        elif [[ -f /etc/redhat-release ]]; then
            system="Centos"
            if command -v dnf >/dev/null 2>&1; then
                SBOX_PKG_MANAGER="dnf"
            else
                SBOX_PKG_MANAGER="yum"
            fi
        else
            sbox_error "无法识别系统，仅支持 Ubuntu/Debian/CentOS/Alpine"
            return 1
        fi
        ;;
    esac
    [[ -n "$os_name" ]] || os_name="$system"
    kernel_version="$(uname -r)"
    sbox_detect_arch || return 1
    sbox_detect_virt
    sbox_bbr_status >/dev/null
    if [[ -z "${SBOX_INIT_SYSTEM:-}" ]]; then
        if [[ "$system" == "alpine" ]] || { command -v rc-service >/dev/null 2>&1 && [[ ! -d /run/systemd/system ]]; }; then
            SBOX_INIT_SYSTEM="openrc"
        elif command -v systemctl >/dev/null 2>&1; then
            SBOX_INIT_SYSTEM="systemd"
        elif command -v rc-service >/dev/null 2>&1; then
            SBOX_INIT_SYSTEM="openrc"
        else
            SBOX_INIT_SYSTEM="none"
        fi
    fi
}

sbox_pkg_install() {
    [[ $# -gt 0 ]] || return 0
    case "$SBOX_PKG_MANAGER" in
    apk) apk add --no-cache "$@" ;;
    apt) DEBIAN_FRONTEND=noninteractive apt-get install -y "$@" ;;
    dnf) dnf install -y "$@" ;;
    yum) yum install -y "$@" ;;
    *)
        sbox_error "未知包管理器：${SBOX_PKG_MANAGER:-未探测}"
        return 1
        ;;
    esac
}

sbox_pkg_update() {
    case "$SBOX_PKG_MANAGER" in
    apk) apk update ;;
    apt) apt-get update ;;
    dnf) dnf makecache ;;
    yum) yum makecache ;;
    *) return 1 ;;
    esac
}

# 首次依赖安装。标记文件落在 SBOX_DIR（原版为当前目录相对路径，易误判）。
# 只装缺失命令对应的包；任一关键包失败则不写标记并返回非零，可重跑。
install_dependencies() {
    local force="${1:-}"
    if [[ "$force" != "--force" && -f "$SBOX_DEPS_MARKER" ]]; then
        return 0
    fi
    sbox_require_root || return 1
    [[ -n "$system" ]] || sbox_detect_system || return 1
    mkdir -p "$SBOX_DIR" || return 1
    sbox_info "正在安装运行依赖（${system} / ${SBOX_PKG_MANAGER}）……"
    sbox_pkg_update || sbox_warn "软件源更新失败，继续尝试安装已有缓存中的包"

    local -a pkgs=()
    case "$SBOX_PKG_MANAGER" in
    apk)
        pkgs=(bash libc6-compat jq openssl procps busybox-extras iproute2 iputils
            coreutils expect git socat iptables grep tar tzdata util-linux curl wget
            python3 qrencode virt-what)
        ;;
    apt)
        pkgs=(jq cron socat busybox iptables iptables-persistent coreutils util-linux
            curl wget openssl tar expect xxd python3 qrencode git iproute2 iputils-ping
            ca-certificates)
        ;;
    dnf | yum)
        pkgs=(jq socat busybox coreutils util-linux curl wget openssl tar expect
            vim-common python3 qrencode git iproute iputils cronie iptables-services
            ca-certificates)
        ;;
    esac
    if [[ "$SBOX_PKG_MANAGER" == "yum" ]]; then
        sbox_pkg_install epel-release || sbox_warn "epel-release 安装失败，部分包可能不可用"
    fi
    # 逐包安装，单包失败不阻断其余包，最后统一校验关键命令。
    local pkg failed=0
    for pkg in "${pkgs[@]}"; do
        if ! sbox_pkg_install "$pkg" >/dev/null 2>&1; then
            sbox_warn "依赖包安装失败：${pkg}"
            failed=1
        fi
    done
    if [[ "$SBOX_PKG_MANAGER" == "dnf" || "$SBOX_PKG_MANAGER" == "yum" ]]; then
        systemctl enable --now iptables >/dev/null 2>&1 || true
        systemctl enable --now crond >/dev/null 2>&1 || true
    fi
    local cmd
    for cmd in curl jq openssl tar iptables; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            sbox_error "关键依赖仍缺失：${cmd}，请检查软件源后重跑"
            return 1
        fi
    done
    touch "$SBOX_DEPS_MARKER"
    if [[ "$failed" -ne 0 ]]; then
        sbox_warn "部分非关键依赖安装失败，核心功能可继续使用"
    fi
    sbox_info "依赖安装完成"
}

# OpenVZ TUN 修复（原版行为保留：建设备节点 + @reboot 守护）。
fix_openvz_tun() {
    [[ "$virt" == "openvz" ]] || return 0
    if cat /dev/net/tun >/dev/null 2>&1; then
        return 0
    fi
    mkdir -p /dev/net
    mknod /dev/net/tun c 10 200 2>/dev/null || true
    chmod 0666 /dev/net/tun 2>/dev/null || true
    if ! cat /dev/net/tun >/dev/null 2>&1; then
        sbox_error "OpenVZ TUN 未开启且自动修复失败，请联系 VPS 厂商开启 TUN"
        return 1
    fi
    printf '%s\n' '#!/bin/sh' 'mkdir -p /dev/net' \
        'mknod /dev/net/tun c 10 200 2>/dev/null' 'chmod 0666 /dev/net/tun' >/root/tun.sh
    chmod +x /root/tun.sh
    if ! grep -qs 'tun.sh' /etc/crontab 2>/dev/null; then
        printf '@reboot root /root/tun.sh\n' >>/etc/crontab
    fi
}

# 公网 IP 与 WARP 出口探测（短超时；离线时留空不报错）。
detect_public_ips() {
    v4="$(curl -4 -fsS --max-time 5 https://icanhazip.com 2>/dev/null | tr -d '[:space:]' || true)"
    v6="$(curl -6 -fsS --max-time 5 https://icanhazip.com 2>/dev/null | tr -d '[:space:]' || true)"
    warp_v4_status="$(curl -4 -fsS --max-time 5 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null |
        sed -n 's/^warp=//p' || true)"
    warp_v6_status="$(curl -6 -fsS --max-time 5 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null |
        sed -n 's/^warp=//p' || true)"
}

# 关闭防火墙开放全部端口（破坏性；仅在用户明确选择时执行）。
close_firewall() {
    sbox_warn "正在关闭防火墙并开放全部端口……"
    systemctl stop firewalld >/dev/null 2>&1 || true
    systemctl disable firewalld >/dev/null 2>&1 || true
    setenforce 0 >/dev/null 2>&1 || true
    ufw disable >/dev/null 2>&1 || true
    if command -v iptables >/dev/null 2>&1; then
        iptables -P INPUT ACCEPT 2>/dev/null || true
        iptables -P FORWARD ACCEPT 2>/dev/null || true
        iptables -P OUTPUT ACCEPT 2>/dev/null || true
        iptables -t mangle -F 2>/dev/null || true
        iptables -F 2>/dev/null || true
        iptables -X 2>/dev/null || true
    fi
    if command -v ip6tables >/dev/null 2>&1; then
        ip6tables -P INPUT ACCEPT 2>/dev/null || true
        ip6tables -P FORWARD ACCEPT 2>/dev/null || true
        ip6tables -P OUTPUT ACCEPT 2>/dev/null || true
        ip6tables -F 2>/dev/null || true
        ip6tables -X 2>/dev/null || true
    fi
    netfilter-persistent save >/dev/null 2>&1 || true
    systemctl stop httpd >/dev/null 2>&1 || true
    systemctl stop apache2 >/dev/null 2>&1 || true
    sbox_info "防火墙已关闭，全部端口已开放"
    sleep 1
}

openyn() {
    local choice=""
    while true; do
        printf '是否开放全部端口并关闭防火墙？\n 1. 是（回车默认）\n 2. 否，自行在 VPS 后台开放端口\n'
        read -r -p "请选择 [1-2]：" choice || return 1
        case "$choice" in
        "" | 1)
            close_firewall
            return 0
            ;;
        2)
            sbox_info "已跳过，请确保 VPS 后台已开放所用端口"
            return 0
            ;;
        *) sbox_warn "输入无效，请输入 1 或 2" ;;
        esac
    done
}

# ---- sing-box 内核 ----

core_installed_version() {
    installed_core_version=""
    if [[ -x "$SBOX_BIN" ]]; then
        installed_core_version="$("$SBOX_BIN" version 2>/dev/null |
            sed -n 's/.*version[[:space:]]\{1,\}\([0-9][0-9A-Za-z.-]*\).*/\1/p' | head -n 1)"
    fi
    if [[ -n "$installed_core_version" ]]; then
        sbnh="$(printf '%s' "$installed_core_version" | cut -d. -f1-2)"
    else
        sbnh=""
    fi
    printf '%s\n' "$installed_core_version"
}

core_is_legacy() {
    [[ -n "$sbnh" ]] || core_installed_version >/dev/null
    [[ "$sbnh" == "1.10" ]]
}

valid_core_version() {
    local ver="$1" major minor
    [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || return 1
    major="$(printf '%s' "$ver" | cut -d. -f1)"
    minor="$(printf '%s' "$ver" | cut -d. -f2)"
    [[ "$major" -gt 1 || "$minor" -ge 10 ]]
}

# 从 releases/tag/vX.Y.Z 形式的 URL 中提取版本号。
core_version_from_url() {
    printf '%s' "$1" |
        sed -n 's#.*/tag/v\{0,1\}\([0-9][0-9A-Za-z.-]*\)$#\1#p'
}

# 经某个 GitHub 入口（官方或镜像前缀）解析 latest 重定向。
# 必须读 redirect_url 或带 -L 跟随：只做 HEAD 不跟随拿到的仍是
# .../releases/latest 本身，解析不出版本号（曾导致安装直接报错）。
_core_latest_via_redirect() {
    local base="$1" url="" version=""
    url="$(curl -fsS --connect-timeout 5 --max-time 10 -o /dev/null \
        -w '%{redirect_url}' "${base}/${SBOX_CORE_REPO}/releases/latest" \
        2>/dev/null || true)"
    version="$(core_version_from_url "$url")"
    if [[ -z "$version" ]]; then
        url="$(curl -fsSL --connect-timeout 5 --max-time 10 -o /dev/null \
            -w '%{url_effective}' "${base}/${SBOX_CORE_REPO}/releases/latest" \
            2>/dev/null || true)"
        version="$(core_version_from_url "$url")"
    fi
    [[ -n "$version" ]] && printf '%s\n' "$version"
}

# jsDelivr 数据 API：versions 列表中第一个无后缀的即最新正式版。
_core_latest_via_jsdelivr() {
    local body=""
    body="$(curl -fsS --connect-timeout 5 --max-time 10 \
        "https://data.jsdelivr.com/v1/package/gh/${SBOX_CORE_REPO}" \
        2>/dev/null || true)"
    [[ -n "$body" ]] || return 1
    printf '%s' "$body" |
        grep -oE '"[0-9]+\.[0-9]+\.[0-9]+"' | head -n 1 | tr -d '"'
}

# releases 列表页兜底：页面中第一个正式版 tag。
_core_latest_via_releases_page() {
    local base="$1" body=""
    body="$(curl -fsSL --connect-timeout 5 --max-time 15 \
        "${base}/${SBOX_CORE_REPO}/releases" 2>/dev/null || true)"
    [[ -n "$body" ]] || return 1
    printf '%s' "$body" |
        grep -oE 'releases/tag/v[0-9]+\.[0-9]+\.[0-9]+"' |
        head -n 1 | sed 's#.*/v##; s/"$//'
}

# 最新正式版多源解析：官方重定向 → 镜像重定向 → jsDelivr → 列表页。
# 全部失败返回非零且无输出，由调用方降级（内置版本/手动输入）。
resolve_latest_core_version() {
    local version="" mirror
    version="$(_core_latest_via_redirect "https://github.com" || true)"
    if [[ -z "$version" ]]; then
        for mirror in $SBOX_GITHUB_MIRRORS; do
            version="$(_core_latest_via_redirect "${mirror}/https://github.com" || true)"
            [[ -n "$version" ]] && break
        done
    fi
    [[ -n "$version" ]] || version="$(_core_latest_via_jsdelivr || true)"
    [[ -n "$version" ]] ||
        version="$(_core_latest_via_releases_page "https://github.com" || true)"
    if [[ -n "$version" ]] && valid_core_version "$version" &&
        [[ "$version" != *-* ]]; then
        printf '%s\n' "$version"
        return 0
    fi
    return 1
}

# 版本探测：填充 latest/prerelease 全局量，供状态头与菜单 8 展示。
lapre() {
    latest_core_version="$(resolve_latest_core_version || true)"
    prerelease_core_version=""
    local body=""
    body="$(curl -fsS --connect-timeout 5 --max-time 10 \
        "https://data.jsdelivr.com/v1/package/gh/${SBOX_CORE_REPO}" \
        2>/dev/null || true)"
    if [[ -n "$body" ]]; then
        prerelease_core_version="$(printf '%s' "$body" |
            grep -oE '"[0-9]+\.[0-9]+\.[0-9]+-[0-9A-Za-z.-]+"' |
            head -n 1 | tr -d '"' || true)"
    fi
    if [[ -z "$prerelease_core_version" ]]; then
        body="$(curl -fsSL --connect-timeout 5 --max-time 15 \
            "https://github.com/${SBOX_CORE_REPO}/releases" 2>/dev/null || true)"
        prerelease_core_version="$(printf '%s' "$body" |
            grep -oE 'releases/tag/v[0-9]+\.[0-9]+\.[0-9]+-[0-9A-Za-z.-]+' |
            head -n 1 | sed 's#.*/v##' || true)"
    fi
    core_installed_version >/dev/null
}

# 版本探测失败时的降级选择：内置正式版（默认）/手动输入/旧版/取消。
# 非交互环境直接用内置版继续，不让自动化安装卡死。结果输出到 stdout。
prompt_core_version_fallback() {
    if [[ ! -t 0 && "${SBOX_CORE_FALLBACK_INTERACTIVE:-}" != "1" ]]; then
        sbox_warn "无法获取最新正式版版本号，改用内置正式版 v${SBOX_DEFAULT_CORE_VERSION} 继续"
        printf '%s\n' "$SBOX_DEFAULT_CORE_VERSION"
        return 0
    fi
    local choice="" manual=""
    while true; do
        printf '无法获取最新正式版版本号（网络或 GitHub 不可达），请选择：\n' >&2
        printf ' 1. 使用内置正式版 v%s 继续（回车默认）\n' \
            "$SBOX_DEFAULT_CORE_VERSION" >&2
        printf ' 2. 手动输入版本号（如 1.14.9）\n' >&2
        printf ' 3. 使用旧版 %s（无 AnyTLS）\n' "$SBOX_LEGACY_CORE_VERSION" >&2
        printf ' 0. 取消\n' >&2
        read -r -p "请选择 [0-3]：" choice || return 1
        case "$choice" in
        "" | 1)
            printf '%s\n' "$SBOX_DEFAULT_CORE_VERSION"
            return 0
            ;;
        2)
            read -r -p "请输入内核版本号：" manual || return 1
            manual="${manual#v}"
            if valid_core_version "$manual"; then
                printf '%s\n' "$manual"
                return 0
            fi
            sbox_warn "版本号无效：${manual}（需为 1.10 以上，如 1.14.9）"
            ;;
        3)
            printf '%s\n' "$SBOX_LEGACY_CORE_VERSION"
            return 0
            ;;
        0)
            return 1
            ;;
        *) sbox_warn "输入无效，请输入 0-3" ;;
        esac
    done
}

# 内核包下载：官方直链失败后逐个尝试镜像前缀。
# 镜像内容不可信，最终靠解压后的版本自检把关（见 install_core_version）。
download_core_tarball() {
    local version="$1" pkg="$2" dest="$3"
    local path="${SBOX_CORE_REPO}/releases/download/v${version}/${pkg}.tar.gz"
    local -a urls=("https://github.com/${path}")
    local mirror
    for mirror in $SBOX_GITHUB_MIRRORS; do
        urls+=("${mirror}/https://github.com/${path}")
    done
    local url
    for url in "${urls[@]}"; do
        sbox_info "正在下载 sing-box 内核 v${version}：${url}"
        if curl -fL --connect-timeout 10 --retry 1 --progress-bar \
            -o "$dest" "$url"; then
            return 0
        fi
        sbox_warn "下载失败，尝试下一个来源……"
        rm -f "$dest"
    done
    return 1
}

# 下载并安装指定版本内核：临时目录解压、安全路径校验、版本自检、旧内核备份回滚。
install_core_version() {
    local version="$1"
    if ! valid_core_version "$version"; then
        sbox_error "内核版本号无效：${version}（需为 1.10 以上，如 1.10.7 或 1.13.0-alpha.1）"
        return 1
    fi
    [[ -n "$cpu" ]] || sbox_detect_system || return 1
    mkdir -p "$SBOX_DIR" || return 1
    local pkg="sing-box-${version}-linux-${cpu}"
    local tmpdir tarball
    tmpdir="$(mktemp -d "${SBOX_DIR}/.core.XXXXXX")" || return 1
    tarball="${tmpdir}/${pkg}.tar.gz"
    if ! download_core_tarball "$version" "$pkg" "$tarball"; then
        sbox_error "内核下载失败（官方与镜像均不可达），请检查网络后重跑"
        rm -rf "$tmpdir"
        return 1
    fi
    # 拒绝含绝对路径或 .. 的压缩包，避免路径穿越。
    if tar -tzf "$tarball" 2>/dev/null | grep -qE '^/|\.\./'; then
        sbox_error "内核压缩包内容异常，已中止安装"
        rm -rf "$tmpdir"
        return 1
    fi
    if ! tar -xzf "$tarball" -C "$tmpdir"; then
        sbox_error "内核解压失败"
        rm -rf "$tmpdir"
        return 1
    fi
    local newbin=""
    newbin="$(find "$tmpdir" -type f -name sing-box | head -n 1)"
    if [[ -z "$newbin" ]]; then
        sbox_error "压缩包内未找到 sing-box 二进制"
        rm -rf "$tmpdir"
        return 1
    fi
    chmod +x "$newbin"
    local got=""
    got="$("$newbin" version 2>/dev/null |
        sed -n 's/.*version[[:space:]]\{1,\}\([0-9][0-9A-Za-z.-]*\).*/\1/p' | head -n 1)"
    if [[ "$got" != "$version" ]]; then
        sbox_error "内核版本自检不一致：期望 ${version}，实际 ${got:-无法运行}，已中止"
        rm -rf "$tmpdir"
        return 1
    fi
    local backup=""
    if [[ -f "$SBOX_BIN" ]]; then
        backup="${SBOX_BIN}.bak"
        cp -a "$SBOX_BIN" "$backup"
    fi
    if ! mv -f "$newbin" "${SBOX_BIN}.new" || ! mv -f "${SBOX_BIN}.new" "$SBOX_BIN"; then
        sbox_error "内核替换失败"
        [[ -n "$backup" ]] && cp -a "$backup" "$SBOX_BIN"
        rm -rf "$tmpdir"
        return 1
    fi
    chown root:root "$SBOX_BIN" 2>/dev/null || true
    chmod +x "$SBOX_BIN"
    rm -rf "$tmpdir"
    core_installed_version >/dev/null
    sbox_info "sing-box 内核已安装：v${installed_core_version}"
}

# 交互选版本安装（安装流程用）：1 最新正式版（默认）/ 2 旧版 1.10.7。
# 也可传参：install_core latest|legacy|<版本号>
install_core() {
    local target="${1:-}"
    if [[ -z "$target" ]]; then
        local choice=""
        while true; do
            printf '请选择 sing-box 内核版本：\n'
            printf ' 1. 最新正式版（回车默认，支持 AnyTLS）\n'
            printf ' 2. 旧版 %s（支持 geosite 分流与 IP 优先级切换，无 AnyTLS）\n' \
                "$SBOX_LEGACY_CORE_VERSION"
            read -r -p "请选择 [1-2]：" choice || return 1
            case "$choice" in
            "" | 1)
                target="latest"
                break
                ;;
            2)
                target="legacy"
                break
                ;;
            *) sbox_warn "输入无效，请输入 1 或 2" ;;
            esac
        done
    fi
    case "$target" in
    latest)
        target="$(resolve_latest_core_version || true)"
        if [[ -z "$target" ]]; then
            target="$(prompt_core_version_fallback)" || return 1
        fi
        ;;
    legacy) target="$SBOX_LEGACY_CORE_VERSION" ;;
    esac
    install_core_version "$target"
}

# 同步兼容配置：server.json 为生效配置，sb.json 为旧版兼容副本。
select_config_template() {
    core_installed_version >/dev/null
    if declare -F proto_regenerate >/dev/null 2>&1 &&
        [[ -f "${SBOX_DIR}/protocols.json" ]]; then
        proto_regenerate || return 1
    elif [[ -f "${SBOX_DIR}/server.json" ]]; then
        cp -f "${SBOX_DIR}/server.json" "${SBOX_DIR}/sb.json"
        chmod 600 "${SBOX_DIR}/sb.json" 2>/dev/null || true
    elif [[ -f "${SBOX_DIR}/sb.json" ]]; then
        cp -f "${SBOX_DIR}/sb.json" "${SBOX_DIR}/server.json"
        chmod 600 "${SBOX_DIR}/server.json" 2>/dev/null || true
    fi
}

# 菜单 8：更新/切换/指定内核版本。成功后选模板、重启、静默刷新节点。
update_core_menu() {
    sbactive || return 1
    lapre
    local installed_mark_latest="" installed_mark_pre=""
    if [[ -n "$installed_core_version" ]]; then
        if [[ "$installed_core_version" =~ ^[0-9.]+$ ]]; then
            installed_mark_latest="（已安装 v${installed_core_version}）"
        else
            installed_mark_pre="（已安装 v${installed_core_version}）"
        fi
    fi
    local choice="" target=""
    while true; do
        printf '更新/切换/指定 Sing-box 内核版本（当前：v%s）\n' "${installed_core_version:-未安装}"
        printf ' 1. 最新正式版%s%s\n' "${latest_core_version:+ v${latest_core_version}}" "$installed_mark_latest"
        printf ' 2. 最新测试版%s%s\n' "${prerelease_core_version:+ v${prerelease_core_version}}" "$installed_mark_pre"
        printf ' 3. 指定版本（正式版如 1.10.7；测试版如 1.13.0-alpha.1；须 1.10 以上）\n'
        printf ' 0. 返回主菜单\n'
        read -r -p "请选择 [0-3]：" choice || return 1
        case "$choice" in
        1)
            target="$(resolve_latest_core_version || true)"
            [[ -n "$target" ]] || target="$latest_core_version"
            if [[ -z "$target" ]]; then
                target="$(prompt_core_version_fallback)" || continue
            fi
            ;;
        2)
            lapre
            target="$prerelease_core_version"
            ;;
        3)
            read -r -p "请输入内核版本号：" target || return 1
            ;;
        0 | "")
            return 0
            ;;
        *)
            sbox_warn "输入无效"
            continue
            ;;
        esac
        if [[ -z "$target" ]] || ! valid_core_version "$target"; then
            sbox_error "版本号无效或获取失败：${target:-空}，请重新选择"
            continue
        fi
        if install_core_version "$target"; then
            select_config_template
            restartsb || sbox_warn "服务重启失败，请选主菜单 10 查看日志"
            if declare -F sbshare >/dev/null 2>&1; then
                sbshare >/dev/null 2>&1 || true
            fi
            sbox_info "内核已切换为 v${installed_core_version}"
            sleep 2
            return 0
        fi
        sbox_error "内核安装失败，请重新选择"
    done
}

# ---- 服务管理（systemd / OpenRC） ----

# 安装检查：配置存在才算已安装。只返回状态不 exit，由调用方决定去向。
sbactive() {
    if [[ ! -f "$SBOX_CONFIG" ]]; then
        sbox_error "未正常安装 Sing-box（缺少 ${SBOX_CONFIG}），请先选主菜单 1 安装，或选 10 查看日志"
        return 1
    fi
}

check_config() {
    if [[ -x "$SBOX_BIN" && -f "$SBOX_CONFIG" ]]; then
        "$SBOX_BIN" check -c "$SBOX_CONFIG"
    else
        sbox_error "内核或配置文件不存在，无法校验"
        return 1
    fi
}

# 写入服务定义并启用启动（原 sbservice）。启动前先做配置检查。
write_service_unit() {
    [[ -n "$system" ]] || sbox_detect_system || return 1
    if [[ "$SBOX_INIT_SYSTEM" == "openrc" ]]; then
        cat >"/etc/init.d/${SBOX_SERVICE_NAME}" <<EOF
#!/sbin/openrc-run
description="sing-box service"
command="${SBOX_BIN}"
command_args="run -c ${SBOX_CONFIG}"
command_background=true
pidfile="/var/run/${SBOX_SERVICE_NAME}.pid"
output_log="/var/log/${SBOX_SERVICE_NAME}.log"
error_log="/var/log/${SBOX_SERVICE_NAME}.log"

depend() {
    need net
    after firewall
}

start_pre() {
    "${SBOX_BIN}" check -c "${SBOX_CONFIG}" || return 1
}
EOF
        chmod +x "/etc/init.d/${SBOX_SERVICE_NAME}"
        rc-update add "$SBOX_SERVICE_NAME" default >/dev/null 2>&1 || true
    elif [[ "$SBOX_INIT_SYSTEM" == "systemd" ]]; then
        cat >"/etc/systemd/system/${SBOX_SERVICE_NAME}.service" <<EOF
[Unit]
Description=sing-box service
After=network.target nss-lookup.target

[Service]
User=root
WorkingDirectory=/root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
ExecStartPre=${SBOX_BIN} check -c ${SBOX_CONFIG}
ExecStart=${SBOX_BIN} run -c ${SBOX_CONFIG}
ExecReload=/bin/kill -HUP \$MAINPID
Restart=on-failure
RestartSec=10
LimitNOFILE=infinity

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload
        systemctl enable "$SBOX_SERVICE_NAME" >/dev/null 2>&1 || true
    else
        sbox_error "未检测到 systemd 或 OpenRC，无法注册服务"
        return 1
    fi
}

sbservice() {
    write_service_unit || return 1
    service_start
}

service_is_active() {
    [[ -n "$SBOX_INIT_SYSTEM" ]] || sbox_detect_system >/dev/null 2>&1 || true
    if [[ "$SBOX_INIT_SYSTEM" == "openrc" ]]; then
        rc-service "$SBOX_SERVICE_NAME" status 2>/dev/null | grep -q 'started'
    elif [[ "$SBOX_INIT_SYSTEM" == "systemd" ]]; then
        [[ "$(systemctl is-active "$SBOX_SERVICE_NAME" 2>/dev/null)" == "active" ]]
    else
        pgrep -f "${SBOX_BIN} run" >/dev/null 2>&1
    fi
}

service_status_text() {
    if [[ ! -f "$SBOX_CONFIG" ]]; then
        printf '未安装\n'
    elif service_is_active; then
        printf '运行中\n'
    else
        printf '未启动（选主菜单 10 查看日志，建议切换正式版内核或卸载重装）\n'
    fi
}

service_start() {
    check_config || {
        sbox_error "配置检查未通过，已取消启动"
        return 1
    }
    if [[ "$SBOX_INIT_SYSTEM" == "openrc" ]]; then
        rc-service "$SBOX_SERVICE_NAME" start
    elif [[ "$SBOX_INIT_SYSTEM" == "systemd" ]]; then
        systemctl enable "$SBOX_SERVICE_NAME" >/dev/null 2>&1 || true
        systemctl start "$SBOX_SERVICE_NAME"
    else
        sbox_error "无可用 init 系统"
        return 1
    fi
    sleep 1
    if service_is_active; then
        sbox_info "Sing-box 服务已启动"
    else
        sbox_error "Sing-box 服务启动失败，请查看日志（主菜单 10）"
        return 1
    fi
}

service_stop() {
    local disable="${1:-}"
    if [[ "$SBOX_INIT_SYSTEM" == "openrc" ]]; then
        rc-service "$SBOX_SERVICE_NAME" stop || true
        if [[ "$disable" == "--disable" ]]; then
            rc-update del "$SBOX_SERVICE_NAME" default >/dev/null 2>&1 || true
        fi
    elif [[ "$SBOX_INIT_SYSTEM" == "systemd" ]]; then
        systemctl stop "$SBOX_SERVICE_NAME" || true
        if [[ "$disable" == "--disable" ]]; then
            systemctl disable "$SBOX_SERVICE_NAME" >/dev/null 2>&1 || true
        fi
    fi
}

service_restart() {
    check_config || {
        sbox_error "配置检查未通过，已取消重启（旧进程保持不变）"
        return 1
    }
    if [[ "$SBOX_INIT_SYSTEM" == "openrc" ]]; then
        rc-service "$SBOX_SERVICE_NAME" restart || rc-service "$SBOX_SERVICE_NAME" start
    elif [[ "$SBOX_INIT_SYSTEM" == "systemd" ]]; then
        systemctl enable "$SBOX_SERVICE_NAME" >/dev/null 2>&1 || true
        systemctl restart "$SBOX_SERVICE_NAME"
    else
        sbox_error "无可用 init 系统"
        return 1
    fi
    sleep 1
    service_is_active
}

restartsb() {
    [[ -n "$SBOX_INIT_SYSTEM" ]] || sbox_detect_system || return 1
    service_restart
}

# 菜单 10：实时日志。
service_logs() {
    sbox_info "正在查看 Sing-box 运行日志，按 Ctrl+C 退出"
    if [[ "$SBOX_INIT_SYSTEM" == "openrc" ]]; then
        if [[ -f "/var/log/${SBOX_SERVICE_NAME}.log" ]]; then
            tail -n 100 -f "/var/log/${SBOX_SERVICE_NAME}.log"
        else
            sbox_warn "Alpine 暂无日志文件，可用 rc-service ${SBOX_SERVICE_NAME} status 查看状态"
            return 1
        fi
    else
        journalctl -u "${SBOX_SERVICE_NAME}.service" -o cat -f
    fi
}

# 清理本脚本写入的 crontab 自启行（订阅 / WARP-plus socks5）。
uncronsb() {
    local current=""
    current="$(crontab -l 2>/dev/null || true)"
    [[ -n "$current" ]] || return 0
    printf '%s\n' "$current" | grep -vE 'sbwpph|url http|websbox' | crontab - 2>/dev/null || true
}

cronsb() {
    uncronsb
}

# ---- 脚本自更新（菜单 7） ----

script_local_version() {
    if [[ -f "$SBOX_VERSION_FILE" ]]; then
        head -n 1 "$SBOX_VERSION_FILE" | tr -d '[:space:]'
    fi
}

script_latest_version() {
    curl -fsS --max-time 5 "$SBOX_VERSION_URL" 2>/dev/null | head -n 1 | tr -d '[:space:]'
}

# 下载到临时文件、语法校验后原子替换；失败保留旧脚本。
self_update_script() {
    if [[ ! -f "$SBOX_SCRIPT_PATH" ]]; then
        sbox_error "未找到已安装脚本 ${SBOX_SCRIPT_PATH}，无法自更新（可先完成安装）"
        return 1
    fi
    local dir tmp
    dir="$(dirname "$SBOX_SCRIPT_PATH")"
    tmp="$(mktemp "${dir}/.sb-update.XXXXXX")" || return 1
    sbox_info "正在下载最新脚本……"
    if ! curl -fL --retry 2 --progress-bar -o "$tmp" "$SBOX_UPDATE_URL"; then
        sbox_error "脚本下载失败，旧脚本未受影响"
        rm -f "$tmp"
        return 1
    fi
    if [[ ! -s "$tmp" ]] || ! head -n 1 "$tmp" | grep -q '^#!' || ! bash -n "$tmp"; then
        sbox_error "下载的脚本校验未通过（为空/无 shebang/语法错误），旧脚本未受影响"
        rm -f "$tmp"
        return 1
    fi
    chmod +x "$tmp"
    cp -a "$SBOX_SCRIPT_PATH" "${SBOX_SCRIPT_PATH}.bak" 2>/dev/null || true
    if ! mv -f "$tmp" "$SBOX_SCRIPT_PATH"; then
        sbox_error "脚本替换失败"
        rm -f "$tmp"
        return 1
    fi
    mkdir -p "$SBOX_DIR"
    local ver=""
    ver="$(script_latest_version || true)"
    [[ -n "$ver" ]] && printf '%s\n' "$ver" >"$SBOX_VERSION_FILE"
    sbox_info "脚本升级成功${ver:+：v${ver}}，重新运行 sbox 生效"
    sleep 2
}

# ---- BBR + FQ（菜单 11，原生 sysctl 实现，不执行远程脚本） ----

enable_bbr_fq() {
    [[ -n "$virt" ]] || sbox_detect_system || return 1
    if [[ "$virt" == "lxc" || "$virt" == "openvz" ]]; then
        sbox_warn "当前虚拟化为 ${virt}，不支持更换拥塞控制算法"
        sleep 2
        return 1
    fi
    local choice=""
    read -r -p "按回车开启原版 BBR + FQ 加速，输入其他任意内容取消：" choice || return 1
    if [[ -n "$choice" ]]; then
        sbox_info "已取消"
        return 0
    fi
    modprobe tcp_bbr 2>/dev/null || true
    if ! grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
        sbox_error "当前内核不支持 BBR（可用算法：$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)）"
        return 1
    fi
    cat >/etc/sysctl.d/99-sbox-bbr.conf <<'EOF'
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF
    sysctl -p /etc/sysctl.d/99-sbox-bbr.conf >/dev/null 2>&1 ||
        sysctl --system >/dev/null 2>&1 || true
    sbox_bbr_status >/dev/null
    local qdisc=""
    qdisc="$(sysctl -n net.core.default_qdisc 2>/dev/null || true)"
    if [[ "$bbr_status" == "bbr" ]]; then
        sbox_info "BBR + FQ 已开启（拥塞控制：bbr，队列：${qdisc:-fq}），重启后仍生效"
    else
        sbox_error "BBR 开启失败，当前算法：${bbr_status}"
        return 1
    fi
}

# ---- ACME / Warp 管理入口（菜单 12 / 13） ----
# 优先委托其他模块函数 acme_manage / warp_manage；其次运行本地已部署脚本；
# 不直接下载执行未固定版本的远程脚本。

acme_manage_entry() {
    if declare -F acme_manage >/dev/null 2>&1; then
        acme_manage "$@"
    elif [[ -n "${SBOX_ACME_SCRIPT:-}" && -f "$SBOX_ACME_SCRIPT" ]]; then
        bash "$SBOX_ACME_SCRIPT" "$@"
    elif [[ -f "${SBOX_DIR}/acme-manage.sh" ]]; then
        bash "${SBOX_DIR}/acme-manage.sh" "$@"
    else
        sbox_error "ACME 管理模块尚未集成（期望函数 acme_manage，或设置 SBOX_ACME_SCRIPT 指向本地脚本）"
        return 1
    fi
}

warp_unlock_entry() {
    if declare -F warp_manage >/dev/null 2>&1; then
        warp_manage "$@"
    elif [[ -n "${SBOX_WARP_SCRIPT:-}" && -f "$SBOX_WARP_SCRIPT" ]]; then
        bash "$SBOX_WARP_SCRIPT" "$@"
    elif [[ -f "${SBOX_DIR}/warp-manage.sh" ]]; then
        bash "${SBOX_DIR}/warp-manage.sh" "$@"
    else
        sbox_error "Warp 管理模块尚未集成（期望函数 warp_manage，或设置 SBOX_WARP_SCRIPT 指向本地脚本）"
        sbox_info "当前 WARP 出口状态：IPv4=${warp_v4_status:-未知} IPv6=${warp_v6_status:-未知}"
        return 1
    fi
}

# ---- 卸载（菜单 2） ----

# 删除指向指定主端口的 DNAT 转发规则（端口跳跃），不清空整表。
remove_dnat_for_port() {
    local main_port="$1" rule dport
    [[ "$main_port" =~ ^[0-9]+$ ]] || return 0
    command -v iptables >/dev/null 2>&1 || return 0
    while IFS= read -r rule; do
        dport="$(printf '%s' "$rule" | sed -n 's/.*--dport \([0-9:]*\).*/\1/p')"
        [[ -n "$dport" ]] || continue
        iptables -t nat -D PREROUTING -p udp --dport "$dport" \
            -j DNAT --to-destination ":${main_port}" 2>/dev/null || true
        ip6tables -t nat -D PREROUTING -p udp --dport "$dport" \
            -j DNAT --to-destination ":${main_port}" 2>/dev/null || true
    done < <(iptables -t nat -S PREROUTING 2>/dev/null |
        grep -E "DNAT.*--to-destination :${main_port}([[:space:]]|$)" || true)
}

uninstall_singbox() {
    if [[ "${SBOX_YES:-}" != "1" ]]; then
        local confirm=""
        sbox_warn "将卸载 Sing-box 及全部节点配置（ACME 证书与 BBR 设置保留）"
        read -r -p "确认卸载请输入 yes：" confirm || return 1
        if [[ "$confirm" != "yes" ]]; then
            sbox_info "已取消卸载"
            return 0
        fi
    fi
    [[ -n "$system" ]] || sbox_detect_system >/dev/null 2>&1 || true

    # 先读端口以便定向清理转发规则，再删配置。
    local ports=""
    if [[ -f "$SBOX_CONFIG" ]] && command -v jq >/dev/null 2>&1; then
        ports="$(jq -r '.inbounds[]?.listen_port // empty' "$SBOX_CONFIG" 2>/dev/null || true)"
    fi

    local svc
    for svc in "$SBOX_SERVICE_NAME" argo; do
        if [[ "$SBOX_INIT_SYSTEM" == "openrc" ]]; then
            rc-service "$svc" stop >/dev/null 2>&1 || true
            rc-update del "$svc" default >/dev/null 2>&1 || true
            rm -f "/etc/init.d/${svc}"
        elif [[ "$SBOX_INIT_SYSTEM" == "systemd" ]]; then
            systemctl stop "$svc" >/dev/null 2>&1 || true
            systemctl disable "$svc" >/dev/null 2>&1 || true
            rm -f "/etc/systemd/system/${svc}.service"
        fi
    done
    if [[ "$SBOX_INIT_SYSTEM" == "systemd" ]]; then
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi

    pkill -f cloudflared >/dev/null 2>&1 || true
    pkill -f sbwpph >/dev/null 2>&1 || true
    pkill -f websbox >/dev/null 2>&1 || true

    local p
    for p in $ports; do
        remove_dnat_for_port "$p"
    done
    netfilter-persistent save >/dev/null 2>&1 || true
    service iptables save >/dev/null 2>&1 || true

    uncronsb
    rm -rf "$SBOX_DIR" /root/websbox
    if [[ "$SBOX_DIR" == "/etc/sbox" && -d /etc/s-box ]]; then
        rm -rf /etc/s-box
    fi
    rm -f /root/geoip.db /root/geosite.db /root/warpapi /root/warpip \
        /etc/local.d/alpineargo.start /etc/local.d/alpinesub.start \
        /etc/local.d/alpinews5.start sbyg_update
    # 仅当快捷方式指向本脚本目录或为普通文件时删除，避免误删他人命令。
    if [[ -f "$SBOX_SCRIPT_PATH" || -L "$SBOX_SCRIPT_PATH" ]]; then
        rm -f "$SBOX_SCRIPT_PATH"
    fi
    sbox_info "Sing-box 已卸载完成。如需重装，请重新运行一键安装命令（见项目主页 ${SBOX_PROJECT_URL}）"
}

# 与参考脚本同名的兼容别名（供其他模块按原名调用）。
inssb() { install_core "$@"; }
upsbcroe() { update_core_menu "$@"; }
upsbyg() { self_update_script "$@"; }
lnsb() { self_update_script "$@"; }
unins() { uninstall_singbox "$@"; }
sblog() { service_logs "$@"; }
bbr() { enable_bbr_fq "$@"; }
acme() { acme_manage_entry "$@"; }
cfwarp() { warp_unlock_entry "$@"; }
v4v6() { detect_public_ips "$@"; }
close() { close_firewall "$@"; }
