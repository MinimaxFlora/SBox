# SBox 功能对照清单（parity）

> 对照对象：yonggekkk/sing-box-yg 的 VPS 主脚本 sb.sh（GPL-3.0）。
> SBox 为独立实现：功能、菜单与业务逻辑与参考实现对照，代码与界面原创。
> 下文三部分为逐段行为级对照清单（字段名、默认值、路径、提示要点按参考
> 实现事实记录），供逐项核对；实现落点见各层文件头接口说明。

## 实现映射总览

| 参考功能 | SBox 实现 |
| --- | --- |
| 主菜单 16 项、变更配置子菜单 | `src/modules/menu.sh` + `src/modules/adapter.sh` |
| 五协议服务端配置 | `src/protocols/protocols.sh`（状态 `protocols.json` → `server.json`，`sb.json` 兼容副本） |
| 自签/ACME 域名/IP 证书与切换、续期 | `src/certificate/cert.sh` |
| Argo 临时/固定隧道共存、重置、同步订阅 | `src/modules/argo.sh` |
| 分享链接、客户端配置、本地/GitLab 订阅、Telegram、CDN 优选 | `src/subscription/subscription.sh` |
| 三通道分流、IP 优先级、端口跳跃、WARP 账户/Socks5/Psiphon、解锁检测 | `src/network/network.sh` |
| 依赖、内核、服务、BBR、更新、卸载 | `src/services/service.sh` |
| 环境探测、校验、下载、快捷命令 | `src/core/common.sh` |
| Gum/纯文本交互 | `src/ui/ui.sh` |

## 有意差异（安全与可维护性）

- 状态目录统一 `/etc/sbox`（兼容读取旧 `/etc/s-box`），生效配置 `server.json`（`sb.json` 同步兼容副本），快捷命令 `sbox`，更新源为 GitHub `MinimaxFlora/SBox`。
- 关闭防火墙默认不执行，需用户明确确认；不覆写 `/etc/resolv.conf`、不换系统软件源。
- 自定义端口做数字/范围/占用/冲突校验；内核与更新包做完整性与结构校验，失败保留旧版本。
- 含密钥文件权限 0600、状态目录 0700；Argo/GitLab/Telegram Token 不进进程参数与 unit 明文。
- 配置生成经 `sing-box check` 后原子替换，失败回滚状态、保留旧配置。

---

# sb.sh 功能对照清单（Part 1：第 1–1500 行）

> 范围：只读分析 `/tmp/sing-box-yg/sb.sh` 第 1–1500 行（全文件 4468 行），未执行、未复制源码。下文为行为级对照清单，供 sbox 实现逐项核对；字段名、默认值、路径、提示文案要点按原文事实记录。
> 注意：本段以函数定义为主，主安装编排（菜单/调用顺序）、Reality 密钥对与 short_id 生成、WARP 密钥（pvk/res）生成均不在本段内，相关变量在本段只被引用，须在后续片段确认。提示编号显示：证书为「二」、端口为「三」、UUID 为「四」，故「一」应在内核/防火墙环节，具体顺序待后段核实。
> 本段「五协议」= VLESS-Reality-Vision、VMess-WS、Hysteria2、TUIC v5、AnyTLS（无 Naive/Snell）。

## 0. 全局前置（第 1–133 行，脚本加载即执行）

- [ ] 强制 root：非 root 直接提示并退出；语言环境设为 en_US.UTF-8。
- [ ] 终端退格键兼容处理（stty erase 两种写法兜底）。
- [ ] 系统识别：依次按发行版文件/issue/proc/version 判断 Centos、alpine、Debian、Ubuntu；均不匹配则报错退出；另单独拦截 Arch 并退出（提示仅支持 Ubuntu/Debian/Centos，但实际代码含 Alpine 分支）。
- [ ] 架构映射：armv7l→armv7、aarch64→arm64、x86_64→amd64，其余架构报错退出。
- [ ] 采集环境信息：系统大版本号、发行版全名、内核版本、虚拟化类型（systemd-detect-virt 优先，virt-what 兜底）、BBR 拥塞控制状态（sysctl 读取；失败则以 ping 10.0.0.2 区分 OpenVZ bbr-plus 与 OpenVZ/LXC）、hostname（后续节点命名用）。
- [ ] 预置全局量：三份服务端配置路径清单（sb10.json/sb11.json/sb.json，均在 /etc/s-box/）；已装内核主.次版本号 sbnh（读 /etc/s-box/sing-box version，取前两段，如 1.10）——多处以 `sbnh != 1.10` 判断是否支持 AnyTLS，sbnh 为空时按新版处理。
- [ ] 首次依赖安装：以当前目录下标记文件 `sbyg_update`（相对路径，依赖运行目录）判断是否已装；不存在才装，装完 touch 该文件。无 set -e，单步失败不中断、标记仍会写入。
  - Alpine（apk）：update 后装 bash、libc6-compat、jq、openssl、procps、busybox-extras、iproute2、iputils、coreutils、expect、git、socat、iptables、grep、tar、tzdata、util-linux，另单独装 virt-what。
  - CentOS 8 特例：先备份 /etc/yum.repos.d/ 下全部 repo，再换阿里云 CentOS-8 源并改写镜像域名与 releasever-stream，清缓存重建。
  - apt 系：apt update 后装 jq、cron、socat、busybox、iptables-persistent、coreutils、util-linux。
  - yum 系：yum update、装 epel-release，再装 jq、socat、busybox、coreutils、util-linux；dnf 系同理（无 epel）。
  - yum/dnf 系另装 cronie、iptables-services，并 enable+start iptables 服务。
  - 虚拟化类型为空时无条件用 apt 装 iputils-ping、iproute2、systemctl（在非 apt 系统上会失败但不中断——对照时注意此瑕疵）。
  - 第二轮逐个检测命令是否存在，缺失才装：curl、openssl、iptables、tar、expect、wget、xxd、python3、qrencode、git（按 apt/yum/dnf 分发；Alpine 此轮无对应分支）。
- [ ] OpenVZ TUN 修复：虚拟化为 openvz 时检测 /dev/net/tun 状态（比对英/中/德三种报错文案）；未开启则尝试创建 tun 设备节点（c 10 200，权限 0666）；仍失败则提示联系厂商并退出；成功则写 /root/tun.sh 并在 /etc/crontab 加 @reboot 守护（已存在不重复加）。

## 1. 网络探测与防火墙（第 134–210 行）

- [ ] v4v6：分别以 5 秒超时 curl icanhazip.com 取公网 IPv4/IPv6；再以 ip.fm 取 v4/v6 归属地文案。
- [ ] warpcheck：请求 Cloudflare trace 接口，分别取 v4/v6 的 warp 状态（on/plus 视为已开 WARP）。
- [ ] v6（域名策略与 WARP 端点选择）：无 IPv4 时判定纯 IPv6 VPS，覆写 /etc/resolv.conf 为两个 NAT64 DNS（2a00:1098:2b::1、2a00:1098:2c::1），域名策略 ipv=prefer_ipv6；否则 prefer_ipv4。有 IPv6 时 WARP 端点 endip 取 IPv6 地址 2606:4700:d0::a29f:c001，否则取 162.159.192.1。若 WARP 已开，先停 wg-quick@wgcf、杀 warp-go 进程，探测完再恢复启动/enable，避免探测到 WARP 出口 IP。
- [ ] close（开端口/关防火墙，破坏性操作）：停用并禁用 firewalld、关闭 SELinux（setenforce 0）、ufw disable、iptables 三链默认策略全 ACCEPT 并清空 mangle/默认表与自定义链、netfilter-persistent save；若存在 Apache 则停用 httpd/apache2。完成后提示并停顿 1 秒。
- [ ] openyn 交互：询问是否开放端口关闭防火墙，1=是（回车默认）执行 close，2=否跳过自行处理，非法输入递归重问。

