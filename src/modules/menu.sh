# shellcheck shell=bash
# SBox 菜单层：主菜单 16 项、变更配置子菜单、状态显示、端口/启停/刷新/换IP/说明。
# 依赖 service.sh 提供的系统层函数；其余功能按约定名调用其他模块（见文件末尾接口清单）。
# Gum 可用且为交互终端时用 Gum 选择，否则纯文本菜单；SBOX_NO_GUM=1 强制文本。

: "${SBOX_DIR:=${SBOX_STATE_DIR:-${SBOX_HOME:-/etc/sbox}}}"
: "${SBOX_CONFIG:=${SBOX_SERVER_CONFIG:-${SBOX_DIR}/server.json}}"
MENU_CHOICE=""

# service.sh 未加载时的最小兜底，保证本文件可独立 source 做语法/单测。
if ! declare -F sbox_info >/dev/null 2>&1; then
    sbox_info() { printf '%s\n' "$*"; }
    sbox_warn() { printf '警告：%s\n' "$*" >&2; }
    sbox_error() { printf '错误：%s\n' "$*" >&2; }
    sbox_call_external() {
        local fn="$1"
        shift
        if declare -F "$fn" >/dev/null 2>&1; then
            "$fn" "$@"
        else
            sbox_error "功能模块尚未集成：${fn}"
            return 1
        fi
    }
fi

menu_use_gum() {
    [[ "${SBOX_NO_GUM:-}" != "1" ]] &&
        command -v gum >/dev/null 2>&1 &&
        { [[ -t 0 && -t 1 ]] || [[ "${SBOX_MENU_FORCE_GUM:-}" == "1" ]]; }
}

# 文本菜单配色：仅真实终端启用，管道/日志保持纯文本。
menu_colors() {
    MENU_C_RESET="" MENU_C_NUM="" MENU_C_HEAD="" MENU_C_DIM=""
    if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
        MENU_C_RESET=$'\033[0m'
        MENU_C_NUM=$'\033[1;36m'
        MENU_C_HEAD=$'\033[1;35m'
        MENU_C_DIM=$'\033[2m'
    fi
}

