#!/usr/bin/env bats
load helper

setup() { setup_sandbox; }

@test "add hy2 creates config with self-signed tls and share link" {
    run run_sb add hy2 8443 secretpw
    [ "$status" -eq 0 ]
    [[ "$output" == *"hysteria2://secretpw@203.0.113.10:8443"* ]]
    [[ "$output" == *"pinSHA256="* ]]
    [ -f "$SB233_ETC/conf/Hysteria2-8443.json" ]
    [ "$(jq -r '.inbounds[0].type' "$SB233_ETC/conf/Hysteria2-8443.json")" = "hysteria2" ]
    [ -s "$SB233_ETC/bin/tls.cer" ]
}

@test "add reality generates keys and link with pbk and flow" {
    run run_sb add reality 443 auto www.amazon.com
    [ "$status" -eq 0 ]
    [[ "$output" == *"security=reality"* ]]
    [[ "$output" == *"pbk=mockPublicKey"* ]]
    [[ "$output" == *"flow=xtls-rprx-vision"* ]]
    run run_sb url reality
    [[ "$output" == vless://* ]]
}

@test "add ss defaults to an SS2022 method with a valid key length" {
    run run_sb add ss 8388
    [ "$status" -eq 0 ]
    local f method pw bytes
    f="$(first_conf)"
    method="$(jq -r '.inbounds[0].method' "$f")"
    pw="$(jq -r '.inbounds[0].password' "$f")"
    bytes="$(printf '%s' "$pw" | base64 -d | wc -c)"
    [[ "$method" == 2022-* ]]
    if [[ "$method" == *aes-128* ]]; then [ "$bytes" -eq 16 ]; else [ "$bytes" -eq 32 ]; fi
}

@test "add tuic trojan anytls socks direct vmess variants" {
    run run_sb add tuic 10001
    [ "$status" -eq 0 ]
    run run_sb add trojan 10002 pw2
    [ "$status" -eq 0 ]
    run run_sb add anytls 10003 pw3
    [ "$status" -eq 0 ]
    run run_sb add socks 10004 alice pw4
    [ "$status" -eq 0 ]
    run run_sb add direct 10005 10.0.0.1 22
    [ "$status" -eq 0 ]
    run run_sb add ws 10006
    [ "$status" -eq 0 ]
    run run_sb add quic 10007
    [ "$status" -eq 0 ]
    [ "$(conf_count)" -eq 7 ]
    run run_sb url socks
    [[ "$output" == socks://* ]]
    run run_sb url direct
    [ "$status" -ne 0 ]
}

@test "caddy tls node installs caddy, writes site and vmess link" {
    run run_sb add wss example.com
    [ "$status" -eq 0 ]
    [ -x "$SB233_LOCAL_BIN/caddy" ]
    [ -f "$SB233_CADDY_ETC/Caddyfile" ]
    [ -f "$SB233_CADDY_ETC/233boy/example.com.conf" ]
    grep -q "reverse_proxy /" "$SB233_CADDY_ETC/233boy/example.com.conf"
    [ -f "$SB233_ETC/conf/VMess-WS-TLS-example.com.json" ]
    [ "$(jq -r '.inbounds[0].listen' "$SB233_ETC/conf/VMess-WS-TLS-example.com.json")" = "127.0.0.1" ]
    run run_sb url example.com
    [[ "$output" == vmess://* ]]
}

@test "no-auto-tls writes plain inbound without caddy" {
    run run_sb no-auto-tls vws example.org
    [ "$status" -eq 0 ]
    [ ! -e "$SB233_LOCAL_BIN/caddy" ]
    local f
    f="$(first_conf)"
    [ "$(jq -r '.inbounds[0].listen' "$f")" = "::" ]
    run run_sb url example.org
    [[ "$output" == *"security=tls&type=ws"* ]]
}

@test "gen prints json without writing a file" {
    run run_sb gen hy2 8443 pw
    [ "$status" -eq 0 ]
    [[ "$output" == *'"hysteria2"'* ]]
    [ "$(conf_count)" -eq 0 ]
}

@test "invalid port uuid method and protocol are rejected" {
    run run_sb add hy2 99999
    [ "$status" -ne 0 ]
    run run_sb add reality 443 not-a-uuid
    [ "$status" -ne 0 ]
    run run_sb add ss 8388 pw bad-method
    [ "$status" -ne 0 ]
    run run_sb add nosuchproto
    [ "$status" -ne 0 ]
    [ "$(conf_count)" -eq 0 ]
}

@test "change port passwd sni method host path via item commands" {
    run_sb add hy2 8443 oldpw >/dev/null
    run run_sb port hy2 9443
    [ "$status" -eq 0 ]
    [ -f "$SB233_ETC/conf/Hysteria2-9443.json" ]
    run run_sb passwd hy2 newpw
    [ "$(jq -r '.inbounds[0].users[0].password' "$SB233_ETC/conf/Hysteria2-9443.json")" = "newpw" ]

    run_sb add reality 443 >/dev/null
    run run_sb sni reality www.ebay.com
    [ "$status" -eq 0 ]
    run run_sb url reality
    [[ "$output" == *"sni=www.ebay.com"* ]]

    run_sb add ss 8388 >/dev/null
    run run_sb method ss aes-256-gcm
    [ "$(jq -r '.inbounds[0].method' "$SB233_ETC/conf/Shadowsocks-8388.json")" = "aes-256-gcm" ]

    run_sb add wss old.example.com >/dev/null
    run run_sb host old.example.com new.example.com
    [ "$status" -eq 0 ]
    [ -f "$SB233_ETC/conf/VMess-WS-TLS-new.example.com.json" ]
    [ ! -e "$SB233_CADDY_ETC/233boy/old.example.com.conf" ]
    run run_sb path new.example.com /mypath
    [ "$(jq -r '.inbounds[0].transport.path' "$SB233_ETC/conf/VMess-WS-TLS-new.example.com.json")" = "/mypath" ]
}

@test "change new switches protocol keeping uuid" {
    run_sb add ws 10006 11111111-2222-3333-4444-555555555555 >/dev/null
    run run_sb new VMess-WS reality
    [ "$status" -eq 0 ]
    [ -f "$SB233_ETC/conf/VLESS-REALITY-10006.json" ]
    [ "$(jq -r '.inbounds[0].users[0].uuid' "$SB233_ETC/conf/VLESS-REALITY-10006.json")" = "11111111-2222-3333-4444-555555555555" ]
}

@test "del and ddel remove configs with fuzzy names" {
    run_sb add hy2 8443 >/dev/null
    run_sb add tuic 10001 >/dev/null
    run_sb add trojan 10002 >/dev/null
    run run_sb del hy2
    [ "$status" -eq 0 ]
    [ "$(conf_count)" -eq 2 ]
    run run_sb ddel tuic trojan
    [ "$status" -eq 0 ]
    [ "$(conf_count)" -eq 0 ]
}

@test "info url qr debug output" {
    run_sb add hy2 8443 pw >/dev/null
    run run_sb info hy2
    [[ "$output" == *"Hysteria2"* ]]
    run run_sb qr hy2
    [[ "$output" == *"QR:"* ]]
    run run_sb debug hy2
    [[ "$output" == *"P_PROTO=Hysteria2"* ]]
}

@test "fix and fix-all rewrite configs" {
    run_sb add hy2 8443 pw >/dev/null
    run_sb add tuic 10001 >/dev/null
    run run_sb fix hy2
    [ "$status" -eq 0 ]
    run run_sb fix-all
    [ "$status" -eq 0 ]
    [ "$(conf_count)" -eq 2 ]
    run run_sb fix-caddyfile
    [ "$status" -eq 0 ]
    [ -f "$SB233_CADDY_ETC/Caddyfile" ]
}

@test "web change writes camouflage reverse proxy" {
    run_sb add wss example.com >/dev/null
    run run_sb web example.com https://www.microsoft.com
    [ "$status" -eq 0 ]
    grep -q "www.microsoft.com" "$SB233_CADDY_ETC/233boy/example.com.conf.add"
}
