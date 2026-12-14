# sb.sh 功能清单 Part 2（第 1500–3100 行）

> 范围：只读研读 `/tmp/sing-box-yg/sb.sh` 第 1500–3100 行，未执行、未复制源码。以下为行为级清单（字段名/路径/默认值照实记录，代码逻辑为转述）。
> 边界说明：第 1500 行位于 `sball()` 函数尾部（其定义起点在本段之前）；`sball/sbany1/sbany2/clany1/clany2/sbshare/restartsb/sb/vlport/vmport/hy2port/tu5port/anport/v4v6/changewg/gitlabsub/vmesscfadd` 及全局变量（`$hostname/$uuid/$sbfiles/$sbnh` 等）的定义均在本段之外，本段只见调用点，相关细节需与其它 Part 拼接。`ipsub()` 在第 3093 行开始、本段在第 3100 行截断，其主体不在本段内。第 2515–2552 行 `instsllsingbox()`（安装流程）不在本次主题内，仅在此标注位置。

## 1. 客户端配置生成：sball / clall 结构

### 1.1 总体拼装方式（第 1605–2346 行）

- 触发方式：无独立交互；由上层 `sbshare`（段外）调用本段的生成逻辑，静默覆写两个客户端配置文件：
  - sing-box 客户端：`/etc/s-box/sbox.json`
  - Mihomo/Clash 客户端：`/etc/s-box/clmi.yaml`
- 每次生成前先读取服务端配置 `/etc/s-box/sb.json` 中 `inbounds[1].tls.enabled`（即 Vmess-ws 入站的 TLS 开关，读取前用 `sed` 去掉 `//` 注释）存入 `$tls`。
- Argo 节点是否写入客户端，完全靠**进程表探测**（`ps -ef` 文本匹配），不读状态文件：
  - 「固定隧道在跑」= 进程命令行匹配 `cloudflared.*run`；
  - 「临时隧道在跑」= 进程命令行包含 `localhost:<Vmess端口>`（端口取自 `sb.json` 的 `inbounds[1].listen_port`）。
- 四个分支（均要求 Vmess TLS 关闭才带 Argo 节点；TLS 开启时一律落入 else 无 Argo 分支，即使隧道进程还在跑）：

  | 分支 | 条件 | 写入的 Argo 节点（sing-box 与 Clash 同步） |
  |---|---|---|
  | A（1606） | 固定在跑 + 临时在跑 + TLS 关 | 固定 TLS、固定非 TLS、临时 TLS、临时非 TLS，共 4 个 |
  | B（1883） | 仅临时在跑 + TLS 关 | 临时 TLS、临时非 TLS，共 2 个 |
  | C（2072） | 仅固定在跑 + TLS 关 | 固定 TLS、固定非 TLS，共 2 个 |
  | D（2259，else） | 其余一切情况（含 TLS 开） | 无 Argo 节点 |

- 四个分支的其余结构完全相同，只是 Argo 节点集合不同；selector/urltest 与三个 proxy-group 的成员列表随分支同步增减。
- 怪癖：探测只看进程命令行文本，任何命令行恰好含 `localhost:<vm端口>` 的进程都会被误判为临时隧道；反之隧道进程存在但命令行不含该串则漏检。生成结果无校验（不跑 `sing-box check`、不验 YAML），直接覆写。

### 1.2 sball（sing-box 客户端主体）

