#!/usr/bin/env bash
# SBox - sing-box multi-configuration manager.
# Independent implementation inspired by 233boy/sing-box (GPL-3.0);
# no reference code is copied. Licensed under GPL-3.0, see LICENSE.
# Additions over the reference: domain (ACME) certificates for direct TLS
# protocols, stable/beta core channels, and fa/en/zh/ru interface languages.

SB233_VERSION="v1.0.0"
SB233_REPO="MinimaxFlora/SBox"
SB233_ETC="${SB233_ETC:-/etc/sing-box}"
SB233_CONF_DIR="$SB233_ETC/conf"
SB233_BIN_DIR_CORE="$SB233_ETC/bin"
SB233_SH_DIR="$SB233_ETC/sh"
SB233_CADDY_ETC="${SB233_CADDY_ETC:-/etc/caddy}"
SB233_CADDY_SITES="$SB233_CADDY_ETC/233boy"
SB233_LOCAL_BIN="${SB233_LOCAL_BIN:-/usr/local/bin}"
SB233_LOG_DIR="${SB233_LOG_DIR:-/var/log/sing-box}"
SB233_SYSTEMD_DIR="${SB233_SYSTEMD_DIR:-/lib/systemd/system}"
SB233_INITD_DIR="${SB233_INITD_DIR:-/etc/init.d}"
SB233_SYSCTL_CONF="${SB233_SYSCTL_CONF:-/etc/sysctl.conf}"
SB233_BASHRC="${SB233_BASHRC:-/root/.bashrc}"
SB233_GITHUB_API="${SB233_GITHUB_API:-https://api.github.com}"
SB233_LANG_FILE="$SB233_ETC/lang"
SB233_CHANNEL_FILE="$SB233_ETC/channel"
SB233_CERT_FILE="$SB233_ETC/cert.conf"
SB233_CADDY_PORTS_FILE="$SB233_CADDY_ETC/ports.conf"

# Resolve through the /usr/local/bin symlinks so src/i18n.sh is found.
_sb233_self="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || echo "${BASH_SOURCE[0]}")"
_sb233_dir="$(cd "$(dirname "$_sb233_self")" && pwd)"
if [[ -f "$_sb233_dir/src/i18n.sh" ]]; then
    # shellcheck source=src/i18n.sh
    source "$_sb233_dir/src/i18n.sh"
elif [[ -f "$SB233_SH_DIR/src/i18n.sh" ]]; then
    # shellcheck disable=SC1091
    source "$SB233_SH_DIR/src/i18n.sh"
else
    echo "i18n.sh not found" >&2
    exit 1
fi

# Node fields being built or parsed; globals keep the add/change/fix pipeline shared.
P_PROTO="" P_PORT="" P_UUID="" P_PASSWORD="" P_HOST="" P_PATH="" P_METHOD=""
P_SNI="" P_PRIVATE_KEY="" P_PUBLIC_KEY="" P_USERNAME="" P_REMOTE_ADDR=""
P_REMOTE_PORT="" P_LISTEN="::" P_NO_AUTO_TLS=0 P_GEN_ONLY=0 P_NODE_DOMAIN=""
CERT_MODE="" CERT_DOMAIN="" CORE_CHANNEL="stable" PUBLIC_IP_CACHE="" P_OWN_PORT=""

print_separator() {
    echo -e "\033[34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
}
ui_info() { echo -e "\033[36m$*\033[0m"; }
ui_ok() { echo -e "\033[1;32m✔ $*\033[0m"; }
ui_warn() { echo -e "\033[33m⚠ $*\033[0m"; }
ui_err() { echo -e "\033[31m✘ $*\033[0m" >&2; }
ui_label() { echo -e "\033[36m$1\033[0m\033[1;32m$2\033[0m"; }
ui_detail() { printf '\033[36m  %-26s\033[0m\033[1;32m%s\033[0m\n' "$1" "$2"; }
ui_menu_item() { printf '\033[33m%2s. %s  %s\033[0m\n' "$1" "$2" "$3"; }
ui_prompt() { echo -n -e "\033[36m$1\033[0m"; }
ui_prompt_warn() { echo -n -e "\033[33m$1\033[0m"; }

is_interactive() { [[ -t 0 ]]; }

has_gum() { [[ "${SB233_NO_GUM:-0}" != 1 ]] && command -v gum >/dev/null 2>&1; }

# gum is cosmetic only: any download failure leaves the text menu in place.
ensure_gum() {
    has_gum && return 0
    [[ "${SB233_NO_GUM:-0}" == 1 ]] && return 1
    is_interactive || return 1
    local arch tag tmp
    case "$(uname -m)" in
    x86_64 | amd64) arch=x86_64 ;;
    aarch64 | arm64 | armv8*) arch=arm64 ;;
    *) return 1 ;;
    esac
    tag="$(fetch_stdout "$SB233_GITHUB_API/repos/charmbracelet/gum/releases/latest" 2>/dev/null |
        sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)"
    [[ -n "$tag" ]] || return 1
    tmp="$(mktemp -d)" || return 1
    if fetch "https://github.com/charmbracelet/gum/releases/download/${tag}/gum_${tag#v}_Linux_${arch}.tar.gz" "$tmp/gum.tar.gz" &&
        tar -xzf "$tmp/gum.tar.gz" -C "$tmp" 2>/dev/null; then
        local bin
        bin="$(find "$tmp" -type f -name gum | head -1)"
        if [[ -n "$bin" ]]; then
            mkdir -p "$SB233_LOCAL_BIN"
            install -m 755 "$bin" "$SB233_LOCAL_BIN/gum" 2>/dev/null || cp "$bin" "$SB233_LOCAL_BIN/gum"
            chmod +x "$SB233_LOCAL_BIN/gum" 2>/dev/null || true
            hash -r 2>/dev/null || true
        fi
    fi
    rm -rf "$tmp"
    has_gum
}

# Reads one line into the named variable; EOF yields empty so menus can exit.
read_line() {
    local __var="$1" __val=""
    IFS= read -r __val || __val=""
    printf -v "$__var" '%s' "$__val"
}

load_state() {
    if [[ -f "$SB233_LANG_FILE" ]]; then
        SB233_LANG="$(cat "$SB233_LANG_FILE")"
    fi
    case "$SB233_LANG" in fa | en | zh | ru) ;; *) SB233_LANG="en" ;; esac
    sb233_load_lang "$SB233_LANG"
    if [[ -f "$SB233_CHANNEL_FILE" ]]; then
        CORE_CHANNEL="$(cat "$SB233_CHANNEL_FILE")"
    fi
    case "$CORE_CHANNEL" in stable | beta) ;; *) CORE_CHANNEL="stable" ;; esac
    CERT_MODE="" CERT_DOMAIN=""
    if [[ -f "$SB233_CERT_FILE" ]]; then
        CERT_MODE="$(sed -n 's/^mode=//p' "$SB233_CERT_FILE" | head -1)"
        CERT_DOMAIN="$(sed -n 's/^domain=//p' "$SB233_CERT_FILE" | head -1)"
    fi
}

save_lang() {
    mkdir -p "$SB233_ETC"
    printf '%s\n' "$1" >"$SB233_LANG_FILE"
    SB233_LANG="$1"
    sb233_load_lang "$1"
}

save_channel() {
    mkdir -p "$SB233_ETC"
    printf '%s\n' "$1" >"$SB233_CHANNEL_FILE"
    CORE_CHANNEL="$1"
}

save_cert() {
    mkdir -p "$SB233_ETC"
    printf 'mode=%s\ndomain=%s\n' "$1" "$2" >"$SB233_CERT_FILE"
    CERT_MODE="$1" CERT_DOMAIN="$2"
}

core_bin() {
    if [[ -n "${SB233_CORE_BIN:-}" ]]; then
        echo "$SB233_CORE_BIN"
    else
        echo "$SB233_BIN_DIR_CORE/sing-box"
    fi
}

core_version() {
    local bin
    bin="$(core_bin)"
    [[ -x "$bin" ]] || return 1
    "$bin" version 2>/dev/null | head -1 | awk '{print $3}'
}

# Compares dotted versions; missing parts count as zero.
version_ge() {
    local a="$1" b="$2" i x y
    a="${a#v}" b="${b#v}"
    local -a ap bp
    IFS='.' read -ra ap <<<"$a"
    IFS='.' read -ra bp <<<"$b"
    for i in 0 1 2; do
        x="${ap[i]:-0}" y="${bp[i]:-0}"
        x="${x%%[^0-9]*}" y="${y%%[^0-9]*}"
        ((10#${x:-0} > 10#${y:-0})) && return 0
        ((10#${x:-0} < 10#${y:-0})) && return 1
    done
    return 0
}

arch_name() {
    case "$(uname -m)" in
    x86_64 | amd64) echo amd64 ;;
    aarch64 | arm64 | armv8*) echo arm64 ;;
    *) return 1 ;;
    esac
}

init_system() {
    if [[ -n "${SB233_INIT:-}" ]]; then
        echo "$SB233_INIT"
    elif command -v systemctl >/dev/null 2>&1; then
        echo systemd
    elif command -v rc-service >/dev/null 2>&1; then
        echo openrc
    else
        echo none
    fi
}

service_running() {
    pgrep -f "$SB233_BIN_DIR_CORE/sing-box run" >/dev/null 2>&1 ||
        pgrep -x sing-box >/dev/null 2>&1
}

caddy_running() { pgrep -x caddy >/dev/null 2>&1; }

service_action() {
    local name="$1" action="$2"
    if [[ "${SB233_NO_SERVICE:-0}" == 1 ]]; then
        return 0
    fi
    case "$(init_system)" in
    systemd) systemctl "$action" "$name" >/dev/null 2>&1 ;;
    openrc) rc-service "$name" "$action" >/dev/null 2>&1 ;;
    *) return 1 ;;
    esac
}

restart_services() {
    local with_caddy="${1:-0}"
    service_action sing-box restart || true
    if [[ "$with_caddy" == 1 ]]; then
        service_action caddy restart || true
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

get_ip() {
    if [[ -n "${SB233_PUBLIC_IP:-}" ]]; then
        echo "$SB233_PUBLIC_IP"
        return 0
    fi
    if [[ -n "$PUBLIC_IP_CACHE" ]]; then
        echo "$PUBLIC_IP_CACHE"
        return 0
    fi
    local ip="" family
    for family in 4 6; do
        ip="$(curl -fsSL -"$family" --max-time 5 https://one.one.one.one/cdn-cgi/trace 2>/dev/null |
            sed -n 's/^ip=//p' | head -1)"
        [[ -n "$ip" ]] && break
    done
    PUBLIC_IP_CACHE="$ip"
    echo "$ip"
}

addr_for_url() {
    local addr="$1"
    if [[ "$addr" == *:* && "$addr" != \[* ]]; then
        echo "[$addr]"
    else
        echo "$addr"
    fi
}

port_in_use() {
    local port="$1"
    if command -v ss >/dev/null 2>&1; then
        ss -tuln 2>/dev/null | awk '{print $5}' | grep -qE "[:.]${port}\$"
    elif command -v netstat >/dev/null 2>&1; then
        netstat -tuln 2>/dev/null | awk '{print $4}' | grep -qE "[:.]${port}\$"
    else
        return 1
    fi
}

random_port() {
    local port i
    for ((i = 0; i < 233; i++)); do
        port=$((RANDOM % 65091 + 445))
        if ! port_in_use "$port"; then
            echo "$port"
            return 0
        fi
    done
    echo "$port"
}

gen_uuid() {
    if [[ -r /proc/sys/kernel/random/uuid ]]; then
        cat /proc/sys/kernel/random/uuid
    else
        local bin
        bin="$(core_bin)"
        "$bin" generate uuid
    fi
}

valid_uuid() {
    [[ "$1" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]
}

valid_port() {
    [[ "$1" =~ ^[0-9]+$ ]] && ((10#$1 >= 1 && 10#$1 <= 65535))
}

valid_domain() {
    [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]]
}

ss_methods() {
    echo "2022-blake3-aes-128-gcm 2022-blake3-aes-256-gcm 2022-blake3-chacha20-poly1305 aes-128-gcm aes-256-gcm chacha20-ietf-poly1305 xchacha20-ietf-poly1305"
}

gen_ss_password() {
    local method="$1" bytes=32
    [[ "$method" == *aes-128* ]] && bytes=16
    head -c "$bytes" /dev/urandom | base64 | tr -d '\n'
}

random_ss2022_method() {
    local -a m=(2022-blake3-aes-128-gcm 2022-blake3-aes-256-gcm 2022-blake3-chacha20-poly1305)
    echo "${m[RANDOM % 3]}"
}

random_sni() {
    local -a s=(www.amazon.com www.ebay.com www.paypal.com dash.cloudflare.com www.microsoft.com www.apple.com)
    echo "${s[RANDOM % ${#s[@]}]}"
}

b64() { printf '%s' "$1" | base64 | tr -d '\n'; }
url_encode() {
    local str="$1" out="" i c
    for ((i = 0; i < ${#str}; i++)); do
        c="${str:i:1}"
        case "$c" in
        [A-Za-z0-9._~-]) out+="$c" ;;
        *)
            printf -v c '%%%02X' "'$c"
            out+="$c"
            ;;
        esac
    done
    echo "$out"
}

PROTOCOL_LIST=(
    TUIC Trojan Hysteria2 VMess-TCP VMess-WS VMess-HTTP VMess-QUIC Shadowsocks
    VMess-H2-TLS VMess-WS-TLS VLESS-H2-TLS VLESS-WS-TLS Trojan-H2-TLS Trojan-WS-TLS
    VMess-HTTPUpgrade-TLS VLESS-HTTPUpgrade-TLS Trojan-HTTPUpgrade-TLS
    VLESS-REALITY VLESS-HTTP2-REALITY AnyTLS Socks
)

normalize_protocol() {
    local p
    p="$(echo "$1" | tr '[:upper:]' '[:lower:]')"
    case "$p" in
    tuic) echo TUIC ;;
    trojan) echo Trojan ;;
    hy | hy2 | hysteria | hysteria2) echo Hysteria2 ;;
    tcp | vmess-tcp) echo VMess-TCP ;;
    ws | vmess-ws) echo VMess-WS ;;
    http | vmess-http) echo VMess-HTTP ;;
    quic | vmess-quic) echo VMess-QUIC ;;
    ss | shadowsocks) echo Shadowsocks ;;
    h2 | vmess-h2-tls) echo VMess-H2-TLS ;;
    wss | vmess-ws-tls) echo VMess-WS-TLS ;;
    vh2 | vless-h2-tls) echo VLESS-H2-TLS ;;
    vws | vless-ws-tls) echo VLESS-WS-TLS ;;
    th2 | trojan-h2-tls) echo Trojan-H2-TLS ;;
    tws | trojan-ws-tls) echo Trojan-WS-TLS ;;
    hu | vmess-httpupgrade-tls) echo VMess-HTTPUpgrade-TLS ;;
    vhu | vless-httpupgrade-tls) echo VLESS-HTTPUpgrade-TLS ;;
    thu | trojan-httpupgrade-tls) echo Trojan-HTTPUpgrade-TLS ;;
    r | reality | vless-reality) echo VLESS-REALITY ;;
    rh2 | vless-http2-reality) echo VLESS-HTTP2-REALITY ;;
    anytls) echo AnyTLS ;;
    socks) echo Socks ;;
    door | direct) echo Direct ;;
    vmess) echo VMess-TCP ;;
    vless) echo VLESS-REALITY ;;
    *) return 1 ;;
    esac
}

