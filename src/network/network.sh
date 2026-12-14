#!/usr/bin/env bash
# SBox network layer: three-channel domain routing, IP family priority,
# UDP port hopping (DNAT), WARP WireGuard account, WARP-plus-Socks5 /
# Psiphon proxy, and Netflix / ChatGPT unlock checks.
#
# State directory: ${SBOX_STATE_DIR:-/etc/sbox}
# Server config:   ${SBOX_SERVER_CONFIG:-$STATE/server.json}
#                  (falls back to sb.json, then config.json)
#
# Routing channels (each maps to one outbound tag and one route rule):
#   warp-wg-v4    -> warp-IPv4-out    (detour warp-out, prefer_ipv4)
#   warp-wg-v6    -> warp-IPv6-out    (detour warp-out, prefer_ipv6)
#   warp-socks-v4 -> socks-IPv4-out   (detour socks-out, prefer_ipv4)
#   warp-socks-v6 -> socks-IPv6-out   (detour socks-out, prefer_ipv6)
#   local-v4      -> vps-outbound-v4  (direct, prefer_ipv4)
#   local-v6      -> vps-outbound-v6  (direct, prefer_ipv6)
# A channel with no rule is "未分流"; clearing removes its rule instead of
# leaving a placeholder that would break config checks before WARP exists.
#
# Public functions (source this file, or run it as a CLI):
#   net_route_show / net_route_set <channel> <suffix|geosite> [--add] <v...>
#   net_route_clear <channel> [suffix|geosite]
#   net_ip_priority [prefer_ipv4|prefer_ipv6|ipv4_only|ipv6_only] [--force]
#   net_hopping_add|net_hopping_clear|net_hopping_list|net_hopping_apply
#   net_warp_register [--apply] / net_warp_apply / net_warp_show
#   net_warp_set_manual <privkey> <ipv6> <r1,r2,r3> [endpoint]
#   net_socks_start warp [port] / net_socks_start psiphon <CC> [port]
#   net_socks_stop / net_socks_status
#   net_unlock_check [--proxy <url>]
#
# Config edits are structural (jq), backed up to <config>.bak, validated
# with `sing-box check` when a binary is available, then the service is
# restarted. SBOX_NO_RESTART=1, SBOX_SKIP_CHECK=1 and SBOX_DRY_RUN=1
# (iptables / restart) exist for testing and boot-time re-apply.

sbox_net_state_dir() {
    printf '%s' "${SBOX_STATE_DIR:-/etc/sbox}"
}

sbox_net_server_config() {
    local state
    state="$(sbox_net_state_dir)"
    if [[ -n "${SBOX_SERVER_CONFIG:-}" && -f "$SBOX_SERVER_CONFIG" ]]; then
        printf '%s' "$SBOX_SERVER_CONFIG"
    elif [[ -f "$state/server.json" ]]; then
        printf '%s' "$state/server.json"
    elif [[ -f "$state/sb.json" ]]; then
        printf '%s' "$state/sb.json"
    elif [[ -n "${SBOX_SERVER_CONFIG:-}" ]]; then
        printf '%s' "$SBOX_SERVER_CONFIG"
    else
        printf '%s' "$state/server.json"
    fi
}

sbox_net_err() {
    printf '错误: %s\n' "$*" >&2
}

sbox_net_info() {
    printf '%s\n' "$*"
}

sbox_net_require() {
    local cmd
    for cmd in "$@"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            sbox_net_err "缺少依赖命令: $cmd"
            return 1
        fi
    done
}

sbox_net_ensure_state() {
    local state
    state="$(sbox_net_state_dir)"
    mkdir -p "$state" || return 1
    chmod 700 "$state" 2>/dev/null || true
}

sbox_net_read_file() {
    if [[ -f "$1" ]]; then
        tr -d '\r\n' <"$1"
    fi
}

sbox_net_write_secret() {
    local path="$1" tmp
    tmp="$(mktemp "$(dirname "$path")/.sbox-net.XXXXXX")" || return 1
    cat >"$tmp" || {
        rm -f "$tmp"
        return 1
    }
    chmod 600 "$tmp"
    mv -f "$tmp" "$path"
}

sbox_net_singbox_bin() {
    local state
    state="$(sbox_net_state_dir)"
    if [[ -n "${SBOX_SINGBOX_BIN:-}" ]]; then
        printf '%s' "$SBOX_SINGBOX_BIN"
    elif [[ -n "${SBOX_SING_BOX_BIN:-}" ]]; then
        printf '%s' "$SBOX_SING_BOX_BIN"
    elif [[ -x "$state/bin/sing-box" ]]; then
        printf '%s' "$state/bin/sing-box"
    elif [[ -x "$state/sing-box" ]]; then
        printf '%s' "$state/sing-box"
    elif command -v sing-box >/dev/null 2>&1; then
        command -v sing-box
    fi
}

sbox_net_restart_service() {
    if [[ "${SBOX_NO_RESTART:-0}" == "1" ]]; then
        return 0
    fi
    if [[ "${SBOX_DRY_RUN:-0}" == "1" ]]; then
        sbox_net_info "[dry-run] 重启 sing-box 服务"
        return 0
    fi
    if [[ -n "${SBOX_RESTART_CMD:-}" ]]; then
        bash -c "$SBOX_RESTART_CMD"
        return $?
    fi
    if declare -F sbox_restart_service >/dev/null 2>&1; then
        sbox_restart_service
        return $?
    fi
    if command -v systemctl >/dev/null 2>&1 &&
        systemctl cat sing-box >/dev/null 2>&1; then
        systemctl restart sing-box
        return $?
    fi
    if command -v rc-service >/dev/null 2>&1 &&
        [[ -f /etc/init.d/sing-box ]]; then
        rc-service sing-box restart
        return $?
    fi
    sbox_net_info "提示: 未找到 sing-box 服务，请手动重启使配置生效"
    return 0
}

