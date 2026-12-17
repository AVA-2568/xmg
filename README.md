# xmg - 极简低配 VPS 代理与网络管理引擎

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/AVA-2568/xmg/main/install.sh)
```

目录：`/opt/xmg/` | 入口：`xmg`

> Alpine 默认没有 bash，上面的进程替换语法不可用，请改用 [`Alpine 安装步骤`](#-alpine--openrc-支持)。

---

## 🎯 核心定位与设计目标

专为 **0.5C / 215MB RAM 极低内存 VPS**、**NAT 端口映射机器** 与 **纯 IPv6 / 双栈主机** 打造的极简、坚固、零臃肿代理与核心网络栈管理引擎。

- **零外部重依赖**：纯 Bash 4.4+ 实现，jq / python3 全程可选（存在时用于模板渲染加速与辅助解析，缺失自动回退纯 Bash 引擎），拒绝常驻外部中间件。
- **内存与缓冲自适应**：针对 `<= 256MB` 设立专属 `extreme_low` 档位；`GOMEMLIMIT` 按**有效内存**（`min(总内存, 可用内存 × 1.25)`）动态计算，档位 32/40/48/64/100/150MiB —— 512MB 机器只剩 218MB 可用时会落 48MiB 而不是按标称值给 64MiB；`GOMAXPROCS` 按有效核数自适应（`<=512MB` 收敛为 1，上限 4），注入 `GODEBUG=madvdontneed=1`（极低/低配机型追加 `GOGC=40/60`）；Xray `policy.levels.0` 遵循官方最优参数（`connIdle: 60`、`uplinkOnly: 0`、`downlinkOnly: 0`），并按机型内存分档自适应映射 `bufferSize`（`4 / 32 / 128 / 512` KB，`XMG_BUFFER_AUTO=1`），Xray 常驻内存稳定在 20MB~35MB。
- **extreme_low 网络边界**：连接跟踪上限 `8192`；`net.core.rmem_max/wmem_max` 与 TCP `tcp_rmem/tcp_wmem` 最大缓冲均为 `1048576` 字节（1 MiB）。
- **双支柱主控制台与离线零卡顿面板**：直接运行 `xmg` 默认进入只读离线仪表盘 + 3+3 双支柱控制台（不创建 `state.env`、不发起外网探测、敏感密钥严格脱敏）；内置 4 步新机一键开局向导（`xmg wizard`）与多协议实时监控（`xmg monitor`），WARP 面板优先展示本地缓存摘要（`.last_probe`），打开零卡顿。
- **容器与虚拟化自省**：自动识别 KVM、OpenVZ (OVZ)、LXC、Docker；对受限容器的只读 `sysctl` 与 Swap 限制平滑熔断降级，绝不因权限缺失崩溃。
- **全场景网络适配**：解耦 NAT 外部映射端口；支持纯 IPv4、纯 IPv6 及双栈环境，内置 DoH 与出站解析动态适配。
- **两阶段原子事务**：`state.env` 批量暂存合并提交，配置经 `xray run -test` 校验通过后原子替换，失败完整双回滚。

---

## 代理协议配置

- **VLESS Encryption + XTLS Vision + XHTTP + TLS**：TLS 在 CDN 边缘终止，XHTTP 回源到 VPS；VLESS Encryption 负责代理承载层加密。按 Xray 官方定义，XHTTP 这类非 TCP 底层上 Vision 仅尝试穿透 VLESS Encryption，不进行 TCP Splice。
- 使用 VPS 上的 Xray 执行 `xray vlessenc`，把输出中的客户端 `encryption` 和服务端 `decryption` 配对传入，不能互换或复用：

```bash
xmg proxy apply --vless on \
  --vless-encryption '<vlessenc 客户端 encryption>' \
  --vless-decryption '<vlessenc 服务端 decryption>' \
  --vless-domain 'proxy.example.com' --vless-uuid '<UUID>'
