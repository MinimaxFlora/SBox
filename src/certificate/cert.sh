#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2119,SC2120
# SC2016: 单引号内为 jq 过滤器，$变量由 jq 展开；SC2119/SC2120: 本文件为
# 函数库，公开函数由主程序带参调用，文件内无参调用不代表接口无参。
#
# SBox 证书层（可 source 的函数库，不直接执行）。
#
# 两种证书模式，四协议（VMess/Hysteria2/TUIC/AnyTLS）可独立切换：
#   self-signed  EC prime256v1 自签，CN/SAN=www.bing.com，有效期 36500 天；
#                VMess 此模式下关闭 TLS（供 CDN/Argo 明文转发），
#                Hy2/TUIC/AnyTLS 客户端需 insecure 或 pinSHA256。
#   acme         acme.sh 申请的公开 CA 证书（域名或 IP），
#                VMess 此模式下开启 TLS，SNI/Host 为证书域名或 IP。
# VLESS-Reality 不使用证书（伪装域名由 protocols 层管理），不可切换。
#
# 状态目录：${SBOX_STATE_DIR:-/etc/sbox}
#   cert.json                    本层状态（各协议模式、ACME 身份），权限 600
#   cert/self-signed/cert.pem    自签证书（644）/ private.key（600）
#   cert/acme/cert.pem           ACME 证书（644）/ private.key（600）
#   acme-src/ acme-home/         本层安装的 acme.sh 及其数据（如需安装）
#
# 环境变量：
#   SBOX_STATE_DIR     状态目录，默认 /etc/sbox
#   SBOX_ACME_SH       acme.sh 路径，默认依次探测 $SBOX_STATE_DIR/acme-src/acme.sh、
#                      ~/.acme.sh/acme.sh、PATH；都没有时 cert_acme_install 安装
#   SBOX_ACME_EMAIL    ACME 账户邮箱（注册账户时使用）
#   SBOX_ACME_HTTP_PORT standalone 验证端口，默认 80（须公网可达）
#   SBOX_ACME_FORCE    =1 时申请/续期加 --force（慎用，CA 有速率限制）
#   SBOX_RELOAD_CMD    证书续期后执行的重载命令；默认尝试重启 sing-box 服务
#   SBOX_RESTART_CMD   模式切换后执行的服务重启命令（同 protocols 层约定）
#
# 主要接口：
#   cert_ensure_self_signed [--force]     生成/确保自签 EC 证书
#   cert_acme_install [email]             安装 acme.sh（已有则跳过）
#   cert_acme_issue_domain <域名> [方式]  申请域名证书，方式 standalone（默认）
#                                         或 acme.sh DNS 插件名如 dns_cf
#                                         （API 凭据经环境变量传入，如 CF_Token）
#   cert_acme_issue_ip <IP> [IP...]       申请 IP 证书（Let's Encrypt shortlived
#                                         profile，约 6 天有效，自动续期）
#   cert_switch <协议|all> <self-signed|acme>
#                                         切换某协议（或全部）证书模式，
#                                         重新生成服务端配置并重启，失败回滚
#   cert_use_acme [协议|all]              切到 ACME（默认 all，含 AnyTLS）
#   cert_use_self_signed [协议|all]       切回自签（默认 all）
#   cert_renew [--force]                  续期 ACME 证书（未到期自动跳过）
#   cert_install_renew_cron               安装每日两次续期 cron（IP 短效证书需要）
#   cert_remove_renew_cron                移除续期 cron
#   cert_mode <协议> / cert_server_name <协议> / cert_vmess_tls_enabled
#   cert_anytls_mode / cert_anytls_status AnyTLS 证书模式与状态
#   cert_fingerprint_sha256 [模式]        证书 SHA256 指纹（Hy2 pinSHA256 用）
#   cert_status / cert_status_json        状态摘要
#
# 协议名：vmess hysteria2 tuic anytls（别名 vm、hy2、tuic5、an）。
# 申请只落盘证书不自动切换模式；切换由 cert_switch 显式完成，
# 避免申请成功但配置未同步时节点链接与服务端不一致。

