# 233boy/sing-box 全功能逻辑研究清单

> 研究对象：`233boy/sing-box`，克隆至 `/tmp/233boy-sing-box`，HEAD `6082f1b`（fix cert err），脚本版本 `v1.20`（`sing-box.sh`）。
> 方法：只读源码（`install.sh` 461 行、`src/*.sh` 合计约 2538 行，其中 `src/core.sh` 1839 行），未执行参考代码。
> 设计理念（README）：高效率、超快速、极易用；以**多配置同时运行**为核心，优化添加/更改/查看/删除四项常用操作，快捷参数优先，菜单为辅。

---

## 1. 仓库结构与入口

| 文件 | 作用 |
|---|---|
| `install.sh` | 一键安装器（独立自包含，不依赖仓库其他文件即可远程执行） |
| `sing-box.sh` | 管理入口，3 行有效代码：记录参数、设版本 `v1.20`、source `/etc/sing-box/sh/src/init.sh` |
| `src/init.sh` | 全局变量/路径/架构/服务状态探测，最后 `load core.sh; main $args`；无参数时 `args=main` 进主菜单 |
| `src/core.sh` | 全部核心逻辑：协议表、菜单、add/change/del/info/url/qr/update/uninstall/manage/main 分发 |
| `src/caddy.sh` | 生成 Caddyfile 与每域名站点配置（自动 TLS 的载体） |
| `src/download.sh` | core/脚本/Caddy 的最新版查询与下载更新 |
| `src/systemd.sh` | systemd 与 OpenRC 两套服务文件生成（文件名虽叫 systemd，实际双支持） |
| `src/dns.sh` / `src/log.sh` / `src/bbr.sh` / `src/help.sh` / `src/import.sh` | DNS 设置、日志级别、BBR、帮助/关于、导入 xray/v2ray 配置 |
| `README.md` / `LICENSE`（GPL-3.0） | 介绍与帮助文本（注意：README 个别描述已过时，见 §12） |

模块按需 `load xxx.sh`（source），无常驻守护进程，脚本本身是无状态 CLI，状态全部落在配置文件里。

## 2. 安装流程（install.sh）

### 2.1 前置检查（任一不满足直接报错退出）
- 必须 root（`EUID=0`）。
- 包管理器：`apt-get` / `yum` / `zypper` / `apk` 之一（即 Ubuntu/Debian/CentOS 系/SUSE/Alpine）。
- init 系统：`systemctl` 或 `rc-service`（OpenRC）之一。
- 架构：仅 `amd64/x86_64 → amd64`、`*aarch64*/*armv8* → arm64`，其余报错（不支持 armv7、386 等）。
- 已安装检测：若 `/usr/local/bin/sing-box`、`bin/`、`sh/`、`conf/` 同时存在，拒绝重复安装，提示用 `sing-box reinstall`。

### 2.2 安装参数
| 参数 | 含义 |
|---|---|
| `-f, --core-file <path>` | 用本地 sing-box tar.gz 包安装（会先解包验证含 sing-box 二进制） |
| `-v, --core-version <ver>` | 指定核心版本，如 `-v v1.8.13`（自动补/去 `v` 前缀） |
| `-l, --local-install` | 脚本文件取自当前目录（校验 `./src/core.sh` 与 `./sing-box.sh` 存在），不下载脚本包 |
| `-p, --proxy <addr>` | 下载走代理（http/socks5，设置 `https_proxy`） |
| `-h, --help` | 帮助 |

`-f` 与 `-v` 不能同时用；未知参数报错并显示帮助。**全程无交互提问**（无菜单选协议、无域名/证书提问）。

### 2.3 执行顺序
1. 解析参数，清屏打印欢迎横幅。
2. 建临时目录；systemd 环境尝试 `timedatectl set-ntp true`（失败则标记，后续在 config.json 里启用 sing-box 内置 NTP，见 §7）。
3. **并行**：安装依赖包（`wget tar bash`；Alpine 额外 `gcompat jq` 并强制 apk 安装以替换 BusyBox）、下载核心、下载脚本包、下载 jq（系统无 jq 时）、获取服务器公网 IP。
   - 若系统原本没有 wget：先装依赖，再递归走下载分支（`check_status` 自调用）。
   - 依赖安装失败时自动 `update` 后重试一次（yum 先装 epel-release，zypper 先 refresh）。
