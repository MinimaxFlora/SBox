#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2119,SC2120
# SC2016: 单引号内为 jq 过滤器，$变量由 jq 展开；SC2119/SC2120: 本文件为
# 函数库，公开函数由主程序带参调用，文件内无参调用不代表接口无参。
#
# SBox Argo 隧道层（可 source 的函数库，不直接执行）。
#
# Cloudflare Tunnel 两种形态可同时运行、互不影响：
#   临时隧道（temp）  cloudflared quick tunnel，域名为随机
#                     *.trycloudflare.com，指向 http://localhost:<VMess端口>
#   固定隧道（fixed） Cloudflare Zero Trust 命名隧道，Token + 自有域名，
#                     Zero Trust 后台的 Public Hostname 须指向
#                     http://localhost:<VMess端口>
# 两者均为 VMess-WS 的 CDN 入口，仅当 VMess 未开启 TLS 时可用；
# VMess 切到 ACME/TLS 后 argo_sync 会自动停止两条隧道。
#
# 状态目录：${SBOX_STATE_DIR:-/etc/sbox}
#   argo.json            本层状态（启停、域名、临时隧道指向端口），权限 600
#   argo/temp.log        临时隧道日志（域名从中解析）
#   argo/fixed.log       固定隧道日志
#   argo/fixed.token     固定隧道 Token，权限 600，不进 unit 文件/进程参数
#   argo/fixed.env       TUNNEL_TOKEN 环境文件，权限 600（systemd 用）
#   bin/cloudflared      cloudflared 二进制（停止隧道不删除，避免影响另一条）
# 服务：systemd sbox-argo-temp / sbox-argo-fixed，或 OpenRC 同名服务；
# 无 init 系统时（容器）退化为 nohup + pid 文件，仍可共存与重置。
#
# 环境变量：
#   SBOX_STATE_DIR       状态目录，默认 /etc/sbox
#   SBOX_CLOUDFLARED_BIN cloudflared 路径，默认 $SBOX_STATE_DIR/bin/cloudflared
#   SBOX_ARGO_TOKEN      固定隧道 Token（argo_fixed_setup 未传参时读取）
#   SBOX_ARGO_WAIT_SECONDS 临时隧道等域名超时，默认 60
#   SBOX_INIT_SYSTEM     强制 init 类型：systemd|openrc|none（默认自动探测）
#   SBOX_ARGO_SKIP_PROBE =1 时跳过隧道域名 HTTP 探测（网络受限环境）
#
# 主要接口：
#   argo_ensure_cloudflared [--update]  下载/确保 cloudflared（按架构）
#   argo_temp_start / argo_temp_stop / argo_temp_reset
#   argo_fixed_setup <域名> [token]     设置并启动固定隧道（token 缺省读
#                                       SBOX_ARGO_TOKEN 或终端隐藏输入）
#   argo_fixed_start / argo_fixed_stop / argo_fixed_reset
#   argo_set_mode <off|temp|fixed|both> 切换启停组合（both=共存）
#   argo_sync                           与当前 VMess 端口/TLS 状态对账：
#                                       TLS 开则停隧道，端口变则重置临时隧道，
#                                       进程掉线则拉起；变更后回调
#                                       sbox_argo_changed（如主程序已定义，
#                                       供订阅/链接刷新）
#   argo_temp_domain / argo_fixed_domain
#   argo_status / argo_status_json
#
# VMess 端口/TLS 状态优先经 protocols/cert 层函数读取，未加载时
# 回退读 protocols.json / cert.json / server.json，保持本层可独立使用。

argo_state_dir() {
    printf '%s\n' "${SBOX_STATE_DIR:-/etc/sbox}"
}

argo_state_file() {
    printf '%s/argo.json\n' "$(argo_state_dir)"
}

argo_bin() {
    if [[ -n "${SBOX_CLOUDFLARED_BIN:-}" ]]; then
        printf '%s\n' "$SBOX_CLOUDFLARED_BIN"
    else
        printf '%s/bin/cloudflared\n' "$(argo_state_dir)"
    fi
}