```

旧节点若没有这组匹配的 VLESS Encryption 密钥，须由用户重新配置并重新生成分享链接；不提供旧密钥迁移或兼容回退。

- **Shadowsocks 2022**：Xray 原生入站，不需要额外服务。密钥使用 `openssl rand -base64 16` 生成；默认端口为 `8388`，可与 SOCKS5/VLESS/REALITY 并行，四种入站可共存但监听端口必须唯一：

```bash
xmg proxy apply --ss2022 on \
  --ss2022-port 8388 \
  --ss2022-password "$(openssl rand -base64 16)"
xmg proxy link ss2022
```

- 如 VPS 位于 NAT 后，用 `--ss2022-external-port <映射端口>` 单独声明 SS 2022 的公网映射端口；防火墙和云安全组都要开放该端口。停用命令为 `xmg proxy disable ss2022`。
- 相关官方文档：[VLESS inbound](https://github.com/XTLS/Xray-docs-next/blob/main/docs/config/inbounds/vless.md)、[XHTTP transport](https://github.com/XTLS/Xray-docs-next/blob/main/docs/config/transports/xhttp.md)、[Shadowsocks inbound](https://github.com/XTLS/Xray-docs-next/blob/main/docs/config/inbounds/shadowsocks.md)、[xray vlessenc](https://github.com/XTLS/Xray-docs-next/blob/main/docs/document/command.md)。

## 🚀 核心功能

- **3+3 主控制台、开局向导与实时监控 (`xmg` / `xmg wizard` / `xmg monitor`)**：
  - **主控制台 (`xmg` 默认入口 / `xmg menu`)**：顶部展示只读离线状态摘要（OS/内存/负载、Xray 版本与 BBR/防火墙缺口、REALITY / VLESS Encryption + Vision + XHTTP/TLS / SS 2022 / SOCKS5 多协议行级监听状态、WARP 状态与 `.last_probe` 最近出口缓存，未配置时提示 `[w]` 一键开局）；下方采用 **3+3 双支柱布局**：
    - **【代理配置与出站】**：`1. 节点代理管理`、`2. WARP 出站与分流`、`3. 内核与 Xray 服务`（含安装切版本、启停日志、按机型重同步运行时与 `bufferSize`）；
    - **【VPS 维护与安全】**：`4. 防火墙与 SSH 安全`、`5. 系统与网络调优`、`6. 体检自检与日常维护`（集成 `doctor` / `selftest` / 更新 / 清理 / 急救）；
    - 支持自动发现 `7+` 外部扩展模块，并提供控制台快捷键 `[w]` 一键开局、`[m]` 实时监控、`[u]` XMG 更新/卸载、`[r]` 强制刷新、`[0/q]` 退出。
  - **4 步新机一键开局向导 (`xmg wizard`)**：串联「1/4 内核检查与按需安装 → 2/4 本机推荐系统调优 (`xmg tune auto`) → 3/4 部署代理方案（REALITY / VLESS Encryption + Vision + XHTTP/TLS / SS 2022 / SOCKS5）→ 4/4 防火墙端口缺口检测与联动放行」，结尾输出紧凑代理状态表。
  - **多协议实时监控 (`xmg monitor`)**：持续刷新系统指标、Xray/WARP 服务状态（含全局/分流与 GEO 档位）以及 SSH / 80 / 443 与已启用的非标 REALITY / VLESS / SOCKS5 / SS 2022 代理端口监听状态；按 `[m]` 进入或切回管理控制台，`[q]` 退出。
- **健康自检体检 (`xmg doctor`)**：
  一键生成结构化终端卡片，秒级排查环境虚拟化、内存阶梯、发行版/Init/包管理器、单双栈网络/NAT、内核 BBR/缓冲、Xray 服务状态与 Go 内存抑制 / `bufferSize` 分档漂移非致命提示（提示 `xmg proxy apply --buffer-size auto` 同步）、DNS 解析连通性、WARP 与防火墙/SSH/NTP 状态。
- **Xray 内核与运行时管理 (`xmg core` / `xmg xray`)**：
  - 支持 `stable`（默认）/ `preview` / `pinned` 三通道；
  - 针对小内存机型优化临时目录，防 tmpfs 内存爆破 OOM；
  - 自动在 systemd drop-in（`20-xmg.conf`）或 Alpine OpenRC（`/etc/init.d/xray`）注入 `GOMEMLIMIT`、`GODEBUG=madvdontneed=1`、`GOMAXPROCS`、`GOGC` 抑制与 `nofile` 限制；
  - 215MB 极小内存直接放行安装并自适应抑制策略；
  - 控制台「3. 内核与 Xray 服务」支持按当前机型重同步三系统运行时与自适应 `bufferSize`。
- **代理方案配置与 REALITY 域名引擎 (`xmg proxy`)**（6 项精简面板 + 独立属性编辑器 + 幂等 CLI）：
  - **VLESS + RAW + REALITY + Vision**：免证书方案，采用底层 `network: "raw"` + `rawSettings` + `xtls-rprx-vision` 流控（兼顾高吞吐与小鸡低开销），同时下发官方字段 `target` 与兼容别名 `dest`、`serverNames` / `privateKey` / `shortIds`；支持按 VPS 内存/网络栈自动适配 `policy.levels.0`（`connIdle` `180/240/300s` 与 `bufferSize` `16/64/256/512 KB`）、入站/直连 `sockopt` TCP 保活、双栈 `happyEyeballs` 及内置 DNS 乐观缓存（`serveStale: true`）；内置 `xmg proxy reality-sni [list|next|set|check]` 与交互式「更换 REALITY 伪装域名」面板，覆盖 JP/SG/HK/US 四区无 CDN 大流量独立源站测速池（同国优先 > 同区 > 跨区兜底），自动拦截 GFW SNI 黑名单、`.cn`/`CN` 国内目标（符合官方「国外网站」最低标准）与共享 CDN（响应头 + ASN/Org + DNS CNAME），验真 TLSv1.3 + HTTP/2 (`h2`) + X25519（兼容 OpenSSL 3.2+）+ 短证书链（`<=3` 层）+ HTTP 2xx，并展示 OCSP Stapling 加分项、地区匹配度与大流量特征评估；支持 `--region` / `--dest` / `--force` / `--enable` 及 `apply --exclude`；切换 SNI 时自动保护自定义 `dest`（仅在跟随旧主 SNI 时联动更新）；UUID 与 X25519 密钥对均支持自动生成，`xmg proxy link reality` 输出全客户端通用的 `vless://` 链接（`type=tcp&headerType=none&flow=xtls-rprx-vision` + `security=reality` + `pbk` / `sid` / `spx`）。
  - **VLESS + XHTTP + TLS**：严格遵循最新官方规范（`"network": "xhttp"`、默认 `mode: "auto"`，可选 `auto`/`packet-up`/`stream-up`/`stream-one`）；注入 `"rejectUnknownSni": true` 防源站探测；出站显式声明 `domainStrategy` 闭环内置 DoH；UUID 留空自动生成；向导/编辑卡片将 ACME/自签证书操作延迟到最终保存时生效，并提示切勿将 Cloudflare CDN 小黄云域名填入全局 `PROXY_PUBLIC_HOST` 以免污染并行 REALITY 链接。
  - **SOCKS5**：公网或本地入口，`auth: password` 认证（密码至少 8 位且不可与用户名相同），支持 `127.0.0.1` / `0.0.0.0` 监听及 `--socks-udp on|off` UDP 转发开关；状态概览与链接摘要密码严格脱敏为 `****`（明文仅通过 `xmg proxy export` 或高级菜单导出 `state.export.env` 查看）。
  - **多协议并行与端口防冲突**：四种入站（SOCKS5 / VLESS+TLS / REALITY / SS 2022）可同时启用共存，交互向导/编辑自动检测已启用端口冲突并推荐空闲端口；支持 `--buffer-size auto|<KB>` 自适应设置 `policy.levels.0.bufferSize`（`16/64/256/512` KB）；状态批处理经单一两阶段原子事务落盘；应用后如防火墙已启用但存在未放行代理端口，自动提示一键同步放行。
  - **分享链接编码规范**：query 值按 RFC 3986 完整百分号编码（path 含空格 / `?` / `&` / 中文不再截断），ACME 证书不附带 `allowInsecure`，仅自签/未知证书放宽校验。