4. 校验各下载产物存在；校验本地核心包可解包；校验 IP 获取成功，任一失败清理临时目录并退出。
5. 落盘：脚本解到 `/etc/sing-box/sh/`，核心解到 `/etc/sing-box/bin/`（`--strip-components 1`），jq 放 `/usr/bin/jq`（如为下载版）。
6. 写 `/root/.bashrc` 两条 alias（`sb`、`sing-box` 都指向 `/usr/local/bin/sing-box`），并建两个软链：`/usr/local/bin/sing-box` 与 `/usr/local/bin/sb` → `/etc/sing-box/sh/sing-box.sh`。注意：管理命令与核心同名 `sing-box`，核心本体在 `/etc/sing-box/bin/sing-box`，靠 `bin` 子命令透传（见 §10）。
7. 建日志目录、生成并 enable 服务（systemd/OpenRC），建 `conf/`。
8. **自动添加一个默认节点：`add hy2`**（Hysteria2，随机端口、密码=随机 UUID、自签证书，见 §5/§6），随即生成 `config.json`、重启服务并打印节点信息+分享链接。README 写的「一键添加 VLESS-REALITY (默认)」与当前代码不符，实际默认是 Hysteria2。
9. 清理临时目录退出。

### 2.4 核心版本逻辑
- 默认：查 GitHub API `SagerNet/sing-box` 的 `releases/latest` 取 `tag_name`（即**最新正式版**，无 beta 通道、无版本锁定、无最低版本检查），拼官方 release 资产名 `sing-box-<ver>-linux-<arch>.tar.gz` 下载。
- 自定义：`-v` 指定任意版本（不校验存在性，下载失败才报错）；`-f` 本地包完全离线。
- 脚本包：`233boy/sing-box` 的 `releases/latest/download/code.tar.gz`。
- jq：固定钉版 `jq-1.7.1` 官方二进制（仅系统缺 jq 时下载）。
- 下载统一 `wget --no-check-certificate -t 3 -c`（断点续传、重试 3 次），**无 checksum/签名校验**。
- 运行时版本探测：`init.sh` 每次启动执行核心 `version` 取首行第 3 段存 `is_core_ver`，供 AnyTLS 版本门槛、DNS 格式分支、更新比对使用。

## 3. 主菜单与命令分发

### 3.1 无参数主菜单（`sing-box` 或 `sb`）
顶部显示脚本版本、核心版本与运行状态（pgrep 探测，running 绿色 / stopped 红底）、TG 群组链接；然后数字菜单（回车直接退出）：

1. 添加配置 → 选协议列表（§4）→ 按协议追问最少字段（§4.2）
2. 更改配置 → 选配置文件 → 选可改项（按协议动态生成，§8.2）
3. 查看配置 → 选配置文件 → 打印详情+URL
4. 删除配置 → 选配置文件 → 回车确认（菜单路径才有确认，CLI 删除无确认）
5. 运行管理 → 启动/停止/重启（仅 sing-box 本体，菜单里不能管 Caddy）
6. 更新 → 更新 sing-box / 更新脚本 /（有 Caddy 时）更新 Caddy
7. 卸载
8. 帮助
9. 其他 → 启用 BBR / 查看日志 / 测试运行 / 重装脚本 / 设置 DNS
10. 关于 → 网站/TG/GitHub/Twitter/核心官网链接

菜单用 bash `select` 渲染单列列表，输入序号；非法输入循环重问。