# 通用选择器：menu_choose "标题" "选项一" "选项二" ...（选项不带编号）
# 结果写入全局 MENU_CHOICE（从 1 起的序号，0 表示取消/返回由调用方约定）。
menu_choose() {
    local title="$1"
    shift
    local -a items=("$@")
    MENU_CHOICE=""
    if menu_use_gum; then
        local picked="" i height
        local -a labelled=()
        for i in "${!items[@]}"; do
            labelled+=("$((i + 1)). ${items[$i]}")
        done
        height=$((${#items[@]} + 2))
        [[ $height -gt 22 ]] && height=22
        picked="$(printf '%s\n' "${labelled[@]}" |
            gum choose --header "${title}（↑↓ 选择，Enter 确认，Esc 返回）" \
                --cursor "❯ " --height "$height" \
                --cursor.foreground 212 --selected.foreground 212 \
                --header.foreground 99 --item.foreground 252 \
                2>/dev/null || true)"
        if [[ -z "$picked" ]]; then
            MENU_CHOICE="0"
            return 0
        fi
        MENU_CHOICE="${picked%%.*}"
        return 0
    fi
    local i
    menu_colors
    printf '\n%s%s%s\n' "$MENU_C_HEAD" "$title" "$MENU_C_RESET"
    printf '%s%s%s\n' "$MENU_C_DIM" \
        "────────────────────────────────────────" "$MENU_C_RESET"
    for i in "${!items[@]}"; do
        printf '  %s%2d.%s %s\n' "$MENU_C_NUM" "$((i + 1))" \
            "$MENU_C_RESET" "${items[$i]}"
    done
    printf '%s%s%s\n' "$MENU_C_DIM" \
        "────────────────────────────────────────" "$MENU_C_RESET"
    read -r -p "请选择：" MENU_CHOICE || MENU_CHOICE="0"
}

menu_pause() {
    if [[ -t 0 ]]; then
        read -r -p "按回车返回主菜单……" _ || true
    fi
}

# ---- 配置读取辅助（按 inbound type 查，不依赖下标顺序） ----

cfg_inbound_field() {
    local type="$1" field="$2"
    [[ -f "$SBOX_CONFIG" ]] || return 0
    jq -r --arg t "$type" --arg f "$field" \
        'first(.inbounds[]? | select(.type == $t)) | getpath($f | split(".")) // empty' \
        "$SBOX_CONFIG" 2>/dev/null || true
}

cfg_port() { cfg_inbound_field "$1" "listen_port"; }

cert_mode_text() {
    local key_path="$1"
    if [[ "$key_path" == "${SBOX_DIR}/private.key" ||
        "$key_path" == *"/cert/self-signed/private.key" || -z "$key_path" ]]; then
        printf '自签证书'
    else
        printf '域名证书'
    fi
}

# 某主端口的 DNAT 转发多端口（逗号拼接），无则输出空。
multiports_for() {
    local main_port="$1"
    [[ "$main_port" =~ ^[0-9]+$ ]] || return 0
    command -v iptables >/dev/null 2>&1 || return 0
    iptables -t nat -S PREROUTING 2>/dev/null |
        grep -E "DNAT.*--to-destination :${main_port}([[:space:]]|$)" |
        sed -n 's/.*--dport \([0-9:]*\).*/\1/p' |
        paste -sd, - || true
}

argo_status_text() {
    local tls_enabled="$1"
    if [[ "$tls_enabled" == "true" ]]; then
        printf 'Argo 不支持开启（TLS 已开启）'
    elif pgrep -f 'cloudflared.*run' >/dev/null 2>&1 ||
        pgrep -f 'cloudflared.*tunnel' >/dev/null 2>&1; then
        printf 'Argo 已开启'
    else
        printf 'Argo 未开启'
    fi
}

warp_plus_status_text() {
    if ! pgrep -f sbwpph >/dev/null 2>&1; then
        printf 'WARP-plus-Socks5：未启动'
        return 0
    fi
    local log="${SBOX_DIR}/sbwpph.log" addr="" country=""
    if [[ -f "$log" ]]; then
        addr="$(awk '{print $3}' "$log" | head -n 1)"
        if grep -q country "$log"; then
            country="$(awk '{print $6}' "$log" | head -n 1)"
            printf 'WARP-plus-Socks5：已启动，多地区 Psiphon 代理模式（%s，国家 %s）' \
                "${addr:-未知端口}" "${country:-未知}"
            return 0
        fi
    fi
    printf 'WARP-plus-Socks5：已启动，本地 Warp 代理模式（%s）' "${addr:-未知端口}"
}

# 已分流的路由规则汇总；全部未分流时输出提示行。
routing_status_lines() {
    [[ -f "$SBOX_CONFIG" ]] || return 0
    local lines=""
    lines="$(jq -r '
        [.route.rules[]? | select((.domain_suffix // ["yg_kkk"]) != ["yg_kkk"]
            or ((.geosite // ["yg_kkk"]) != ["yg_kkk"] and (.geosite // []) != []))]
        | .[] | "已分流 → \(.outbound // "默认")：\((.domain_suffix // []) + (.geosite // []) | join(" "))"
    ' "$SBOX_CONFIG" 2>/dev/null || true)"
    if [[ -n "$lines" ]]; then
        printf '%s\n' "$lines"
    else
        printf '域名分流：未设置\n'
    fi
}

# 节点与分流状态（原 showprotocol），已安装时在主菜单底部展示。
showprotocol() {
    [[ -f "$SBOX_CONFIG" ]] || return 0
    local vl_port vm_port hy2_port tu5_port an_port
    vl_port="$(cfg_port vless)"
    vm_port="$(cfg_port vmess)"
    hy2_port="$(cfg_port hysteria2)"
    tu5_port="$(cfg_port tuic)"
    an_port="$(cfg_port anytls)"
    local reality_sni vm_tls
    reality_sni="$(cfg_inbound_field vless 'tls.server_name')"
    vm_tls="$(cfg_inbound_field vmess 'tls.enabled')"

    printf -- '—— 节点状态 ——\n'
    printf 'Vless-reality：端口 %s，伪装域名 %s\n' "${vl_port:-未知}" "${reality_sni:-未知}"
    if [[ "$vm_tls" == "true" ]]; then
        printf 'Vmess-ws-tls：端口 %s，TLS 开启，%s\n' "${vm_port:-未知}" "$(argo_status_text true)"
    else
        printf 'Vmess-ws：端口 %s，TLS 关闭，%s\n' "${vm_port:-未知}" "$(argo_status_text false)"
    fi
    local hy2_multi tu5_multi
    hy2_multi="$(multiports_for "$hy2_port")"
    tu5_multi="$(multiports_for "$tu5_port")"
    printf 'Hysteria-2：端口 %s，%s，转发多端口 %s\n' "${hy2_port:-未知}" \
        "$(cert_mode_text "$(cfg_inbound_field hysteria2 'tls.key_path')")" "${hy2_multi:-未添加}"
    printf 'Tuic-v5：端口 %s，%s，转发多端口 %s\n' "${tu5_port:-未知}" \
        "$(cert_mode_text "$(cfg_inbound_field tuic 'tls.key_path')")" "${tu5_multi:-未添加}"
    if ! core_is_legacy 2>/dev/null && [[ -n "$an_port" ]]; then
        printf 'Anytls：端口 %s，%s\n' "$an_port" \
            "$(cert_mode_text "$(cfg_inbound_field anytls 'tls.key_path')")"
    fi

    # 本地 IP 订阅地址（端口有进程监听时才展示）。
    local subport="" subtoken="" server_ip=""
    [[ -f "${SBOX_DIR}/subport.log" ]] && subport="$(tr -d '[:space:]' <"${SBOX_DIR}/subport.log")"
    [[ -f "${SBOX_DIR}/subtoken.log" ]] && subtoken="$(tr -d '[:space:]' <"${SBOX_DIR}/subtoken.log")"
    [[ -f "${SBOX_DIR}/server_ip.log" ]] && server_ip="$(tr -d '[:space:]' <"${SBOX_DIR}/server_ip.log")"
    if [[ -n "$subport" && -n "$subtoken" && -n "$server_ip" ]] &&
        ss -lnt 2>/dev/null | grep -q ":${subport}[[:space:]]"; then
        printf '本地订阅：http://%s:%s/%s/clmi.yaml\n' "$server_ip" "$subport" "$subtoken"
        printf '本地订阅：http://%s:%s/%s/sbox.json\n' "$server_ip" "$subport" "$subtoken"
        printf '本地订阅：http://%s:%s/%s/jhsub.txt\n' "$server_ip" "$subport" "$subtoken"
    fi

    # Argo 域名。
    if [[ "$vm_tls" != "true" ]] && pgrep -f cloudflared >/dev/null 2>&1; then
        local argo_domain=""
        if [[ -f "${SBOX_DIR}/sbargoym.log" ]]; then
            argo_domain="$(tr -d '[:space:]' <"${SBOX_DIR}/sbargoym.log")"
        elif [[ -f "${SBOX_DIR}/argo.log" ]]; then
            argo_domain="$(grep -oE '[A-Za-z0-9.-]+\.trycloudflare\.com' \
                "${SBOX_DIR}/argo.log" | sed -n '2p')"
            [[ -n "$argo_domain" ]] || argo_domain="$(grep -oE '[A-Za-z0-9.-]+\.trycloudflare\.com' \
                "${SBOX_DIR}/argo.log" | head -n 1)"
        fi
        [[ -n "$argo_domain" ]] && printf 'Argo 域名：%s\n' "$argo_domain"
    fi

    warp_plus_status_text
    printf '\n'
    routing_status_lines
}

# 主菜单状态区：脚本/内核版本、VPS 信息、本地 IP、服务状态。
# 网络探测带短超时；SBOX_OFFLINE=1 时跳过远程版本与 IP 探测。
show_status_header() {
    local local_ver="" latest_ver=""
    local_ver="$(script_local_version 2>/dev/null || true)"
    if [[ "${SBOX_OFFLINE:-}" != "1" ]]; then
        latest_ver="$(script_latest_version 2>/dev/null || true)"
        lapre >/dev/null 2>&1 || true
        detect_public_ips >/dev/null 2>&1 || true
    else
        core_installed_version >/dev/null 2>&1 || true
    fi
    if [[ -z "$local_ver" ]]; then
        printf '脚本版本：未安装%s，请先选 1 安装\n' "${latest_ver:+（最新版 v${latest_ver}）}"
    elif [[ -n "$latest_ver" && "$latest_ver" != "$local_ver" ]]; then
        printf '脚本版本：当前 v%s，最新 v%s（选 7 更新）\n' "$local_ver" "$latest_ver"
    else
        printf '脚本版本：v%s（已安装%s）\n' "$local_ver" "${latest_ver:+，最新版}"
    fi
    if [[ -n "${installed_core_version:-}" ]]; then
        printf '内核版本：已安装 v%s（最新正式版 %s / 测试版 %s，选 8 更新切换）\n' \
            "$installed_core_version" "${latest_core_version:-未知}" "${prerelease_core_version:-未知}"
    else
        printf '内核版本：未安装（最新正式版 %s / 测试版 %s）\n' \
            "${latest_core_version:-未知}" "${prerelease_core_version:-未知}"
    fi
    printf 'VPS 状态：%s，内核 %s，架构 %s，虚拟化 %s，BBR %s\n' \
        "${os_name:-${system:-未知}}" "${kernel_version:-$(uname -r)}" \
        "${cpu:-$(uname -m)}" "${virt:-未知}" "${bbr_status:-未知}"
    local v4_text="${v4:-未探测}" v6_text="${v6:-未探测}"
    [[ -n "${v4:-}" && "$v4" == 104.28.* ]] && v4_text="${v4}（WARP 出口）"
    [[ -n "${v6:-}" && "$v6" == 2a09* ]] && v6_text="${v6}（WARP 出口）"
    printf '本地 IP：IPv4 %s，IPv6 %s\n' "$v4_text" "$v6_text"
    if core_is_legacy 2>/dev/null && [[ -f "$SBOX_CONFIG" ]]; then
        local strategy=""
        strategy="$(jq -r '.outbounds[0].domain_strategy // empty' "$SBOX_CONFIG" 2>/dev/null || true)"
        case "$strategy" in
        prefer_ipv4) printf '代理 IP 优先级：IPv4 优先出站（%s）\n' "${v4:-未知}" ;;
        prefer_ipv6) printf '代理 IP 优先级：IPv6 优先出站（%s）\n' "${v6:-未知}" ;;
        ipv4_only) printf '代理 IP 优先级：仅 IPv4 出站（%s）\n' "${v4:-未知}" ;;
        ipv6_only) printf '代理 IP 优先级：仅 IPv6 出站（%s）\n' "${v6:-未知}" ;;
        esac
    fi
    printf 'Sing-box 服务：%s\n' "$(service_status_text 2>/dev/null || printf '未知')"
}

# ---- 变更配置子菜单（主菜单 3） ----

changeserv() {
    sbactive || return 1
    while true; do
        menu_choose "变更配置" \
            "Reality 伪装域名 / 自签↔Acme 证书切换 / TLS 开关" \
            "全协议 UUID（密码）、Vmess Path" \
            "Argo 临时/固定隧道" \
            "IPv4/IPv6 代理优先级（仅 1.10.7 内核）" \
            "Telegram 推送通知" \
            "更换 Warp-wireguard 出站账户" \
            "Gitlab 订阅分享链接" \
            "本地 IP 订阅分享链接" \
            "所有 Vmess 节点 CDN 优选地址" \
            "返回主菜单"
        case "$MENU_CHOICE" in
        1) sbox_call_external changeym ;;
        2) sbox_call_external changeuuid ;;
        3) sbox_call_external cfargo_ym ;;
        4) sbox_call_external changeip ;;
        5) sbox_call_external tgsbshow ;;
        6) sbox_call_external changewg ;;
        7) sbox_call_external gitlabsub ;;
        8) sbox_call_external ipsub ;;
        9) sbox_call_external vmesscfadd ;;
        10 | 0 | "") return 0 ;;
        *) sbox_warn "输入无效" ;;
        esac
    done
}