- 本段内仅见其尾部（1500–1506 行）：最后一个出站以 `alpn: ["h3"]` 收尾（推断为 TUIC 出站），随后函数结束；主体（log/dns/inbounds/route 及 VLESS/VMess/Hy2/TUIC 出站定义）在段外。
- 在拼装中的位置：`sbox.json` 以 `$(sball)` 开头，紧跟 `$(sbany2)`（AnyTLS 出站 JSON 片段，段外定义；旧内核时应为空），再跟 Argo VMess 出站（分支 A/B/C），最后固定追加三个出站：
  - `proxy`（selector，`default: auto`）：成员依次为 `auto`、`vless-$hostname`、`vmess-$hostname`、`hy2-$hostname`、`tuic5-$hostname`、`$(sbany1)`（AnyTLS tag 片段）及本分支 Argo tag。注意 else 分支中 `$(sbany1)` 位置提前到 `vless` 之后（第 2270 行），与 Argo 分支顺序不一致，仅影响菜单排序。
  - `auto`（urltest）：成员为全部节点（不含 `auto` 本身）；测速 URL `http://www.gstatic.com/generate_204`（注意 http），`interval: 10m`，`tolerance: 30`，`idle_timeout: 30m`。
  - `direct`（direct 出站）。
- Argo VMess 出站（每隧道 2 个，字段一致仅端口/TLS 不同）：
  - tag：`vmess-tls-argo固定-$hostname` / `vmess-argo固定-$hostname` / `vmess-tls-argo临时-$hostname` / `vmess-argo临时-$hostname`；
  - `server: $vmadd_argo`（CDN 优选地址变量，段外赋值）；TLS 版 `server_port: 443`、`tls.enabled: true`；非 TLS 版 `server_port: 8880`、`tls.enabled: false`（但仍写 `server_name` 与 `utls` 字段）；
  - `tls.server_name` 与 WS `Host` 头：固定隧道用 `$argogd`（固定域名），临时隧道用 `$argo`（临时域名）；`insecure: false`，uTLS 指纹 `chrome`；
  - `transport: ws`，`path: $ws_path`；`security: auto`，`uuid: $uuid`。

### 1.3 clall（Mihomo/Clash 客户端主体，第 1507–1603 行）

- 头部默认值：`port: 7890`，`allow-lan: true`，`mode: rule`，`log-level: info`，`unified-delay: true`。
- DNS 段：`enable: true`，监听 `0.0.0.0:1053`，`ipv6: true`，`prefer-h3: false`，`respect-rules: true`，`use-system-hosts: false`，`cache-algorithm: arc`，`enhanced-mode: fake-ip`，`fake-ip-range: 198.18.0.1/16`；fake-ip-filter 共 11 条（`+.lan`、`+.local`、微软连通性检测两个域名、QQ 本地登录两个域名、`+.in-addr.arpa`、`+.ip6.arpa`、`time.*.com`、`time.*.gov`、`pool.ntp.org`、企业微信本地域名）；`default-nameserver: [223.5.5.5, 119.29.29.29]`；`nameserver` 为 `https://1.1.1.1/dns-query` 与 `https://8.8.8.8/dns-query`；`proxy-server-nameserver` 为 `https://223.5.5.5/dns-query` 与 `https://doh.pub/dns-query`。
- `proxies:` 基础四节点（名称均带 `-$hostname` 后缀）：
  - `vless-reality-vision-…`：type vless，server `$server_ipcl`，port `$vl_port`，uuid `$uuid`，network tcp，udp true，tls true，flow `xtls-rprx-vision`，servername `$vl_name`，reality-opts 含 public-key `$public_key`、short-id `$short_id`，client-fingerprint `chrome`。
  - `vmess-ws-…`：type vmess，server `$vmadd_local`，port `$vm_port`，uuid `$uuid`，alterId 0，cipher auto，udp true，tls `$tls`（随服务端开关），network ws，servername `$vm_name`，ws-opts path `$ws_path`、Host 头 `$vm_name`。
  - `hysteria2-…`：type hysteria2，server `$cl_hy2_ip`，port `$hy2_port`，`ports: $cmhy2pt`（端口跳跃范围串，段外拼装，见 §4），password `$uuid`，alpn `[h3]`，sni `$hy2_name`，skip-cert-verify `$hy2_ins`，fast-open true。
  - `tuic5-…`：type tuic，server `$cl_tu5_ip`，port `$tu5_port`，uuid 与 password 均为 `$uuid`，alpn `[h3]`，disable-sni `$tu5_ins`，reduce-rtt true，udp-relay-mode `native`，congestion-controller `bbr`，sni `$tu5_name`，skip-cert-verify `$tu5_ins`（与 disable-sni 共用同一变量）。