### 3.2 CLI 快捷参数（核心卖点，`main()` 分发）
- 基本：`v|version`、`ip`（公网 IP）、`pbk`（=核心 `generate reality-keypair`）、`get-port`（随机可用端口）、`ss2022`（生成 SS2022 密码）。
- 一般：`a|add [协议] [参数...|auto]`、`c|change [名] [项] [参数|auto]`、`d|del [名]`、`i|info [名]`、`qr [名]`、`url [名]`、`log [级别]`。
- 更改项可直接作一级命令：`full/id/host/port/path/passwd/key/method/sni/new/web [名] [...]`（分发器先试探是否为更改类型，是则转 `change`）。
- 进阶：`dns [...]`、`dd|ddel [名...]`（批量删）、`fix [名]`、`fix-all`、`fix-caddyfile`、`fix-config.json`、`in|import`。
- 管理：`un|uninstall`、`u|update [core|sh|caddy] [版本]`、`U|update.sh`（只更新脚本）、`s|status`、`start|stop|restart [caddy]`、`t|test`、`reinstall`。
- 测试：`debug [名]`（打印解析出的字段，附脱敏提醒）、`gen [...]`（同 add 但只打印 JSON 不落盘）、`no-auto-tls [...]`（同 add 但禁用 Caddy 自动 TLS，仅 `*-TLS` 协议可用）。
- 其他：`bbr`、`bin [...]`（透传核心命令）、`check/completion/format/generate/geoip/geosite/merge/rule-set/run/tools` 直接透传给核心二进制、`h|help [--help]`（`help api|x25519|tls|run|uuid|version` 透传核心帮助）。

配置文件名参数支持**模糊匹配**：按子串（大小写不敏感）grep `conf/*.json`，只命中一个自动选中，多个弹列表选（最多显示 233 个），零个报错。所以 `sing-box info hy2`、`sing-box del reality` 这类写法成立。

## 4. 协议列表与添加流程

### 4.1 协议清单（菜单 `protocol_list` 共 21 项 + 1 个隐藏）
TUIC、Trojan、Hysteria2、VMess-WS、VMess-TCP、VMess-HTTP、VMess-QUIC、Shadowsocks、VMess-H2-TLS、VMess-WS-TLS、VLESS-H2-TLS、VLESS-WS-TLS、Trojan-H2-TLS、Trojan-WS-TLS、VMess-HTTPUpgrade-TLS、VLESS-HTTPUpgrade-TLS、Trojan-HTTPUpgrade-TLS、VLESS-REALITY、VLESS-HTTP2-REALITY、AnyTLS、Socks；隐藏协议 Direct（dokodemo-door 式端口转发，菜单注释掉，但 `add door|direct` 与 import 可达）。

**没有**：NaiveProxy、Snell、VMess/VLESS gRPC、mKCP、WireGuard 入站、ShadowTLS、Hysteria v1、多用户、订阅生成。

快捷别名：`ws/tcp/quic/http`→VMess 对应传输；`wss/h2/hu`→VMess-WS/H2/HTTPUpgrade-TLS；`vws/vh2/vhu`→VLESS 版；`tws/th2/thu`→Trojan 版；`r/reality`、`rh2`（HTTP2-REALITY）、`ss`、`hy/hy2/hysteria*`、`tuic`、`trojan`、`anytls`、`socks`、`door/direct`；也可写协议全名（大小写不敏感）。

### 4.2 每协议添加参数与默认值
通用自动值：端口=随机可用端口（445–65535，查 netstat/ss 占用，最多试 233 次）；UUID=`/proc/sys/kernel/random/uuid`；路径=`/<uuid>`；密码默认=UUID（见下）；位置参数传 `auto` 等于留空自动生成；CLI 模式**除域名/转发目标外不提问**，参数校验失败直接报错并给出正确用法提示。

