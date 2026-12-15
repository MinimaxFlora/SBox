# SBox-233

sing-box 多配置管理脚本：一条命令一个节点，添加 / 更改 / 查看 / 删除都在单命令内完成。
参考 233boy/sing-box 的功能与业务逻辑独立实现（未复制其代码），以 GPL-3.0 发布，见 LICENSE。

在参考功能之外新增三项：

1. **域名证书**：Hysteria2 / AnyTLS / TUIC / Trojan / VMess-QUIC 等直连 TLS 协议可选域名证书（ACME）。首次添加需证书节点时选择自签或域名证书，之后复用、不再每次问域名；可随时切换回自签。域名会做解析校验，证书由 sing-box 内置 ACME 自动申请与续期。
2. **核心通道**：安装与 `update core` 时可选正式版（stable）/ 测试版（beta）。
3. **四语言界面**：波斯语（fa）/ English（en）/ 中文（zh）/ Русский（ru），首次运行选择，菜单或 `lang` 命令可切换；技术名词保留英文。

## 安装

安装命令（将 MinimaxFlora/SBox-233 的 install.sh 用 bash 进程替换方式运行）：

    bash <(curl -fsSL https://raw.githubusercontent.com/MinimaxFlora/SBox-233/main/install.sh)

安装参数：`-f <core.tar.gz>` 本地核心包、`-v <version>` 指定核心版本、`-l` 本地脚本安装、`-p <proxy>` 下载代理、`--channel stable|beta` / `--beta` 核心通道。安装完成后自动添加一个默认 Hysteria2 节点并打印分享链接。

环境要求：root；Ubuntu/Debian/CentOS 系/SUSE/Alpine（apt-get/yum/zypper/apk）；systemd 或 OpenRC；amd64 或 arm64。

## 使用

无参数运行 `sing-box`（或 `sb`）进入主菜单（添加 / 更改 / 查看 / 删除 / 运行管理 / 更新 / 卸载 / 帮助 / 其他 / 关于）。

常用快捷命令：

- `sing-box add hy2` 添加 Hysteria2（端口/密码自动）；`add reality` 添加 VLESS-REALITY；`add wss example.com` 添加 VMess-WS-TLS（Caddy 自动 TLS）；`add anytls 8443 pw example.com`
- `sing-box info hy2` 查看（配置名支持模糊匹配）；`url reality` 只打印分享链接；`qr hy2` 终端二维码
- `sing-box port hy2 9443` 改端口；更改项 passwd/id/host/path/method/sni/key/new/web/full 均可直接作命令
- `sing-box del hy2` 删除（CLI 无确认）；`ddel hy2 tuic` 批量删除
- `sing-box cert domain example.com` 直连 TLS 改用域名证书；`cert self` 切回自签；`cert status` 查看模式
- `sing-box lang fa|en|zh|ru` 切换界面语言
- `sing-box update core beta|stable` 按通道更新核心；`update sh` 更新脚本；`update caddy` 更新 Caddy
- `sing-box start|stop|restart [caddy]`、`status`、`test`、`log [level]`、`dns [11|88|gg|cf|nosex|set|none]`、`bbr`
- `sing-box fix [name]`、`fix-all`、`fix-caddyfile`、`fix-config.json`、`import`（导入 xray/v2ray）
- `sing-box gen hy2` 只输出 JSON 不落盘；`no-auto-tls vws example.com` 不用 Caddy
- `sing-box uninstall`、`reinstall`、`bin <args>` 透传核心命令

位置参数传 `auto` 表示自动生成。协议别名：ws/tcp/http/quic、wss/h2/hu、vws/vh2/vhu、tws/th2/thu、r/reality、rh2、ss、hy/hy2、tuic、trojan、anytls、socks、direct，也可写协议全名。

## 协议

TUIC、Trojan、Hysteria2、VMess-TCP/WS/HTTP/QUIC、Shadowsocks（含 SS2022）、VMess/VLESS/Trojan × WS/H2/HTTPUpgrade-TLS（Caddy 自动 TLS）、VLESS-REALITY、VLESS-HTTP2-REALITY、AnyTLS、Socks，以及隐藏的 Direct 端口转发。

## 证书说明

- **自签**（默认）：全机共用一对自签证书，分享链接带 allowInsecure，Hysteria2 另带 pinSHA256 证书固定。
- **域名证书**：`sing-box cert domain <域名>` 或首次添加直连 TLS 节点时选择。域名须解析到本机 IP（Cloudflare 须关代理 / DNS only）。切换后已有直连 TLS 节点自动重写，分享链接改用域名且不再带 insecure。
- **`*-TLS` 协议**：由 Caddy 终止对外 TLS 并自动申请/续期公开证书，sing-box 入站只监听本机回环端口。

## 目录结构

- `/etc/sing-box/config.json` 主配置（log / dns / direct outbound）
- `/etc/sing-box/bin/` sing-box 核心与自签证书 tls.cer / tls.key
- `/etc/sing-box/conf/` 每节点一个 JSON，核心以 -C conf 合并加载
- `/etc/sing-box/sh/` 脚本本体（sing-box.sh + src/ + install.sh）
- `/etc/sing-box/lang` 界面语言；`channel` 核心通道；`cert.conf` 证书模式与域名
- `/usr/local/bin/sing-box`、`sb` 软链到脚本；`/etc/caddy/` Caddyfile 与站点配置

## 开发

    shfmt -i 4 -w sing-box.sh install.sh src/i18n.sh tests/helper.bash
    shellcheck sing-box.sh install.sh src/i18n.sh
    bats tests/

测试全部使用 mock（核心、systemctl、curl、sysctl 均被替身，路径重定向到临时目录），不改真实系统。

## 致谢与许可

功能设计参考 233boy/sing-box，感谢原作者。本项目为独立实现，以 GPL-3.0 发布。