cert_state_dir() {
    printf '%s\n' "${SBOX_STATE_DIR:-/etc/sbox}"
}

cert_state_file() {
    printf '%s/cert.json\n' "$(cert_state_dir)"
}

# 输出 "<cert路径> <key路径>"，$1=self-signed|acme。
cert_paths() {
    local dir
    dir="$(cert_state_dir)"
    case "$1" in
    self-signed) printf '%s/cert/self-signed/cert.pem %s/cert/self-signed/private.key\n' "$dir" "$dir" ;;
    acme) printf '%s/cert/acme/cert.pem %s/cert/acme/private.key\n' "$dir" "$dir" ;;
    *) return 1 ;;
    esac
}

_cert_err() {
    printf '错误：%s\n' "$*" >&2
}

_cert_require() {
    local cmd
    for cmd in jq openssl; do
        command -v "$cmd" >/dev/null 2>&1 || {
            _cert_err "缺少依赖 $cmd"
            return 1
        }
    done
}

cert_normalize_name() {
    case "$1" in
    vmess | vm) printf 'vmess\n' ;;
    hysteria2 | hy2) printf 'hysteria2\n' ;;
    tuic | tuic5 | tu) printf 'tuic\n' ;;
    anytls | an) printf 'anytls\n' ;;
    vless | vl)
        _cert_err "VLESS-Reality 不使用证书，无需切换（伪装域名用 proto_set_reality_sni）"
        return 1
        ;;
    *)
        _cert_err "未知协议：$1（可选 vmess/hysteria2/tuic/anytls/all）"
        return 1
        ;;
    esac
}

_cert_ensure_dirs() {
    local dir
    dir="$(cert_state_dir)"
    mkdir -p "$dir/cert/self-signed" "$dir/cert/acme" || return 1
    chmod 700 "$dir" "$dir/cert" 2>/dev/null || true
}

cert_state_exists() {
    [[ -f "$(cert_state_file)" ]]
}

# 初始化状态文件（已存在不覆盖）。
cert_init_state() {
    _cert_require || return 1
    _cert_ensure_dirs || return 1
    cert_state_exists && return 0
    local tmp
    tmp="$(mktemp "$(cert_state_dir)/.tmp.XXXXXX")" || return 1
    jq -n '{
        version: 1,
        modes: {
            vmess: "self-signed",
            hysteria2: "self-signed",
            tuic: "self-signed",
            anytls: "self-signed"
        },
        acme: {identity: "", type: "", email: "", issued_at: ""}
    }' >"$tmp" || {
        rm -f "$tmp"
        return 1
    }
    chmod 600 "$tmp"
    mv -f "$tmp" "$(cert_state_file)"
}

_cert_state_update() {
    local filter="$1"
    shift
    local tmp
    cert_init_state || return 1
    tmp="$(mktemp "$(cert_state_dir)/.tmp.XXXXXX")" || return 1
    if ! jq "$@" "$filter" "$(cert_state_file)" >"$tmp" 2>/dev/null; then
        rm -f "$tmp"
        _cert_err "更新证书状态失败"
        return 1
    fi
    chmod 600 "$tmp"
    mv -f "$tmp" "$(cert_state_file)"
}

cert_mode() {
    local name
    name="$(cert_normalize_name "$1")" || return 1
    if cert_state_exists; then
        jq -r --arg name "$name" '.modes[$name] // "self-signed"' "$(cert_state_file)"
    else
        printf 'self-signed\n'
    fi
}

cert_acme_identity() {
    if cert_state_exists; then
        jq -r '.acme.identity // ""' "$(cert_state_file)"
    fi
}

# 某协议客户端应使用的 SNI：acme 模式为证书域名/IP，自签为 www.bing.com。
cert_server_name() {
    local name mode identity
    name="$(cert_normalize_name "$1")" || return 1
    mode="$(cert_mode "$name")"
    if [[ "$mode" == "acme" ]]; then
        identity="$(cert_acme_identity)"
        if [[ -n "$identity" ]]; then
            printf '%s\n' "$identity"
            return 0
        fi
    fi
    printf 'www.bing.com\n'
}

