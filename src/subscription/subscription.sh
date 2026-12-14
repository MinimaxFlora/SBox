#!/usr/bin/env bash
# SBox subscription layer: share links, client configs, local/GitLab
# subscription hosting, CDN preferred addresses and Telegram delivery.
#
# State directory: ${SBOX_STATE_DIR:-/etc/sbox}
# Server config:   ${SBOX_SERVER_CONFIG:-$STATE/server.json}
#                  (falls back to sb.json, then config.json)
# Inbound order in the server config is fixed:
#   0 vless-reality-vision, 1 vmess-ws, 2 hysteria2, 3 tuic, 4 anytls
# AnyTLS is emitted only when inbound 4 exists.
#
# Public functions (source this file, or run it as a CLI):
#   sub_refresh                 regenerate links + clients + aggregate
#   sub_generate_links          five-protocol share links (*.txt)
#   sub_generate_clients        sbox.json (sing-box) + clmi.yaml (mihomo)
#   sub_generate_aggregate      jhsub.txt (plain) + jhsub.b64.txt (base64)
#   sub_show [--qr]             print links, optionally with QR codes
#   sub_cdn_show|sub_cdn_set_local|sub_cdn_reset_host|sub_cdn_set_argo
#   sub_local_install [token] [port] / sub_local_uninstall / sub_local_urls
#   sub_gitlab_setup|sub_gitlab_push|sub_gitlab_show
#   sub_tg_setup|sub_tg_send|sub_tg_status
#
# CLI: subscription.sh <refresh|links|clients|aggregate|show|cdn|local|gitlab|tg> ...

sbox_sub_state_dir() {
    printf '%s' "${SBOX_STATE_DIR:-/etc/sbox}"
}