# ---- 端口变更与多端口跳跃（主菜单 4） ----

vl_port="" vm_port="" hy2_port="" tu5_port="" an_port=""

allports() {
    vl_port="$(cfg_port vless)"
    vm_port="$(cfg_port vmess)"
    hy2_port="$(cfg_port hysteria2)"
    tu5_port="$(cfg_port tuic)"
    an_port="$(cfg_port anytls)"
}

port_in_use() {
    local port="$1"
    ss -lntu 2>/dev/null | awk '{print $5}' | grep -qE "[:.]${port}$"
}

random_free_port() {
    local port="" tries=0
    while [[ $tries -lt 50 ]]; do
        port="$(shuf -i 10000-65535 -n 1 2>/dev/null ||
            printf '%s' "$((RANDOM % 55536 + 10000))")"
        if ! port_in_use "$port"; then
            printf '%s\n' "$port"
            return 0
        fi
        tries=$((tries + 1))
    done
    return 1
}

# 询问新端口：回车随机；校验数字/范围/占用/与其他协议冲突。结果写入 NEW_PORT。
NEW_PORT=""
prompt_new_port() {
    local label="$1" current="$2" input=""
    while true; do
        read -r -p "请输入 ${label} 新端口（回车随机 10000-65535，当前 ${current:-未知}）：" input ||
            return 1
        if [[ -z "$input" ]]; then
            input="$(random_free_port)" || {
                sbox_error "未找到空闲随机端口"
                return 1
            }
        fi
        if ! [[ "$input" =~ ^[0-9]+$ ]] || [[ "$input" -lt 1 || "$input" -gt 65535 ]]; then
            sbox_warn "端口须为 1-65535 的数字，请重新输入"
            continue
        fi
        if [[ "$input" != "$current" ]] && port_in_use "$input"; then
            sbox_warn "端口 ${input} 已被占用，请重新输入"
            continue
        fi
        local other
        for other in "$vl_port" "$vm_port" "$hy2_port" "$tu5_port" "$an_port"; do
            if [[ -n "$other" && "$other" == "$input" && "$other" != "$current" ]]; then
                sbox_warn "端口 ${input} 与其他协议冲突，请重新输入"
                continue 2
            fi
        done
        NEW_PORT="$input"
        return 0
    done
}