_argo_err() {
    printf '错误：%s\n' "$*" >&2
}

_argo_require_jq() {
    command -v jq >/dev/null 2>&1 || {
        _argo_err "缺少依赖 jq"
        return 1
    }
}

_argo_ensure_dirs() {
    local dir
    dir="$(argo_state_dir)"
    mkdir -p "$dir/argo" "$dir/bin" || return 1
    chmod 700 "$dir" "$dir/argo" 2>/dev/null || true
}

argo_state_exists() {
    [[ -f "$(argo_state_file)" ]]
}

argo_init_state() {
    _argo_require_jq || return 1
    _argo_ensure_dirs || return 1
    argo_state_exists && return 0
    local tmp
    tmp="$(mktemp "$(argo_state_dir)/.tmp.XXXXXX")" || return 1
    jq -n '{
        version: 1,
        temp: {enabled: false, domain: "", vmess_port: null},
        fixed: {enabled: false, domain: ""}
    }' >"$tmp" || {
        rm -f "$tmp"
        return 1
    }
    chmod 600 "$tmp"
    mv -f "$tmp" "$(argo_state_file)"
}

_argo_state_update() {
    local filter="$1"
    shift
    local tmp
    argo_init_state || return 1
    tmp="$(mktemp "$(argo_state_dir)/.tmp.XXXXXX")" || return 1
    if ! jq "$@" "$filter" "$(argo_state_file)" >"$tmp" 2>/dev/null; then
        rm -f "$tmp"
        _argo_err "更新 Argo 状态失败"
        return 1
    fi
    chmod 600 "$tmp"
    mv -f "$tmp" "$(argo_state_file)"
}

_argo_state_get() {
    argo_init_state || return 1
    jq -r "$1 // empty" "$(argo_state_file)"
}

argo_temp_domain() { _argo_state_get '.temp.domain'; }
argo_fixed_domain() { _argo_state_get '.fixed.domain'; }

# 当前 VMess 端口：protocols 层函数 > protocols.json > server.json 入站。
argo_vmess_port() {
    local dir port
    dir="$(argo_state_dir)"
    if declare -F proto_port >/dev/null 2>&1; then
        port="$(proto_port vmess 2>/dev/null)" && [[ -n "$port" ]] && {
            printf '%s\n' "$port"
            return 0
        }
    fi
    if [[ -f "$dir/protocols.json" ]]; then
        port="$(jq -r '.ports.vmess // empty' "$dir/protocols.json" 2>/dev/null)"
        [[ -n "$port" ]] && {
            printf '%s\n' "$port"
            return 0
        }
    fi
    if [[ -f "$dir/server.json" ]]; then
        port="$(jq -r '.inbounds[] | select(.tag == "vmess-sb") | .listen_port // empty' \
            "$dir/server.json" 2>/dev/null | head -n 1)"
        [[ -n "$port" ]] && {
            printf '%s\n' "$port"
            return 0
        }
    fi
    _argo_err "无法确定 VMess 端口（protocols 状态不存在）"
    return 1
}

argo_vmess_tls_enabled() {
    local dir tls
    dir="$(argo_state_dir)"
    if declare -F cert_vmess_tls_enabled >/dev/null 2>&1; then
        cert_vmess_tls_enabled
        return 0
    fi
    if [[ -f "$dir/cert.json" ]]; then
        tls="$(jq -r 'if .modes.vmess == "acme" then "true" else "false" end' \
            "$dir/cert.json" 2>/dev/null)"
        [[ -n "$tls" ]] && {
            printf '%s\n' "$tls"
            return 0
        }
    fi
    if [[ -f "$dir/server.json" ]]; then
        tls="$(jq -r '.inbounds[] | select(.tag == "vmess-sb") | .tls.enabled // false' \
            "$dir/server.json" 2>/dev/null | head -n 1)"
        [[ -n "$tls" ]] && {
            printf '%s\n' "$tls"
            return 0
        }
    fi
    printf 'false\n'
}

