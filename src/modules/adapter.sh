#!/usr/bin/env bash
# shellcheck shell=bash
# SBox 适配层：把菜单层期望的约定名函数映射到各功能层
# （proto_/cert_/argo_/sub_/net_ 与 service 层），交互统一走 ui 层。
# 本文件最后加载，可统一 common 与 service 两层同名探测函数的语义。
# 只定义函数，source 无副作用。

: "${SBOX_DIR:=${SBOX_STATE_DIR:-${SBOX_HOME:-/etc/sbox}}}"
: "${SBOX_SERVICE_NAME:=sing-box}"

# service 层的 sbox_detect_system 填充 system/cpu/virt 等兼容全局量，
# common 层的 sbox_detect_all 填充 SBOX_* 变量；统一入口两者都跑，
# 并同步 SBOX_INIT 与 SBOX_INIT_SYSTEM 两种命名。
if declare -F sbox_detect_system >/dev/null 2>&1; then
    # shellcheck disable=SC2317 # 函数体由 declare -f 生成后改名
    eval "$(declare -f sbox_detect_system |
        sed '1s/^sbox_detect_system/_adapter_service_detect_system/')"
fi

sbox_detect_system() {
    if declare -F sbox_detect_all >/dev/null 2>&1; then
        sbox_detect_all
    fi
    if declare -F _adapter_service_detect_system >/dev/null 2>&1; then
        _adapter_service_detect_system || return 1
    fi
    # 两层 init 命名互相同步，任一层探测到结果另一层都能用。
    if [[ -n "${SBOX_INIT_SYSTEM:-}" && "${SBOX_INIT_SYSTEM}" != "none" ]]; then
        SBOX_INIT="$SBOX_INIT_SYSTEM"
    elif [[ -n "${SBOX_INIT:-}" && "${SBOX_INIT}" != "unknown" ]]; then
        SBOX_INIT_SYSTEM="$SBOX_INIT"
    fi
    cpu="${cpu:-${SBOX_ARCH:-}}"
    virt="${virt:-${SBOX_VIRT:-}}"
    export SBOX_INIT SBOX_INIT_SYSTEM
}

sbox_detect_arch() {
    if declare -F _sbox_detect_arch_impl >/dev/null 2>&1; then
        _sbox_detect_arch_impl
        cpu="${SBOX_ARCH:-}"
        [[ -n "$cpu" ]] || {
            sbox_error "不支持的处理器架构：${SBOX_ARCH_RAW:-$(uname -m)}"
            return 1
        }
    else
        case "$(uname -m)" in
        x86_64 | amd64) cpu="amd64" ;;
        aarch64 | arm64) cpu="arm64" ;;
        armv7l | armv7) cpu="armv7" ;;
        *)
            sbox_error "不支持的处理器架构：$(uname -m)"
            return 1
            ;;
        esac
    fi
}

sbox_detect_virt() {
    if declare -F _sbox_detect_virt_impl >/dev/null 2>&1; then
        _sbox_detect_virt_impl
        virt="${SBOX_VIRT:-unknown}"
    fi
    if [[ -z "${virt:-}" || "$virt" == "unknown" ]] &&
        command -v virt-what >/dev/null 2>&1; then
        virt="$(virt-what 2>/dev/null | head -n 1 || true)"
        [[ -n "$virt" ]] || virt="unknown"
        SBOX_VIRT="$virt"
    fi
}

# 协议/证书/网络层配置变更后的重启钩子。服务尚未注册时静默跳过，
# 使安装编排中途的配置生成不因服务不存在而失败。
sbox_restart_service() {
    if [[ "${SBOX_NO_RESTART:-0}" == "1" ]]; then
        return 0
    fi
    if [[ ! -f "${SBOX_DIR}/server.json" && ! -f "${SBOX_DIR}/sb.json" ]]; then
        return 0
    fi
    if [[ ! -f "/etc/systemd/system/${SBOX_SERVICE_NAME:-sing-box}.service" &&
        ! -f "/etc/init.d/${SBOX_SERVICE_NAME:-sing-box}" ]]; then
        return 0
    fi
    restartsb
}

# Argo 隧道变更后刷新链接与客户端配置（静默，失败不阻断隧道操作）。
sbox_argo_changed() {
    if [[ -f "${SBOX_DIR}/server.json" || -f "${SBOX_DIR}/sb.json" ]]; then
        sub_refresh >/dev/null 2>&1 || true
    fi
}

# ---- 交互小工具（ui 层，纯文本回退可被管道驱动） ----

# _adapter_choose <标题> <选项...>：输出所选序号（从 1 起），取消输出 0。
_adapter_choose() {
    local title="$1"
    shift
    local -a labels=()
    local picked n=0 item
    for item in "$@"; do
        n=$((n + 1))
        labels+=("${n}. ${item}")
    done
    picked="$(ui_choose "$title" "${labels[@]}")" || {
        printf '0\n'
        return 0
    }
    printf '%s\n' "${picked%%.*}"
}