## 2. 内核安装 inssb（第 211–240 行）

- [ ] 交互选版本：1=最新正式版（回车默认），2=旧版 1.10.7（提示：支持 geosite 分流与 IP 优选级切换、无 AnyTLS）。非 1/空一律按 2 处理（无非法输入校验）。
- [ ] 最新版版本号从 GitHub SagerNet/sing-box releases/latest 跳转页抓取 tag；旧版写死 1.10.7。
- [ ] 按「sing-box-{版本}-linux-{cpu}」拼包名，从 GitHub Releases 下载 tar.gz 到 /etc/s-box/sing-box.tar.gz（进度条、重试 2 次；无校验和/签名验证）。
- [ ] 解压到 /etc/s-box/，将其中 sing-box 二进制移至 /etc/s-box/sing-box，删压缩包与解压目录；chown root:root、chmod +x。
- [ ] 成功后打印实际内核版本并刷新 sbnh；下载文件不存在或二进制缺失则报错退出并提示重跑/检查 GitHub 连通性。注意：仅以文件存在判断下载成功，不验完整性。

## 3. 证书 inscertificate（第 241–316 行，提示编号「二」）

- [ ] 无条件先生成自签证书：EC prime256v1 私钥 /etc/s-box/private.key，自签证书 /etc/s-box/cert.pem，有效期 36500 天，CN=www.bing.com；生成失败（cert.pem 不存在）退出。
- [ ] Reality SNI 固定 apple.com（ym_vl_re），仅打印告知，不提供交互修改（两种证书模式相同）。
- [ ] 已有 Acme 证书检测：/root/ygkkkca/cert.crt 与 private.key 均存在且非空时，读 /root/ygkkkca/ca.log 显示已申请域名/IP，询问是否使用：1=否、用自签（回车默认），2=是、用 Acme 证书。
- [ ] 无 Acme 证书时询问是否申请：1=否、继续自签（回车默认），2=是、远程拉取并执行 yonggekkk/acme-yg 的 acme.sh（宣称支持 80 端口域名/IP 证书与 DNS API 域名两种模式，本段不含其细节）。申请后检测证书文件，失败则提示并回退自签。瑕疵：失败判断用「四条件全真才算失败」的与逻辑，证书不完整（缺其一/为空）会被误判为成功。
- [ ] 两种模式的变量映射（四协议共用同一套证书路径，VMess 另有域名与 TLS 开关）：

| 项 | 自签模式 zqzs | Acme 模式 ymzs |
|---|---|---|
| tlsyn（VMess TLS 开关） | false | true |
| ym_vm_ws（VMess 域名/SNI/Host） | www.bing.com | ca.log 内容（域名或 IP） |
| VMess 证书/私钥 | /etc/s-box/cert.pem、/etc/s-box/private.key | /root/ygkkkca/cert.crt、/root/ygkkkca/private.key |
| Hy2 证书/私钥 | 同上自签路径 | 同上 Acme 路径 |
| TUIC 证书/私钥 | 同上自签路径 | 同上 Acme 路径 |
| AnyTLS 证书/私钥 | 同上自签路径 | 同上 Acme 路径 |

## 4. 端口与 UUID（第 317–421 行，提示编号「三」「四」）

- [ ] chooseport 通用校验：端口为空时在 10000–65535 随机取一；用 ss 检查 TCP 与 UDP 是否已被监听占用，占用则提示并要求重新输入、循环至空闲；确认后打印端口并停顿 2 秒。瑕疵：不校验输入为数字、不校验范围（自定义可填任意值，仅查占用）。
- [ ] 自定义模式逐协议询问顺序：VLESS-Reality → VMess-WS → Hysteria2 主端口 → TUIC5 主端口 →（sbnh 非 1.10 时）AnyTLS 主端口；每项回车=随机（10000–65535）。
- [ ] 自动模式（回车默认）：先生成 5 个互不重复、且 TCP/UDP 均未被占用的 10000–65535 随机端口，依次赋 VMess、VLESS、Hy2、TUIC、AnyTLS；随后 VMess 端口被覆写为 CDN 标准端口随机值——tlsyn=true 时从 2053/2083/2087/2096/8443 取，false 时从 8080/8880/2052/2082/2086/2095 取，循环至该端口 TCP 空闲，并打印说明。瑕疵：覆写后不与另四协议已分配端口查重（仅查 ss 监听），理论可撞端口。自动模式提示用户确保 VPS 后台已开放所有端口，自定义模式提示开放指定端口。
- [ ] 汇总打印各协议确认端口（AnyTLS 仅新版打印）。
- [ ] UUID（编号「四」）：用 sing-box 自带 generate uuid 生成一个 UUID，五协议统一共用（兼作各协议密码）；VMess WS path 固定为「{uuid}-vm」；两者均打印展示。

## 5. 五协议服务端配置 inssbjsonser（第 422–878 行）

- [ ] 同时生成两份完整配置：/etc/s-box/sb10.json（1.10 版，四协议、无 AnyTLS）与 /etc/s-box/sb11.json（新版，五协议）；按 sbnh 是否为 1.10 拷贝对应一份为生效文件 /etc/s-box/sb.json。两份 log 相同：disabled=false、level=info、timestamp=true。无 dns/experimental 段。
- [ ] 入站顺序固定（节点结果生成按下标 0–4 读取，顺序不可变）：0 VLESS、1 VMess、2 Hy2、3 TUIC、4 AnyTLS（仅 sb11）。全部 listen 为 ::（双栈），tag 分别为 vless-sb、vmess-sb、hy2-sb、tuic5-sb、anytls-sb。
- [ ] 1.10 版每个入站带 sniff=true、sniff_override_destination=true；新版入站省略 sniff 字段，改在 route 首条用 sniff action。

### 5.1 VLESS-Reality-Vision（两版相同，sniff 除外）

- [ ] type=vless；listen_port=port_vl_re；users 单用户：uuid=统一 UUID、flow=xtls-rprx-vision。
- [ ] tls.enabled=true、server_name=apple.com；reality.enabled=true、handshake.server=apple.com、handshake.server_port=443、private_key=变量 private_key（本段外生成）、short_id 为单元素数组 [变量 short_id]。

### 5.2 VMess-WS

- [ ] type=vmess；listen_port=port_vm_ws；users 单用户：uuid=统一 UUID、alterId=0。
- [ ] transport.type=ws、path={uuid}-vm、max_early_data=2048、early_data_header_name=Sec-WebSocket-Protocol。
- [ ] tls.enabled=tlsyn（自签 false / Acme true）、server_name=ym_vm_ws、certificate_path 与 key_path 按证书模式填（TLS 关闭时路径仍写入）。

### 5.3 Hysteria2

- [ ] type=hysteria2；listen_port=port_hy2；users 单用户 password=统一 UUID；ignore_client_bandwidth=false；无 obfs、上下行带宽、masquerade 字段。
- [ ] tls.enabled=true、alpn=[h3]、certificate_path/key_path 按证书模式。

### 5.4 TUIC v5

- [ ] type=tuic；listen_port=port_tu；users 单用户 uuid 与 password 均为统一 UUID；congestion_control=bbr；服务端无 zero_rtt/heartbeat 等字段。
- [ ] tls.enabled=true、alpn=[h3]、certificate_path/key_path 按证书模式。

### 5.5 AnyTLS（仅 sb11.json）

- [ ] type=anytls；listen_port=port_an；users 单用户 password=统一 UUID；padding_scheme 为空数组。
- [ ] tls.enabled=true、certificate_path/key_path 按证书模式；服务端不写 server_name。

### 5.6 出站与路由（两版差异）