- **专属系统调优 (`xmg tune`)**：
  - **一键推荐优化 (`xmg tune auto`)**：串联开启 BBR + FQ、按机型内存分档内核网络参数与 `nofile limits`、系统时区与时间同步，并在 `extreme_low`（`<=256MB`）且无 Swap 的非受限环境上交互引导创建 512M 轻量 Swap；
  - **四阶内核网络缓冲优化**：`extreme_low` (`<=256MB`) 档位设 `conntrack_max=8192`、1MB TCP 缓冲与 `tcp_mem` 硬保护，按档位配置 UDP/Socket 默认缓冲与 `tcp_keepalive_time=180s`（间隔 `15s`）收敛突发峰值并避免长连接断连；受限容器静默容错；
  - 一键 BBR + FQ（内核 4.9+）；
  - nofile limits（PAM limits.d + systemd DefaultLimitNOFILE）；
  - 防磁盘打满的 Swap 管理（创建前预检根分区剩余空间，不足自动缩减；Btrfs 自动禁用 COW；容器环境无法 `swapon` 平滑友好降级）；
  - 双层 DNS 优化（系统层 DoT 853 自动回退 53 + Xray 内置 DoH 境外解析）。
- **WARP 原生出站与 GEO 分流 (`xmg warp`)**：
  - Xray 进程内原生 WireGuard 出站（`noKernelTun: true`），零网卡、零路由修改，SSH 物理级不失联；
  - 交互面板采用纯本地状态 + `.last_probe` 最近出口缓存，支持全局清洁接管（`global`）与 AI/流媒体智能分流（`routing`，按有效内存与 CPU 核数自动选择 `auto/off/slim/std/full` GEO 档位），支持自适应 WireGuard MTU（独立内核 IPv4 端点 `1420` / 容器与 IPv6 端点 `1280`）与 3 包测速零丢包优先选点，并内置独立 GEO 管理与凭据高级子菜单。
