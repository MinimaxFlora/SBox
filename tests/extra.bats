#!/usr/bin/env bats
load helper

setup() { setup_sandbox; }

@test "gen works for all 21 menu protocols plus direct" {
    local proto
    for proto in TUIC Trojan Hysteria2 VMess-TCP VMess-WS VMess-HTTP VMess-QUIC \
        Shadowsocks VMess-H2-TLS VMess-WS-TLS VLESS-H2-TLS VLESS-WS-TLS \
        Trojan-H2-TLS Trojan-WS-TLS VMess-HTTPUpgrade-TLS VLESS-HTTPUpgrade-TLS \
        Trojan-HTTPUpgrade-TLS VLESS-REALITY VLESS-HTTP2-REALITY AnyTLS Socks; do
        if [[ "$proto" == *-TLS ]]; then
            run run_sb gen "$proto" example.com
        else
            run run_sb gen "$proto" 18080
        fi
        [ "$status" -eq 0 ] || { echo "gen failed: $proto"; return 1; }
        echo "$output" | jq -e '.inbounds[0].type' >/dev/null
    done
    run run_sb gen direct 18081 10.0.0.1 22
    [ "$status" -eq 0 ]
    [ "$(conf_count)" -eq 0 ]
}

@test "update sh and caddy via mock downloads" {
    mkdir -p "$SB233_ETC/sh"
    run run_sb update sh
    [ "$status" -eq 0 ]
    [ -f "$SB233_ETC/sh/sing-box.sh" ]
    run run_sb update caddy
    [ "$status" -eq 0 ]
    [ -x "$SB233_LOCAL_BIN/caddy" ]
    run run_sb U
    [ "$status" -eq 0 ]
}

@test "change full id and key" {
    run_sb add reality 443 >/dev/null
    run run_sb id reality 11111111-2222-3333-4444-555555555555
    [ "$status" -eq 0 ]
    [ "$(jq -r '.inbounds[0].users[0].uuid' "$SB233_ETC/conf/VLESS-REALITY-443.json")" = "11111111-2222-3333-4444-555555555555" ]
    run run_sb key reality auto
    [ "$status" -eq 0 ]
    run run_sb full reality 444 auto www.paypal.com
    [ "$status" -eq 0 ]
    [ -f "$SB233_ETC/conf/VLESS-REALITY-444.json" ]
    run run_sb url reality
    [[ "$output" == *"sni=www.paypal.com"* ]]
}

@test "menu view delete manage other paths via stdin" {
    run_sb add hy2 8443 pw >/dev/null
    run bash -c 'printf "3\n1\n" | bash "$1/sing-box.sh"' _ "$REPO_ROOT"
    [[ "$output" == *"Hysteria2"* ]]
    run bash -c 'printf "5\n3\n" | bash "$1/sing-box.sh"' _ "$REPO_ROOT"
    [ "$status" -eq 0 ]
    run bash -c 'printf "9\n1\n" | bash "$1/sing-box.sh"' _ "$REPO_ROOT"
    [ "$status" -eq 0 ]
    grep -q 'tcp_congestion_control=bbr' "$SB233_SYSCTL_CONF"
    run bash -c 'printf "4\n1\n\n" | bash "$1/sing-box.sh"' _ "$REPO_ROOT"
    [ "$status" -eq 0 ]
    [ "$(conf_count)" -eq 0 ]
}

@test "first interactive run asks language once" {
    rm -f "$SB233_ETC/lang"
    run bash -c 'printf "3\n\n" | script -qec "bash $1/sing-box.sh" /dev/null' _ "$REPO_ROOT"
    [ "$status" -eq 0 ]
    [ "$(cat "$SB233_ETC/lang")" = "zh" ]
}

@test "first direct tls add asks certificate type once and reuses domain" {
    rm -f "$SB233_ETC/cert.conf"
    run bash -c 'printf "2\nexample.com\n" | script -qec "bash $1/sing-box.sh add hy2 8443 pw" /dev/null' _ "$REPO_ROOT"
    [ "$status" -eq 0 ]
    grep -q '^mode=domain' "$SB233_ETC/cert.conf"
    grep -q '^domain=example.com' "$SB233_ETC/cert.conf"
    # Second node reuses it without any prompt (non-interactive here).
    run run_sb add tuic 10001
    [ "$status" -eq 0 ]
    [[ "$output" == *"@example.com:10001"* ]]
}

@test "dns custom set and log del" {
    run run_sb dns set tls://9.9.9.9
    [ "$status" -eq 0 ]
    [ "$(jq -r '.dns.servers[0].type' "$SB233_ETC/config.json")" = "tls" ]
    mkdir -p "$SB233_LOG_DIR"
    touch "$SB233_LOG_DIR/access.log"
    run run_sb log del
    [ ! -e "$SB233_LOG_DIR/access.log" ]
}