- [ ] sb10 出站：direct（domain_strategy=ipv，即 prefer_ipv4/ipv6）、vps-outbound-v4（prefer_ipv4）、vps-outbound-v6（prefer_ipv6）、socks-out（socks5，127.0.0.1:40000）、socks-IPv4-out/socks-IPv6-out（detour 经 socks-out）、warp-IPv4-out/warp-IPv6-out（detour 经 wireguard-out）、wireguard-out（type=wireguard，server=endip、port 2408，local_address 172.16.0.2/32 与 {v6}/128，private_key=变量 pvk，peer_public_key 为 Cloudflare WARP 固定公钥，reserved=变量 res）、block。
- [ ] sb10 路由：quic/stun 协议走 block；warp/socks/vps 的 v4、v6 六条占位规则（domain_suffix 与 geosite 均为占位符 yg_kkk，供后续分流功能改写）；末条 network=udp,tcp 走 direct。
- [ ] sb11 改用 endpoints：wireguard 端点 tag=warp-out，address 同上两段，private_key=pvk，peers 单个：address=endip、port=2408、public_key 同 WARP 固定公钥、allowed_ips 0.0.0.0/0 与 ::/0、reserved=res。出站仅 direct 与 socks-out（127.0.0.1:40000）。
- [ ] sb11 路由：首条 action=sniff；两条 resolve 占位规则（domain_suffix=yg_kkk，strategy 分别 prefer_ipv4/prefer_ipv6）；socks-out、warp-out 各一条 yg_kkk 占位规则；末条 network=udp,tcp 走 direct。无 quic/stun 拦截规则。
- [ ] 待后段确认的外部变量：private_key、short_id、pvk、res、endip、ipv、v6（注意 v6 在 v4v6 中是公网 IPv6，却被用作 WARP 本地地址 {v6}/128，生成时机与取值须核实）。

## 6. 服务管理 sbservice（第 879–913 行）

- [ ] Alpine（OpenRC）：写 /etc/init.d/sing-box（description、command=/etc/s-box/sing-box、command_args 为 run -c /etc/s-box/sb.json、command_background=true、pidfile=/var/run/sing-box.pid），chmod +x，rc-update add sing-box default，rc-service sing-box start（不做 restart）。
- [ ] systemd：写 /etc/systemd/system/sing-box.service——Unit.After=network.target nss-lookup.target；Service：User=root、WorkingDirectory=/root、CapabilityBoundingSet 与 AmbientCapabilities 均为 CAP_NET_ADMIN/CAP_NET_BIND_SERVICE/CAP_NET_RAW、ExecStart 以 run -c /etc/s-box/sb.json 启动、ExecReload 向主进程发 HUP、Restart=on-failure、RestartSec=10、LimitNOFILE=infinity；Install.WantedBy=multi-user.target。
- [ ] systemd 启用流程：daemon-reload → enable（静默）→ start → 再 restart 一次（冗余重启）。
- [ ] 本函数不做配置检查（无 sing-box check）、不校验启动结果；状态校验在 ipuuid 中做。本段无 stop/restart/uninstall/日志查看等服务管理动作（应在后段菜单）。

## 7. 节点结果生成（第 914–1500 行）

### 7.1 前置：IP 选择 ipuuid / wgcfgo（第 914–974 行）

- [ ] 前置校验：服务须处于运行状态（systemd is-active=active，或 Alpine rc-service status 含 started）且 /etc/s-box/sb.json 存在，否则提示「Sing-box服务未运行」并退出。
- [ ] WARP 已开时先停 wg-quick@wgcf、杀 warp-go，取真实 IP 后再恢复（同第 1 节逻辑）。
- [ ] 双栈（v4、v6 均有）交互：1=用 IPv4 输出（回车默认），2=用 IPv6 输出；单栈则自动取唯一 IP 并提示不支持切换。
- [ ] 落盘两个文件：/etc/s-box/server_ip.log（链接用，IPv6 带方括号）、/etc/s-box/server_ipcl.log（客户端配置用，IPv6 不带括号）。

### 7.2 数据汇集 result_vl_vm_hy_tu（第 975–1087 行）

- [ ] 若 Acme 证书存在，调用 ~/.acme.sh/acme.sh --list 取最后一行域名刷新 /root/ygkkkca/ca.log。
- [ ] 删除旧 VMess 结果文件 vm_ws_argo.txt、vm_ws.txt、vm_ws_tls.txt（/etc/s-box/ 下）。
- [ ] 从 sb.json 用 jq 按固定下标读取：uuid（inbounds[0]）、VLESS 端口/SNI/short_id、VMess path/端口/tls.enabled/server_name、Hy2/TUIC/AnyTLS 端口与各自 key_path；Reality 公钥读 /etc/s-box/public.key；Argo 临时域名从 /etc/s-box/argo.log 中含 trycloudflare.com 的第二行解析。
- [ ] VMess 地址逻辑：tls=false 时地址用服务器 IP（cl 版不带括号、链接版带括号），Host 域名优先读 /etc/s-box/cfymjx.txt（CDN 解析域名），否则用配置 server_name；tls=true 时地址与 Host 均用域名。/etc/s-box/cfvmadd_local.txt 存在则覆写 VMess 地址（CDN 优选地址）；Argo 优选地址读 /etc/s-box/cfvmadd_argo.txt，缺省 cloudflare-ech.com。
- [ ] Hy2 端口跳跃：从 iptables nat 表中查与 Hy2 主端口相关的 DNAT 规则，拼出端口段；存在时链接加 mport 参数（冒号转连字符），sing-box 客户端加 server_ports 数组。
- [ ] 证书类型判定（Hy2/TUIC/AnyTLS 各自按 key_path 判断）：等于 /etc/s-box/private.key 即自签——SNI=www.bing.com、地址用服务器 IP、insecure=true（链接参数 1）；否则 Acme——SNI 与地址均用 ca.log 域名、insecure=false（链接参数 0）。Hy2 自签时另算证书 DER 的 SHA256 指纹写入 /etc/s-box/SHA256.txt 供 pinSHA256 使用。
- [ ] 瑕疵：1.10 版无 inbounds[4]，AnyTLS 端口/key_path 读出为 null，后续靠 sbnh 判断避免展示；下标读取对入站顺序强耦合。

### 7.3 各协议分享链接与二维码（第 1088–1205 行）

- [ ] 通用行为：每协议打印标题、分享链接（黄色高亮）、ANSI 二维码（qrencode -t ANSIUTF8），链接落盘 /etc/s-box/ 下对应 txt，节点名统一以 hostname 为后缀，展示间隔 sleep 2。
- [ ] VLESS（resvless → vl_reality.txt）：vless 链接，参数 encryption=none、flow=xtls-rprx-vision、security=reality、sni、fp=chrome、pbk=公钥、sid=short_id、type=tcp、headerType=none，名 vl-reality-{hostname}；提示适用 v2rayN（切 sing-box 内核）、Throne、Shadowrocket。
- [ ] VMess（resvmess）：vmess 链接为 base64 编码的 JSON，字段 add、aid=0、host、id=uuid、net=ws、path、port、ps、tls、sni、fp、type=none、v=2。变体：
  - Argo 临时（仅 tls=false 且检测到指向 VMess 端口的 cloudflared 进程）：add=Argo 优选地址、host/sni=trycloudflare 临时域名、port=443、tls=tls、fp=chrome，名 vm-argo-{hostname}，落盘 vm_ws_argols.txt，提示可经菜单 3-8-3 自定义 CDN 优选地址。
  - Argo 固定（tls=false 且 cloudflared run 进程存在）：host/sni 读 /etc/s-box/sbargoym.log 固定域名，其余同上，落盘 vm_ws_argogd.txt。
  - VMess-WS 明文（tls=false）：add=服务器 IP 或优选地址、host=域名、port=VMess 端口、tls 为空、无 sni/fp，名 vm-ws-{hostname}，落盘 vm_ws.txt，提示经菜单 3-8-1 设为 CDN 优选节点。
  - VMess-WS-TLS（tls=true）：add/host/sni=域名、tls=tls、fp=chrome，名 vm-ws-tls-{hostname}，落盘 vm_ws_tls.txt。
  - 适用客户端提示：v2rayN、v2rayNG、Throne、Shadowrocket。