cert_vmess_tls_enabled() {
    if [[ "$(cert_mode vmess)" == "acme" ]]; then
        printf 'true\n'
    else
        printf 'false\n'
    fi
}

cert_anytls_mode() {
    cert_mode anytls
}

# 校验一对证书/私钥存在、可解析且公钥匹配。
_cert_verify_pair() {
    local cert_file="$1" key_file="$2" cert_pub key_pub
    [[ -s "$cert_file" && -s "$key_file" ]] || return 1
    openssl x509 -in "$cert_file" -noout >/dev/null 2>&1 || return 1
    openssl pkey -in "$key_file" -noout >/dev/null 2>&1 || return 1
    cert_pub="$(openssl x509 -in "$cert_file" -pubkey -noout 2>/dev/null)"
    key_pub="$(openssl pkey -in "$key_file" -pubout 2>/dev/null)"
    [[ -n "$cert_pub" && "$cert_pub" == "$key_pub" ]]
}

cert_self_signed_exists() {
    local paths cert_file key_file
    paths="$(cert_paths self-signed)"
    cert_file="${paths%% *}"
    key_file="${paths##* }"
    _cert_verify_pair "$cert_file" "$key_file"
}

cert_acme_exists() {
    local paths cert_file key_file
    paths="$(cert_paths acme)"
    cert_file="${paths%% *}"
    key_file="${paths##* }"
    _cert_verify_pair "$cert_file" "$key_file" && [[ -n "$(cert_acme_identity)" ]]
}

cert_ensure_self_signed() {
    _cert_require || return 1
    _cert_ensure_dirs || return 1
    cert_init_state || return 1
    if [[ "${1:-}" != "--force" ]] && cert_self_signed_exists; then
        return 0
    fi
    local paths cert_file key_file tmp_dir
    paths="$(cert_paths self-signed)"
    cert_file="${paths%% *}"
    key_file="${paths##* }"
    tmp_dir="$(mktemp -d "$(cert_state_dir)/cert/.tmp.XXXXXX")" || return 1
    # SAN 与 CN 同为 www.bing.com：现代客户端只认 SAN，缺失会直接拒绝。
    if ! openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -keyout "$tmp_dir/private.key" -out "$tmp_dir/cert.pem" \
        -days 36500 -nodes -subj "/CN=www.bing.com" \
        -addext "subjectAltName=DNS:www.bing.com" >/dev/null 2>&1; then
        rm -rf "$tmp_dir"
        _cert_err "自签证书生成失败"
        return 1
    fi
    if ! _cert_verify_pair "$tmp_dir/cert.pem" "$tmp_dir/private.key"; then
        rm -rf "$tmp_dir"
        _cert_err "自签证书校验失败"
        return 1
    fi
    chmod 644 "$tmp_dir/cert.pem"
    chmod 600 "$tmp_dir/private.key"
    mv -f "$tmp_dir/private.key" "$key_file"
    mv -f "$tmp_dir/cert.pem" "$cert_file"
    rmdir "$tmp_dir"
}

cert_fingerprint_sha256() {
    local mode="${1:-self-signed}" paths cert_file
    paths="$(cert_paths "$mode")" || {
        _cert_err "未知证书模式：$mode"
        return 1
    }
    cert_file="${paths%% *}"
    [[ -s "$cert_file" ]] || {
        _cert_err "证书不存在：$cert_file"
        return 1
    }
    openssl x509 -in "$cert_file" -outform DER 2>/dev/null |
        openssl dgst -sha256 -r 2>/dev/null | awk '{print $1}'
}

cert_acme_bin() {
    local dir
    dir="$(cert_state_dir)"
    if [[ -n "${SBOX_ACME_SH:-}" ]]; then
        printf '%s\n' "$SBOX_ACME_SH"
    elif [[ -x "$dir/acme-src/acme.sh" ]]; then
        printf '%s\n' "$dir/acme-src/acme.sh"
    elif [[ -x "$HOME/.acme.sh/acme.sh" ]]; then
        printf '%s\n' "$HOME/.acme.sh/acme.sh"
    elif command -v acme.sh >/dev/null 2>&1; then
        command -v acme.sh
    else
        return 1
    fi
}

