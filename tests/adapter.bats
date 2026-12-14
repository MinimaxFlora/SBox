#!/usr/bin/env bats

load helper

setup() {
    setup_sbox_env
    source_sbox_modules
}

@test "install_flow orchestrates deps core cert ports service argo sub" {
    local log="$SBOX_STATE_DIR/calls.log"
    : >"$log"
    # Mock every system-touching step; record call order.
    sbox_detect_system() { system=Ubuntu; cpu=amd64; virt=kvm; os_name=Ubuntu; }
    install_dependencies() { echo deps >>"$log"; }
    fix_openvz_tun() { echo tun >>"$log"; }
    ui_ensure_gum() { echo gum >>"$log"; }
    install_core() { echo "core:$1" >>"$log"; }
    core_installed_version() { installed_core_version=1.13.0; sbnh=1.13; }
    cert_ensure_self_signed() { echo cert >>"$log"; }
    cert_switch() { echo "cert-switch:$*" >>"$log"; }
    proto_init_state() { echo proto-init >>"$log"; }
    proto_set_ports_auto() { echo ports >>"$log"; }
    proto_regenerate() { echo regen >>"$log"; }
    sbservice() { echo service >>"$log"; }
    service_is_active() { return 0; }
    argo_temp_start() { echo argo >>"$log"; }
    wgcfgo() { echo wgcfgo >>"$log"; }
    sbshare() { echo sub >>"$log"; }
    sbox_install_shortcut() { echo shortcut >>"$log"; }

    run install_flow --yes --core latest --cert self-signed \
        --ports auto --argo temp
    [ "$status" -eq 0 ]
    run cat "$log"
    [[ "$output" == *"deps"* ]]
    # Order: deps < core < cert < ports < regen < service < argo < sub
    local order
    order="$(grep -n -E '^(deps|core:|cert$|ports|regen|service|argo|sub)' "$log" |
        cut -d: -f2 | tr '\n' ' ')"
    [ "$order" = "deps core cert ports regen service argo sub " ]
}

@test "install_flow rejects unknown argument" {
    run install_flow --bogus
    [ "$status" -eq 2 ]
}

@test "install_flow stops when core install fails" {
    sbox_detect_system() { system=Ubuntu; cpu=amd64; virt=kvm; os_name=Ubuntu; }
    install_dependencies() { return 0; }
    fix_openvz_tun() { return 0; }
    ui_ensure_gum() { return 0; }
    install_core() { return 1; }
    run install_flow --yes
    [ "$status" -ne 0 ]
}

@test "changeip maps menu choice to net_ip_priority" {
    make_installed_state
    local log="$SBOX_STATE_DIR/calls.log"
    : >"$log"
    net_ip_priority() { echo "ip:$*" >>"$log"; }
    run bash -c "
        export SBOX_STATE_DIR='$SBOX_STATE_DIR' SBOX_NO_GUM=1
        source '$SBOX_TEST_ROOT/tests/helper.bash'
        source_sbox_modules
        net_ip_priority() { echo \"ip:\$*\" >>'$log'; }
        printf '2\n' | changeip
    "
    [ "$status" -eq 0 ]
    grep -q 'ip:prefer_ipv6' "$log"
}

@test "sbymfl maps channel and values to net_route_set" {
    make_installed_state
    local log="$SBOX_STATE_DIR/calls.log"
    : >"$log"
    run bash -c "
        export SBOX_STATE_DIR='$SBOX_STATE_DIR' SBOX_NO_GUM=1
        source '$SBOX_TEST_ROOT/tests/helper.bash'
        source_sbox_modules
        net_route_show() { echo show; }
        net_route_set() { echo \"route:\$*\" >>'$log'; }
        printf '5\n1\nexample.com example.org\n7\n' | sbymfl
    "
    [ "$status" -eq 0 ]
    grep -q 'route:local-v4 suffix example.com example.org' "$log"
}

@test "acme_manage non-interactive status and bad domain" {
    make_installed_state
    run acme_manage status
    [ "$status" -eq 0 ]
    [[ "$output" == *"证书模式"* ]]
    run acme_manage domain "bad domain!"
    [ "$status" -ne 0 ]
}

@test "warp_manage non-interactive status without proxy" {
    run warp_manage status
    [ "$status" -ne 0 ]
    [[ "$output" == *"未启动"* ]]
}

@test "core_manage rejects invalid version without downloading" {
    run core_manage not-a-version
    [ "$status" -ne 0 ]
}

@test "wgcfgo writes ip logs for single stack" {
    detect_public_ips() { v4=203.0.113.9; v6=""; warp_v4_status=off; warp_v6_status=off; }
    wgcfgo
    [ "$(cat "$SBOX_STATE_DIR/server_ip.log")" = "203.0.113.9" ]
    [ "$(cat "$SBOX_STATE_DIR/server_ipcl.log")" = "203.0.113.9" ]
}

@test "wgcfgo fails cleanly with no public ip" {
    detect_public_ips() { v4=""; v6=""; }
    run wgcfgo
    [ "$status" -ne 0 ]
}

@test "sbox_restart_service is a no-op before service exists" {
    run sbox_restart_service
    [ "$status" -eq 0 ]
    SBOX_NO_RESTART=1 run sbox_restart_service
    [ "$status" -eq 0 ]
}