# 用 jq 按 type 修改全部现存配置模板，原子替换并保留一份 .bak。
set_inbound_port() {
    local type="$1" port="$2" file tmp changed=0
    for file in "$SBOX_CONFIG" "${SBOX_DIR}/server.json" "${SBOX_DIR}/sb.json" \
        "$SBOX_CONFIG_10" "$SBOX_CONFIG_11"; do
        [[ -f "$file" ]] || continue
        tmp="$(mktemp "${file}.tmp.XXXXXX")" || return 1
        if jq --arg t "$type" --argjson p "$port" \
            '(.inbounds[]? | select(.type == $t) | .listen_port) = $p' \
            "$file" >"$tmp" 2>/dev/null && [[ -s "$tmp" ]]; then
            cp -a "$file" "${file}.bak"
            mv -f "$tmp" "$file"
            changed=1
        else
            rm -f "$tmp"
            sbox_error "修改 ${file} 失败"
            return 1
        fi
    done
    [[ "$changed" -eq 1 ]]
}

apply_port_change() {
    local type="$1" label="$2" current="$3"
    prompt_new_port "$label" "$current" || return 1
    if [[ "$NEW_PORT" == "$current" ]]; then
        sbox_info "端口未变化"
        return 0
    fi
    # 协议层状态存在时经 proto_set_port 修改，避免下次生成配置时回滚；
    # 旧版仅有 sb.json 的安装继续走 jq 直改兼容路径。
    if declare -F proto_set_port >/dev/null 2>&1 &&
        [[ -f "${SBOX_DIR}/protocols.json" ]]; then
        proto_set_port "$type" "$NEW_PORT" || return 1
    else
        set_inbound_port "$type" "$NEW_PORT" || return 1
        if ! restartsb; then
            sbox_error "重启失败，正在回滚端口"
            set_inbound_port "$type" "$current" || true
            restartsb || true
            return 1
        fi
    fi
    if declare -F sbshare >/dev/null 2>&1; then
        sbshare >/dev/null 2>&1 || true
    fi
    sbox_info "${label} 端口已变更为 ${NEW_PORT}，节点链接已刷新"
    if [[ "$type" == "vmess" ]]; then
        sbox_warn "提醒：Vmess 改端口后，Argo 临时隧道须重置；固定隧道须在 Cloudflare 界面同步修改端口；TLS 开启时 Argo 不可用"
    fi
}