is_caddy_tls() { [[ "$1" == *-TLS ]]; }
is_reality() { [[ "$1" == *REALITY ]]; }
# Direct TLS protocols terminate TLS in sing-box itself, so they are the ones
# that can use either the shared self-signed pair or a domain ACME certificate.
is_direct_tls() {
    case "$1" in TUIC | Trojan | Hysteria2 | AnyTLS | VMess-QUIC) return 0 ;; *) return 1 ;; esac
}
needs_uuid() {
    case "$1" in TUIC | VMess-* | VLESS-*) return 0 ;; *) return 1 ;; esac
}
needs_password() {
    case "$1" in TUIC | Trojan* | Hysteria2 | AnyTLS | Shadowsocks | Socks) return 0 ;; *) return 1 ;; esac
}

ensure_self_cert() {
    local cer="$SB233_BIN_DIR_CORE/tls.cer" key="$SB233_BIN_DIR_CORE/tls.key"
    if [[ -s "$cer" && -s "$key" ]]; then
        return 0
    fi
    local bin pem
    bin="$(core_bin)"
    [[ -x "$bin" ]] || return 1
    mkdir -p "$SB233_BIN_DIR_CORE"
    pem="$("$bin" generate tls-keypair tls -m 456 2>/dev/null)" || return 1
    # The core prints the certificate block first, then the private key block.
    awk '/BEGIN CERTIFICATE/,/END CERTIFICATE/' <<<"$pem" >"$cer"
    awk '/BEGIN .*PRIVATE KEY/,/END .*PRIVATE KEY/' <<<"$pem" >"$key"
    chmod 600 "$key" 2>/dev/null || true
    [[ -s "$cer" && -s "$key" ]]
}

cert_fingerprint() {
    ensure_self_cert >/dev/null 2>&1 || return 1
    openssl x509 -in "$SB233_BIN_DIR_CORE/tls.cer" -noout -fingerprint -sha256 2>/dev/null |
        sed 's/^[^=]*=//; s/://g'
}

# Cloudflare DoH returns an empty body without the dns-json Accept header.
dns_records() {
    local domain="$1" type out=""
    for type in A AAAA; do
        out+=" $(curl -fsSL -H 'accept: application/dns-json' --max-time 8 \
            "https://one.one.one.one/dns-query?name=${domain}&type=${type}" 2>/dev/null |
            jq -r '.Answer[]?.data // empty' 2>/dev/null)"
    done
    out+=" $(getent ahosts "$domain" 2>/dev/null | awk '{print $1}' | sort -u)"
    echo "$out"
}

# Domain must resolve to this server or ACME issuance will fail later anyway.
validate_domain_dns() {
    local domain="$1"
    if [[ "${SB233_SKIP_DNS_CHECK:-0}" == 1 || "$P_GEN_ONLY" == 1 || "$P_NO_AUTO_TLS" == 1 ]]; then
        return 0
    fi
    local ip records
    ip="$(get_ip)"
    records="$(dns_records "$domain")"
    if [[ -n "$ip" && " $records " == *" $ip "* ]]; then
        return 0
    fi
    ui_err "$(msg err_dns_mismatch "$domain" "${ip:-?}")"
    if is_interactive; then
        ui_warn "$(msg dns_hint)"
        local _wait
        read_line _wait
        records="$(dns_records "$domain")"
        [[ -n "$ip" && " $records " == *" $ip "* ]] && return 0
        ui_err "$(msg err_dns_mismatch "$domain" "${ip:-?}")"
    fi
    return 1
}

# First direct-TLS node asks once; the choice is stored and reused afterwards.
ensure_cert_choice() {
    is_direct_tls "$P_PROTO" || return 0
    [[ -n "$P_NODE_DOMAIN" ]] && return 0
    if [[ -n "$CERT_MODE" ]]; then
        return 0
    fi
    if [[ "$P_GEN_ONLY" == 1 ]] || ! is_interactive; then
        CERT_MODE="self"
        return 0
    fi
    ui_info "$(msg cert_choose)"
    ui_menu_item 1 "🔐" "$(msg cert_self)"
    ui_menu_item 2 "🌐" "$(msg cert_domain)"
    local choice domain
    ui_prompt "$(msg prompt_select "1-2")"
    read_line choice
    if [[ "$choice" == 2 ]]; then
        ui_prompt "$(msg enter_domain)"
        read_line domain
        if ! valid_domain "$domain"; then
            ui_err "$(msg err_invalid_domain "$domain")"
            return 1
        fi
        validate_domain_dns "$domain" || return 1
        save_cert domain "$domain"
        ui_ok "$(msg cert_domain_saved "$domain")"
    else
        save_cert self ""
    fi
}

effective_cert_domain() {
    if [[ -n "$P_NODE_DOMAIN" ]]; then
        echo "$P_NODE_DOMAIN"
    elif [[ "$CERT_MODE" == domain && -n "$CERT_DOMAIN" ]]; then
        echo "$CERT_DOMAIN"
    fi
}

# TLS object for a direct TLS inbound; $1 = ALPN value or empty.
tls_json() {
    local alpn="$1" domain ver
    domain="$(effective_cert_domain)"
    if [[ -n "$domain" ]]; then
        ver="$(core_version || echo v1.14.0)"
        if version_ge "$ver" "1.14.0"; then
            jq -cn --arg d "$domain" --arg a "$alpn" \
                '{enabled:true,server_name:$d,certificate_provider:{type:"acme",domain:[$d]}}
                 + (if $a=="" then {} else {alpn:[$a]} end)'
        else
            jq -cn --arg d "$domain" --arg a "$alpn" \
                '{enabled:true,server_name:$d,acme:{domain:[$d]}}
                 + (if $a=="" then {} else {alpn:[$a]} end)'
        fi
    else
        ensure_self_cert || return 1
        jq -cn --arg c "$SB233_BIN_DIR_CORE/tls.cer" --arg k "$SB233_BIN_DIR_CORE/tls.key" \
            --arg a "$alpn" \
            '{enabled:true,server_name:"tls",certificate_path:$c,key_path:$k}
             + (if $a=="" then {} else {alpn:[$a]} end)'
    fi
}

caddy_ports() {
    local http=80 https=443
    if [[ -f "$SB233_CADDY_PORTS_FILE" ]]; then
        http="$(sed -n 's/^http=//p' "$SB233_CADDY_PORTS_FILE" | head -1)"
        https="$(sed -n 's/^https=//p' "$SB233_CADDY_PORTS_FILE" | head -1)"
    fi
    echo "${http:-80} ${https:-443}"
}

caddy_https_port() {
    local _http https
    read -r _http https <<<"$(caddy_ports)"
    echo "$https"
}

write_service_files() {
    local name="$1" exec_cmd="$2" desc="$3"
    case "$(init_system)" in
    systemd)
        mkdir -p "$SB233_SYSTEMD_DIR"
        cat >"$SB233_SYSTEMD_DIR/${name}.service" <<EOF
[Unit]
Description=$desc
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
            systemctl enable "$name" >/dev/null 2>&1 || true
        fi
        ;;
    openrc)
        mkdir -p "$SB233_INITD_DIR"
        cat >"$SB233_INITD_DIR/$name" <<EOF
#!/sbin/openrc-run
name="$name"
description="$desc"
command="${exec_cmd%% *}"
command_args="${exec_cmd#* }"
command_background=true
pidfile="/run/\${RC_SVCNAME}.pid"
output_log="$SB233_LOG_DIR/${name}.log"
error_log="$SB233_LOG_DIR/${name}-error.log"
depend() { need net; }
EOF
        chmod +x "$SB233_INITD_DIR/$name"
        if [[ "${SB233_NO_SERVICE:-0}" != 1 ]]; then
            rc-update add "$name" default >/dev/null 2>&1 || true
        fi
        ;;
    esac
}

write_singbox_service() {
    mkdir -p "$SB233_LOG_DIR"
    write_service_files sing-box \
        "$(core_bin) run -c $SB233_ETC/config.json -C $SB233_CONF_DIR" "sing-box service"
}

write_caddy_service() {
    write_service_files caddy \
        "$SB233_LOCAL_BIN/caddy run --config $SB233_CADDY_ETC/Caddyfile --adapter caddyfile" "Caddy"
}