sbox_sub_server_config() {
    local state
    state="$(sbox_sub_state_dir)"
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

sbox_sub_err() {
    printf '错误: %s\n' "$*" >&2
}

sbox_sub_info() {
    printf '%s\n' "$*"
}

sbox_sub_require() {
    local cmd
    for cmd in "$@"; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            sbox_sub_err "缺少依赖命令: $cmd"
            return 1
        fi
    done
}

sbox_sub_ensure_state() {
    local state
    state="$(sbox_sub_state_dir)"
    mkdir -p "$state" || return 1
    chmod 700 "$state" 2>/dev/null || true
}

# Secrets and share links must never be world-readable.
sbox_sub_write_secret() {
    local path="$1"
    local tmp
    tmp="$(mktemp "$(dirname "$path")/.sbox-sub.XXXXXX")" || return 1
    cat >"$tmp" || {
        rm -f "$tmp"
        return 1
    }
    chmod 600 "$tmp"
    mv -f "$tmp" "$path"
}

sbox_sub_read_file() {
    local path="$1"
    if [[ -f "$path" ]]; then
        tr -d '\r\n' <"$path"
    fi
}

sbox_sub_jq() {
    local config
    config="$(sbox_sub_server_config)"
    jq -r "$@" "$config"
}

sbox_sub_urlencode() {
    printf '%s' "$1" | jq -sRr @uri
}

sbox_sub_b64() {
    if base64 --help 2>&1 | grep -q -- '-w'; then
        base64 -w 0
    else
        base64 | tr -d '\n'
    fi
}

sbox_sub_hostname() {
    local state label
    state="$(sbox_sub_state_dir)"
    label="${SBOX_HOSTNAME_LABEL:-}"
    if [[ -z "$label" ]]; then
        label="$(sbox_sub_read_file "$state/hostname.txt")"
    fi
    if [[ -z "$label" ]]; then
        label="$(hostname 2>/dev/null || printf 'sbox')"
    fi
    printf '%s' "$label"
}

# Public address used inside links. IPv6 is returned bracketed for links;
# sbox_sub_server_address_plain returns it bare for client configs.
sbox_sub_detect_ip() {
    local family="$1" ip=""
    if command -v curl >/dev/null 2>&1; then
        ip="$(curl -"$family" -fsS --max-time 5 https://icanhazip.com 2>/dev/null | tr -d '\r\n')"
    fi
    printf '%s' "$ip"
}

sbox_sub_server_address_plain() {
    local state addr
    state="$(sbox_sub_state_dir)"
    addr="${SBOX_SERVER_IP:-}"
    if [[ -z "$addr" ]]; then
        addr="$(sbox_sub_read_file "$state/server_ipcl.log")"
    fi
    if [[ -z "$addr" ]]; then
        addr="$(sbox_sub_read_file "$state/server_ip.log")"
        addr="${addr#[}"
        addr="${addr%]}"
    fi
    if [[ -z "$addr" && "${SBOX_NO_NET:-0}" != "1" ]]; then
        addr="$(sbox_sub_detect_ip 4)"
        if [[ -z "$addr" ]]; then
            addr="$(sbox_sub_detect_ip 6)"
        fi
        if [[ -n "$addr" ]]; then
            sbox_sub_ensure_state
            printf '%s\n' "$addr" | sbox_sub_write_secret "$state/server_ipcl.log"
            if [[ "$addr" == *:* ]]; then
                printf '[%s]\n' "$addr" | sbox_sub_write_secret "$state/server_ip.log"
            else
                printf '%s\n' "$addr" | sbox_sub_write_secret "$state/server_ip.log"
            fi
        fi
    fi
    printf '%s' "$addr"
}

sbox_sub_bracket() {
    local addr="$1"
    if [[ "$addr" == *:* && "$addr" != \[* ]]; then
        printf '[%s]' "$addr"
    else
        printf '%s' "$addr"
    fi
}

# Certificate domain for ACME mode; empty in self-signed mode.
sbox_sub_ca_domain() {
    local state domain
    state="$(sbox_sub_state_dir)"
    domain="${SBOX_CA_DOMAIN:-}"
    if [[ -z "$domain" && -f "$state/cert.json" ]]; then
        domain="$(jq -r '.acme.identity // ""' "$state/cert.json" 2>/dev/null)"
    fi
    if [[ -z "$domain" ]]; then
        domain="$(sbox_sub_read_file "$state/ca.log")"
    fi
    if [[ -z "$domain" ]]; then
        domain="$(sbox_sub_read_file /root/ygkkkca/ca.log)"
    fi
    printf '%s' "$domain"
}

# A protocol is self-signed when its key is the bundled self-signed key.
sbox_sub_is_self_signed() {
    local index="$1" key_path state
    state="$(sbox_sub_state_dir)"
    key_path="$(sbox_sub_jq ".inbounds[$index].tls.key_path // \"\"")"
    [[ "$key_path" == "$state/private.key" ||
        "$key_path" == "$state/cert/self-signed/private.key" ||
        "$key_path" == "/etc/s-box/private.key" || -z "$key_path" ]]
}

# Address/SNI/insecure triple for hy2 (2), tuic (3) and anytls (4).
# Prints: <address>\t<sni>\t<insecure 0|1>
sbox_sub_tls_endpoint() {
    local index="$1" server_ip domain
    server_ip="$(sbox_sub_server_address_plain)"
    if sbox_sub_is_self_signed "$index"; then
        printf '%s\t%s\t%s' "$server_ip" "www.bing.com" "1"
    else
        domain="$(sbox_sub_ca_domain)"
        if [[ -z "$domain" ]]; then
            domain="$(sbox_sub_jq ".inbounds[$index].tls.server_name // \"\"")"
        fi
        if [[ -z "$domain" ]]; then
            domain="$server_ip"
        fi
        printf '%s\t%s\t%s' "$domain" "$domain" "0"
    fi
}

# DER SHA256 fingerprint of the self-signed cert, for hy2 pinSHA256.
sbox_sub_cert_pin() {
    local state cert
    state="$(sbox_sub_state_dir)"
    cert="${SBOX_CERT_FILE:-$state/cert.pem}"
    if [[ ! -f "$cert" && -f "$state/cert/self-signed/cert.pem" ]]; then
        cert="$state/cert/self-signed/cert.pem"
    fi
    if [[ -f "$cert" ]] && command -v openssl >/dev/null 2>&1; then
        openssl x509 -in "$cert" -outform der 2>/dev/null |
            openssl dgst -sha256 2>/dev/null |
            awk '{print $NF}'
    fi
}

sbox_sub_argo_temp_domain() {
    local state domain
    state="$(sbox_sub_state_dir)"
    domain="${SBOX_ARGO_TEMP_DOMAIN:-}"
    if [[ -z "$domain" && -f "$state/argo.json" ]]; then
        domain="$(jq -r 'if .temp.enabled then .temp.domain // "" else "" end' \
            "$state/argo.json" 2>/dev/null)"
    fi
    if [[ -z "$domain" ]]; then
        domain="$(sbox_sub_read_file "$state/argo_temp_domain.txt")"
    fi
    if [[ -z "$domain" && -f "$state/argo/temp.log" ]]; then
        domain="$(grep -oE '[A-Za-z0-9-]+\.trycloudflare\.com' "$state/argo/temp.log" 2>/dev/null | tail -n 1)"
    fi
    if [[ -z "$domain" && -f "$state/argo.log" ]]; then
        domain="$(grep -oE '[A-Za-z0-9-]+\.trycloudflare\.com' "$state/argo.log" 2>/dev/null | head -n 1)"
    fi
    printf '%s' "$domain"
}

sbox_sub_argo_fixed_domain() {
    local state domain
    state="$(sbox_sub_state_dir)"
    domain="${SBOX_ARGO_FIXED_DOMAIN:-}"
    if [[ -z "$domain" && -f "$state/argo.json" ]]; then
        domain="$(jq -r 'if .fixed.enabled then .fixed.domain // "" else "" end' \
            "$state/argo.json" 2>/dev/null)"
    fi
    if [[ -z "$domain" ]]; then
        domain="$(sbox_sub_read_file "$state/argo_fixed_domain.txt")"
    fi
    if [[ -z "$domain" ]]; then
        domain="$(sbox_sub_read_file "$state/sbargoym.log")"
    fi
    printf '%s' "$domain"
}

sbox_sub_cdn_local_address() {
    sbox_sub_read_file "$(sbox_sub_state_dir)/cfvmadd_local.txt"
}

sbox_sub_cdn_argo_address() {
    local addr
    addr="$(sbox_sub_read_file "$(sbox_sub_state_dir)/cfvmadd_argo.txt")"
    printf '%s' "${addr:-cloudflare-ech.com}"
}

sbox_sub_cdn_host() {
    sbox_sub_read_file "$(sbox_sub_state_dir)/cfymjx.txt"
}

# Port-hopping ranges for hy2/tuic, one "low:high" or single port per line,
# maintained by the network layer in hopping-<proto>.txt.
sbox_sub_hopping_ranges() {
    local proto="$1" state file
    state="$(sbox_sub_state_dir)"
    file="$state/hopping-$proto.txt"
    if [[ -f "$file" ]]; then
        grep -E '^[0-9]+(:[0-9]+)?$' "$file" 2>/dev/null || true
    fi
}

# Collect every value link/client generation needs into SUB_* globals.
sbox_sub_load() {
    local config state
    config="$(sbox_sub_server_config)"
    state="$(sbox_sub_state_dir)"
    sbox_sub_require jq || return 1
    if [[ ! -f "$config" ]]; then
        sbox_sub_err "服务端配置不存在: $config"
        return 1
    fi
    if ! jq -e '.inbounds | length >= 4' "$config" >/dev/null 2>&1; then
        sbox_sub_err "服务端配置缺少五协议入站: $config"
        return 1
    fi
    SUB_HOSTNAME="$(sbox_sub_hostname)"
    SUB_UUID="$(sbox_sub_jq '.inbounds[0].users[0].uuid // ""')"
    SUB_VL_PORT="$(sbox_sub_jq '.inbounds[0].listen_port // ""')"
    SUB_VL_SNI="$(sbox_sub_jq '.inbounds[0].tls.server_name // "apple.com"')"
    SUB_VL_SHORT_ID="$(sbox_sub_jq '.inbounds[0].tls.reality.short_id[0] // ""')"
    SUB_VL_PUBLIC_KEY="${SBOX_REALITY_PUBLIC_KEY:-}"
    if [[ -z "$SUB_VL_PUBLIC_KEY" && -f "$state/protocols.json" ]]; then
        SUB_VL_PUBLIC_KEY="$(jq -r '.reality.public_key // ""' \
            "$state/protocols.json" 2>/dev/null)"
    fi
    if [[ -z "$SUB_VL_PUBLIC_KEY" ]]; then
        SUB_VL_PUBLIC_KEY="$(sbox_sub_read_file "$state/public.key")"
    fi
    SUB_VM_PORT="$(sbox_sub_jq '.inbounds[1].listen_port // ""')"
    SUB_VM_PATH="$(sbox_sub_jq '.inbounds[1].transport.path // ""')"
    SUB_VM_TLS="$(sbox_sub_jq '.inbounds[1].tls.enabled // false')"
    SUB_VM_SNI="$(sbox_sub_jq '.inbounds[1].tls.server_name // ""')"
    SUB_HY2_PORT="$(sbox_sub_jq '.inbounds[2].listen_port // ""')"
    SUB_TU_PORT="$(sbox_sub_jq '.inbounds[3].listen_port // ""')"
    SUB_AN_PORT="$(sbox_sub_jq '.inbounds[4].listen_port // ""')"
    SUB_SERVER_IP="$(sbox_sub_server_address_plain)"
    if [[ -z "$SUB_UUID" || -z "$SUB_VL_PORT" || -z "$SUB_VM_PORT" ]]; then
        sbox_sub_err "服务端配置缺少 UUID 或端口"
        return 1
    fi
    if [[ -z "$SUB_SERVER_IP" ]]; then
        sbox_sub_err "无法确定服务器公网地址，请设置 SBOX_SERVER_IP 或写入 $state/server_ipcl.log"
        return 1
    fi
    # VMess address/host resolution: CDN preference wins over the raw IP,
    # the configured host/SNI wins over the server_name fallback.
    SUB_VM_HOST="$(sbox_sub_cdn_host)"
    if [[ -z "$SUB_VM_HOST" ]]; then
        SUB_VM_HOST="$SUB_VM_SNI"
    fi
    if [[ "$SUB_VM_TLS" == "true" ]]; then
        SUB_VM_ADDRESS="$SUB_VM_HOST"
    else
        SUB_VM_ADDRESS="$SUB_SERVER_IP"
    fi
    local cdn_local
    cdn_local="$(sbox_sub_cdn_local_address)"
    if [[ -n "$cdn_local" ]]; then
        SUB_VM_ADDRESS="$cdn_local"
    fi
    SUB_ARGO_ADDRESS="$(sbox_sub_cdn_argo_address)"
    SUB_ARGO_TEMP=""
    SUB_ARGO_FIXED=""
    if [[ "$SUB_VM_TLS" != "true" ]]; then
        SUB_ARGO_TEMP="$(sbox_sub_argo_temp_domain)"
        SUB_ARGO_FIXED="$(sbox_sub_argo_fixed_domain)"
    fi
    local endpoint
    endpoint="$(sbox_sub_tls_endpoint 2)"
    IFS=$'\t' read -r SUB_HY2_ADDRESS SUB_HY2_SNI SUB_HY2_INSECURE <<<"$endpoint"
    endpoint="$(sbox_sub_tls_endpoint 3)"
    IFS=$'\t' read -r SUB_TU_ADDRESS SUB_TU_SNI SUB_TU_INSECURE <<<"$endpoint"
    SUB_AN_ADDRESS=""
    SUB_AN_SNI=""
    SUB_AN_INSECURE="1"
    if [[ -n "$SUB_AN_PORT" && "$SUB_AN_PORT" != "null" ]]; then
        endpoint="$(sbox_sub_tls_endpoint 4)"
        IFS=$'\t' read -r SUB_AN_ADDRESS SUB_AN_SNI SUB_AN_INSECURE <<<"$endpoint"
    else
        SUB_AN_PORT=""
    fi
    SUB_HY2_PIN=""
    if [[ "$SUB_HY2_INSECURE" == "1" ]]; then
        SUB_HY2_PIN="$(sbox_sub_cert_pin)"
    fi
    SUB_HY2_HOPPING="$(sbox_sub_hopping_ranges hy2)"
    return 0
}

sbox_sub_vmess_link() {
    local address="$1" port="$2" host="$3" tls="$4" name="$5" json
    json="$(jq -cn \
        --arg add "$address" \
        --arg host "$host" \
        --arg id "$SUB_UUID" \
        --arg path "$SUB_VM_PATH" \
        --arg port "$port" \
        --arg ps "$name" \
        --arg tls "$tls" \
        '{v:"2",ps:$ps,add:$add,port:$port,id:$id,aid:"0",scy:"auto",net:"ws",type:"none",host:$host,path:$path,tls:$tls,sni:(if $tls == "tls" then $host else "" end),alpn:"",fp:(if $tls == "tls" then "chrome" else "" end)}')"
    printf 'vmess://%s' "$(printf '%s' "$json" | sbox_sub_b64)"
}

sub_generate_links() {
    local state link mport range
    sbox_sub_load || return 1
    state="$(sbox_sub_state_dir)"
    sbox_sub_ensure_state || return 1
    rm -f "$state/vl_reality.txt" "$state/vm_ws.txt" "$state/vm_ws_tls.txt" \
        "$state/vm_ws_argols.txt" "$state/vm_ws_argogd.txt" "$state/hy2.txt" \
        "$state/tuic5.txt" "$state/an.txt"

    if [[ -z "$SUB_VL_PUBLIC_KEY" ]]; then
        sbox_sub_err "缺少 Reality 公钥: $state/public.key"
        return 1
    fi
    link="vless://$SUB_UUID@$(sbox_sub_bracket "$SUB_SERVER_IP"):$SUB_VL_PORT"
    link+="?encryption=none&flow=xtls-rprx-vision&security=reality"
    link+="&sni=$(sbox_sub_urlencode "$SUB_VL_SNI")&fp=chrome"
    link+="&pbk=$(sbox_sub_urlencode "$SUB_VL_PUBLIC_KEY")"
    link+="&sid=$(sbox_sub_urlencode "$SUB_VL_SHORT_ID")&type=tcp&headerType=none"
    link+="#$(sbox_sub_urlencode "vl-reality-$SUB_HOSTNAME")"
    printf '%s\n' "$link" | sbox_sub_write_secret "$state/vl_reality.txt" || return 1

    if [[ -n "$SUB_ARGO_TEMP" ]]; then
        link="$(sbox_sub_vmess_link "$SUB_ARGO_ADDRESS" 443 "$SUB_ARGO_TEMP" tls "vm-argo-$SUB_HOSTNAME")"
        printf '%s\n' "$link" | sbox_sub_write_secret "$state/vm_ws_argols.txt" || return 1
    fi
    if [[ -n "$SUB_ARGO_FIXED" ]]; then
        link="$(sbox_sub_vmess_link "$SUB_ARGO_ADDRESS" 443 "$SUB_ARGO_FIXED" tls "vm-argo-fixed-$SUB_HOSTNAME")"
        printf '%s\n' "$link" | sbox_sub_write_secret "$state/vm_ws_argogd.txt" || return 1
    fi
    if [[ "$SUB_VM_TLS" == "true" ]]; then
        link="$(sbox_sub_vmess_link "$SUB_VM_ADDRESS" "$SUB_VM_PORT" "$SUB_VM_HOST" tls "vm-ws-tls-$SUB_HOSTNAME")"
        printf '%s\n' "$link" | sbox_sub_write_secret "$state/vm_ws_tls.txt" || return 1
    else
        link="$(sbox_sub_vmess_link "$SUB_VM_ADDRESS" "$SUB_VM_PORT" "$SUB_VM_HOST" "" "vm-ws-$SUB_HOSTNAME")"
        printf '%s\n' "$link" | sbox_sub_write_secret "$state/vm_ws.txt" || return 1
    fi

    link="hysteria2://$(sbox_sub_urlencode "$SUB_UUID")@$(sbox_sub_bracket "$SUB_HY2_ADDRESS"):$SUB_HY2_PORT"
    link+="?security=tls&alpn=h3&sni=$(sbox_sub_urlencode "$SUB_HY2_SNI")"
    if [[ -n "$SUB_HY2_HOPPING" ]]; then
        mport=""
        while IFS= read -r range; do
            [[ -n "$range" ]] || continue
            mport+="${mport:+,}${range//:/-}"
        done <<<"$SUB_HY2_HOPPING"
        link+="&mport=$mport"
    fi
    if [[ -n "$SUB_HY2_PIN" ]]; then
        # Pinning replaces insecure mode for the self-signed certificate.
        link+="&pinSHA256=$SUB_HY2_PIN&insecure=0&allowInsecure=0"
    else
        link+="&insecure=$SUB_HY2_INSECURE&allowInsecure=$SUB_HY2_INSECURE"
    fi
    link+="#$(sbox_sub_urlencode "hy2-$SUB_HOSTNAME")"
    printf '%s\n' "$link" | sbox_sub_write_secret "$state/hy2.txt" || return 1

    link="tuic://$SUB_UUID:$(sbox_sub_urlencode "$SUB_UUID")@$(sbox_sub_bracket "$SUB_TU_ADDRESS"):$SUB_TU_PORT"
    link+="?congestion_control=bbr&udp_relay_mode=native&alpn=h3"
    link+="&sni=$(sbox_sub_urlencode "$SUB_TU_SNI")"
    link+="&insecure=$SUB_TU_INSECURE&allowInsecure=$SUB_TU_INSECURE&allow_insecure=$SUB_TU_INSECURE"
    link+="#$(sbox_sub_urlencode "tu5-$SUB_HOSTNAME")"
    printf '%s\n' "$link" | sbox_sub_write_secret "$state/tuic5.txt" || return 1

    if [[ -n "$SUB_AN_PORT" ]]; then
        link="anytls://$(sbox_sub_urlencode "$SUB_UUID")@$(sbox_sub_bracket "$SUB_AN_ADDRESS"):$SUB_AN_PORT"
        link+="?sni=$(sbox_sub_urlencode "$SUB_AN_SNI")"
        link+="&allowInsecure=$SUB_AN_INSECURE&insecure=$SUB_AN_INSECURE"
        link+="#$(sbox_sub_urlencode "anytls-$SUB_HOSTNAME")"
        printf '%s\n' "$link" | sbox_sub_write_secret "$state/an.txt" || return 1
    fi
    return 0
}

# Aggregate order is fixed so clients see a stable node list.
sbox_sub_aggregate_files() {
    printf '%s\n' vl_reality.txt vm_ws_argols.txt vm_ws_argogd.txt \
        vm_ws.txt vm_ws_tls.txt hy2.txt tuic5.txt an.txt
}

sub_generate_aggregate() {
    local state file tmp
    state="$(sbox_sub_state_dir)"
    sbox_sub_ensure_state || return 1
    tmp="$(mktemp "$state/.jhsub.XXXXXX")" || return 1
    while IFS= read -r file; do
        if [[ -s "$state/$file" ]]; then
            cat "$state/$file" >>"$tmp"
        fi
    done < <(sbox_sub_aggregate_files)
    if [[ ! -s "$tmp" ]]; then
        rm -f "$tmp"
        sbox_sub_err "没有可聚合的分享链接，请先生成链接"
        return 1
    fi
    chmod 600 "$tmp"
    mv -f "$tmp" "$state/jhsub.txt" || return 1
    sbox_sub_b64 <"$state/jhsub.txt" | sbox_sub_write_secret "$state/jhsub.b64.txt" || return 1
    printf '\n' >>"$state/jhsub.b64.txt"
    chmod 600 "$state/jhsub.b64.txt"
    return 0
}

sub_show() {
    local state file title qr=0
    if [[ "${1:-}" == "--qr" ]]; then
        qr=1
    fi
    state="$(sbox_sub_state_dir)"
    local -a entries=(
        "VLESS-Reality-Vision:vl_reality.txt"
        "VMess-WS-Argo临时:vm_ws_argols.txt"
        "VMess-WS-Argo固定:vm_ws_argogd.txt"
        "VMess-WS:vm_ws.txt"
        "VMess-WS-TLS:vm_ws_tls.txt"
        "Hysteria2:hy2.txt"
        "TUIC v5:tuic5.txt"
        "AnyTLS:an.txt"
    )
    local entry
    for entry in "${entries[@]}"; do
        title="${entry%%:*}"
        file="${entry#*:}"
        if [[ -s "$state/$file" ]]; then
            printf '\n%s\n%s\n' "$title" "$(cat "$state/$file")"
            if [[ "$qr" == "1" ]] && command -v qrencode >/dev/null 2>&1; then
                qrencode -t ANSIUTF8 <"$state/$file"
            fi
        fi
    done
    if [[ -s "$state/jhsub.txt" ]]; then
        printf '\n聚合订阅: %s\n' "$state/jhsub.txt"
    fi
    printf 'sing-box 客户端: %s\nmihomo 客户端: %s\n' "$state/sbox.json" "$state/clmi.yaml"
}

sbox_sub_bool() {
    if [[ "$1" == "1" || "$1" == "true" ]]; then
        printf 'true'
    else
        printf 'false'
    fi
}

sbox_sub_hopping_json() {
    local ranges="$1"
    if [[ -z "$ranges" ]]; then
        printf '[]'
    else
        printf '%s\n' "$ranges" | jq -R . | jq -sc .
    fi
}

sbox_sub_generate_singbox_client() {
    local state="$1" tmp
    tmp="$(mktemp "$state/.sbox-client.XXXXXX")" || return 1
    jq -n \
        --arg host "$SUB_HOSTNAME" \
        --arg uuid "$SUB_UUID" \
        --arg server_ip "$SUB_SERVER_IP" \
        --arg vl_port "$SUB_VL_PORT" \
        --arg vl_sni "$SUB_VL_SNI" \
        --arg vl_public_key "$SUB_VL_PUBLIC_KEY" \
        --arg vl_short_id "$SUB_VL_SHORT_ID" \
        --arg vm_address "$SUB_VM_ADDRESS" \
        --arg vm_port "$SUB_VM_PORT" \
        --arg vm_host "$SUB_VM_HOST" \
        --arg vm_path "$SUB_VM_PATH" \
        --argjson vm_tls "$(sbox_sub_bool "$SUB_VM_TLS")" \
        --arg hy2_address "$SUB_HY2_ADDRESS" \
        --arg hy2_port "$SUB_HY2_PORT" \
        --arg hy2_sni "$SUB_HY2_SNI" \
        --argjson hy2_insecure "$(sbox_sub_bool "$SUB_HY2_INSECURE")" \
        --argjson hy2_hopping "$(sbox_sub_hopping_json "$SUB_HY2_HOPPING")" \
        --arg tu_address "$SUB_TU_ADDRESS" \
        --arg tu_port "$SUB_TU_PORT" \
        --arg tu_sni "$SUB_TU_SNI" \
        --argjson tu_insecure "$(sbox_sub_bool "$SUB_TU_INSECURE")" \
        --arg an_address "$SUB_AN_ADDRESS" \
        --arg an_port "${SUB_AN_PORT:-0}" \
        --arg an_sni "$SUB_AN_SNI" \
        --argjson an_insecure "$(sbox_sub_bool "$SUB_AN_INSECURE")" \
        --arg argo_address "$SUB_ARGO_ADDRESS" \
        --arg argo_temp "$SUB_ARGO_TEMP" \
        --arg argo_fixed "$SUB_ARGO_FIXED" \
        --arg vm_path_value "$SUB_VM_PATH" \
        '
        def argo_nodes($domain; $label):
            if $domain == "" then []
            else [
                {
                    type: "vmess",
                    tag: ("vmess-tls-argo" + $label + "-" + $host),
                    server: $argo_address,
                    server_port: 443,
                    uuid: $uuid,
                    security: "auto",
                    tls: {
                        enabled: true,
                        server_name: $domain,
                        insecure: false,
                        utls: {enabled: true, fingerprint: "chrome"}
                    },
                    transport: {
                        type: "ws",
                        path: $vm_path_value,
                        headers: {Host: $domain}
                    }
                },
                {
                    type: "vmess",
                    tag: ("vmess-argo" + $label + "-" + $host),
                    server: $argo_address,
                    server_port: 8880,
                    uuid: $uuid,
                    security: "auto",
                    tls: {
                        enabled: false,
                        server_name: $domain,
                        insecure: false,
                        utls: {enabled: true, fingerprint: "chrome"}
                    },
                    transport: {
                        type: "ws",
                        path: $vm_path_value,
                        headers: {Host: $domain}
                    }
                }
            ] end;
        ([
            {
                type: "vless",
                tag: ("vless-" + $host),
                server: $server_ip,
                server_port: ($vl_port | tonumber),
                uuid: $uuid,
                flow: "xtls-rprx-vision",
                tls: {
                    enabled: true,
                    server_name: $vl_sni,
                    utls: {enabled: true, fingerprint: "chrome"},
                    reality: {
                        enabled: true,
                        public_key: $vl_public_key,
                        short_id: $vl_short_id
                    }
                }
            },
            {
                type: "vmess",
                tag: ("vmess-" + $host),
                server: $vm_address,
                server_port: ($vm_port | tonumber),
                uuid: $uuid,
                security: "auto",
                tls: {
                    enabled: $vm_tls,
                    server_name: $vm_host,
                    insecure: false,
                    utls: {enabled: true, fingerprint: "chrome"}
                },
                transport: {
                    type: "ws",
                    path: $vm_path,
                    headers: {Host: $vm_host}
                }
            },
            ({
                type: "hysteria2",
                tag: ("hy2-" + $host),
                server: $hy2_address,
                server_port: ($hy2_port | tonumber),
                password: $uuid,
                tls: {
                    enabled: true,
                    server_name: $hy2_sni,
                    insecure: $hy2_insecure,
                    alpn: ["h3"]
                }
            } + (if ($hy2_hopping | length) > 0
                 then {server_ports: $hy2_hopping} else {} end)),
            {
                type: "tuic",
                tag: ("tuic5-" + $host),
                server: $tu_address,
                server_port: ($tu_port | tonumber),
                uuid: $uuid,
                password: $uuid,
                congestion_control: "bbr",
                udp_relay_mode: "native",
                udp_over_stream: false,
                zero_rtt_handshake: false,
                heartbeat: "10s",
                tls: {
                    enabled: true,
                    server_name: $tu_sni,
                    insecure: $tu_insecure,
                    alpn: ["h3"]
                }
            }
        ]
        + (if ($an_port | tonumber) > 0 then [{
                type: "anytls",
                tag: ("anytls-" + $host),
                server: $an_address,
                server_port: ($an_port | tonumber),
                password: $uuid,
                idle_session_check_interval: "30s",
                idle_session_timeout: "30s",
                min_idle_session: 5,
                tls: {
                    enabled: true,
                    server_name: $an_sni,
                    insecure: $an_insecure
                }
            }] else [] end)
        + argo_nodes($argo_fixed; "固定")
        + argo_nodes($argo_temp; "临时")) as $nodes
        | {
            log: {level: "info", timestamp: true},
            dns: {
                servers: [
                    {
                        type: "fakeip",
                        tag: "fakeip",
                        inet4_range: "198.18.0.0/15",
                        inet6_range: "fc00::/18"
                    },
                    {type: "udp", tag: "dns-cn", server: "223.5.5.5"},
                    {
                        type: "https",
                        tag: "dns-proxy",
                        server: "dns.google",
                        domain_resolver: "dns-cn",
                        detour: "proxy"
                    }
                ],
                rules: [
                    {rule_set: "geosite-cn", server: "dns-cn"},
                    {query_type: ["A", "AAAA"], server: "fakeip"}
                ],
                final: "dns-proxy",
                strategy: "prefer_ipv4",
                cache_capacity: 8192,
                optimistic: {enabled: true, timeout: "1h"},
                timeout: "10s",
                reverse_mapping: true
            },
            inbounds: [
                {
                    type: "tun",
                    tag: "tun-in",
                    address: ["172.19.0.1/30", "fdfe:dcba:9876::1/126"],
                    mtu: 1420,
                    auto_route: true,
                    strict_route: true
                }
            ],
            outbounds: ($nodes + [
                {
                    type: "selector",
                    tag: "proxy",
                    outbounds: (["auto"] + [$nodes[].tag]),
                    default: "auto"
                },
                {
                    type: "urltest",
                    tag: "auto",
                    outbounds: [$nodes[].tag],
                    url: "http://www.gstatic.com/generate_204",
                    interval: "10m",
                    tolerance: 30,
                    idle_timeout: "30m"
                },
                {type: "direct", tag: "direct"}
            ]),
            route: {
                rules: [
                    {inbound: "tun-in", protocol: "dns", action: "hijack-dns"},
                    {clash_mode: "Global", outbound: "proxy"},
                    {ip_is_private: true, outbound: "direct"},
                    {rule_set: "geosite-cn", outbound: "direct"},
                    {rule_set: "geoip-cn", outbound: "direct"},
                    {clash_mode: "Direct", outbound: "direct"},
                    {port: 853, network: ["tcp", "udp"], action: "reject"}
                ],
                rule_set: [
                    {
                        type: "remote",
                        tag: "geosite-cn",
                        format: "binary",
                        url: "https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geosite/cn.srs",
                        download_detour: "direct"
                    },
                    {
                        type: "remote",
                        tag: "geoip-cn",
                        format: "binary",
                        url: "https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@sing/geo/geoip/cn.srs",
                        download_detour: "direct"
                    }
                ],
                final: "proxy",
                auto_detect_interface: true,
                default_domain_resolver: "dns-cn"
            },
            experimental: {
                cache_file: {enabled: true, store_dns: true},
                clash_api: {
                    external_controller: "127.0.0.1:9090",
                    external_ui: "ui",
                    default_mode: "Rule"
                }
            }
        }' >"$tmp" || {
        rm -f "$tmp"
        return 1
    }
    chmod 600 "$tmp"
    mv -f "$tmp" "$state/sbox.json"
}

sbox_sub_yaml_quote() {
    local value="$1"
    value="${value//\'/\'\'}"
    printf "'%s'" "$value"
}

sbox_sub_yaml_argo() {
    local domain="$1" label="$2"
    [[ -n "$domain" ]] || return 0
    local tls_port
    for tls_port in "443 true" "8880 false"; do
        local port="${tls_port%% *}" tls="${tls_port##* }" name
        if [[ "$tls" == "true" ]]; then
            name="vmess-tls-argo$label-$SUB_HOSTNAME"
        else
            name="vmess-argo$label-$SUB_HOSTNAME"
        fi
        printf '  - name: %s\n' "$(sbox_sub_yaml_quote "$name")"
        printf '    type: vmess\n'
        printf '    server: %s\n' "$(sbox_sub_yaml_quote "$SUB_ARGO_ADDRESS")"
        printf '    port: %s\n' "$port"
        printf '    uuid: %s\n' "$(sbox_sub_yaml_quote "$SUB_UUID")"
        printf '    alterId: 0\n    cipher: auto\n    udp: true\n'
        printf '    tls: %s\n' "$tls"
        printf '    servername: %s\n' "$(sbox_sub_yaml_quote "$domain")"
        printf '    network: ws\n    ws-opts:\n'
        printf '      path: %s\n' "$(sbox_sub_yaml_quote "$SUB_VM_PATH")"
        printf '      headers:\n        Host: %s\n' "$(sbox_sub_yaml_quote "$domain")"
    done
}

sbox_sub_mihomo_node_names() {
    printf '%s\n' "vless-reality-vision-$SUB_HOSTNAME" \
        "vmess-ws-$SUB_HOSTNAME" "hysteria2-$SUB_HOSTNAME" "tuic5-$SUB_HOSTNAME"
    if [[ -n "$SUB_AN_PORT" ]]; then
        printf '%s\n' "anytls-$SUB_HOSTNAME"
    fi
    if [[ -n "$SUB_ARGO_FIXED" ]]; then
        printf '%s\n' "vmess-tls-argo固定-$SUB_HOSTNAME" "vmess-argo固定-$SUB_HOSTNAME"
    fi
    if [[ -n "$SUB_ARGO_TEMP" ]]; then
        printf '%s\n' "vmess-tls-argo临时-$SUB_HOSTNAME" "vmess-argo临时-$SUB_HOSTNAME"
    fi
}

sbox_sub_generate_mihomo_client() {
    local state="$1" tmp name range ports=""
    tmp="$(mktemp "$state/.clmi.XXXXXX")" || return 1
    {
        cat <<'YAML'
port: 7890
allow-lan: true
mode: rule
log-level: info
unified-delay: true
dns:
  enable: true
  listen: 0.0.0.0:1053
  ipv6: true
  prefer-h3: false
  respect-rules: true
  use-system-hosts: false
  cache-algorithm: arc
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
  fake-ip-filter:
    - '+.lan'
    - '+.local'
    - 'dns.msftncsi.com'
    - 'www.msftncsi.com'
    - 'localhost.ptlogin2.qq.com'
    - 'localhost.sec.qq.com'
    - '+.in-addr.arpa'
    - '+.ip6.arpa'
    - 'time.*.com'
    - 'time.*.gov'
    - 'pool.ntp.org'
    - 'work.weixin.qq.com'
  default-nameserver:
    - 223.5.5.5
    - 119.29.29.29
  nameserver:
    - https://1.1.1.1/dns-query
    - https://8.8.8.8/dns-query
  proxy-server-nameserver:
    - https://223.5.5.5/dns-query
    - https://doh.pub/dns-query
proxies:
YAML
        printf '  - name: %s\n' "$(sbox_sub_yaml_quote "vless-reality-vision-$SUB_HOSTNAME")"
        printf '    type: vless\n'
        printf '    server: %s\n' "$(sbox_sub_yaml_quote "$SUB_SERVER_IP")"
        printf '    port: %s\n' "$SUB_VL_PORT"
        printf '    uuid: %s\n' "$(sbox_sub_yaml_quote "$SUB_UUID")"
        printf '    network: tcp\n    udp: true\n    tls: true\n'
        printf '    flow: xtls-rprx-vision\n'
        printf '    servername: %s\n' "$(sbox_sub_yaml_quote "$SUB_VL_SNI")"
        printf '    reality-opts:\n'
        printf '      public-key: %s\n' "$(sbox_sub_yaml_quote "$SUB_VL_PUBLIC_KEY")"
        printf '      short-id: %s\n' "$(sbox_sub_yaml_quote "$SUB_VL_SHORT_ID")"
        printf '    client-fingerprint: chrome\n'

        printf '  - name: %s\n' "$(sbox_sub_yaml_quote "vmess-ws-$SUB_HOSTNAME")"
        printf '    type: vmess\n'
        printf '    server: %s\n' "$(sbox_sub_yaml_quote "$SUB_VM_ADDRESS")"
        printf '    port: %s\n' "$SUB_VM_PORT"
        printf '    uuid: %s\n' "$(sbox_sub_yaml_quote "$SUB_UUID")"
        printf '    alterId: 0\n    cipher: auto\n    udp: true\n'
        printf '    tls: %s\n' "$(sbox_sub_bool "$SUB_VM_TLS")"
        printf '    servername: %s\n' "$(sbox_sub_yaml_quote "$SUB_VM_HOST")"
        printf '    network: ws\n    ws-opts:\n'
        printf '      path: %s\n' "$(sbox_sub_yaml_quote "$SUB_VM_PATH")"
        printf '      headers:\n        Host: %s\n' "$(sbox_sub_yaml_quote "$SUB_VM_HOST")"

        printf '  - name: %s\n' "$(sbox_sub_yaml_quote "hysteria2-$SUB_HOSTNAME")"
        printf '    type: hysteria2\n'
        printf '    server: %s\n' "$(sbox_sub_yaml_quote "$SUB_HY2_ADDRESS")"
        printf '    port: %s\n' "$SUB_HY2_PORT"
        if [[ -n "$SUB_HY2_HOPPING" ]]; then
            while IFS= read -r range; do
                [[ -n "$range" ]] || continue
                ports+="${ports:+,}${range//:/-}"
            done <<<"$SUB_HY2_HOPPING"
            printf '    ports: %s\n' "$(sbox_sub_yaml_quote "$ports")"
        fi
        printf '    password: %s\n' "$(sbox_sub_yaml_quote "$SUB_UUID")"
        printf '    alpn:\n      - h3\n'
        printf '    sni: %s\n' "$(sbox_sub_yaml_quote "$SUB_HY2_SNI")"
        if [[ -n "$SUB_HY2_PIN" ]]; then
            printf '    fingerprint: %s\n' "$(sbox_sub_yaml_quote "$SUB_HY2_PIN")"
            printf '    skip-cert-verify: false\n'
        else
            printf '    skip-cert-verify: %s\n' "$(sbox_sub_bool "$SUB_HY2_INSECURE")"
        fi
        printf '    fast-open: true\n'

        printf '  - name: %s\n' "$(sbox_sub_yaml_quote "tuic5-$SUB_HOSTNAME")"
        printf '    type: tuic\n'
        printf '    server: %s\n' "$(sbox_sub_yaml_quote "$SUB_TU_ADDRESS")"
        printf '    port: %s\n' "$SUB_TU_PORT"
        printf '    uuid: %s\n' "$(sbox_sub_yaml_quote "$SUB_UUID")"
        printf '    password: %s\n' "$(sbox_sub_yaml_quote "$SUB_UUID")"
        printf '    alpn:\n      - h3\n'
        printf '    disable-sni: %s\n' "$(sbox_sub_bool "$SUB_TU_INSECURE")"
        printf '    reduce-rtt: true\n    udp-relay-mode: native\n'
        printf '    congestion-controller: bbr\n'
        printf '    sni: %s\n' "$(sbox_sub_yaml_quote "$SUB_TU_SNI")"
        printf '    skip-cert-verify: %s\n' "$(sbox_sub_bool "$SUB_TU_INSECURE")"

        if [[ -n "$SUB_AN_PORT" ]]; then
            printf '  - name: %s\n' "$(sbox_sub_yaml_quote "anytls-$SUB_HOSTNAME")"
            printf '    type: anytls\n'
            printf '    server: %s\n' "$(sbox_sub_yaml_quote "$SUB_AN_ADDRESS")"
            printf '    port: %s\n' "$SUB_AN_PORT"
            printf '    password: %s\n' "$(sbox_sub_yaml_quote "$SUB_UUID")"
            printf '    client-fingerprint: chrome\n    udp: true\n'
            printf '    idle-session-check-interval: 30\n'
            printf '    idle-session-timeout: 30\n'
            printf '    sni: %s\n' "$(sbox_sub_yaml_quote "$SUB_AN_SNI")"
            printf '    skip-cert-verify: %s\n' "$(sbox_sub_bool "$SUB_AN_INSECURE")"
        fi

        sbox_sub_yaml_argo "$SUB_ARGO_FIXED" "固定"
        sbox_sub_yaml_argo "$SUB_ARGO_TEMP" "临时"

        printf 'proxy-groups:\n'
        printf '  - name: %s\n' "$(sbox_sub_yaml_quote "负载均衡")"
        printf '    type: load-balance\n'
        printf '    url: https://www.gstatic.com/generate_204\n'
        printf '    interval: 300\n    strategy: round-robin\n    proxies:\n'
        while IFS= read -r name; do
            printf '      - %s\n' "$(sbox_sub_yaml_quote "$name")"
        done < <(sbox_sub_mihomo_node_names)
        printf '  - name: %s\n' "$(sbox_sub_yaml_quote "自动选择")"
        printf '    type: url-test\n'
        printf '    url: https://www.gstatic.com/generate_204\n'
        printf '    interval: 300\n    tolerance: 50\n    proxies:\n'
        while IFS= read -r name; do
            printf '      - %s\n' "$(sbox_sub_yaml_quote "$name")"
        done < <(sbox_sub_mihomo_node_names)
        printf '  - name: %s\n' "$(sbox_sub_yaml_quote "🌍选择代理节点")"
        printf '    type: select\n    proxies:\n'
        printf '      - %s\n' "$(sbox_sub_yaml_quote "负载均衡")"
        printf '      - %s\n' "$(sbox_sub_yaml_quote "自动选择")"
        printf '      - DIRECT\n'
        while IFS= read -r name; do
            printf '      - %s\n' "$(sbox_sub_yaml_quote "$name")"
        done < <(sbox_sub_mihomo_node_names)
        cat <<'YAML'
rules:
  - GEOIP,LAN,DIRECT
  - GEOSITE,CN,DIRECT
  - GEOIP,CN,DIRECT
  - MATCH,🌍选择代理节点
YAML
    } >"$tmp" || {
        rm -f "$tmp"
        return 1
    }
    chmod 600 "$tmp"
    mv -f "$tmp" "$state/clmi.yaml"
}

sub_generate_clients() {
    local state
    sbox_sub_load || return 1
    state="$(sbox_sub_state_dir)"
    sbox_sub_ensure_state || return 1
    sbox_sub_generate_singbox_client "$state" || return 1
    sbox_sub_generate_mihomo_client "$state" || return 1
    return 0
}

sub_refresh() {
    sub_generate_links || return 1
    sub_generate_clients || return 1
    sub_generate_aggregate || return 1
    sbox_sub_info "节点链接、客户端配置与聚合订阅已刷新"
}

sbox_sub_valid_address() {
    [[ "$1" =~ ^[A-Za-z0-9._-]+$ || "$1" =~ ^\[?[0-9A-Fa-f:]+\]?$ ]]
}

sbox_sub_maybe_refresh() {
    if [[ "${SBOX_SUB_NO_REFRESH:-0}" == "1" ]]; then
        return 0
    fi
    if [[ -f "$(sbox_sub_server_config)" ]]; then
        sub_refresh >/dev/null
    else
        sbox_sub_info "已保存，服务端配置就绪后刷新节点生效"
    fi
}

sub_cdn_show() {
    local state
    state="$(sbox_sub_state_dir)"
    cat <<'EOF'
推荐 CDN 优选域名:
  cloudflare-ech.com
  www.visa.com.sg
  www.wto.org
  www.shopify.com
  yg1.ygkkk.dpdns.org (末位数字可换 1-13)
恢复默认: 主节点优选填 VPS IP 或解析域名，host/sni 填 www.bing.com 或解析域名。
EOF
    printf '当前 host/sni: %s\n' "$(sbox_sub_cdn_host)"
    printf '当前主节点优选: %s\n' "$(sbox_sub_cdn_local_address)"
    printf '当前 Argo 优选: %s\n' "$(sbox_sub_cdn_argo_address)"
    printf '状态文件: %s\n' "$state/cfymjx.txt, $state/cfvmadd_local.txt, $state/cfvmadd_argo.txt"
}

sub_cdn_set_local() {
    local address="${1:-}" host="${2:-}" state
    state="$(sbox_sub_state_dir)"
    if [[ -z "$address" ]] || ! sbox_sub_valid_address "$address"; then
        sbox_sub_err "优选地址不能为空，且只能是 IP 或域名"
        return 1
    fi
    sbox_sub_ensure_state || return 1
    if [[ -n "$host" ]]; then
        if ! sbox_sub_valid_address "$host"; then
            sbox_sub_err "host/sni 只能是域名"
            return 1
        fi
        printf '%s\n' "$host" | sbox_sub_write_secret "$state/cfymjx.txt" || return 1
    elif [[ ! -s "$state/cfymjx.txt" ]]; then
        sbox_sub_info "提示: 尚未设置客户端 host/sni (VPS IP 解析到的 CF 域名)，可用 cdn set-local <优选> <host> 一并设置"
    fi
    printf '%s\n' "$address" | sbox_sub_write_secret "$state/cfvmadd_local.txt" || return 1
    sbox_sub_maybe_refresh || return 1
    sbox_sub_info "主节点 CDN 优选已设置为: $address"
}

sub_cdn_reset_host() {
    local state
    state="$(sbox_sub_state_dir)"
    rm -f "$state/cfymjx.txt"
    sbox_sub_maybe_refresh || return 1
    sbox_sub_info "host/sni 已重置，可重新设置主节点优选"
}

sub_cdn_set_argo() {
    local address="${1:-}" state
    state="$(sbox_sub_state_dir)"
    if [[ -z "$address" ]] || ! sbox_sub_valid_address "$address"; then
        sbox_sub_err "Argo 优选地址不能为空，且只能是 IP 或域名"
        return 1
    fi
    sbox_sub_ensure_state || return 1
    printf '%s\n' "$address" | sbox_sub_write_secret "$state/cfvmadd_argo.txt" || return 1
    sbox_sub_maybe_refresh || return 1
    sbox_sub_info "Argo CDN 优选已设置为: $address"
}

sbox_sub_valid_port() {
    [[ "$1" =~ ^[0-9]+$ ]] && ((10#$1 >= 1 && 10#$1 <= 65535))
}

sbox_sub_random_port() {
    if command -v shuf >/dev/null 2>&1; then
        shuf -i 10000-65535 -n 1
    else
        awk 'BEGIN { srand(); print 10000 + int(rand() * 55536) }'
    fi
}

sbox_sub_port_in_use() {
    local port="$1"
    if command -v ss >/dev/null 2>&1; then
        ss -lntup 2>/dev/null | grep -Eq "[:.]${port}[[:space:]]"
    else
        return 1
    fi
}

sbox_sub_local_stop() {
    local state pid
    state="$(sbox_sub_state_dir)"
    if [[ -f "$state/subhttpd.pid" ]]; then
        pid="$(sbox_sub_read_file "$state/subhttpd.pid")"
        if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null || true
            sleep 1
            kill -9 "$pid" 2>/dev/null || true
        fi
        rm -f "$state/subhttpd.pid"
    fi
    if command -v pgrep >/dev/null 2>&1; then
        local extra
        for extra in $(pgrep -f "^(busybox|busybox-extras|python3) .*websbox" 2>/dev/null || true); do
            if [[ "$extra" != "$$" && "$extra" != "$PPID" ]]; then
                kill "$extra" 2>/dev/null || true
            fi
        done
    fi
    return 0
}

sbox_sub_local_autostart() {
    local state="$1" port="$2" webroot="$3" line current
    if [[ "${SBOX_AUTOSTART:-1}" == "0" ]]; then
        return 0
    fi
    if command -v busybox-extras >/dev/null 2>&1; then
        line="busybox-extras httpd -p $port -h $webroot"
    elif command -v busybox >/dev/null 2>&1; then
        line="busybox httpd -p $port -h $webroot"
    else
        line="nohup python3 -m http.server $port --bind 0.0.0.0 --directory $webroot >/dev/null 2>&1 &"
    fi
    if [[ -n "${SBOX_LOCALD_DIR:-}" ]] || { command -v apk >/dev/null 2>&1 && [[ -d /etc/local.d ]]; }; then
        local locald="${SBOX_LOCALD_DIR:-/etc/local.d}"
        mkdir -p "$locald" 2>/dev/null || return 0
        {
            printf '#!/bin/sh\nsleep 10\n%s\n' "$line"
        } >"$locald/alpinesub.start" 2>/dev/null || return 0
        chmod +x "$locald/alpinesub.start" 2>/dev/null || true
        if command -v rc-update >/dev/null 2>&1; then
            rc-update add local default >/dev/null 2>&1 || true
        fi
        return 0
    fi
    if command -v crontab >/dev/null 2>&1; then
        current="$(crontab -l 2>/dev/null | grep -v 'sbox-subscription' || true)"
        {
            if [[ -n "$current" ]]; then
                printf '%s\n' "$current"
            fi
            printf '@reboot sleep 10 && %s # sbox-subscription\n' "$line"
        } | crontab - 2>/dev/null || true
    fi
    return 0
}

sbox_sub_local_remove_autostart() {
    local locald="${SBOX_LOCALD_DIR:-/etc/local.d}" current
    rm -f "$locald/alpinesub.start" 2>/dev/null || true
    if command -v crontab >/dev/null 2>&1; then
        current="$(crontab -l 2>/dev/null | grep -v 'sbox-subscription' || true)"
        printf '%s\n' "$current" | crontab - 2>/dev/null || true
    fi
    return 0
}

sub_local_urls() {
    local state token port ip
    state="$(sbox_sub_state_dir)"
    token="$(sbox_sub_read_file "$state/subtoken.log")"
    port="$(sbox_sub_read_file "$state/subport.log")"
    if [[ -z "$token" || -z "$port" ]]; then
        sbox_sub_err "本地 IP 订阅未安装"
        return 1
    fi
    ip="$(sbox_sub_bracket "$(sbox_sub_server_address_plain)")"
    printf 'sing-box 订阅: http://%s:%s/%s/sbox.json\n' "$ip" "$port" "$token"
    printf 'mihomo 订阅:   http://%s:%s/%s/clmi.yaml\n' "$ip" "$port" "$token"
    printf '聚合订阅:      http://%s:%s/%s/jhsub.txt\n' "$ip" "$port" "$token"
    printf '聚合订阅(b64): http://%s:%s/%s/jhsub.b64.txt\n' "$ip" "$port" "$token"
}

sub_local_install() {
    local token="${1:-}" port="${2:-}" state webroot attempt
    state="$(sbox_sub_state_dir)"
    sbox_sub_ensure_state || return 1
    if [[ -z "$token" ]]; then
        token="$(sbox_sub_read_file "$state/subtoken.log")"
    fi
    if [[ -z "$token" && -f "$(sbox_sub_server_config)" ]]; then
        token="$(sbox_sub_jq '.inbounds[0].users[0].uuid // ""')"
    fi
    if [[ ! "$token" =~ ^[A-Za-z0-9._~-]{8,128}$ ]]; then
        sbox_sub_err "订阅路径密码须为 8-128 位字母、数字或 . _ ~ -"
        return 1
    fi
    if [[ -z "$port" ]]; then
        port="$(sbox_sub_read_file "$state/subport.log")"
    fi
    if [[ -z "$port" ]]; then
        port="$(sbox_sub_random_port)"
    fi
    if ! sbox_sub_valid_port "$port"; then
        sbox_sub_err "订阅端口无效: $port"
        return 1
    fi
    if [[ ! -s "$state/jhsub.txt" ]]; then
        sub_refresh >/dev/null || return 1
    fi
    sbox_sub_local_stop
    if sbox_sub_port_in_use "$port"; then
        sbox_sub_err "端口已被占用: $port"
        return 1
    fi
    webroot="$state/websbox"
    rm -rf "$webroot"
    mkdir -p "$webroot/$token" || return 1
    chmod 755 "$webroot" "$webroot/$token"
    local file
    for file in clmi.yaml sbox.json jhsub.txt jhsub.b64.txt; do
        ln -s "$state/$file" "$webroot/$token/$file" || return 1
    done
    printf '%s\n' "$token" | sbox_sub_write_secret "$state/subtoken.log" || return 1
    printf '%s\n' "$port" | sbox_sub_write_secret "$state/subport.log" || return 1
    if command -v busybox-extras >/dev/null 2>&1; then
        nohup busybox-extras httpd -f -p "$port" -h "$webroot" \
            >"$state/subhttpd.log" 2>&1 &
    elif command -v busybox >/dev/null 2>&1; then
        nohup busybox httpd -f -p "$port" -h "$webroot" \
            >"$state/subhttpd.log" 2>&1 &
    elif command -v python3 >/dev/null 2>&1; then
        nohup python3 -m http.server "$port" --bind 0.0.0.0 \
            --directory "$webroot" >"$state/subhttpd.log" 2>&1 &
    else
        sbox_sub_err "缺少 busybox httpd 或 python3，无法启动本地订阅服务"
        return 1
    fi
    printf '%s\n' "$!" >"$state/subhttpd.pid"
    chmod 600 "$state/subhttpd.pid"
    for attempt in 1 2 3 4 5; do
        if curl -fsS --max-time 2 "http://127.0.0.1:$port/$token/jhsub.txt" >/dev/null 2>&1; then
            break
        fi
        if [[ "$attempt" == "5" ]]; then
            sbox_sub_err "本地订阅服务启动失败，日志: $state/subhttpd.log"
            sbox_sub_local_stop
            return 1
        fi
        sleep 1
    done
    sbox_sub_local_autostart "$state" "$port" "$webroot"
    sbox_sub_info "本地 IP 订阅已启动 (明文 HTTP，仅靠路径密码保密)"
    sub_local_urls
}

sub_local_set_token() {
    local state port
    state="$(sbox_sub_state_dir)"
    port="$(sbox_sub_read_file "$state/subport.log")"
    sub_local_install "${1:-}" "$port"
}

sub_local_set_port() {
    local state token
    state="$(sbox_sub_state_dir)"
    token="$(sbox_sub_read_file "$state/subtoken.log")"
    sub_local_install "$token" "${1:-}"
}

sub_local_status() {
    local state pid
    state="$(sbox_sub_state_dir)"
    pid="$(sbox_sub_read_file "$state/subhttpd.pid")"
    if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
        sbox_sub_info "本地 IP 订阅运行中 (pid $pid)"
        sub_local_urls
    else
        sbox_sub_info "本地 IP 订阅未运行"
        return 1
    fi
}

sub_local_uninstall() {
    local state
    state="$(sbox_sub_state_dir)"
    sbox_sub_local_stop
    sbox_sub_local_remove_autostart
    rm -rf "$state/websbox"
    sbox_sub_info "本地 IP 订阅已卸载 (路径密码与端口记录保留)"
}

sbox_sub_prompt() {
    local label="$1" secret="${2:-0}" value=""
    if [[ "$secret" == "1" ]]; then
        read -r -s -p "$label" value
        printf '\n' >&2
    else
        read -r -p "$label" value
    fi
    printf '%s' "$value"
}

sbox_sub_gitlab_meta_get() {
    local key="$1" state
    state="$(sbox_sub_state_dir)"
    if [[ -f "$state/gitlab.meta" ]]; then
        awk -F= -v k="$key" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "$state/gitlab.meta"
    fi
}

sbox_sub_gitlab_copy_files() {
    local state="$1" repo="$2" file
    mkdir -p "$repo" || return 1
    for file in sbox.json clmi.yaml jhsub.txt; do
        if [[ ! -s "$state/$file" ]]; then
            sbox_sub_err "缺少订阅文件: $state/$file，请先刷新节点"
            return 1
        fi
        cp "$state/$file" "$repo/$file" || return 1
        chmod 600 "$repo/$file"
    done
}

sbox_sub_gitlab_push_repo() {
    local state="$1" repo="$2" branch="$3" target="main"
    if [[ -n "$branch" ]]; then
        target="main:$branch"
    fi
    # The token reaches git through askpass so it never lands in .git/config
    # or the process list.
    cat >"$state/gitlab-askpass.sh" <<EOF
#!/bin/sh
cat "$state/gitlabtoken.txt"
EOF
    chmod 700 "$state/gitlab-askpass.sh"
    GIT_ASKPASS="$state/gitlab-askpass.sh" GIT_TERMINAL_PROMPT=0 \
        git -C "$repo" push -f origin "$target"
}

sbox_sub_gitlab_write_links() {
    local state="$1" username="$2" project="$3" branch="$4" token host project_id base
    token="$(sbox_sub_read_file "$state/gitlabtoken.txt")"
    host="${SBOX_GITLAB_HOST:-gitlab.com}"
    project_id="$(sbox_sub_urlencode "$username/$project")"
    base="https://$host/api/v4/projects/$project_id/repository/files"
    local ref="${branch:-main}" file link
    for file in sbox.json clmi.yaml jhsub.txt; do
        link="$base/$(sbox_sub_urlencode "$file")/raw?ref=$(sbox_sub_urlencode "$ref")"
        link+="&private_token=$(sbox_sub_urlencode "$token")"
        case "$file" in
        sbox.json)
            printf '%s\n' "$link" | sbox_sub_write_secret "$state/sing_box_gitlab.txt"
            ;;
        clmi.yaml)
            printf '%s\n' "$link" | sbox_sub_write_secret "$state/clash_meta_gitlab.txt"
            ;;
        jhsub.txt)
            printf '%s\n' "$link" | sbox_sub_write_secret "$state/jh_sub_gitlab.txt"
            ;;
        esac
    done
}