- 拼装顺序：`$(clall)` → `$(clany2)`（AnyTLS 节点片段，段外）→ Argo VMess 节点（字段与 sing-box 版对应：443/tls true 与 8880/tls false、server `$vmadd_argo`、servername 与 Host 为 `$argogd` 或 `$argo`、alterId 0、cipher auto、udp true）→ `proxy-groups:` → `rules:`。
- proxy-groups 三组（成员均为基础四节点 + `$(clany1)` + 本分支 Argo 节点）：
  - `负载均衡`：type load-balance，url `https://www.gstatic.com/generate_204`，interval 300，strategy `round-robin`；
  - `自动选择`：type url-test，同 URL，interval 300，tolerance 50；
  - `🌍选择代理节点`：type select，成员顺序为 负载均衡、自动选择、DIRECT、再列全部节点。
- rules 固定四条：`GEOIP,LAN,DIRECT`、`GEOSITE,CN,DIRECT`、`GEOIP,CN,DIRECT`、`MATCH,🌍选择代理节点`。

## 2. Argo 隧道（第 2349–2513 行）

### 2.1 入口 cfargo_ym（2349–2367）

- 先读 `sb.json` 的 `inbounds[1].tls.enabled`：TLS 已开启则黄字提示「因 vmess 开启了 tls，Argo 隧道功能不可用」，停 2 秒后直接返回（不回菜单，函数结束）。
- TLS 关闭时菜单：`1` 添加/删除临时隧道（→ `cfargo`），`2` 添加/删除固定隧道（→ `cfargoym`），`0` 返回上层（→ `changeserv`）；输入其它任意值也走返回上层。

### 2.2 cloudflared 下载 cloudflaredargo（2369–2380）

- 若 `/etc/s-box/cloudflared` 不存在才下载：按 `uname -m` 映射架构（`aarch64→arm64`，`x86_64→amd64`；其它架构 `$cpu` 为空、URL 残缺，无报错处理），从 GitHub cloudflared latest release 拉 `cloudflared-linux-$cpu` 到 `/etc/s-box/cloudflared`，`curl -L --retry 2` 带进度条，随后 `chmod +x`。无校验和/签名验证。
- 每次调用都打印当前版本（取 `cloudflared version` 输出第 3 字段，前缀 `V`）。

### 2.3 固定隧道 cfargoym（2382–2462）

- 进入时若 `/etc/s-box/sbargotoken.log` 与 `/etc/s-box/sbargoym.log` 同时存在，明文回显当前固定域名与 Token。
- 提示用户去 Cloudflare Zero Trust 创建隧道；菜单：`1` 重置/设置，`2` 停止，`0`/其它返回 `cfargo_ym`。
- 设置（选 1）交互顺序：先确保 cloudflared 已下载 → 输入 Token → 输入域名 → 读 Vmess 端口并黄字提醒「Zero Trust 里 URL 端口填 localhost:<vm端口>」→ 先 `kill -9` 掉已有 `cloudflared.*run` 进程（只取 awk 命中的全部 PID 逐个强杀）→ Token 与域名均非空时才建服务：
  - systemd 环境：写 `/etc/systemd/system/argo.service`（Type simple、NoNewPrivileges、TimeoutStartSec 0、Restart on-failure、RestartSec 5s、WantedBy multi-user.target），ExecStart 为 `cloudflared tunnel --no-autoupdate --edge-ip-version auto --protocol http2 run --token "<Token>"`（Token 明文进 unit 文件）；随后 daemon-reload、enable、start（输出全吞）。
  - OpenRC 环境（有 `rc-service`）：写 `/etc/init.d/argo`（command_background yes、pidfile `/run/argo.pid`、need net，Token 同样明文进文件），chmod +x、rc-update add default、rc-service start。
  - 两者皆无：不建任何服务，但后续照样写日志文件并报成功（假成功）。