- **系统安全、分级维护与生命周期**：
  - 防火墙双后端（Debian/Ubuntu 使用 `ufw`，Alpine/无 ufw 环境使用 `iptables` 私有链 `XMG-IN` + `xmg-firewall` 开机重放），`xmg firewall allow` 自动放行当前 SSH 端口与全部已启用代理端口（含 SOCKS5 UDP）；
  - SSH 端口安全修改（防锁死自检与回滚）、禁用/恢复密码登录（无密钥时拒绝禁用）、`fail2ban` 一键部署；
  - 分级日常维护与急救菜单（系统更新、深度磁盘清理、journald 限容 50M、vnstat 流量统计、磁盘与 TOP 5 进程排查、释放缓存与强解 apt/dpkg 锁）；
  - XMG 在线原子更新、版本回滚与安全卸载。

---

## 🛠️ 常用命令

```bash
# 默认控制台、一键开局与实时监控
xmg                                   # 默认进入 3+3 双支柱管理控制台（等价 xmg menu）
xmg wizard                            # 启动 4 步新机一键开局向导 (内核 -> 调优 -> 代理 -> 防火墙)
xmg monitor                           # 启动 XMG Monitor (Real-Time)（控制台内按 [m] 也可进入/切换）
xmg doctor [--dry-run]                # 一键全面健康自检卡片（--dry-run 无副作用）

# 代理配置（幂等 CLI，支持四种入站并行共存（SOCKS5 / VLESS / REALITY / SS 2022））
xmg proxy apply --socks on --socks-port 1080 --socks-user u --socks-pass 'p' --socks-udp off
xmg proxy apply --vless on --vless-port 443 --vless-domain example.com \
  --vless-encryption '<客户端 encryption>' --vless-decryption '<服务端 decryption>' # UUID 可自动生成或用 --vless-uuid 指定
xmg proxy apply --reality on --reality-port 8443 --reality-sni auto      # 免证书，按地区(JP/SG/HK/US)优选无 CDN 独立源站并生成密钥对
xmg proxy apply --reality on --reality-sni auto --exclude mirrors.ocf.berkeley.edu  # 自动优选时排除指定域名（逗号分隔）
xmg proxy apply --buffer-size auto                                       # 按机型内存(16/64/256/512 KB)自适应 bufferSize（或传正整数 KB）
xmg proxy apply --reality on --public-host 203.0.113.9                   # NAT/容器机型：显式声明客户端可达的公网直连地址
xmg proxy apply --external-port 20000                                    # NAT 机型声明映射后的公网端口（单入站兜底）
xmg proxy apply --vless on --vless-domain example.com --vless-encryption '<客户端 encryption>' --vless-decryption '<服务端 decryption>' --vless-external-port 20001 --reality on --reality-external-port 20002 # 多入站分别声明 NAT 外部端口
xmg proxy status --json
xmg proxy link [vless|reality|ss2022] # 输出对应入站的分享链接
xmg proxy keygen                      # 生成 REALITY 密钥对（privateKey / publicKey / shortId）
xmg proxy acme <域名>                 # 申请并写入 ACME 证书
xmg proxy disable <socks|vless|reality|ss2022>
xmg proxy export                      # 导出当前 state.env 配置（含明文凭据，勿直接贴终端）
xmg proxy menu                        # 进入 6 项精简节点代理管理面板

# REALITY 伪装域名测速、验真与 CLI 切换
xmg proxy reality-sni list [--region JP|SG|HK|US]                        # 列出地区候选池与实时延迟/可用性
xmg proxy reality-sni next [--region JP|SG|HK|US] [--enable]            # 自动切换至同区下一个可用源（自动排除当前 SNI）
xmg proxy reality-sni set <domain|auto> [--dest <host:port>] [--region JP|SG|HK|US] [--force] [--enable]
xmg proxy reality-sni check <domain>                                     # 只读验真（GFW/.cn 拦截 / 无 CDN / TLSv1.3+H2+X25519 / OCSP / 地区与大流量评估）

# 内核与服务生命周期
xmg core status
xmg core install                      # 按记录通道安装/更新内核（stable / preview / pinned）
xmg core version
xmg core menu                         # 切换通道或指定版本
xmg xray [start|stop|restart|reload|status|validate|test|diag|menu]

# 系统调优
xmg tune                              # 系统调优交互菜单
xmg tune auto                         # 一键推荐优化 (BBR+FQ + 内存分档网络参数 + 时间同步 + 极低内存可选 Swap)
xmg tune [bbr|net|dns|dot|swap|time|ntp|status|menu]

# WARP 原生出站与分流
xmg warp status                       # 查看本地状态与最近出口缓存
xmg warp apply                        # 一键全自动极速配置并启用全局清洁出站（等价 xmg warp auto）
xmg warp enable                       # 全局接管（单栈自动放开 DNS/出站策略）
xmg warp enable routing               # 流媒体/AI 分流（按机型有效内存与 CPU 自动选 GEO 档位）
xmg warp enable routing --geo slim    # 强制档位: auto / off / slim / std / full
xmg warp geo status|update|clean      # 查看 / 刷新 / 清理 geosite.dat（官方 XTLS/Xray-rules-dat）
xmg warp test                         # 解锁与延迟测试（并刷新 .last_probe 缓存）
xmg warp export                       # 导出可直接粘贴的 Xray outbound
xmg warp menu                         # 进入 WARP 交互管理菜单

# 安全、维护、探测与生命周期
xmg firewall allow                    # 放行 22/80/443 + 当前 SSH 端口 + 已启用的代理端口（含 SS2022）
xmg firewall [status|enable|disable|reload|flush|menu]
xmg ssh [status|port|disable-pwd|enable-pwd|fail2ban|menu]
xmg maint [update|clean|vnstat|disk|ps|inspect|drop-caches|journal-limit|menu]
xmg detect [virt|mem|net|os|status]   # 虚拟化 / 内存分档 / 网络拓扑
xmg os                                # 发行版 / init / 包管理器 / 防火墙后端
xmg system                            # 查看系统状态概况摘要
xmg update [check|run|rollback|menu]  # 在线升级（原子替换 + 回滚）
xmg uninstall [run|menu] [--yes|-y]   # 安全卸载 XMG
```

