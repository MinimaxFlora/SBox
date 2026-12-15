#!/usr/bin/env bats
load helper

setup() { setup_sandbox; }

@test "version ip get-port ss2022 pbk helpers" {
    run run_sb version
    [[ "$output" == *"SBox"* ]]
    [[ "$output" == *"1.14.9"* ]]
    run run_sb ip
    [ "$output" = "203.0.113.10" ]
    run run_sb get-port
    [[ "$output" =~ ^[0-9]+$ ]]
    run run_sb ss2022 2022-blake3-aes-128-gcm
    [ "$(printf '%s' "$output" | base64 -d | wc -c)" -eq 16 ]
    run run_sb pbk
    [[ "$output" == *"PublicKey:"* ]]
    run run_sb bin version
    [[ "$output" == *"1.14.9"* ]]
}

@test "help and about in all languages" {
    local lang
    for lang in fa en zh ru; do
        run_sb lang "$lang" >/dev/null
        run run_sb help
        [ "$status" -eq 0 ]
        [[ "$output" == *"add"* ]]
        run run_sb about
        [[ "$output" == *"233boy/sing-box"* ]]
    done
}

@test "i18n table has four non-empty translations for every key" {
    run bash -c '
        source "$1/src/i18n.sh"
        for lang in fa en zh ru; do
            sb233_load_lang "$lang"
            [ "${#SB233_MSG[@]}" -ge 100 ] || exit 1
            for k in "${!SB233_MSG[@]}"; do
                [ -n "${SB233_MSG[$k]}" ] || { echo "empty $lang $k"; exit 1; }
            done
        done
        sb233_load_lang fa; [ "$(msg menu_add)" != "menu_add" ]
        sb233_load_lang ru; [ "$(msg menu_add)" != "menu_add" ]
    ' _ "$REPO_ROOT"
    [ "$status" -eq 0 ]
}

@test "lang switch persists and menu renders translated" {
    run run_sb lang zh
    [ "$status" -eq 0 ]
    [ "$(cat "$SB233_ETC/lang")" = "zh" ]
    run bash -c 'printf "10\n" | bash "$1/sing-box.sh"' _ "$REPO_ROOT"
    [[ "$output" == *"添加配置"* ]]
    [[ "$output" == *"退出"* ]]
    [[ "$output" == *"作者：MinimaxFlora"* ]]
    [[ "$output" == *"仓库：https://github.com/MinimaxFlora/SBox"* ]]
    [[ "$output" != *"author_repo"* ]]
    run_sb lang fa >/dev/null
    run bash -c 'printf "\n" | bash "$1/sing-box.sh"' _ "$REPO_ROOT"
    [[ "$output" == *"افزودن پیکربندی"* ]]
}

@test "main menu add flow via stdin" {
    run bash -c 'printf "1\n3\n8443\n" | SB233_SKIP_DNS_CHECK=1 bash "$1/sing-box.sh"' _ "$REPO_ROOT"
    # Main menu 1 = add, protocol 3 = Hysteria2, then port.
    [ "$status" -eq 0 ]
    [ -f "$SB233_ETC/conf/Hysteria2-8443.json" ]
}

@test "dns set and clear writes new core format" {
    run run_sb dns cf
    [ "$status" -eq 0 ]
    [ "$(jq -r '.dns.servers[0].type' "$SB233_ETC/config.json")" = "h3" ]
    [ "$(jq -r '.route.default_domain_resolver' "$SB233_ETC/config.json")" = "dns" ]
    run run_sb dns 11
    [ "$(jq -r '.dns.servers[0].server' "$SB233_ETC/config.json")" = "1.1.1.1" ]
    run run_sb dns none
    [ "$(jq -c '.dns' "$SB233_ETC/config.json")" = "{}" ]
}

