#!/usr/bin/env bash
# Shared Bats setup: isolated state dir, fake sing-box, all modules
# sourced in entry-point order. Nothing here touches the real system:
# no service control, no network, no package manager.

SBOX_TEST_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
export SBOX_TEST_ROOT

setup_sbox_env() {
    SBOX_STATE_DIR="$(mktemp -d)/state"
    export SBOX_STATE_DIR
    export SBOX_HOME="$SBOX_STATE_DIR"
    export SBOX_DIR="$SBOX_STATE_DIR"
    export SBOX_NO_GUM=1
    export SBOX_NO_RESTART=1
    export SBOX_NO_NET=1
    export SBOX_OFFLINE=1
    export SBOX_SERVER_IP="203.0.113.10"
    export SBOX_ALLOW_NONROOT=1
    export SBOX_ROOT="$SBOX_TEST_ROOT"
    mkdir -p "$SBOX_STATE_DIR/bin"
    make_fake_sing_box "$SBOX_STATE_DIR/bin/sing-box"
    cp "$SBOX_STATE_DIR/bin/sing-box" "$SBOX_STATE_DIR/sing-box"
    chmod +x "$SBOX_STATE_DIR/bin/sing-box" "$SBOX_STATE_DIR/sing-box"
}

make_fake_sing_box() {
    cat >"$1" <<'EOF'
#!/bin/sh
case "$1 $2" in
"version ") echo "sing-box version 1.13.0" ;;
"generate uuid") echo "11111111-2222-4333-8444-555555555555" ;;
"generate reality-keypair")
    echo "PrivateKey: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    echo "PublicKey: BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"
    ;;
"generate rand") echo "0123abcd" ;;
"check "*) jq -e . "$3" >/dev/null ;;
*)
    echo "fake sing-box: $*" >&2
    exit 1
    ;;
esac
EOF
    chmod +x "$1"
}

source_sbox_modules() {
    local module
    for module in \
        src/core/common.sh \
        src/ui/ui.sh \
        src/protocols/protocols.sh \
        src/certificate/cert.sh \
        src/modules/argo.sh \
        src/network/network.sh \
        src/subscription/subscription.sh \
        src/services/service.sh \
        src/modules/menu.sh \
        src/modules/adapter.sh; do
        # shellcheck disable=SC1090,SC1091
        source "$SBOX_TEST_ROOT/$module"
    done
}

# Generate a working five-protocol config in the temp state dir.
make_installed_state() {
    cert_ensure_self_signed
    proto_init_state
    proto_regenerate
}