persist_iptables() {
    netfilter-persistent save >/dev/null 2>&1 || true
    service iptables save >/dev/null 2>&1 || true
}

add_dnat_rule() {
    local dport="$1" main_port="$2"
    if iptables -t nat -C PREROUTING -p udp --dport "$dport" \
        -j DNAT --to-destination ":${main_port}" 2>/dev/null; then
        sbox_warn "转发规则已存在：${dport} → ${main_port}"
        return 0
    fi
    iptables -t nat -A PREROUTING -p udp --dport "$dport" \
        -j DNAT --to-destination ":${main_port}" || return 1
    ip6tables -t nat -A PREROUTING -p udp --dport "$dport" \
        -j DNAT --to-destination ":${main_port}" 2>/dev/null || true
    persist_iptables
    sbox_info "已添加转发端口：${dport} → ${main_port}（UDP）"
}

delete_dnat_rules() {
    local main_port="$1" existing
    existing="$(multiports_for "$main_port")"
    if [[ -z "$existing" ]]; then
        sbox_info "未设置转发多端口"
        return 0
    fi
    local dport
    local IFS=','
    for dport in $existing; do
        iptables -t nat -D PREROUTING -p udp --dport "$dport" \
            -j DNAT --to-destination ":${main_port}" 2>/dev/null || true
        ip6tables -t nat -D PREROUTING -p udp --dport "$dport" \
            -j DNAT --to-destination ":${main_port}" 2>/dev/null || true
    done
    unset IFS
    persist_iptables
    sbox_info "转发多端口已重置删除"
}

add_multiport_menu() {
    local label="$1" main_port="$2" input="" lo="" hi=""
    while true; do
        menu_choose "${label} 添加多端口（主端口 ${main_port}）" \
            "范围端口（如 20000:30000，端口跳跃）" \
            "单个端口" \
            "返回上一级"
        case "$MENU_CHOICE" in
        1)
            read -r -p "请输入范围端口 小数字:大数字（1000-65535）：" input || return 1
            lo="${input%%:*}"
            hi="${input##*:}"
            if [[ "$input" != *:* ]] || ! [[ "$lo" =~ ^[1-9][0-9]{3,4}$ ]] ||
                ! [[ "$hi" =~ ^[1-9][0-9]{3,4}$ ]] ||
                [[ "$lo" -lt 1000 || "$hi" -gt 65535 || "$lo" -ge "$hi" ]]; then
                sbox_warn "范围无效，须为 1000-65535 且小<大，请重新选择"
                continue
            fi
            add_dnat_rule "${lo}:${hi}" "$main_port" || sbox_error "添加失败"
            ;;
        2)
            read -r -p "请输入单个转发端口（1000-65535）：" input || return 1
            if ! [[ "$input" =~ ^[0-9]+$ ]] || [[ "$input" -lt 1000 || "$input" -gt 65535 ]]; then
                sbox_warn "端口无效，请重新选择"
                continue
            fi
            add_dnat_rule "$input" "$main_port" || sbox_error "添加失败"
            ;;
        *)
            return 0
            ;;
        esac
        if declare -F sbshare >/dev/null 2>&1; then
            sbshare >/dev/null 2>&1 || true
        fi
    done
}

multiport_submenu() {
    local type="$1" label="$2" current="$3"
    while true; do
        allports
        case "$type" in
        hysteria2) current="$hy2_port" ;;
        tuic) current="$tu5_port" ;;
        esac
        menu_choose "${label}（主端口 ${current:-未知}，转发多端口 $(multiports_for "$current")）" \
            "更换主端口（原多端口自动重置删除）" \
            "添加多端口" \
            "重置删除多端口" \
            "返回上一级"
        case "$MENU_CHOICE" in
        1)
            delete_dnat_rules "$current"
            apply_port_change "$type" "$label" "$current"
            ;;
        2) add_multiport_menu "$label" "$current" ;;
        3)
            delete_dnat_rules "$current"
            if declare -F sbshare >/dev/null 2>&1; then
                sbshare >/dev/null 2>&1 || true
            fi
            ;;
        *) return 0 ;;
        esac
    done
}

