#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
# SBox — sing-box one-click management for VPS.
# Entry point: sources src/ modules, dispatches non-interactive
# subcommands, and renders the interactive menu. Feature logic lives
# in the modules; this file only routes to their functions.

# No set -e: the menu must survive a failed action and return to the
# dashboard instead of dropping the user back to the shell.
set -uo pipefail

# Resolve symlinks so the /usr/local/bin/sbox shortcut still finds the
# src/ modules next to the real script.
_sbox_resolve_root() {
    local path="${BASH_SOURCE[0]}" dir
    while [[ -L "$path" ]]; do
        dir="$(cd -- "$(dirname -- "$path")" && pwd)"
        path="$(readlink "$path")"
        [[ "$path" != /* ]] && path="$dir/$path"
    done
    cd -- "$(dirname -- "$path")" && pwd
}
SBOX_ROOT="$(_sbox_resolve_root)"
export SBOX_ROOT

# Explicit load order: core defaults first, then UI, feature layers,
# the system/menu layers, and the adapter last so it can unify the
# same-named helpers of common and service. Modules must only define
# functions — sourcing has no side effects.
_sbox_source_modules() {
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
        source "$SBOX_ROOT/$module"
    done
}

sbox_usage() {
    cat <<EOF
SBox v$(sbox_version) — sing-box 一键管理

用法:
  sbox                     打开交互菜单（需要终端）
  sbox <子命令> [参数...]   非交互执行

子命令:
  install                  一键安装 sing-box 五协议节点
  uninstall                卸载 sing-box 及 SBox 状态
  status                   查看服务与节点状态
  restart                  重启 sing-box 服务
  logs [行数]              查看 sing-box 日志（默认实时跟随）
  share                    刷新并查看节点分享链接/订阅
  update                   更新 SBox 脚本
  core [stable|beta|版本]  安装/更新/切换 sing-box 内核
  bbr                      启用 BBR+FQ 加速
  acme                     管理 ACME 域名/IP 证书
  warp                     WARP/WARP-plus/Psiphon 代理管理
  help                     显示本帮助
  version                  显示 SBox 版本

全局选项（放在子命令前）:
  --no-gum                 禁用 Gum，使用纯文本界面
  --debug                  输出调试日志

环境变量:
  SBOX_STATE_DIR           状态目录（默认 /etc/sbox，兼容旧 /etc/s-box）
  SBOX_NO_GUM=1            同 --no-gum
  SBOX_DEBUG=1             同 --debug

项目地址: $SBOX_PROJECT_URL
一键安装: bash <(curl -fsSL https://raw.githubusercontent.com/MinimaxFlora/SBox/main/install.sh)
EOF
}

# Route to a feature module. Several candidate names are accepted so
# modules written against the reference naming (uninstall_singbox,
# enable_bbr_fq, ...) integrate without a rename pass. A missing
# function means that module has not landed yet; report it plainly
# instead of crashing the menu.
# Usage: _sbox_dispatch <label> <fn...> -- [args...]
_sbox_dispatch() {
    local label="$1"
    shift
    local -a candidates=()
    while (($# > 0)) && [[ "$1" != "--" ]]; do
        candidates+=("$1")
        shift
    done
    [[ "${1:-}" == "--" ]] && shift
    local function_name
    for function_name in "${candidates[@]}"; do
        if declare -F "$function_name" >/dev/null; then
            "$function_name" "$@"
            return $?
        fi
    done
    sbox_log_error "功能模块尚未就绪: $label（缺少函数 ${candidates[*]}）"
    return 1
}

# Built-in fallbacks keep status/restart/logs useful before their
# modules land, and harmless afterwards (the module wins if present).
_sbox_cmd_status() {
    if declare -F sbox_status >/dev/null; then
        sbox_status "$@"
        return $?
    fi
    sbox_detect_all
    # shellcheck disable=SC2119 # no extra dashboard lines here
    ui_dashboard
    if sbox_service_is_active "$SBOX_SERVICE_NAME"; then
        ui_badge ok "$SBOX_SERVICE_NAME 服务运行中"
    elif [[ -e "$SBOX_SERVER_CONFIG" ]]; then
        ui_badge warn "$SBOX_SERVICE_NAME 已安装但未运行"
        return 1
    else
        ui_badge muted "sing-box 未安装，运行 sbox install 开始安装"
        return 1
    fi
}

_sbox_cmd_restart() {
    if declare -F sbox_service_restart >/dev/null; then
        sbox_service_restart "$@"
        return $?
    fi
    sbox_require_root || return 1
    sbox_detect_all
    ui_spin "重启 $SBOX_SERVICE_NAME 服务" -- \
        sbox_service_action restart "$SBOX_SERVICE_NAME"
}

_sbox_cmd_logs() {
    if declare -F sbox_logs >/dev/null; then
        sbox_logs "$@"
        return $?
    fi
    sbox_detect_all
    if sbox_has_systemd; then
        if [[ "${1:-}" =~ ^[0-9]+$ ]]; then
            journalctl -u "$SBOX_SERVICE_NAME" -o cat -n "$1" --no-pager
        else
            sbox_log_info "实时日志，Ctrl+C 退出"
            journalctl -u "$SBOX_SERVICE_NAME" -o cat -f
        fi
    elif [[ -r "$SBOX_LOG_FILE" ]]; then
        tail -n "${1:-100}" -- "$SBOX_LOG_FILE"
    else
        sbox_log_error "当前系统无 journald 且日志文件不存在: $SBOX_LOG_FILE"
        return 1
    fi
}

_sbox_cmd_install() {
    sbox_require_root || return 1
    sbox_detect_system || return 1
    _sbox_dispatch "一键安装" install_flow sbox_install -- "$@" || return $?
    # Shortcut is installed by the entry point so it exists even if a
    # future install module forgets; failure here is not fatal.
    sbox_install_shortcut "$SBOX_ROOT/sbox.sh" ||
        sbox_log_warn "快捷命令创建失败: $SBOX_SHORTCUT_PATH"
    sbox_log_success "安装完成，之后可直接运行 sbox 打开菜单"
}

# Menu labels are matched verbatim after selection, so keep them in
# one table: label|function|needs-root.
_sbox_menu_items=(
    "1. 一键安装 Sing-box|sbox_install|root"
    "2. 删除卸载 Sing-box|sbox_uninstall,uninstall_singbox|root"
    "3. 变更配置（域名/证书/UUID/订阅/CDN）|sbox_change_config,changeserv|root"
    "4. 更改主端口/多端口跳跃|sbox_port_manage,changeport|root"
    "5. 三通道域名分流|sbox_routing_manage,routing_menu,sbymfl|root"
    "6. 服务管理（启动/停止/重启）|sbox_service_manage,service_control_menu|root"
    "7. 更新 SBox 脚本|sbox_update,self_update_script|root"
    "8. 内核管理（更新/切换/指定版本）|sbox_core_manage,update_core_menu|root"
    "9. 刷新并查看节点/订阅|sbox_share,refresh_nodes_menu,sub_refresh|root"
    "10. 查看运行日志|_sbox_cmd_logs|"
    "11. 一键 BBR+FQ 加速|sbox_bbr,enable_bbr_fq|root"
    "12. 管理 ACME 域名/IP 证书|sbox_acme,acme_manage_entry|root"
    "13. Warp 解锁检测|sbox_warp_unlock,warp_unlock_entry|root"
    "14. WARP-plus-Socks5/Psiphon 代理|sbox_warp_proxy,warp_plus_menu,inssbwpph|root"
    "15. 刷新 IP 并更新节点|sbox_refresh_ip,change_ip_refresh|root"
    "16. 使用说明|_sbox_menu_help|"
    "0. 退出|_sbox_menu_exit|"
)

_sbox_menu_help() {
    sbox_usage >&2
    ui_text ""
    ui_text "五协议: VLESS-Reality-Vision、VMess-WS(+Argo)、Hysteria2、TUIC v5、AnyTLS"
    ui_text "状态目录: $SBOX_HOME    快捷命令: sbox"
}

_sbox_menu_exit() {
    return 0
}

sbox_main_menu() {
    # A dedicated menu module, when present, owns the full menu;
    # the table below is the placeholder until it lands.
    if declare -F main_menu >/dev/null; then
        main_menu
        return $?
    fi
    sbox_detect_all
    ui_ensure_gum || true
    local -a labels=()
    local item label function_name needs_root choice
    for item in "${_sbox_menu_items[@]}"; do
        labels+=("${item%%|*}")
    done

    while true; do
        ui_clear
        # shellcheck disable=SC2119 # no extra dashboard lines here
        ui_dashboard
        choice="$(ui_choose "请选择操作" "${labels[@]}")" || return 0
        for item in "${_sbox_menu_items[@]}"; do
            label="${item%%|*}"
            [[ "$label" == "$choice" ]] || continue
            function_name="$(cut -d'|' -f2 <<<"$item")"
            needs_root="$(cut -d'|' -f3 <<<"$item")"
            if [[ "$function_name" == "_sbox_menu_exit" ]]; then
                return 0
            fi
            if [[ "$needs_root" == "root" ]] && ! sbox_is_root; then
                sbox_log_error "此操作需要 root 权限，请使用 sudo sbox"
            elif [[ "$function_name" == "sbox_install" ]]; then
                _sbox_cmd_install || true
            else
                local -a candidates
                IFS=',' read -r -a candidates <<<"$function_name"
                _sbox_dispatch "$label" "${candidates[@]}" -- || true
            fi
            ui_pause "按回车返回菜单"
            break
        done
    done
}

sbox_main() {
    _sbox_source_modules

    # Global flags come before the subcommand so module arguments are
    # never reinterpreted by the entry point.
    while (($# > 0)); do
        case "$1" in
        --no-gum)
            export SBOX_NO_GUM=1
            shift
            ;;
        --debug)
            export SBOX_DEBUG=1
            shift
            ;;
        *) break ;;
        esac
    done

    local command="${1:-}"
    if (($# > 0)); then
        shift
    fi

    case "$command" in
    "")
        if [[ -t 0 && -t 1 ]]; then
            sbox_main_menu
        else
            sbox_usage
        fi
        ;;
    install) _sbox_cmd_install "$@" ;;
    uninstall)
        sbox_require_root || return 1
        _sbox_dispatch "删除卸载" uninstall_singbox -- "$@"
        ;;
    status) _sbox_cmd_status "$@" ;;
    restart) _sbox_cmd_restart "$@" ;;
    logs) _sbox_cmd_logs "$@" ;;
    share)
        sbox_require_root || return 1
        _sbox_dispatch "节点分享/订阅" sbshare sub_refresh -- "$@"
        ;;
    update)
        sbox_require_root || return 1
        _sbox_dispatch "更新脚本" self_update_script -- "$@"
        ;;
    core)
        sbox_require_root || return 1
        _sbox_dispatch "内核管理" core_manage update_core_menu -- "$@"
        ;;
    bbr)
        sbox_require_root || return 1
        _sbox_dispatch "BBR 加速" enable_bbr_fq -- "$@"
        ;;
    acme)
        sbox_require_root || return 1
        _sbox_dispatch "ACME 证书" acme_manage acme_manage_entry -- "$@"
        ;;
    warp)
        sbox_require_root || return 1
        _sbox_dispatch "WARP 代理管理" warp_manage warp_unlock_entry -- "$@"
        ;;
    help | -h | --help) sbox_usage ;;
    version | -v | --version)
        printf 'SBox v%s\n' "$(sbox_version)"
        ;;
    *)
        sbox_log_error "未知子命令: $command"
        sbox_usage >&2
        return 2
        ;;
    esac
}

# Run only when executed, so tests can source the dispatch table.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    sbox_main "$@"
fi
