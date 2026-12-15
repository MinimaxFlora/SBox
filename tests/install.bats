#!/usr/bin/env bats
load helper

setup() {
    setup_sandbox
    # Start from a clean slate for the installer.
    rm -rf "$SB233_ETC" "$SB233_LOCAL_BIN"
    mkdir -p "$SB233_LOCAL_BIN"
    export SB233_SKIP_DEPS=1
    export SB233_SKIP_IP_CHECK=1
    export SB233_LANG_SET=1
}

make_core_tarball() {
    local dir="$BATS_TEST_TMPDIR/pkg/sing-box-1.14.9-linux-amd64"
    make_mock_core "$dir/sing-box" "1.14.9"
    tar -czf "$BATS_TEST_TMPDIR/core.tar.gz" -C "$BATS_TEST_TMPDIR/pkg" \
        sing-box-1.14.9-linux-amd64
}

@test "local install with local core creates no default node" {
    make_core_tarball
    cd "$REPO_ROOT"
    run bash install.sh -l -f "$BATS_TEST_TMPDIR/core.tar.gz"
    [ "$status" -eq 0 ]
    [ -x "$SB233_ETC/bin/sing-box" ]
    [ -f "$SB233_ETC/sh/sing-box.sh" ]
    [ -f "$SB233_ETC/sh/src/i18n.sh" ]
    [ -L "$SB233_LOCAL_BIN/sing-box" ]
    [ -L "$SB233_LOCAL_BIN/sb" ]
    grep -q "alias sb=" "$SB233_BASHRC"
    [ "$(find "$SB233_ETC/conf" -name '*.json' 2>/dev/null | wc -l)" -eq 0 ]
    [ "$(cat "$SB233_ETC/channel")" = "stable" ]
}

@test "install --beta downloads beta core via mock" {
    cd "$REPO_ROOT"
    run bash install.sh -l --beta
    [ "$status" -eq 0 ]
    [ "$(cat "$SB233_ETC/channel")" = "beta" ]
    run "$SB233_ETC/bin/sing-box" version
    [[ "$output" == *"1.15.0-beta.1"* ]]
}

@test "install refuses double install and conflicting flags" {
    make_core_tarball
    cd "$REPO_ROOT"
    bash install.sh -l -f "$BATS_TEST_TMPDIR/core.tar.gz" >/dev/null
    run bash install.sh -l -f "$BATS_TEST_TMPDIR/core.tar.gz"
    [ "$status" -ne 0 ]
    run bash install.sh -f x.tar.gz -v v1.0.0
    [ "$status" -ne 0 ]
    run bash install.sh --help
    [ "$status" -eq 0 ]
    [[ "$output" == *"install.sh"* ]]
}