- 无论 Token/域名是否为空、服务是否建成，都把输入写入 `/etc/s-box/sbargoym.log`（域名）与 `/etc/s-box/sbargotoken.log`（Token，明文、无权限收紧），然后静默跑 `sbshare` 刷新客户端配置/分享链接，蓝字报「设置完成，固定域名：…」。
- 停止（选 2）：systemd 则 stop+disable 并删 unit；OpenRC 则 stop+rc-update del 并删 init 脚本；随后删 `/etc/s-box/vm_ws_argogd.txt` 与 **`/etc/s-box/cloudflared` 二进制本身**（连带影响临时隧道，下次需重下），但**不删** `sbargoym.log/sbargotoken.log`（下次进入仍回显旧域名/Token）；静默 `sbshare` 后报「已停止」。

### 2.4 临时隧道 cfargo（2464–2513）

- 菜单：`1` 重置临时隧道域名，`2` 停止，`0`/其它返回 `cfargo_ym`。
- 重置（选 1）：提示稍等 → 确保 cloudflared 已下载 → kill 掉命令行含 `localhost:<vm端口>` 的旧进程 → `nohup cloudflared tunnel --url http://localhost:<vm端口> --edge-ip-version auto --no-autoupdate --protocol http2` 后台运行，日志写 `/etc/s-box/argo.log` → **固定 sleep 30 秒** → 从 `argo.log` 里取第 2 条含 `trycloudflare.com` 的行解析出临时域名，curl 其根路径看状态行是否含 404/400/503 判活：
  - 成功：静默 `sbshare`，蓝字报域名并停 2 秒；再写开机自启（二选一）：
    - Alpine（有 `apk`）：写 `/etc/local.d/alpineargo.start`（sleep 10 → 同样 nohup 拉隧道 → sleep 10 → 向 `bash /usr/bin/sb` 喂 `9\n1\n` 刷新配置），chmod +x，`rc-update add local default`；
    - 其它：改 crontab——先导出到 `/tmp/crontab.tmp`，删掉含 `url http` 的旧行，追加 `@reboot sleep 10 && …` 一行（同样拉隧道 + sleep 10 + 喂 `9\n1\n` 给 `/usr/bin/sb`），装回 crontab 并删临时文件。
  - 失败：黄字「临时域名验证暂不可用，请稍后再试」；已拉起的 cloudflared 进程不回收、不写自启。
- 停止（选 2）：kill 含 `localhost:<vm端口>` 的进程 → crontab 删除含 `url http` 的行并装回 → 删 `/etc/s-box/vm_ws_argols.txt`、`/etc/s-box/cloudflared`、`/etc/local.d/alpineargo.start` → 静默 `sbshare` → 报「已停止」。注：Alpine 上停止时也照样操作 crontab（无则生成空表装回）。

## 3. 变更配置子菜单 changeserv（第 3065–3091 行）及 changeym（2554–2677）

### 3.1 changeserv 菜单

- 进入先跑 `sbactive`（段外，推断为服务状态检查/拉起），再一次性打印 0–9 菜单读入选择：
  - `1` Reality 伪装域名 / 自签↔Acme 证书切换 / TLS 开关 → `changeym`
  - `2` 全协议 UUID（密码）、Vmess Path → `changeuuid`（§5）
  - `3` Argo 临时/固定隧道 → `cfargo_ym`（§2）
  - `4` IPv4/IPv6 代理优先级（标注仅 1.10.7 内核）→ `changeip`（§5）
  - `5` Telegram 推送通知 → `tgsbshow`（§6）
  - `6` 更换 Warp-wireguard 出站账户 → `changewg`（段外）
  - `7` Gitlab 订阅分享链接 → `gitlabsub`（段外，§7）
  - `8` 本地 IP 订阅分享链接 → `ipsub`（3093 起，主体段外，§7）
  - `9` 所有 Vmess 节点 CDN 优选地址 → `vmesscfadd`（段外）
  - `0` 或其它任意输入 → 返回主菜单 `sb`（段外）