- [ ] Hy2（reshy2 → hy2.txt）：hysteria2 链接，密码=uuid，参数 security=tls、alpn=h3、可选 mport 端口段、sni、pinSHA256=指纹，名 hy2-{hostname}。瑕疵：insecure/allowInsecure 写死 0（自签靠 pinSHA256 校验；Acme 模式下 SHA256 变量可能为空或为旧值，链接仍带 pinSHA256 参数，须核实）。适用 v2rayN、v2rayNG、Throne、Shadowrocket。
- [ ] TUIC（restu5 → tuic5.txt）：tuic 链接，用户与密码均为 uuid，参数 congestion_control=bbr、udp_relay_mode=native、alpn=h3、sni、insecure/allowInsecure/allow_insecure 三写同值，名 tu5-{hostname}。适用 v2rayN、Throne、Shadowrocket。
- [ ] AnyTLS（resan → an.txt）：anytls 链接，密码=uuid，参数 sni、allowInsecure、insecure，名 anytls-{hostname}。适用 v2rayN、Throne、Shadowrocket。

### 7.4 客户端配置生成 sb_client（第 1206–1500 行，本段内未完）

- [ ] 辅助判断：Hy2 有端口段时为 sing-box 客户端注入 server_ports 数组；sbnh 非 1.10 时才把 anytls-{hostname} 加入选择器与 Clash 列表、生成 AnyTLS 出站。
- [ ] sing-box 客户端 AnyTLS 出站字段：server/server_port/password、idle_session_check_interval=30s、idle_session_timeout=30s、min_idle_session=5、tls.enabled=true、insecure 按证书类型、server_name。
- [ ] Clash 客户端 AnyTLS 字段：type=anytls、server/port/password、client-fingerprint=chrome、udp=true、idle-session-check-interval=30、idle-session-timeout=30、sni、skip-cert-verify 按证书类型。
- [ ] sing-box 客户端完整模板 sball（至第 1500 行可见部分）：
  - log：level=info、timestamp=true；http_clients 单个 tag=rule-set-direct。
  - dns：fakeip 服务器（inet4 198.18.0.0/15、inet6 fc00::/18）；dns-cn 为 UDP 223.5.5.5:53；dns-proxy 为 HTTPS dns.google、domain_resolver=dns-cn、detour=proxy；规则 geosite-cn 走 dns-cn、A/AAAA 查询走 fakeip；final=dns-proxy、strategy=prefer_ipv4、cache_capacity=8192、optimistic 开启且 timeout=1h、timeout=10s、reverse_mapping=true。
  - inbounds：tun（tag=tun-in，address 172.19.0.1/30 与 fdfe:dcba:9876::1/126，auto_route 与 strict_route 均 true，mtu=1420）。
  - route：default_http_client=rule-set-direct、default_domain_resolver=dns-cn、auto_detect_interface=true；远程规则集 geosite-cn/geoip-cn（binary srs，经 jsdelivr 拉 MetaCubeX/meta-rules-dat）；规则依次为 tun 入站 DNS 劫持、clash_mode Global 走 proxy、私有 IP 直连、geosite-cn 直连、geoip-cn 直连、clash_mode Direct 直连、853 端口 tcp/udp reject；final=proxy。
  - experimental：cache_file 开启且 store_dns=true；clash_api external_controller=127.0.0.1:9090、external_ui=ui、default_mode=Rule。
  - outbounds（可见部分）：vless-{hostname}（server=不带括号 IP、flow=xtls-rprx-vision、tls server_name、utls chrome、reality public_key/short_id）；vmess-{hostname}（server=VMess 地址、security=auto、tls.enabled 随模式、insecure=false、utls chrome、ws transport 带 Host 头与 path）；hy2-{hostname}（可选 server_ports、password、tls server_name/insecure/alpn h3）；tuic5-{hostname}（uuid/password、congestion_control=bbr、udp_relay_mode=native、udp_over_stream=false、zero_rtt_handshake=false、heartbeat=10s、tls server_name/insecure/alpn h3，第 1500 行处截断）。
  - 第 1500 行之后（不在本段）：AnyTLS 出站拼装、proxy 选择器、direct 出站、Clash 配置全文、配置文件落盘路径与订阅输出，均须后续片段确认，不可臆测。

## 8. 交互汇总（本段全部提问与默认值）

| 环节 | 提问 | 默认（回车） | 其他选项 |
|---|---|---|---|
| openyn | 是否开放端口关闭防火墙 | 1 是，执行 | 2 否跳过；非法重问 |
| inssb | 内核版本 | 1 最新正式版 | 2（及任意非 1）=1.10.7 |
| inscertificate（已有 Acme） | 是否使用已有域名/IP 证书 | 1 否，用自签 | 2 是，用 Acme |
| inscertificate（无 Acme） | 是否申请 Acme 证书 | 1 否，用自签 | 2 是，跑 acme-yg |
| insport | 端口方式 | 1 自动随机 | 2 逐协议自定义 |
| 各协议端口（自定义） | 输入端口 | 随机 10000–65535 | 占用则重输 |
| ipuuid（双栈） | IPv4/IPv6 输出 | 1 IPv4 | 2 IPv6 |

## 9. 文件路径清单（本段读写）

- [ ] 内核与配置：/etc/s-box/sing-box、/etc/s-box/sb.json、/etc/s-box/sb10.json、/etc/s-box/sb11.json、/etc/s-box/public.key（读）。
- [ ] 证书：/etc/s-box/cert.pem、/etc/s-box/private.key；/root/ygkkkca/cert.crt、/root/ygkkkca/private.key、/root/ygkkkca/ca.log；~/.acme.sh/acme.sh（读列表）。
- [ ] 服务：/etc/systemd/system/sing-box.service 或 /etc/init.d/sing-box、/var/run/sing-box.pid。
- [ ] 结果与状态：/etc/s-box/server_ip.log、server_ipcl.log、vl_reality.txt、vm_ws.txt、vm_ws_tls.txt、vm_ws_argols.txt、vm_ws_argogd.txt、hy2.txt、tuic5.txt、an.txt、SHA256.txt；读 argo.log、sbargoym.log、cfymjx.txt、cfvmadd_local.txt、cfvmadd_argo.txt。
- [ ] 系统改动：当前目录 sbyg_update、/root/tun.sh、/etc/crontab、/etc/resolv.conf（纯 IPv6 时）、/etc/yum.repos.d/（CentOS 8 时）。
- [ ] 本段未设置任何结果文件权限（含 UUID/链接的 txt 按默认 umask 落盘），对照实现时应明确权限策略。

## 10. 对照实现时须决策的差异/风险点（本段观察）

- [ ] 无完整性校验：内核包与远程 acme 脚本均直接下载执行，无 checksum/签名；sbox 若做校验属增强而非 1:1。
- [ ] 破坏性默认：关防火墙为默认选项且清空 iptables 规则；纯 IPv6 覆写 resolv.conf；CentOS 8 换源。是否保留默认须产品决策。
- [ ] 校验缺失：自定义端口不验数字/范围；内核版本选择非 1 即旧版；Acme 成功判断逻辑有误判；VMess CDN 端口可能与他协议撞端口。
- [ ] 统一凭据：五协议共用同一 UUID 作 uuid/密码，VMess path 由 UUID 派生；泄露一处全协议受影响。
- [ ] 自签默认：默认自签 bing 证书 + 客户端 insecure/pinSHA256；Hy2 链接 insecure 写死 0 且 Acme 模式 pinSHA256 取值存疑。
- [ ] 服务以 root 运行、工作目录 /root；启动前不做配置检查，start 后又 restart。
- [ ] 强耦合：节点结果按 inbounds 下标读取；sb10/sb11 双份配置全量生成再拷贝一份；占位符 yg_kkk 规则供后段分流改写。
- [ ] 待后段补齐：主菜单与安装编排顺序、Reality 密钥/short_id 生成、WARP 注册（pvk/res）、Argo/CDN 优选/端口跳跃的设置入口（菜单 3-8-x）、分流规则改写、更新/卸载/服务启停菜单、客户端配置落盘与订阅。

