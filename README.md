# SBox

sing-box 五协议一键管理脚本，面向 VPS 部署。VLESS-Reality-Vision、VMess-WS（+ Argo 隧道）、Hysteria2、TUIC v5、AnyTLS 五协议共存，一个交互菜单完成安装、变更、订阅与运维。

项目地址：<https://github.com/MinimaxFlora/SBox>

## 功能

- **五协议共存**：VLESS-Reality-Vision、VMess-WS、Hysteria2、TUIC v5、AnyTLS，共用一个 UUID，VMess WS path 由 UUID 派生。
- **证书两种模式**：自签证书（VMess 明文，可走 CDN/Argo）与 ACME 公开 CA 证书（域名/IP 两种申请方式，IP 证书短效自动续期，VMess 开启 TLS），四协议可独立切换。
- **Argo 隧道**：Cloudflare 临时隧道与固定隧道可同时运行、互不影响，支持重置与停止，域名变更自动同步进节点链接与订阅。
- **节点与订阅**：五协议分享链接与二维码、sing-box 客户端配置（SFA/SFI/SFW）、Mihomo/Clash 配置、聚合订阅；本地 IP 订阅服务（路径密码保护）、GitLab 订阅、Telegram 推送。
- **域名分流**：WARP-WireGuard、WARP-Socks5、VPS 本地三通道 × IPv4/IPv6，按后缀域名或 geosite 分流。
- **端口管理**：主端口变更、Hy2/TUIC 多端口跳跃复用（UDP DNAT 转发）。
- **WARP 工具**：WARP/WARP Plus 账户注册与更换、WARP-plus-Socks5/Psiphon 多地区代理、Netflix/ChatGPT 解锁检测。
- **内核管理**：sing-box 最新正式版/测试版/指定版本/旧版 1.10.7 切换，下载后版本自检，失败保留旧内核。
- **系统工具**：BBR+FQ 一键开启、IPv4/IPv6/双栈探测与 IP 优先级、本地 IP 刷新、日志查看、脚本自更新、完整卸载。
- **交互体验**：Gum 图形化菜单（不可用时自动回退纯文本），全部功能也有非交互子命令。

## 系统要求

| 项目 | 要求 |
| --- | --- |
| 系统 | Ubuntu / Debian / CentOS 系 / Alpine（不支持 Arch） |
| 架构 | x86_64 / aarch64 / armv7l |
| 权限 | root |
| init | systemd 或 OpenRC |
| 网络 | 能访问 GitHub（下载内核与更新）；ACME 申请需 80 端口公网可达（standalone 方式） |

请确保 VPS 后台安全组已开放节点所用 TCP/UDP 端口。

## 安装

一键安装（下载脚本并打开菜单，选 1 完成节点安装）：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/MinimaxFlora/SBox/main/install.sh)
```

非交互直接安装节点（自动端口、自签证书、随机 UUID）：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/MinimaxFlora/SBox/main/install.sh) install --yes
```

脚本安装到 `/usr/local/lib/sbox`，快捷命令为 `sbox`（`/usr/local/bin/sbox`）。状态与配置统一在 `/etc/sbox`（兼容读取旧版 `/etc/s-box`）；生效配置为 `server.json`，`sb.json` 为兼容副本。

## 启动与子命令

```bash
sbox                 # 打开交互菜单
sbox install         # 一键安装五协议节点（可选 --yes/--core/--cert/--ports/--uuid/--argo）
sbox status          # 服务与节点状态
sbox share           # 刷新并查看分享链接/订阅
sbox restart         # 重启 sing-box 服务
sbox logs [行数]     # 查看日志
sbox core [stable|beta|版本号]   # 内核安装/更新/切换
sbox acme [status|renew|domain <域名>|ip <IP>]  # ACME 证书管理
sbox warp [unlock|socks|status]  # WARP 解锁检测
sbox bbr             # BBR+FQ 加速
sbox update          # 更新 SBox 脚本
sbox uninstall       # 卸载
sbox help            # 帮助
```