# acme.sh 统一入口：本层安装的实例使用独立 home，避免污染 ~/.acme.sh；
# 用户已有的 acme.sh 则沿用其默认 home。
_cert_acme() {
    local bin dir
    bin="$(cert_acme_bin)" || return 1
    dir="$(cert_state_dir)"
    if [[ "$bin" == "$dir/acme-src/acme.sh" ]]; then
        "$bin" --home "$dir/acme-home" --config-home "$dir/acme-home" \
            --cert-home "$dir/acme-certs" "$@"
    else
        "$bin" "$@"
    fi
}

cert_acme_install() {
    _cert_require || return 1
    _cert_ensure_dirs || return 1
    local email="${1:-${SBOX_ACME_EMAIL:-}}" dir src
    dir="$(cert_state_dir)"
    src="$dir/acme-src"
    if cert_acme_bin >/dev/null 2>&1; then
        :
    elif command -v git >/dev/null 2>&1; then
        rm -rf "$src.tmp"
        if ! git clone --depth 1 https://github.com/acmesh-official/acme.sh.git "$src.tmp" >/dev/null 2>&1; then
            rm -rf "$src.tmp"
            _cert_err "acme.sh 下载失败（git clone）"
            return 1
        fi
        rm -rf "$src"
        mv "$src.tmp" "$src"
        chmod +x "$src/acme.sh"
    elif command -v curl >/dev/null 2>&1 && command -v tar >/dev/null 2>&1; then
        local tarball="$dir/.acme.tar.gz"
        if ! curl -fsSL --retry 2 -o "$tarball" \
            https://github.com/acmesh-official/acme.sh/archive/refs/heads/master.tar.gz; then
            rm -f "$tarball"
            _cert_err "acme.sh 下载失败（curl）"
            return 1
        fi
        rm -rf "$src.tmp" "$src"
        mkdir -p "$src.tmp"
        if ! tar -xzf "$tarball" -C "$src.tmp" --strip-components=1; then
            rm -rf "$src.tmp" "$tarball"
            _cert_err "acme.sh 解压失败"
            return 1
        fi
        rm -f "$tarball"
        mv "$src.tmp" "$src"
        chmod +x "$src/acme.sh"
    else
        _cert_err "安装 acme.sh 需要 git 或 curl+tar"
        return 1
    fi
    mkdir -p "$dir/acme-home" "$dir/acme-certs"
    chmod 700 "$dir/acme-home" "$dir/acme-certs" 2>/dev/null || true
    local registered_email=""
    if cert_state_exists; then
        registered_email="$(jq -r '.acme.email // ""' "$(cert_state_file)")"
    fi
    if [[ -n "$email" && "$email" != "$registered_email" ]]; then
        _cert_acme --register-account -m "$email" --server letsencrypt >/dev/null 2>&1 ||
            printf '警告：ACME 账户注册未成功，申请时将重试\n' >&2
        _cert_state_update '.acme.email = $email' --arg email "$email" || true
    fi
    cert_acme_bin >/dev/null
}

_cert_validate_domain() {
    [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]]
}