| 协议 | CLI 参数顺序 | 菜单追问 | 默认/固定参数 |
|---|---|---|---|
| TUIC | `[port] [uuid]` | 端口 | password=uuid；`congestion_control=bbr`；自签 TLS，ALPN h3 |
| Trojan | `[port] [password]` | 端口 | password=uuid；自签 TLS（无 ALPN） |
| Hysteria2 | `[port] [password]` | 端口 | password=uuid；自签 TLS，ALPN h3；无带宽/混淆/端口跳跃设置 |
| AnyTLS | `[port] [password] [domain]` | 端口（**菜单不问域名**，域名只能 CLI 第 4 参） | password=uuid；无域名=自签 TLS；有域名=sing-box 内置 ACME（§5.3）；核心 <1.12.0 拒绝添加 |
| Shadowsocks | `[port] [password] [method]` | 端口、加密方式（列表选）、密码 | method 默认从 3 种 SS2022 中随机（`2022-blake3-aes-128-gcm/aes-256-gcm/chacha20-poly1305`）；密码自动按 method 生成 base64 随机（128→16 字节、其余 32 字节）；菜单可选全部 7 种（含 aes-128/256-gcm、chacha20/xchacha20-ietf-poly1305）；手填密码若过不了 `sing-box check` 自动换成合规密码并警告 |
| VMess-TCP/WS/HTTP/QUIC | `[port] [uuid]` | 端口 | TCP 无传输层；HTTP 为 tcp+http 伪装头（type=http）；WS 无 path/host；QUIC 带自签 TLS+ALPN h3 |
| VMess/VLESS/Trojan × WS/H2/HTTPUpgrade-TLS（9 种） | `[host] [uuid或password] [/path]` | 域名（必填） | path=/uuid；入站只监听 127.0.0.1 随机内部端口，Caddy 反代对外 443（§5.2）；WS 带 `early_data_header_name=Sec-WebSocket-Protocol` |
| VLESS-REALITY | `[port] [uuid] [sni]` | 端口 | flow=`xtls-rprx-vision`；SNI 默认从 6 个大站域名随机（amazon/ebay/paypal/cloudflare 等）；handshake 指向 SNI:443；`short_id=[""]`；密钥对自动生成，公钥以 outbound tag 形式存回配置文件（§7）；分享链接指纹固定 chrome |
| VLESS-HTTP2-REALITY | `[port] [uuid] [sni]` | 端口 | 同上但 transport=http、无 flow |
| Socks | `[port] [username] [password]` | 端口、用户名、密码 | 默认 user=`233boy`、password=uuid |
| Direct（隐藏） | `[port] [remote_addr] [remote_port]` | 端口、目标地址、目标端口（CLI 缺参也追问） | `override_address/override_port` 转发 |

校验：端口 1–65535 且未被占用（gen 模式跳过占用检查）；UUID 格式正则；path 必须 `/xxx` 形式；method 必须在 7 种内；域名走 DNS 解析校验（§5.2）。

### 4.3 添加的统一流水线（`add()` → `create server` → `info()`）
1. 解析协议与位置参数 → 校验 → 补自动值。
2. `*-TLS` 协议：确保 Caddy 已装（首次自动装，§5.2）、问域名、验 DNS。
3. 生成单 inbound 的 JSON 文件写入 `conf/`（命名规则 §7），tag=文件名。
4. 后台重启 sing-box（`manage restart &`，异步不阻塞），Caddy 相关则同时重启 Caddy。
5. 立即打印节点详情 + 分享 URL（字段按协议裁剪，含 allowInsecure 提醒等）。

无二次确认、无防火墙放行、无端口冲突外的环境检查；添加一个节点号称 <1 秒即源于此。

## 5. 证书逻辑（重点）

**总原则：脚本没有「IP 证书」概念，不申请 IP 证书、不问证书类型/邮箱。** 公网 IP 只用于拼分享链接（`get_ip`：查 `one.one.one.one/cdn-cgi/trace`，先 IPv4 后 IPv6）。TLS 分三条互斥路径，按协议自动决定，添加节点时除 `*-TLS` 问域名、AnyTLS 可选传域名外，**从不问证书**。

### 5.1 自签证书（直连 TLS 协议的默认路径）
- 适用：TUIC、Trojan、Hysteria2、VMess-QUIC、无域名 AnyTLS、以及 H2-TLS 的内层入站。
- 生成：`get protocol` 每次被调用时检查 `/etc/sing-box/bin/tls.cer` 与 `tls.key`，任一缺失就用核心 `generate tls-keypair tls -m 456` 现场生成一对（server_name 固定字面量 `tls`，有效期 456 个月≈38 年），拆分 PEM 分别落盘。
- 复用：**全机共用同一对**，所有上述协议、所有节点共用；不绑 IP、不绑域名、无 SAN 校验意义。
- 续期：无。有效期 38 年且无过期检查；文件被删后下次 add/change/info/fix 时静默重新生成（指纹随之变化，Hy2 的 pinSHA256 链接失效需重新分享）。
- 客户端侧：分享链接带 `insecure=1&allowInsecure=1`（跳过验证），Hy2 额外带 `pinSHA256=<证书 SHA256 指纹>`（openssl 现算）做证书固定；info 页明确提示 V2rayN 等需手动开 allowInsecure。
- ALPN：QUIC 类（TUIC/Hy2/VMess-QUIC）`alpn=["h3"]`；Trojan/AnyTLS/H2 内层去掉 ALPN。

