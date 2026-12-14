#!/usr/bin/env bats

load helper

setup() {
    setup_sbox_env
    source_sbox_modules
}

@test "service status text reflects config presence" {
    run service_status_text
    [[ "$output" == *"未安装"* ]]
    make_installed_state
    service_is_active() { return 1; }
    run service_status_text
    [[ "$output" == *"未启动"* ]]
    service_is_active() { return 0; }
    run service_status_text
    [[ "$output" == *"运行中"* ]]
}

@test "sbactive fails before install and passes after" {
    run sbactive
    [ "$status" -ne 0 ]
    make_installed_state
    run sbactive
    [ "$status" -eq 0 ]
}

@test "check_config uses installed core" {
    make_installed_state
    run check_config
    [ "$status" -eq 0 ]
}

@test "uninstall requires explicit yes and cancels otherwise" {
    run bash -c "
        export SBOX_STATE_DIR='$SBOX_STATE_DIR' SBOX_NO_GUM=1
        source '$SBOX_TEST_ROOT/tests/helper.bash'
        source_sbox_modules
        printf 'no\n' | uninstall_singbox
    "
    [ "$status" -eq 0 ]
    [[ "$output" == *"已取消"* ]]
}

@test "core version detection from fake binary" {
    core_installed_version >/dev/null
    [ "$installed_core_version" = "1.13.0" ]
    [ "$sbnh" = "1.13" ]
    run core_is_legacy
    [ "$status" -ne 0 ]
}

@test "script local version reads VERSION file" {
    run script_local_version
    [ "$output" = "$(head -n 1 "$SBOX_TEST_ROOT/VERSION")" ]
}

@test "status subcommand reports state without service" {
    make_installed_state
    run env SBOX_STATE_DIR="$SBOX_STATE_DIR" SBOX_NO_GUM=1 \
        bash "$SBOX_TEST_ROOT/sbox.sh" status
    [[ "$output" == *"状态目录"* ]]
    [[ "$output" == *"sing-box 内核"* ]]
}

@test "legacy sb.json only state is readable by subscription layer" {
    make_installed_state
    rm "$SBOX_STATE_DIR/server.json"
    run sbox_sub_server_config
    [ "$output" = "$SBOX_STATE_DIR/sb.json" ]
    run sub_refresh
    [ "$status" -eq 0 ]
}