changeport() {
    sbactive || return 1
    while true; do
        allports
        sbox_info "VLESS/VMess/Anytls 只能改唯一端口（VMess 注意 Argo 端口重置）；Hy2/Tuic5 可改主端口并增删转发多端口，Hy2 支持端口跳跃。"
        local -a items=(
            "VLESS-Reality（当前 ${vl_port:-未知}）"
            "VMess-WS（当前 ${vm_port:-未知}）"
            "Hysteria2（主端口 ${hy2_port:-未知}，转发 $(multiports_for "$hy2_port")）"
            "Tuic5（主端口 ${tu5_port:-未知}，转发 $(multiports_for "$tu5_port")）"
        )
        if ! core_is_legacy 2>/dev/null; then
            items+=("Anytls（当前 ${an_port:-未知}）")
        fi
        items+=("返回主菜单")
        menu_choose "更改主端口/添加多端口跳跃复用" "${items[@]}"
        case "$MENU_CHOICE" in
        1) apply_port_change vless "VLESS-Reality" "$vl_port" ;;
        2) apply_port_change vmess "VMess-WS" "$vm_port" ;;
        3) multiport_submenu hysteria2 "Hysteria2" "$hy2_port" ;;
        4) multiport_submenu tuic "Tuic5" "$tu5_port" ;;
        5)
            if core_is_legacy 2>/dev/null; then
                return 0
            fi
            apply_port_change anytls "Anytls" "$an_port"
            ;;
        *) return 0 ;;
        esac
    done
}

# ---- 启停（主菜单 6） ----

service_control_menu() {
    if [[ ! -f "$SBOX_CONFIG" ]]; then
        sbox_error "未正常安装 Sing-box，请先选主菜单 1 安装"
        return 1
    fi
    while true; do
        menu_choose "关闭/重启 Sing-box（当前：$(service_status_text)）" \
            "重启" \
            "关闭（并取消开机自启）" \
            "启动（并设开机自启）" \
            "返回主菜单"
        case "$MENU_CHOICE" in
        1)
            if restartsb; then
                sbox_info "Sing-box 已重启"
            else
                sbox_error "重启失败，请选主菜单 10 查看日志"
            fi
            sleep 2
            return 0
            ;;
        2)
            service_stop --disable
            sbox_info "Sing-box 已关闭"
            sleep 2
            return 0
            ;;
        3)
            service_start
            sleep 2
            return 0
            ;;
        4 | 0 | "")
            return 0
            ;;
        *) sbox_warn "输入无效" ;;
        esac
    done
}

# ---- 刷新并查看节点（主菜单 9） ----

refresh_nodes_menu() {
    sbactive || return 1
    while true; do
        menu_choose "刷新并查看节点" \
            "刷新并查看各协议分享链接/二维码/聚合" \
            "刷新并查看 Mihomo、SFA/SFI/SFW 配置与 GitLab 订阅" \
            "推送到 Telegram" \
            "返回主菜单"
        case "$MENU_CHOICE" in
        1)
            sbox_call_external sbshare
            ;;
        2)
            if declare -F sbshare >/dev/null 2>&1; then
                sbshare >/dev/null 2>&1 || true
            else
                sbox_error "功能模块尚未集成：sbshare"
            fi
            if declare -F gitlabsubgo >/dev/null 2>&1; then
                gitlabsubgo
            fi
            if [[ -f "${SBOX_DIR}/clmi.yaml" ]]; then
                printf '\n—— Mihomo 配置 %s/clmi.yaml ——\n' "$SBOX_DIR"
                cat "${SBOX_DIR}/clmi.yaml"
            fi
            if [[ -f "${SBOX_DIR}/sbox.json" ]]; then
                printf '\n—— Sing-box 客户端配置 %s/sbox.json ——\n' "$SBOX_DIR"
                cat "${SBOX_DIR}/sbox.json"
            fi
            ;;
        3)
            sbox_call_external tgnotice
            ;;
        4 | 0 | "")
            return 0
            ;;
        *) sbox_warn "输入无效" ;;
        esac
    done
}

# ---- 更换 IP 刷新（主菜单 15） ----

change_ip_refresh() {
    sbactive || return 1
    rm -f "${SBOX_DIR}/cfvmadd_local.txt"
    if declare -F wgcfgo >/dev/null 2>&1; then
        wgcfgo || return 1
    else
        # 无 wgcfgo 模块时本地探测并落盘，与 ipuuid 的文件约定一致。
        detect_public_ips
        local chosen="" choice=""
        if [[ -n "$v4" && -n "$v6" ]]; then
            printf '检测到双栈：IPv4 %s / IPv6 %s\n 1. 用 IPv4 输出（回车默认）\n 2. 用 IPv6 输出\n' "$v4" "$v6"
            read -r -p "请选择 [1-2]：" choice || return 1
            if [[ "$choice" == "2" ]]; then
                chosen="$v6"
            else
                chosen="$v4"
            fi
        elif [[ -n "$v4" ]]; then
            chosen="$v4"
        elif [[ -n "$v6" ]]; then
            chosen="$v6"
            sbox_info "纯 IPv6 环境，不支持切换 IPv4 输出"
        else
            sbox_error "未探测到公网 IP，请检查网络"
            return 1
        fi
        if [[ "$chosen" == *:* ]]; then
            printf '[%s]\n' "$chosen" >"${SBOX_DIR}/server_ip.log"
        else
            printf '%s\n' "$chosen" >"${SBOX_DIR}/server_ip.log"
        fi
        printf '%s\n' "$chosen" >"${SBOX_DIR}/server_ipcl.log"
        sbox_info "本地 IP 已刷新：${chosen}"
    fi
    sbox_call_external sbshare
}