# Persist network-layer additions where the protocol layer merges them back
# on regeneration; without this, proto_regenerate would drop routing.
sbox_net_sync_route_extra() {
    local config state
    config="$(sbox_net_server_config)"
    state="$(sbox_net_state_dir)"
    [[ -f "$config" ]] || return 0
    jq '{
        endpoints: (.endpoints // []),
        outbounds: [(.outbounds // [])[]
            | select(.tag != "direct" and .tag != "socks-out")],
        route_rules: [(.route.rules // [])[]
            | select(.action != "sniff")
            | select((.network // null) == null or .outbound != "direct")],
        dns: (.dns // {}),
        route_rule_set: (.route.rule_set // [])
    }' "$config" 2>/dev/null | sbox_net_write_secret "$state/route-extra.json"
}

# Apply a jq filter to the server config atomically with backup + check.
# Extra arguments are passed to jq before the filter.
sbox_net_edit_config() {
    local config tmp bin
    config="$(sbox_net_server_config)"
    sbox_net_require jq || return 1
    if [[ ! -f "$config" ]]; then
        sbox_net_err "服务端配置不存在: $config"
        return 1
    fi
    tmp="$(mktemp "$(dirname "$config")/.sbox-config.XXXXXX")" || return 1
    if ! jq "$@" "$config" >"$tmp"; then
        rm -f "$tmp"
        sbox_net_err "配置修改失败，原配置未变动"
        return 1
    fi
    if ! jq -e . "$tmp" >/dev/null 2>&1; then
        rm -f "$tmp"
        sbox_net_err "生成的配置不是有效 JSON，原配置未变动"
        return 1
    fi
    bin="$(sbox_net_singbox_bin)"
    if [[ -n "$bin" && "${SBOX_SKIP_CHECK:-0}" != "1" ]]; then
        if ! "$bin" check -c "$tmp" >/dev/null 2>&1; then
            rm -f "$tmp"
            sbox_net_err "sing-box check 未通过，原配置未变动 (可用 SBOX_SKIP_CHECK=1 跳过)"
            return 1
        fi
    fi
    cp "$config" "$config.bak" 2>/dev/null || true
    chmod 600 "$config.bak" 2>/dev/null || true
    chmod 600 "$tmp"
    mv -f "$tmp" "$config" || return 1
    sbox_net_sync_route_extra || true
    if ! sbox_net_restart_service; then
        sbox_net_err "配置已写入但服务重启失败，请查看日志 (备份: $config.bak)"
        return 1
    fi
    return 0
}

sbox_net_detect_ip() {
    local family="$1" ip=""
    if [[ "$family" == "4" && -n "${SBOX_IPV4:-}" ]]; then
        printf '%s' "$SBOX_IPV4"
        return 0
    fi
    if [[ "$family" == "6" && -n "${SBOX_IPV6:-}" ]]; then
        printf '%s' "$SBOX_IPV6"
        return 0
    fi
    if [[ "${SBOX_NO_NET:-0}" != "1" ]] && command -v curl >/dev/null 2>&1; then
        ip="$(curl -"$family" -fsS --max-time 5 https://icanhazip.com 2>/dev/null | tr -d '\r\n')"
    fi
    printf '%s' "$ip"
}

net_detect_ips() {
    local v4 v6
    v4="$(sbox_net_detect_ip 4)"
    v6="$(sbox_net_detect_ip 6)"
    printf 'IPv4: %s\n' "${v4:-无}"
    printf 'IPv6: %s\n' "${v6:-无}"
    if [[ -n "$v4" && "$v4" == 104.28.* ]]; then
        sbox_net_info "提示: IPv4 出口疑似 WARP"
    fi
    if [[ -n "$v6" && "$v6" == 2a09:* ]]; then
        sbox_net_info "提示: IPv6 出口疑似 WARP"
    fi
}

net_ip_priority() {
    local value="${1:-}" force=0 state config current
    if [[ "${2:-}" == "--force" || "$value" == "--force" ]]; then
        force=1
        if [[ "$value" == "--force" ]]; then
            value=""
        fi
    fi
    state="$(sbox_net_state_dir)"
    config="$(sbox_net_server_config)"
    if [[ -z "$value" ]]; then
        current="$(sbox_net_read_file "$state/ip_priority.txt")"
        if [[ -z "$current" && -f "$config" ]]; then
            current="$(jq -r '.dns.strategy // .outbounds[]? | select(.tag == "direct") | .domain_strategy // empty' "$config" 2>/dev/null | head -n 1)"
        fi
        printf '当前 IP 优先策略: %s\n' "${current:-未设置 (默认)}"
        net_detect_ips
        return 0
    fi
    case "$value" in
    prefer_ipv4 | ipv4_only)
        if [[ "$force" == "0" && -z "$(sbox_net_detect_ip 4)" ]]; then
            sbox_net_err "本机无可用 IPv4，不能设置 $value (确认无误可用 --force)"
            return 1
        fi
        ;;
    prefer_ipv6 | ipv6_only)
        if [[ "$force" == "0" && -z "$(sbox_net_detect_ip 6)" ]]; then
            sbox_net_err "本机无可用 IPv6，不能设置 $value (确认无误可用 --force)"
            return 1
        fi
        ;;
    *)
        sbox_net_err "策略只能是 prefer_ipv4 / prefer_ipv6 / ipv4_only / ipv6_only"
        return 1
        ;;
    esac
    sbox_net_ensure_state || return 1
    # Modern kernels take the strategy from dns / resolve rules; the legacy
    # outbound domain_strategy field is only written for 1.10-era configs.
    # shellcheck disable=SC2016 # jq variables, not shell
    sbox_net_edit_config \
        --arg strategy "$value" \
        --argjson legacy "${SBOX_LEGACY_DOMAIN_STRATEGY:-0}" \
        '
        .dns = ((.dns // {}) + {strategy: $strategy})
        | .route.rules = [(.route.rules // [])[]
            | if .action == "resolve" then .strategy = $strategy else . end]
        | if $legacy == 1 then
            .outbounds = [(.outbounds // [])[]
                | if .tag == "direct" then .domain_strategy = $strategy else . end]
          else . end
        ' || return 1
    printf '%s\n' "$value" | sbox_net_write_secret "$state/ip_priority.txt" || return 1
    local label
    case "$value" in
    prefer_ipv4) label="IPv4 优先" ;;
    prefer_ipv6) label="IPv6 优先" ;;
    ipv4_only) label="仅 IPv4" ;;
    ipv6_only) label="仅 IPv6" ;;
    esac
    sbox_net_info "IP 优先策略已设置为: $label ($value)"
}

sbox_net_channels() {
    printf '%s\n' warp-wg-v4 warp-wg-v6 warp-socks-v4 warp-socks-v6 local-v4 local-v6
}

sbox_net_channel_label() {
    case "$1" in
    warp-wg-v4) printf 'WARP-WireGuard IPv4' ;;
    warp-wg-v6) printf 'WARP-WireGuard IPv6' ;;
    warp-socks-v4) printf 'WARP-Socks5 IPv4' ;;
    warp-socks-v6) printf 'WARP-Socks5 IPv6' ;;
    local-v4) printf 'VPS 本地 IPv4' ;;
    local-v6) printf 'VPS 本地 IPv6' ;;
    *) printf '%s' "$1" ;;
    esac
}

sbox_net_channel_outbound() {
    case "$1" in
    warp-wg-v4) printf 'warp-IPv4-out' ;;
    warp-wg-v6) printf 'warp-IPv6-out' ;;
    warp-socks-v4) printf 'socks-IPv4-out' ;;
    warp-socks-v6) printf 'socks-IPv6-out' ;;
    local-v4) printf 'vps-outbound-v4' ;;
    local-v6) printf 'vps-outbound-v6' ;;
    *) return 1 ;;
    esac
}

sbox_net_channel_strategy() {
    case "$1" in
    *-v4) printf 'prefer_ipv4' ;;
    *-v6) printf 'prefer_ipv6' ;;
    *) return 1 ;;
    esac
}

sbox_net_channel_detour() {
    local config
    config="$(sbox_net_server_config)"
    case "$1" in
    warp-wg-*)
        if [[ -f "$config" ]] &&
            jq -e '.outbounds[]? | select(.tag == "wireguard-out")' "$config" >/dev/null 2>&1 &&
            ! jq -e '.endpoints[]? | select(.tag == "warp-out")' "$config" >/dev/null 2>&1; then
            printf 'wireguard-out'
        else
            printf 'warp-out'
        fi
        ;;
    warp-socks-*) printf 'socks-out' ;;
    local-*) printf '' ;;
    *) return 1 ;;
    esac
}