_adapter_input() {
    ui_input "$1" "${2:-}"
}

_adapter_confirm() {
    # SBOX_YES=1 时非交互确认全部通过（自动化安装/测试）。
    if [[ "${SBOX_YES:-0}" == "1" ]]; then
        return 0
    fi
    ui_confirm "$1" "${2:-no}"
}

_adapter_state_dir() {
    printf '%s\n' "${SBOX_STATE_DIR:-${SBOX_DIR:-/etc/sbox}}"
}

# 刷新并展示节点链接/订阅（菜单 9、改端口后静默调用）。
sbshare() {
    sub_refresh || return 1
    if [[ "${1:-}" != "--no-show" ]]; then
        sub_show --qr
    fi
}

# ---- 安装编排（主菜单 1） ----
# 非交互参数：--yes --core latest|legacy|<版本> --cert self-signed|
# acme-domain:<域名>|acme-ip:<IP> --ports auto|custom --uuid <uuid>
# --argo off|temp|fixed:<域名> --force（重建协议状态）
install_flow() {
    local core_target="" cert_choice="" ports_mode="" uuid_value=""
    local argo_mode="" force_state=0
    while (($# > 0)); do
        case "$1" in
        --yes)
            export SBOX_YES=1
            shift
            ;;
        --core)
            core_target="${2:-}"
            shift 2
            ;;
        --cert)
            cert_choice="${2:-}"
            shift 2
            ;;
        --ports)
            ports_mode="${2:-}"
            shift 2
            ;;
        --uuid)
            uuid_value="${2:-}"
            shift 2
            ;;
        --argo)
            argo_mode="${2:-}"
            shift 2
            ;;
        --force)
            force_state=1
            shift
            ;;
        *)
            sbox_error "未知安装参数：$1"
            return 2
            ;;
        esac
    done

    if [[ "${SBOX_ALLOW_NONROOT:-0}" != "1" ]]; then
        sbox_require_root || return 1
    fi
    sbox_detect_system || return 1
    sbox_info "SBox 一键安装：${os_name:-$system} / ${cpu} / ${virt}"

    # 一、依赖与环境
    if [[ "${SBOX_YES:-0}" != "1" ]] &&
        _adapter_confirm "是否开放全部端口并关闭防火墙？（默认否，请自行在 VPS 后台开放端口）" no; then
        close_firewall
    fi
    install_dependencies || return 1
    fix_openvz_tun || return 1
    if declare -F ui_ensure_gum >/dev/null 2>&1; then
        ui_ensure_gum || true
    fi
    mkdir -p "$(_adapter_state_dir)" || return 1
    chmod 700 "$(_adapter_state_dir)" 2>/dev/null || true

    # 二、sing-box 内核
    if [[ -z "$core_target" && "${SBOX_YES:-0}" != "1" ]]; then
        local choice
        choice="$(_adapter_choose "请选择 sing-box 内核版本" \
            "最新正式版（支持 AnyTLS，回车默认选 1）" \
            "旧版 ${SBOX_LEGACY_CORE_VERSION:-1.10.7}（无 AnyTLS）")"
        case "$choice" in
        2) core_target="legacy" ;;
        *) core_target="latest" ;;
        esac
    fi
    install_core "${core_target:-latest}" || return 1
    core_installed_version >/dev/null

    # 三、证书：先确保自签可用，再按选择申请/切换 ACME。
    cert_ensure_self_signed || return 1
    if [[ -z "$cert_choice" && "${SBOX_YES:-0}" != "1" ]]; then
        local cert_pick
        if cert_acme_exists; then
            cert_pick="$(_adapter_choose "检测到已有 ACME 证书（$(cert_acme_identity)）" \
                "使用自签证书（VMess 明文，可用 Argo/CDN）" \
                "使用已有 ACME 证书（VMess 开启 TLS）")"
            [[ "$cert_pick" == "2" ]] && cert_choice="acme-existing"
        else
            cert_pick="$(_adapter_choose "请选择证书模式" \
                "自签证书（默认，VMess 明文，可用 Argo/CDN）" \
                "申请 ACME 域名证书（80 端口验证）" \
                "申请 ACME IP 证书（80 端口验证，短效自动续期）")"
            case "$cert_pick" in
            2)
                local domain
                domain="$(_adapter_input "请输入已解析到本机的域名")" || return 1
                cert_choice="acme-domain:${domain}"
                ;;
            3)
                detect_public_ips >/dev/null 2>&1 || true
                local ip
                ip="$(_adapter_input "请输入本机公网 IP" "${v4:-${v6:-}}")" || return 1
                cert_choice="acme-ip:${ip}"
                ;;
            *) cert_choice="self-signed" ;;
            esac
        fi
    fi
    case "${cert_choice:-self-signed}" in
    self-signed)
        cert_switch all self-signed >/dev/null 2>&1 || true
        ;;
    acme-existing)
        cert_switch all acme || return 1
        ;;
    acme-domain:*)
        if cert_acme_issue_domain "${cert_choice#acme-domain:}"; then
            cert_switch all acme || return 1
            cert_install_renew_cron || sbox_warn "续期 cron 安装失败，请手动续期"
        else
            sbox_warn "ACME 域名证书申请失败，回退自签证书"
            cert_switch all self-signed >/dev/null 2>&1 || true
        fi
        ;;
    acme-ip:*)
        if cert_acme_issue_ip "${cert_choice#acme-ip:}"; then
            cert_switch all acme || return 1
            cert_install_renew_cron || sbox_warn "续期 cron 安装失败，请手动续期"
        else
            sbox_warn "ACME IP 证书申请失败，回退自签证书"
            cert_switch all self-signed >/dev/null 2>&1 || true
        fi
        ;;
    *)
        sbox_error "未知证书选项：${cert_choice}"
        return 2
        ;;
    esac

    # 四、协议状态与端口（UUID 共用，VMess path 由 UUID 派生）
    if [[ "$force_state" == "1" ]]; then
        proto_init_state --force || return 1
    else
        proto_init_state || return 1
    fi
    if [[ -n "$uuid_value" ]]; then
        proto_set_uuid "$uuid_value" || return 1
    elif [[ "${SBOX_YES:-0}" != "1" ]]; then
        local uuid_input
        uuid_input="$(_adapter_input "全协议 UUID（回车随机生成）" "$(proto_uuid)")" || return 1
        if [[ -n "$uuid_input" && "$uuid_input" != "$(proto_uuid)" ]]; then
            proto_set_uuid "$uuid_input" || return 1
        fi
    fi
    if [[ -z "$ports_mode" && "${SBOX_YES:-0}" != "1" ]]; then
        local port_pick
        port_pick="$(_adapter_choose "请选择端口方式" \
            "自动随机端口（VMess 用 CDN 标准端口）" \
            "逐协议自定义端口")"
        [[ "$port_pick" == "2" ]] && ports_mode="custom" || ports_mode="auto"
    fi
    if [[ "${ports_mode:-auto}" == "custom" ]]; then
        local proto label port_input
        for proto in vless vmess hysteria2 tuic anytls; do
            case "$proto" in
            vless) label="VLESS-Reality" ;;
            vmess) label="VMess-WS" ;;
            hysteria2) label="Hysteria2" ;;
            tuic) label="TUIC v5" ;;
            anytls) label="AnyTLS" ;;
            esac
            if [[ "$proto" == "anytls" ]] && core_is_legacy; then
                continue
            fi
            port_input="$(_adapter_input "${label} 端口（回车随机）" "$(proto_port "$proto")")" || return 1
            if [[ -n "$port_input" && "$port_input" != "$(proto_port "$proto")" ]]; then
                proto_set_port "$proto" "$port_input" || return 1
            fi
        done
    else
        proto_set_ports_auto || return 1
    fi

    # 五、生成服务端配置并注册服务
    proto_regenerate || return 1
    sbservice || return 1
    if ! service_is_active; then
        sbox_error "sing-box 服务未运行，请选主菜单 10 查看日志"
        return 1
    fi

    # 六、Argo 隧道（可选，仅 VMess 明文时可用）
    if [[ -z "$argo_mode" && "${SBOX_YES:-0}" != "1" &&
        "$(cert_vmess_tls_enabled)" != "true" ]]; then
        local argo_pick
        argo_pick="$(_adapter_choose "是否添加 Argo 隧道（VMess CDN 入口）" \
            "不添加" "添加临时隧道" "添加固定隧道")"
        case "$argo_pick" in
        2) argo_mode="temp" ;;
        3) argo_mode="fixed" ;;
        *) argo_mode="off" ;;
        esac
    fi
    case "${argo_mode:-off}" in
    off) ;;
    temp) argo_temp_start || sbox_warn "Argo 临时隧道启动失败，可稍后在变更配置中重试" ;;
    fixed | fixed:*)
        local fixed_domain="${argo_mode#fixed:}" fixed_token=""
        [[ "$fixed_domain" == "fixed" ]] && fixed_domain=""
        if [[ -z "$fixed_domain" ]]; then
            fixed_domain="$(_adapter_input "固定隧道域名（Zero Trust 中已绑定）")" || return 1
        fi
        fixed_token="$(ui_input_password "固定隧道 Token")" || return 1
        argo_fixed_setup "$fixed_domain" "$fixed_token" ||
            sbox_warn "Argo 固定隧道设置失败，可稍后在变更配置中重试"
        ;;
    *)
        sbox_error "未知 Argo 选项：${argo_mode}"
        return 2
        ;;
    esac

    # 七、快捷命令、版本记录与订阅刷新
    if declare -F sbox_install_shortcut >/dev/null 2>&1 && [[ -n "${SBOX_ROOT:-}" ]]; then
        sbox_install_shortcut "$SBOX_ROOT/sbox.sh" ||
            sbox_warn "快捷命令创建失败：${SBOX_SHORTCUT_PATH:-/usr/local/bin/sbox}"
    fi
    if [[ -n "${SBOX_ROOT:-}" && -r "$SBOX_ROOT/VERSION" ]]; then
        cp -f "$SBOX_ROOT/VERSION" "${SBOX_DIR}/v" 2>/dev/null || true
    fi
    wgcfgo >/dev/null 2>&1 || true
    sbshare || return 1
    sbox_info "安装完成。之后运行 sbox 打开菜单，选 9 查看节点与订阅。"
    sbox_warn "请确保 VPS 后台安全组已开放所用 TCP/UDP 端口。"
}
instsllsingbox() { install_flow "$@"; }
sbox_install() { install_flow "$@"; }