### 5.2 域名自动 TLS（`*-TLS` 九种协议，靠 Caddy）
- 机制：sing-box 入站本身**不终止对外 TLS**（WS/HTTPUpgrade 为明文传输，H2 内层是自签 TLS），只监听 `127.0.0.1:<随机内部端口>`；Caddy 监听 443（https_port）按域名反代：WS/HTTPUpgrade 走普通 `reverse_proxy <path> 127.0.0.1:<port>`，H2 走 `h2c://` + `tls_insecure_skip_verify`，gRPC 模板存在但无对应协议入口。Caddy 以其默认 ACME 流程为域名申请/续期公开证书（脚本不传邮箱、不设 CA、不管存储路径，续期完全由 Caddy 守护进程自动完成，脚本无 cron）。
- 首次添加 `*-TLS` 时自动安装 Caddy：下载 caddyserver/caddy 最新版二进制到 `/usr/local/bin/caddy`、写服务并 enable、生成 `/etc/caddy/Caddyfile`（`admin off`、http/https 端口、import 两个站点目录）。之后复用，不再询问。
- 域名校验：添加/改域名时用 Cloudflare DoH（`one.one.one.one/dns-query`）查 A/AAAA 记录，必须包含本机公网 IP；不符则提示解析方法（含 Cloudflare 须关代理/DNS only），用户回车确认已解析后复查，仍不符报错退出。`no-auto-tls`、`gen`、import 时跳过校验。
- 80/443 被占：若未装 Caddy 且 80 或 443 已占用，随机挑两个空闲端口作为 Caddy 的 http/https 端口，警告并暂停等用户回车确认，分享链接端口随之变为该 https 端口（注意：非标准端口下 ACME HTTP-01 可能失败，脚本不处理，提示可考虑 no-auto-tls）。
- 每域名一个站点文件 `/etc/caddy/233boy/<host>.conf` + `<host>.conf.add`（伪装网站反代片段，`web` 命令改这里：把非代理路径反代到任意站点并改 Host 头）。同域名多节点会互相覆盖站点文件（一个域名实际只能挂一个 `*-TLS` 节点）。
- `no-auto-tls` 模式：只生成监听 `::` 的明文入站（带 path/host 头），不装 Caddy、不验域名，info 页打印内部端口/path 供用户自备反代；此类配置改端口被拒绝（「没啥意义」）。

### 5.3 AnyTLS 域名 ACME（唯一用 sing-box 内置 ACME 的路径）
- `add anytls [port] [password] <domain>` 传域名时：先做与 §5.2 相同的 DNS 解析校验（不装 Caddy），入站 TLS 写 `certificate_provider:{type:"acme",domain:[<domain>]}`（核心 ≥1.14）或旧式 `acme:{domain:[...]}`（<1.14，按 minor 版本号分支）。
- 不传邮箱、CA、存储目录、挑战类型，全部用 sing-box 默认；申请与续期由核心进程自身完成，脚本无任何证书文件管理。
- 分享链接用域名且不带 insecure；文件名变为 `AnyTLS-<domain>.json`；info 时从配置里回读域名。
- 菜单添加 AnyTLS 不问域名（永远自签）；改域名命令对 AnyTLS 不开放（可改项只有协议/端口/密码），换域名需删后重加或 `new` 换协议。

### 5.4 Reality
无证书：自动生成 x25519 密钥对，私钥进配置，公钥存为同文件内一个 `direct` outbound 的 tag（`public_key_<公钥>`）以便 info 时回读拼链接；SNI/握手站可改（`sni` 命令，`auto` 随机换），密钥可改（`key` 命令，改前用 `sing-box check` 分别验证新私钥/公钥合法性）。

## 6. 节点管理（增删改查/链接/二维码）

### 6.1 查看（info）
按协议打印字段表（协议/地址/端口/UUID/传输/host/path/TLS/ALPN/密码/加密/flow/SNI/指纹/公钥/用户名/allowInsecure/拥塞控制中适用项）+ 分享 URL；服务停止时页脚警告。地址：有域名用域名，否则公网 IP（IPv6 加方括号）。