_argo_check_vmess_plain() {
    if [[ "$(argo_vmess_tls_enabled)" == "true" ]]; then
        _argo_err "VMess 已开启 TLS，Argo 隧道不可用（请先把 VMess 切回自签/明文模式）"
        return 1
    fi
}

argo_ensure_cloudflared() {
    _argo_ensure_dirs || return 1
    local bin arch url tmp
    bin="$(argo_bin)"
    if [[ -x "$bin" && "${1:-}" != "--update" ]]; then
        return 0
    fi
    case "$(uname -m)" in
    x86_64 | amd64) arch="amd64" ;;
    aarch64 | arm64) arch="arm64" ;;
    armv7l | armv6l) arch="arm" ;;
    *)
        _argo_err "不支持的架构：$(uname -m)"
        return 1
        ;;
    esac
    url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-${arch}"
    tmp="$(mktemp "$(dirname "$bin")/.cloudflared.XXXXXX")" || return 1
    if ! curl -fsSL --retry 2 -o "$tmp" "$url"; then
        rm -f "$tmp"
        _argo_err "cloudflared 下载失败"
        return 1
    fi
    chmod +x "$tmp"
    if ! "$tmp" --version >/dev/null 2>&1; then
        rm -f "$tmp"
        _argo_err "cloudflared 下载文件校验失败（无法执行）"
        return 1
    fi
    mv -f "$tmp" "$bin"
}

argo_cloudflared_version() {
    local bin
    bin="$(argo_bin)"
    [[ -x "$bin" ]] || return 1
    "$bin" --version 2>/dev/null | awk '{print $3}'
}

_argo_init_system() {
    if [[ -n "${SBOX_INIT_SYSTEM:-}" ]]; then
        printf '%s\n' "$SBOX_INIT_SYSTEM"
    elif [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null 2>&1; then
        printf 'systemd\n'
    elif command -v rc-service >/dev/null 2>&1; then
        printf 'openrc\n'
    else
        printf 'none\n'
    fi
}

# cloudflared 参数（不含二进制名）。$1=temp|fixed $2=VMess 端口（temp 用）。
# 固定隧道 Token 经 TUNNEL_TOKEN 环境变量传入，不出现在进程参数中。
_argo_args() {
    if [[ "$1" == "temp" ]]; then
        printf '%s\n' "tunnel" "--no-autoupdate" "--edge-ip-version" "auto" \
            "--protocol" "http2" "--url" "http://localhost:$2"
    else
        printf '%s\n' "tunnel" "--no-autoupdate" "--edge-ip-version" "auto" \
            "--protocol" "http2" "run"
    fi
}

_argo_service_name() {
    printf 'sbox-argo-%s\n' "$1"
}

_argo_log_file() {
    printf '%s/argo/%s.log\n' "$(argo_state_dir)" "$1"
}

_argo_pid_file() {
    printf '%s/argo/%s.pid\n' "$(argo_state_dir)" "$1"
}

# 安装/刷新服务定义。$1=temp|fixed $2=VMess 端口。
_argo_service_install() {
    local kind="$1" port="${2:-}" dir bin name init
    dir="$(argo_state_dir)"
    bin="$(argo_bin)"
    name="$(_argo_service_name "$kind")"
    init="$(_argo_init_system)"
    local -a args=()
    local line
    while IFS= read -r line; do
        args+=("$line")
    done < <(_argo_args "$kind" "$port")
    case "$init" in
    systemd)
        local unit="/etc/systemd/system/${name}.service"
        {
            printf '[Unit]\n'
            printf 'Description=SBox Argo %s tunnel\n' "$kind"
            printf 'After=network-online.target\n'
            printf 'Wants=network-online.target\n\n'
            printf '[Service]\n'
            printf 'Type=simple\n'
            if [[ "$kind" == "fixed" ]]; then
                printf 'EnvironmentFile=%s/argo/fixed.env\n' "$dir"
            fi
            printf 'ExecStart=%s %s\n' "$bin" "${args[*]}"
            printf 'Restart=on-failure\n'
            printf 'RestartSec=5s\n'
            printf 'NoNewPrivileges=true\n'
            printf 'StandardOutput=append:%s\n' "$(_argo_log_file "$kind")"
            printf 'StandardError=append:%s\n\n' "$(_argo_log_file "$kind")"
            printf '[Install]\n'
            printf 'WantedBy=multi-user.target\n'
        } >"$unit" || return 1
        chmod 644 "$unit"
        systemctl daemon-reload
        systemctl enable "$name" >/dev/null 2>&1 || true
        ;;
    openrc)
        local script="/etc/init.d/${name}"
        {
            printf '#!/sbin/openrc-run\n'
            printf 'description="SBox Argo %s tunnel"\n' "$kind"
            printf 'command="%s"\n' "$bin"
            printf 'command_args="%s"\n' "${args[*]}"
            printf 'command_background="yes"\n'
            printf 'pidfile="/run/%s.pid"\n' "$name"
            printf 'output_log="%s"\n' "$(_argo_log_file "$kind")"
            printf 'error_log="%s"\n' "$(_argo_log_file "$kind")"
            printf 'depend() { need net; }\n'
            if [[ "$kind" == "fixed" ]]; then
                # Token 只在启动时从 600 权限文件读入环境，不写进脚本。
                printf 'start_pre() { export TUNNEL_TOKEN="$(cat %s/argo/fixed.token)"; }\n' "$dir"
            fi
        } >"$script" || return 1
        chmod 755 "$script"
        rc-update add "$name" default >/dev/null 2>&1 || true
        ;;
    none)
        # 无 init 时服务定义即状态文件中的端口记录，启动时直接拼参数。
        return 0
        ;;
    *)
        _argo_err "未知 init 系统：$init"
        return 1
        ;;
    esac
}