### 3.2 changeym（菜单 1：域名/证书/TLS 切换）

- 状态探测：以 `/root/ygkkkca/ca.log` 是否存在判断是否已申请 Acme 域名证书（文件内容即证书域名）；各协议当前模式靠读 `sb.json` 对应 inbound 的 `tls.key_path` 是否等于 `/etc/s-box/private.key`（自签 bing 证书）判断，Vmess 另看 `tls.enabled`。
- 菜单展示：`1` vless-reality 恒显示（附当前伪装域名，注明不支持证书域名）；仅当 `ca.log` 存在时才显示 `2` vmess-ws、`3` Hysteria2、`4` Tuic5，且内核非 1.10 时再显示 `5` Anytls，每项附当前模式与切换方向说明；无证书时红字说明仅支持选项 1。`0`/其它返回主菜单 `sb`。
- 选 1（Reality 域名）：提示输入，回车默认 `apple.com`；用按行号 `sed` 改 `$sbfiles`（段外定义的配置文件集合）第 23 行（server_name）与第 27 行（handshake.server）为新域名；`restartsb` 重启 + 静默 `sbshare`；报完成。无域名格式/可用性校验。
- 选 2（Vmess TLS 开关）：无证书则红字提示去主菜单 12 申请 Acme，停 2 秒回主菜单。有证书则翻转 `inbounds[1].tls.enabled`（true↔false），server_name 一律设为 `ca.log` 中的证书域名，证书/私钥路径在自签（`/etc/s-box/cert.pem` + `/etc/s-box/private.key`）与 Acme（`/root/ygkkkca/cert.crt` + `/root/ygkkkca/private.key`）间互换；按行号改第 55–58 行；重启 + 刷新；额外打印当前 Vmess 端口与 CDN 优选提示：TLS 关时建议改到 7 个 80 系端口（80、8080、8880、2052、2082、2086、2095），TLS 开时建议 6 个 443 系端口（443、8443、2053、2083、2087、2096），并指路主菜单 4-2 改端口。
- 选 3/4/5（Hy2/Tuic5/Anytls 证书互换）：逻辑同上但只换证书/私钥路径两行（Hy2 第 79–80 行、Tuic5 第 102–103 行、Anytls 第 119–120 行），不改 SNI；无证书同样拦截并指路主菜单 12。注：菜单未显示 5 时（1.10 内核或无证书）手动输入 5 仍会进入分支（无证书时被拦截，有证书+1.10 时会真的改 Anytls 行号）。
- 全局怪癖：所有修改靠硬编码行号 `sed` 替换 `$sbfiles`，配置模板行数一变即错位；替换无备份、无结果校验，`restartsb && sbshare` 失败也照样打印完成。

## 4. 端口变更与端口跳跃（第 2679–2872 行）

### 4.1 allports 状态读取（2679–2689）

- 从 `sb.json` 依次读 `inbounds[0..4].listen_port` 得 `$vl_port/$vm_port/$hy2_port/$tu5_port/$an_port`（固定顺序：VLESS、VMess、Hy2、Tuic5、Anytls）。
- 转发多端口靠解析 `iptables -t nat -nL --line` 输出：grep 含主端口的行、取第 8 列、剥 `dpts:`/`dpt:` 前缀、逗号拼接；无则显示「未添加」。只查 IPv4 iptables 表（IPv6 规则不参与展示/删除判定）。

### 4.2 changeport 菜单（2691 起；入口在主菜单，段外）