# ---- 变更配置子菜单 1-9 ----

# 1. Reality 伪装域名 / 自签↔ACME 证书切换 / TLS 开关
changeym() {
    while true; do
        local choice
        choice="$(_adapter_choose "域名/证书/TLS 变更" \
            "Reality 伪装域名（当前 $(proto_reality_sni 2>/dev/null || printf 'apple.com')）" \
            "VMess 证书模式（当前 $(cert_mode vmess)，TLS=$(cert_vmess_tls_enabled)）" \
            "Hysteria2 证书模式（当前 $(cert_mode hysteria2)）" \
            "TUIC 证书模式（当前 $(cert_mode tuic)）" \
            "AnyTLS 证书模式（当前 $(cert_mode anytls)）" \
            "全部切到 ACME 证书" \
            "全部切回自签证书" \
            "返回")"
        case "$choice" in
        1)
            local sni
            sni="$(_adapter_input "Reality 伪装域名" "$(proto_reality_sni)")" || return 1
            [[ -n "$sni" ]] && proto_set_reality_sni "$sni" && sbshare --no-show
            ;;
        2 | 3 | 4 | 5)
            local proto_name
            case "$choice" in
            2) proto_name="vmess" ;;
            3) proto_name="hysteria2" ;;
            4) proto_name="tuic" ;;
            5) proto_name="anytls" ;;
            esac
            if [[ "$(cert_mode "$proto_name")" == "acme" ]]; then
                cert_switch "$proto_name" self-signed || return 1
            else
                cert_switch "$proto_name" acme || return 1
            fi
            sbshare --no-show
            ;;
        6)
            cert_switch all acme || return 1
            sbshare --no-show
            ;;
        7)
            cert_switch all self-signed || return 1
            sbshare --no-show
            ;;
        *) return 0 ;;
        esac
    done
}