> `xmg firewall allow` 会读取当前状态，把已启用的 SOCKS5 / VLESS / REALITY / SS2022 端口（含 SOCKS5 UDP）一并放行；
> NAT 机型请先用 `--external-port`（或方案级 `--vless-external-port` / `--reality-external-port` / `--ss2022-external-port`）声明映射端口。

---

## 🧪 验收

**装完即可用**，不依赖仓库（`xmg selftest` 随安装包落盘）：

```bash
xmg selftest          # 安装一致性只读自检（不安装/改配置），FAIL 时退出码 1
bash tests/acceptance.sh --selftest # 本地 helper/socket fixture 自检，无需 root、不改系统
xmg selftest -q       # 只看 FAIL / WARN
```

它按发行版自动切换断言：Debian/Ubuntu 查 `systemd` unit + drop-in、Alpine 查 `/etc/init.d/xray` + 运行级，防火墙按 ufw / iptables 分流，不为某个发行版写专用分支。

覆盖：发行版家族与 init 识别一致性 → 命令入口与模块完整性（含清单比对，能发现升级中断）→ 内核版本与配置语法 → 服务注册与运行态 → 入站端口实际监听 → 防火墙链与 IPv6 NDP → 调优持久化（systemd 走 sysctl.d，OpenRC 额外校验 `/etc/sysctl.conf` 标记块）→ DNS 可用性。