sbox_net_socks_port() {
    local state port
    state="$(sbox_net_state_dir)"
    port="$(awk 'NR == 1 {print $3}' "$state/sbwpph.log" 2>/dev/null | awk -F: '{print $NF}')"
    if [[ ! "$port" =~ ^[0-9]+$ ]] || ((10#$port < 1 || 10#$port > 65535)); then
        port=40000
    else
        port=$((10#$port))
    fi
    printf '%s' "$port"
}

sbox_net_valid_domain() {
    [[ "$1" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]]
}

sbox_net_valid_geosite() {
    [[ "$1" =~ ^[a-z0-9][a-z0-9!_-]*$ ]]
}

# Values already routed through other channels, one per line, prefixed by
# mode so suffix and geosite namespaces stay separate.
sbox_net_routed_values() {
    local except_tag="$1" config
    config="$(sbox_net_server_config)"
    jq -r --arg except "$except_tag" '
        .route.rules[]?
        | select(.outbound != null and .outbound != $except)
        | ((.domain_suffix // [])[] | "suffix:" + .),
          ((.geosite // [])[] | "geosite:" + .),
          ((.rule_set // [])[] | select(startswith("geosite-"))
              | "geosite:" + ltrimstr("geosite-"))
    ' "$config" 2>/dev/null
}

net_route_set() {
    local channel="${1:-}" mode="${2:-}" add=0
    if [[ $# -ge 2 ]]; then
        shift 2
    else
        shift $#
    fi
    if [[ "${1:-}" == "--add" ]]; then
        add=1
        shift
    fi
    local tag strategy detour config
    tag="$(sbox_net_channel_outbound "$channel")" || {
        sbox_net_err "通道只能是: $(sbox_net_channels | tr '\n' ' ')"
        return 1
    }
    strategy="$(sbox_net_channel_strategy "$channel")"
    detour="$(sbox_net_channel_detour "$channel")"
    config="$(sbox_net_server_config)"
    if [[ "$mode" != "suffix" && "$mode" != "geosite" ]]; then
        sbox_net_err "分流方式只能是 suffix (后缀域名) 或 geosite"
        return 1
    fi
    if [[ $# -eq 0 ]]; then
        sbox_net_err "请提供至少一个域名或 geosite 名称 (清空请用 route clear)"
        return 1
    fi
    if [[ ! -f "$config" ]]; then
        sbox_net_err "服务端配置不存在: $config"
        return 1
    fi
    local -a values=()
    local raw value existing
    for raw in "$@"; do
        value="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]')"
        value="${value#\*.}"
        value="${value%.}"
        if [[ "$mode" == "suffix" ]] && ! sbox_net_valid_domain "$value"; then
            sbox_net_err "域名格式无效: $raw (只填域名，如 google.com)"
            return 1
        fi
        if [[ "$mode" == "geosite" ]] && ! sbox_net_valid_geosite "$value"; then
            sbox_net_err "geosite 名称无效: $raw (如 netflix、openai、geolocation-!cn)"
            return 1
        fi
        values+=("$value")
    done
    # The same domain must not be routed through two channels.
    existing="$(sbox_net_routed_values "$tag")"
    for value in "${values[@]}"; do
        if printf '%s\n' "$existing" | grep -qx "$mode:$value"; then
            sbox_net_err "$value 已在其它通道分流，不可重复设置"
            return 1
        fi
    done
    if [[ "$channel" == warp-wg-* ]]; then
        if ! jq -e '(.endpoints[]? | select(.tag == "warp-out")) or
                    (.outbounds[]? | select(.tag == "wireguard-out"))' \
            "$config" >/dev/null 2>&1; then
            if [[ -n "$(sbox_net_singbox_bin)" && "${SBOX_SKIP_CHECK:-0}" != "1" ]]; then
                sbox_net_err "WARP-WireGuard 尚未注册，请先执行 warp register --apply"
                return 1
            fi
            sbox_net_info "提示: WARP-WireGuard 尚未注册，分流规则将在注册后生效"
        fi
    fi
    local values_json channel_tags_json geosite_mode socks_port
    values_json="$(printf '%s\n' "${values[@]}" | jq -R . | jq -sc 'unique')"
    channel_tags_json="$(sbox_net_channels | while IFS= read -r c; do
        sbox_net_channel_outbound "$c"
        printf '\n'
    done | jq -R . | jq -sc .)"
    geosite_mode="${SBOX_GEOSITE_MODE:-rule_set}"
    socks_port="$(sbox_net_socks_port)"
    # shellcheck disable=SC2016 # jq variables, not shell
    sbox_net_edit_config \
        --arg tag "$tag" \
        --arg strategy "$strategy" \
        --arg detour "$detour" \
        --arg mode "$mode" \
        --argjson values "$values_json" \
        --argjson add "$add" \
        --argjson channel_tags "$channel_tags_json" \
        --arg geosite_mode "$geosite_mode" \
        --argjson socks_port "$socks_port" \
        --argjson legacy "${SBOX_LEGACY_DOMAIN_STRATEGY:-0}" \
        '
        def merge_values($old):
            if $add == 1 then (($old // []) + $values | unique)
            else $values end;
        def channel_order($t): ($channel_tags | index($t)) // 99;
        # Ensure the socks outbound the socks channels detour through.
        (if ($detour == "socks-out")
            and ([.outbounds[]? | select(.tag == "socks-out")] | length == 0)
         then .outbounds += [{
             type: "socks", tag: "socks-out",
             server: "127.0.0.1", server_port: $socks_port
         }]
         else . end)
        # Modern kernels express the family preference through
        # domain_resolver; ensure a DNS server exists to reference.
        | (if $legacy != 1 and ((.dns.servers // []) | length) == 0
           then .dns = ((.dns // {}) + {
               servers: [{type: "udp", tag: "dns-direct", server: "223.5.5.5"}],
               final: (.dns.final // "dns-direct")
           })
           else . end)
        | ((.dns.servers // [{}])[0].tag // "dns-direct") as $dns_tag
        # Ensure this channel outbound exists with the right detour/strategy.
        | (if ([.outbounds[]? | select(.tag == $tag)] | length) == 0
           then .outbounds += [({
               type: "direct", tag: $tag
           }
           + (if $legacy == 1 then {domain_strategy: $strategy}
              else {domain_resolver: {server: $dns_tag, strategy: $strategy}} end)
           + (if $detour != "" then {detour: $detour} else {} end))]
           else .outbounds |= map(
               if .tag == $tag
               then (if $legacy == 1
                     then .domain_strategy = $strategy | del(.domain_resolver)
                     else .domain_resolver = {server: $dns_tag, strategy: $strategy}
                          | del(.domain_strategy) end)
                    | (if $detour != "" then .detour = $detour
                       else del(.detour) end)
               else . end)
           end)
        # Geosite rule-sets are remote .srs files on modern kernels.
        | (if $mode == "geosite" and $geosite_mode == "rule_set"
           then ((.route.rule_set // []) as $existing_sets
               | .route.rule_set = (
               $existing_sets
               + [$values[] | select(
                     . as $v
                     | [$existing_sets[].tag]
                       | index("geosite-" + $v) | not)
                  | {
                      type: "remote",
                      tag: ("geosite-" + .),
                      format: "binary",
                      url: ("https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geosite/" + . + ".srs"),
                      download_detour: "direct"
                  }]
           ))
           else . end)
        # Update the existing channel rule or insert one in channel order,
        # ahead of the catch-all rule.
        | (.route.rules // []) as $rules
        | ([$rules | to_entries[]
            | select(.value.outbound == $tag
                     and (.value | has("domain_suffix")
                          or has("geosite") or has("rule_set")))]
           | first // null) as $existing
        | if $existing != null then
            .route.rules[$existing.key] |= (
                if $mode == "suffix" then
                    .domain_suffix = merge_values(.domain_suffix)
                elif $geosite_mode == "geosite" then
                    .geosite = merge_values(.geosite) | del(.rule_set)
                else
                    .rule_set = (
                        merge_values(
                            [(.rule_set // [])[]
                             | select(startswith("geosite-"))
                             | ltrimstr("geosite-")]
                        ) | map("geosite-" + .)
                    ) | del(.geosite)
                end
            )
          else
            (
                {outbound: $tag}
                + (if $mode == "suffix" then {domain_suffix: $values}
                   elif $geosite_mode == "geosite" then {geosite: $values}
                   else {rule_set: [$values[] | "geosite-" + .]} end)
            ) as $rule
            | ([$rules | to_entries[]
                | select(.value.outbound != null
                         and (channel_order(.value.outbound)
                              > channel_order($tag))
                         and (.value | has("domain_suffix")
                              or has("geosite") or has("rule_set")))
                | .key] | first) as $before_channel
            | ([$rules | to_entries[]
                | select(.value | has("network")) | .key] | first) as $catchall
            | (($before_channel // $catchall // ($rules | length))) as $pos
            | .route.rules = ($rules[0:$pos] + [$rule] + $rules[$pos:])
          end
        ' || return 1
    sbox_net_info "$(sbox_net_channel_label "$channel") 分流已设置 ($mode): ${values[*]}"
    if [[ "$channel" == warp-socks-* ]]; then
        sbox_net_info "提示: Socks5 通道需先启动 WARP-plus-Socks5/Psiphon，否则该分流相当于黑名单"
    fi
}

net_route_clear() {
    local channel="${1:-}" mode="${2:-all}" tag config
    tag="$(sbox_net_channel_outbound "$channel")" || {
        sbox_net_err "通道只能是: $(sbox_net_channels | tr '\n' ' ')"
        return 1
    }
    case "$mode" in
    suffix | geosite | all) ;;
    *)
        sbox_net_err "清空方式只能是 suffix / geosite / all"
        return 1
        ;;
    esac
    config="$(sbox_net_server_config)"
    if [[ ! -f "$config" ]]; then
        sbox_net_err "服务端配置不存在: $config"
        return 1
    fi
    # shellcheck disable=SC2016 # jq variables, not shell
    sbox_net_edit_config \
        --arg tag "$tag" \
        --arg mode "$mode" \
        '
        .route.rules = [
            (.route.rules // [])[]
            | if .outbound == $tag
                 and (has("domain_suffix") or has("geosite") or has("rule_set"))
              then (
                  (if $mode == "suffix" or $mode == "all"
                   then del(.domain_suffix) else . end)
                  | (if $mode == "geosite" or $mode == "all"
                     then del(.geosite)
                          | .rule_set = [(.rule_set // [])[]
                                         | select(startswith("geosite-") | not)]
                          | (if (.rule_set | length) == 0
                             then del(.rule_set) else . end)
                     else . end)
              )
              else . end
            | select(
                (.outbound != $tag)
                or (has("domain_suffix") or has("geosite") or has("rule_set"))
                or (has("network") or has("action"))
              )
        ]
        # Drop geosite rule-set definitions no rule references any more.
        | ([.route.rules[]? | (.rule_set // [])[]] | unique) as $used
        | (if .route.rule_set then
             .route.rule_set = [.route.rule_set[]
                 | select((.tag | startswith("geosite-") | not)
                          or (.tag as $t | $used | index($t)))]
             | (if (.route.rule_set | length) == 0
                then del(.route.rule_set) else . end)
           else . end)
        ' || return 1
    sbox_net_info "$(sbox_net_channel_label "$channel") 分流已清空 ($mode)"
}

net_route_show() {
    local config channel tag suffix geosite
    config="$(sbox_net_server_config)"
    if [[ ! -f "$config" ]]; then
        sbox_net_err "服务端配置不存在: $config"
        return 1
    fi
    sbox_net_require jq || return 1
    sbox_net_info "三通道域名分流 (后缀域名空格分隔，如 google.com googleapis.com; geosite 如 netflix、openai)"
    sbox_net_info "同一域名/geosite 不可重复分流; 通道无网络时该分流即黑名单"
    local index=0
    while IFS= read -r channel; do
        index=$((index + 1))
        tag="$(sbox_net_channel_outbound "$channel")"
        suffix="$(jq -r --arg tag "$tag" '
            [.route.rules[]? | select(.outbound == $tag)
             | (.domain_suffix // [])[]] | join(" ")' "$config")"
        geosite="$(jq -r --arg tag "$tag" '
            [.route.rules[]? | select(.outbound == $tag)
             | ((.geosite // [])[]),
               ((.rule_set // [])[] | select(startswith("geosite-"))
                   | ltrimstr("geosite-"))] | join(" ")' "$config")"
        if [[ -z "$suffix" && -z "$geosite" ]]; then
            printf '%d. %s (%s): 未分流\n' "$index" \
                "$(sbox_net_channel_label "$channel")" "$channel"
        else
            printf '%d. %s (%s): 已分流' "$index" \
                "$(sbox_net_channel_label "$channel")" "$channel"
            if [[ -n "$suffix" ]]; then
                printf ' 后缀[%s]' "$suffix"
            fi
            if [[ -n "$geosite" ]]; then
                printf ' geosite[%s]' "$geosite"
            fi
            printf '\n'
        fi
    done < <(sbox_net_channels)
    local v4 v6
    v4="$(sbox_net_detect_ip 4)"
    v6="$(sbox_net_detect_ip 6)"
    printf '本地 IPv4: %s\n本地 IPv6: %s\n' "${v4:-无 (本地 IPv4 通道为黑名单模式)}" \
        "${v6:-无 (本地 IPv6 通道为黑名单模式)}"
    printf 'Socks5 端口: %s (启动状态见 socks status)\n' "$(sbox_net_socks_port)"
}

sbox_net_hopping_file() {
    printf '%s/hopping-%s.txt' "$(sbox_net_state_dir)" "$1"
}

sbox_net_main_port() {
    local proto="$1" config type
    config="$(sbox_net_server_config)"
    case "$proto" in
    hy2) type="hysteria2" ;;
    tuic) type="tuic" ;;
    *) return 1 ;;
    esac
    jq -r --arg type "$type" \
        'first(.inbounds[]? | select(.type == $type) | .listen_port) // empty' \
        "$config" 2>/dev/null
}

sbox_net_iptables() {
    local bin="$1"
    shift
    if [[ "${SBOX_DRY_RUN:-0}" == "1" ]]; then
        printf '[dry-run] %s %s\n' "$bin" "$*"
        return 0
    fi
    "$bin" "$@"
}

sbox_net_hopping_rule() {
    local action="$1" proto="$2" entry="$3" main_port="$4" bin
    for bin in iptables ip6tables; do
        if [[ "${SBOX_DRY_RUN:-0}" != "1" ]] && ! command -v "$bin" >/dev/null 2>&1; then
            continue
        fi
        case "$action" in
        add)
            if sbox_net_iptables "$bin" -t nat -C PREROUTING -p udp \
                --dport "$entry" -j DNAT --to-destination ":$main_port" \
                2>/dev/null; then
                continue
            fi
            if ! sbox_net_iptables "$bin" -t nat -A PREROUTING -p udp \
                --dport "$entry" -m comment --comment "sbox-hopping-$proto" \
                -j DNAT --to-destination ":$main_port" 2>/dev/null; then
                sbox_net_iptables "$bin" -t nat -A PREROUTING -p udp \
                    --dport "$entry" -j DNAT \
                    --to-destination ":$main_port" || return 1
            fi
            ;;
        delete)
            local tries=0
            while [[ "$tries" -lt 10 ]] &&
                sbox_net_iptables "$bin" -t nat -C PREROUTING -p udp \
                    --dport "$entry" -j DNAT \
                    --to-destination ":$main_port" 2>/dev/null; do
                sbox_net_iptables "$bin" -t nat -D PREROUTING -p udp \
                    --dport "$entry" -j DNAT \
                    --to-destination ":$main_port" || break
                tries=$((tries + 1))
                if [[ "${SBOX_DRY_RUN:-0}" == "1" ]]; then
                    break
                fi
            done
            ;;
        esac
    done
    return 0
}

sbox_net_hopping_persist() {
    if [[ "${SBOX_DRY_RUN:-0}" == "1" ]]; then
        return 0
    fi
    if command -v netfilter-persistent >/dev/null 2>&1; then
        netfilter-persistent save >/dev/null 2>&1 || true
    fi
    if command -v service >/dev/null 2>&1; then
        service iptables save >/dev/null 2>&1 || true
    fi
    return 0
}

sbox_net_refresh_subscription() {
    if [[ "${SBOX_NO_SUB_REFRESH:-0}" == "1" ]]; then
        return 0
    fi
    local script_dir sub_script
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
    sub_script="$script_dir/../subscription/subscription.sh"
    if [[ -f "$sub_script" && -f "$(sbox_net_server_config)" ]]; then
        if ! bash "$sub_script" refresh >/dev/null 2>&1; then
            sbox_net_info "提示: 订阅刷新失败，请手动刷新节点使端口跳跃生效"
        fi
    fi
    return 0
}

net_hopping_add() {
    local proto="${1:-}" entry="${2:-}" main_port file low high config port
    case "$proto" in
    hy2 | tuic) ;;
    *)
        sbox_net_err "端口跳跃只支持 hy2 / tuic"
        return 1
        ;;
    esac
    if [[ "$entry" =~ ^([0-9]+):([0-9]+)$ ]]; then
        low="${BASH_REMATCH[1]}"
        high="${BASH_REMATCH[2]}"
    elif [[ "$entry" =~ ^[0-9]+$ ]]; then
        low="$entry"
        high="$entry"
    else
        sbox_net_err "格式应为单端口或范围 小:大，如 20000:21000"
        return 1
    fi
    if ((10#$low < 1000 || 10#$high > 65535 || 10#$low > 10#$high)); then
        sbox_net_err "端口范围须在 1000-65535 且小端口小于大端口"
        return 1
    fi
    if ((10#$low == 10#$high)); then
        entry="$low"
    else
        entry="$low:$high"
    fi
    config="$(sbox_net_server_config)"
    if [[ ! -f "$config" ]]; then
        sbox_net_err "服务端配置不存在: $config"
        return 1
    fi
    main_port="$(sbox_net_main_port "$proto")"
    if [[ -z "$main_port" ]]; then
        sbox_net_err "配置中找不到 $proto 主端口"
        return 1
    fi
    # A hopping range must not swallow any protocol main port.
    while IFS= read -r port; do
        if [[ "$port" =~ ^[0-9]+$ ]] &&
            ((10#$port >= 10#$low && 10#$port <= 10#$high)); then
            sbox_net_err "范围 $entry 覆盖了协议主端口 $port，已拒绝"
            return 1
        fi
    done < <(jq -r '.inbounds[]?.listen_port // empty' "$config")
    file="$(sbox_net_hopping_file "$proto")"
    sbox_net_ensure_state || return 1
    touch "$file"
    chmod 600 "$file"
    local existing elow ehigh
    while IFS= read -r existing; do
        [[ -n "$existing" ]] || continue
        if [[ "$existing" == "$entry" ]]; then
            sbox_net_info "$proto 端口跳跃 $entry 已存在"
            return 0
        fi
        elow="${existing%%:*}"
        ehigh="${existing##*:}"
        if ((10#$low <= 10#$ehigh && 10#$elow <= 10#$high)); then
            sbox_net_err "范围 $entry 与已有 $existing 重叠，已拒绝"
            return 1
        fi
    done <"$file"
    if [[ "${SBOX_DRY_RUN:-0}" != "1" && "$EUID" -ne 0 ]]; then
        sbox_net_err "添加 DNAT 规则需要 root 权限"
        return 1
    fi
    sbox_net_hopping_rule add "$proto" "$entry" "$main_port" || {
        sbox_net_err "DNAT 规则添加失败"
        return 1
    }
    printf '%s\n' "$entry" >>"$file"
    sbox_net_hopping_persist
    sbox_net_refresh_subscription
    if [[ "$proto" == "hy2" ]]; then
        sbox_net_info "Hy2 端口跳跃已添加: $entry -> $main_port (客户端 mport/server_ports 已刷新)"
    else
        sbox_net_info "TUIC 多端口复用已添加: $entry -> $main_port (客户端连接任一转发端口)"
    fi
}

net_hopping_list() {
    local proto="${1:-}" file main_port
    local -a protos=()
    if [[ -n "$proto" ]]; then
        protos=("$proto")
    else
        protos=(hy2 tuic)
    fi
    for proto in "${protos[@]}"; do
        file="$(sbox_net_hopping_file "$proto")"
        main_port="$(sbox_net_main_port "$proto")"
        if [[ -s "$file" ]]; then
            printf '%s 主端口 %s，转发: %s\n' "$proto" "${main_port:-?}" \
                "$(paste -sd, "$file")"
        else
            printf '%s 主端口 %s，转发: 未添加\n' "$proto" "${main_port:-?}"
        fi
    done
}

net_hopping_clear() {
    local proto="${1:-}" file main_port entry
    case "$proto" in
    hy2 | tuic) ;;
    *)
        sbox_net_err "端口跳跃只支持 hy2 / tuic"
        return 1
        ;;
    esac
    file="$(sbox_net_hopping_file "$proto")"
    main_port="$(sbox_net_main_port "$proto")"
    if [[ ! -s "$file" ]]; then
        sbox_net_info "$proto 未设置端口跳跃"
        return 0
    fi
    if [[ "${SBOX_DRY_RUN:-0}" != "1" && "$EUID" -ne 0 ]]; then
        sbox_net_err "删除 DNAT 规则需要 root 权限"
        return 1
    fi
    while IFS= read -r entry; do
        [[ -n "$entry" ]] || continue
        sbox_net_hopping_rule delete "$proto" "$entry" "$main_port"
    done <"$file"
    : >"$file"
    chmod 600 "$file"
    sbox_net_hopping_persist
    sbox_net_refresh_subscription
    sbox_net_info "$proto 端口跳跃已全部删除"
}

# Re-apply saved hopping rules, e.g. from a boot hook.
net_hopping_apply() {
    local proto file main_port entry
    for proto in hy2 tuic; do
        file="$(sbox_net_hopping_file "$proto")"
        main_port="$(sbox_net_main_port "$proto")"
        [[ -s "$file" && -n "$main_port" ]] || continue
        while IFS= read -r entry; do
            [[ -n "$entry" ]] || continue
            sbox_net_hopping_rule add "$proto" "$entry" "$main_port" || return 1
        done <"$file"
    done
    sbox_net_info "端口跳跃规则已重新应用"
}

sbox_net_warp_account_file() {
    printf '%s/warp-account.json' "$(sbox_net_state_dir)"
}

sbox_net_warp_save_account() {
    local private_key="$1" address_v6="$2" reserved="$3" peer_key="$4" endpoint="$5"
    local file reserved_json
    file="$(sbox_net_warp_account_file)"
    sbox_net_ensure_state || return 1
    reserved_json="$(printf '%s' "$reserved" | jq -R 'split(",") | map(tonumber)')"
    jq -n \
        --arg private_key "$private_key" \
        --arg address_v6 "$address_v6" \
        --argjson reserved "$reserved_json" \
        --arg peer_public_key "$peer_key" \
        --arg endpoint "$endpoint" \
        '{
            private_key: $private_key,
            address_v4: "172.16.0.2/32",
            address_v6: $address_v6,
            reserved: $reserved,
            peer_public_key: $peer_public_key,
            endpoint: $endpoint
        }' | sbox_net_write_secret "$file"
}

sbox_net_valid_reserved() {
    [[ "$1" =~ ^([0-9]{1,3}),([0-9]{1,3}),([0-9]{1,3})$ ]] &&
        ((10#${BASH_REMATCH[1]} <= 255 && 10#${BASH_REMATCH[2]} <= 255 && 10#${BASH_REMATCH[3]} <= 255))
}

net_warp_register() {
    local apply=0
    if [[ "${1:-}" == "--apply" ]]; then
        apply=1
    fi
    sbox_net_require curl jq openssl || return 1
    local key_file private_key public_key tos response
    key_file="$(mktemp)" || return 1
    chmod 600 "$key_file"
    if ! openssl genpkey -algorithm X25519 -out "$key_file" >/dev/null 2>&1; then
        rm -f "$key_file"
        sbox_net_err "X25519 密钥生成失败"
        return 1
    fi
    # Raw WireGuard keys are the last 32 bytes of the DER encodings.
    private_key="$(openssl pkey -in "$key_file" -outform DER 2>/dev/null |
        tail -c 32 | base64 | tr -d '\n')"
    public_key="$(openssl pkey -in "$key_file" -pubout -outform DER 2>/dev/null |
        tail -c 32 | base64 | tr -d '\n')"
    rm -f "$key_file"
    if [[ -z "$private_key" || -z "$public_key" ]]; then
        sbox_net_err "X25519 密钥提取失败"
        return 1
    fi
    tos="$(date -u '+%Y-%m-%dT%H:%M:%S.000Z')"
    response="$(curl -fsS --connect-timeout 3 --max-time 10 \
        -X POST 'https://api.cloudflareclient.com/v0a2158/reg' \
        -H 'CF-Client-Version: a-7.21-0721' \
        -H 'Content-Type: application/json' \
        --data "$(jq -cn --arg key "$public_key" --arg tos "$tos" \
            '{key: $key, install_id: "", fcm_token: "", tos: $tos,
              model: "PC", serial_number: "", locale: "en_US"}')" \
        2>/dev/null)"
    if [[ -z "$response" ]] ||
        ! printf '%s' "$response" | jq -e '.config.interface.addresses.v6' >/dev/null 2>&1; then
        # No shared fallback account: a hard-coded private key would make
        # every install share one identity.
        sbox_net_err "WARP 账户注册失败，请检查网络后重试 (未使用任何共享兜底账户)"
        return 1
    fi
    local address_v6 client_id reserved peer_key endpoint_host endpoint
    address_v6="$(printf '%s' "$response" | jq -r '.config.interface.addresses.v6')"
    client_id="$(printf '%s' "$response" | jq -r '.config.client_id // ""')"
    peer_key="$(printf '%s' "$response" | jq -r '.config.peers[0].public_key // ""')"
    endpoint_host="$(printf '%s' "$response" | jq -r '.config.peers[0].endpoint.host // ""')"
    reserved="$(printf '%s' "$client_id" | base64 -d 2>/dev/null |
        od -An -tu1 | tr -s ' ' | sed 's/^ //; s/ /,/g; s/,$//')"
    if [[ -z "$reserved" ]]; then
        reserved="0,0,0"
    fi
    if [[ "$address_v6" != */* ]]; then
        address_v6="$address_v6/128"
    fi
    endpoint="${SBOX_WARP_ENDPOINT:-162.159.192.1:2408}"
    if [[ -z "${SBOX_WARP_ENDPOINT:-}" && -z "$(sbox_net_detect_ip 4)" &&
    -n "$(sbox_net_detect_ip 6)" ]]; then
        endpoint="[2606:4700:d0::a29f:c001]:2408"
    fi
    sbox_net_warp_save_account "$private_key" "$address_v6" "$reserved" \
        "$peer_key" "$endpoint" || return 1
    sbox_net_info "WARP-WireGuard 账户注册成功"
    printf 'IPv6 地址: %s\nreserved: %s\n对端: %s (注册接口返回 %s)\n私钥已保存到 %s (权限 600)\n' \
        "$address_v6" "$reserved" "$endpoint" "${endpoint_host:-未知}" \
        "$(sbox_net_warp_account_file)"
    if [[ "$apply" == "1" ]]; then
        net_warp_apply
    else
        sbox_net_info "执行 warp apply 将账户写入服务端配置"
    fi
}

net_warp_set_manual() {
    local private_key="${1:-}" address_v6="${2:-}" reserved="${3:-0,0,0}"
    local endpoint="${4:-162.159.192.1:2408}" peer_key key_len
    if [[ -z "$private_key" || -z "$address_v6" ]]; then
        sbox_net_err "用法: warp set-manual <私钥> <IPv6> [reserved] [对端]"
        return 1
    fi
    key_len="$(printf '%s' "$private_key" | base64 -d 2>/dev/null | wc -c)"
    if [[ "$key_len" -ne 32 ]]; then
        sbox_net_err "私钥应为 32 字节的 base64 WireGuard 密钥"
        return 1
    fi
    if [[ "$address_v6" != *:* ]]; then
        sbox_net_err "IPv6 地址格式无效: $address_v6"
        return 1
    fi
    if [[ "$address_v6" != */* ]]; then
        address_v6="$address_v6/128"
    fi
    if ! sbox_net_valid_reserved "$reserved"; then
        sbox_net_err "reserved 应为 数字,数字,数字 (各 0-255)，回车默认 0,0,0"
        return 1
    fi
    peer_key="${SBOX_WARP_PEER_KEY:-bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=}"
    sbox_net_warp_save_account "$private_key" "$address_v6" "$reserved" \
        "$peer_key" "$endpoint" || return 1
    sbox_net_info "WARP 账户已保存，执行 warp apply 写入配置"
}

net_warp_apply() {
    local file config
    file="$(sbox_net_warp_account_file)"
    config="$(sbox_net_server_config)"
    if [[ ! -f "$file" ]]; then
        sbox_net_err "尚无 WARP 账户，请先 warp register 或 warp set-manual"
        return 1
    fi
    if [[ ! -f "$config" ]]; then
        sbox_net_err "服务端配置不存在: $config"
        return 1
    fi
    local private_key address_v4 address_v6 reserved_json peer_key endpoint
    private_key="$(jq -r .private_key "$file")"
    address_v4="$(jq -r '.address_v4 // "172.16.0.2/32"' "$file")"
    address_v6="$(jq -r .address_v6 "$file")"
    reserved_json="$(jq -c .reserved "$file")"
    peer_key="$(jq -r .peer_public_key "$file")"
    endpoint="$(jq -r '.endpoint // "162.159.192.1:2408"' "$file")"
    local endpoint_host endpoint_port
    if [[ "$endpoint" =~ ^\[([0-9A-Fa-f:]+)\]:([0-9]+)$ ]]; then
        endpoint_host="${BASH_REMATCH[1]}"
        endpoint_port="${BASH_REMATCH[2]}"
    else
        endpoint_host="${endpoint%:*}"
        endpoint_port="${endpoint##*:}"
    fi
    if [[ ! "$endpoint_port" =~ ^[0-9]+$ ]]; then
        endpoint_port=2408
    fi
    # shellcheck disable=SC2016 # jq variables, not shell
    sbox_net_edit_config \
        --arg private_key "$private_key" \
        --arg address_v4 "$address_v4" \
        --arg address_v6 "$address_v6" \
        --argjson reserved "$reserved_json" \
        --arg peer_key "$peer_key" \
        --arg endpoint_host "$endpoint_host" \
        --argjson endpoint_port "$endpoint_port" \
        '
        if ((.endpoints // []) | length) > 0
           or ([.outbounds[]? | select(.tag == "wireguard-out")] | length) == 0
        then
            .endpoints = (
                [(.endpoints // [])[] | select(.tag != "warp-out")]
                + [{
                    type: "wireguard",
                    tag: "warp-out",
                    address: [$address_v4, $address_v6],
                    private_key: $private_key,
                    peers: [{
                        address: $endpoint_host,
                        port: $endpoint_port,
                        public_key: $peer_key,
                        allowed_ips: ["0.0.0.0/0", "::/0"],
                        reserved: $reserved
                    }]
                }]
            )
        else
            .outbounds |= map(
                if .tag == "wireguard-out" then
                    .server = $endpoint_host
                    | .server_port = $endpoint_port
                    | .local_address = [$address_v4, $address_v6]
                    | .private_key = $private_key
                    | .peer_public_key = $peer_key
                    | .reserved = $reserved
                else . end
            )
        end
        ' || return 1
    sbox_net_info "WARP-WireGuard 账户已写入配置 (对端 $endpoint)"
}

net_warp_show() {
    local file config show_secret=0
    if [[ "${1:-}" == "--show-secret" ]]; then
        show_secret=1
    fi
    file="$(sbox_net_warp_account_file)"
    config="$(sbox_net_server_config)"
    if [[ -f "$file" ]]; then
        local private_key
        private_key="$(jq -r .private_key "$file")"
        if [[ "$show_secret" == "1" ]]; then
            printf '私钥: %s\n' "$private_key"
        else
            printf '私钥: %s... (已保存，--show-secret 查看)\n' "${private_key:0:8}"
        fi
        printf 'IPv4 地址: %s\nIPv6 地址: %s\nreserved: %s\n对端: %s\n' \
            "$(jq -r '.address_v4 // "172.16.0.2/32"' "$file")" \
            "$(jq -r .address_v6 "$file")" \
            "$(jq -r '.reserved | join(",")' "$file")" \
            "$(jq -r '.endpoint // "162.159.192.1:2408"' "$file")"
    elif [[ -f "$config" ]] &&
        jq -e '.endpoints[]? | select(.tag == "warp-out")' "$config" >/dev/null 2>&1; then
        jq -r '.endpoints[] | select(.tag == "warp-out")
            | "IPv6 地址: \(.address[1] // "")\nreserved: \(.peers[0].reserved // [0,0,0] | join(","))\n对端: \(.peers[0].address):\(.peers[0].port)"' \
            "$config"
    else
        sbox_net_info "WARP-WireGuard 账户未设置"
        return 1
    fi
}

sbox_net_psiphon_countries() {
    printf '%s' "AT AU BE BG CA CH CZ DE DK EE ES FI FR GB HR HU IE IN IT JP LT LV NL NO PL PT RO RS SE SG SK US"
}

sbox_net_socks_binary() {
    printf '%s/sbwpph' "$(sbox_net_state_dir)"
}

sbox_net_socks_ensure_binary() {
    local binary state arch url tmp
    binary="$(sbox_net_socks_binary)"
    state="$(sbox_net_state_dir)"
    if [[ -x "$binary" ]]; then
        return 0
    fi
    case "$(uname -m)" in
    x86_64) arch="amd64" ;;
    aarch64) arch="arm64" ;;
    armv7l) arch="armv7" ;;
    *)
        sbox_net_err "不支持的架构: $(uname -m)"
        return 1
        ;;
    esac
    url="${SBOX_SBWP_PH_URL:-https://raw.githubusercontent.com/yonggekkk/sing-box-yg/main/sbwpph_$arch}"
    sbox_net_ensure_state || return 1
    tmp="$(mktemp "$state/.sbwpph.XXXXXX")" || return 1
    sbox_net_info "下载 WARP-plus-Socks5 二进制: $url"
    if ! curl -fL --retry 2 --max-time 120 -o "$tmp" "$url"; then
        rm -f "$tmp"
        sbox_net_err "下载失败，可用 SBOX_SBWP_PH_URL 指定镜像"
        return 1
    fi
    if [[ -n "${SBOX_SBWP_PH_SHA256:-}" ]]; then
        local actual
        actual="$(sha256sum "$tmp" | awk '{print $1}')"
        if [[ "$actual" != "$SBOX_SBWP_PH_SHA256" ]]; then
            rm -f "$tmp"
            sbox_net_err "二进制 SHA256 校验失败，已丢弃"
            return 1
        fi
    else
        sbox_net_info "提示: 上游未提供校验和，可用 SBOX_SBWP_PH_SHA256 固定校验"
    fi
    chmod +x "$tmp"
    mv -f "$tmp" "$binary"
}

sbox_net_socks_autostart() {
    local state="$1" line current
    if [[ "${SBOX_AUTOSTART:-1}" == "0" ]]; then
        return 0
    fi
    line="nohup \$(cat $state/sbwpph.log) >$state/sbwpph.out 2>&1 &"
    if [[ -n "${SBOX_LOCALD_DIR:-}" ]] ||
        { command -v apk >/dev/null 2>&1 && [[ -d /etc/local.d ]]; }; then
        local locald="${SBOX_LOCALD_DIR:-/etc/local.d}"
        mkdir -p "$locald" 2>/dev/null || return 0
        printf '#!/bin/sh\nsleep 10\n%s\n' "$line" >"$locald/alpinews5.start" 2>/dev/null || return 0
        chmod +x "$locald/alpinews5.start" 2>/dev/null || true
        if command -v rc-update >/dev/null 2>&1; then
            rc-update add local default >/dev/null 2>&1 || true
        fi
        return 0
    fi
    if command -v crontab >/dev/null 2>&1; then
        current="$(crontab -l 2>/dev/null | grep -v 'sbox-socks' || true)"
        {
            if [[ -n "$current" ]]; then
                printf '%s\n' "$current"
            fi
            printf '@reboot sleep 10 && %s # sbox-socks\n' "$line"
        } | crontab - 2>/dev/null || true
    fi
    return 0
}

sbox_net_socks_remove_autostart() {
    local locald="${SBOX_LOCALD_DIR:-/etc/local.d}" current
    rm -f "$locald/alpinews5.start" 2>/dev/null || true
    if command -v crontab >/dev/null 2>&1; then
        current="$(crontab -l 2>/dev/null | grep -v 'sbox-socks' || true)"
        printf '%s\n' "$current" | crontab - 2>/dev/null || true
    fi
    return 0
}

sbox_net_socks_stop_process() {
    local state pid
    state="$(sbox_net_state_dir)"
    if [[ -f "$state/sbwpph.pid" ]]; then
        pid="$(sbox_net_read_file "$state/sbwpph.pid")"
        if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null || true
            sleep 1
            kill -9 "$pid" 2>/dev/null || true
        fi
        rm -f "$state/sbwpph.pid"
    fi
    if command -v pgrep >/dev/null 2>&1; then
        local extra
        for extra in $(pgrep -f "^$state/sbwpph( |$)" 2>/dev/null || true); do
            if [[ "$extra" != "$$" && "$extra" != "$PPID" ]]; then
                kill "$extra" 2>/dev/null || true
            fi
        done
    fi
    return 0
}

net_socks_start() {
    local mode="${1:-}" country="" port=""
    case "$mode" in
    warp)
        port="${2:-40000}"
        ;;
    psiphon)
        country="$(printf '%s' "${2:-}" | tr '[:lower:]' '[:upper:]')"
        port="${3:-40000}"
        if [[ " $(sbox_net_psiphon_countries) " != *" $country "* ]]; then
            sbox_net_err "Psiphon 国家代码只能是: $(sbox_net_psiphon_countries)"
            return 1
        fi
        ;;
    *)
        sbox_net_err "用法: socks warp [端口] 或 socks psiphon <国家代码> [端口]"
        sbox_net_info "Psiphon 可选地区: $(sbox_net_psiphon_countries)"
        return 1
        ;;
    esac
    if [[ ! "$port" =~ ^[0-9]+$ ]] || ((10#$port < 1 || 10#$port > 65535)); then
        sbox_net_err "端口无效: $port"
        return 1
    fi
    local state binary config family
    state="$(sbox_net_state_dir)"
    binary="$(sbox_net_socks_binary)"
    config="$(sbox_net_server_config)"
    sbox_net_ensure_state || return 1
    sbox_net_socks_ensure_binary || return 1
    sbox_net_socks_stop_process
    if command -v ss >/dev/null 2>&1 &&
        ss -lntup 2>/dev/null | grep -Eq "[:.]${port}[[:space:]]"; then
        sbox_net_err "端口已被占用: $port，请换一个端口"
        return 1
    fi
    family="${SBOX_SOCKS_FAMILY:-}"
    if [[ -z "$family" ]]; then
        if [[ -n "$(sbox_net_detect_ip 4)" ]]; then
            family=4
        else
            sbox_net_info "提示: 无 IPv4，改用 IPv6 连接 WARP (请确保已装 WARP-IPv4 或双栈)"
            family=6
        fi
    fi
    # Keep the sing-box socks outbound in sync before the proxy starts.
    if [[ -f "$config" ]]; then
        # shellcheck disable=SC2016 # jq variables, not shell
        sbox_net_edit_config --argjson port "$port" '
            if ([.outbounds[]? | select(.tag == "socks-out")] | length) == 0
            then .outbounds += [{
                type: "socks", tag: "socks-out",
                server: "127.0.0.1", server_port: $port
            }]
            else .outbounds |= map(
                if .tag == "socks-out"
                then .server = "127.0.0.1" | .server_port = $port
                else . end)
            end
        ' || return 1
    fi
    local -a proxy_cmd=("$binary" -b "127.0.0.1:$port" "-$family"
        --endpoint "${SBOX_WARP_PLUS_ENDPOINT:-162.159.192.1:2408}")
    if [[ "$mode" == "psiphon" ]]; then
        proxy_cmd+=(--cfon --country "$country")
    fi
    # sbwpph.log doubles as the state file: field 3 is listen address,
    # presence of "country" marks Psiphon mode.
    printf '%s\n' "${proxy_cmd[*]}" | sbox_net_write_secret "$state/sbwpph.log" || return 1
    nohup "${proxy_cmd[@]}" >"$state/sbwpph.out" 2>&1 &
    printf '%s\n' "$!" >"$state/sbwpph.pid"
    chmod 600 "$state/sbwpph.pid"
    if [[ "${SBOX_SOCKS_SKIP_VERIFY:-0}" != "1" ]]; then
        local wait_seconds="${SBOX_SOCKS_WAIT:-20}" waited=0 exit_ip=""
        sbox_net_info "等待代理申请 IP (最多 ${wait_seconds}s)..."
        while [[ "$waited" -lt "$wait_seconds" ]]; do
            exit_ip="$(curl -fsS --max-time 3 \
                --socks5 "127.0.0.1:$port" https://icanhazip.com 2>/dev/null |
                tr -d '\r\n')"
            if [[ -z "$exit_ip" ]]; then
                exit_ip="$(curl -fsS --max-time 3 \
                    --socks5-hostname "127.0.0.1:$port" \
                    https://icanhazip.com 2>/dev/null | tr -d '\r\n')"
            fi
            if [[ -n "$exit_ip" ]]; then
                break
            fi
            sleep 2
            waited=$((waited + 2))
        done
        if [[ -z "$exit_ip" ]]; then
            sbox_net_err "代理启动失败，未获取到出口 IP (日志: $state/sbwpph.out)"
            if [[ "$mode" == "psiphon" ]]; then
                sbox_net_info "提示: 可换一个 Psiphon 国家重试"
            fi
            net_socks_stop >/dev/null
            return 1
        fi
        sbox_net_info "代理出口 IP: $exit_ip"
    fi
    sbox_net_socks_autostart "$state"
    if [[ "$mode" == "psiphon" ]]; then
        sbox_net_info "Psiphon 多地区代理已启动 (地区 $country，端口 $port)，可做 Socks5 通道分流"
    else
        sbox_net_info "WARP-plus-Socks5 本地代理已启动 (端口 $port)，可做 Socks5 通道分流"
    fi
}

net_socks_stop() {
    local state
    state="$(sbox_net_state_dir)"
    sbox_net_socks_stop_process
    sbox_net_socks_remove_autostart
    rm -f "$state/sbwpph.log"
    sbox_net_info "WARP-plus-Socks5/Psiphon 代理已停止 (二进制与配置端口保留)"
}

net_socks_status() {
    local state pid log port
    state="$(sbox_net_state_dir)"
    pid="$(sbox_net_read_file "$state/sbwpph.pid")"
    log="$(cat "$state/sbwpph.log" 2>/dev/null || true)"
    port="$(sbox_net_socks_port)"
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
        if [[ "$log" == *"--country"* ]]; then
            local country
            country="$(printf '%s' "$log" | awk '{for (i = 1; i <= NF; i++) if ($i == "--country") print $(i + 1)}')"
            printf 'Psiphon 多地区代理运行中 (端口 %s，地区 %s，pid %s)\n' \
                "$port" "${country:-?}" "$pid"
        else
            printf 'WARP-plus-Socks5 本地代理运行中 (端口 %s，pid %s)\n' "$port" "$pid"
        fi
        if [[ "${1:-}" == "--probe" ]]; then
            local exit_ip
            exit_ip="$(curl -fsS --max-time 5 --socks5 "127.0.0.1:$port" \
                https://icanhazip.com 2>/dev/null | tr -d '\r\n')"
            printf 'Socks5 出口 IP: %s\n' "${exit_ip:-探测失败 (通道可能为黑名单模式)}"
        fi
        return 0
    fi
    sbox_net_info "WARP-plus-Socks5/Psiphon 代理未启动"
    return 1
}

net_unlock_check() {
    local proxy=""
    if [[ "${1:-}" == "--proxy" ]]; then
        proxy="${2:-}"
        if [[ -z "$proxy" ]]; then
            sbox_net_err "用法: unlock [--proxy socks5h://127.0.0.1:40000]"
            return 2
        fi
    elif [[ "${1:-}" == "socks" ]]; then
        proxy="socks5h://127.0.0.1:$(sbox_net_socks_port)"
    fi
    sbox_net_require curl || return 2
    local -a curl_args=(-fsS --max-time 10)
    if [[ -n "$proxy" ]]; then
        curl_args+=(--proxy "$proxy")
        printf '检测出口: %s\n' "$proxy"
    else
        sbox_net_info "检测出口: 本机直连"
    fi
    local failures=0 unknown=0 exit_ip trace warp loc
    exit_ip="$(curl "${curl_args[@]}" https://icanhazip.com 2>/dev/null | tr -d '\r\n')"
    printf '出口 IP: %s\n' "${exit_ip:-探测失败}"
    trace="$(curl "${curl_args[@]}" https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
    warp="$(printf '%s\n' "$trace" | awk -F= '$1 == "warp" {print $2}')"
    loc="$(printf '%s\n' "$trace" | awk -F= '$1 == "loc" {print $2}')"
    printf 'Cloudflare 地区: %s，WARP 状态: %s\n' "${loc:-未知}" "${warp:-未知}"

    local netflix_code netflix_region
    netflix_code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
        ${proxy:+--proxy "$proxy"} \
        "${SBOX_NETFLIX_URL:-https://www.netflix.com/title/70143836}" 2>/dev/null || printf '000')"
    netflix_region="$(curl -sI --max-time 10 ${proxy:+--proxy "$proxy"} \
        https://www.netflix.com/ 2>/dev/null |
        awk 'tolower($1) == "x-originating-url:" {print $2}' |
        sed -n 's|.*netflix.com/\([a-z][a-z]\)[-/].*|\1|p' | head -n 1)"
    case "$netflix_code" in
    200)
        printf 'Netflix: 已解锁 (完整片库，地区 %s)\n' "${netflix_region:-未知}"
        ;;
    404)
        printf 'Netflix: 仅自制剧 (地区 %s)\n' "${netflix_region:-未知}"
        ;;
    403)
        sbox_net_info "Netflix: 未解锁 (地区封锁)"
        failures=$((failures + 1))
        ;;
    *)
        printf 'Netflix: 无法检测 (HTTP %s)\n' "$netflix_code"
        unknown=$((unknown + 1))
        ;;
    esac

    local chat_trace chat_loc api_code
    chat_trace="$(curl "${curl_args[@]}" https://chat.openai.com/cdn-cgi/trace 2>/dev/null || true)"
    chat_loc="$(printf '%s\n' "$chat_trace" | awk -F= '$1 == "loc" {print $2}')"
    api_code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 \
        ${proxy:+--proxy "$proxy"} \
        "${SBOX_OPENAI_URL:-https://api.openai.com/v1/models}" 2>/dev/null || printf '000')"
    case "$api_code" in
    200 | 401)
        printf 'ChatGPT/OpenAI: 可用 (地区 %s)\n' "${chat_loc:-${loc:-未知}}"
        ;;
    403)
        sbox_net_info "ChatGPT/OpenAI: 未解锁 (地区封锁)"
        failures=$((failures + 1))
        ;;
    *)
        printf 'ChatGPT/OpenAI: 无法检测 (HTTP %s)\n' "$api_code"
        unknown=$((unknown + 1))
        ;;
    esac
    if [[ "$failures" -gt 0 ]]; then
        return 1
    fi
    if [[ "$unknown" -gt 0 ]]; then
        return 2
    fi
    return 0
}

net_status() {
    net_ip_priority
    net_route_show
    net_hopping_list
    net_warp_show || true
    net_socks_status || true
}

sbox_net_usage() {
    cat <<'EOF'
用法: network.sh <命令> [参数]

  status                          网络层状态汇总
  ips                             探测本机 IPv4/IPv6
  ip-priority [策略] [--force]    查看/设置 IPv4/IPv6 优先
                                  (prefer_ipv4/prefer_ipv6/ipv4_only/ipv6_only)
  route show                      查看三通道域名分流
  route set <通道> <suffix|geosite> [--add] <值...>
  route clear <通道> [suffix|geosite|all]
                                  通道: warp-wg-v4 warp-wg-v6 warp-socks-v4
                                        warp-socks-v6 local-v4 local-v6
  hopping add <hy2|tuic> <端口|小:大>
  hopping list [hy2|tuic]         查看端口跳跃/多端口复用
  hopping clear <hy2|tuic>        删除全部转发规则
  hopping apply                   重新应用已保存的转发规则
  warp register [--apply]         注册随机 WARP-WireGuard 账户
  warp set-manual <私钥> <IPv6> [reserved] [对端]
  warp apply|show [--show-secret] 写入/查看 WARP 账户
  socks warp [端口]               启动 WARP-plus-Socks5 本地代理
  socks psiphon <国家代码> [端口] 启动 Psiphon 多地区代理
  socks stop|status [--probe]     停止/查看代理状态
  unlock [--proxy <url>|socks]    Netflix/ChatGPT 解锁检测
EOF
}

sbox_net_main() {
    local command="${1:-}"
    if [[ $# -gt 0 ]]; then
        shift
    fi
    case "$command" in
    status) net_status "$@" ;;
    ips) net_detect_ips "$@" ;;
    ip-priority) net_ip_priority "$@" ;;
    route)
        local sub="${1:-show}"
        if [[ $# -gt 0 ]]; then
            shift
        fi
        case "$sub" in
        show) net_route_show "$@" ;;
        set) net_route_set "$@" ;;
        clear) net_route_clear "$@" ;;
        *)
            sbox_net_usage >&2
            return 2
            ;;
        esac
        ;;
    hopping)
        local sub="${1:-list}"
        if [[ $# -gt 0 ]]; then
            shift
        fi
        case "$sub" in
        add) net_hopping_add "$@" ;;
        list) net_hopping_list "$@" ;;
        clear) net_hopping_clear "$@" ;;
        apply) net_hopping_apply "$@" ;;
        *)
            sbox_net_usage >&2
            return 2
            ;;
        esac
        ;;
    warp)
        local sub="${1:-show}"
        if [[ $# -gt 0 ]]; then
            shift
        fi
        case "$sub" in
        register) net_warp_register "$@" ;;
        set-manual) net_warp_set_manual "$@" ;;
        apply) net_warp_apply "$@" ;;
        show) net_warp_show "$@" ;;
        *)
            sbox_net_usage >&2
            return 2
            ;;
        esac
        ;;
    socks)
        local sub="${1:-status}"
        if [[ $# -gt 0 ]]; then
            shift
        fi
        case "$sub" in
        warp) net_socks_start warp "$@" ;;
        psiphon) net_socks_start psiphon "$@" ;;
        stop) net_socks_stop "$@" ;;
        status) net_socks_status "$@" ;;
        *)
            sbox_net_usage >&2
            return 2
            ;;
        esac
        ;;
    unlock) net_unlock_check "$@" ;;
    -h | --help | help | "")
        sbox_net_usage
        ;;
    *)
        sbox_net_usage >&2
        return 2
        ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    set -uo pipefail
    sbox_net_main "$@"
fi