_argo_service_start() {
    local kind="$1" port="${2:-}" name init
    name="$(_argo_service_name "$kind")"
    init="$(_argo_init_system)"
    case "$init" in
    systemd) systemctl restart "$name" ;;
    openrc) rc-service "$name" restart >/dev/null 2>&1 || rc-service "$name" start ;;
    none)
        _argo_service_stop "$kind" >/dev/null 2>&1 || true
        local bin dir
        bin="$(argo_bin)"
        dir="$(argo_state_dir)"
        local -a args=()
        local line
        while IFS= read -r line; do
            args+=("$line")
        done < <(_argo_args "$kind" "$port")
        if [[ "$kind" == "fixed" ]]; then
            TUNNEL_TOKEN="$(cat "$dir/argo/fixed.token")" \
                nohup "$bin" "${args[@]}" >>"$(_argo_log_file "$kind")" 2>&1 &
        else
            nohup "$bin" "${args[@]}" >>"$(_argo_log_file "$kind")" 2>&1 &
        fi
        printf '%s\n' "$!" >"$(_argo_pid_file "$kind")"
        ;;
    esac
}

_argo_service_stop() {
    local kind="$1" name init
    name="$(_argo_service_name "$kind")"
    init="$(_argo_init_system)"
    case "$init" in
    systemd)
        systemctl stop "$name" >/dev/null 2>&1 || true
        systemctl disable "$name" >/dev/null 2>&1 || true
        ;;
    openrc)
        rc-service "$name" stop >/dev/null 2>&1 || true
        rc-update del "$name" default >/dev/null 2>&1 || true
        ;;
    none)
        local pid_file pid
        pid_file="$(_argo_pid_file "$kind")"
        if [[ -f "$pid_file" ]]; then
            pid="$(cat "$pid_file")"
            if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
                kill "$pid" 2>/dev/null || true
                local i
                for ((i = 0; i < 10; i++)); do
                    kill -0 "$pid" 2>/dev/null || break
                    sleep 0.5
                done
                kill -9 "$pid" 2>/dev/null || true
            fi
            rm -f "$pid_file"
        fi
        ;;
    esac
}

