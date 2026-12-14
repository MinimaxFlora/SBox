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