sub_gitlab_setup() {
    local email="${1:-}" token="${2:-}" username="${3:-}" project="${4:-}" branch="${5:-}"
    local state repo host remote
    state="$(sbox_sub_state_dir)"
    repo="$state/gitlab-sub"
    sbox_sub_require git jq || return 1
    sbox_sub_ensure_state || return 1
    if [[ -z "$email" && -t 0 ]]; then
        email="$(sbox_sub_prompt 'GitLab 登录邮箱: ')"
    fi
    if [[ -z "$token" && -t 0 ]]; then
        token="$(sbox_sub_prompt 'GitLab 访问令牌: ' 1)"
    fi
    if [[ -z "$username" && -t 0 ]]; then
        username="$(sbox_sub_prompt 'GitLab 用户名: ')"
    fi
    if [[ -z "$project" && -t 0 ]]; then
        project="$(sbox_sub_prompt 'GitLab 项目名: ')"
    fi
    if [[ $# -lt 5 && -t 0 ]]; then
        branch="$(sbox_sub_prompt '分支名 (回车使用 main，多台 VPS 靠分支区分): ')"
    fi
    if [[ -z "$email" || -z "$token" || -z "$username" || -z "$project" ]]; then
        sbox_sub_err "用法: gitlab setup <邮箱> <令牌> <用户名> <项目> [分支]"
        return 1
    fi
    if [[ -n "$branch" && ! "$branch" =~ ^[A-Za-z0-9._/-]+$ ]]; then
        sbox_sub_err "分支名无效: $branch"
        return 1
    fi
    if [[ ! -s "$state/jhsub.txt" ]]; then
        sub_refresh >/dev/null || return 1
    fi
    printf '%s\n' "$token" | sbox_sub_write_secret "$state/gitlabtoken.txt" || return 1
    {
        printf 'email=%s\n' "$email"
        printf 'username=%s\n' "$username"
        printf 'project=%s\n' "$project"
        printf 'branch=%s\n' "$branch"
    } | sbox_sub_write_secret "$state/gitlab.meta" || return 1
    if [[ -n "$branch" ]]; then
        printf ':%s\n' "$branch" | sbox_sub_write_secret "$state/gitlab_ml_ml" || return 1
    else
        rm -f "$state/gitlab_ml_ml"
    fi
    rm -rf "$repo"
    mkdir -p "$repo" || return 1
    chmod 700 "$repo"
    sbox_sub_gitlab_copy_files "$state" "$repo" || return 1
    git -C "$repo" init -q -b main 2>/dev/null || {
        git -C "$repo" init -q || return 1
        git -C "$repo" symbolic-ref HEAD refs/heads/main || return 1
    }
    git -C "$repo" config user.email "$email"
    git -C "$repo" config user.name "$username"
    host="${SBOX_GITLAB_HOST:-gitlab.com}"
    remote="${SBOX_GITLAB_REMOTE_URL:-https://oauth2@$host/$username/$project.git}"
    git -C "$repo" remote add origin "$remote" || return 1
    git -C "$repo" add sbox.json clmi.yaml jhsub.txt || return 1
    git -C "$repo" commit -q -m "sbox subscription $(date '+%Y-%m-%d %H:%M:%S')" || return 1
    if ! sbox_sub_gitlab_push_repo "$state" "$repo" "$branch"; then
        sbox_sub_err "GitLab 推送失败，请检查令牌权限与项目设置"
        return 1
    fi
    sbox_sub_gitlab_write_links "$state" "$username" "$project" "$branch" || return 1
    sbox_sub_info "GitLab 订阅已设置"
    sub_gitlab_show
}

sub_gitlab_push() {
    local state repo branch username project
    state="$(sbox_sub_state_dir)"
    repo="$state/gitlab-sub"
    if [[ ! -d "$repo/.git" ]]; then
        sbox_sub_err "未设置 GitLab 订阅"
        return 1
    fi
    branch="$(sbox_sub_gitlab_meta_get branch)"
    username="$(sbox_sub_gitlab_meta_get username)"
    project="$(sbox_sub_gitlab_meta_get project)"
    sub_refresh >/dev/null || return 1
    sbox_sub_gitlab_copy_files "$state" "$repo" || return 1
    git -C "$repo" add sbox.json clmi.yaml jhsub.txt || return 1
    if ! git -C "$repo" diff --cached --quiet; then
        git -C "$repo" commit -q -m "sbox subscription $(date '+%Y-%m-%d %H:%M:%S')" || return 1
    fi
    if ! sbox_sub_gitlab_push_repo "$state" "$repo" "$branch"; then
        sbox_sub_err "GitLab 推送失败"
        return 1
    fi
    sbox_sub_gitlab_write_links "$state" "$username" "$project" "$branch" || return 1
    sbox_sub_info "GitLab 订阅已更新"
    sub_gitlab_show
}

sub_gitlab_show() {
    local state file title
    state="$(sbox_sub_state_dir)"
    local -a entries=(
        "Sing-box 订阅 (SFA/SFW/SFI):sing_box_gitlab.txt"
        "Mihomo 订阅:clash_meta_gitlab.txt"
        "聚合订阅:jh_sub_gitlab.txt"
    )
    local entry shown=0
    for entry in "${entries[@]}"; do
        title="${entry%%:*}"
        file="${entry#*:}"
        if [[ -s "$state/$file" ]]; then
            shown=1
            printf '\n%s\n%s\n' "$title" "$(cat "$state/$file")"
            if [[ "$file" != "jh_sub_gitlab.txt" ]] && command -v qrencode >/dev/null 2>&1; then
                qrencode -t ANSIUTF8 <"$state/$file"
            fi
        fi
    done
    if [[ "$shown" == "0" ]]; then
        sbox_sub_err "未设置 GitLab 订阅"
        return 1
    fi
    sbox_sub_info "可在网页打开链接自检内容"
}

sub_tg_setup() {
    local token="${1:-}" chat_id="${2:-}" state
    state="$(sbox_sub_state_dir)"
    sbox_sub_ensure_state || return 1
    if [[ -z "$token" && -t 0 ]]; then
        token="$(sbox_sub_prompt 'Telegram 机器人 Token: ' 1)"
    fi
    if [[ -z "$chat_id" && -t 0 ]]; then
        chat_id="$(sbox_sub_prompt 'Telegram 用户 ID: ')"
    fi
    if [[ ! "$token" =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]]; then
        sbox_sub_err "机器人 Token 格式无效"
        return 1
    fi
    if [[ ! "$chat_id" =~ ^-?[0-9]+$ && ! "$chat_id" =~ ^@[A-Za-z0-9_]+$ ]]; then
        sbox_sub_err "用户 ID 格式无效"
        return 1
    fi
    printf '%s\n' "$token" | sbox_sub_write_secret "$state/tg_token.txt" || return 1
    printf '%s\n' "$chat_id" | sbox_sub_write_secret "$state/tg_chat_id.txt" || return 1
    sbox_sub_info "Telegram 通知已设置，请确保已向机器人发送过 /start"
}

sub_tg_status() {
    local state token chat_id
    state="$(sbox_sub_state_dir)"
    token="$(sbox_sub_read_file "$state/tg_token.txt")"
    chat_id="$(sbox_sub_read_file "$state/tg_chat_id.txt")"
    if [[ -z "$token" || -z "$chat_id" ]]; then
        sbox_sub_info "Telegram 通知未设置"
        return 1
    fi
    printf 'Telegram 通知已设置 (Token %s..., 用户 ID %s)\n' "${token:0:6}" "$chat_id"
}

sbox_sub_html_escape() {
    local text="$1"
    text="${text//&/&amp;}"
    text="${text//</&lt;}"
    text="${text//>/&gt;}"
    printf '%s' "$text"
}

sbox_sub_tg_post() {
    local token="$1" chat_id="$2" text="$3" base response
    base="${SBOX_TG_API_BASE:-https://api.telegram.org}"
    response="$(curl -fsS --max-time 20 -X POST "$base/bot$token/sendMessage" \
        --data-urlencode "chat_id=$chat_id" \
        --data-urlencode "text=$text" \
        --data-urlencode "parse_mode=HTML" \
        --data-urlencode "disable_web_page_preview=true" 2>/dev/null)"
    [[ "$response" == *'"ok":true'* || "$response" == *'"ok": true'* ]]
}

# Split a long file into line-aligned chunks under Telegram's size limit.
sbox_sub_chunks() {
    local file="$1" limit="${2:-3000}"
    awk -v limit="$limit" '
        {
            if (length(buf) + length($0) + 1 > limit && buf != "") {
                print buf
                printf "%c", 30
                buf = ""
            }
            buf = buf $0 "\n"
        }
        END { if (buf != "") print buf }
    ' "$file"
}

sub_tg_send() {
    local state token chat_id failures=0 sent=0
    state="$(sbox_sub_state_dir)"
    token="$(sbox_sub_read_file "$state/tg_token.txt")"
    chat_id="$(sbox_sub_read_file "$state/tg_chat_id.txt")"
    if [[ -z "$token" || -z "$chat_id" ]]; then
        sbox_sub_err "未设置 Telegram 通知"
        return 1
    fi
    sbox_sub_require curl || return 1
    if [[ "${1:-}" != "--no-refresh" ]]; then
        sub_refresh >/dev/null || return 1
    fi
    local -a messages=()
    local file title entry
    local -a entries=(
        "Vless-reality 分享链接 (v2rayN/Throne):vl_reality.txt"
        "Vmess-ws 分享链接:vm_ws.txt"
        "Vmess Argo 临时域名分享链接:vm_ws_argols.txt"
        "Vmess Argo 固定域名分享链接:vm_ws_argogd.txt"
        "Vmess-ws-tls 分享链接:vm_ws_tls.txt"
        "Hysteria2 分享链接:hy2.txt"
        "Tuic5 分享链接 (Throne):tuic5.txt"
        "Anytls 分享链接:an.txt"
    )
    for entry in "${entries[@]}"; do
        title="${entry%%:*}"
        file="${entry#*:}"
        if [[ -s "$state/$file" ]]; then
            messages+=("<b>$(sbox_sub_html_escape "$title")</b>"$'\n'"<code>$(sbox_sub_html_escape "$(cat "$state/$file")")</code>")
        fi
    done
    if [[ -s "$state/sing_box_gitlab.txt" ]]; then
        messages+=("<b>Sing-box GitLab 订阅 (SFA/SFW/SFI)</b>"$'\n'"<code>$(sbox_sub_html_escape "$(cat "$state/sing_box_gitlab.txt")")</code>")
    elif [[ -s "$state/sbox.json" ]]; then
        local chunk first=1
        while IFS= read -r -d $'\036' chunk || [[ -n "$chunk" ]]; do
            if [[ "$first" == "1" ]]; then
                messages+=("<b>Sing-box 客户端配置</b>"$'\n'"<code>$(sbox_sub_html_escape "$chunk")</code>")
                first=0
            else
                messages+=("<code>$(sbox_sub_html_escape "$chunk")</code>")
            fi
        done < <(sbox_sub_chunks "$state/sbox.json")
    fi
    if [[ -s "$state/clash_meta_gitlab.txt" ]]; then
        messages+=("<b>Mihomo GitLab 订阅</b>"$'\n'"<code>$(sbox_sub_html_escape "$(cat "$state/clash_meta_gitlab.txt")")</code>")
    elif [[ -s "$state/clmi.yaml" ]]; then
        local chunk first=1
        while IFS= read -r -d $'\036' chunk || [[ -n "$chunk" ]]; do
            if [[ "$first" == "1" ]]; then
                messages+=("<b>Mihomo 客户端配置</b>"$'\n'"<code>$(sbox_sub_html_escape "$chunk")</code>")
                first=0
            else
                messages+=("<code>$(sbox_sub_html_escape "$chunk")</code>")
            fi
        done < <(sbox_sub_chunks "$state/clmi.yaml")
    fi
    if [[ -s "$state/jhsub.txt" ]]; then
        messages+=("<b>聚合节点 (Throne)</b>"$'\n'"<code>$(sbox_sub_html_escape "$(cat "$state/jhsub.txt")")</code>")
    fi
    local message
    for message in "${messages[@]}"; do
        sent=$((sent + 1))
        if ! sbox_sub_tg_post "$token" "$chat_id" "$message"; then
            failures=$((failures + 1))
            sbox_sub_err "第 $sent 条 Telegram 消息发送失败"
        fi
    done
    if [[ "$failures" -gt 0 ]]; then
        sbox_sub_err "TG 推送完成，$failures/$sent 条失败，请检查 Token、用户 ID 与网络"
        return 1
    fi
    sbox_sub_info "TG 推送成功 ($sent 条)"
}

sbox_sub_usage() {
    cat <<'EOF'
用法: subscription.sh <命令> [参数]

  refresh                     刷新链接、客户端配置与聚合订阅
  links                       生成五协议分享链接
  clients                     生成 sing-box / mihomo 客户端配置
  aggregate                   生成聚合订阅
  show [--qr]                 查看分享链接
  cdn show                    查看 CDN 优选设置与推荐域名
  cdn set-local <优选> [host] 设置主节点 CDN 优选地址
  cdn reset-host              重置 host/sni
  cdn set-argo <优选>         设置 Argo 节点 CDN 优选地址
  local install [密码] [端口] 安装/重置本地 IP 订阅
  local set-token <密码>      更换订阅路径密码
  local set-port <端口>       更换订阅端口
  local status|urls|uninstall 本地订阅状态/地址/卸载
  gitlab setup <邮箱> <令牌> <用户名> <项目> [分支]
  gitlab push|show            更新/查看 GitLab 订阅
  tg setup <Token> <用户ID>   设置 Telegram 通知
  tg send [--no-refresh]      推送节点到 Telegram
  tg status                   查看 Telegram 设置状态
EOF
}

sbox_sub_main() {
    local command="${1:-}"
    if [[ $# -gt 0 ]]; then
        shift
    fi
    case "$command" in
    refresh) sub_refresh "$@" ;;
    links) sub_generate_links "$@" ;;
    clients) sub_generate_clients "$@" ;;
    aggregate) sub_generate_aggregate "$@" ;;
    show) sub_show "$@" ;;
    cdn)
        local sub="${1:-show}"
        if [[ $# -gt 0 ]]; then
            shift
        fi
        case "$sub" in
        show) sub_cdn_show "$@" ;;
        set-local) sub_cdn_set_local "$@" ;;
        reset-host) sub_cdn_reset_host "$@" ;;
        set-argo) sub_cdn_set_argo "$@" ;;
        *)
            sbox_sub_usage >&2
            return 2
            ;;
        esac
        ;;
    local)
        local sub="${1:-status}"
        if [[ $# -gt 0 ]]; then
            shift
        fi
        case "$sub" in
        install) sub_local_install "$@" ;;
        set-token) sub_local_set_token "$@" ;;
        set-port) sub_local_set_port "$@" ;;
        status) sub_local_status "$@" ;;
        urls) sub_local_urls "$@" ;;
        uninstall) sub_local_uninstall "$@" ;;
        *)
            sbox_sub_usage >&2
            return 2
            ;;
        esac
        ;;
    gitlab)
        local sub="${1:-show}"
        if [[ $# -gt 0 ]]; then
            shift
        fi
        case "$sub" in
        setup) sub_gitlab_setup "$@" ;;
        push) sub_gitlab_push "$@" ;;
        show) sub_gitlab_show "$@" ;;
        *)
            sbox_sub_usage >&2
            return 2
            ;;
        esac
        ;;
    tg)
        local sub="${1:-status}"
        if [[ $# -gt 0 ]]; then
            shift
        fi
        case "$sub" in
        setup) sub_tg_setup "$@" ;;
        send) sub_tg_send "$@" ;;
        status) sub_tg_status "$@" ;;
        *)
            sbox_sub_usage >&2
            return 2
            ;;
        esac
        ;;
    -h | --help | help | "")
        sbox_sub_usage
        ;;
    *)
        sbox_sub_usage >&2
        return 2
        ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    set -uo pipefail
    sbox_sub_main "$@"
fi