_argo_service_running() {
    local kind="$1" name init
    name="$(_argo_service_name "$kind")"
    init="$(_argo_init_system)"
    case "$init" in
    systemd) systemctl is-active --quiet "$name" ;;
    openrc) rc-service "$name" status >/dev/null 2>&1 ;;
    none)
        local pid_file pid
        pid_file="$(_argo_pid_file "$kind")"
        [[ -f "$pid_file" ]] || return 1
        pid="$(cat "$pid_file")"
        [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null
        ;;
    esac
}

_argo_notify_changed() {
    if declare -F sbox_argo_changed >/dev/null 2>&1; then
        sbox_argo_changed || _argo_err "Argo 变更回调（sbox_argo_changed）执行失败"
    fi
}

# 从临时隧道日志解析最新 trycloudflare 域名。
_argo_parse_temp_domain() {
    local log_file
    log_file="$(_argo_log_file temp)"
    [[ -f "$log_file" ]] || return 1
    grep -oE '[A-Za-z0-9-]+\.trycloudflare\.com' "$log_file" | tail -n 1
}

# 探测隧道域名是否已可达（任意 HTTP 状态码都算通，VMess WS 根路径
# 通常返回 400/404；000 表示 DNS/连接尚未就绪）。
_argo_probe_domain() {
    [[ "${SBOX_ARGO_SKIP_PROBE:-}" == "1" ]] && return 0
    local domain="$1" code
    command -v curl >/dev/null 2>&1 || return 0
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "https://${domain}/" 2>/dev/null)"
    [[ -n "$code" && "$code" != "000" ]]
}

argo_temp_start() {
    _argo_require_jq || return 1
    _argo_check_vmess_plain || return 1
    argo_ensure_cloudflared || return 1
    local port domain wait_seconds waited
    port="$(argo_vmess_port)" || return 1
    # 清空旧日志，保证解析到的域名属于本次启动。
    : >"$(_argo_log_file temp)"
    chmod 600 "$(_argo_log_file temp)"
    _argo_service_install temp "$port" || return 1
    _argo_service_start temp "$port" || {
        _argo_err "临时隧道启动失败"
        return 1
    }
    wait_seconds="${SBOX_ARGO_WAIT_SECONDS:-60}"
    waited=0
    domain=""
    while ((waited < wait_seconds)); do
        domain="$(_argo_parse_temp_domain || true)"
        if [[ -n "$domain" ]] && _argo_probe_domain "$domain"; then
            break
        fi
        if ! _argo_service_running temp; then
            _argo_err "临时隧道进程已退出，请查看日志：$(_argo_log_file temp)"
            return 1
        fi
        sleep 2
        waited=$((waited + 2))
    done
    if [[ -z "$domain" ]]; then
        _argo_err "临时隧道域名获取超时，请查看日志：$(_argo_log_file temp)"
        return 1
    fi
    _argo_state_update \
        '.temp.enabled = true | .temp.domain = $domain | .temp.vmess_port = $port' \
        --arg domain "$domain" --argjson port "$port" || return 1
    printf 'Argo 临时隧道已开启：%s（指向 localhost:%s）\n' "$domain" "$port"
    _argo_notify_changed
}

argo_temp_reset() {
    # 重置即以当前 VMess 端口重新拉起，域名随之刷新。
    argo_temp_start
}

argo_temp_stop() {
    _argo_require_jq || return 1
    _argo_service_stop temp
    _argo_state_update '.temp.enabled = false | .temp.domain = "" | .temp.vmess_port = null' || return 1
    printf 'Argo 临时隧道已停止\n'
    _argo_notify_changed
}

_argo_validate_domain() {
    [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]]
}