- 进入先 `sbactive` + `allports`，打印说明：VLESS/VMess/Anytls 只能改唯一端口（VMess 注意 Argo 端口重置）；Hy2/Tuic5 可改主端口且可增删多个转发端口；Hy2 支持端口跳跃、与 Tuic5 都支持多端口复用。
- 一级菜单：`1` VLESS（显示当前端口）、`2` VMess、`3` Hy2（显示主端口+转发多端口）、`4` Tuic5（同）、内核非 1.10 时 `5` Anytls，`0`/其它返回主菜单 `sb`。
- 改单端口（1/2/5）：分别调段外 `vlport/vmport/anport` 读新端口（其默认值/随机逻辑在段外），按行号 sed 改 `$sbfiles`（VLESS 第 14 行、VMess 第 41 行、Anytls 第 110 行），重启 + 静默刷新，报完成。VMess 改完额外提醒：TLS 关且 Argo 在用时临时隧道必须重置、固定隧道须去 CF 界面把端口改为新值；TLS 开则提示 Argo 不可用。
- Hy2（3）/Tuic5（4）二级菜单相同：`1` 换主端口（原多端口自动重置删除）、`2` 添加多端口、`3` 重置删除多端口、`0`/其它递归回 `changeport` 一级菜单。
  - 换主端口：若已有转发端口先调 `hy2deports/tu5deports` 全删，再调段外 `hy2port/tu5port` 读新端口，行号 sed（Hy2 第 67 行、Tuic5 第 89 行），重启 + 刷新。
  - 添加多端口：三级菜单 `1` 范围端口、`2` 单端口、`0`/其它回一级；添加成功后静默 `sbshare` 并递归回一级菜单（可连续添加）。
  - 删除多端口：有则全删后刷新并回一级；无则刷新后提示未设置并回一级。怪癖：这两处提示文字被当作参数传给了 `sbshare`（缺 `&&`/分号），提示实际不会打印。

### 4.3 转发规则增删（fports/fport/hy2deports/tu5deports）

- 范围端口 `fports`（2694–2711）：提示输入 `小数字:大数字`；正则要求两端均为 4–5 位且首位非零，再校验两端均在 1000–65535 且小<大；不合格红字报错并递归重问（无退出途径，只能 Ctrl+C）。合格后对 IPv4 与 IPv6 各加一条 NAT PREROUTING UDP DNAT：`--dport <范围> → :<主端口>`，再 `netfilter-persistent save` 与 `service iptables save` 双路持久化（输出全吞、成败不查），蓝字确认范围。
- 单端口 `fport`（2713–2725）：提示输入单个端口，校验 1000–65535（无格式正则，非数字输入走比较失败分支递归重问）；其余同上（双栈 DNAT + 双路持久化）。
- 删除 `hy2deports/tu5deports`（2727–2748）：重新 `allports` 后把解析出的端口串按逗号拆开，逐个对双栈执行 NAT PREROUTING UDP DNAT 删除（目标主端口），再双路持久化。范围规则以 `a:b` 形式出现在拆分结果中时按范围整体删除。
- 客户端侧的端口跳跃呈现：Clash Hy2 节点的 `ports: $cmhy2pt`（§1.3）；sing-box 侧 Hy2 的 `server_ports` 若有在 `sball` 主体（段外）。Tuic5 无跳跃字段，仅靠服务端多端口复用、客户端连任一转发端口。
- 无防护项：不查重（重复添加产生重复规则）、不查与主端口/其它协议端口冲突、不查范围是否覆盖主端口、添加失败不回滚。

## 5. UUID / Path / IP 优先级变更（第 2874–2936 行）

### 5.1 changeuuid（2874–2909）

- 进入先回显当前全协议 UUID（读 `inbounds[0].users[0].uuid`）与 Vmess Path（读 `inbounds[1].transport.path`）。
- 菜单：`1` 自定义全协议 UUID，`2` 自定义 Vmess Path，`0`/其它返回 `changeserv`。
- 选 1：提示输入 UUID（注明须 UUID 格式），回车则用 `/etc/s-box/sing-box generate uuid` 随机生成；随后对 `$sbfiles` 做**全局字符串替换**旧 UUID→新 UUID（因此 Hy2/Tuic5/Anytls 的密码等所有引用处一并变更），重启 + 静默刷新，打印确认的 UUID 与当前 Path。怪癖：不做任何 UUID 格式校验，输入任意字符串都会被写入并重启服务。
- 选 2：提示输入新 Path，回车表示不变（不改、不重启，仅打印当前 Path）；非空则按行号改 `$sbfiles` 第 50 行（全局替换该行内旧 Path），重启 + 静默刷新，打印确认值。无格式校验（不强制以 `/` 开头）。

