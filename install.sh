#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# SBox one-click installer: downloads the GitHub archive, verifies its
# structure, installs to /usr/local/lib/sbox with a /usr/local/bin/sbox
# shortcut, then opens the menu (or runs the given subcommand).
#
#   bash <(curl -fsSL https://raw.githubusercontent.com/MinimaxFlora/SBox/main/install.sh)
#   bash <(curl -fsSL .../install.sh) install --yes
#
# Environment overrides (mainly for testing):
#   SBOX_BRANCH       branch to install (default main)
#   SBOX_ARCHIVE_URL  full archive URL (default GitHub archive of branch)
#   SBOX_LIB_DIR      install directory (default /usr/local/lib/sbox)
#   SBOX_BIN_DIR      shortcut directory (default /usr/local/bin)
#   SBOX_SKIP_MENU=1  install only, do not open the menu
set -uo pipefail

SBOX_BRANCH="${SBOX_BRANCH:-main}"
SBOX_ARCHIVE_URL="${SBOX_ARCHIVE_URL:-https://github.com/MinimaxFlora/SBox/archive/refs/heads/${SBOX_BRANCH}.tar.gz}"
SBOX_LIB_DIR="${SBOX_LIB_DIR:-/usr/local/lib/sbox}"
SBOX_BIN_DIR="${SBOX_BIN_DIR:-/usr/local/bin}"

sbox_installer_error() {
    printf '错误：%s\n' "$*" >&2
}

sbox_installer_main() {
    if [[ "${EUID:-$(id -u)}" -ne 0 && "${SBOX_ALLOW_NONROOT:-0}" != "1" ]]; then
        sbox_installer_error "请使用 root 运行：sudo bash <(curl -fsSL https://raw.githubusercontent.com/MinimaxFlora/SBox/main/install.sh)"
        return 1
    fi
    local cmd
    for cmd in curl tar; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            sbox_installer_error "缺少必需命令：${cmd}，请先用系统包管理器安装"
            return 1
        fi
    done

    local tmp_dir
    tmp_dir="$(mktemp -d)" || return 1
    # shellcheck disable=SC2064 # expand now: tmp_dir is final here
    trap "rm -rf -- '$tmp_dir'" EXIT

    printf '正在下载 SBox（%s）……\n' "$SBOX_ARCHIVE_URL"
    local -a curl_proto=(--proto '=https')
    if [[ "${SBOX_ALLOW_HTTP_DOWNLOAD:-0}" == "1" ]]; then
        # Explicit opt-in for mirrors/tests; default stays HTTPS-only.
        curl_proto=(--proto '=http,https,file')
    fi
    if ! curl -fL --retry 2 "${curl_proto[@]}" \
        -o "$tmp_dir/sbox.tar.gz" "$SBOX_ARCHIVE_URL"; then
        sbox_installer_error "下载失败，请检查网络后重试"
        return 1
    fi
    # Reject archives with absolute or parent-traversing paths before
    # extracting anything as root.
    if tar -tzf "$tmp_dir/sbox.tar.gz" 2>/dev/null |
        grep -qE '^/|(^|/)\.\.(/|$)'; then
        sbox_installer_error "安装包内容异常，已中止"
        return 1
    fi
    mkdir -p "$tmp_dir/extract" || return 1
    if ! tar -xzf "$tmp_dir/sbox.tar.gz" -C "$tmp_dir/extract" \
        --strip-components=1; then
        sbox_installer_error "安装包解压失败"
        return 1
    fi

    # Verify the expected structure and shell syntax before replacing
    # any existing installation.
    local file
    for file in sbox.sh install.sh VERSION \
        src/core/common.sh src/ui/ui.sh \
        src/protocols/protocols.sh src/certificate/cert.sh \
        src/modules/argo.sh src/modules/menu.sh src/modules/adapter.sh \
        src/network/network.sh src/services/service.sh \
        src/subscription/subscription.sh; do
        if [[ ! -f "$tmp_dir/extract/$file" ]]; then
            sbox_installer_error "安装包校验未通过：缺少 ${file}"
            return 1
        fi
        if [[ "$file" == *.sh ]] && ! bash -n "$tmp_dir/extract/$file"; then
            sbox_installer_error "安装包校验未通过：${file} 语法错误"
            return 1
        fi
    done
    local version
    version="$(head -n 1 "$tmp_dir/extract/VERSION" | tr -d '[:space:]')"
    if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]]; then
        sbox_installer_error "安装包校验未通过：VERSION 无效（${version:-空}）"
        return 1
    fi

    mkdir -p "$SBOX_LIB_DIR" "$SBOX_BIN_DIR" || return 1
    if [[ -d "$SBOX_LIB_DIR/src" ]]; then
        rm -rf "${SBOX_LIB_DIR}.bak"
        cp -a "$SBOX_LIB_DIR" "${SBOX_LIB_DIR}.bak" 2>/dev/null || true
    fi
    if ! cp -a "$tmp_dir/extract/." "$SBOX_LIB_DIR/"; then
        sbox_installer_error "安装写入失败，旧版本备份在 ${SBOX_LIB_DIR}.bak"
        return 1
    fi
    chmod +x "$SBOX_LIB_DIR/sbox.sh" "$SBOX_LIB_DIR/install.sh" || return 1
    ln -sfn "$SBOX_LIB_DIR/sbox.sh" "$SBOX_BIN_DIR/sbox" || return 1

    printf 'SBox v%s 已安装：%s（快捷命令 sbox）\n' \
        "$version" "$SBOX_LIB_DIR"
    trap - EXIT
    rm -rf -- "$tmp_dir"

    if [[ "${SBOX_SKIP_MENU:-0}" == "1" && $# -eq 0 ]]; then
        return 0
    fi
    if (($# > 0)); then
        exec "$SBOX_BIN_DIR/sbox" "$@"
    elif [[ -t 0 && -t 1 ]]; then
        exec "$SBOX_BIN_DIR/sbox"
    else
        printf '运行 sbox 打开菜单，或 sbox install 一键安装节点。\n'
    fi
}

sbox_installer_main "$@"