---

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

---

# sb.sh 复刻清单（第 3 部分：第 3100–4468 行）

> 范围：本地 IP 订阅、CDN 优选、GitLab 订阅、WARP-WireGuard 账户、三通道域名分流、启停、更新脚本/内核、卸载、日志、BBR、ACME、Warp 解锁、WARP-plus-Socks5/Psiphon、节点刷新、状态显示与主菜单 16 项。
> 说明：第 3100 行起于订阅路径密码函数的尾部（该函数前半段在上一部分），本文只记录本段可见行为，不推测其默认值输入逻辑。文中行号为原文件行号；固定行号 `sed` 是原实现的关键耦合点，复刻时须逐项核对。

## 1. 本地 IP 订阅链接（约 3100–3172 行）

子菜单：`1 重置安装` / `2 更换路径密码` / `3 更换端口` / `4 卸载` / `0（及其他输入）返回上层（changeserv）`。

- [] 更换路径密码：删除旧目录 `/root/websbox/<旧token>`，新 token 写入 `/etc/s-box/subtoken.log` 并回显。
- [] 更换端口：提示输入未占用端口，回车默认 `shuf -i 10000-65535 -n 1` 随机端口（**不做占用检测**）；写入 `/etc/s-box/subport.log` 并回显。自定义值不校验格式。
- [] 选项 1 依次执行设 token + 设端口；选项 2/3 只改单项，随后统一走下面的重装流程。
- [] 重装流程：按进程名匹配杀掉旧 `websbox` httpd（SIGTERM）→ 建目录 `/root/websbox/<token>/` → 在其中建三个软链指向 `/etc/s-box/clmi.yaml`、`sbox.json`、`jhsub.txt`（同名文件）→ 后台启动静态 httpd 监听订阅端口、根目录 `/root/websbox`（Alpine 用 `busybox-extras httpd`，其余 `busybox httpd`）→ 等 5 秒。
- [] 开机自启：Alpine 写 `/etc/local.d/alpinesub.start`（sleep 10 后同命令启动）并 `rc-update add local default`；其余系统往 crontab 写 `@reboot sleep 10 && …busybox httpd…`（先删旧 `websbox` 行，端口在开机时从 `subport.log` 读取）。
- [] 收尾：静默刷新节点（`sbshare`）→ 提示「本地IP订阅链接已更新完成」→ 等 3 秒 → 重新进入主菜单 `sb`。
- [] 卸载（选项 4）：杀 httpd、删 crontab 中 `websbox` 行、删 `/root/websbox` 与 `/etc/local.d/alpinesub.start`，提示后等 3 秒**直接退出脚本**（不回菜单）。注意：不删除 `subtoken.log`/`subport.log`。
- [] 订阅 URL 形态（见状态显示）：`http://<server_ip>:<port>/<token>/clmi.yaml|sbox.json|jhsub.txt`，明文 HTTP，仅靠 token 路径保密。

## 2. Vmess CDN 优选地址（vmesscfadd，3174–3214 行）

- [] 入口先展示推荐优选域名清单：`cloudflare-ech.com`、`www.visa.com.sg`、`www.wto.org`、`www.shopify.com`、`yg1.ygkkk.dpdns.org`（1 可换 1–13），并提示恢复默认法：选项 1 填 VPS IP 或解析域名、选项 2 填 `www.bing.com` 或解析域名。
- [] 选项 1 自定义主协议 `Vmess-ws(tls)` 优选：提醒 VPS IP 须已解析到 CF 域名；若 `/etc/s-box/cfymjx.txt` 不存在，先提示输入客户端 host/sni 域名（IP 解析到 CF 的域名）并存入该文件；再提示输入优选 IP/域名存入 `/etc/s-box/cfvmadd_local.txt`；静默 `sbshare`；提示「设置成功，选择主菜单9进行节点配置更新」；回到本子菜单（循环）。
- [] 选项 2 重置 host/sni：删 `/etc/s-box/cfymjx.txt`，静默 `sbshare`，提示可选项 1 重设，循环。注意：不清除 `cfvmadd_local.txt`。
- [] 选项 3 自定义 Argo 节点优选：输入优选 IP/域名存入 `/etc/s-box/cfvmadd_argo.txt`，静默 `sbshare`，同上提示，循环。
- [] 选项 0/其他：返回上层 `changeserv`。所有输入无校验，空输入会写入空文件。

## 3. GitLab 私有订阅（gitlabsub / gitlabsubgo / clsbshow，3216–3321 行）

- [] 入口提示前提：GitLab 已建项目、已开启推送、已获取访问令牌。菜单仅 `1 重置/设置`、`0/其他 返回 changeserv`。
- [] 依次提示输入：登录邮箱、访问令牌、用户名、项目名、新建分支名（回车跳过）。提示多台 VPS 可共用令牌与项目、靠多分支区分，首台建议回车。
- [] 分支逻辑：回车 → 使用 `main` 分支，删除 `/etc/s-box/gitlab_ml_ml`；填分支名 → 推送目标为 `main:<分支>`、订阅 `ref=<分支>`，把 `:<分支>` 写入 `/etc/s-box/gitlab_ml_ml`。
- [] 令牌明文存 `/etc/s-box/gitlabtoken.txt`。在 `/etc/s-box` 内删旧 `.git` 后 `git init`，只纳入 `sbox.json clmi.yaml jhsub.txt` 三文件；`git config --global` 写邮箱/用户名；以时间戳为信息提交；默认分支为 master 时改名为 main；远程地址为带令牌的 `https://<token>@gitlab.com/<用户名>/<项目>.git`。
- [] 生成 `/etc/s-box/gitpush.sh`（expect 脚本）：spawn `git push -f origin main[:分支]`，等待含令牌的 Password 提示后自动送入令牌；置可执行并立即运行一次（强推）。
- [] 生成三条 API raw 订阅链接（含 `private_token` 查询参数，`ref` 为分支）分别存 `/etc/s-box/sing_box_gitlab.txt`、`clash_meta_gitlab.txt`、`jh_sub_gitlab.txt`，随后展示（见下）。若 `.git` 不存在则提示设置失败。
- [] 展示（clsbshow）：依次输出 Sing-box 订阅链接 + 二维码（qrencode ANSIUTF8）、Mihomo 订阅链接 + 二维码、聚合订阅链接（无二维码），末尾提示可在网页打开链接自检。
- [] 增量推送（gitlabsubgo）：若 `/etc/s-box/.git` 存在，读回分支后缀，先 `git rm --cached` 三文件并提交，再重新 add 并提交，然后运行 `gitpush.sh` 强推，最后展示链接/二维码；不存在则提示「未设置Gitlab订阅链接」。

## 4. 节点刷新与聚合（sbshare / clash_sb_share，3947–4012 行，主菜单 9）