write_caddyfile() {
    local http https
    read -r http https <<<"$(caddy_ports)"
    mkdir -p "$SB233_CADDY_SITES" "$SB233_CADDY_ETC/sites"
    cat >"$SB233_CADDY_ETC/Caddyfile" <<EOF
{
    admin off
    http_port $http
    https_port $https
}
import $SB233_CADDY_SITES/*.conf
import $SB233_CADDY_ETC/sites/*
EOF
}

ensure_caddy() {
    if [[ -x "$SB233_LOCAL_BIN/caddy" ]]; then
        [[ -f "$SB233_CADDY_ETC/Caddyfile" ]] || write_caddyfile
        return 0
    fi
    ui_info "$(msg caddy_installing)"
    local arch ver tmp
    arch="$(arch_name)" || {
        ui_err "$(msg err_arch "$(uname -m)")"
        return 1
    }
    ver="$(latest_tag caddyserver/caddy)" || return 1
    tmp="$(mktemp -d)"
    if ! fetch "https://github.com/caddyserver/caddy/releases/download/${ver}/caddy_${ver#v}_linux_${arch}.tar.gz" "$tmp/caddy.tar.gz"; then
        ui_err "$(msg err_download caddy)"
        rm -rf "$tmp"
        return 1
    fi
    tar -xzf "$tmp/caddy.tar.gz" -C "$tmp" caddy 2>/dev/null
    mkdir -p "$SB233_LOCAL_BIN"
    install -m 755 "$tmp/caddy" "$SB233_LOCAL_BIN/caddy"
    rm -rf "$tmp"
    # Busy 80/443 means ACME HTTP-01 may fail; warn instead of silently picking ports.
    if port_in_use 80 || port_in_use 443; then
        local hp sp
        hp="$(random_port)" sp="$(random_port)"
        mkdir -p "$SB233_CADDY_ETC"
        printf 'http=%s\nhttps=%s\n' "$hp" "$sp" >"$SB233_CADDY_PORTS_FILE"
        ui_warn "$(msg caddy_ports_warn "$hp" "$sp")"
        if is_interactive; then
            local _wait
            read_line _wait
        fi
    fi
    write_caddyfile
    write_caddy_service
}

write_caddy_site() {
    local host="$1" proto="$2" port="$3" path="$4"
    mkdir -p "$SB233_CADDY_SITES"
    local add_file="$SB233_CADDY_SITES/${host}.conf.add"
    [[ -f "$add_file" ]] || : >"$add_file"
    if [[ "$proto" == *H2-TLS ]]; then
        cat >"$SB233_CADDY_SITES/${host}.conf" <<EOF
$host {
    reverse_proxy $path h2c://127.0.0.1:$port {
        transport http {
            tls_insecure_skip_verify
        }
    }
    import $add_file
}
EOF
    else
        cat >"$SB233_CADDY_SITES/${host}.conf" <<EOF
$host {
    reverse_proxy $path 127.0.0.1:$port
    import $add_file
}
EOF
    fi
}

remove_caddy_site() {
    rm -f "$SB233_CADDY_SITES/$1.conf" "$SB233_CADDY_SITES/$1.conf.add"
}

write_main_config() {
    mkdir -p "$SB233_ETC" "$SB233_LOG_DIR" "$SB233_CONF_DIR"
    local ntp=false
    if [[ -f "$SB233_ETC/config.json" ]]; then
        ntp="$(jq -r '.ntp.enabled // false' "$SB233_ETC/config.json" 2>/dev/null || echo false)"
    elif [[ "${SB233_NTP_FALLBACK:-0}" == 1 ]]; then
        ntp=true
    fi
    jq -n --arg log "$SB233_LOG_DIR/access.log" --argjson ntp "$ntp" '
        {log:{level:"info",timestamp:true,output:$log}, dns:{},
         outbounds:[{type:"direct",tag:"direct"}]}
        + (if $ntp then {ntp:{enabled:true,server:"time.apple.com"}} else {} end)' \
        >"$SB233_ETC/config.json"
}

node_filename() {
    if is_caddy_tls "$P_PROTO" && [[ "$P_NO_AUTO_TLS" != 1 ]]; then
        echo "${P_PROTO}-${P_HOST}.json"
    else
        echo "${P_PROTO}-${P_PORT}.json"
    fi
}

# Builds the single-inbound JSON document for the current P_* fields.
build_node_json() {
    local tag tls transport users
    tag="$(node_filename)"
    tag="${tag%.json}"
    case "$P_PROTO" in
    TUIC)
        tls="$(tls_json h3)" || return 1
        jq -n --arg tag "$tag" --arg listen "$P_LISTEN" --argjson port "$P_PORT" \
            --arg uuid "$P_UUID" --arg pw "$P_PASSWORD" --argjson tls "$tls" \
            '{inbounds:[{type:"tuic",tag:$tag,listen:$listen,listen_port:$port,
                  users:[{uuid:$uuid,password:$pw}],congestion_control:"bbr",tls:$tls}]}'
        ;;
    Trojan)
        tls="$(tls_json "")" || return 1
        jq -n --arg tag "$tag" --arg listen "$P_LISTEN" --argjson port "$P_PORT" \
            --arg pw "$P_PASSWORD" --argjson tls "$tls" \
            '{inbounds:[{type:"trojan",tag:$tag,listen:$listen,listen_port:$port,
                  users:[{password:$pw}],tls:$tls}]}'
        ;;
    Hysteria2)
        tls="$(tls_json h3)" || return 1
        jq -n --arg tag "$tag" --arg listen "$P_LISTEN" --argjson port "$P_PORT" \
            --arg pw "$P_PASSWORD" --argjson tls "$tls" \
            '{inbounds:[{type:"hysteria2",tag:$tag,listen:$listen,listen_port:$port,
                  users:[{password:$pw}],tls:$tls}]}'
        ;;
    AnyTLS)
        tls="$(tls_json "")" || return 1
        jq -n --arg tag "$tag" --arg listen "$P_LISTEN" --argjson port "$P_PORT" \
            --arg pw "$P_PASSWORD" --argjson tls "$tls" \
            '{inbounds:[{type:"anytls",tag:$tag,listen:$listen,listen_port:$port,
                  users:[{password:$pw}],tls:$tls}]}'
        ;;
    Shadowsocks)
        jq -n --arg tag "$tag" --arg listen "$P_LISTEN" --argjson port "$P_PORT" \
            --arg method "$P_METHOD" --arg pw "$P_PASSWORD" \
            '{inbounds:[{type:"shadowsocks",tag:$tag,listen:$listen,listen_port:$port,
                  method:$method,password:$pw}]}'
        ;;
    Socks)
        jq -n --arg tag "$tag" --arg listen "$P_LISTEN" --argjson port "$P_PORT" \
            --arg user "$P_USERNAME" --arg pw "$P_PASSWORD" \
            '{inbounds:[{type:"socks",tag:$tag,listen:$listen,listen_port:$port,
                  users:[{username:$user,password:$pw}]}]}'
        ;;
    Direct)
        jq -n --arg tag "$tag" --arg listen "$P_LISTEN" --argjson port "$P_PORT" \
            --arg addr "$P_REMOTE_ADDR" --argjson rport "$P_REMOTE_PORT" \
            '{inbounds:[{type:"direct",tag:$tag,listen:$listen,listen_port:$port,
                  override_address:$addr,override_port:$rport}]}'
        ;;
    VMess-TCP | VMess-WS | VMess-HTTP | VMess-QUIC)
        case "$P_PROTO" in
        VMess-TCP) transport='null' ;;
        VMess-WS) transport='{"type":"ws"}' ;;
        VMess-HTTP) transport='{"type":"http"}' ;;
        VMess-QUIC) transport='{"type":"quic"}' ;;
        esac
        if [[ "$P_PROTO" == VMess-QUIC ]]; then
            tls="$(tls_json h3)" || return 1
        else
            tls='null'
        fi
        jq -n --arg tag "$tag" --arg listen "$P_LISTEN" --argjson port "$P_PORT" \
            --arg uuid "$P_UUID" --argjson transport "$transport" --argjson tls "$tls" \
            '{inbounds:[({type:"vmess",tag:$tag,listen:$listen,listen_port:$port,
                  users:[{uuid:$uuid,alterId:0}]}
                  + (if $transport then {transport:$transport} else {} end)
                  + (if $tls then {tls:$tls} else {} end))]}'
        ;;
    VLESS-REALITY | VLESS-HTTP2-REALITY)
        local flow="xtls-rprx-vision"
        transport='null'
        if [[ "$P_PROTO" == VLESS-HTTP2-REALITY ]]; then
            flow=""
            transport='{"type":"http"}'
        fi
        jq -n --arg tag "$tag" --arg listen "$P_LISTEN" --argjson port "$P_PORT" \
            --arg uuid "$P_UUID" --arg flow "$flow" --arg sni "$P_SNI" \
            --arg key "$P_PRIVATE_KEY" --arg pub "$P_PUBLIC_KEY" \
            --argjson transport "$transport" \
            '{inbounds:[({type:"vless",tag:$tag,listen:$listen,listen_port:$port,
                  users:[({uuid:$uuid} + (if $flow=="" then {} else {flow:$flow} end))],
                  tls:{enabled:true,server_name:$sni,reality:{enabled:true,
                    handshake:{server:$sni,server_port:443},private_key:$key,short_id:[""]}}}
                  + (if $transport then {transport:$transport} else {} end))],
                  outbounds:[{type:"direct",tag:("public_key_" + $pub)}]}'
        ;;
    *-TLS)
        local base="${P_PROTO%%-*}" kind
        kind="$(echo "$base" | tr '[:upper:]' '[:lower:]')"
        if [[ "$kind" == trojan ]]; then
            users="$(jq -cn --arg pw "$P_PASSWORD" '[{password:$pw}]')"
        elif [[ "$kind" == vmess ]]; then
            users="$(jq -cn --arg uuid "$P_UUID" '[{uuid:$uuid,alterId:0}]')"
        else
            users="$(jq -cn --arg uuid "$P_UUID" '[{uuid:$uuid}]')"
        fi
        case "$P_PROTO" in
        *WS-TLS)
            transport="$(jq -cn --arg path "$P_PATH" --arg host "$P_HOST" \
                '{type:"ws",path:$path,headers:{Host:$host},
                          early_data_header_name:"Sec-WebSocket-Protocol"}')"
            tls='null'
            ;;
        *HTTPUpgrade-TLS)
            transport="$(jq -cn --arg path "$P_PATH" --arg host "$P_HOST" \
                '{type:"httpupgrade",path:$path,host:$host}')"
            tls='null'
            ;;
        *H2-TLS)
            transport="$(jq -cn --arg path "$P_PATH" --arg host "$P_HOST" \
                '{type:"http",path:$path,host:[$host]}')"
            # Inner hop is loopback only; Caddy terminates the public TLS.
            ensure_self_cert || return 1
            tls="$(jq -cn --arg c "$SB233_BIN_DIR_CORE/tls.cer" \
                --arg k "$SB233_BIN_DIR_CORE/tls.key" \
                '{enabled:true,server_name:"tls",certificate_path:$c,key_path:$k,alpn:["h2"]}')"
            ;;
        esac
        jq -n --arg type "$kind" --arg tag "$tag" --arg listen "$P_LISTEN" \
            --argjson port "$P_PORT" --argjson users "$users" \
            --argjson transport "$transport" --argjson tls "$tls" \
            '{inbounds:[({type:$type,tag:$tag,listen:$listen,listen_port:$port,
                  users:$users,transport:$transport}
                  + (if $tls then {tls:$tls} else {} end))]}'
        ;;
    *)
        ui_err "$(msg err_unknown_protocol "$P_PROTO")"
        return 1
        ;;
    esac
}

reset_node_fields() {
    P_PROTO="" P_PORT="" P_UUID="" P_PASSWORD="" P_HOST="" P_PATH="" P_METHOD=""
    P_SNI="" P_PRIVATE_KEY="" P_PUBLIC_KEY="" P_USERNAME="" P_REMOTE_ADDR=""
    P_REMOTE_PORT="" P_LISTEN="::" P_NODE_DOMAIN=""
}

# Parses an existing node file back into P_* so change/fix/info share one path.
parse_config() {
    local file="$1" ib type transport listen
    [[ -f "$file" ]] || return 1
    reset_node_fields
    P_NO_AUTO_TLS=0
    ib="$(jq -c '.inbounds[0]' "$file")" || return 1
    type="$(jq -r '.type' <<<"$ib")"
    transport="$(jq -r '.transport.type // ""' <<<"$ib")"
    listen="$(jq -r '.listen // "::"' <<<"$ib")"
    P_LISTEN="$listen"
    P_PORT="$(jq -r '.listen_port' <<<"$ib")"
    P_UUID="$(jq -r '.users[0].uuid // ""' <<<"$ib")"
    P_PASSWORD="$(jq -r '.users[0].password // .password // ""' <<<"$ib")"
    P_USERNAME="$(jq -r '.users[0].username // ""' <<<"$ib")"
    P_METHOD="$(jq -r '.method // ""' <<<"$ib")"
    P_PATH="$(jq -r '.transport.path // ""' <<<"$ib")"
    P_SNI="$(jq -r '.tls.server_name // ""' <<<"$ib")"
    P_PRIVATE_KEY="$(jq -r '.tls.reality.private_key // ""' <<<"$ib")"
    P_PUBLIC_KEY="$(jq -r '.outbounds[]?.tag // empty' "$file" |
        sed -n 's/^public_key_//p' | head -1)"
    P_REMOTE_ADDR="$(jq -r '.override_address // ""' <<<"$ib")"
    P_REMOTE_PORT="$(jq -r '.override_port // ""' <<<"$ib")"
    P_NODE_DOMAIN="$(jq -r '.tls.certificate_provider.domain[0] // .tls.acme.domain[0] // ""' <<<"$ib")"
    P_HOST="$(jq -r '.transport.headers.Host // .transport.host // ""' <<<"$ib")"
    if [[ "$P_HOST" == \[* ]]; then
        P_HOST="$(jq -r '.transport.host[0] // ""' <<<"$ib")"
    fi
    local base=""
    case "$type" in
    tuic) P_PROTO="TUIC" ;;
    trojan) base="Trojan" ;;
    hysteria2) P_PROTO="Hysteria2" ;;
    anytls) P_PROTO="AnyTLS" ;;
    shadowsocks) P_PROTO="Shadowsocks" ;;
    socks) P_PROTO="Socks" ;;
    direct) P_PROTO="Direct" ;;
    vmess) base="VMess" ;;
    vless) base="VLESS" ;;
    *) return 1 ;;
    esac
    if [[ -n "$base" ]]; then
        local reality
        reality="$(jq -r '.tls.reality.enabled // false' <<<"$ib")"
        if [[ "$reality" == true ]]; then
            if [[ "$transport" == http ]]; then
                P_PROTO="VLESS-HTTP2-REALITY"
            else
                P_PROTO="VLESS-REALITY"
            fi
        elif [[ "$listen" == "127.0.0.1" || -n "$P_HOST" && "$transport" =~ ^(ws|http|httpupgrade)$ && "$base" != VMess ]] ||
            [[ "$transport" =~ ^(ws|httpupgrade)$ && -n "$P_PATH" ]]; then
            case "$transport" in
            ws) P_PROTO="${base}-WS-TLS" ;;
            http) P_PROTO="${base}-H2-TLS" ;;
            httpupgrade) P_PROTO="${base}-HTTPUpgrade-TLS" ;;
            *) P_PROTO="$base" ;;
            esac
            # Host may only exist in the file name for H2 nodes.
            if [[ -z "$P_HOST" ]]; then
                local bn
                bn="$(basename "$file" .json)"
                P_HOST="${bn#"${P_PROTO}"-}"
            fi
            if [[ "$listen" == "::" ]]; then
                P_NO_AUTO_TLS=1
            else
                P_NO_AUTO_TLS=0
            fi
        else
            case "$base:$transport" in
            VMess:) P_PROTO="VMess-TCP" ;;
            VMess:ws) P_PROTO="VMess-WS" ;;
            VMess:http) P_PROTO="VMess-HTTP" ;;
            VMess:quic) P_PROTO="VMess-QUIC" ;;
            Trojan:) P_PROTO="Trojan" ;;
            *) P_PROTO="$base" ;;
            esac
        fi
    fi
    [[ "$P_SNI" == tls ]] && P_SNI=""
    return 0
}

list_configs() {
    [[ -d "$SB233_CONF_DIR" ]] || return 0
    find "$SB233_CONF_DIR" -maxdepth 1 -name '*.json' -type f | sort
}

# Fuzzy name match: a single substring hit wins, several hits ask the user.
resolve_config() {
    local name="${1:-}" file
    if [[ -z "$name" ]]; then
        select_config || return 1
        echo "$SELECTED_CONFIG"
        return 0
    fi
    if [[ -f "$name" ]]; then
        echo "$name"
        return 0
    fi
    if [[ -f "$SB233_CONF_DIR/$name" ]]; then
        echo "$SB233_CONF_DIR/$name"
        return 0
    fi
    if [[ -f "$SB233_CONF_DIR/${name}.json" ]]; then
        echo "$SB233_CONF_DIR/${name}.json"
        return 0
    fi
    # Aliases (hy2, reality, wss...) match the canonical protocol in the file
    # name; domains match inside the file for no-auto-tls nodes.
    local canonical=""
    canonical="$(normalize_protocol "$name" 2>/dev/null || true)"
    local -a hits=()
    while IFS= read -r file; do
        if [[ -n "$canonical" ]]; then
            # Alias match wins over substring so "ss" does not hit VLESS files.
            if basename "$file" | grep -qiF -- "$canonical"; then
                hits+=("$file")
            fi
        elif basename "$file" | grep -qiF -- "$name" ||
            grep -qiF -- "\"$name\"" "$file"; then
            hits+=("$file")
        fi
    done < <(list_configs | head -233)
    if [[ ${#hits[@]} -eq 1 ]]; then
        echo "${hits[0]}"
        return 0
    fi
    if [[ ${#hits[@]} -eq 0 ]]; then
        ui_err "$(msg config_not_found "$name")"
        return 1
    fi
    local i choice
    for i in "${!hits[@]}"; do
        ui_menu_item $((i + 1)) "📄" "$(basename "${hits[i]}")" >&2
    done
    ui_prompt "$(msg prompt_select "1-${#hits[@]}")" >&2
    read_line choice
    if [[ "$choice" =~ ^[0-9]+$ ]] && ((choice >= 1 && choice <= ${#hits[@]})); then
        echo "${hits[choice - 1]}"
        return 0
    fi
    ui_err "$(msg invalid_option "1-${#hits[@]}")"
    return 1
}

SELECTED_CONFIG=""
select_config() {
    local -a files=()
    local file
    while IFS= read -r file; do
        files+=("$file")
    done < <(list_configs)
    if [[ ${#files[@]} -eq 0 ]]; then
        ui_warn "$(msg no_config)"
        return 1
    fi
    # Selection UI goes to stderr: callers capture the chosen path from stdout.
    ui_info "$(msg select_config)" >&2
    local i choice
    for i in "${!files[@]}"; do
        ui_menu_item $((i + 1)) "📄" "$(basename "${files[i]}" .json)" >&2
    done
    ui_prompt "$(msg prompt_select "1-${#files[@]}")" >&2
    read_line choice
    if [[ "$choice" =~ ^[0-9]+$ ]] && ((choice >= 1 && choice <= ${#files[@]})); then
        SELECTED_CONFIG="${files[choice - 1]}"
        return 0
    fi
    ui_err "$(msg invalid_option "1-${#files[@]}")"
    return 1
}

node_address() {
    local domain
    domain="$(effective_cert_domain)"
    if is_caddy_tls "$P_PROTO" && [[ "$P_NO_AUTO_TLS" != 1 ]]; then
        echo "$P_HOST"
    elif is_direct_tls "$P_PROTO" && [[ -n "$domain" ]]; then
        echo "$domain"
    elif is_caddy_tls "$P_PROTO"; then
        echo "$P_HOST"
    else
        get_ip
    fi
}

node_public_port() {
    if is_caddy_tls "$P_PROTO" && [[ "$P_NO_AUTO_TLS" != 1 ]]; then
        caddy_https_port
    else
        echo "$P_PORT"
    fi
}

share_url() {
    local addr port name domain
    addr="$(node_address)"
    port="$(node_public_port)"
    name="SBox-${P_PROTO}-${addr}"
    domain="$(effective_cert_domain)"
    local hostport
    hostport="$(addr_for_url "$addr"):${port}"
    case "$P_PROTO" in
    Direct)
        ui_err "$(msg err_no_link)"
        return 1
        ;;
    TUIC)
        if [[ -n "$domain" ]]; then
            echo "tuic://${P_UUID}:${P_PASSWORD}@${hostport}?alpn=h3&congestion_control=bbr&sni=${domain}#${name}"
        else
            echo "tuic://${P_UUID}:${P_PASSWORD}@${hostport}?alpn=h3&insecure=1&allowInsecure=1&congestion_control=bbr#${name}"
        fi
        ;;
    Trojan)
        if [[ -n "$domain" ]]; then
            echo "trojan://${P_PASSWORD}@${hostport}?security=tls&type=tcp&sni=${domain}#${name}"
        else
            echo "trojan://${P_PASSWORD}@${hostport}?security=tls&type=tcp&allowInsecure=1#${name}"
        fi
        ;;
    Hysteria2)
        if [[ -n "$domain" ]]; then
            echo "hysteria2://${P_PASSWORD}@${hostport}?sni=${domain}#${name}"
        else
            echo "hysteria2://${P_PASSWORD}@${hostport}?insecure=1&allowInsecure=1&pinSHA256=$(cert_fingerprint)#${name}"
        fi
        ;;
    AnyTLS)
        if [[ -n "$domain" ]]; then
            echo "anytls://${P_PASSWORD}@${hostport}?sni=${domain}#${name}"
        else
            echo "anytls://${P_PASSWORD}@${hostport}?insecure=1&allowInsecure=1#${name}"
        fi
        ;;
    Shadowsocks)
        echo "ss://$(b64 "${P_METHOD}:${P_PASSWORD}")@${hostport}#${name}"
        ;;
    Socks)
        echo "socks://$(b64 "${P_USERNAME}:${P_PASSWORD}")@${hostport}#${name}"
        ;;
    VLESS-REALITY)
        echo "vless://${P_UUID}@${hostport}?encryption=none&security=reality&type=tcp&sni=${P_SNI}&pbk=${P_PUBLIC_KEY}&fp=chrome&flow=xtls-rprx-vision#${name}"
        ;;
    VLESS-HTTP2-REALITY)
        echo "vless://${P_UUID}@${hostport}?encryption=none&security=reality&type=http&sni=${P_SNI}&pbk=${P_PUBLIC_KEY}&fp=chrome#${name}"
        ;;
    VMess-TCP | VMess-WS | VMess-HTTP | VMess-QUIC)
        local net=tcp tls=""
        case "$P_PROTO" in
        VMess-WS) net=ws ;;
        VMess-HTTP) net=http ;;
        VMess-QUIC) net=quic tls=tls ;;
        esac
        local json
        json="$(jq -cn --arg ps "$name" --arg add "$addr" --arg port "$port" \
            --arg id "$P_UUID" --arg net "$net" --arg tls "$tls" \
            '{v:"2",ps:$ps,add:$add,port:$port,id:$id,aid:"0",scy:"auto",
                  net:$net,type:"none",host:"",path:"",tls:$tls,sni:"",alpn:""}')"
        echo "vmess://$(b64 "$json")"
        ;;
    *-TLS)
        local type=ws
        case "$P_PROTO" in
        *H2-TLS) type=http ;;
        *HTTPUpgrade-TLS) type=httpupgrade ;;
        esac
        local enc_path
        enc_path="$(url_encode "$P_PATH")"
        case "$P_PROTO" in
        VMess-*)
            local json
            json="$(jq -cn --arg ps "$name" --arg add "$addr" --arg port "$port" \
                --arg id "$P_UUID" --arg net "$type" --arg host "$P_HOST" \
                --arg path "$P_PATH" \
                '{v:"2",ps:$ps,add:$add,port:$port,id:$id,aid:"0",scy:"auto",
                          net:$net,type:"none",host:$host,path:$path,tls:"tls",
                          sni:$host,alpn:""}')"
            echo "vmess://$(b64 "$json")"
            ;;
        VLESS-*)
            echo "vless://${P_UUID}@${hostport}?encryption=none&security=tls&type=${type}&host=${P_HOST}&path=${enc_path}&sni=${P_HOST}&fp=chrome#${name}"
            ;;
        Trojan-*)
            echo "trojan://${P_PASSWORD}@${hostport}?security=tls&type=${type}&host=${P_HOST}&path=${enc_path}&sni=${P_HOST}#${name}"
            ;;
        esac
        ;;
    esac
}

print_info() {
    local addr port domain
    addr="$(node_address)"
    port="$(node_public_port)"
    domain="$(effective_cert_domain)"
    print_separator
    ui_detail "$(msg protocol):" "$P_PROTO"
    ui_detail "$(msg address):" "$addr"
    ui_detail "$(msg port):" "$port"
    [[ -n "$P_UUID" ]] && ui_detail "UUID:" "$P_UUID"
    [[ -n "$P_PASSWORD" ]] && ui_detail "$(msg password):" "$P_PASSWORD"
    [[ -n "$P_USERNAME" ]] && ui_detail "$(msg username):" "$P_USERNAME"
    [[ -n "$P_METHOD" ]] && ui_detail "$(msg method):" "$P_METHOD"
    if is_caddy_tls "$P_PROTO"; then
        ui_detail "$(msg host):" "$P_HOST"
        ui_detail "$(msg path):" "$P_PATH"
        ui_detail "$(msg transport):" "${P_PROTO##*-}"
        if [[ "$P_NO_AUTO_TLS" == 1 ]]; then
            ui_detail "TLS:" "no-auto-tls"
        else
            ui_detail "TLS:" "Caddy (ACME)"
        fi
    fi
    if is_reality "$P_PROTO"; then
        ui_detail "SNI:" "$P_SNI"
        ui_detail "$(msg public_key):" "$P_PUBLIC_KEY"
        [[ "$P_PROTO" == VLESS-REALITY ]] && ui_detail "$(msg flow):" "xtls-rprx-vision"
    fi
    if is_direct_tls "$P_PROTO"; then
        if [[ -n "$domain" ]]; then
            ui_detail "TLS:" "ACME ($domain)"
        else
            ui_detail "TLS:" "self-signed"
            ui_warn "$(msg allow_insecure_note)"
            if [[ "$P_PROTO" == Hysteria2 ]]; then
                ui_detail "$(msg fingerprint):" "$(cert_fingerprint)"
            fi
        fi
        [[ "$P_PROTO" == TUIC ]] && ui_detail "$(msg congestion):" "bbr"
    fi
    if [[ "$P_PROTO" == Direct ]]; then
        ui_detail "$(msg address):" "${P_REMOTE_ADDR}:${P_REMOTE_PORT}"
    fi
    if [[ "$P_PROTO" != Direct ]]; then
        ui_label "$(msg share_link): " "$(share_url)"
    fi
    if ! service_running && [[ "${SB233_NO_SERVICE:-0}" != 1 ]]; then
        ui_warn "$(msg service_stopped_warn)"
    fi
    print_separator
}

# Validates P_* fields, writes the node file, updates Caddy and restarts.
finalize_node() {
    local old_file="${1:-}"
    if is_caddy_tls "$P_PROTO" && [[ "$P_NO_AUTO_TLS" != 1 ]]; then
        P_LISTEN="127.0.0.1"
    elif [[ "$P_LISTEN" == "127.0.0.1" && "$P_NO_AUTO_TLS" == 1 ]]; then
        P_LISTEN="::"
    fi
    local json
    json="$(build_node_json)" || return 1
    # gen must stay side-effect free apart from the self-signed cert check.
    if [[ "$P_GEN_ONLY" == 1 ]]; then
        echo "$json"
        return 0
    fi
    if is_caddy_tls "$P_PROTO" && [[ "$P_NO_AUTO_TLS" != 1 ]]; then
        ensure_caddy || return 1
    fi
    mkdir -p "$SB233_CONF_DIR"
    [[ -f "$SB233_ETC/config.json" ]] || write_main_config
    local file
    file="$SB233_CONF_DIR/$(node_filename)"
    echo "$json" >"$file"
    chmod 600 "$file" 2>/dev/null || true
    if is_caddy_tls "$P_PROTO" && [[ "$P_NO_AUTO_TLS" != 1 ]]; then
        write_caddy_site "$P_HOST" "$P_PROTO" "$P_PORT" "$P_PATH"
    fi
    if [[ -n "$old_file" && "$old_file" != "$file" ]]; then
        rm -f "$old_file"
    fi
    if [[ "${SB233_QUIET:-0}" != 1 ]]; then
        restart_services "$(is_caddy_tls "$P_PROTO" && echo 1 || echo 0)"
        print_info
    fi
}

auto_value() {
    # Positionals may be empty or the literal "auto" to request generation.
    [[ -z "${1:-}" || "${1:-}" == auto ]]
}

gen_reality_keys() {
    local bin out
    bin="$(core_bin)"
    [[ -x "$bin" ]] || {
        ui_err "$(msg err_core_missing)"
        return 1
    }
    out="$("$bin" generate reality-keypair 2>/dev/null)" || return 1
    P_PRIVATE_KEY="$(echo "$out" | sed -n 's/^[Pp]rivate[Kk]ey:[[:space:]]*//p' | head -1)"
    P_PUBLIC_KEY="$(echo "$out" | sed -n 's/^[Pp]ublic[Kk]ey:[[:space:]]*//p' | head -1)"
    [[ -n "$P_PRIVATE_KEY" && -n "$P_PUBLIC_KEY" ]]
}

