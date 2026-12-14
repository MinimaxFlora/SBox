#!/usr/bin/env bats

load helper

setup() {
    setup_sbox_env
    source_sbox_modules
}

@test "port validation accepts range and rejects junk" {
    sbox_validate_port 443
    sbox_validate_port 65535
    ! sbox_validate_port 0
    ! sbox_validate_port 65536
    ! sbox_validate_port abc
    ! sbox_validate_port ""
    ! sbox_validate_port "80x"
}

@test "domain uuid version validation" {
    sbox_validate_domain example.com
    ! sbox_validate_domain "not a domain"
    ! sbox_validate_domain "-bad-.com"
    sbox_validate_uuid 11111111-2222-4333-8444-555555555555
    ! sbox_validate_uuid not-a-uuid
    sbox_validate_version 1.13.0
    ! sbox_validate_version latest
    valid_core_version 1.10.7
    valid_core_version 1.13.0-alpha.1
    ! valid_core_version 1.9.0
    ! valid_core_version abc
}

@test "ui_confirm honours default and explicit answers" {
    run bash -c "
        export SBOX_STATE_DIR='$SBOX_STATE_DIR' SBOX_NO_GUM=1
        source '$SBOX_TEST_ROOT/tests/helper.bash'
        source_sbox_modules
        printf '\n' | ui_confirm 'ok?' yes
    "
    [ "$status" -eq 0 ]
    run bash -c "
        export SBOX_STATE_DIR='$SBOX_STATE_DIR' SBOX_NO_GUM=1
        source '$SBOX_TEST_ROOT/tests/helper.bash'
        source_sbox_modules
        printf 'n\n' | ui_confirm 'ok?' yes
    "
    [ "$status" -ne 0 ]
    run bash -c "
        export SBOX_STATE_DIR='$SBOX_STATE_DIR' SBOX_NO_GUM=1
        source '$SBOX_TEST_ROOT/tests/helper.bash'
        source_sbox_modules
        printf 'maybe\ny\n' | ui_confirm 'ok?' no
    "
    [ "$status" -eq 0 ]
}

@test "ui_choose text fallback picks by number and reprompts" {
    run bash -c "
        export SBOX_STATE_DIR='$SBOX_STATE_DIR' SBOX_NO_GUM=1
        source '$SBOX_TEST_ROOT/tests/helper.bash'
        source_sbox_modules
        printf '9\n2\n' | ui_choose 'pick' one two three
    "
    [ "$status" -eq 0 ]
    [[ "$output" == *"two"* ]]
}

@test "ui_input returns default on empty line" {
    run bash -c "
        export SBOX_STATE_DIR='$SBOX_STATE_DIR' SBOX_NO_GUM=1
        source '$SBOX_TEST_ROOT/tests/helper.bash'
        source_sbox_modules
        printf '\n' | ui_input 'name' default-value
    "
    [ "$status" -eq 0 ]
    [[ "$output" == *"default-value"* ]]
}

@test "missing command is reported, not a crash" {
    run sbox_require_commands definitely-not-a-real-command-xyz
    [ "$status" -ne 0 ]
    [[ "$output" == *"缺少必需命令"* ]]
}

@test "environment detection fills both naming schemes" {
    sbox_detect_system
    [ -n "$system" ]
    [ -n "$cpu" ]
    [ -n "$SBOX_ARCH" ]
    [ "$cpu" = "$SBOX_ARCH" ]
    [ -n "$SBOX_OS_NAME" ]
}

@test "state dir aliases are unified and default paths agree" {
    [ "$SBOX_STATE_DIR" = "$SBOX_HOME" ]
    [ "$SBOX_STATE_DIR" = "$SBOX_DIR" ]
    [ "$SBOX_CONFIG" = "$SBOX_STATE_DIR/server.json" ]
    [ "$SBOX_PROJECT_URL" = "https://github.com/MinimaxFlora/SBox" ]
    [[ "$SBOX_UPDATE_URL" == *"raw.githubusercontent.com/MinimaxFlora/SBox"* ]]
    [[ "$SBOX_VERSION_URL" == *"raw.githubusercontent.com/MinimaxFlora/SBox"* ]]
    [ "$SBOX_SCRIPT_PATH" = "/usr/local/bin/sbox" ]
}