```
输出 PASS/FAIL/WARN 数值随安装与系统状态变化，以实际运行结果为准。
```

需要「从零安装 → 配置 → 启防火墙 → 卸载」的完整链路验收时，用仓库里的脚本（会真实改动系统，仅限一次性 VPS/快照）：

```bash
bash tests/acceptance.sh                  # 常规验收（不动防火墙，避免影响 SSH）
bash tests/acceptance.sh --with-firewall  # 追加防火墙启用验证（会真实启停 ufw/iptables）
bash tests/acceptance.sh --skip-core --keep  # 跳过内核下载与卸载、保留现场；安装/调优/配置仍会改系统
```

```
# 输出形如（数值随环境与实际安装状态变化）
PASS=<运行时计数>  FAIL=<运行时计数>  SKIP=<环境相关计数>
```

仓库单元测试与 100 分自动化工程质量门禁（开发 / CI 环境）：

```bash
bash tests/run.sh     # 全量单元测试
bash tests/score.sh   # 5 维度 100 分质量门禁（支持 --skip-tests）
```

---

`--with-firewall` 会真实启停主机防火墙；`--skip-core` 只跳过 Xray 内核下载/安装，不会使脚本变成只读；`--keep` 跳过卸载并保留安装现场，临时日志目录仍由退出 trap 清理。`--selftest` 仅运行本地 helper/socket fixtures，不需要 root、不安装服务或更改系统；它不等同于仓库内完整 acceptance。

---

## 💻 适配环境