全局选项：`--no-gum` 禁用 Gum 使用纯文本界面，`--debug` 输出调试日志。

## 菜单说明

主菜单共 16 项：

| 编号 | 功能 | 编号 | 功能 |
| --- | --- | --- | --- |
| 1 | 一键安装 Sing-box | 9 | 刷新并查看节点/订阅 |
| 2 | 删除卸载 Sing-box | 10 | 查看运行日志 |
| 3 | 变更配置 | 11 | 一键 BBR+FQ 加速 |
| 4 | 更改主端口/多端口跳跃 | 12 | 管理 ACME 域名/IP 证书 |
| 5 | 三通道域名分流 | 13 | Warp 解锁检测 |
| 6 | 关闭/重启 Sing-box | 14 | WARP-plus-Socks5/Psiphon 代理 |
| 7 | 更新 SBox 脚本 | 15 | 刷新 IP 并更新节点 |
| 8 | 更新/切换/指定内核版本 | 16 | 使用说明书 |

变更配置（菜单 3）子菜单：Reality 伪装域名/证书切换、UUID/Path、Argo 隧道、IP 优先级、Telegram 推送、WARP 账户、GitLab 订阅、本地 IP 订阅、CDN 优选地址。

## 依赖

安装流程自动安装运行依赖（按发行版分发）：`jq`、`curl`、`openssl`、`socat`、`iptables`、`qrencode`、`git`、`python3`、`expect` 等；Gum 为可选增强，安装失败自动回退纯文本菜单。sing-box 内核、cloudflared、acme.sh 按需下载到状态目录。

## 更新

- 脚本更新：菜单 7 或 `sbox update`，整包下载校验后替换 `/usr/local/lib/sbox`，旧版本备份为 `/usr/local/lib/sbox.bak`。
- 内核更新：菜单 8 或 `sbox core stable|beta|<版本号>`。

## 卸载

菜单 2 或 `sbox uninstall`：停止并删除 sing-box/Argo 服务、转发规则、状态目录 `/etc/sbox`（含旧版 `/etc/s-box`）与快捷命令。ACME 证书续期任务与 BBR 设置保留，如需清理请手动移除 crontab 中的 `sbox-acme-renew` 行与 `/etc/sysctl.d/99-sbox-bbr.conf`。

## 安全说明

- 状态目录权限 0700，含 UUID、Token、密钥的配置文件权限 0600；订阅链接含路径密码，请勿公开分享。
- 下载的安装包/更新包做路径穿越检查与结构/语法校验后才替换现有安装；内核下载后做版本自检。
- 自签证书模式下客户端需跳过证书验证或使用链接内的指纹参数（pinSHA256）；需要公开可信证书时请申请 ACME 域名/IP 证书。
- 关闭防火墙为可选操作且默认不执行；脚本不会在未确认时清空防火墙规则。
- 请勿把 UUID、Argo Token、GitLab/Telegram Token 提交到公开仓库或发到公开渠道。

## 开发与测试

```bash
make check   # shfmt -i 4 格式检查 + ShellCheck + bash -n
make test    # Bats 测试（Mock，不改动真实系统）
```

功能对照清单见 [docs/parity.md](docs/parity.md)。

## 许可证与上游归属

本项目以 [GPL-3.0](LICENSE) 许可证发布。

SBox 的功能与菜单行为参考了 [yonggekkk/sing-box-yg](https://github.com/yonggekkk/sing-box-yg)（GPL-3.0），为独立实现，代码与界面为原创；在此致谢上游作者。sing-box 内核来自 [SagerNet/sing-box](https://github.com/SagerNet/sing-box)，cloudflared 来自 Cloudflare，acme.sh 来自 [acmesh-official/acme.sh](https://github.com/acmesh-official/acme.sh)，各自遵循其许可证。