- [] `sbshare`：先删旧的各协议链接文件（`vl_reality`、`vm_ws_argols`、`vm_ws_argogd`、`vm_ws`、`vm_ws_tls`、`hy2`、`tuic5`、`an` 的.txt 及 `jhdy.txt`），依次重新生成 Reality、Vmess（含 Argo 临时/固定）、Hy2、Tuic 链接；AnyTLS 链接仅当内核非 1.10 时生成。
- [] 聚合顺序固定：vl_reality → vm_ws_argols → vm_ws_argogd → vm_ws → vm_ws_tls → hy2 → tuic5 → an，拼接为 `jhdy.txt` 后整体写入 `/etc/s-box/jhsub.txt`，屏幕打印全部链接，最后调用 `sb_client` 生成客户端配置（`clmi.yaml`/`sbox.json`，实现不在本段）。
- [] 主菜单 9 子菜单：`1 刷新并查看各协议分享链接/二维码/聚合`（直接 `sbshare`）；`2 刷新并查看 Mihomo、SFA/SFI/SFW 配置与 GitLab 订阅`；`3 推送到 Telegram`（`tgnotice`，不在本段）；`0/其他 回主菜单`。进入前先做安装检查（`sbactive`）。
- [] 选项 2 顺序：静默 `sbshare` → 执行 `gitlabsubgo`（**查看即触发推送**并展示 GitLab 链接）→ 打印 `/etc/s-box/clmi.yaml` 全文 → 打印 `/etc/s-box/sbox.json` 全文，均标注文件路径。

## 5. WARP-WireGuard 账户（warpwg / changewg，3323–3422 行）

- [] 随机账户生成：本地用 openssl 生成 X25519 密钥对，向 Cloudflare 客户端注册接口 `api.cloudflareclient.com/v0a2158/reg` 发 POST（带 `CF-Client-Version: a-7.21-0721`、TLS 1.3、连接超时 3s/总超时 5s，body 为公钥 + 当前 UTC 时间 tos）。
- [] 从响应解析：私钥（本地生成）、分配的 IPv6 地址、由 `client_id` base64 解码出的 3 字节 `reserved` 数组；屏幕回显私钥/IPv6/reserved 三项。
- [] 注册失败（输出无私钥）时回退到源码内**硬编码的共享兜底账户**（固定私钥/IPv6/reserved）——复刻时须决定是否保留此行为（安全与可用性权衡），本文不抄录该密钥。
- [] 更换账户入口先展示当前值：从 `/etc/s-box/sb.json` 读取——1.10 内核取 wireguard outbound 的 `local_address[1]`、私钥、server/port，reserved 用固定行号 165 提取；非 1.10 取 endpoints 的 `address[1]`、私钥、`peers[0]` 地址/端口，reserved 用行号 142 提取。回显私钥、IPv6、reserved、对端 IP:端口。
- [] 选项 1 更换：先随机生成并展示一个新账户（**不自动应用**），再依次提示手动输入自定义私钥、IPv6、reserved（格式 `数字,数字,数字`，回车默认 `0,0,0`）。
- [] 写入方式：按固定行号替换**两份模板**——私钥 sb10 第 163 行 / sb11 第 132 行，IPv6 第 161 / 130 行，reserved 第 165 / 142 行；对端 IP/端口此处不可改。然后按当前内核系列把 `sb10.json` 或 `sb11.json` 复制为 `sb.json`，重启服务，提示「设置结束」（不回菜单）。输入无校验。
- [] 选项 0/其他：返回 `changeserv`。

## 6. 三通道域名分流（sbymfl / changefl / changef，3424–3774 行，主菜单 5）

### 6.1 模型与状态判定

- [] 三通道 × IPv4/IPv6 优先 = 6 条路由规则，对应 `sb.json` 的 `route.rules[1..6]`：① warp-wireguard-IPv4 ② warp-wireguard-IPv6 ③ warp-socks5-IPv4 ④ warp-socks5-IPv6 ⑤ VPS 本地 IPv4 ⑥ VPS 本地 IPv6。对所有协议统一生效。
- [] 每条规则含 `domain_suffix` 与 `geosite` 两个匹配列表；占位值 `yg_kkk` 表示未分流。状态文案：两者均为占位（或 geosite 为空）→「未分流」；否则「已分流：<后缀域名…> <geosite…>」。
- [] socks5 通道可用性探测：端口从 `/etc/s-box/sbwpph.log` 第 3 字段解析，缺省 `40000`；用 socks5 与 socks5h 两种方式各 curl `icanhazip.com`（3 秒超时），两者皆空 → 标注「Socks5-IPV4/IPV6未启动，黑名单模式」，否则「IPV4可用 / IPV6自测」。
- [] 本地通道标注随双栈情况变化：无 IPv4 →「无本地IPV4，黑名单模式」+ 显示当前 IPv6；双栈 → 两边都显示当前 IP；仅 IPv4 → IPv6 侧标注黑名单模式。
- [] 入口说明文案要点：双栈为优先模式；warp-wireguard 默认开启（选项 1/2）；socks5 需另装 Warp 官方客户端或 WARP-plus-Socks5（选项 3/4）；本地出站为选项 5/6；geosite 方式仅 1.10 内核支持。
- [] 注意事项文案：后缀方式只填域名（空格分隔，如 `google.com googleapis.com`，精确站点填完整子域）；geosite 填规则名（如 `netflix`、`disney`、`openai`、`geolocation-!cn`）；同一域名/geosite 不可重复分流；通道无网络时该分流即黑名单（屏蔽访问）。

### 6.2 设置交互

- [] 菜单列 1–6（每项附当前状态）+ `0 返回主菜单`（其他输入同样回主菜单）。非 1.10 内核时选项 1、4、5、6 状态位直接显示「暂不支持」——注意与入口文案「仅支持 2、3、5、6」自相矛盾，实际行为以此处为准：非 1.10 只有 2、3 可用。
- [] 每项二级选择：`1 后缀域名方式` / `2 geosite 方式` / `3（及其他）返回分流菜单`。输入空格分隔列表，回车 = 清空该通道该方式（写回占位 `yg_kkk`）。输入被转成带引号逗号分隔后**整行替换**固定行号，重启服务，回到分流菜单循环。
- [] 行号映射（后缀 / geosite；未注明者同时写 `sb.json` 与 `sb10.json`）：
- ① wg-IPv4：184 / 187（仅 1.10；非 1.10 选此项提示切换 1.10 内核并**退出脚本**）
- ② wg-IPv6：后缀写 sb10 第 193 行、sb11 第 184 与 196 行，再按内核系列复制模板为 `sb.json`；geosite 196（仅 1.10，非 1.10 提示后退出）
- ③ socks5-IPv4：后缀写 sb10 第 202 行、sb11 第 177 与 190 行，再复制模板；geosite 205（仅 1.10）
- ④ socks5-IPv6：211 / 214（仅 1.10，非 1.10 退出）
- ⑤ 本地 IPv4：220 / 223（仅 1.10，非 1.10 退出）
- ⑥ 本地 IPv6：229 / 232（仅 1.10，非 1.10 退出）
- [] 无输入校验与转义（域名含特殊字符会破坏 sed/JSON）；改完不做配置检查直接重启。

## 7. 启停与重启（restartsb / stclre / sbactive / cronsb，3776–3823、3941–3945 行，主菜单 6）

- [] 统一重启：Alpine `rc-service sing-box restart`；其余依次 `systemctl enable` + `start` + `restart sing-box`（三连）。
- [] 主菜单 6：无 `/etc/s-box/sb.json` 时报错「未正常安装Sing-box」并退出。选项 `1 重启`（重启后做安装检查、提示、等 3 秒回主菜单）；`2 关闭`（Alpine 仅 `rc-service stop`；systemd 为 `stop` + `disable`，提示后等 3 秒回主菜单）；其他输入循环重问。无单独「启动」选项，靠重启代行。
- [] 安装检查 `sbactive`：仅判断 `sb.json` 是否存在，不存在则提示未正常启动、建议选 10 看日志，并退出脚本。多处入口（分流、更新内核、菜单 9、WARP-plus）先调用它。
- [] `cronsb` 当前只调用清理函数（每日凌晨重启的 crontab 逻辑已被注释掉）；清理 `uncronsb` 删除 crontab 中含 `sbwpph`、`url http`、`websbox` 的行——即同时撤销订阅与 socks5 的开机自启，卸载时调用。

