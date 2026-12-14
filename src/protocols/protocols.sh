#!/usr/bin/env bash
# shellcheck shell=bash
# shellcheck disable=SC2016,SC2119,SC2120
# SC2016: 单引号内为 jq 过滤器，$变量由 jq 展开；SC2119/SC2120: 本文件为
# 函数库，公开函数由主程序带参调用，文件内无参调用不代表接口无参。
#
# SBox 五协议服务端配置层（可 source 的函数库，不直接执行）。
#
# 协议：VLESS-Reality-Vision / VMess-WS / Hysteria2 / TUIC v5 / AnyTLS，
# 入站顺序与 tag 固定为 vless-sb、vmess-sb、hy2-sb、tuic5-sb、anytls-sb，
# 五协议共用一个 UUID（兼作密码），VMess WS path 默认 "{uuid}-vm"。
#
# 状态目录：${SBOX_STATE_DIR:-/etc/sbox}
#   protocols.json  本层状态（UUID、Reality 密钥、端口、SNI），权限 600
#   server.json     生成的 sing-box 服务端配置，权限 600
#   cert.json       证书层状态（由 certificate/cert.sh 维护，本层只读）
#   route-extra.json 可选扩展：{"endpoints":[],"outbounds":[],"route_rules":[],
#                    "dns":{},"route_rule_set":[]}
#                    供 WARP/分流等模块注入，重新生成配置时合并保留
#   sb.json          server.json 的兼容副本（旧版路径读取兼容）
#
# 环境变量：
#   SBOX_STATE_DIR       状态目录，默认 /etc/sbox
#   SBOX_SING_BOX_BIN    sing-box 二进制路径，默认依次探测
#                        $SBOX_STATE_DIR/bin/sing-box、$SBOX_STATE_DIR/sing-box、PATH
#   SBOX_ALLOW_NO_CHECK  =1 时无 sing-box 二进制也允许写配置（默认拒绝）
#   SBOX_RESTART_CMD     配置变更后执行的服务重启命令（未设置则调用
#                        主程序定义的 sbox_restart_service 函数，如有）
#
# 主要接口：
#   proto_init_state [--force]        初始化状态（已存在则跳过，--force 全部重建）
#   proto_regenerate                  由状态生成 server.json（jq 生成、
#                                     sing-box check 通过后原子替换，失败保留旧配置）
#   proto_apply                       init + regenerate + 重启服务
#   proto_set_uuid [uuid]             设置全协议 UUID（空=随机），同步派生 path
#   proto_set_vmess_path <path>       设置 VMess WS path
#   proto_set_reality_sni <domain>    设置 Reality 伪装域名（默认 apple.com）
#   proto_rotate_reality              重新生成 Reality 密钥对与 short_id
#   proto_set_port <协议> <端口|random>  改单协议端口（校验范围/占用/冲突）
#   proto_set_ports_auto              全部端口重新自动分配（VMess 用 CDN 标准端口）
#   proto_choose_ports_auto           只计算并输出自动端口 JSON，不落盘
#   proto_port <协议> / proto_uuid / proto_vmess_path / proto_reality_sni
#   proto_reality_public_key / proto_short_id
#   proto_status / proto_status_json  状态摘要（JSON 版不含 Reality 私钥）
#
# 协议名：vless vmess hysteria2 tuic anytls（别名 hy2、tuic5、an）。
# 状态中的 domain_strategy 仅作记录：sing-box 1.14 已移除 outbound 的
# domain_strategy 字段，生成配置不再写入（与参考实现新版内核行为一致）。
# 所有变更类函数失败时回滚状态文件，旧 server.json 不被破坏。

proto_state_dir() {
    printf '%s\n' "${SBOX_STATE_DIR:-/etc/sbox}"
}

proto_state_file() {
    printf '%s/protocols.json\n' "$(proto_state_dir)"
}

proto_config_file() {
    printf '%s/server.json\n' "$(proto_state_dir)"
}