### 6.2 更改（change）
实现方式统一为「解析旧配置 → 改字段 → 以新参数重新 add → 删旧文件 → 重启」，所以改任何一项都会重写整个文件（文件名随端口/域名变化）。可改项按协议动态裁剪，菜单与 CLI 一致：
- 通用：换协议（`new`，保留可复用的 uuid/密码/host 等并清理旧协议残留）、改端口（`port`，`auto` 随机；Caddy 域名节点改的是 Caddy https 端口）、改密码（`passwd`）、改 UUID（`id`）。
- `*-TLS`：改域名（`host`，含 DNS 校验与旧 Caddy 站点清理）、改路径（`path`）、改伪装网站（`web`，仅 Caddy 节点）。
- SS：改加密方式（`method`，菜单列表选/`auto` 随机 SS2022）。
- Reality：改密钥（`key`）、改 SNI（`sni`）。
- Direct：改目标地址/端口；Socks：改用户名/密码。
- `full [名] [参数...]`：按 add 的位置参数一次性改多项；无参数时等价于按原值重写（即 `fix`）。
- 不支持的改项明确报错（如非 Reality 改 SNI、无域名节点改域名）。

### 6.3 删除
`del [名]` CLI **无确认直接删**（帮助里专门警告）；菜单删除有回车确认；`dd/ddel 名1 名2...` 批量删。删后后台重启；域名节点同步删 Caddy 站点文件并重启 Caddy；删掉最后一个配置时警告配置目录已空。无回收站/备份。

### 6.4 分享链接（url）与二维码（qr）
- `url [名]` 只打印链接；`qr [名]` 用 `qrencode -t ANSI` 在终端画二维码（未装 qrencode 时提示安装命令），并附在线生成链接 `233boy.github.io/tools/qr.html#<url>`（URL 在 fragment 中）。
- 链接格式按协议拼：VMess 为 base64(JSON) 的 `vmess://`；VLESS/Trojan 为标准 query 形式（`encryption=none&security=tls/reality&type=&host=&path=&sni=&pbk=&fp=chrome&flow=`）；SS/Socks 为 base64(userinfo) 形式；TUIC `tuic://uuid:password@addr:port?alpn=h3&insecure=1&congestion_control=bbr`；Hy2 带 `pinSHA256`；AnyTLS 自签带 insecure、域名版干净链接。节点名统一 `233boy-<net>-<addr>`。Direct 无链接（url/qr 报错）。
- **无订阅功能**：没有订阅链接/文件/HTTP 服务，多节点只能逐个分享。

### 6.5 修复与导入
- `fix [名]` / `fix-all`：逐个重新解析并重写配置（用于脚本升级后格式迁移）；`fix-config.json` 重写主配置（保留已有 NTP 开关状态）；`fix-caddyfile` 按当前端口重写 Caddyfile 并重启 Caddy。
- `import`：扫描 `/etc/xray/conf`、`/etc/v2ray/conf`（同作者脚本的配置），排除 kcp/grpc/dynamic/quic 后并行转换导入（VMess/VLESS/Trojan/SS/Socks/Direct 及带 host 的 TLS 类，保留端口/uuid/密码/path/host/Reality 密钥等），成功后**删除源文件**，并停/启 xray、v2ray 服务；无可导入配置时报错。

## 7. 配置目录结构

```
/etc/sing-box/
├── config.json          # 主配置：log + dns:{} +（可选 ntp）+ outbounds:[direct]
├── bin/
│   ├── sing-box         # 核心二进制（及 release 包内其他文件）
│   ├── tls.cer / tls.key# 全局共用自签证书（首次需要时生成）
├── conf/                # 每节点一个文件，服务以 -C conf 合并加载
│   ├── Hysteria2-<port>.json
│   ├── VLESS-REALITY-<port>.json
│   ├── VMess-WS-TLS-<host>.json
│   └── AnyTLS-<domain或port>.json
└── sh/                  # 脚本本体（sing-box.sh + src/ + install.sh 等）
/usr/local/bin/sing-box -> /etc/sing-box/sh/sing-box.sh   # 管理命令
/usr/local/bin/sb       -> 同上                            # 快捷名
/usr/local/bin/caddy                                     # 仅装过 *-TLS 后存在
/etc/caddy/Caddyfile + 233boy/<host>.conf[.add] + sites/ # Caddy 自动 TLS
/var/log/sing-box/access.log                             # 日志（OpenRC 另有 error.log）
/lib/systemd/system/sing-box.service（或 /etc/init.d/sing-box）
```

