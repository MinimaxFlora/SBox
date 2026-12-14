#!/usr/bin/env bats

load helper

setup() {
    setup_sbox_env
    source_sbox_modules
    make_installed_state
}

@test "sub_refresh generates links clients and aggregate" {
    sub_refresh
    local f
    for f in vl_reality.txt vm_ws.txt hy2.txt tuic5.txt an.txt \
        jhsub.txt jhsub.b64.txt sbox.json clmi.yaml; do
        [ -s "$SBOX_STATE_DIR/$f" ] || {
            echo "missing $f"
            return 1
        }
    done
    grep -q '^vless://' "$SBOX_STATE_DIR/vl_reality.txt"
    grep -q '^vmess://' "$SBOX_STATE_DIR/vm_ws.txt"
    grep -q '^hysteria2://' "$SBOX_STATE_DIR/hy2.txt"
    grep -q '^tuic://' "$SBOX_STATE_DIR/tuic5.txt"
    grep -q '^anytls://' "$SBOX_STATE_DIR/an.txt"
    jq -e . "$SBOX_STATE_DIR/sbox.json" >/dev/null
    grep -q '203.0.113.10' "$SBOX_STATE_DIR/vl_reality.txt"
}

@test "sbshare refreshes and shows links" {
    run sbshare
    [ "$status" -eq 0 ]
    [[ "$output" == *"vless://"* ]]
}

@test "cdn preferred address is applied to vmess link" {
    sub_refresh
    sub_cdn_set_local 198.51.100.7 cdn.example.com
    run sub_cdn_show
    [[ "$output" == *"198.51.100.7"* ]]
    run sub_cdn_set_local "bad address!"
    [ "$status" -ne 0 ]
}

@test "telegram setup validates token and chat id" {
    run sub_tg_setup "bad-token" "12345"
    [ "$status" -ne 0 ]
    sub_tg_setup "123456:ABC-DEF1234" "12345"
    run sub_tg_status
    [ "$status" -eq 0 ]
}

@test "gitlab show without setup fails cleanly" {
    run sub_gitlab_show
    [ "$status" -ne 0 ]
    run gitlabsubgo
    [ "$status" -eq 0 ]
    [[ "$output" == *"未设置"* ]]
}

@test "local subscription urls need install first" {
    run sub_local_urls
    [ "$status" -ne 0 ]
}

@test "argo unavailable message when vmess tls on" {
    # Simulate ACME mode in cert state without a real certificate.
    jq '.modes.vmess = "acme"' "$SBOX_STATE_DIR/cert.json" >"$SBOX_STATE_DIR/cert.json.tmp"
    mv "$SBOX_STATE_DIR/cert.json.tmp" "$SBOX_STATE_DIR/cert.json"
    run cfargo_ym
    [ "$status" -eq 0 ]
    [[ "$output" == *"Argo"* ]]
}