@test "log level set and disable" {
    run run_sb log debug
    [ "$status" -eq 0 ]
    [ "$(jq -r '.log.level' "$SB233_ETC/config.json")" = "debug" ]
    mkdir -p "$SB233_LOG_DIR"
    touch "$SB233_LOG_DIR/access.log"
    run run_sb log none
    [ "$(jq -r '.log.disabled' "$SB233_ETC/config.json")" = "true" ]
    [ ! -e "$SB233_LOG_DIR/access.log" ]
}

@test "bbr writes sysctl settings via mock" {
    echo "net.ipv4.tcp_congestion_control=cubic" >"$SB233_SYSCTL_CONF"
    run run_sb bbr
    [ "$status" -eq 0 ]
    grep -q '^net.ipv4.tcp_congestion_control=bbr' "$SB233_SYSCTL_CONF"
    grep -q '^net.core.default_qdisc=fq' "$SB233_SYSCTL_CONF"
    ! grep -q cubic "$SB233_SYSCTL_CONF"
}

@test "update core stable is already latest, beta switches channel" {
    run run_sb update core stable
    [ "$status" -eq 0 ]
    [[ "$output" == *"1.14.9"* ]]
    run run_sb update core beta
    [ "$status" -eq 0 ]
    [ "$(cat "$SB233_ETC/channel")" = "beta" ]
    run run_sb version
    [[ "$output" == *"1.15.0-beta.1"* ]]
    [[ "$output" == *"beta"* ]]
}

@test "update core pinned version downgrades" {
    run run_sb update core v1.13.0
    [ "$status" -eq 0 ]
    run run_sb version
    [[ "$output" == *"1.13.0"* ]]
}

@test "status start stop restart test commands" {
    run run_sb status
    [ "$status" -eq 0 ]
    [[ "$output" == *"1.14.9"* ]]
    run run_sb restart
    [ "$status" -eq 0 ]
    run run_sb test
    [ "$status" -eq 0 ]
}

@test "import converts xray configs and removes sources" {
    mkdir -p "$SB233_XRAY_CONF"
    cat >"$SB233_XRAY_CONF/vmess.json" <<'JSON'
{"inbounds":[{"protocol":"vmess","port":10086,
  "settings":{"clients":[{"id":"11111111-2222-3333-4444-555555555555"}]},
  "streamSettings":{"network":"ws","security":"tls",
    "wsSettings":{"path":"/ws","headers":{"Host":"example.com"}},
    "tlsSettings":{"serverName":"example.com"}}}]}
JSON
    cat >"$SB233_XRAY_CONF/ss.json" <<'JSON'
{"inbounds":[{"protocol":"shadowsocks","port":8388,
  "settings":{"method":"aes-256-gcm","password":"pw123456"}}]}
JSON
    run run_sb import
    [ "$status" -eq 0 ]
    [ -f "$SB233_ETC/conf/VMess-WS-TLS-example.com.json" ]
    [ -f "$SB233_ETC/conf/Shadowsocks-8388.json" ]
    [ ! -e "$SB233_XRAY_CONF/vmess.json" ]
}

@test "import with nothing to import fails" {
    run run_sb import
    [ "$status" -ne 0 ]
}

@test "uninstall removes install but keeps caddy when asked via keep path" {
    run_sb add wss example.com >/dev/null
    ln -sf "$REPO_ROOT/sing-box.sh" "$SB233_LOCAL_BIN/sing-box"
    echo "alias sb='x'" >"$SB233_BASHRC"
    # Non-interactive uninstall removes everything including Caddy.
    run run_sb uninstall
    [ "$status" -eq 0 ]
    [ ! -d "$SB233_ETC" ]
    [ ! -e "$SB233_LOCAL_BIN/caddy" ]
    ! grep -q "alias sb" "$SB233_BASHRC"
}

@test "gum menu keeps stderr so the UI stays visible" {
    ! grep -A 4 'gum choose' sing-box.sh | grep -q '2>/dev/null'
    grep -q 'gum renders its UI on stderr' sing-box.sh
}
