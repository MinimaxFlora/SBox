#!/usr/bin/env bats

load helper

setup() {
    setup_sbox_env
    INSTALL_TMP="$(mktemp -d)"
    mkdir -p "$INSTALL_TMP/pkg"
    cp -a "$SBOX_TEST_ROOT/sbox.sh" "$SBOX_TEST_ROOT/install.sh" \
        "$SBOX_TEST_ROOT/VERSION" "$SBOX_TEST_ROOT/src" "$INSTALL_TMP/pkg/"
    tar -czf "$INSTALL_TMP/sbox.tar.gz" -C "$INSTALL_TMP" pkg
}

teardown() {
    rm -rf "$INSTALL_TMP"
}

@test "installer installs archive to lib dir with sbox shortcut" {
    run env SBOX_ALLOW_NONROOT=1 SBOX_ALLOW_HTTP_DOWNLOAD=1 \
        SBOX_ARCHIVE_URL="file://$INSTALL_TMP/sbox.tar.gz" \
        SBOX_LIB_DIR="$INSTALL_TMP/lib/sbox" \
        SBOX_BIN_DIR="$INSTALL_TMP/bin" \
        SBOX_SKIP_MENU=1 \
        bash "$SBOX_TEST_ROOT/install.sh"
    [ "$status" -eq 0 ]
    [ -x "$INSTALL_TMP/lib/sbox/sbox.sh" ]
    [ -L "$INSTALL_TMP/bin/sbox" ]
    run "$INSTALL_TMP/bin/sbox" version
    [ "$status" -eq 0 ]
    [[ "$output" == SBox\ v* ]]
    run "$INSTALL_TMP/bin/sbox" help
    [ "$status" -eq 0 ]
}

@test "installer rejects archive missing modules" {
    mkdir -p "$INSTALL_TMP/bad"
    printf '0.1.0\n' >"$INSTALL_TMP/bad/VERSION"
    tar -czf "$INSTALL_TMP/bad.tar.gz" -C "$INSTALL_TMP" bad
    run env SBOX_ALLOW_NONROOT=1 SBOX_ALLOW_HTTP_DOWNLOAD=1 \
        SBOX_ARCHIVE_URL="file://$INSTALL_TMP/bad.tar.gz" \
        SBOX_LIB_DIR="$INSTALL_TMP/lib2/sbox" \
        SBOX_BIN_DIR="$INSTALL_TMP/bin2" \
        SBOX_SKIP_MENU=1 \
        bash "$SBOX_TEST_ROOT/install.sh"
    [ "$status" -ne 0 ]
    [[ "$output" == *"校验未通过"* ]]
    [ ! -e "$INSTALL_TMP/bin2/sbox" ]
}

@test "installer fails cleanly on download error" {
    run env SBOX_ALLOW_NONROOT=1 SBOX_ALLOW_HTTP_DOWNLOAD=1 \
        SBOX_ARCHIVE_URL="file://$INSTALL_TMP/does-not-exist.tar.gz" \
        SBOX_LIB_DIR="$INSTALL_TMP/lib3/sbox" \
        SBOX_BIN_DIR="$INSTALL_TMP/bin3" \
        SBOX_SKIP_MENU=1 \
        bash "$SBOX_TEST_ROOT/install.sh"
    [ "$status" -ne 0 ]
    [[ "$output" == *"下载失败"* ]]
}