- 节点文件命名：`<协议>-<端口>.json`；域名类 `<协议>-<host>.json`；AnyTLS 域名版 `<协议>-<domain>.json`。inbound `tag` = 文件名；监听：直连类 `::`，Caddy 后端类 `127.0.0.1`。
- 主配置 `config.json` 极简：日志（info 级、带时间戳、写 access.log）、空 `dns:{}`、单个 direct outbound；无 route 规则、无入站。NTP：仅当安装时 `timedatectl set-ntp` 失败才写入 `ntp:{enabled, server: time.apple.com}`（逻辑是系统校时不可用才靠核心校时）；`fix-config.json` 时若旧配置 NTP 未启用则不再写入。
- 多节点 = 多文件，核心以 `run -c config.json -C conf` 一次合并加载，增删改后整服务重启生效（无热重载/API）。

## 8. 服务管理

- 服务文件：systemd unit（root 运行、`Restart=on-failure` 且退出码 23 不重启、`LimitNOFILE=1048576`、`PrivateTmp`、`ProtectSystem=full`）或 OpenRC 脚本（supervise-daemon、日志分离）；Caddy 同理（Type=notify、`--adapter caddyfile`）。安装时 enable 开机自启。`init.sh` 每次运行若发现旧 Caddy unit 缺 `--adapter caddyfile` 会自动重写并重启 Caddy（自修复）。
- `start|stop|restart [caddy]`：转发 systemctl/rc-service，后台执行；start/restart 后等 2 秒 pgrep 检查，失败自动跑测试运行并打印前台报错。
- `status`：打印核心（及 Caddy）版本与 running/stopped。
- `test`：服务未运行时尝试启动，失败则前台 `sing-box run -c config.json -C conf` 输出错误；Caddy 同理；已运行则跳过。
- `log`：无参 `tail -f access.log`；`log <trace|debug|info|warn|error|fatal|panic>` 改级别并重启；`log none` 禁用日志并删日志文件；`log del` 只临时删日志文件。
- `dns`：无参菜单选，或 `dns 11|88|gg|cf|nosex|set [值]|none` 快捷设：1.1.1.1 / 8.8.8.8 / Google DoH(h3) / Cloudflare DoH(h3) / Cloudflare Family DoH(h3) / 自定义（支持 udp/tcp/tls/https/quic/h3 前缀）/ 清除。写入主配置 dns 段（核心 ≥1.12 用新格式 `type/server/domain_resolver` 并设 `route.default_domain_resolver`，旧版用 `address/address_resolver`），改后重启。

## 9. 更新 / 重装 / 卸载 / BBR

- 更新：`update [core|sh|caddy] [版本]`，无参默认更新核心；`U` 只更新脚本。逻辑：与当前版本比对（指定版本相同则退出）→ 查 GitHub latest（未指定版本时，已最新则退出）→ 下载覆盖（核心解到 `bin/`、脚本解到 `sh/`、Caddy 覆盖二进制）→ 非脚本类更新后自动重启对应服务。**可指定旧版本号实现降级**；无备份、无回滚、无 checksum、下载 `wget --no-check-certificate -t 5 -c`。
- 重装：`reinstall` = 读出当前 `install.sh` 内容 → 执行卸载（保留 Caddy）→ 以内存中的安装脚本重新安装（会重新生成默认 Hy2 节点，原节点配置随 `/etc/sing-box` 一并删除，**不保留**）。
- 卸载：菜单/CLI 均需确认（输入 y；有 Caddy 时二选一：只卸 sing-box / 连 Caddy 一起卸）。停服务、disable、删 `/etc/sing-box`、日志目录、两个软链、服务文件、`.bashrc` 中含 sing-box 的行；选连带时删 Caddy 目录/二进制/服务。依赖包（wget/jq/qrencode 等）、BBR 设置不还原。
- BBR：`bbr` 命令或菜单「其他→启用 BBR」。内核 ≥4.9（4.x 需 minor≥9，或 ≥5）才执行：删 `/etc/sysctl.conf` 中旧的拥塞控制/qdisc 两行，追加 `tcp_congestion_control=bbr` + `default_qdisc=fq`，`sysctl -p` 生效。无模块可用性检查、无当前状态查看、无关闭功能。