- **操作系统**：Debian 11/12+、Ubuntu 20.04+、Alpine 3.16+（OpenRC）
- **硬件规格**：0.5C / 215M 极低内存机器至多核高配机型（调优参数按内存四阶 + 有效核数自适应；容器内按 cgroup 内存/CPU 配额判定，不看宿主可见值）
- **CPU 架构**：x86_64 / aarch64 / armv7l / armv6l / armv5l / i386 / mips(含 le/64) / riscv64 / ppc64(le) / loong64 / s390x，按官方发布包命名自动映射
- **虚拟化架构**：KVM、OpenVZ (OVZ)、LXC、Docker，涵盖常规 VPS 与 NAT 玩具鸡
- **网络栈**：纯 IPv4、纯 IPv6（自适应 IPv6 DoH）、IPv4/IPv6 双栈、NAT 端口映射机型
  - 单栈自适应：纯 IPv4 不写 `::1` 上游、不下发 `ip6tables` 规则；纯 IPv6 自动切 IPv6 DoH 与 `queryStrategy: UseIPv6`
  - 双栈：防火墙按协议族分别建链，IPv6 侧强制放通 NDP（133-136）与 DHCPv6（546），避免默认 DROP 打断邻居发现
  - NAT64：内置 RFC 7050 主动探测（`ipv4only.arpa`），识别到 NAT64 时不按纯 IPv6 处理
  - NAT 端口映射：外部公网端口无法从本机可靠探测，用 `--external-port` 显式声明后用于客户端分享链接；未声明时体检/链接会提示
  - 单栈 + WARP：隧道带来对端协议族时，全局接管模式下自动把 DNS/出站策略从 `UseIPv6` 放开为 `UseIP`（否则纯 IPv6 机器即便有 WARP IPv4 出口也只查 AAAA，IPv4-only 站点仍不可达）；停用 WARP 时收回
  - WARP 出站栈矩阵：`allowedIPs` / `remoteDNS` / `targetStrategy` 按「主机栈 × 隧道实际分配地址族」同源下发。隧道只有 IPv4 时不声明 `::/0`、`targetStrategy` 锁 `UseIPv4`（解析出 AAAA 却找不到 peer 会直接失败）；双栈隧道配纯 IPv6 主机时强制 `UseIPv4`，把隧道的 IPv4 出口真正用起来。四种入站（SOCKS5 / VLESS+TLS / REALITY / SS 2022）共用同一份出站配置
  - WARP 兜底放行：`freedom` 出站的 `finalRules` 末尾固定追加 `{"action":"allow"}` —— 官方默认策略会屏蔽来自 VLESS 等入站的私有/保留地址段，缺兜底时 WARP 内网段（`172.16.0.0/12`）、回环段会被静默黑洞且不留日志

### WARP 分流的地理数据分档

分流模式（`warp enable routing`）默认按机型自动选档，而不是一律加载全量 geosite：Xray 在配置解析期会把 dat 整文件读入（v25）或按标签流式扫描（v26），低内存机的真实风险是加载峰值，不是常驻 matcher（13 个标签约 790 条域名，常驻 <1MB）。

判据用**有效内存**（`min(总内存, 可用内存 × 1.25)`），与 `GOMEMLIMIT` 同一口径：512MB 机器跑着其他服务、只剩 218MB 可用时按 272MB 判档，不会因为标称值够大就多加载 5 个标签。

| 有效内存 | 有效 CPU | 档位 | 数据文件 | 规则 |
| --- | --- | --- | --- | --- |
| ≤128MB（含 80MB 机型） | 任意 | `off` | 不下载 | 57 条内置硬编码域名 |
| 129–256MB | ≥0.5C | `slim` | geosite.dat | 硬编码 + 4 标签（openai/anthropic/google-gemini/netflix） |
| 257–512MB | ≥0.5C | `std` | geosite.dat | 硬编码 + 9 标签 |
| >512MB | ≥0.5C | `full` | geosite.dat | 硬编码 + 13 标签 |

- CPU ≤0.5C 降一档，≤0.2C 直接降到 `slim`（dat 扫描是启动期 CPU 密集操作）
- 地理数据只从官方 `XTLS/Xray-rules-dat` 获取 `geosite.dat.gz` 与 SHA256 文件，校验通过后落盘 `/usr/local/share/xray/geosite.dat`；不使用 v2fly 或其他第三方镜像，官方文件下载/校验失败时降级为内置硬编码域名
- **没下过地理数据时**：`warp enable routing` 会先按档位尝试下载（off 档跳过），下载失败/超时/校验不通过都只告警不阻断，规则退化为 57 条硬编码域名，AI 与主流流媒体照常走 WARP；`off` 档不会下载任何数据，零磁盘零加载开销
- `domainStrategy` 默认 `AsIs`：规则全是域名，不做 IP 匹配，避免每条未命中连接多做一次 DNS 解析
- 四层兜底：dat 缺失/损坏 → 硬编码；`xray run -test` 失败 → 自动去掉 geosite 重试一次并把生效档位降为 `off`；规则未命中 → `direct`（`outbounds[0]`，不绕路也不阻断）；端点不可达 → `xmg warp test` 显式暴露
- SSH 不经过 Xray，分流规则永远不会影响登录