## 8. 更新脚本与内核（lnsb / upsbyg / lapre / upsbcroe，3825–3901 行，主菜单 7、8）

### 8.1 更新脚本（菜单 7）

- [] 前置：`/usr/bin/sb` 不存在则报错退出。删除旧 `/usr/bin/sb` 后从 GitHub raw（`yonggekkk/sing-box-yg/main/sb.sh`）下载覆盖（`curl -L -# --retry 2 --insecure`），置可执行。
- [] 拉取远程 `version` 文件首行（「更新内容」之前的部分）写入 `/etc/s-box/v`；提示升级成功，等 5 秒回主菜单。无校验和、无备份，下载失败会留下缺失/残缺的 `sb`。

### 8.2 版本探测（lapre，主菜单与菜单 8 共用）

- [] 优先请求 jsDelivr 数据 API（`data.jsdelivr.com/v1/package/gh/SagerNet/sing-box`，3 秒超时），解析首个正式版与首个预发布版；失败则抓 GitHub releases 页面正则提取。已安装版本由 `/etc/s-box/sing-box version` 输出解析。

### 8.3 更新/切换内核（菜单 8）

- [] 菜单：`1 最新正式版` / `2 最新测试版`（均标注版本号，已安装的那类加「已安装」标记，判断依据：已安装版本号为纯数字点分 = 正式版）/ `3 指定版本` / `0（及其他）回主菜单`。
- [] 选项 1/2 再次实时抓取 GitHub（latest 跳转页 / releases 列表）确定目标版本；选项 3 提示手动输入，并给出格式说明（正式版 `x.y.z`，如 1.10.7，并注明 1.10 支持 geosite、以上不支持；测试版如 `1.13.0-alpha.1`），要求 1.10 系以上。
- [] 下载 `github.com/SagerNet/sing-box/releases/download/v<版本>/sing-box-<版本>-linux-<cpu>.tar.gz` 到 `/etc/s-box/sing-box.tar.gz`（`--retry 2`），解压后把二进制移到 `/etc/s-box/sing-box`，删压缩包与解压目录，`chown root:root` + 置可执行。
- [] 按新内核主次版本选模板（1.10 → `sb10.json`，否则 `sb11.json`）复制为 `sb.json`——即分流/WARP/socks5 端口等设置随模板保留——重启服务并静默 `sbshare`，回显新版本号，等 3 秒回主菜单。
- [] 失败处理：下载包不存在/二进制缺失/版本号为空均报错并回到菜单 8 重选。无校验和、无旧内核备份与回滚。

## 9. 卸载（unins，3903–3929 行，主菜单 2）

- [] **无确认提示**，选中即执行。停用并注销 `sing-box` 与 `argo` 两服务：Alpine `rc-service stop` + `rc-update del` 并删 `/etc/init.d/{sing-box,argo}`；systemd `stop` + `disable` 并删 `/etc/systemd/system/{sing-box,argo}.service`（不做 daemon-reload）。
- [] 杀残留进程：连到 Vmess 本地端口的 cloudflared、`sbwpph`、`websbox` httpd。
- [] 删除文件：`/etc/s-box` 整个目录、相对路径 `sbyg_update`、`/usr/bin/sb`、`/root/geoip.db`、`/root/geosite.db`、`/root/warpapi`、`/root/warpip`、`/root/websbox`，及 Alpine 三个自启脚本 `alpineargo.start`/`alpinesub.start`/`alpinews5.start`。
- [] 清 crontab（同 7 节清理函数）；`iptables -t nat -F PREROUTING` **清空全部 NAT PREROUTING 规则**（含多端口跳跃转发），并尝试持久化保存（netfilter-persistent / service iptables save）。
- [] 结束提示卸载完成并给出重装一行命令。不清理：Warp 官方客户端、ACME 证书、busybox、git 全局配置、BBR 内核参数。

## 10. 日志、BBR、ACME、Warp 解锁（sblog / bbr / acme / cfwarp，3931–4030 行，主菜单 10–13）

- [] 日志（10）：先提示 Ctrl+C 退出；Alpine 直接提示暂不支持；其余 `journalctl -u sing-box.service -o cat -f` 实时跟随。
- [] BBR（11，菜单名「一键原版BBR+FQ加速」）：虚拟化为 lxc/openvz 时提示不支持、等 2 秒退出；否则提示任意键开启/Ctrl+C 退出，远程执行 teddysun/across 的 `bbr.sh`（`bash <(curl -Ls …)`）。
- [] ACME（12，管理域名/IP 证书）：整体转交远程脚本 `yonggekkk/acme-yg/main/acme.sh` 执行，本段无本地逻辑（GitLab 镜像地址为注释备选）。
- [] Warp 解锁（13，查看 Netflix/ChatGPT 解锁）：整体转交远程脚本 `yonggekkk/warp-yg/main/CFwarp.sh` 执行，本段无本地逻辑（同上有注释备选镜像）。

## 11. WARP-plus-Socks5 / Psiphon（inssbwpph，4147–4285 行，主菜单 14）

- [] 入口先 `sbactive` 检查。子菜单：`1 重置启用本地 Warp 代理` / `2 重置启用多地区 Psiphon 代理` / `3 停止` / `0（及其他）回主菜单`。
- [] 公共准备（选项 1/2）：若 `/etc/s-box/sbwpph` 二进制不存在，按架构下载（aarch64→`sbwpph_arm64`，x86_64→`sbwpph_amd64`，源为本项目 GitHub raw，`--insecure --retry 2`）并置可执行；杀已有 `sbwpph` 进程；探测本机 IP：有 IPv4 用 `-4`，无 IPv4 提示确保装过 WARP-IPv4 并改用 `-6`。
- [] 端口：提示输入，回车默认 `40000`；用 `ss` 检查 TCP+UDP 占用，被占用则循环要求重输（默认与自定义都查）。
- [] 同步配置：把 `sb.json` 中 socks outbound 的旧端口替换为新端口，写入模板（sb10 第 127 行 / sb11 第 165 行），按内核系列复制为 `sb.json` 并重启 sing-box（在代理进程启动之前）。
- [] 选项 1 本地 Warp：后台启动 `sbwpph -b 127.0.0.1:<port> -<4|6> --endpoint 162.159.192.1:2408`（nohup，输出丢弃），等 20 秒申请 IP，用 socks5/socks5h 各 curl `icanhazip.com` 验证；皆失败 → 提示失败、执行停止清理并退出脚本；成功 → 把完整启动命令写入 `/etc/s-box/sbwpph.log`（兼作状态文件），设置开机自启，提示可做 socks5 分流。
- [] 选项 2 Psiphon：先列 32 个可选国家/地区及代码（AT AU BE BG CA CH CZ DE DK EE ES FI FR GB HR HU IE IN IT JP LT LV NL NO PL PT RO RS SE SG SK US），提示输入两位大写代码；启动命令多加 `--cfon --country <代码>`，其余等待/验证/落盘/自启同选项 1，失败提示换国家。
- [] 开机自启：Alpine 写 `/etc/local.d/alpinews5.start`（sleep 10 后 `nohup $(cat /etc/s-box/sbwpph.log)`）并启用 local 服务；其余写 crontab `@reboot sleep 10 && …nohup $(cat …/sbwpph.log) &`（先删旧 `sbwpph` 行）。
- [] 选项 3 停止（亦为失败清理）：杀 `sbwpph` 进程、删 `sbwpph.log`、删 crontab 中 `sbwpph` 行、删 `alpinews5.start`，提示已停止。二进制与 `sb.json` 中的 socks 端口保留。
- [] 状态文件约定：`sbwpph.log` 第 3 字段为监听地址:端口、第 6 字段为国家代码、含 `country` 字样即 Psiphon 模式——分流探测与状态显示都依赖此格式。

## 12. 状态显示（showprotocol，4031–4145 行；主菜单状态区 4343–4448 行）