# Fills defaults and validates; shared by menu add, CLI add and full change.
prepare_node() {
    if [[ "$P_PROTO" == AnyTLS ]]; then
        local ver
        ver="$(core_version || echo v0.0.0)"
        if ! version_ge "$ver" "1.12.0"; then
            ui_err "$(msg err_anytls_version "$ver")"
            return 1
        fi
    fi
    ensure_cert_choice || return 1
    if is_caddy_tls "$P_PROTO"; then
        if [[ -z "$P_HOST" ]]; then
            ui_err "$(msg err_domain_required)"
            return 1
        fi
        if ! valid_domain "$P_HOST"; then
            ui_err "$(msg err_invalid_domain "$P_HOST")"
            return 1
        fi
        validate_domain_dns "$P_HOST" || return 1
        auto_value "$P_PATH" && P_PATH="/$(gen_uuid)"
        auto_value "$P_PORT" && P_PORT="$(random_port)"
    else
        auto_value "$P_PORT" && P_PORT="$(random_port)"
    fi
    if ! valid_port "$P_PORT"; then
        ui_err "$(msg err_invalid_port "$P_PORT")"
        return 1
    fi
    if [[ "$P_GEN_ONLY" != 1 ]] && port_in_use "$P_PORT" &&
        [[ "${SB233_SKIP_PORT_CHECK:-0}" != 1 ]]; then
        # The node's own current port is fine when rewriting in place.
        if [[ -z "${P_OWN_PORT:-}" || "$P_PORT" != "$P_OWN_PORT" ]]; then
            ui_err "$(msg err_port_in_use "$P_PORT")"
            return 1
        fi
    fi
    if needs_uuid "$P_PROTO"; then
        auto_value "$P_UUID" && P_UUID="$(gen_uuid)"
        if ! valid_uuid "$P_UUID"; then
            ui_err "$(msg err_invalid_uuid "$P_UUID")"
            return 1
        fi
    fi
    if [[ "$P_PROTO" == Shadowsocks ]]; then
        auto_value "$P_METHOD" && P_METHOD="$(random_ss2022_method)"
        if [[ " $(ss_methods) " != *" $P_METHOD "* ]]; then
            ui_err "$(msg err_invalid_method "$P_METHOD")"
            return 1
        fi
        if auto_value "$P_PASSWORD"; then
            P_PASSWORD="$(gen_ss_password "$P_METHOD")"
        elif [[ "$P_METHOD" == 2022-* ]]; then
            # SS2022 keys must be base64 of the exact length; fix instead of failing.
            local want=32
            [[ "$P_METHOD" == *aes-128* ]] && want=16
            local have
            have="$(printf '%s' "$P_PASSWORD" | base64 -d 2>/dev/null | wc -c)"
            if [[ "$have" != "$want" ]]; then
                ui_warn "$(msg err_invalid_method "$P_METHOD")"
                P_PASSWORD="$(gen_ss_password "$P_METHOD")"
            fi
        fi
    elif needs_password "$P_PROTO"; then
        if auto_value "$P_PASSWORD"; then
            if [[ "$P_PROTO" == TUIC ]]; then
                P_PASSWORD="$P_UUID"
            else
                P_PASSWORD="$(gen_uuid)"
            fi
        fi
    fi
    if [[ "$P_PROTO" == Socks ]]; then
        auto_value "$P_USERNAME" && P_USERNAME="233boy"
    fi
    if is_reality "$P_PROTO"; then
        auto_value "$P_SNI" && P_SNI="$(random_sni)"
        if [[ -z "$P_PRIVATE_KEY" || -z "$P_PUBLIC_KEY" ]]; then
            gen_reality_keys || return 1
        fi
    fi
    if [[ -n "$P_PATH" && "$P_PATH" != /* ]]; then
        ui_err "$(msg err_invalid_path "$P_PATH")"
        return 1
    fi
    if [[ "$P_PROTO" == Direct ]]; then
        if [[ -z "$P_REMOTE_ADDR" ]] || ! valid_port "$P_REMOTE_PORT"; then
            ui_err "$(msg err_empty)"
            return 1
        fi
    fi
    return 0
}

# Parses add-style positionals for the current protocol into P_*.
parse_add_args() {
    if is_caddy_tls "$P_PROTO"; then
        P_HOST="${1:-}"
        if [[ "$P_PROTO" == Trojan-* ]]; then
            P_PASSWORD="${2:-}"
        else
            P_UUID="${2:-}"
        fi
        P_PATH="${3:-}"
        return 0
    fi
    case "$P_PROTO" in
    TUIC | VMess-TCP | VMess-WS | VMess-HTTP | VMess-QUIC)
        P_PORT="${1:-}" P_UUID="${2:-}"
        ;;
    Trojan | Hysteria2)
        P_PORT="${1:-}" P_PASSWORD="${2:-}"
        ;;
    AnyTLS)
        P_PORT="${1:-}" P_PASSWORD="${2:-}"
        if [[ -n "${3:-}" && "${3:-}" != auto ]]; then
            P_NODE_DOMAIN="$3"
            if ! valid_domain "$P_NODE_DOMAIN"; then
                ui_err "$(msg err_invalid_domain "$P_NODE_DOMAIN")"
                return 1
            fi
            validate_domain_dns "$P_NODE_DOMAIN" || return 1
            save_cert domain "$P_NODE_DOMAIN"
        fi
        ;;
    Shadowsocks)
        P_PORT="${1:-}" P_PASSWORD="${2:-}" P_METHOD="${3:-}"
        ;;
    VLESS-REALITY | VLESS-HTTP2-REALITY)
        P_PORT="${1:-}" P_UUID="${2:-}" P_SNI="${3:-}"
        ;;
    Socks)
        P_PORT="${1:-}" P_USERNAME="${2:-}" P_PASSWORD="${3:-}"
        ;;
    Direct)
        P_PORT="${1:-}" P_REMOTE_ADDR="${2:-}" P_REMOTE_PORT="${3:-}"
        if is_interactive; then
            if [[ -z "$P_PORT" ]]; then
                ui_prompt "$(msg enter_port)"
                read_line P_PORT
            fi
            if [[ -z "$P_REMOTE_ADDR" ]]; then
                ui_prompt "$(msg enter_target_addr)"
                read_line P_REMOTE_ADDR
            fi
            if [[ -z "$P_REMOTE_PORT" ]]; then
                ui_prompt "$(msg enter_target_port)"
                read_line P_REMOTE_PORT
            fi
        fi
        ;;
    esac
}

add_node() {
    local proto_input="${1:-}"
    shift || true
    P_GEN_ONLY="${P_GEN_ONLY:-0}"
    local keep_no_auto="${P_NO_AUTO_TLS:-0}"
    reset_node_fields
    P_NO_AUTO_TLS="$keep_no_auto"
    if [[ -z "$proto_input" ]]; then
        select_protocol || return 1
        proto_input="$SELECTED_PROTOCOL"
        menu_add_prompts || return 1
        prepare_node || return 1
        finalize_node
        return $?
    fi
    if ! P_PROTO="$(normalize_protocol "$proto_input")"; then
        ui_err "$(msg err_unknown_protocol "$proto_input")"
        ui_info "$(msg usage_add)"
        return 1
    fi
    if [[ "$P_NO_AUTO_TLS" == 1 ]] && ! is_caddy_tls "$P_PROTO"; then
        ui_err "$(msg err_change_unsupported no-auto-tls)"
        return 1
    fi
    parse_add_args "$@" || return 1
    prepare_node || return 1
    finalize_node
}

SELECTED_PROTOCOL=""
select_protocol() {
    ui_info "$(msg select_protocol)"
    local i choice
    for i in "${!PROTOCOL_LIST[@]}"; do
        ui_menu_item $((i + 1)) "🔹" "${PROTOCOL_LIST[i]}"
    done
    ui_prompt "$(msg prompt_select "1-${#PROTOCOL_LIST[@]}")"
    read_line choice
    if [[ "$choice" =~ ^[0-9]+$ ]] && ((choice >= 1 && choice <= ${#PROTOCOL_LIST[@]})); then
        SELECTED_PROTOCOL="${PROTOCOL_LIST[choice - 1]}"
        P_PROTO="$SELECTED_PROTOCOL"
        return 0
    fi
    ui_err "$(msg invalid_option "1-${#PROTOCOL_LIST[@]}")"
    return 1
}

menu_add_prompts() {
    if is_caddy_tls "$P_PROTO"; then
        ui_prompt "$(msg enter_domain)"
        read_line P_HOST
        return 0
    fi
    ui_prompt "$(msg enter_port)"
    read_line P_PORT
    case "$P_PROTO" in
    Shadowsocks)
        local -a methods
        read -ra methods <<<"$(ss_methods)"
        local i choice
        for i in "${!methods[@]}"; do
            ui_menu_item $((i + 1)) "🔐" "${methods[i]}"
        done
        ui_prompt "$(msg prompt_select "1-${#methods[@]}")"
        read_line choice
        if [[ "$choice" =~ ^[0-9]+$ ]] && ((choice >= 1 && choice <= ${#methods[@]})); then
            P_METHOD="${methods[choice - 1]}"
        fi
        ui_prompt "$(msg enter_password)"
        read_line P_PASSWORD
        ;;
    Socks)
        ui_prompt "$(msg enter_username)"
        read_line P_USERNAME
        ui_prompt "$(msg enter_password)"
        read_line P_PASSWORD
        ;;
    Direct)
        ui_prompt "$(msg enter_target_addr)"
        read_line P_REMOTE_ADDR
        ui_prompt "$(msg enter_target_port)"
        read_line P_REMOTE_PORT
        ;;
    esac
}

change_items_for() {
    local proto="$1"
    echo "new full"
    if is_caddy_tls "$proto"; then
        echo "host path"
        [[ "$P_NO_AUTO_TLS" != 1 ]] && echo "web port"
    else
        echo "port"
    fi
    needs_uuid "$proto" && echo "id"
    needs_password "$proto" && echo "passwd"
    [[ "$proto" == Shadowsocks ]] && echo "method"
    is_reality "$proto" && echo "key sni"
    [[ "$proto" == Direct ]] && echo "host port"
    return 0
}

change_node() {
    local name="${1:-}" item="${2:-}"
    shift 2 2>/dev/null || shift $#
    local file
    file="$(resolve_config "$name")" || return 1
    parse_config "$file" || return 1
    local old_host="$P_HOST" old_proto="$P_PROTO"
    P_OWN_PORT="$P_PORT"
    if [[ -z "$item" ]]; then
        local -a items
        read -ra items <<<"$(change_items_for "$P_PROTO" | tr '\n' ' ')"
        ui_info "$(msg select_item)"
        local i choice
        for i in "${!items[@]}"; do
            ui_menu_item $((i + 1)) "✏️" "$(msg "ch_${items[i]}" 2>/dev/null || echo "${items[i]}")"
        done
        ui_prompt "$(msg prompt_select "1-${#items[@]}")"
        read_line choice
        if [[ "$choice" =~ ^[0-9]+$ ]] && ((choice >= 1 && choice <= ${#items[@]})); then
            item="${items[choice - 1]}"
        else
            ui_err "$(msg invalid_option "1-${#items[@]}")"
            return 1
        fi
    fi
    local value="${1:-}"
    prompt_if_needed() {
        if [[ -z "$value" ]] && is_interactive; then
            ui_prompt "$(msg enter_new_value)"
            read_line value
        fi
    }
    case "$item" in
    full)
        if [[ $# -gt 0 ]]; then
            local keep_proto="$P_PROTO" keep_no_auto="$P_NO_AUTO_TLS"
            reset_node_fields
            P_PROTO="$keep_proto" P_NO_AUTO_TLS="$keep_no_auto"
            parse_add_args "$@" || return 1
        fi
        ;;
    new)
        prompt_if_needed
        local new_proto
        if ! new_proto="$(normalize_protocol "$value")"; then
            if is_interactive && [[ -z "$value" ]]; then
                select_protocol || return 1
                new_proto="$SELECTED_PROTOCOL"
            else
                ui_err "$(msg err_unknown_protocol "$value")"
                return 1
            fi
        fi
        # Keep reusable credentials, drop fields the new protocol cannot use.
        P_PROTO="$new_proto"
        if is_caddy_tls "$P_PROTO"; then
            P_PORT=""
            if [[ -z "$P_HOST" ]] && is_interactive; then
                ui_prompt "$(msg enter_domain)"
                read_line P_HOST
            fi
        elif is_caddy_tls "$old_proto"; then
            P_PORT=""
            P_HOST="" P_PATH=""
        fi
        if ! is_reality "$P_PROTO"; then
            P_PRIVATE_KEY="" P_PUBLIC_KEY="" P_SNI=""
        fi
        if [[ "$P_PROTO" != Shadowsocks ]]; then
            P_METHOD=""
        fi
        P_NODE_DOMAIN=""
        ;;
    port)
        if is_caddy_tls "$P_PROTO"; then
            if [[ "$P_NO_AUTO_TLS" == 1 ]]; then
                ui_err "$(msg err_change_unsupported port)"
                return 1
            fi
            prompt_if_needed
            auto_value "$value" && value="$(random_port)"
            if ! valid_port "$value"; then
                ui_err "$(msg err_invalid_port "$value")"
                return 1
            fi
            local http _https
            read -r http _https <<<"$(caddy_ports)"
            mkdir -p "$SB233_CADDY_ETC"
            printf 'http=%s\nhttps=%s\n' "$http" "$value" >"$SB233_CADDY_PORTS_FILE"
            write_caddyfile
            restart_services 1
            print_info
            return 0
        fi
        prompt_if_needed
        P_PORT="$value"
        ;;
    passwd)
        if ! needs_password "$P_PROTO"; then
            ui_err "$(msg err_change_unsupported passwd)"
            return 1
        fi
        prompt_if_needed
        P_PASSWORD="$value"
        ;;
    id)
        if ! needs_uuid "$P_PROTO"; then
            ui_err "$(msg err_change_unsupported id)"
            return 1
        fi
        prompt_if_needed
        P_UUID="$value"
        if [[ "$P_PROTO" == TUIC && "$P_PASSWORD" == "" ]]; then
            P_PASSWORD="$value"
        fi
        ;;
    host)
        if [[ "$P_PROTO" == Direct ]]; then
            prompt_if_needed
            P_REMOTE_ADDR="$value"
        elif is_caddy_tls "$P_PROTO"; then
            prompt_if_needed
            P_HOST="$value"
        else
            ui_err "$(msg err_change_unsupported host)"
            return 1
        fi
        ;;
    path)
        if ! is_caddy_tls "$P_PROTO"; then
            ui_err "$(msg err_change_unsupported path)"
            return 1
        fi
        prompt_if_needed
        P_PATH="$value"
        ;;
    web)
        if ! is_caddy_tls "$P_PROTO" || [[ "$P_NO_AUTO_TLS" == 1 ]]; then
            ui_err "$(msg err_change_unsupported web)"
            return 1
        fi
        if [[ -z "$value" ]] && is_interactive; then
            ui_prompt "$(msg enter_web)"
            read_line value
        fi
        mkdir -p "$SB233_CADDY_SITES"
        if [[ -z "$value" || "$value" == none ]]; then
            : >"$SB233_CADDY_SITES/${P_HOST}.conf.add"
        else
            local web_host="${value#https://}"
            web_host="${web_host#http://}"
            web_host="${web_host%%/*}"
            cat >"$SB233_CADDY_SITES/${P_HOST}.conf.add" <<EOF
handle {
    reverse_proxy https://$web_host {
        header_up Host $web_host
    }
}
EOF
        fi
        write_caddy_site "$P_HOST" "$P_PROTO" "$P_PORT" "$P_PATH"
        restart_services 1
        ui_ok "$(msg changed web)"
        return 0
        ;;
    method)
        if [[ "$P_PROTO" != Shadowsocks ]]; then
            ui_err "$(msg err_change_unsupported method)"
            return 1
        fi
        if [[ -z "$value" ]] && is_interactive; then
            local -a methods
            read -ra methods <<<"$(ss_methods)"
            local i choice
            for i in "${!methods[@]}"; do
                ui_menu_item $((i + 1)) "🔐" "${methods[i]}"
            done
            ui_prompt "$(msg prompt_select "1-${#methods[@]}")"
            read_line choice
            if [[ "$choice" =~ ^[0-9]+$ ]] && ((choice >= 1 && choice <= ${#methods[@]})); then
                value="${methods[choice - 1]}"
            fi
        fi
        P_METHOD="$value"
        # A key valid for one SS2022 method is invalid for another length.
        if [[ "$P_METHOD" == 2022-* ]]; then
            P_PASSWORD=""
        fi
        ;;
    key)
        if ! is_reality "$P_PROTO"; then
            ui_err "$(msg err_change_unsupported key)"
            return 1
        fi
        if auto_value "$value"; then
            gen_reality_keys || return 1
        else
            P_PRIVATE_KEY="$value"
            P_PUBLIC_KEY="${2:-}"
            if [[ -z "$P_PUBLIC_KEY" ]]; then
                ui_err "$(msg err_empty)"
                return 1
            fi
        fi
        ;;
    sni)
        if ! is_reality "$P_PROTO"; then
            ui_err "$(msg err_change_unsupported sni)"
            return 1
        fi
        prompt_if_needed
        P_SNI="$value"
        ;;
    *)
        ui_err "$(msg err_change_unsupported "$item")"
        return 1
        ;;
    esac
    prepare_node || return 1
    finalize_node "$file" || return 1
    if is_caddy_tls "$old_proto" && { [[ "$old_host" != "$P_HOST" ]] || ! is_caddy_tls "$P_PROTO"; }; then
        remove_caddy_site "$old_host"
        restart_services 1
    fi
    ui_ok "$(msg changed "$item")"
}

delete_node() {
    local name="${1:-}" confirm="${2:-}"
    local file
    file="$(resolve_config "$name")" || return 1
    parse_config "$file" || return 1
    if [[ "$confirm" == confirm ]] && is_interactive; then
        ui_prompt_warn "$(msg confirm_delete)"
        local answer
        read_line answer
        if [[ -n "$answer" ]]; then
            ui_warn "$(msg cancelled)"
            return 0
        fi
    fi
    local was_caddy=0 host="$P_HOST"
    is_caddy_tls "$P_PROTO" && was_caddy=1
    rm -f "$file"
    if [[ "$was_caddy" == 1 && "$P_NO_AUTO_TLS" != 1 ]]; then
        remove_caddy_site "$host"
    fi
    restart_services "$was_caddy"
    ui_ok "$(msg deleted "$(basename "$file")")"
    if [[ -z "$(list_configs)" ]]; then
        ui_warn "$(msg empty_conf_warn)"
    fi
}

info_node() {
    local file
    file="$(resolve_config "${1:-}")" || return 1
    parse_config "$file" || return 1
    print_info
}

url_node() {
    local file
    file="$(resolve_config "${1:-}")" || return 1
    parse_config "$file" || return 1
    share_url
}

qr_node() {
    local file url
    file="$(resolve_config "${1:-}")" || return 1
    parse_config "$file" || return 1
    url="$(share_url)" || return 1
    echo "$url"
    if command -v qrencode >/dev/null 2>&1; then
        qrencode -t ANSI "$url"
    else
        local hint="apt-get install -y qrencode"
        command -v apk >/dev/null 2>&1 && hint="apk add qrencode"
        command -v yum >/dev/null 2>&1 && hint="yum install -y qrencode"
        ui_warn "$(msg qr_missing "$hint")"
    fi
}

debug_node() {
    local file
    file="$(resolve_config "${1:-}")" || return 1
    parse_config "$file" || return 1
    ui_warn "$(msg debug_warn)"
    local v
    for v in P_PROTO P_PORT P_UUID P_PASSWORD P_HOST P_PATH P_METHOD P_SNI \
        P_PUBLIC_KEY P_USERNAME P_REMOTE_ADDR P_REMOTE_PORT P_LISTEN P_NODE_DOMAIN; do
        echo "$v=${!v}"
    done
}

# Rewriting through parse+prepare migrates old files to the current format.
fix_node() {
    local file="$1"
    parse_config "$file" || return 1
    P_OWN_PORT="$P_PORT"
    # Node-specific AnyTLS domains survive; global cert mode applies otherwise.
    if [[ -z "$P_NODE_DOMAIN" ]]; then
        :
    fi
    SB233_QUIET=1 prepare_node || return 1
    SB233_QUIET=1 finalize_node "$file"
}

fix_all() {
    local file count=0
    while IFS= read -r file; do
        fix_node "$file" && count=$((count + 1))
    done < <(list_configs)
    restart_services "$([[ -x "$SB233_LOCAL_BIN/caddy" ]] && echo 1 || echo 0)"
    ui_ok "$(msg fix_done "$count")"
}

apply_cert_to_nodes() {
    local file
    while IFS= read -r file; do
        parse_config "$file" || continue
        if is_direct_tls "$P_PROTO"; then
            P_NODE_DOMAIN=""
            P_OWN_PORT="$P_PORT"
            SB233_QUIET=1 prepare_node >/dev/null || continue
            SB233_QUIET=1 finalize_node "$file" >/dev/null
        fi
    done < <(list_configs)
    restart_services 0
}

cert_command() {
    local action="${1:-status}" domain="${2:-}"
    case "$action" in
    status)
        if [[ "$CERT_MODE" == domain ]]; then
            ui_label "$(msg cert_current): " "ACME ($CERT_DOMAIN)"
        elif [[ "$CERT_MODE" == self ]]; then
            ui_label "$(msg cert_current): " "self-signed"
        else
            ui_label "$(msg cert_current): " "-"
        fi
        ;;
    self)
        save_cert self ""
        apply_cert_to_nodes
        ui_ok "$(msg cert_switched_self)"
        ;;
    domain)
        if [[ -z "$domain" ]] && is_interactive; then
            ui_prompt "$(msg enter_domain)"
            read_line domain
        fi
        if ! valid_domain "$domain"; then
            ui_err "$(msg err_invalid_domain "$domain")"
            return 1
        fi
        P_GEN_ONLY=0 P_NO_AUTO_TLS=0
        validate_domain_dns "$domain" || return 1
        save_cert domain "$domain"
        apply_cert_to_nodes
        ui_ok "$(msg cert_domain_saved "$domain")"
        ui_ok "$(msg cert_applied)"
        ;;
    *)
        if is_interactive; then
            ui_info "$(msg cert_choose)"
            ui_menu_item 1 "🔐" "$(msg cert_self)"
            ui_menu_item 2 "🌐" "$(msg cert_domain)"
            local choice
            ui_prompt "$(msg prompt_select "1-2")"
            read_line choice
            if [[ "$choice" == 2 ]]; then
                cert_command domain
            else
                cert_command self
            fi
        else
            cert_command status
        fi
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
    read_line choice
    case "$choice" in
    1) save_lang fa ;;
    3) save_lang zh ;;
    4) save_lang ru ;;
    *) save_lang en ;;
    esac
    ui_ok "$(msg lang_saved "$SB233_LANG")"
}

lang_command() {
    local lang="${1:-}"
    case "$lang" in
    fa | en | zh | ru)
        save_lang "$lang"
        ui_ok "$(msg lang_saved "$lang")"
        ;;
    "")
        if is_interactive; then
            choose_language
        else
            echo "$SB233_LANG"
        fi
        ;;
    *)
        ui_err "$(msg err_unknown_arg "$lang")"
        return 1
        ;;
    esac
}

# First interactive run asks for the language once and stores it.
ensure_language() {
    if [[ ! -f "$SB233_LANG_FILE" ]] && is_interactive; then
        choose_language
    fi
}

dns_command() {
    local choice="${1:-}" value="${2:-}" server=""
    if [[ -z "$choice" ]]; then
        if ! is_interactive; then
            jq -c '.dns // {}' "$SB233_ETC/config.json" 2>/dev/null || echo '{}'
            return 0
        fi
        ui_info "$(msg dns_choose)"
        ui_menu_item 1 "🌐" "1.1.1.1 (cf)"
        ui_menu_item 2 "🌐" "8.8.8.8 (gg)"
        ui_menu_item 3 "🔒" "Google DoH (h3)"
        ui_menu_item 4 "🔒" "Cloudflare DoH (h3)"
        ui_menu_item 5 "🛡️" "Cloudflare Family DoH (h3)"
        ui_menu_item 6 "✏️" "custom (set)"
        ui_menu_item 7 "🗑️" "none"
        local n
        ui_prompt "$(msg prompt_select "1-7")"
        read_line n
        case "$n" in
        1) choice=11 ;; 2) choice=88 ;; 3) choice=gg ;; 4) choice=cf ;;
        5) choice=nosex ;; 6) choice="set" ;; 7) choice=none ;;
        *)
            ui_err "$(msg invalid_option "1-7")"
            return 1
            ;;
        esac
        if [[ "$choice" == set ]]; then
            ui_prompt "$(msg enter_new_value)"
            read_line value
        fi
    fi
    case "$choice" in
    11) server="1.1.1.1" ;;
    88) server="8.8.8.8" ;;
    gg) server="h3://dns.google/dns-query" ;;
    cf) server="h3://cloudflare-dns.com/dns-query" ;;
    nosex) server="h3://family.cloudflare-dns.com/dns-query" ;;
    set) server="$value" ;;
    none) server="" ;;
    *)
        ui_err "$(msg err_unknown_arg "$choice")"
        return 1
        ;;
    esac
    [[ -f "$SB233_ETC/config.json" ]] || write_main_config
    local tmp ver
    tmp="$(mktemp)"
    ver="$(core_version || echo v1.14.0)"
    if [[ -z "$server" ]]; then
        jq '.dns={} | del(.route.default_domain_resolver)' \
            "$SB233_ETC/config.json" >"$tmp"
    elif version_ge "$ver" "1.12.0"; then
        # New core format splits type and server; keep the scheme mapping explicit.
        local type="udp" host="$server"
        case "$server" in
        h3://*) type="h3" host="${server#h3://}" host="${host%%/*}" ;;
        https://*) type="https" host="${server#https://}" host="${host%%/*}" ;;
        tls://*) type="tls" host="${server#tls://}" ;;
        quic://*) type="quic" host="${server#quic://}" ;;
        tcp://*) type="tcp" host="${server#tcp://}" ;;
        udp://*) type="udp" host="${server#udp://}" ;;
        esac
        jq --arg type "$type" --arg server "$host" '
            .dns={servers:[{type:$type,tag:"dns",server:$server}],final:"dns"}
            | .route.default_domain_resolver="dns"' \
            "$SB233_ETC/config.json" >"$tmp"
    else
        jq --arg server "$server" '
            .dns={servers:[{tag:"dns",address:$server,address_resolver:"local"}],
                  final:"dns"}' "$SB233_ETC/config.json" >"$tmp"
    fi
    mv "$tmp" "$SB233_ETC/config.json"
    restart_services 0
    if [[ -z "$server" ]]; then
        ui_ok "$(msg dns_cleared)"
    else
        ui_ok "$(msg dns_set "$server")"
    fi
}

log_command() {
    local arg="${1:-}"
    case "$arg" in
    "")
        if [[ -f "$SB233_LOG_DIR/access.log" ]]; then
            tail -f "$SB233_LOG_DIR/access.log"
        else
            ui_warn "$(msg no_config)"
        fi
        ;;
    del)
        rm -f "$SB233_LOG_DIR/access.log"
        ui_ok "$(msg success)"
        ;;
    none)
        [[ -f "$SB233_ETC/config.json" ]] || write_main_config
        local tmp
        tmp="$(mktemp)"
        jq '.log.disabled=true | del(.log.output)' "$SB233_ETC/config.json" >"$tmp"
        mv "$tmp" "$SB233_ETC/config.json"
        rm -f "$SB233_LOG_DIR/access.log"
        restart_services 0
        ui_ok "$(msg log_disabled)"
        ;;
    trace | debug | info | warn | error | fatal | panic)
        [[ -f "$SB233_ETC/config.json" ]] || write_main_config
        local tmp
        tmp="$(mktemp)"
        jq --arg level "$arg" --arg out "$SB233_LOG_DIR/access.log" \
            '.log.level=$level | .log.disabled=false | .log.output=$out' \
            "$SB233_ETC/config.json" >"$tmp"
        mv "$tmp" "$SB233_ETC/config.json"
        restart_services 0
        ui_ok "$(msg log_level_set "$arg")"
        ;;
    *)
        ui_err "$(msg err_unknown_arg "$arg")"
        return 1
        ;;
    esac
}

bbr_command() {
    local kernel major minor
    kernel="$(uname -r)"
    major="${kernel%%.*}"
    minor="$(echo "$kernel" | cut -d. -f2)"
    minor="${minor%%[^0-9]*}"
    if ((major < 4)) || { ((major == 4)) && ((minor < 9)); }; then
        ui_err "$(msg bbr_kernel_old "$kernel")"
        return 1
    fi
    touch "$SB233_SYSCTL_CONF"
    local tmp
    tmp="$(mktemp)"
    grep -vE '^[[:space:]]*net\.core\.default_qdisc|^[[:space:]]*net\.ipv4\.tcp_congestion_control' \
        "$SB233_SYSCTL_CONF" >"$tmp" || true
    {
        echo "net.core.default_qdisc=fq"
        echo "net.ipv4.tcp_congestion_control=bbr"
    } >>"$tmp"
    cat "$tmp" >"$SB233_SYSCTL_CONF"
    rm -f "$tmp"
    sysctl -p "$SB233_SYSCTL_CONF" >/dev/null 2>&1 || true
    ui_ok "$(msg bbr_enabled)"
}

latest_tag() {
    local repo="$1" tag
    tag="$(fetch_stdout "$SB233_GITHUB_API/repos/${repo}/releases/latest" 2>/dev/null |
        jq -r '.tag_name // empty')"
    [[ -n "$tag" ]] || return 1
    echo "$tag"
}

# Beta channel = newest prerelease; stable = newest full release.
channel_tag() {
    local repo="$1" channel="$2"
    if [[ "$channel" == beta ]]; then
        local tag
        tag="$(fetch_stdout "$SB233_GITHUB_API/repos/${repo}/releases?per_page=30" 2>/dev/null |
            jq -r '[.[] | select(.prerelease==true)][0].tag_name // empty')"
        [[ -n "$tag" ]] || return 1
        echo "$tag"
    else
        latest_tag "$repo"
    fi
}

choose_channel() {
    ui_info "$(msg choose_channel)"
    ui_menu_item 1 "🚀" "$(msg channel_stable)"
    ui_menu_item 2 "🧪" "$(msg channel_beta)"
    local choice
    ui_prompt "$(msg prompt_select "1-2")"
    read_line choice
    if [[ "$choice" == 2 ]]; then
        save_channel beta
    else
        save_channel stable
    fi
}

download_core() {
    local version="$1" arch tmp
    arch="$(arch_name)" || {
        ui_err "$(msg err_arch "$(uname -m)")"
        return 1
    }
    tmp="$(mktemp -d)"
    local url="https://github.com/SagerNet/sing-box/releases/download/${version}/sing-box-${version#v}-linux-${arch}.tar.gz"
    if ! fetch "$url" "$tmp/core.tar.gz"; then
        ui_err "$(msg err_download "$url")"
        rm -rf "$tmp"
        return 1
    fi
    mkdir -p "$SB233_BIN_DIR_CORE"
    if ! tar -xzf "$tmp/core.tar.gz" -C "$SB233_BIN_DIR_CORE" --strip-components 1; then
        rm -rf "$tmp"
        return 1
    fi
    chmod +x "$SB233_BIN_DIR_CORE/sing-box" 2>/dev/null || true
    rm -rf "$tmp"
}

update_command() {
    local target="${1:-core}" arg="${2:-}"
    case "$target" in
    core)
        local channel="$CORE_CHANNEL" version=""
        case "$arg" in
        stable | beta)
            channel="$arg"
            save_channel "$channel"
            ;;
        "")
            if is_interactive; then
                choose_channel
                channel="$CORE_CHANNEL"
            fi
            ;;
        *) version="$arg" ;;
        esac
        if [[ -z "$version" ]]; then
            version="$(channel_tag SagerNet/sing-box "$channel")" || {
                ui_err "$(msg err_download sing-box)"
                return 1
            }
        fi
        [[ "$version" == v* ]] || version="v$version"
        local current
        current="$(core_version || echo none)"
        [[ "$current" == v* || "$current" == none ]] || current="v$current"
        if [[ "$current" == "$version" ]]; then
            ui_ok "$(msg already_latest "$version")"
            return 0
        fi
        ui_info "$(msg updating sing-box "$version")"
        download_core "$version" || return 1
        restart_services 0
        ui_ok "$(msg success)"
        ;;
    sh | script)
        local version="$arg" tmp
        if [[ -z "$version" ]]; then
            version="$(latest_tag "$SB233_REPO")" || version=""
        fi
        tmp="$(mktemp -d)"
        local ok=0
        if [[ -n "$version" ]] &&
            fetch "https://github.com/${SB233_REPO}/releases/download/${version}/code.tar.gz" "$tmp/code.tar.gz"; then
            ok=1
        elif fetch "https://github.com/${SB233_REPO}/archive/refs/heads/main.tar.gz" "$tmp/code.tar.gz"; then
            ok=1
        fi
        if [[ "$ok" != 1 ]]; then
            ui_err "$(msg err_download script)"
            rm -rf "$tmp"
            return 1
        fi
        mkdir -p "$SB233_SH_DIR"
        # Release tarballs are flat, branch archives have one top directory.
        if tar -tzf "$tmp/code.tar.gz" | grep -qE '^[^/]+/sing-box\.sh$'; then
            tar -xzf "$tmp/code.tar.gz" -C "$SB233_SH_DIR" --strip-components 1
        else
            tar -xzf "$tmp/code.tar.gz" -C "$SB233_SH_DIR"
        fi
        chmod +x "$SB233_SH_DIR/sing-box.sh" "$SB233_SH_DIR/install.sh" 2>/dev/null || true
        rm -rf "$tmp"
        ui_ok "$(msg success)"
        ;;
    caddy)
        local version="$arg" arch tmp
        if [[ -z "$version" ]]; then
            version="$(latest_tag caddyserver/caddy)" || return 1
        fi
        [[ "$version" == v* ]] || version="v$version"
        arch="$(arch_name)" || return 1
        tmp="$(mktemp -d)"
        if ! fetch "https://github.com/caddyserver/caddy/releases/download/${version}/caddy_${version#v}_linux_${arch}.tar.gz" "$tmp/caddy.tar.gz"; then
            ui_err "$(msg err_download caddy)"
            rm -rf "$tmp"
            return 1
        fi
        tar -xzf "$tmp/caddy.tar.gz" -C "$tmp" caddy
        install -m 755 "$tmp/caddy" "$SB233_LOCAL_BIN/caddy"
        rm -rf "$tmp"
        restart_services 1
        ui_ok "$(msg success)"
        ;;
    *)
        ui_err "$(msg err_unknown_arg "$target")"
        return 1
        ;;
    esac
}

uninstall_command() {
    local keep_caddy="${1:-}"
    if is_interactive; then
        ui_prompt_warn "$(msg uninstall_confirm)"
        local answer
        read_line answer
        if [[ "$answer" != y && "$answer" != Y ]]; then
            ui_warn "$(msg cancelled)"
            return 0
        fi
        if [[ -x "$SB233_LOCAL_BIN/caddy" && "$keep_caddy" != keep-caddy ]]; then
            ui_prompt_warn "$(msg uninstall_caddy_q)"
            read_line answer
            if [[ "$answer" != y && "$answer" != Y ]]; then
                keep_caddy="keep-caddy"
            fi
        fi
    fi
    service_action sing-box stop || true
    service_action sing-box disable || true
    # Guard against a mis-set SB233_ETC wiping a system directory.
    if [[ "$SB233_ETC" != "/" && "$SB233_ETC" != "/etc" && -n "$SB233_ETC" ]]; then
        rm -rf "$SB233_ETC"
    fi
    rm -rf "$SB233_LOG_DIR"
    rm -f "$SB233_LOCAL_BIN/sing-box" "$SB233_LOCAL_BIN/sb"
    rm -f "$SB233_SYSTEMD_DIR/sing-box.service" "$SB233_INITD_DIR/sing-box"
    if [[ -f "$SB233_BASHRC" ]]; then
        local tmp
        tmp="$(mktemp)"
        grep -vE 'sing-box|alias sb=' "$SB233_BASHRC" >"$tmp" || true
        cat "$tmp" >"$SB233_BASHRC"
        rm -f "$tmp"
    fi
    if [[ "$keep_caddy" != keep-caddy ]]; then
        service_action caddy stop || true
        service_action caddy disable || true
        rm -rf "$SB233_CADDY_ETC"
        rm -f "$SB233_LOCAL_BIN/caddy" "$SB233_SYSTEMD_DIR/caddy.service" \
            "$SB233_INITD_DIR/caddy"
    fi
    ui_ok "$(msg uninstalled)"
}

reinstall_command() {
    local installer="$SB233_SH_DIR/install.sh"
    if [[ ! -f "$installer" ]]; then
        installer="$_sb233_dir/install.sh"
    fi
    if [[ ! -f "$installer" ]]; then
        ui_err "$(msg err_download install.sh)"
        return 1
    fi
    local tmp
    tmp="$(mktemp)"
    cp "$installer" "$tmp"
    uninstall_command keep-caddy
    bash "$tmp"
    local rc=$?
    rm -f "$tmp"
    return $rc
}

status_command() {
    local ver
    ver="$(core_version || msg not_installed)"
    ui_label "$(msg core_version): " "$ver"
    ui_label "$(msg core_channel): " "$CORE_CHANNEL"
    if service_running; then
        ui_label "$(msg service_status): " "$(msg running)"
    else
        ui_label "$(msg service_status): " "$(msg stopped)"
    fi
    if [[ -x "$SB233_LOCAL_BIN/caddy" ]]; then
        ui_label "Caddy: " "$("$SB233_LOCAL_BIN/caddy" version 2>/dev/null | head -1)"
        if caddy_running; then
            ui_label "Caddy $(msg service_status): " "$(msg running)"
        else
            ui_label "Caddy $(msg service_status): " "$(msg stopped)"
        fi
    fi
}

manage_command() {
    local action="$1" target="${2:-sing-box}"
    service_action "$target" "$action" || true
    if [[ "$action" == start || "$action" == restart ]]; then
        sleep "${SB233_MANAGE_SLEEP:-2}"
        if [[ "$target" == sing-box ]] && ! service_running &&
            [[ "${SB233_NO_SERVICE:-0}" != 1 ]]; then
            test_command
            return $?
        fi
    fi
    ui_ok "$(msg success)"
}

test_command() {
    local bin
    bin="$(core_bin)"
    if [[ ! -x "$bin" ]]; then
        ui_err "$(msg err_core_missing)"
        return 1
    fi
    if service_running; then
        ui_ok "$(msg running)"
        return 0
    fi
    if "$bin" check -c "$SB233_ETC/config.json" -C "$SB233_CONF_DIR"; then
        ui_ok "$(msg success)"
        return 0
    fi
    # Foreground run surfaces the real startup error instead of a generic failure.
    timeout 3 "$bin" run -c "$SB233_ETC/config.json" -C "$SB233_CONF_DIR" || true
    return 1
}

# Converts xray/v2ray inbounds; unsupported transports are skipped, not guessed.
import_command() {
    local -a dirs=()
    [[ -d "${SB233_XRAY_CONF:-/etc/xray/conf}" ]] && dirs+=("${SB233_XRAY_CONF:-/etc/xray/conf}")
    [[ -d "${SB233_V2RAY_CONF:-/etc/v2ray/conf}" ]] && dirs+=("${SB233_V2RAY_CONF:-/etc/v2ray/conf}")
    local count=0 dir file
    for dir in "${dirs[@]}"; do
        for file in "$dir"/*.json; do
            [[ -f "$file" ]] || continue
            local n i
            n="$(jq '.inbounds | length' "$file" 2>/dev/null || echo 0)"
            local imported=0
            for ((i = 0; i < n; i++)); do
                local ib proto net security
                ib="$(jq -c ".inbounds[$i]" "$file")"
                proto="$(jq -r '.protocol' <<<"$ib")"
                net="$(jq -r '.streamSettings.network // "tcp"' <<<"$ib")"
                security="$(jq -r '.streamSettings.security // "none"' <<<"$ib")"
                case "$net" in kcp | grpc | dynamic | quic) continue ;; esac
                reset_node_fields
                P_NO_AUTO_TLS=0
                P_PORT="$(jq -r '.port' <<<"$ib")"
                P_UUID="$(jq -r '.settings.clients[0].id // ""' <<<"$ib")"
                P_PASSWORD="$(jq -r '.settings.clients[0].password // .settings.password // ""' <<<"$ib")"
                P_USERNAME="$(jq -r '.settings.accounts[0].user // ""' <<<"$ib")"
                [[ -z "$P_PASSWORD" ]] &&
                    P_PASSWORD="$(jq -r '.settings.accounts[0].pass // ""' <<<"$ib")"
                P_METHOD="$(jq -r '.settings.method // ""' <<<"$ib")"
                P_PATH="$(jq -r '.streamSettings.wsSettings.path // .streamSettings.httpSettings.path // ""' <<<"$ib")"
                P_HOST="$(jq -r '.streamSettings.wsSettings.headers.Host // .streamSettings.tlsSettings.serverName // ""' <<<"$ib")"
                P_REMOTE_ADDR="$(jq -r '.settings.address // ""' <<<"$ib")"
                P_REMOTE_PORT="$(jq -r '.settings.port // ""' <<<"$ib")"
                local base=""
                case "$proto" in
                vmess) base="VMess" ;;
                vless) base="VLESS" ;;
                trojan) base="Trojan" ;;
                shadowsocks) P_PROTO="Shadowsocks" ;;
                socks) P_PROTO="Socks" ;;
                dokodemo-door) P_PROTO="Direct" ;;
                *) continue ;;
                esac
                if [[ -n "$base" ]]; then
                    if [[ "$security" == reality ]]; then
                        P_PROTO="VLESS-REALITY"
                        P_SNI="$(jq -r '.streamSettings.realitySettings.serverNames[0] // ""' <<<"$ib")"
                        P_PRIVATE_KEY="$(jq -r '.streamSettings.realitySettings.privateKey // ""' <<<"$ib")"
                        P_PUBLIC_KEY="$(jq -r '.streamSettings.realitySettings.publicKey // ""' <<<"$ib")"
                    elif [[ "$security" == tls && -n "$P_HOST" ]]; then
                        case "$net" in
                        ws) P_PROTO="${base}-WS-TLS" ;;
                        h2 | http) P_PROTO="${base}-H2-TLS" ;;
                        httpupgrade) P_PROTO="${base}-HTTPUpgrade-TLS" ;;
                        *) continue ;;
                        esac
                    elif [[ "$base" == VMess ]]; then
                        case "$net" in
                        tcp) P_PROTO="VMess-TCP" ;;
                        ws) P_PROTO="VMess-WS" ;;
                        http) P_PROTO="VMess-HTTP" ;;
                        *) continue ;;
                        esac
                        P_HOST="" P_PATH=""
                    elif [[ "$base" == Trojan ]]; then
                        P_PROTO="Trojan"
                    else
                        continue
                    fi
                fi
                P_OWN_PORT=""
                if SB233_SKIP_DNS_CHECK=1 SB233_QUIET=1 prepare_node >/dev/null 2>&1 &&
                    SB233_QUIET=1 finalize_node >/dev/null 2>&1; then
                    imported=1
                    count=$((count + 1))
                fi
            done
            if [[ "$imported" == 1 ]]; then
                rm -f "$file"
            fi
        done
    done
    if [[ "$count" -eq 0 ]]; then
        ui_err "$(msg import_none)"
        return 1
    fi
    service_action xray stop || true
    service_action v2ray stop || true
    restart_services "$([[ -x "$SB233_LOCAL_BIN/caddy" ]] && echo 1 || echo 0)"
    ui_ok "$(msg import_done "$count")"
}

help_command() {
    local sub="${1:-}"
    case "$sub" in
    api | x25519 | tls | run | uuid | version)
        local bin
        bin="$(core_bin)"
        [[ -x "$bin" ]] && "$bin" help "$sub"
        return $?
        ;;
    esac
    print_separator
    ui_info "$(msg help_title)"
    echo "  $(msg help_basic)"
    echo "  $(msg help_nodes)"
    echo "  $(msg help_change)"
    echo "  $(msg help_manage)"
    echo "  $(msg help_update)"
    echo "  $(msg help_extra)"
    print_separator
}

about_command() {
    print_separator
    ui_label "SBox: " "$SB233_VERSION"
    echo "  $(msg about_ref)"
    echo "  GitHub: https://github.com/${SB233_REPO}"
    echo "  sing-box: https://sing-box.sagernet.org"
    print_separator
}

update_menu() {
    ui_menu_item 1 "🚀" "$(msg update_core)"
    ui_menu_item 2 "📜" "$(msg update_script)"
    if [[ -x "$SB233_LOCAL_BIN/caddy" ]]; then
        ui_menu_item 3 "🌐" "$(msg update_caddy)"
    fi
    local choice
    ui_prompt "$(msg prompt_select "1-3")"
    read_line choice
    case "$choice" in
    1) update_command core ;;
    2) update_command sh ;;
    3) update_command caddy ;;
    *) ui_err "$(msg invalid_option "1-3")" ;;
    esac
}

manage_menu() {
    ui_menu_item 1 "▶️" "$(msg start)"
    ui_menu_item 2 "⏹️" "$(msg stop)"
    ui_menu_item 3 "🔄" "$(msg restart)"
    local choice
    ui_prompt "$(msg prompt_select "1-3")"
    read_line choice
    case "$choice" in
    1) manage_command start ;;
    2) manage_command stop ;;
    3) manage_command restart ;;
    *) ui_err "$(msg invalid_option "1-3")" ;;
    esac
}

other_menu() {
    ui_menu_item 1 "⚡" "$(msg bbr_enable)"
    ui_menu_item 2 "📋" "$(msg view_log)"
    ui_menu_item 3 "🧪" "$(msg test_run)"
    ui_menu_item 4 "🔁" "$(msg reinstall)"
    ui_menu_item 5 "🌐" "$(msg set_dns)"
    ui_menu_item 6 "🔐" "$(msg cert_settings)"
    ui_menu_item 7 "🗣️" "$(msg switch_language)"
    local choice
    ui_prompt "$(msg prompt_select "1-7")"
    read_line choice
    case "$choice" in
    1) bbr_command ;;
    2) log_command ;;
    3) test_command ;;
    4) reinstall_command ;;
    5) dns_command ;;
    6) cert_command menu ;;
    7) choose_language ;;
    *) ui_err "$(msg invalid_option "1-7")" ;;
    esac
}

main_menu() {
    ensure_language
    if is_interactive; then
        clear
    fi
    print_separator
    echo -e "\033[1;35m(☆ω☆)✧*｡ $(msg welcome) ✧*｡(☆ω☆)\033[0m"
    print_separator
    ui_label "$(msg script_version)： " "$SB233_VERSION"
    local ver
    ver="$(core_version || msg not_installed)"
    ui_label "$(msg core_version)： " "$ver ($CORE_CHANNEL)"
    if service_running; then
        ui_label "$(msg service_status)： " "$(msg running)"
    else
        echo -e "\033[36m$(msg service_status)： \033[0m\033[41m $(msg stopped) \033[0m"
    fi
    print_separator
    echo -e "\033[1;33m$(msg author MinimaxFlora)\033[0m"
    echo -e "\033[1;33m$(msg repository "https://github.com/${SB233_REPO}")\033[0m"
    print_separator
    local -a items=(
        " 1. ➕  $(msg menu_add)"
        " 2. 🔧  $(msg menu_change)"
        " 3. 👀  $(msg menu_view)"
        " 4. 🚮  $(msg menu_delete)"
        " 5. 🎚️  $(msg menu_manage)"
        " 6. 🔄  $(msg menu_update)"
        " 7. 🧹  $(msg menu_uninstall)"
        " 8. 📚  $(msg menu_help)"
        " 9. 🧰  $(msg menu_other)"
        "10. 🚪  $(msg menu_exit)"
    )
    local choice=""
    if ensure_gum; then
        local picked gum_status=0
        # gum renders its UI on stderr; discarding it leaves a blank screen.
        picked="$(printf '%s\n' "${items[@]}" | gum choose \
            --header "╭( ･ㅂ･)و ✧ $(msg menu_title)" \
            --header.foreground 220 --cursor "❯ " --cursor.foreground 212 \
            --selected.foreground 212 --height 12)" || gum_status=$?
        choice="$(printf '%s' "$picked" | sed -n 's/^ *\([0-9]*\)\..*/\1/p')"
        # 130 is Ctrl+C; any other gum failure falls back to the text menu.
        [[ "$gum_status" == 130 ]] && return 0
    fi
    if [[ -z "$choice" ]]; then
        echo -e "\033[1;33m╭( ･ㅂ･)و ✧ $(msg menu_title)\033[0m"
        local item
        for item in "${items[@]}"; do
            echo -e "\033[33m${item}\033[0m"
        done
        print_separator
        ui_prompt "$(msg prompt_choice "1-10")"
        read_line choice
    fi
    case "$choice" in
    "") return 0 ;;
    1) add_node ;;
    2) change_node ;;
    3) info_node ;;
    4)
        local file
        file="$(resolve_config "")" || return 1
        delete_node "$file" confirm
        ;;
    5) manage_menu ;;
    6) update_menu ;;
    7) uninstall_command ;;
    8) help_command ;;
    9) other_menu ;;
    10) return 0 ;;
    *) ui_err "(￣▽￣)ゞ $(msg invalid_option "1-10")" ;;
    esac
}