---

## 🏔 Alpine / OpenRC 支持

Alpine 没有 systemd、没有 apt、默认 shell 是 busybox ash，因此 XMG 在启动时先做一次「发行版 / init / 包管理器」探测，再按后端分流。systemd 路径的行为与改造前完全一致。

| 能力 | Debian / Ubuntu (systemd) | Alpine (OpenRC) |
| --- | --- | --- |
| 包管理 | `apt-get` | `apk add --no-cache` |
| 服务控制 | `systemctl` | `rc-service` / `rc-update` |
| Xray 服务注册 | `xray.service` + drop-in 覆盖 | `/etc/init.d/xray`（内建按机型计算的 `GOMEMLIMIT` / `GOMAXPROCS` / `rc_ulimit`） |
| 内核安装 | 官方 `install-release.sh` | 内置原生安装（官方脚本硬校验 systemd，且不识别 apk） |
| 防火墙 | UFW | iptables 私有链 `XMG-IN` + `xmg-firewall` 开机重放（按协议族分别下发，IPv6 自动放通 NDP/DHCPv6） |
| 日志限制 | journald 限容 | 无 journald，提示配合 logrotate |
| 加密 DNS | systemd-resolved `DNSOverTLS` | `unbound` 的 `forward-tls-upstream`（853） |
| 系统调优 | `/etc/sysctl.d` 自动加载 | 写入 `sysctl.d` 并同步 `/etc/sysctl.conf` 标记块 |
| time sync | `timedatectl` + chronyd | `/etc/timezone` + chronyd / busybox ntpd |

### Alpine 安装步骤

Alpine 默认没有 bash，安装前先补齐（`install.sh` 自身需要 bash）：

```bash
apk add --no-cache bash curl
curl -fsSL https://raw.githubusercontent.com/AVA-2568/xmg/main/install.sh | bash
```

安装完成后确认识别结果：

```bash
xmg os
# 发行版 : Alpine Linux v3.20
# ID     : alpine (family=alpine, ver=3.20.3)
# Init   : openrc
# 包管理 : apk
```

### Alpine 上的常用流程

```bash
xmg doctor                 # 体检卡片会多一行 [系统] 发行版/Init/包管理
xmg core install           # 走内置下载安装，写入 /etc/init.d/xray（含 GOMEMLIMIT / rc_ulimit）
xmg proxy apply --reality on --reality-port 8443 --reality-sni auto   # REALITY 方案
# 如改配 VLESS+TLS，先用 xray vlessenc 生成一组匹配值，再成对传入；旧节点须重新配置：
xmg proxy apply --vless on --vless-encryption '<客户端 encryption>' --vless-decryption '<服务端 decryption>' --vless-domain 'proxy.example.com'
xmg firewall allow         # 放行 22/80/443 + 当前 SSH 端口 + 已启用的代理端口（含 SS2022）
xmg firewall enable        # 启用（自动保证 SSH 端口已放行）
xmg tune auto              # 一键推荐调优 (BBR+FQ + 网络分档写入 sysctl.d & sysctl.conf 标记块 + 时间同步)
```

> 注意：Alpine 的 `iptables` 后端依赖内核模块（`ipt_state` / `nf_conntrack`）。OpenVZ 等受限容器可能无法加载，此时命令会明确报错而不是静默失败。

---

## ⚠️ 免责声明

1. 本项目（"xmg"）仅供**教育、科学研究及个人安全测试**之目的。
2. 使用者在下载或使用本项目代码时，必须严格遵守所在地区的法律法规。
3. 对任何滥用本项目代码导致的行为或后果均不承担任何责任。
4. 本项目不对因使用代码引起的任何直接或间接损害负责。
5. 建议在测试完成后 24 小时内删除本项目相关部署。