### 12.1 节点与分流状态（已安装时在主菜单底部展示）

- [] 先取各协议端口与分流状态（6.1 的判定）。证书形态判定：Hy2/Tuic/AnyTLS 看对应 inbound 的 `tls.key_path` 是否为 `/etc/s-box/private.key`，是为「自签证书」，否则「域名证书」。
- [] Vmess 行：inbound[1] 的 `tls.enabled` 为 false 时协议名显示 `Vmess-ws`、证书「TLS关闭」，并按是否存在 cloudflared 进程（`cloudflared … run` 或连本地 Vmess 端口）判定 Argo 已开启/未开启；为 true 时显示 `Vmess-ws-tls`、「TLS开启」、Argo「不支持开启」。
- [] 逐行输出：Vless-reality（端口 + Reality 伪装域名 server_name）；Vmess-ws(-tls)（端口/证书/Argo 状态）；Hysteria-2（端口/证书/转发多端口范围）；Tuic-v5（同前）；Anytls（端口/证书，仅非 1.10 内核显示）。
- [] 本地订阅地址：`subport.log` 非空且有进程监听该端口时，输出三条 `http://<server_ip.log 内容>:<port>/<token>/clmi.yaml|sbox.json|jhsub.txt`。
- [] Argo 域名：已开启时，临时隧道显示从 `/etc/s-box/argo.log` 提取的 trycloudflare 域名（第 2 处匹配），固定隧道显示 `/etc/s-box/sbargoym.log` 内容。
- [] WARP-plus 状态：有 `sbwpph` 进程 →「已启动」+ 模式（log 含 country 为「多地区Psiphon代理模式 (端口/国家中文名)」，国家代码映射同 11 节 32 国；否则「本地Warp代理模式 (端口)」）；无进程 →「未启动」。
- [] 分流汇总：1.10 内核考察 6 条、非 1.10 只考察 wg-IPv6/socks5-IPv4/本地 IPv4/本地 IPv6 四条；只打印已分流的行（文案含「未」的行跳过），全部未分流时打印「未设置域名分流」。

### 12.2 主菜单顶部状态区

- [] 脚本版本：本地版本读 `/etc/s-box/v`，最新版实时拉远程 `version` 文件首行。相同 →「当前 Sing-box-yg 脚本最新版：X (已安装)」；不同 → 显示当前版、最新版（提示选 7 更新）并**全文打印远程 version 文件**（更新说明）；无本地版本文件 → 显示最新版并提示未安装、先选 1。
- [] 内核版本（数据来自 lapre）：已装 `sb.json` 时按正式/测试分类与最新版比对，分别给出「已安装最新版 / 检测到新版（选 8 更新）/ 另一通道可切换」的组合文案；未装时只显示最新正式版与测试版号。
- [] VPS 状态一行：系统、内核版本、处理器架构、虚拟化类型、BBR 算法（均为脚本前段探测的变量）。
- [] 本地 IP：IPv4/IPv6 地址，缺失时分别提示「地址丢失，请切换至 IPV6/IPV4 或者重装」；出口为 WARP 时加标记（IPv6 以 `2a09` 开头或 IPv4 以 `104.28` 开头判定）；服务器地区取 IPv4 归属地，无 IPv4 时取 IPv6 的。
- [] 代理 IP 优先级（仅 1.10 内核显示）：读 `outbounds[0].domain_strategy`，映射 prefer_ipv6/prefer_ipv4/ipv4_only/ipv6_only 为「IPV6优先/ IPV4优先/仅IPV4/仅IPV6出站」并附对应 IP。
- [] 服务状态：Alpine 以 `rc-service sing-box status` 含 started、其余以 `systemctl is-active` 为 active，且 `sb.json` 存在 →「运行中」；有 `sb.json` 但未运行 →「未启动，选择10查看日志并反馈，建议切换正式版内核或卸载重装」；无 `sb.json` →「未安装」。随后若已安装再接 12.1 的节点状态。
- [] 注意：每次渲染主菜单都会发起多次网络请求（远程 version、内核版本探测、本机 IP/归属地探测），离线时状态区会降级或变慢。

## 13. 主菜单 16 项（4302–4468 行）

- [] 顶部：清屏 → ASCII 横幅 → 作者 GitHub/Blogger/YouTube → 一行协议总述「Vless-reality-vision、Vmess-ws(tls)+Argo、Hy2、Tuic、Anytls 五协议共存脚本」→「脚本快捷方式：sb」。
- [] 菜单分组与分发（输入 0–16；0 或任何非法输入直接退出）：

| 项 | 文案 | 动作 |
|---|---|---|
| 1 | 一键安装 Sing-box | `instsllsingbox`（函数名即此拼写，不在本段） |
| 2 | 删除卸载 Sing-box | 卸载（第 9 节） |
| 3 | 变更配置 | `changeserv`（不在本段；订阅/CDN/WARP 更换为其子项） |
| 4 | 更改主端口/添加多端口跳跃复用 | `changeport`（不在本段） |
| 5 | 三通道域名分流 | 第 6 节 |
| 6 | 关闭/重启 Sing-box | 第 7 节 |
| 7 | 更新 Sing-box-yg 脚本 | 8.1 节 |
| 8 | 更新/切换/指定 Sing-box 内核版本 | 8.3 节 |
| 9 | 刷新并查看节点 | 第 4 节 |
| 10 | 查看 Sing-box 运行日志 | 第 10 节 |
| 11 | 一键原版BBR+FQ加速 | 第 10 节 |
| 12 | 管理 Acme 申请域名IP证书 | 第 10 节（远程脚本） |
| 13 | 管理 Warp 查看Netflix/ChatGPT解锁情况 | 第 10 节（远程脚本） |
| 14 | 添加 WARP-plus-Socks5 代理模式 | 第 11 节 |
| 15 | 更换IP刷新本地IP、调整IPV4/IPV6配置输出 | 删 `cfvmadd_local.txt` 后 `wgcfgo`（不在本段）再 `sbshare`；不删 Argo 优选 |
| 16 | Sing-box-yg脚本使用说明书 | 打印 YouTube 频道/教程播放列表/博客/项目地址及 ArgoSBX 推广链接 |
| 0 | 退出脚本 | 退出（非法输入同） |

- [] 菜单与状态区的相对顺序：菜单在上、脚本/内核版本状态居中、VPS 与服务状态在下、节点状态最后，然后才出现输入提示。

## 14. 本段涉及的路径速查

- [] 配置与状态：`/etc/s-box/{sb.json,sb10.json,sb11.json,clmi.yaml,sbox.json,jhsub.txt,v}`、订阅 `subtoken.log`/`subport.log`/`server_ip.log`、CDN `cfymjx.txt`/`cfvmadd_local.txt`/`cfvmadd_argo.txt`、GitLab `gitlabtoken.txt`/`gitlab_ml_ml`/`gitpush.sh`/`sing_box_gitlab.txt`/`clash_meta_gitlab.txt`/`jh_sub_gitlab.txt`/`.git`、Argo `argo.log`/`sbargoym.log`、socks5 `sbwpph`/`sbwpph.log`、内核二进制 `/etc/s-box/sing-box`。
- [] 系统侧：`/usr/bin/sb`、`/root/websbox/<token>/`、`/etc/local.d/{alpinesub,alpinews5,alpineargo}.start`、crontab（`websbox`/`sbwpph`/`url http` 行）、`/etc/init.d/{sing-box,argo}` 或 `/etc/systemd/system/{sing-box,argo}.service`、`/root/{geoip,geosite}.db`、`/root/warpapi`、`/root/warpip`。
- [] 远程依赖：GitHub raw 的 `sb.sh`/`version`/`sbwpph_<arch>`、acme-yg、warp-yg、teddysun bbr.sh、SagerNet sing-box releases、jsDelivr 版本 API、Cloudflare 客户端注册 API、gitlab.com、icanhazip.com。