# 2. 全协议 UUID / VMess Path
changeuuid() {
    while true; do
        local choice
        choice="$(_adapter_choose "UUID / Path 变更（当前 UUID $(proto_uuid 2>/dev/null)）" \
            "随机生成新 UUID（全协议同步）" \
            "自定义 UUID" \
            "自定义 VMess WS Path（当前 $(proto_vmess_path 2>/dev/null)）" \
            "轮换 Reality 密钥对与 short_id" \
            "返回")"
        case "$choice" in
        1)
            _adapter_confirm "更换 UUID 后旧节点链接全部失效，确认？" no || continue
            proto_set_uuid || return 1
            sbshare --no-show
            sbox_info "新 UUID：$(proto_uuid)"
            ;;
        2)
            local value
            value="$(_adapter_input "请输入 UUID")" || return 1
            proto_set_uuid "$value" || return 1
            sbshare --no-show
            ;;
        3)
            local path
            path="$(_adapter_input "VMess WS Path" "$(proto_vmess_path)")" || return 1
            proto_set_vmess_path "$path" || return 1
            sbshare --no-show
            ;;
        4)
            _adapter_confirm "轮换 Reality 密钥后旧 VLESS 链接失效，确认？" no || continue
            proto_rotate_reality || return 1
            sbshare --no-show
            ;;
        *) return 0 ;;
        esac
    done
}

# 3. Argo 临时/固定隧道
cfargo_ym() {
    if [[ "$(cert_vmess_tls_enabled)" == "true" ]]; then
        sbox_warn "VMess 已开启 TLS，Argo 隧道不可用（先切回自签/明文）"
        return 0
    fi
    while true; do
        argo_status || true
        local choice
        choice="$(_adapter_choose "Argo 隧道（VMess 端口 $(proto_port vmess 2>/dev/null)）" \
            "启动/重置临时隧道" \
            "停止临时隧道" \
            "设置固定隧道（Token + 域名）" \
            "停止固定隧道" \
            "临时+固定同时运行" \
            "全部停止" \
            "返回")"
        case "$choice" in
        1) argo_temp_reset && sbshare --no-show ;;
        2) argo_temp_stop && sbshare --no-show ;;
        3)
            local domain token
            domain="$(_adapter_input "固定隧道域名" "$(argo_fixed_domain 2>/dev/null)")" || return 1
            sbox_warn "请在 Cloudflare Zero Trust 中把该域名指向 http://localhost:$(proto_port vmess)"
            token="$(ui_input_password "固定隧道 Token")" || return 1
            argo_fixed_setup "$domain" "$token" && sbshare --no-show
            ;;
        4) argo_fixed_stop && sbshare --no-show ;;
        5) argo_set_mode both && sbshare --no-show ;;
        6) argo_set_mode off && sbshare --no-show ;;
        *) return 0 ;;
        esac
    done
}

