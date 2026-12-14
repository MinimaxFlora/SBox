#!/usr/bin/env bats

load helper

setup() {
    setup_sbox_env
    source_sbox_modules
}

@test "protocol generation produces five inbounds and sb.json copy" {
    make_installed_state
    run jq -r '.inbounds | length' "$SBOX_STATE_DIR/server.json"
    [ "$output" = "5" ]
    run jq -r '[.inbounds[].tag] | join(",")' "$SBOX_STATE_DIR/server.json"
    [ "$output" = "vless-sb,vmess-sb,hy2-sb,tuic5-sb,anytls-sb" ]
    cmp "$SBOX_STATE_DIR/server.json" "$SBOX_STATE_DIR/sb.json"
    [ "$(stat -c %a "$SBOX_STATE_DIR/server.json")" = "600" ]
}

@test "route-extra dns and rule_set survive regeneration" {
    make_installed_state
    cat >"$SBOX_STATE_DIR/route-extra.json" <<'JSON'
{"endpoints":[],"outbounds":[{"type":"direct","tag":"extra-out"}],
 "route_rules":[{"domain_suffix":["example.com"],"outbound":"extra-out"}],
 "dns":{"servers":[{"type":"udp","tag":"dns-direct","server":"223.5.5.5"}],
        "final":"dns-direct","strategy":"prefer_ipv6"},
 "route_rule_set":[{"type":"remote","tag":"geosite-netflix","format":"binary",
                    "url":"https://example.com/x.srs","download_detour":"direct"}]}
JSON
    proto_regenerate
    run jq -r '.dns.strategy' "$SBOX_STATE_DIR/server.json"
    [ "$output" = "prefer_ipv6" ]
    run jq -r '.route.rule_set[0].tag' "$SBOX_STATE_DIR/server.json"
    [ "$output" = "geosite-netflix" ]
    run jq -r '[.route.rules[] | select(.outbound=="extra-out")] | length' \
        "$SBOX_STATE_DIR/server.json"
    [ "$output" = "1" ]
}

@test "socks outbound port is read from sbwpph.log" {
    make_installed_state
    run jq -r '.outbounds[] | select(.tag=="socks-out") | .server_port' \
        "$SBOX_STATE_DIR/server.json"
    [ "$output" = "40000" ]
    printf '%s -b 127.0.0.1:40099 -4 --endpoint 162.159.192.1:2408\n' \
        "$SBOX_STATE_DIR/sbwpph" >"$SBOX_STATE_DIR/sbwpph.log"
    proto_regenerate
    run jq -r '.outbounds[] | select(.tag=="socks-out") | .server_port' \
        "$SBOX_STATE_DIR/server.json"
    [ "$output" = "40099" ]
    run sbox_net_socks_port
    [ "$output" = "40099" ]
    printf 'junk line\n' >"$SBOX_STATE_DIR/sbwpph.log"
    run proto_socks_port
    [ "$output" = "40000" ]
}

@test "legacy core config drops anytls and sniff action" {
    make_installed_state
    SBOX_PROTO_LEGACY=1 proto_regenerate
    run jq -r '.inbounds | length' "$SBOX_STATE_DIR/server.json"
    [ "$output" = "4" ]
    run jq -r '[.route.rules[] | select(.action=="sniff")] | length' \
        "$SBOX_STATE_DIR/server.json"
    [ "$output" = "0" ]
    run jq -r '.inbounds[0].sniff' "$SBOX_STATE_DIR/server.json"
    [ "$output" = "true" ]
}

@test "invalid route-extra keeps old config" {
    make_installed_state
    cp "$SBOX_STATE_DIR/server.json" "$SBOX_STATE_DIR/before.json"
    printf 'not json' >"$SBOX_STATE_DIR/route-extra.json"
    run proto_regenerate
    [ "$status" -ne 0 ]
    cmp "$SBOX_STATE_DIR/server.json" "$SBOX_STATE_DIR/before.json"
}

@test "port change via protocol layer persists across regeneration" {
    make_installed_state
    proto_set_port vless 23456
    proto_regenerate
    run jq -r '.inbounds[] | select(.type=="vless") | .listen_port' \
        "$SBOX_STATE_DIR/server.json"
    [ "$output" = "23456" ]
    run proto_set_port vless 99999
    [ "$status" -ne 0 ]
    run proto_set_port vless "$(proto_port vmess)"
    [ "$status" -ne 0 ]
}

@test "uuid change syncs derived vmess path" {
    make_installed_state
    proto_set_uuid 22222222-3333-4444-8555-666666666666
    [ "$(proto_uuid)" = "22222222-3333-4444-8555-666666666666" ]
    [ "$(proto_vmess_path)" = "22222222-3333-4444-8555-666666666666-vm" ]
    run proto_set_uuid not-a-uuid
    [ "$status" -ne 0 ]
}

@test "self-signed cert generation and mode switch" {
    make_installed_state
    [ "$(cert_mode vmess)" = "self-signed" ]
    [ "$(cert_vmess_tls_enabled)" = "false" ]
    run cert_switch all acme
    [ "$status" -ne 0 ]
    cert_status >/dev/null
}

@test "network route set writes rule and syncs route-extra" {
    make_installed_state
    SBOX_SKIP_CHECK=1 net_route_set local-v4 suffix example.com
    run jq -r '[.route.rules[] | select(.outbound=="vps-outbound-v4")] | length' \
        "$SBOX_STATE_DIR/server.json"
    [ "$output" = "1" ]
    [ -f "$SBOX_STATE_DIR/route-extra.json" ]
    proto_regenerate
    run jq -r '[.route.rules[] | select(.outbound=="vps-outbound-v4")] | length' \
        "$SBOX_STATE_DIR/server.json"
    [ "$output" = "1" ]
    run net_route_set local-v4 suffix "bad domain!"
    [ "$status" -ne 0 ]
    run net_route_set nosuch suffix example.com
    [ "$status" -ne 0 ]
}