argo_fixed_setup() {
    _argo_require_jq || return 1
    _argo_check_vmess_plain || return 1
    local domain="${1:-}" token="${2:-${SBOX_ARGO_TOKEN:-}}" dir port
    _argo_validate_domain "$domain" || {
        _argo_err "固定隧道域名无效：$domain"
        return 1
    }
    if [[ -z "$token" ]]; then
        if [[ -t 0 ]]; then
            printf '请输入 Cloudflare Tunnel Token（输入不回显）：' >&2
            read -r -s token
            printf '\n' >&2
        fi
    fi
    if [[ -z "$token" || "$token" =~ [[:space:]] ]]; then
        _argo_err "Token 为空或含空白"
        return 1
    fi
    argo_ensure_cloudflared || return 1
    dir="$(argo_state_dir)"
    port="$(argo_vmess_port)" || return 1
    # 先以 600 权限建空文件再写入，避免 Token 短暂出现在宽权限文件中，
    # 也不改动调用方（source 本库的主程序）的 umask。
    install -m 600 /dev/null "$dir/argo/fixed.token"
    install -m 600 /dev/null "$dir/argo/fixed.env"
    printf '%s' "$token" >"$dir/argo/fixed.token"
    printf 'TUNNEL_TOKEN=%s\n' "$token" >"$dir/argo/fixed.env"
    : >"$(_argo_log_file fixed)"
    chmod 600 "$(_argo_log_file fixed)"
    _argo_service_install fixed || return 1
    _argo_service_start fixed || {
        _argo_err "固定隧道启动失败"
        return 1
    }
    sleep 2
    if ! _argo_service_running fixed; then
        _argo_err "固定隧道进程未运行，请检查 Token 与日志：$(_argo_log_file fixed)"
        return 1
    fi
    _argo_state_update '.fixed.enabled = true | .fixed.domain = $domain' \
        --arg domain "$domain" || return 1
    printf 'Argo 固定隧道已开启：%s\n' "$domain"
    printf '请确认 Zero Trust 后台该域名的 URL 指向 http://localhost:%s\n' "$port"
    if ! _argo_probe_domain "$domain"; then
        printf '警告：%s 暂未探测到 HTTP 响应，请检查 Zero Trust 配置与 DNS\n' "$domain" >&2
    fi
    _argo_notify_changed
}

argo_fixed_start() {
    _argo_require_jq || return 1
    _argo_check_vmess_plain || return 1
    local dir domain
    dir="$(argo_state_dir)"
    domain="$(argo_fixed_domain)"
    if [[ -z "$domain" || ! -s "$dir/argo/fixed.token" ]]; then
        _argo_err "固定隧道尚未设置，请先执行 argo_fixed_setup <域名>"
        return 1
    fi
    argo_ensure_cloudflared || return 1
    _argo_service_install fixed || return 1
    _argo_service_start fixed || return 1
    sleep 2
    _argo_service_running fixed || {
        _argo_err "固定隧道进程未运行，请查看日志：$(_argo_log_file fixed)"
        return 1
    }
    _argo_state_update '.fixed.enabled = true' || return 1
    printf 'Argo 固定隧道已开启：%s\n' "$domain"
    _argo_notify_changed
}

argo_fixed_reset() {
    # 以已保存的域名/Token 重新安装服务定义并重启。
    argo_fixed_start
}

argo_fixed_stop() {
    _argo_require_jq || return 1
    _argo_service_stop fixed
    # 保留域名与 Token，便于再次开启；enabled 标记实际启停状态。
    _argo_state_update '.fixed.enabled = false' || return 1
    printf 'Argo 固定隧道已停止（域名/Token 已保留）\n'
    _argo_notify_changed
}