# 4. IPv4/IPv6 代理优先级
changeip() {
    net_ip_priority || true
    local choice
    choice="$(_adapter_choose "IPv4/IPv6 代理优先级" \
        "IPv4 优先" "IPv6 优先" "仅 IPv4" "仅 IPv6" "返回")"
    case "$choice" in
    1) net_ip_priority prefer_ipv4 ;;
    2) net_ip_priority prefer_ipv6 ;;
    3) net_ip_priority ipv4_only ;;
    4) net_ip_priority ipv6_only ;;
    *) return 0 ;;
    esac
}

# 5. Telegram 推送通知
tgsbshow() {
    while true; do
        sub_tg_status || true
        local choice
        choice="$(_adapter_choose "Telegram 推送通知" \
            "设置机器人 Token 与用户 ID" \
            "立即推送节点到 Telegram" \
            "返回")"
        case "$choice" in
        1)
            local token chat_id
            token="$(ui_input_password "机器人 Token（@BotFather 获取）")" || return 1
            chat_id="$(_adapter_input "Telegram 用户 ID")" || return 1
            sub_tg_setup "$token" "$chat_id" || return 1
            ;;
        2) sub_tg_send ;;
        *) return 0 ;;
        esac
    done
}

tgnotice() {
    if ! sub_tg_status >/dev/null 2>&1; then
        sbox_warn "尚未设置 Telegram 通知，先完成设置"
        tgsbshow
        return $?
    fi
    sub_tg_send
}

# 6. 更换 WARP-WireGuard 出站账户
changewg() {
    while true; do
        net_warp_show || true
        local choice
        choice="$(_adapter_choose "WARP-WireGuard 出站账户" \
            "注册随机账户并写入配置" \
            "手动填写账户（私钥/IPv6/reserved）" \
            "把已保存账户写入配置" \
            "返回")"
        case "$choice" in
        1)
            _adapter_confirm "注册新账户将替换现有 WARP 账户，确认？" no || continue
            net_warp_register --apply || return 1
            ;;
        2)
            local key addr reserved
            key="$(ui_input_password "WireGuard 私钥（base64）")" || return 1
            addr="$(_adapter_input "WARP IPv6 地址")" || return 1
            reserved="$(_adapter_input "reserved（逗号分隔）" "0,0,0")" || return 1
            net_warp_set_manual "$key" "$addr" "$reserved" || return 1
            net_warp_apply || return 1
            ;;
        3) net_warp_apply || return 1 ;;
        *) return 0 ;;
        esac
    done
}

# 7. GitLab 订阅分享链接
gitlabsub() {
    while true; do
        local choice
        choice="$(_adapter_choose "GitLab 订阅" \
            "设置 GitLab 订阅（邮箱/令牌/用户名/项目）" \
            "更新推送订阅文件" \
            "查看订阅链接" \
            "返回")"
        case "$choice" in
        1)
            local email token username project branch
            email="$(_adapter_input "GitLab 登录邮箱")" || return 1
            token="$(ui_input_password "GitLab 访问令牌")" || return 1
            username="$(_adapter_input "GitLab 用户名")" || return 1
            project="$(_adapter_input "GitLab 项目名")" || return 1
            branch="$(_adapter_input "分支名（多台 VPS 靠分支区分）" "main")" || return 1
            sub_gitlab_setup "$email" "$token" "$username" "$project" "$branch" || return 1
            ;;
        2) sub_gitlab_push ;;
        3) sub_gitlab_show ;;
        *) return 0 ;;
        esac
    done
}

# 菜单 9-2：已设置则推送并展示，未设置只提示不报错。
gitlabsubgo() {
    if [[ -f "$(_adapter_state_dir)/sing_box_gitlab.txt" ]]; then
        sub_gitlab_push || return 1
        sub_gitlab_show
    else
        sbox_info "GitLab 订阅未设置（变更配置 → GitLab 订阅中设置）"
    fi
}