### 5.2 changeip（2911–2936，IP 优先级）

- 仅当内核版本 `$sbnh` 为 `1.10` 时可用；否则红字「仅支持 1.10.7 内核可用」并 **`exit` 整个脚本**（不回菜单）。
- 先调段外 `v4v6` 探测本机 v4/v6 地址，再菜单四选一：`1` IPv4 优先（`prefer_ipv4`）、`2` IPv6 优先（`prefer_ipv6`）、`3` 仅 IPv4（`ipv4_only`）、`4` 仅 IPv6（`ipv6_only`）；所选地址族本机不存在或输入错误则红字报错并递归重问。
- 生效方式：读 `sb.json` 的 `outbounds[0].domain_strategy` 旧值，按行号 111 在 `/etc/s-box/sb10.json` 中替换为新值，再把 `sb10.json` 覆盖回 `sb.json`，`restartsb` 重启；蓝字报当前优先级（含所选地址）后回主菜单 `sb`。注：覆盖动作意味着 `sb.json` 与 `sb10.json` 的任何其它差异都会被一并带入。

## 6. Telegram 通知（第 2938–3063 行）

### 6.1 tgsbshow 设置（2938–3052）

- 菜单只有 `1` 重置/设置机器人 Token 与用户 ID、`0`/其它返回 `changeserv`；无查看当前值、无删除/停用入口。
- 选 1：先删旧 `/etc/s-box/sbtg.sh`，再依次提示输入 Token、用户 ID（均无非空/格式校验），然后生成推送脚本 `/etc/s-box/sbtg.sh`（内含占位符，生成后用 sed 把 Token/ID 全局替换进去；Token 含 `/` 或 `&` 会破坏替换），明文落盘、无权限收紧。绿字提示确保机器人已激活，随后立即调 `tgnotice` 试推一次。

### 6.2 生成的 sbtg.sh 推送内容与顺序

- 先把 `/etc/s-box/clmi.yaml` 按行数对半拆成 `clash_meta_client1.txt`/`clash_meta_client2.txt`，把 `/etc/s-box/sbox.json` 按行数四等分拆成 `sing_box_client1.txt`…`sing_box_client4.txt`（均在 `/etc/s-box/` 下，为绕开 TG 单条消息长度限制）。
- 读取分享链接/订阅文件（不存在则变量为空）：`vl_reality.txt`、`vm_ws.txt`、`vm_ws_argols.txt`（Argo 临时）、`vm_ws_argogd.txt`（Argo 固定）、`vm_ws_tls.txt`、`hy2.txt`、`tuic5.txt`、`an.txt`、`sing_box_gitlab.txt`、`clash_meta_gitlab.txt`、`jhsub.txt`（聚合节点）。
- 逐条 POST 到 `https://api.telegram.org/bot<Token>/sendMessage`（`parse_mode=HTML`，每条 `timeout 20s`，chat_id 为用户 ID），顺序与条件：
  1. Vless-reality 分享链接（恒发，标注支持 v2rayng、Throne）；
  2. Vmess-ws 链接（`vm_ws.txt` 存在才发）；
  3. Argo 临时域名链接（`vm_ws_argols.txt` 存在才发）；
  4. Argo 固定域名链接（`vm_ws_argogd.txt` 存在才发）；
  5. Vmess-ws-tls 链接（`vm_ws_tls.txt` 存在才发）；
  6. Hysteria2 链接（恒发）；7. Tuic5 链接（恒发，标注支持 Throne）；
  8. Anytls 链接（内核非 1.10 才发，标注仅最新内核可用）；
  9. sing-box 订阅：有 `sing_box_gitlab.txt` 则发 Gitlab 订阅链接（标注 SFA/SFW/SFI），否则发 `sbox.json` 四段原文（首段带标题、后三段无标题）；
  10. Mihomo 订阅：有 `clash_meta_gitlab.txt` 则发订阅链接，否则发 `clmi.yaml` 两段原文；
  11. 聚合节点（恒发，内容为 `jhsub.txt`，标注支持 Throne）。