main() {
    load_state
    local cmd="${1:-main}"
    case "$cmd" in
    main) main_menu ;;
    v | version)
        echo "SBox $SB233_VERSION"
        local ver
        ver="$(core_version || true)"
        [[ -n "$ver" ]] && echo "sing-box $ver ($CORE_CHANNEL)"
        ;;
    ip) get_ip ;;
    pbk)
        local bin
        bin="$(core_bin)"
        [[ -x "$bin" ]] || {
            ui_err "$(msg err_core_missing)"
            return 1
        }
        "$bin" generate reality-keypair
        ;;
    get-port) random_port ;;
    ss2022)
        local method="${2:-$(random_ss2022_method)}"
        gen_ss_password "$method"
        ;;
    a | add)
        shift
        P_GEN_ONLY=0 P_NO_AUTO_TLS=0
        add_node "$@"
        ;;
    gen)
        shift
        P_GEN_ONLY=1 P_NO_AUTO_TLS=0
        add_node "$@"
        ;;
    no-auto-tls)
        shift
        P_GEN_ONLY=0 P_NO_AUTO_TLS=1
        add_node "$@"
        ;;
    c | change)
        shift
        change_node "$@"
        ;;
    full | id | host | port | path | passwd | key | method | sni | new | web)
        local item="$cmd"
        shift
        change_node "${1:-}" "$item" "${@:2}"
        ;;
    d | del)
        shift
        delete_node "${1:-}"
        ;;
    dd | ddel)
        shift
        local name rc=0
        for name in "$@"; do
            delete_node "$name" || rc=1
        done
        return $rc
        ;;
    i | info)
        shift
        info_node "${1:-}"
        ;;
    url)
        shift
        url_node "${1:-}"
        ;;
    qr)
        shift
        qr_node "${1:-}"
        ;;
    debug)
        shift
        debug_node "${1:-}"
        ;;
    dns)
        shift
        dns_command "$@"
        ;;
    log)
        shift
        log_command "${1:-}"
        ;;
    fix)
        shift
        local file
        file="$(resolve_config "${1:-}")" || return 1
        fix_node "$file" && restart_services 0 && ui_ok "$(msg fix_done "$(basename "$file")")"
        ;;
    fix-all) fix_all ;;
    fix-caddyfile)
        write_caddyfile
        restart_services 1
        ui_ok "$(msg fix_done Caddyfile)"
        ;;
    fix-config.json)
        write_main_config
        restart_services 0
        ui_ok "$(msg fix_done config.json)"
        ;;
    in | import) import_command ;;
    un | uninstall) uninstall_command ;;
    u | update)
        shift
        update_command "$@"
        ;;
    U | update.sh) update_command sh ;;
    s | status) status_command ;;
    start | stop | restart)
        manage_command "$cmd" "${2:-sing-box}"
        ;;
    t | test) test_command ;;
    reinstall) reinstall_command ;;
    bbr) bbr_command ;;
    cert)
        shift
        cert_command "$@"
        ;;
    lang | language)
        shift
        lang_command "${1:-}"
        ;;
    about) about_command ;;
    h | help | --help | -h)
        shift
        help_command "${1:-}"
        ;;
    bin)
        shift
        local bin
        bin="$(core_bin)"
        [[ -x "$bin" ]] || {
            ui_err "$(msg err_core_missing)"
            return 1
        }
        "$bin" "$@"
        ;;
    check | completion | format | generate | geoip | geosite | merge | rule-set | run | tools)
        local bin
        bin="$(core_bin)"
        [[ -x "$bin" ]] || {
            ui_err "$(msg err_core_missing)"
            return 1
        }
        "$bin" "$@"
        ;;
    *)
        ui_err "$(msg err_unknown_arg "$cmd")"
        help_command
        return 1
        ;;
    esac
}

if [[ "${SB233_LIB_ONLY:-0}" != 1 ]]; then
    main "$@"
fi