argo_set_mode() {
    case "$1" in
    off)
        argo_temp_stop || return 1
        argo_fixed_stop
        ;;
    temp)
        argo_fixed_stop >/dev/null || return 1
        argo_temp_start
        ;;
    fixed)
        argo_temp_stop >/dev/null || return 1
        argo_fixed_start
        ;;
    both)
        argo_temp_start || return 1
        argo_fixed_start
        ;;
    *)
        _argo_err "未知模式：$1（off|temp|fixed|both）"
        return 1
        ;;
    esac
}

# 与当前 VMess 状态对账。供端口/证书变更后调用，也可由主程序定时调用。
argo_sync() {
    _argo_require_jq || return 1
    argo_init_state || return 1
    local temp_enabled fixed_enabled recorded_port current_port domain
    temp_enabled="$(_argo_state_get '.temp.enabled')"
    fixed_enabled="$(_argo_state_get '.fixed.enabled')"
    if [[ "$(argo_vmess_tls_enabled)" == "true" ]]; then
        if [[ "$temp_enabled" == "true" || "$fixed_enabled" == "true" ]]; then
            printf 'VMess 已开启 TLS，停止 Argo 隧道\n' >&2
            _argo_service_stop temp
            _argo_service_stop fixed
            _argo_state_update \
                '.temp.enabled = false | .temp.domain = "" | .temp.vmess_port = null
                 | .fixed.enabled = false' || return 1
            _argo_notify_changed
        fi
        return 0
    fi
    if [[ "$temp_enabled" == "true" ]]; then
        current_port="$(argo_vmess_port)" || return 1
        recorded_port="$(_argo_state_get '.temp.vmess_port')"
        if [[ "$recorded_port" != "$current_port" ]] || ! _argo_service_running temp; then
            # 端口已变或进程掉线：重置临时隧道（域名会刷新）。
            argo_temp_start || return 1
        else
            domain="$(_argo_parse_temp_domain || true)"
            if [[ -n "$domain" && "$domain" != "$(argo_temp_domain)" ]]; then
                _argo_state_update '.temp.domain = $domain' --arg domain "$domain" || return 1
                _argo_notify_changed
            fi
        fi
    fi
    if [[ "$fixed_enabled" == "true" ]] && ! _argo_service_running fixed; then
        argo_fixed_start || return 1
    fi
    return 0
}

argo_status_json() {
    _argo_require_jq || return 1
    argo_init_state || return 1
    local temp_running=false fixed_running=false vmess_port vmess_tls version
    _argo_service_running temp && temp_running=true
    _argo_service_running fixed && fixed_running=true
    vmess_port="$(argo_vmess_port 2>/dev/null || true)"
    vmess_tls="$(argo_vmess_tls_enabled)"
    version="$(argo_cloudflared_version || true)"
    jq --argjson temp_running "$temp_running" \
        --argjson fixed_running "$fixed_running" \
        --arg vmess_port "$vmess_port" \
        --argjson vmess_tls "$vmess_tls" \
        --arg version "$version" '{
            temp: (.temp + {running: $temp_running}),
            fixed: (.fixed + {running: $fixed_running}),
            vmess_port: (if $vmess_port == "" then null else ($vmess_port | tonumber) end),
            vmess_tls: $vmess_tls,
            cloudflared_version: (if $version == "" then null else $version end)
        }' "$(argo_state_file)"
}

argo_status() {
    _argo_require_jq || return 1
    argo_status_json | jq -r '
        "VMess 端口: \(.vmess_port // "-")，TLS: \(.vmess_tls)",
        "cloudflared: \(.cloudflared_version // "未安装")",
        (if .temp.enabled then
            "临时隧道: 已开启 \(.temp.domain)（运行中: \(.temp.running)，指向 localhost:\(.temp.vmess_port)）"
         else "临时隧道: 未开启" end),
        (if .fixed.enabled then
            "固定隧道: 已开启 \(.fixed.domain)（运行中: \(.fixed.running)）"
         elif .fixed.domain != "" then
            "固定隧道: 已停止（已设置 \(.fixed.domain)）"
         else "固定隧道: 未设置" end)
    '
}