# 8. 本地 IP 订阅分享链接
ipsub() {
    while true; do
        sub_local_status || true
        local choice
        choice="$(_adapter_choose "本地 IP 订阅" \
            "安装/重置本地订阅服务" \
            "查看订阅地址" \
            "更换订阅路径密码" \
            "更换订阅端口" \
            "卸载本地订阅" \
            "返回")"
        case "$choice" in
        1)
            local token port
            token="$(ui_input_password "订阅路径密码（回车随机）")" || return 1
            port="$(_adapter_input "订阅端口（回车随机）")" || return 1
            sub_local_install "$token" "$port" || return 1
            sub_local_urls || true
            ;;
        2) sub_local_urls ;;
        3)
            local new_token
            new_token="$(ui_input_password "新订阅路径密码")" || return 1
            sub_local_set_token "$new_token" || return 1
            ;;
        4)
            local new_port
            new_port="$(_adapter_input "新订阅端口")" || return 1
            sub_local_set_port "$new_port" || return 1
            ;;
        5)
            _adapter_confirm "卸载本地订阅服务，确认？" no || continue
            sub_local_uninstall || return 1
            ;;
        *) return 0 ;;
        esac
    done
}

# 9. VMess 节点 CDN 优选地址
vmesscfadd() {
    while true; do
        sub_cdn_show || true
        local choice
        choice="$(_adapter_choose "VMess CDN 优选地址" \
            "设置主节点优选地址（+ host/sni）" \
            "设置 Argo 节点优选地址" \
            "重置 host/sni" \
            "返回")"
        case "$choice" in
        1)
            local address host
            address="$(_adapter_input "优选地址（IP 或域名）")" || return 1
            host="$(_adapter_input "host/sni（CF 解析域名，可空）")" || return 1
            sub_cdn_set_local "$address" "$host" || return 1
            ;;
        2)
            local argo_address
            argo_address="$(_adapter_input "Argo 优选地址" "cloudflare-ech.com")" || return 1
            sub_cdn_set_argo "$argo_address" || return 1
            ;;
        3) sub_cdn_reset_host || return 1 ;;
        *) return 0 ;;
        esac
    done
}

# ---- 主菜单 5：三通道域名分流 ----
sbymfl() {
    while true; do
        net_route_show || return 1
        local choice
        choice="$(_adapter_choose "三通道域名分流" \
            "WARP-WireGuard IPv4" "WARP-WireGuard IPv6" \
            "WARP-Socks5 IPv4" "WARP-Socks5 IPv6" \
            "VPS 本地 IPv4" "VPS 本地 IPv6" "返回")"
        local channel=""
        case "$choice" in
        1) channel="warp-wg-v4" ;;
        2) channel="warp-wg-v6" ;;
        3) channel="warp-socks-v4" ;;
        4) channel="warp-socks-v6" ;;
        5) channel="local-v4" ;;
        6) channel="local-v6" ;;
        *) return 0 ;;
        esac
        local action
        action="$(_adapter_choose "通道 ${channel}" \
            "按后缀域名分流（替换）" "按后缀域名分流（追加）" \
            "按 geosite 分流（替换）" "按 geosite 分流（追加）" \
            "清空该通道分流" "返回")"
        case "$action" in
        1 | 2 | 3 | 4)
            local values
            values="$(_adapter_input "域名/geosite（空格分隔）")" || return 1
            [[ -n "$values" ]] || continue
            local mode="suffix"
            [[ "$action" == "3" || "$action" == "4" ]] && mode="geosite"
            # values 为用户输入的空格分隔列表，此处有意按词拆分。
            # shellcheck disable=SC2086
            if [[ "$action" == "2" || "$action" == "4" ]]; then
                net_route_set "$channel" "$mode" --add $values || return 1
            else
                net_route_set "$channel" "$mode" $values || return 1
            fi
            ;;
        5) net_route_clear "$channel" all || return 1 ;;
        *) continue ;;
        esac
    done
}

# ---- 主菜单 12：ACME 证书管理 ----
# 非交互：acme_manage status|renew|domain <域名> [dns插件]|ip <IP>
acme_manage() {
    case "${1:-}" in
    status)
        cert_status
        return $?
        ;;
    renew)
        cert_renew
        return $?
        ;;
    domain)
        cert_acme_issue_domain "${2:-}" "${3:-standalone}" &&
            cert_switch all acme && sbshare --no-show
        return $?
        ;;
    ip)
        cert_acme_issue_ip "${2:-}" &&
            cert_switch all acme && sbshare --no-show
        return $?
        ;;
    esac
    while true; do
        cert_status || true
        local choice
        choice="$(_adapter_choose "ACME 域名/IP 证书管理" \
            "申请域名证书（80 端口验证）" \
            "申请域名证书（DNS API 验证）" \
            "申请 IP 证书（短效，自动续期）" \
            "续期证书" \
            "全部协议切到 ACME 证书" \
            "全部协议切回自签证书" \
            "安装每日续期任务" \
            "移除续期任务" \
            "返回")"
        case "$choice" in
        1)
            local domain
            domain="$(_adapter_input "已解析到本机的域名")" || return 1
            cert_acme_issue_domain "$domain" &&
                cert_switch all acme && sbshare --no-show
            ;;
        2)
            local dns_domain plugin
            dns_domain="$(_adapter_input "域名")" || return 1
            plugin="$(_adapter_input "acme.sh DNS 插件名（如 dns_cf，凭据经环境变量）")" || return 1
            cert_acme_issue_domain "$dns_domain" "$plugin" &&
                cert_switch all acme && sbshare --no-show
            ;;
        3)
            detect_public_ips >/dev/null 2>&1 || true
            local ip
            ip="$(_adapter_input "本机公网 IP" "${v4:-${v6:-}}")" || return 1
            cert_acme_issue_ip "$ip" &&
                cert_switch all acme && sbshare --no-show
            ;;
        4) cert_renew ;;
        5) cert_switch all acme && sbshare --no-show ;;
        6) cert_switch all self-signed && sbshare --no-show ;;
        7) cert_install_renew_cron ;;
        8) cert_remove_renew_cron ;;
        *) return 0 ;;
        esac
    done
}