- 结果判定：仅看**最后一条**请求的响应 `ok` 字段报「TG 推送成功/失败，请检查 Token 和 ID」；超时（退出码 124）单独提示检查网络。前面各条失败不感知。HTML 解析模式下链接中的特殊字符可能导致单条发送失败。

### 6.3 tgnotice 触发（3054–3063）

- 若 `/etc/s-box/sbtg.sh` 存在：提示等 5 秒（实际无 sleep）→ 静默 `sbshare` 刷新全部链接/配置 → `bash /etc/s-box/sbtg.sh` 推送；不存在则黄字「未设置 TG 通知功能」。两种情况最后都 `exit` 整个脚本（设置完试推即退出，不回菜单）。

## 7. 订阅（本段可见部分）

- 入口在 `changeserv`：`7` Gitlab 订阅（`gitlabsub`，定义段外）、`8` 本地 IP 订阅（`ipsub`，第 3093 行起、主体在 3100 行之后）。
- `ipsub` 本段可见的开头：内嵌 `subtokenipsub` 先问「输入订阅链接路径密码（回车表示使用当前 UUID）」——回车则 `$subtoken` 取 `sb.json` 的 `inbounds[0].users[0].uuid`（即全协议 UUID 兼作订阅路径密码，改 UUID 后订阅路径随之变化），输入则用自定义值（无长度/字符校验）。后续如何起 HTTP 服务、端口、URL 形态、文件映射均在段外，需 Part 3 补齐。
- 订阅产物文件（由 TG 推送逻辑反推）：Gitlab 订阅链接存 `/etc/s-box/sing_box_gitlab.txt` 与 `/etc/s-box/clash_meta_gitlab.txt`，聚合节点订阅/链接存 `/etc/s-box/jhsub.txt`；无 Gitlab 订阅时 TG 改推 `sbox.json`/`clmi.yaml` 原文分段（§6.2）。
- 客户端配置与订阅的关系：`sbox.json`、`clmi.yaml` 每次 `sbshare` 刷新即按 §1.1 四分支重写，订阅端取到的内容随 Argo 进程状态与 Vmess TLS 开关变化；本段内无订阅鉴权、缓存、过期逻辑。

## 8. 跨主题共性与风险点（供重写时对照）

- 配置修改三板斧：硬编码行号 sed（`$sbfiles` 第 14/23/27/41/50/55–58/67/79–80/89/102–103/110/111/119–120 行）、全局字符串替换（UUID）、整文件覆写（客户端配置、unit 文件）；普遍无备份、无校验、无回滚，失败也报成功。
- 状态判定靠进程表文本匹配与文件存在性（Argo、证书、TG、订阅），无统一状态文件；`sbargoym.log/sbargotoken.log` 停止固定隧道后不清理，会回显过期信息。
- 敏感信息明文落盘且不收紧权限：Argo Token（`sbargotoken.log`、systemd unit、OpenRC 脚本）、TG Token/ID（`sbtg.sh`）；设置时还明文回显 Argo Token。
- 停止任一 Argo 隧道都会删 cloudflared 二进制，影响另一隧道；固定隧道用 `kill -9` 强杀旧进程；临时隧道固定 sleep 30 秒等域名、判活只认 404/400/503。
- 多处递归重问无退出路径（端口范围/单端口/IP 优先级输入错误时只能 Ctrl+C）；`changeip` 非 1.10 内核与 `tgnotice` 都会直接退出整个脚本。
- 下载 cloudflared 走 latest 且无校验；非 aarch64/x86_64 架构 URL 残缺无提示。
