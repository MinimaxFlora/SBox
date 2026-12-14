#!/usr/bin/env bats

load helper

setup() {
    setup_sbox_env
    source_sbox_modules
}

@test "main menu renders 16 items and exits on 0" {
    run bash -c "
        export SBOX_STATE_DIR='$SBOX_STATE_DIR' SBOX_NO_GUM=1 SBOX_OFFLINE=1
        source '$SBOX_TEST_ROOT/tests/helper.bash'
        source_sbox_modules
        printf '0\n' | main_menu
    "
    [ "$status" -eq 0 ]
    [[ "$output" == *"1. 一键安装 Sing-box"* ]]
    [[ "$output" == *"16. SBox 脚本使用说明书"* ]]
    [[ "$output" == *"0. 退出脚本"* ]]
    [[ "$output" == *"快捷方式：sbox"* ]]
}

@test "menu dispatch rejects invalid choice" {
    run main_menu_dispatch 99
    [ "$status" -ne 0 ]
}

@test "menu dispatch exit returns 99" {
    run main_menu_dispatch 0
    [ "$status" -eq 99 ]
}

@test "adapter provides every function the menu expects" {
    local fn
    for fn in install_flow changeym changeuuid cfargo_ym changeip \
        tgsbshow changewg gitlabsub ipsub vmesscfadd sbymfl sbshare \
        gitlabsubgo tgnotice inssbwpph wgcfgo acme_manage warp_manage; do
        declare -F "$fn" >/dev/null || {
            echo "missing: $fn"
            return 1
        }
    done
}

@test "changeserv submenu returns on last item" {
    make_installed_state
    sbactive() { return 0; }
    run bash -c "
        export SBOX_STATE_DIR='$SBOX_STATE_DIR' SBOX_NO_GUM=1 SBOX_OFFLINE=1
        source '$SBOX_TEST_ROOT/tests/helper.bash'
        source_sbox_modules
        sbactive() { return 0; }
        printf '10\n' | changeserv
    "
    [ "$status" -eq 0 ]
    [[ "$output" == *"变更配置"* ]]
}

@test "manual mentions sbox shortcut and GitHub project" {
    run show_manual
    [ "$status" -eq 0 ]
    [[ "$output" == *"sbox"* ]]
    [[ "$output" == *"github.com/MinimaxFlora/SBox"* ]]
    [[ "$output" != *"git.tatalvpai"* ]]
}

@test "help and version subcommands work without tty" {
    run bash "$SBOX_TEST_ROOT/sbox.sh" help
    [ "$status" -eq 0 ]
    [[ "$output" == *"子命令"* ]]
    [[ "$output" == *"install.sh"* ]]
    run bash "$SBOX_TEST_ROOT/sbox.sh" version
    [ "$status" -eq 0 ]
    [[ "$output" == SBox\ v* ]]
}

@test "unknown subcommand fails with usage" {
    run bash "$SBOX_TEST_ROOT/sbox.sh" nosuchcmd
    [ "$status" -eq 2 ]
}

@test "no arguments without tty prints usage instead of hanging" {
    run bash -c "bash '$SBOX_TEST_ROOT/sbox.sh' </dev/null"
    [ "$status" -eq 0 ]
    [[ "$output" == *"用法"* ]]
}

@test "main menu text mode is grouped with status dashboard" {
    run bash -c "
        export SBOX_STATE_DIR='$SBOX_STATE_DIR' SBOX_NO_GUM=1 SBOX_OFFLINE=1
        source '$SBOX_TEST_ROOT/tests/helper.bash'
        source_sbox_modules
        printf '0\n' | main_menu
    "
    [ "$status" -eq 0 ]
    [[ "$output" == *"╭─ 状态"* ]]
    [[ "$output" == *"── 安装管理 ──"* ]]
    [[ "$output" == *"── 高级功能 ──"* ]]
}

@test "menu choose passes styled gum options" {
    local fakebin="$SBOX_STATE_DIR/fakebin"
    mkdir -p "$fakebin"
    cat >"$fakebin/gum" <<'EOS'
#!/bin/sh
printf '%s\n' "$@" >"$GUM_ARGS_FILE"
cat >/dev/null
printf '3. 变更配置\n'
EOS
    chmod +x "$fakebin/gum"
    export GUM_ARGS_FILE="$SBOX_STATE_DIR/gum.args"
    PATH="$fakebin:$PATH" SBOX_NO_GUM="" SBOX_MENU_FORCE_GUM=1 \
        menu_choose "主菜单" "一键安装" "删除卸载" "变更配置"
    [ "$MENU_CHOICE" = "3" ]
    grep -q -- '--cursor.foreground' "$GUM_ARGS_FILE"
    grep -q -- '--header.foreground' "$GUM_ARGS_FILE"
    grep -q -- '--height' "$GUM_ARGS_FILE"
    grep -q '❯' "$GUM_ARGS_FILE"
}