# ---- 主菜单 13：WARP 解锁检测 ----
warp_manage() {
    case "${1:-}" in
    unlock)
        net_unlock_check "${2:-}"
        return $?
        ;;
    socks)
        net_unlock_check socks
        return $?
        ;;
    status)
        net_socks_status
        return $?
        ;;
    esac
    while true; do
        detect_public_ips >/dev/null 2>&1 || true
        sbox_info "WARP 出口状态：IPv4=${warp_v4_status:-未知} IPv6=${warp_v6_status:-未知}"
        local choice
        choice="$(_adapter_choose "Warp 解锁检测（Netflix/ChatGPT）" \
            "检测本机直连出口" \
            "检测 WARP-plus-Socks5/Psiphon 出口" \
            "查看 Socks5 代理状态" \
            "返回")"
        case "$choice" in
        1) net_unlock_check || true ;;
        2) net_unlock_check socks || true ;;
        3) net_socks_status || true ;;
        *) return 0 ;;
        esac
    done
}

# ---- 主菜单 14：WARP-plus-Socks5 / Psiphon 代理 ----
inssbwpph() {
    while true; do
        net_socks_status || true
        local choice
        choice="$(_adapter_choose "WARP-plus-Socks5 / Psiphon 代理" \
            "启动 WARP-plus-Socks5" \
            "启动 Psiphon 多地区代理" \
            "停止代理" \
            "返回")"
        case "$choice" in
        1)
            local port
            port="$(_adapter_input "本地 Socks5 端口" "40000")" || return 1
            net_socks_start warp "$port" || return 1
            proto_regenerate >/dev/null 2>&1 || true
            ;;
        2)
            local country psiphon_port
            sbox_info "可选地区：$(sbox_net_psiphon_countries)"
            country="$(_adapter_input "Psiphon 国家代码（如 US/JP/SG）")" || return 1
            psiphon_port="$(_adapter_input "本地 Socks5 端口" "40000")" || return 1
            net_socks_start psiphon "$country" "$psiphon_port" || return 1
            proto_regenerate >/dev/null 2>&1 || true
            ;;
        3)
            net_socks_stop || return 1
            proto_regenerate >/dev/null 2>&1 || true
            ;;
        *) return 0 ;;
        esac
    done
}

# ---- 主菜单 15：刷新本地 IP 并落盘（双栈可选输出族） ----
wgcfgo() {
    detect_public_ips
    local chosen=""
    if [[ -n "${v4:-}" && -n "${v6:-}" ]]; then
        if [[ "${SBOX_YES:-0}" == "1" ]]; then
            chosen="$v4"
        else
            local choice
            choice="$(_adapter_choose "检测到双栈，选择节点输出 IP" \
                "IPv4：${v4}" "IPv6：${v6}")"
            [[ "$choice" == "2" ]] && chosen="$v6" || chosen="$v4"
        fi
    elif [[ -n "${v4:-}" ]]; then
        chosen="$v4"
    elif [[ -n "${v6:-}" ]]; then
        chosen="$v6"
        sbox_info "纯 IPv6 环境，不支持切换 IPv4 输出"
    else
        sbox_error "未探测到公网 IP，请检查网络"
        return 1
    fi
    local dir
    dir="$(_adapter_state_dir)"
    mkdir -p "$dir" || return 1
    if [[ "$chosen" == *:* ]]; then
        printf '[%s]\n' "$chosen" >"$dir/server_ip.log"
    else
        printf '%s\n' "$chosen" >"$dir/server_ip.log"
    fi
    printf '%s\n' "$chosen" >"$dir/server_ipcl.log"
    chmod 600 "$dir/server_ip.log" "$dir/server_ipcl.log" 2>/dev/null || true
    sbox_info "本地 IP 已刷新：${chosen}"
}

