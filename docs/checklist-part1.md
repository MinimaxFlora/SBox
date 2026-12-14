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