# ---- 使用说明书（主菜单 16） ----

show_manual() {
    cat <<EOF
—— SBox 使用说明书 ——
五协议共存：Vless-reality-vision、Vmess-ws(tls)+Argo、Hy2、Tuic、Anytls。
脚本快捷方式：sbox（${SBOX_SCRIPT_PATH:-/usr/local/bin/sbox}）
项目地址：${SBOX_PROJECT_URL:-https://github.com/MinimaxFlora/SBox}

常用流程：
 1. 首次使用选主菜单 1 一键安装，依次选内核、证书、端口、UUID。
 2. 安装后选 9 查看各协议分享链接、二维码与聚合订阅。
 3. 改域名/证书/UUID/Argo/订阅选 3；改端口或加端口跳跃选 4。
 4. 域名分流（三通道）选 5；启停重启选 6；看日志选 10。
 5. 更新脚本选 7，更新/切换/指定内核版本选 8。
 6. BBR+FQ 加速选 11；申请域名/IP 证书选 12；Warp 解锁查看选 13。
 7. WARP-plus-Socks5 / Psiphon 代理选 14；更换 IP 后选 15 刷新输出。
 8. 卸载选 2（保留 ACME 证书与 BBR 设置）。

文件位置：
 配置目录 ${SBOX_DIR}（server.json 为生效配置，sb.json 为兼容副本）
 客户端配置 ${SBOX_DIR}/sbox.json、${SBOX_DIR}/clmi.yaml，聚合订阅 ${SBOX_DIR}/jhsub.txt
 证书：自签 ${SBOX_DIR}/cert/self-signed/cert.pem；Acme ${SBOX_DIR}/cert/acme/cert.pem

注意事项：
 请确保 VPS 后台安全组已开放所用 TCP/UDP 端口；Hy2/Tuic 多端口为 UDP 转发。
 自签证书模式下客户端需开启跳过证书验证或使用链接内的指纹参数。
 订阅链接含路径密码，请勿公开分享。
EOF
}

# ---- 主菜单 16 项 ----

main_menu_items=(
    "一键安装 Sing-box"
    "删除卸载 Sing-box"
    "变更配置"
    "更改主端口/添加多端口跳跃复用"
    "三通道域名分流"
    "关闭/重启 Sing-box"
    "更新 SBox 脚本"
    "更新/切换/指定 Sing-box 内核版本"
    "刷新并查看节点"
    "查看 Sing-box 运行日志"
    "一键原版BBR+FQ加速"
    "管理 Acme 申请域名IP证书"
    "管理 Warp 查看Netflix/ChatGPT解锁情况"
    "添加 WARP-plus-Socks5 代理模式"
    "更换IP刷新本地IP、调整IPV4/IPV6配置输出"
    "SBox 脚本使用说明书"
    "退出脚本"
)

main_menu_banner() {
    local banner=""
    banner+='   ____  ____'$'\n'
    banner+='  / ___|| __ )  _____  __'$'\n'
    banner+='  \___ \|  _ \ / _ \ \/ /'$'\n'
    banner+='   ___) | |_) | (_) >  <'$'\n'
    banner+="  |____/|____/ \___/_/\_\\"$'\n'
    banner+='Vless-reality-vision、Vmess-ws(tls)+Argo、Hy2、Tuic、Anytls 五协议共存'
    if menu_use_gum; then
        gum style --border rounded --border-foreground 212 \
            --foreground 252 --padding "0 1" "$banner"
    else
        menu_colors
        printf '%s╭────────────────────────────────────────%s\n' \
            "$MENU_C_NUM" "$MENU_C_RESET"
        local line
        while IFS= read -r line; do
            printf '%s│%s %s\n' "$MENU_C_NUM" "$MENU_C_RESET" "$line"
        done <<<"$banner"
        printf '%s╰────────────────────────────────────────%s\n' \
            "$MENU_C_NUM" "$MENU_C_RESET"
    fi
    printf '脚本快捷方式：sbox\n'
}

# 状态头固定在菜单上方并加框，与选项区分开；每轮重绘不堆叠。
menu_status_dashboard() {
    local status=""
    status="$(show_status_header)"
    if menu_use_gum; then
        gum style --border rounded --border-foreground 99 \
            --foreground 252 --padding "0 1" "$status"
    else
        menu_colors
        printf '%s╭─ 状态 ────────────────────────────────%s\n' \
            "$MENU_C_NUM" "$MENU_C_RESET"
        local line
        while IFS= read -r line; do
            printf '%s│%s %s\n' "$MENU_C_NUM" "$MENU_C_RESET" "$line"
        done <<<"$status"
        printf '%s╰────────────────────────────────────────%s\n' \
            "$MENU_C_NUM" "$MENU_C_RESET"
    fi
}

# 文本主菜单：按功能分组展示，编号与分发逻辑不变。
main_menu_text_items() {
    local i
    menu_colors
    printf '\n%s主菜单%s %s（输入序号，Enter 确认）%s\n' \
        "$MENU_C_HEAD" "$MENU_C_RESET" "$MENU_C_DIM" "$MENU_C_RESET"
    for i in "${!main_menu_items[@]}"; do
        case $i in
        0) printf '%s  ── 安装管理 ──%s\n' "$MENU_C_DIM" "$MENU_C_RESET" ;;
        2) printf '%s  ── 配置与服务 ──%s\n' "$MENU_C_DIM" "$MENU_C_RESET" ;;
        6) printf '%s  ── 更新与查看 ──%s\n' "$MENU_C_DIM" "$MENU_C_RESET" ;;
        10) printf '%s  ── 高级功能 ──%s\n' "$MENU_C_DIM" "$MENU_C_RESET" ;;
        15) printf '%s  ── 其他 ──%s\n' "$MENU_C_DIM" "$MENU_C_RESET" ;;
        esac
        if [[ $i -eq 16 ]]; then
            printf '  %s 0.%s %s\n' "$MENU_C_NUM" "$MENU_C_RESET" \
                "${main_menu_items[$i]}"
        else
            printf '  %s%2d.%s %s\n' "$MENU_C_NUM" "$((i + 1))" \
                "$MENU_C_RESET" "${main_menu_items[$i]}"
        fi
    done
}

