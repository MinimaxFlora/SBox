# Shared sandbox: every path the scripts touch is redirected into the test
# temp dir and external commands (core, systemctl, curl, sysctl) are mocked,
# so tests never modify the real system.
setup_sandbox() {
    export REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    export SB233_ETC="$BATS_TEST_TMPDIR/etc/sing-box"
    export SB233_CADDY_ETC="$BATS_TEST_TMPDIR/etc/caddy"
    export SB233_LOCAL_BIN="$BATS_TEST_TMPDIR/usr/local/bin"
    export SB233_LOG_DIR="$BATS_TEST_TMPDIR/var/log/sing-box"
    export SB233_SYSTEMD_DIR="$BATS_TEST_TMPDIR/lib/systemd/system"
    export SB233_INITD_DIR="$BATS_TEST_TMPDIR/etc/init.d"
    export SB233_SYSCTL_CONF="$BATS_TEST_TMPDIR/etc/sysctl.conf"
    export SB233_BASHRC="$BATS_TEST_TMPDIR/root/.bashrc"
    export SB233_XRAY_CONF="$BATS_TEST_TMPDIR/etc/xray/conf"
    export SB233_V2RAY_CONF="$BATS_TEST_TMPDIR/etc/v2ray/conf"
    export SB233_PUBLIC_IP="203.0.113.10"
    export SB233_SKIP_DNS_CHECK=1
    export SB233_NO_SERVICE=1
    export SB233_ALLOW_NONROOT=1
    export SB233_NO_GUM=1
    export SB233_MANAGE_SLEEP=0
    export SB233_LANG=en
    export SB233_INIT=systemd
    MOCK_BIN="$BATS_TEST_TMPDIR/mock-bin"
    mkdir -p "$MOCK_BIN" "$SB233_ETC/bin" "$SB233_ETC/conf" "$SB233_LOCAL_BIN" \
        "$(dirname "$SB233_BASHRC")" "$(dirname "$SB233_SYSCTL_CONF")"
    echo en >"$SB233_ETC/lang"
    echo stable >"$SB233_ETC/channel"
    make_mock_core "$SB233_ETC/bin/sing-box" "1.14.9"
    make_stubs
    export PATH="$MOCK_BIN:$PATH"
    run_sb fix-config.json >/dev/null
}

make_mock_core() {
    local path="$1" version="$2"
    mkdir -p "$(dirname "$path")"
    cat >"$path" <<EOF
#!/usr/bin/env bash
case "\$1" in
    version) echo "sing-box version $version" ;;
    generate)
        case "\$2" in
            reality-keypair)
                echo "PrivateKey: mockPrivateKey_0123456789abcdefghijklmnop"
                echo "PublicKey: mockPublicKey_0123456789abcdefghijklmnopq"
                ;;
            tls-keypair)
                d="\$(mktemp -d)"
                openssl req -x509 -newkey rsa:2048 -nodes -subj /CN=tls -days 3650 \\
                    -keyout "\$d/key.pem" -out "\$d/cert.pem" >/dev/null 2>&1
                cat "\$d/cert.pem" "\$d/key.pem"
                rm -rf "\$d"
                ;;
            uuid) cat /proc/sys/kernel/random/uuid ;;
        esac
        ;;
    check) exit 0 ;;
    run) exit 0 ;;
    *) echo "mock sing-box \$*" ;;
esac
EOF
    chmod +x "$path"
}

make_stubs() {
    local cmd
    for cmd in systemctl rc-service rc-update sysctl timedatectl; do
        printf '#!/usr/bin/env bash\necho "%s $*" >>"%s/calls.log"\nexit 0\n' \
            "$cmd" "$BATS_TEST_TMPDIR" >"$MOCK_BIN/$cmd"
        chmod +x "$MOCK_BIN/$cmd"
    done
    # Port checks must not see the host's listeners (CI runners may hold
    # 443/8443), so report no bound ports inside the sandbox.
    for cmd in ss netstat; do
        printf '#!/usr/bin/env bash\nexit 0\n' >"$MOCK_BIN/$cmd"
        chmod +x "$MOCK_BIN/$cmd"
    done
    cat >"$MOCK_BIN/qrencode" <<'EOF'
#!/usr/bin/env bash
echo "QR:$*"
EOF
    chmod +x "$MOCK_BIN/qrencode"
    cat >"$MOCK_BIN/curl" <<'MOCKCURL'
#!/usr/bin/env bash
dest="" url=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -o) dest="$2"; shift 2 ;;
        --retry|--max-time) shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
emit() {
    if [[ -n "$dest" ]]; then cat >"$dest"; else cat; fi
}
case "$url" in
    *dns-query*)
        echo '{"Answer":[{"data":"203.0.113.10"}]}' | emit
        ;;
    *cdn-cgi/trace*)
        printf 'ip=203.0.113.10\n' | emit
        ;;
    *api.github.com/repos/SagerNet/sing-box/releases/latest*)
        echo '{"tag_name":"v1.14.9"}' | emit
        ;;
    *api.github.com/repos/SagerNet/sing-box/releases*)
        echo '[{"tag_name":"v1.15.0-beta.1","prerelease":true},{"tag_name":"v1.14.9","prerelease":false}]' | emit
        ;;
    *api.github.com/repos/caddyserver/caddy/releases/latest*)
        echo '{"tag_name":"v2.10.0"}' | emit
        ;;
    *api.github.com/repos/MinimaxFlora/SBox/releases/latest*)
        echo '{"tag_name":"v1.0.0"}' | emit
        ;;
    *sing-box-*-linux-*.tar.gz)
        ver="$(echo "$url" | sed -n 's|.*/download/v\([^/]*\)/.*|\1|p')"
        d="$(mktemp -d)"
        mkdir -p "$d/sing-box-${ver}-linux-amd64"
        cat >"$d/sing-box-${ver}-linux-amd64/sing-box" <<CORE
#!/usr/bin/env bash
[[ "\$1" == version ]] && echo "sing-box version $ver"
exit 0
CORE
        chmod +x "$d/sing-box-${ver}-linux-amd64/sing-box"
        tar -czf - -C "$d" "sing-box-${ver}-linux-amd64" | emit
        rm -rf "$d"
        ;;
    *caddy_*_linux_*.tar.gz)
        d="$(mktemp -d)"
        printf '#!/usr/bin/env bash\necho "v2.10.0"\n' >"$d/caddy"
        chmod +x "$d/caddy"
        tar -czf - -C "$d" caddy | emit
        rm -rf "$d"
        ;;
    *code.tar.gz|*archive/refs/heads/main.tar.gz)
        tar -czf - -C "$REPO_ROOT" sing-box.sh install.sh src README.md LICENSE | emit
        ;;
    *)
        echo "mock curl: unhandled $url" >&2
        exit 22
        ;;
esac
MOCKCURL
    chmod +x "$MOCK_BIN/curl"
}

run_sb() {
    bash "$REPO_ROOT/sing-box.sh" "$@"
}

conf_count() {
    find "$SB233_ETC/conf" -maxdepth 1 -name '*.json' | wc -l
}

first_conf() {
    find "$SB233_ETC/conf" -maxdepth 1 -name '*.json' | sort | head -1
}