proto_sing_box_bin() {
    local dir
    dir="$(proto_state_dir)"
    if [[ -n "${SBOX_SING_BOX_BIN:-}" ]]; then
        printf '%s\n' "$SBOX_SING_BOX_BIN"
    elif [[ -x "$dir/bin/sing-box" ]]; then
        printf '%s\n' "$dir/bin/sing-box"
    elif [[ -x "$dir/sing-box" ]]; then
        printf '%s\n' "$dir/sing-box"
    elif command -v sing-box >/dev/null 2>&1; then
        command -v sing-box
    else
        return 1
    fi
}

_proto_err() {
    printf '错误：%s\n' "$*" >&2
}

_proto_require_jq() {
    command -v jq >/dev/null 2>&1 || {
        _proto_err "缺少依赖 jq"
        return 1
    }
}

# 把协议名/别名归一化为状态文件中的键名。
proto_normalize_name() {
    case "$1" in
    vless | vl) printf 'vless\n' ;;
    vmess | vm) printf 'vmess\n' ;;
    hysteria2 | hy2) printf 'hysteria2\n' ;;
    tuic | tuic5 | tu) printf 'tuic\n' ;;
    anytls | an) printf 'anytls\n' ;;
    *) return 1 ;;
    esac
}

proto_validate_uuid() {
    [[ "$1" =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]
}

proto_validate_port() {
    [[ "$1" =~ ^[0-9]+$ ]] && ((10#$1 >= 1 && 10#$1 <= 65535))
}

proto_validate_hostname() {
    [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]]
}

# 端口是否已被监听。$1=端口 $2=tcp|udp|both（默认 both）。
# 无 ss 时返回 2，表示无法判断，调用方按「未知」处理而非误报空闲。
proto_port_in_use() {
    local port="$1" proto="${2:-both}" flags
    command -v ss >/dev/null 2>&1 || return 2
    case "$proto" in
    tcp) flags="-lnt" ;;
    udp) flags="-lnu" ;;
    *) flags="-lntu" ;;
    esac
    # shellcheck disable=SC2086 # flags 为固定字面量组合，需要分词
    [[ -n "$(ss -H $flags "sport = :$port" 2>/dev/null)" ]]
}

# 在 10000-65535 内取随机空闲端口，参数为需排除的端口列表。
proto_random_port() {
    local attempt port excluded
    for ((attempt = 0; attempt < 200; attempt++)); do
        port=$((10000 + $(od -An -tu2 -N2 /dev/urandom | tr -d ' ') % 55536))
        for excluded in "$@"; do
            [[ "$port" == "$excluded" ]] && continue 2
        done
        proto_port_in_use "$port" both
        case $? in
        1 | 2)
            printf '%s\n' "$port"
            return 0
            ;;
        esac
    done
    _proto_err "无法找到空闲随机端口"
    return 1
}

# VMess 是否开启 TLS（证书模式为 acme 时开启），供自动选端口与 Argo 判断。
proto_vmess_tls_enabled() {
    local cert_file mode
    cert_file="$(proto_state_dir)/cert.json"
    if [[ -f "$cert_file" ]] && command -v jq >/dev/null 2>&1; then
        mode="$(jq -r '.modes.vmess // "self-signed"' "$cert_file" 2>/dev/null)"
        [[ "$mode" == "acme" ]] && {
            printf 'true\n'
            return 0
        }
    fi
    printf 'false\n'
}