# ---- 内核管理非交互入口：core_manage [stable|beta|<版本>] ----
core_manage() {
    local target="${1:-}"
    if [[ -z "$target" ]]; then
        update_core_menu
        return $?
    fi
    case "$target" in
    stable | latest)
        target="$(resolve_latest_core_version || true)"
        if [[ -z "$target" ]]; then
            target="$(prompt_core_version_fallback)" || return 1
        fi
        ;;
    beta | prerelease)
        lapre >/dev/null 2>&1 || true
        target="${prerelease_core_version:-}"
        [[ -n "$target" ]] || {
            sbox_error "无法获取最新测试版版本号"
            return 1
        }
        ;;
    esac
    install_core_version "$target" || return 1
    select_config_template || return 1
    if [[ -f "${SBOX_DIR}/server.json" ]]; then
        restartsb || sbox_warn "服务重启失败，请查看日志"
        sbshare --no-show >/dev/null 2>&1 || true
    fi
    sbox_info "内核已切换为 v${installed_core_version:-$target}"
}

# ---- 脚本自更新：整包更新到安装目录（多文件结构） ----
script_local_version() {
    if [[ -n "${SBOX_ROOT:-}" && -r "$SBOX_ROOT/VERSION" ]]; then
        head -n 1 "$SBOX_ROOT/VERSION" | tr -d '[:space:]'
    elif [[ -f "${SBOX_DIR}/v" ]]; then
        head -n 1 "${SBOX_DIR}/v" | tr -d '[:space:]'
    fi
}

self_update_script() {
    local lib_dir="${SBOX_LIB_DIR:-/usr/local/lib/sbox}"
    local archive_url="${SBOX_ARCHIVE_URL:-https://github.com/MinimaxFlora/SBox/archive/refs/heads/${SBOX_BRANCH:-main}.tar.gz}"
    local tmp_dir
    tmp_dir="$(mktemp -d)" || return 1
    sbox_info "正在下载 SBox 最新版本……"
    if ! curl -fL --retry 2 --proto '=https' -o "$tmp_dir/sbox.tar.gz" "$archive_url"; then
        sbox_error "下载失败，现有脚本未受影响"
        rm -rf "$tmp_dir"
        return 1
    fi
    if tar -tzf "$tmp_dir/sbox.tar.gz" 2>/dev/null | grep -qE '^/|(^|/)\.\.(/|$)'; then
        sbox_error "更新包内容异常，已中止"
        rm -rf "$tmp_dir"
        return 1
    fi
    mkdir -p "$tmp_dir/extract" || {
        rm -rf "$tmp_dir"
        return 1
    }
    if ! tar -xzf "$tmp_dir/sbox.tar.gz" -C "$tmp_dir/extract" --strip-components=1; then
        sbox_error "更新包解压失败，现有脚本未受影响"
        rm -rf "$tmp_dir"
        return 1
    fi
    local file
    for file in sbox.sh install.sh VERSION src/core/common.sh src/ui/ui.sh \
        src/modules/adapter.sh src/modules/menu.sh; do
        if [[ ! -f "$tmp_dir/extract/$file" ]] ||
            { [[ "$file" == *.sh ]] && ! bash -n "$tmp_dir/extract/$file"; }; then
            sbox_error "更新包校验未通过（缺少或损坏：${file}），现有脚本未受影响"
            rm -rf "$tmp_dir"
            return 1
        fi
    done
    mkdir -p "$lib_dir" || {
        rm -rf "$tmp_dir"
        return 1
    }
    if [[ -d "$lib_dir/src" ]]; then
        rm -rf "${lib_dir}.bak"
        cp -a "$lib_dir" "${lib_dir}.bak" 2>/dev/null || true
    fi
    cp -a "$tmp_dir/extract/." "$lib_dir/" || {
        sbox_error "更新写入失败，备份在 ${lib_dir}.bak"
        rm -rf "$tmp_dir"
        return 1
    }
    chmod +x "$lib_dir/sbox.sh" "$lib_dir/install.sh" 2>/dev/null || true
    if declare -F sbox_install_shortcut >/dev/null 2>&1; then
        sbox_install_shortcut "$lib_dir/sbox.sh" || true
    fi
    mkdir -p "$(_adapter_state_dir)" 2>/dev/null || true
    cp -f "$lib_dir/VERSION" "$(_adapter_state_dir)/v" 2>/dev/null || true
    local ver
    ver="$(head -n 1 "$lib_dir/VERSION" 2>/dev/null | tr -d '[:space:]')"
    rm -rf "$tmp_dir"
    sbox_info "脚本升级成功${ver:+：v${ver}}，重新运行 sbox 生效"
}

# ---- 状态汇总（sbox status） ----
sbox_status() {
    sbox_detect_system >/dev/null 2>&1 || true
    core_installed_version >/dev/null 2>&1 || true
    printf 'SBox v%s（%s）\n' "$(script_local_version)" "${SBOX_PROJECT_URL:-https://github.com/MinimaxFlora/SBox}"
    printf '状态目录：%s\n' "$(_adapter_state_dir)"
    printf 'sing-box 内核：%s\n' "${installed_core_version:-未安装}"
    printf '服务状态：%s\n' "$(service_status_text 2>/dev/null || printf '未知')"
    if [[ -f "$(_adapter_state_dir)/protocols.json" ]]; then
        proto_status || true
        cert_status || true
        argo_status || true
    fi
    service_is_active
}