## 10. 其他功能与细节

- 核心透传：`bin` 及 `generate/check/run/tools/geoip/geosite/merge/rule-set/format/completion` 直接调用核心二进制，使管理命令兼容绝大多数 sing-box 原生命令。
- `debug [名]`：打印从配置文件解析出的全部字段（排障用，附脱敏提醒）。
- `gen`：只输出将生成的 JSON 不落盘（但仍会触发自签证书生成检查）；`no-auto-tls` 见 §5.2。
- 端口/UUID/SS2022 密码/Reality 密钥等生成器均可单独调用（`get-port`、`ss2022`、`pbk`、`ip`）。
- 彩色输出、info 页脚带 TG/文档/推广链接；`about` 页同理。代码中埋有防改链接的混淆变量（`unset c n m s b` 等），属作者版权保护小动作。
- 兼容处理：Alpine/BusyBox 无 `shuf` 时用 RANDOM 兜底实现；无 netstat/ss 时端口占用检测降级为警告放行；OpenRC 全面支持是近年新增（Alpine 适配）。

## 11. 明确没有的功能（对标时勿臆测）

订阅（链接/文件/服务）、NaiveProxy、Snell、gRPC/mKCP 传输、端口跳跃/多端口复用、WARP/Socks5 出站与分流规则、流量统计/限速、多用户、防火墙自动放行、证书管理菜单（申请/续期/切换/查看到期）、IP 证书、域名证书手动模式（自备证书路径）、备份/恢复、面板/API、定时任务（无 cron，续期全靠 Caddy/核心进程）、beta 核心通道、架构除 amd64/arm64 外的支持。

## 12. 与 README/帮助不一致及风险点（复刻时注意）

1. README 称默认添加 VLESS-REALITY，代码实际 `add hy2`；帮助中 import 写「xray/v2ray」、README 写「sing-box/v2ray」，代码实际导入 xray+v2ray。
2. 下载全程 `--no-check-certificate` 且无校验和，供应链风险；更新覆盖二进制前不备份，失败可能损坏现有安装。
3. 自签证书私钥与核心同目录、无权限收紧（默认 umask）；全机共用一对，泄露影响所有直连 TLS 节点。
4. CLI 删除无确认、模糊匹配可能误删（命中多个时才弹列表，命中一个直接删）。
5. AnyTLS 的 ACME 分支按 minor 版本判断（`>=14` 用 certificate_provider），未来核心大版本升级（如 2.x minor<14）会误判回旧格式；AnyTLS 最低版本门槛 1.12 的判断则正确处理了 major。
6. H2-TLS 内层入站带自签 TLS 而 Caddy 以 h2c+跳过验证反代，链路为「Caddy 终止公开 TLS → 明文/自签 h2c → 核心」，与 WS 类明文后端一致，安全性依赖本机回环。
7. 同域名多 `*-TLS` 节点互相覆盖 Caddy 站点文件；改 https 端口会改写该域名站点文件端口。
8. 随机 SNI/SS method 在脚本启动时即掷定，同一进程内多次使用同一随机值；SNI 列表含 dash.cloudflare.com 等，`sni` 改为作者域名会被特意拒绝（彩蛋）。
9. 服务以 root 运行；info/url/qr 会把完整凭据打到终端，qr 在线链接把节点 URL 放进第三方页面 fragment。

## 13. 一句话总结

233boy 版 = 「一条命令一个节点」的多文件配置管理器：安装即出一个 Hy2 节点，之后 add/change/del/info/url 全是单命令完成；证书三条自动路径（全局自签复用 / Caddy 域名自动 TLS / AnyTLS 内置 ACME）且从不向用户提问证书问题；核心与脚本都只跟 GitHub latest（可指定版本），服务双 init 支持，附带 BBR、DNS、日志、导入、修复等小工具，无订阅与分流。