# 自动分配五协议端口并输出 JSON。VMess 使用 Cloudflare CDN 标准端口
# （TLS 开：2053/2083/2087/2096/8443；关：8080/8880/2052/2082/2086/2095），
# 其余为 10000-65535 随机端口；全部互不重复且未被监听占用。
proto_choose_ports_auto() {
    _proto_require_jq || return 1
    local tls candidates vmess_port="" port p
    local -a used=()
    tls="$(proto_vmess_tls_enabled)"
    if [[ "$tls" == "true" ]]; then
        candidates=(2053 2083 2087 2096 8443)
    else
        candidates=(8080 8880 2052 2082 2086 2095)
    fi
    # 随机打乱候选顺序，避免每次都占用同一 CDN 端口。
    local i j tmp
    for ((i = ${#candidates[@]} - 1; i > 0; i--)); do
        j=$(($(od -An -tu2 -N2 /dev/urandom | tr -d ' ') % (i + 1)))
        tmp="${candidates[i]}"
        candidates[i]="${candidates[j]}"
        candidates[j]="$tmp"
    done
    for p in "${candidates[@]}"; do
        if ! proto_port_in_use "$p" tcp; then
            vmess_port="$p"
            break
        fi
    done
    if [[ -z "$vmess_port" ]]; then
        vmess_port="$(proto_random_port)" || return 1
    fi
    used+=("$vmess_port")
    local vless hysteria2 tuic anytls
    vless="$(proto_random_port "${used[@]}")" || return 1
    used+=("$vless")
    hysteria2="$(proto_random_port "${used[@]}")" || return 1
    used+=("$hysteria2")
    tuic="$(proto_random_port "${used[@]}")" || return 1
    used+=("$tuic")
    anytls="$(proto_random_port "${used[@]}")" || return 1
    jq -n --argjson vless "$vless" --argjson vmess "$vmess_port" \
        --argjson hysteria2 "$hysteria2" --argjson tuic "$tuic" \
        --argjson anytls "$anytls" \
        '{vless:$vless, vmess:$vmess, hysteria2:$hysteria2, tuic:$tuic, anytls:$anytls}'
}

proto_generate_uuid() {
    local bin uuid
    if bin="$(proto_sing_box_bin)"; then
        uuid="$("$bin" generate uuid 2>/dev/null | tr -d '[:space:]')"
        if proto_validate_uuid "$uuid"; then
            printf '%s\n' "$uuid"
            return 0
        fi
    fi
    if [[ -r /proc/sys/kernel/random/uuid ]]; then
        cat /proc/sys/kernel/random/uuid
        return 0
    fi
    uuid="$(openssl rand -hex 16 2>/dev/null)" || return 1
    printf '%s-%s-%s-%s-%s\n' "${uuid:0:8}" "${uuid:8:4}" "${uuid:12:4}" "${uuid:16:4}" "${uuid:20:12}"
}

# 输出 "<private_key> <public_key>"。Reality 密钥只能由 sing-box 生成，
# 无二进制时明确报错，不用自制算法冒充。
proto_generate_reality_keypair() {
    local bin out private_key public_key
    bin="$(proto_sing_box_bin)" || {
        _proto_err "未找到 sing-box 二进制，无法生成 Reality 密钥对"
        return 1
    }
    out="$("$bin" generate reality-keypair 2>/dev/null)" || {
        _proto_err "sing-box generate reality-keypair 执行失败"
        return 1
    }
    private_key="$(printf '%s\n' "$out" | sed -n 's/^[Pp]rivate[Kk]ey:[[:space:]]*//p' | head -n 1)"
    public_key="$(printf '%s\n' "$out" | sed -n 's/^[Pp]ublic[Kk]ey:[[:space:]]*//p' | head -n 1)"
    if [[ ! "$private_key" =~ ^[A-Za-z0-9_-]{43}$ || ! "$public_key" =~ ^[A-Za-z0-9_-]{43}$ ]]; then
        _proto_err "Reality 密钥对输出格式异常"
        return 1
    fi
    printf '%s %s\n' "$private_key" "$public_key"
}

proto_generate_short_id() {
    local bin sid
    if bin="$(proto_sing_box_bin)"; then
        sid="$("$bin" generate rand --hex 4 2>/dev/null | tr -d '[:space:]')"
        if [[ "$sid" =~ ^[0-9a-fA-F]{8}$ ]]; then
            printf '%s\n' "$sid"
            return 0
        fi
    fi
    openssl rand -hex 4
}

_proto_ensure_state_dir() {
    local dir
    dir="$(proto_state_dir)"
    mkdir -p "$dir" || return 1
    chmod 700 "$dir" 2>/dev/null || true
}

# 原子写 JSON：stdin 为内容，$1=目标文件，$2=权限（默认 600）。
_proto_atomic_write_json() {
    local target="$1" mode="${2:-600}" tmp
    tmp="$(mktemp "$(dirname "$target")/.tmp.XXXXXX")" || return 1
    if ! jq . >"$tmp" 2>/dev/null; then
        rm -f "$tmp"
        _proto_err "生成的 JSON 无效，未写入 $target"
        return 1
    fi
    chmod "$mode" "$tmp"
    mv -f "$tmp" "$target"
}

proto_state_exists() {
    [[ -f "$(proto_state_file)" ]]
}

# 读取状态字段：proto_state_get '.uuid'
proto_state_get() {
    _proto_require_jq || return 1
    proto_state_exists || {
        _proto_err "协议状态不存在，请先执行 proto_init_state"
        return 1
    }
    jq -r "$1 // empty" "$(proto_state_file)"
}

proto_uuid() { proto_state_get '.uuid'; }
proto_vmess_path() { proto_state_get '.vmess_path'; }
proto_reality_sni() { proto_state_get '.reality.server_name'; }
proto_reality_public_key() { proto_state_get '.reality.public_key'; }
proto_short_id() { proto_state_get '.reality.short_id'; }

proto_port() {
    local name
    name="$(proto_normalize_name "$1")" || {
        _proto_err "未知协议：$1"
        return 1
    }
    proto_state_get ".ports.$name"
}

proto_ports_json() {
    _proto_require_jq || return 1
    jq -c '.ports' "$(proto_state_file)"
}

proto_init_state() {
    _proto_require_jq || return 1
    _proto_ensure_state_dir || return 1
    if proto_state_exists && [[ "${1:-}" != "--force" ]]; then
        return 0
    fi
    local uuid keypair private_key public_key short_id ports
    uuid="$(proto_generate_uuid)" || return 1
    keypair="$(proto_generate_reality_keypair)" || return 1
    private_key="${keypair%% *}"
    public_key="${keypair##* }"
    short_id="$(proto_generate_short_id)" || return 1
    ports="$(proto_choose_ports_auto)" || return 1
    jq -n --arg uuid "$uuid" --arg path "${uuid}-vm" \
        --arg private_key "$private_key" --arg public_key "$public_key" \
        --arg short_id "$short_id" --argjson ports "$ports" \
        '{
            version: 1,
            uuid: $uuid,
            vmess_path: $path,
            reality: {
                server_name: "apple.com",
                private_key: $private_key,
                public_key: $public_key,
                short_id: $short_id
            },
            ports: $ports,
            domain_strategy: "prefer_ipv4"
        }' | _proto_atomic_write_json "$(proto_state_file)" 600
}

# 用 jq 过滤器更新状态文件（其余参数透传给 jq，如 --arg）。
_proto_state_update() {
    local filter="$1"
    shift
    local state_file tmp
    state_file="$(proto_state_file)"
    tmp="$(mktemp "$(proto_state_dir)/.tmp.XXXXXX")" || return 1
    if ! jq "$@" "$filter" "$state_file" >"$tmp" 2>/dev/null; then
        rm -f "$tmp"
        _proto_err "更新协议状态失败"
        return 1
    fi
    chmod 600 "$tmp"
    mv -f "$tmp" "$state_file"
}

# 变更类操作的统一收尾：重新生成配置，失败则回滚状态文件。
# $1=变更前状态备份路径。
_proto_commit_or_rollback() {
    local backup="$1"
    if proto_regenerate; then
        rm -f "$backup"
        _proto_restart_service
        return 0
    fi
    mv -f "$backup" "$(proto_state_file)"
    chmod 600 "$(proto_state_file)"
    _proto_err "配置生成失败，已回滚协议状态，旧配置保持不变"
    return 1
}

_proto_backup_state() {
    local backup
    backup="$(mktemp "$(proto_state_dir)/.backup.XXXXXX")" || return 1
    cp "$(proto_state_file)" "$backup" || {
        rm -f "$backup"
        return 1
    }
    printf '%s\n' "$backup"
}

_proto_restart_service() {
    if [[ -n "${SBOX_RESTART_CMD:-}" ]]; then
        bash -c "$SBOX_RESTART_CMD" || _proto_err "服务重启命令执行失败"
    elif declare -F sbox_restart_service >/dev/null 2>&1; then
        sbox_restart_service || _proto_err "服务重启失败"
    fi
}

proto_set_uuid() {
    _proto_require_jq || return 1
    proto_state_exists || proto_init_state || return 1
    local new_uuid="${1:-}" old_uuid old_path backup
    if [[ -z "$new_uuid" ]]; then
        new_uuid="$(proto_generate_uuid)" || return 1
    fi
    proto_validate_uuid "$new_uuid" || {
        _proto_err "UUID 格式无效：$new_uuid"
        return 1
    }
    old_uuid="$(proto_uuid)"
    old_path="$(proto_vmess_path)"
    backup="$(_proto_backup_state)" || return 1
    # path 若仍为旧 UUID 派生值则同步更新，自定义 path 保持不变。
    if [[ "$old_path" == "${old_uuid}-vm" ]]; then
        _proto_state_update '.uuid = $uuid | .vmess_path = $path' \
            --arg uuid "$new_uuid" --arg path "${new_uuid}-vm" || {
            mv -f "$backup" "$(proto_state_file)"
            return 1
        }
    else
        _proto_state_update '.uuid = $uuid' --arg uuid "$new_uuid" || {
            mv -f "$backup" "$(proto_state_file)"
            return 1
        }
    fi
    _proto_commit_or_rollback "$backup"
}

proto_set_vmess_path() {
    _proto_require_jq || return 1
    proto_state_exists || proto_init_state || return 1
    local path="$1" backup
    if [[ -z "$path" || "$path" =~ [[:space:]\"\'\\] ]]; then
        _proto_err "VMess path 无效（不能为空或含空白/引号）"
        return 1
    fi
    backup="$(_proto_backup_state)" || return 1
    _proto_state_update '.vmess_path = $path' --arg path "$path" || {
        mv -f "$backup" "$(proto_state_file)"
        return 1
    }
    _proto_commit_or_rollback "$backup" || return 1
    # path 变更后 Argo 节点链接随之变化，通知 Argo 层同步（如已加载）。
    if declare -F argo_sync >/dev/null 2>&1; then
        argo_sync || _proto_err "Argo 同步失败，请手动检查隧道状态"
    fi
}

proto_set_reality_sni() {
    _proto_require_jq || return 1
    proto_state_exists || proto_init_state || return 1
    local domain="$1" backup
    proto_validate_hostname "$domain" || {
        _proto_err "Reality 伪装域名无效：$domain"
        return 1
    }
    backup="$(_proto_backup_state)" || return 1
    _proto_state_update '.reality.server_name = $domain' --arg domain "$domain" || {
        mv -f "$backup" "$(proto_state_file)"
        return 1
    }
    _proto_commit_or_rollback "$backup"
}

proto_rotate_reality() {
    _proto_require_jq || return 1
    proto_state_exists || proto_init_state || return 1
    local keypair private_key public_key short_id backup
    keypair="$(proto_generate_reality_keypair)" || return 1
    private_key="${keypair%% *}"
    public_key="${keypair##* }"
    short_id="$(proto_generate_short_id)" || return 1
    backup="$(_proto_backup_state)" || return 1
    _proto_state_update \
        '.reality.private_key = $priv | .reality.public_key = $pub | .reality.short_id = $sid' \
        --arg priv "$private_key" --arg pub "$public_key" --arg sid "$short_id" || {
        mv -f "$backup" "$(proto_state_file)"
        return 1
    }
    _proto_commit_or_rollback "$backup"
}

proto_set_port() {
    _proto_require_jq || return 1
    proto_state_exists || proto_init_state || return 1
    local name port backup other current
    name="$(proto_normalize_name "$1")" || {
        _proto_err "未知协议：$1（可选 vless/vmess/hysteria2/tuic/anytls）"
        return 1
    }
    current="$(proto_port "$name")"
    if [[ "${2:-}" == "random" || -z "${2:-}" ]]; then
        local -a others=()
        while IFS= read -r other; do
            [[ "$other" != "$current" ]] && others+=("$other")
        done < <(jq -r '.ports[]' "$(proto_state_file)")
        port="$(proto_random_port "${others[@]}")" || return 1
    else
        port="$2"
        proto_validate_port "$port" || {
            _proto_err "端口无效（须为 1-65535）：$port"
            return 1
        }
        port=$((10#$port))
        if [[ "$port" != "$current" ]]; then
            # 与其它协议端口冲突直接拒绝，避免生成必然启动失败的配置。
            if jq -e --argjson port "$port" --arg name "$name" \
                '.ports | to_entries | any(.key != $name and .value == $port)' \
                "$(proto_state_file)" >/dev/null; then
                _proto_err "端口 $port 已被其它协议使用"
                return 1
            fi
            if proto_port_in_use "$port" both; then
                _proto_err "端口 $port 已被占用"
                return 1
            fi
        fi
    fi
    backup="$(_proto_backup_state)" || return 1
    _proto_state_update '.ports[$name] = $port' --arg name "$name" --argjson port "$port" || {
        mv -f "$backup" "$(proto_state_file)"
        return 1
    }
    _proto_commit_or_rollback "$backup" || return 1
    # VMess 端口变更后临时隧道指向旧端口，必须同步重置。
    if [[ "$name" == "vmess" ]] && declare -F argo_sync >/dev/null 2>&1; then
        argo_sync || _proto_err "Argo 同步失败，请手动重置临时隧道"
    fi
}

proto_set_ports_auto() {
    _proto_require_jq || return 1
    proto_state_exists || proto_init_state || return 1
    local ports backup
    ports="$(proto_choose_ports_auto)" || return 1
    backup="$(_proto_backup_state)" || return 1
    _proto_state_update '.ports = $ports' --argjson ports "$ports" || {
        mv -f "$backup" "$(proto_state_file)"
        return 1
    }
    _proto_commit_or_rollback "$backup" || return 1
    if declare -F argo_sync >/dev/null 2>&1; then
        argo_sync || _proto_err "Argo 同步失败，请手动重置临时隧道"
    fi
}

# 读取证书层状态，输出各协议证书设置 JSON：
# {vmess:{mode,cert,key,server_name,tls},hysteria2:{...},tuic:{...},anytls:{...}}
# cert.json 不存在时全部按自签处理。VMess 仅 acme 模式开启 TLS。
proto_cert_settings() {
    _proto_require_jq || return 1
    local dir cert_file
    dir="$(proto_state_dir)"
    cert_file="$dir/cert.json"
    if [[ -f "$cert_file" ]]; then
        jq --arg dir "$dir" '
            (.acme.identity // "") as $identity
            | def setting($mode):
                if $mode == "acme" then
                    {mode: "acme",
                     cert: ($dir + "/cert/acme/cert.pem"),
                     key: ($dir + "/cert/acme/private.key"),
                     server_name: $identity}
                else
                    {mode: "self-signed",
                     cert: ($dir + "/cert/self-signed/cert.pem"),
                     key: ($dir + "/cert/self-signed/private.key"),
                     server_name: "www.bing.com"}
                end;
            {
                vmess: (setting(.modes.vmess // "self-signed")
                        + {tls: ((.modes.vmess // "self-signed") == "acme")}),
                hysteria2: setting(.modes.hysteria2 // "self-signed"),
                tuic: setting(.modes.tuic // "self-signed"),
                anytls: setting(.modes.anytls // "self-signed")
            }' "$cert_file"
    else
        jq -n --arg dir "$dir" '
            def setting:
                {mode: "self-signed",
                 cert: ($dir + "/cert/self-signed/cert.pem"),
                 key: ($dir + "/cert/self-signed/private.key"),
                 server_name: "www.bing.com"};
            {vmess: (setting + {tls: false}),
             hysteria2: setting, tuic: setting, anytls: setting}'
    fi
}

# WARP-plus-Socks5/Psiphon 的实际监听端口记录在 sbwpph.log 第 3 字段
# （形如 127.0.0.1:40001）；未启动时回退默认 40000。
proto_socks_port() {
    local log port
    log="$(proto_state_dir)/sbwpph.log"
    port="$(awk 'NR == 1 {print $3}' "$log" 2>/dev/null | awk -F: '{print $NF}')"
    if [[ "$port" =~ ^[0-9]+$ ]] && ((10#$port >= 1 && 10#$port <= 65535)); then
        printf '%s\n' "$((10#$port))"
    else
        printf '40000\n'
    fi
}

# 由状态构建完整服务端配置并输出到 stdout（不落盘，便于测试与预览）。
proto_build_config() {
    _proto_require_jq || return 1
    proto_state_exists || {
        _proto_err "协议状态不存在，请先执行 proto_init_state"
        return 1
    }
    local cert_settings extra_file extra socks_port legacy=0
    cert_settings="$(proto_cert_settings)" || return 1
    extra_file="$(proto_state_dir)/route-extra.json"
    if [[ -f "$extra_file" ]]; then
        extra="$(jq -c '{endpoints: (.endpoints // []),
                          outbounds: (.outbounds // []),
                          route_rules: (.route_rules // []),
                          dns: (.dns // {}),
                          route_rule_set: (.route_rule_set // [])}' "$extra_file")" || {
            _proto_err "route-extra.json 无效"
            return 1
        }
    else
        extra='{"endpoints":[],"outbounds":[],"route_rules":[],"dns":{},"route_rule_set":[]}'
    fi
    socks_port="$(proto_socks_port)"
    # 旧内核 1.10 无 AnyTLS/sniff action/endpoints，生成时做降级变换。
    if [[ "${SBOX_PROTO_LEGACY:-0}" == "1" || "${sbnh:-}" == "1.10" ]]; then
        legacy=1
    fi
    jq --argjson cert "$cert_settings" --argjson extra "$extra" \
        --argjson socks_port "$socks_port" --argjson legacy "$legacy" '
        {
            log: {disabled: false, level: "info", timestamp: true},
            inbounds: [
                {
                    type: "vless",
                    tag: "vless-sb",
                    listen: "::",
                    listen_port: .ports.vless,
                    users: [{uuid: .uuid, flow: "xtls-rprx-vision"}],
                    tls: {
                        enabled: true,
                        server_name: .reality.server_name,
                        reality: {
                            enabled: true,
                            handshake: {
                                server: .reality.server_name,
                                server_port: 443
                            },
                            private_key: .reality.private_key,
                            short_id: [.reality.short_id]
                        }
                    }
                },
                {
                    type: "vmess",
                    tag: "vmess-sb",
                    listen: "::",
                    listen_port: .ports.vmess,
                    users: [{uuid: .uuid, alterId: 0}],
                    transport: {
                        type: "ws",
                        path: .vmess_path,
                        max_early_data: 2048,
                        early_data_header_name: "Sec-WebSocket-Protocol"
                    },
                    tls: {
                        enabled: $cert.vmess.tls,
                        server_name: $cert.vmess.server_name,
                        certificate_path: $cert.vmess.cert,
                        key_path: $cert.vmess.key
                    }
                },
                {
                    type: "hysteria2",
                    tag: "hy2-sb",
                    listen: "::",
                    listen_port: .ports.hysteria2,
                    users: [{password: .uuid}],
                    ignore_client_bandwidth: false,
                    tls: {
                        enabled: true,
                        alpn: ["h3"],
                        certificate_path: $cert.hysteria2.cert,
                        key_path: $cert.hysteria2.key
                    }
                },
                {
                    type: "tuic",
                    tag: "tuic5-sb",
                    listen: "::",
                    listen_port: .ports.tuic,
                    users: [{uuid: .uuid, password: .uuid}],
                    congestion_control: "bbr",
                    tls: {
                        enabled: true,
                        alpn: ["h3"],
                        certificate_path: $cert.tuic.cert,
                        key_path: $cert.tuic.key
                    }
                },
                {
                    type: "anytls",
                    tag: "anytls-sb",
                    listen: "::",
                    listen_port: .ports.anytls,
                    users: [{password: .uuid}],
                    padding_scheme: [],
                    tls: {
                        enabled: true,
                        certificate_path: $cert.anytls.cert,
                        key_path: $cert.anytls.key
                    }
                }
            ],
            endpoints: $extra.endpoints,
            outbounds: ([
                {
                    type: "direct",
                    tag: "direct"
                },
                {
                    type: "socks",
                    tag: "socks-out",
                    server: "127.0.0.1",
                    server_port: $socks_port,
                    version: "5"
                }
            ] + $extra.outbounds),
            route: {
                rules: ([{action: "sniff"}] + $extra.route_rules + [
                    {network: ["udp", "tcp"], outbound: "direct"}
                ]),
                final: "direct"
            }
        }
        | if ($extra.dns | length) > 0 then .dns = $extra.dns else . end
        | if ($extra.route_rule_set | length) > 0
          then .route.rule_set = $extra.route_rule_set else . end
        | if .endpoints == [] then del(.endpoints) else . end
        | if $legacy == 1 then
            .inbounds = [.inbounds[] | select(.type != "anytls")
                         | . + {sniff: true, sniff_override_destination: true}]
            | .route.rules = [.route.rules[] | select(.action != "sniff")]
            | del(.endpoints, .route.rule_set)
          else . end
    ' "$(proto_state_file)"
}

# 生成配置：写临时文件 -> sing-box check -> 原子替换（旧配置留 .bak）。
proto_regenerate() {
    _proto_require_jq || return 1
    _proto_ensure_state_dir || return 1
    local config_file tmp bin
    config_file="$(proto_config_file)"
    tmp="$(mktemp "$(proto_state_dir)/.server.XXXXXX")" || return 1
    if ! proto_build_config >"$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    chmod 600 "$tmp"
    if bin="$(proto_sing_box_bin)"; then
        if ! "$bin" check -c "$tmp"; then
            rm -f "$tmp"
            _proto_err "sing-box check 未通过，旧配置保持不变"
            return 1
        fi
    elif [[ "${SBOX_ALLOW_NO_CHECK:-}" == "1" ]]; then
        printf '警告：未找到 sing-box，未经 check 写入配置\n' >&2
    else
        rm -f "$tmp"
        _proto_err "未找到 sing-box 二进制，拒绝写入未经校验的配置（SBOX_ALLOW_NO_CHECK=1 可跳过）"
        return 1
    fi
    if [[ -f "$config_file" ]]; then
        cp -p "$config_file" "${config_file}.bak" 2>/dev/null || true
        chmod 600 "${config_file}.bak" 2>/dev/null || true
    fi
    mv -f "$tmp" "$config_file"
    # sb.json 兼容副本：旧版菜单/订阅按此路径读取，与 server.json 同步。
    cp -f "$config_file" "$(proto_state_dir)/sb.json" 2>/dev/null || true
    chmod 600 "$(proto_state_dir)/sb.json" 2>/dev/null || true
}

proto_apply() {
    proto_init_state || return 1
    proto_regenerate || return 1
    _proto_restart_service
}

proto_status_json() {
    _proto_require_jq || return 1
    proto_state_exists || {
        _proto_err "协议状态不存在"
        return 1
    }
    local cert_settings
    cert_settings="$(proto_cert_settings)" || return 1
    jq --argjson cert "$cert_settings" '{
        uuid: .uuid,
        vmess_path: .vmess_path,
        reality: {
            server_name: .reality.server_name,
            public_key: .reality.public_key,
            short_id: .reality.short_id
        },
        ports: .ports,
        domain_strategy: (.domain_strategy // "prefer_ipv4"),
        cert_modes: {
            vmess: $cert.vmess.mode,
            hysteria2: $cert.hysteria2.mode,
            tuic: $cert.tuic.mode,
            anytls: $cert.anytls.mode
        },
        vmess_tls: $cert.vmess.tls
    }' "$(proto_state_file)"
}

proto_status() {
    _proto_require_jq || return 1
    proto_status_json | jq -r '
        "UUID:        \(.uuid)",
        "VMess path:  \(.vmess_path)",
        "Reality SNI: \(.reality.server_name)",
        "Reality 公钥: \(.reality.public_key)",
        "short_id:    \(.reality.short_id)",
        "端口: VLESS=\(.ports.vless) VMess=\(.ports.vmess) Hy2=\(.ports.hysteria2) TUIC=\(.ports.tuic) AnyTLS=\(.ports.anytls)",
        "证书模式: VMess=\(.cert_modes.vmess)(TLS=\(.vmess_tls)) Hy2=\(.cert_modes.hysteria2) TUIC=\(.cert_modes.tuic) AnyTLS=\(.cert_modes.anytls)"
    '
}