# 分发一轮选择；返回 99 表示退出主菜单。
main_menu_dispatch() {
    local choice="$1"
    case "$choice" in
    1)
        if declare -F install_flow >/dev/null 2>&1; then
            install_flow
        elif declare -F instsllsingbox >/dev/null 2>&1; then
            instsllsingbox
        else
            sbox_error "功能模块尚未集成：install_flow（安装编排）"
            return 1
        fi
        ;;
    2) uninstall_singbox ;;
    3) changeserv ;;
    4) changeport ;;
    5)
        if declare -F sbymfl >/dev/null 2>&1; then
            sbymfl
        elif declare -F changefl >/dev/null 2>&1; then
            changefl
        else
            sbox_error "功能模块尚未集成：sbymfl（三通道域名分流）"
            return 1
        fi
        ;;
    6) service_control_menu ;;
    7) self_update_script ;;
    8) update_core_menu ;;
    9) refresh_nodes_menu ;;
    10) service_logs ;;
    11) enable_bbr_fq ;;
    12) acme_manage_entry ;;
    13) warp_unlock_entry ;;
    14) sbox_call_external inssbwpph ;;
    15) change_ip_refresh ;;
    16) show_manual ;;
    17 | 0 | "")
        return 99
        ;;
    *)
        sbox_warn "输入无效，请输入 0-16"
        return 1
        ;;
    esac
}

main_menu() {
    [[ -n "${system:-}" ]] || sbox_detect_system || return 1
    local rc=0
    while true; do
        if [[ -t 1 ]]; then
            clear 2>/dev/null || true
        fi
        main_menu_banner
        menu_status_dashboard
        [[ -f "$SBOX_CONFIG" ]] && showprotocol
        if menu_use_gum; then
            menu_choose "主菜单" "${main_menu_items[@]}"
            if [[ "$MENU_CHOICE" == "17" ]]; then
                MENU_CHOICE="0"
            fi
        else
            main_menu_text_items
            read -r -p "请选择 [0-16]：" MENU_CHOICE || MENU_CHOICE="0"
        fi
        main_menu_dispatch "$MENU_CHOICE"
        rc=$?
        if [[ $rc -eq 99 ]]; then
            sbox_info "已退出 SBox"
            return 0
        fi
        menu_pause
    done
}

# 与参考脚本同名的兼容别名。
sb() { main_menu "$@"; }
stclre() { service_control_menu "$@"; }

# 期望的其他模块接口（约定名，未集成时菜单明确报错、不崩溃）：
#   install_flow            主菜单 1 安装编排（或兼容名 instsllsingbox）
#   changeym changeuuid cfargo_ym changeip tgsbshow changewg
#   gitlabsub ipsub vmesscfadd        变更配置子菜单 1-9
#   sbymfl（或 changefl）             主菜单 5 三通道域名分流
#   sbshare                           节点刷新/链接与客户端配置生成（菜单 9、改端口后静默调用）
#   gitlabsubgo tgnotice              菜单 9-2 / 9-3
#   inssbwpph                         主菜单 14 WARP-plus-Socks5 / Psiphon
#   wgcfgo                            菜单 15 换 IP（缺失时本模块本地探测兜底）
#   acme_manage warp_manage           菜单 12 / 13（service.sh 入口委托）
#   ui_info ui_warn ui_error          可选 UI 层（缺失时纯文本输出）