_cert_validate_ip() {
    local ip="$1" octet
    if [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        local IFS='.'
        # shellcheck disable=SC2206 # 已由正则限定为数字与点
        local -a parts=($ip)
        for octet in "${parts[@]}"; do
            ((10#$octet <= 255)) || return 1
        done
        return 0
    fi
    # IPv6：仅做字符集与冒号数量的粗校验，精确校验交给 CA。
    [[ "$ip" =~ ^[0-9A-Fa-f:]+$ && "$ip" == *:* ]]
}

_cert_reload_cmd() {
    if [[ -n "${SBOX_RELOAD_CMD:-}" ]]; then
        printf '%s\n' "$SBOX_RELOAD_CMD"
    else
        printf 'systemctl restart sing-box 2>/dev/null || rc-service sing-box restart 2>/dev/null || true\n'
    fi
}

# 申请并安装证书到 cert/acme/。$1=身份（域名或首个 IP） $2=domain|ip，
# 其余参数透传给 acme.sh --issue。
_cert_acme_issue() {
    local identity="$1" type="$2"
    shift 2
    _cert_require || return 1
    cert_acme_install || return 1
    cert_init_state || return 1
    local -a issue_args=(--issue --server letsencrypt --keylength ec-256)
    if [[ "${SBOX_ACME_FORCE:-}" == "1" ]]; then
        issue_args+=(--force)
    fi
    if ! _cert_acme "${issue_args[@]}" "$@"; then
        _cert_err "ACME 证书申请失败：$identity"
        return 1
    fi
    local paths cert_file key_file tmp_dir
    paths="$(cert_paths acme)"
    cert_file="${paths%% *}"
    key_file="${paths##* }"
    tmp_dir="$(mktemp -d "$(cert_state_dir)/cert/.tmp.XXXXXX")" || return 1
    # 先安装到临时目录并校验，再原子替换，避免续期/重申请失败时
    # 把正在使用的证书写坏。reloadcmd 随 install-cert 记录，
    # acme.sh 自动续期时会自动把新证书复制到目标路径并执行重载。
    if ! _cert_acme --install-cert -d "$identity" --ecc \
        --fullchain-file "$tmp_dir/cert.pem" \
        --key-file "$tmp_dir/private.key" \
        --reloadcmd "$(_cert_reload_cmd)"; then
        rm -rf "$tmp_dir"
        _cert_err "ACME 证书安装失败：$identity"
        return 1
    fi
    if ! _cert_verify_pair "$tmp_dir/cert.pem" "$tmp_dir/private.key"; then
        rm -rf "$tmp_dir"
        _cert_err "ACME 证书校验失败，未替换现有证书"
        return 1
    fi
    chmod 644 "$tmp_dir/cert.pem"
    chmod 600 "$tmp_dir/private.key"
    mv -f "$tmp_dir/private.key" "$key_file"
    mv -f "$tmp_dir/cert.pem" "$cert_file"
    rmdir "$tmp_dir"
    # install-cert 记录的目标是临时路径，续期复制会写到已删除的目录；
    # 再以正式路径执行一次 install-cert 刷新记录（此时证书已就位）。
    _cert_acme --install-cert -d "$identity" --ecc \
        --fullchain-file "$cert_file" --key-file "$key_file" \
        --reloadcmd "$(_cert_reload_cmd)" >/dev/null 2>&1 || true
    chmod 644 "$cert_file"
    chmod 600 "$key_file"
    _cert_state_update \
        '.acme.identity = $identity | .acme.type = $type | .acme.issued_at = $now' \
        --arg identity "$identity" --arg type "$type" \
        --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}

cert_acme_issue_domain() {
    local domain="$1" method="${2:-standalone}"
    _cert_validate_domain "$domain" || {
        _cert_err "域名无效：$domain"
        return 1
    }
    if [[ "$method" == "standalone" ]]; then
        _cert_acme_issue "$domain" domain -d "$domain" --standalone \
            --httpport "${SBOX_ACME_HTTP_PORT:-80}"
    elif [[ "$method" == dns_* ]]; then
        _cert_acme_issue "$domain" domain -d "$domain" --dns "$method"
    else
        _cert_err "未知验证方式：$method（standalone 或 dns_* 插件名）"
        return 1
    fi
}

cert_acme_issue_ip() {
    [[ $# -ge 1 ]] || {
        _cert_err "用法：cert_acme_issue_ip <IP> [IP...]"
        return 1
    }
    local ip
    local -a domain_args=()
    for ip in "$@"; do
        _cert_validate_ip "$ip" || {
            _cert_err "IP 地址无效：$ip"
            return 1
        }
        domain_args+=(-d "$ip")
    done
    # IP 证书只能走 Let's Encrypt shortlived profile（约 160 小时），
    # --days 3 让 acme.sh 在到期前 3 天续期，配合每日两次 cron 检查。
    _cert_acme_issue "$1" ip "${domain_args[@]}" --standalone \
        --httpport "${SBOX_ACME_HTTP_PORT:-80}" \
        --certificate-profile shortlived --days 3
}

_cert_restart_service() {
    if [[ -n "${SBOX_RESTART_CMD:-}" ]]; then
        bash -c "$SBOX_RESTART_CMD" || _cert_err "服务重启命令执行失败"
    elif declare -F sbox_restart_service >/dev/null 2>&1; then
        sbox_restart_service || _cert_err "服务重启失败"
    fi
}

cert_switch() {
    _cert_require || return 1
    cert_init_state || return 1
    local target="$1" mode="$2" name backup
    case "$mode" in
    self-signed) cert_ensure_self_signed || return 1 ;;
    acme)
        cert_acme_exists || {
            _cert_err "尚无可用 ACME 证书，请先申请（cert_acme_issue_domain / cert_acme_issue_ip）"
            return 1
        }
        ;;
    *)
        _cert_err "未知证书模式：$mode（self-signed 或 acme）"
        return 1
        ;;
    esac
    backup="$(mktemp "$(cert_state_dir)/.backup.XXXXXX")" || return 1
    cp "$(cert_state_file)" "$backup"
    if [[ "$target" == "all" ]]; then
        _cert_state_update '.modes = {vmess: $mode, hysteria2: $mode, tuic: $mode, anytls: $mode}' \
            --arg mode "$mode" || {
            mv -f "$backup" "$(cert_state_file)"
            return 1
        }
    else
        name="$(cert_normalize_name "$target")" || {
            rm -f "$backup"
            return 1
        }
        _cert_state_update '.modes[$name] = $mode' --arg name "$name" --arg mode "$mode" || {
            mv -f "$backup" "$(cert_state_file)"
            return 1
        }
    fi
    # 同步服务端配置；生成失败回滚模式，保证状态与配置一致。
    if declare -F proto_regenerate >/dev/null 2>&1; then
        if ! proto_regenerate; then
            mv -f "$backup" "$(cert_state_file)"
            chmod 600 "$(cert_state_file)"
            _cert_err "服务端配置重新生成失败，证书模式已回滚"
            return 1
        fi
    else
        printf '警告：protocols 层未加载，服务端配置未同步，请稍后重新生成\n' >&2
    fi
    rm -f "$backup"
    _cert_restart_service
    # VMess TLS 开关变化直接影响 Argo 可用性，通知其同步（如已加载）。
    if declare -F argo_sync >/dev/null 2>&1; then
        argo_sync || _cert_err "Argo 同步失败，请手动检查隧道状态"
    fi
}

cert_use_acme() {
    cert_switch "${1:-all}" acme
}

cert_use_self_signed() {
    cert_switch "${1:-all}" self-signed
}

cert_renew() {
    _cert_require || return 1
    local identity
    identity="$(cert_acme_identity)"
    [[ -n "$identity" ]] || {
        _cert_err "尚无 ACME 证书，无需续期"
        return 1
    }
    cert_acme_bin >/dev/null 2>&1 || {
        _cert_err "未找到 acme.sh，无法续期"
        return 1
    }
    local -a renew_args=(--renew -d "$identity" --ecc)
    if [[ "${1:-}" == "--force" || "${SBOX_ACME_FORCE:-}" == "1" ]]; then
        renew_args+=(--force)
    fi
    local out status
    out="$(_cert_acme "${renew_args[@]}" 2>&1)"
    status=$?
    printf '%s\n' "$out"
    # acme.sh 未到期跳过时退出码非 0，以输出判定为正常跳过。
    if [[ $status -ne 0 ]] && ! printf '%s' "$out" | grep -qi 'skipping'; then
        _cert_err "证书续期失败：$identity"
        return 1
    fi
    # 续期成功时 acme.sh 已按 install-cert 记录复制新证书并执行 reloadcmd；
    # 这里再收紧权限，防止复制后权限被 umask 放宽。
    local paths cert_file key_file
    paths="$(cert_paths acme)"
    cert_file="${paths%% *}"
    key_file="${paths##* }"
    [[ -f "$cert_file" ]] && chmod 644 "$cert_file"
    [[ -f "$key_file" ]] && chmod 600 "$key_file"
    return 0
}

_cert_cron_line() {
    local bin dir
    bin="$(cert_acme_bin)" || return 1
    dir="$(cert_state_dir)"
    if [[ "$bin" == "$dir/acme-src/acme.sh" ]]; then
        printf '17 3,15 * * * %s --cron --home %s/acme-home --config-home %s/acme-home --cert-home %s/acme-certs >/dev/null 2>&1 # sbox-acme-renew\n' \
            "$bin" "$dir" "$dir" "$dir"
    else
        printf '17 3,15 * * * %s --cron >/dev/null 2>&1 # sbox-acme-renew\n' "$bin"
    fi
}

cert_install_renew_cron() {
    cert_acme_install || return 1
    local line current
    line="$(_cert_cron_line)" || return 1
    if command -v crontab >/dev/null 2>&1; then
        current="$(crontab -l 2>/dev/null | grep -v 'sbox-acme-renew' || true)"
        printf '%s\n%s\n' "$current" "$line" | grep -v '^$' | crontab - || {
            _cert_err "写入 crontab 失败"
            return 1
        }
    elif [[ -d /etc/crontabs ]]; then
        # Alpine 无 crontab 命令时直接维护 /etc/crontabs/root。
        local file=/etc/crontabs/root tmp
        tmp="$(mktemp)" || return 1
        grep -v 'sbox-acme-renew' "$file" >"$tmp" 2>/dev/null || true
        printf '%s\n' "$line" >>"$tmp"
        cat "$tmp" >"$file"
        rm -f "$tmp"
    else
        _cert_err "未找到 crontab，无法安装续期任务"
        return 1
    fi
}

cert_remove_renew_cron() {
    if command -v crontab >/dev/null 2>&1; then
        crontab -l 2>/dev/null | grep -v 'sbox-acme-renew' | crontab - || true
    elif [[ -f /etc/crontabs/root ]]; then
        local tmp
        tmp="$(mktemp)" || return 1
        grep -v 'sbox-acme-renew' /etc/crontabs/root >"$tmp" || true
        cat "$tmp" >/etc/crontabs/root
        rm -f "$tmp"
    fi
}

_cert_expiry() {
    local paths cert_file
    paths="$(cert_paths "$1")" || return 1
    cert_file="${paths%% *}"
    [[ -s "$cert_file" ]] || return 1
    openssl x509 -in "$cert_file" -noout -enddate 2>/dev/null | sed 's/^notAfter=//'
}

cert_status_json() {
    _cert_require || return 1
    cert_init_state || return 1
    local self_expiry acme_expiry fingerprint
    self_expiry="$(_cert_expiry self-signed || true)"
    acme_expiry="$(_cert_expiry acme || true)"
    fingerprint="$(cert_fingerprint_sha256 self-signed 2>/dev/null || true)"
    jq --arg self_expiry "$self_expiry" --arg acme_expiry "$acme_expiry" \
        --arg fingerprint "$fingerprint" '{
            modes: .modes,
            vmess_tls: (.modes.vmess == "acme"),
            acme: (.acme + {expires_at: $acme_expiry}),
            self_signed: {
                server_name: "www.bing.com",
                expires_at: $self_expiry,
                sha256_fingerprint: $fingerprint
            }
        }' "$(cert_state_file)"
}

cert_status() {
    _cert_require || return 1
    cert_status_json | jq -r '
        "证书模式: VMess=\(.modes.vmess)(TLS=\(.vmess_tls)) Hy2=\(.modes.hysteria2) TUIC=\(.modes.tuic) AnyTLS=\(.modes.anytls)",
        "自签证书: www.bing.com，到期 \(.self_signed.expires_at // "未生成")",
        "自签指纹: \(.self_signed.sha256_fingerprint // "-")",
        (if .acme.identity != "" then
            "ACME 证书: \(.acme.identity)（\(.acme.type)），到期 \(.acme.expires_at // "-")"
         else
            "ACME 证书: 未申请"
         end)
    '
}

cert_anytls_status() {
    local mode
    mode="$(cert_anytls_mode)"
    printf 'AnyTLS 证书模式: %s，SNI: %s\n' "$mode" "$(cert_server_name anytls)"
}
