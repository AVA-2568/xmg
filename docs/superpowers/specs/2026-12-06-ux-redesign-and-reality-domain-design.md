# XMG 交互体验重构与 REALITY 域名更换闭环设计

日期：2026-12-06
状态：待审批（Draft for Approval）

---

## 1. 背景与意图（Intent & Why）

XMG 当前的底层引擎（`state.env` 两阶段原子事务、低内存 `GOMEMLIMIT` 自适应、Alpine/OpenRC 与 systemd 双栈抽象、WARP 原生出站、地区化无 CDN REALITY 源站池与探针）工程质量可靠，但**用户交互层长期沿用“模块文件直接平铺 + 串行 `read` 问答”模式**，导致日常使用体验严重拖累核心能力：

1. **首屏与入口心智错位**：直接执行 `xmg` 默认进入每 3 秒清屏刷新的只读监控画面（[monitor.sh](file:///e:/WK/xmg/lib/monitor.sh)），既看不到当前启用的代理方案/端口与 WARP 状态，也没有首次装完后的开箱引导；用户必须手动按 `m` 才能进主菜单。
2. **顶层菜单臃肿且职能重叠**：[menu.sh](file:///e:/WK/xmg/lib/menu.sh) 按 [xmg.files](file:///e:/WK/xmg/xmg.files) 清单顺序机械展开 14 个菜单项，把 [core.sh](file:///e:/WK/xmg/lib/core.sh)（核心架构引擎）和 [xray.sh](file:///e:/WK/xmg/lib/xray.sh)（Xray 服务管理）拆成两个都带安装/状态查看的顶层入口；高频日常操作与低频救火/开发者操作混在同一层级，且主菜单完全没有状态摘要。
3. **表单交互反人类**：[proxy.sh](file:///e:/WK/xmg/lib/proxy.sh) 进菜单即先打印完整分享链接把菜单顶出小屏终端，菜单项拆成 12 条；配置/修改全部依赖连续串行 `read`（REALITY 一次连续问 9 项），改一个端口也要重敲 8 次回车，中途无法返回或保存；SOCKS5 交互修改未回填既有用户名。
4. **REALITY 域名无法便捷更换**：虽然 [proxy.sh](file:///e:/WK/xmg/lib/proxy.sh) 已内置 JP/SG/HK/US 四区无 CDN 镜像站池与 TLS 1.3 + HTTP/2 探针，但**交互菜单没有“更换/重测伪装域名”入口**；只要 REALITY 处于已启用态，重进向导也不会再触发优选；且 CLI 只传 `--reality-sni <新域名>` 时，若旧 `PROXY_REALITY_DEST` 不是那两个历史默认值，不会同步更新，容易造成 SNI 与回落目标错配。
5. **关键链路断档**：`xmg selftest` 与 `xmg warp geo` 缺少菜单入口；配置完代理后缺少自动检测防火墙并提示放行端口的联动；主菜单缺少一站式“新机一键开局”串联流程。

本次改造的目标是：**在不推翻既有底层状态层/CLI 契约、不引入任何外部依赖的前提下，把交互层彻底重塑为“任务导向控制台 + 轻量统一交互原语 + REALITY 换域名全闭环 + 高低频分层”的顺手工具**。

---

## 2. 目标、非目标与反目标

### 目标（Goals）
- **首页即用、状态一目了然**：运行 `xmg`（无参数）直接进入带顶部紧凑实时摘要卡片的**主控制台首页**；未部署环境置顶高亮「一键开局向导」，已部署环境直接展示核心系统、Xray、代理节点、WARP、防火墙状态。
- **结构去臃肿、任务聚合**：主控制台收敛为 **7 个任务域 + 快捷操作（开局向导 / 实时监控 / 刷新 / 退出）**，合并 `core`+`xray`、`doctor`+`selftest`，将低频维护/危险/开发者功能折叠至二级面板。
- **可中断、可单改的纯 Bash 交互体验**：在 [common.sh](file:///e:/WK/xmg/lib/common.sh) 补齐统一输入原语（`q`/`0` 取消、明确默认值），将已有代理修改改为**属性摘要卡片点选单项修改**。
- **REALITY 域名更换全闭环**：无论从终端面板还是 CLI（新增 `xmg proxy reality-sni` 及 `--exclude` 能力），用户都能：**① 一键切换至同区下一个可用候选（自动排除当前域名） ② 按地区测速查看候选池全部延迟与合规状态并按序号选择 ③ 自定义输入并即时验真**；提交后自动联动更新 `target` (`dest`) 并回显最新 `vless://` 分享链接。
- **端到端开箱闭环**：一键开局串通「装内核 → 配代理 → 放行对应防火墙端口 → 输出分享链接与参数卡片」；补全 WARP 菜单的 GEO 分流管理与 `selftest` 面板入口。
- **完整向后兼容**：保留所有已有 CLI 子命令语义（`xmg monitor`、`xmg proxy apply`、`xmg core`、`xmg warp` 等）、保留 `lib/*.sh` 的 `# XMG_MENU_LABEL:` 与 `xmg_*_menu()` 导出契约，保证已有 34 个测试集平滑演进与通过。

### 非目标（Non-Goals）
- 不重写或替换 `state.env` / `render.sh` 原子配置生成引擎与 JSON Schema。
- 不引入 `dialog` / `whiptail` / `fzf` / `python` / `jq` 作为强依赖。
- 不新增新的代理传输协议（如 Trojan/Hysteria2 等），聚焦现有 SOCKS5 / VLESS+XHTTP+TLS / VLESS+XHTTP+REALITY 三种入站与 WARP 出站的体验打磨。
- 不修改现有非交互 CLI 的退出码约定（`0` 成功、`2` 校验/参数错误、`3` 内核校验失败、`4` 运行失败）。

### 反目标（Anti-Goals — 即使功能可用也视为失败）
- 禁止使用 `dialog` 全屏 TUI 劫持终端缓冲区，导致用户无法在 SSH 窗口中直接选中复制 `vless://` 链接或查看报错上下文。
- 禁止在低配机（0.5C / 215MB RAM / Alpine BusyBox）引入高内存开销或频繁子进程 fork 的菜单重绘循环。
- 禁止为了精简菜单而破坏 `xmg_menu_discover_modules` 或已有测试依赖的函数名与子命令路由。

---

## 3. 约束条件（Constraints）

1. **运行环境**：纯 Bash 4.4+，必须同时兼容 Debian/Ubuntu（systemd + ufw/apt）与 Alpine Linux（OpenRC + BusyBox + iptables/apk），保持低内存与极少外部命令调用。
2. **清单与安装自包含**：所有新增或变更文件必须遵循 [xmg.files](file:///e:/WK/xmg/xmg.files) 清单与 [install.sh](file:///e:/WK/xmg/install.sh) 允许路径规则（`xmg`、`lib/*.sh`、`xmg.files`、`templates/*.json`）。
3. **测试兼容性约束**：
   - [test_entrypoint.sh](file:///e:/WK/xmg/tests/cases/test_entrypoint.sh)、[test_doctor.sh](file:///e:/WK/xmg/tests/cases/test_doctor.sh)、[test_firewall.sh](file:///e:/WK/xmg/tests/cases/test_firewall.sh)、[test_ssh.sh](file:///e:/WK/xmg/tests/cases/test_ssh.sh)、[test_tune_oom_guard.sh](file:///e:/WK/xmg/tests/cases/test_tune_oom_guard.sh)、[test_lifecycle_update_rollback.sh](file:///e:/WK/xmg/tests/cases/test_lifecycle_update_rollback.sh)、[test_uninstall_safety.sh](file:///e:/WK/xmg/tests/cases/test_uninstall_safety.sh) 校验了各模块头部的 `# XMG_MENU_LABEL:` 及 `xmg_menu_discover_modules` 静态发现结果，**必须继续保留原标签与函数名**。
   - [test_monitor.sh](file:///e:/WK/xmg/tests/cases/test_monitor.sh) 校验 `xmg_monitor_draw` 输出与 `xmg_monitor_loop` 的 `q`/EOF 行为，**必须保持兼容**（仅把无参 `xmg` 默认入口改为进主控制台，而 `xmg monitor` 与面板快捷键 `m` 仍调 `xmg_monitor_loop`）。
   - [test_cli_facade.sh](file:///e:/WK/xmg/tests/cases/test_cli_facade.sh) 校验所有顶层子命令路由与 `help` 文本，不得破坏。
   - `tests/run.sh` 在同一个 shell 顺序 `source` 多个测试文件，任何新全局函数或状态变量不得污染后续用例。
4. **安全红线**：`status`、`status --json`、摘要卡片与日志绝不回显明文密码（`PROXY_SOCKS_PASS`）与私钥（`PROXY_REALITY_PRIVATE_KEY`）。

---

## 4. 方案对比与选型（Approaches）

我们评估了三条可行路径并淘汰弱方案：

1. **方案 A：仅做局部修补**
   - *做法*：保留现有 `menu.sh` 14 项平铺和 `xmg` 默认进 `monitor`，仅在 `xmg_proxy_menu` 增加第 13 项“更换 REALITY 域名”，把串行 `read` 稍微美化。
   - *权衡*：改动量小，但首页误导、核心菜单分裂、`proxy`/`warp` 菜单冗长、无法单项改配置、缺开箱串联等主要体验问题全部保留。**舍弃**。
2. **方案 B：任务导向控制台重构 + 纯 Bash 轻交互组件 + REALITY 域名闭环（最终选定）**
   - *做法*：保留底层 `state.env`/`render.sh` 与原有 CLI 契约不变，在交互层将入口改为带 5 行摘要卡片的任务导向主控制台，新增统一纯 Bash 输入原语、属性卡片单项编辑、一键开局向导以及完整 REALITY 换域名子系统，并同步补齐 `xmg proxy reality-sni` CLI 与防火墙/WARP 联动。
   - *权衡*：改动跨多个 `lib/*.sh` 的菜单与交互函数，需编写/更新配套单元测试；但零新外部依赖、完美保住 215MB 低配与 Alpine 兼容性，是唯一能彻底扭转体验的路径。**选定**。
3. **方案 C：引入外部 TUI 框架（`dialog` / `whiptail` / `fzf`）**
   - *做法*：借助外部全屏 curses 工具画框。
   - *权衡*：与项目零外部重依赖原则冲突，且全屏重绘覆盖终端历史，使 SSH 用户难以直接选中复制 `vless://` 链接。**淘汰**。

---

## 5. 详细设计

### 5.1 统一纯 Bash 交互原语（[lib/common.sh](file:///e:/WK/xmg/lib/common.sh)）

所有菜单与向导统一复用一组轻量化、零重依赖交互辅助函数（同时允许测试通过覆写函数或 stdin 管道驱动）：

1. **`xmg_ui_banner <标题> [副标题]`**：统一清屏（仅在交互 TTY 且未设置 `XMG_NO_CLEAR=1` 时清屏）并绘制标准分隔头，控制总高度以适配常见 24×80 SSH 窗口。
2. **`xmg_ui_prompt_input <变量名> <提示语> [默认值] [allow_empty:0|1]`**：
   - 通过 `/dev/tty` 或 stdin 读取，提示格式统一为 `提示语 [当前/默认: xxx] (输入 q 取消): `（无默认值时不显示默认框；密码/密钥场景使用 `xmg_ui_prompt_secret` 或脱敏显示 `已设置(****)`）。
   - 返回码语义明确：`0` 表示确认并写入 `<变量名>`（空回车自动采用默认值）；`1` 表示用户输入 `q` / `Q` 或遇到 EOF 主动取消，调用方安全返回上一级，**绝不把取消动作误当成空字符串提交**。
   - 替换之前 `_xmg_read` 在命令替换 `$(_xmg_read ...)` 中丢失退出码与难以区分“取消 vs 空输入”的问题（`_xmg_read` 保留作兼容封装，内部仍可用或供已有调用渐进迁移）。
3. **`xmg_ui_confirm <提示语> [default:N|Y]`**：兼容既有 `xmg_confirm`（默认 `[y/N]`），增加支持 `[Y/n]` 默认确认场景用于流畅的向导步骤。
4. **`xmg_ui_has_interactive_tty`**：判定标准输入输出是否为交互终端（或测试模式），避免非交互管道卡死。

---

### 5.2 入口路由与主控制台首页（[xmg](file:///e:/WK/xmg/xmg)、[lib/menu.sh](file:///e:/WK/xmg/lib/menu.sh)、[lib/monitor.sh](file:///e:/WK/xmg/lib/monitor.sh)、[lib/system.sh](file:///e:/WK/xmg/lib/system.sh)）

#### 5.2.1 入口行为调整
- [xmg](file:///e:/WK/xmg/xmg) 无参数执行时，默认子命令从 `monitor` 调整为 `menu`（`local sub="${1:-menu}"`），直接打开**主控制台首页**。
- `xmg monitor` 子命令、以及在主控制台按 `m` 均继续进入 `xmg_monitor_loop`（并同步补充展示已启用的代理端口监听与 WARP 简明状态，同时保留 `XMG Monitor (Real-Time)`、`[q]`、`22/SSH` 等 [test_monitor.sh](file:///e:/WK/xmg/tests/cases/test_monitor.sh) 断言字段）。
- `xmg_usage` 更新说明：`xmg` 默认进入管理控制台，`xmg monitor` 启动实时监控。

#### 5.2.2 首页状态摘要与分组菜单设计
[lib/menu.sh](file:///e:/WK/xmg/lib/menu.sh) 在保留 `xmg_menu_discover_modules` 静态扫描与缓存机制（满足 `test_entrypoint.sh`、`test_doctor.sh`、`test_review_regression.sh`）的同时，将用户可见主菜单升级为**顶部紧凑状态摘要卡片 + 任务分组菜单**：

1. **顶部紧凑状态摘要卡片**（调用 `xmg_system_refresh_basic`、只读读取 `state.env` 与进程/服务态，不触发外网探测，确保秒开）：
   - `系统`：发行版摘要（如 `Debian 12 (KVM)`） | 内存已用/总量与百分比 | 1 分钟负载
   - `内核`：Xray 版本与运行状态（`running` / `stopped` / `未安装`） | BBR 状态 | 防火墙状态（`ufw/iptables 运行中` 或 `未启用`）
   - `代理`：**支持多代理并行逐行展示**，把所有已启用方案按协议分别列出端口、监听态（`[监听中]` / `[未监听]`，直接复用零 fork 的 `/proc/net/tcp{,6}` 探测）与核心标识：
     - 例（并行运行中）：
       - `代理 : REALITY   :8443 [监听中] (SNI: ftp.jaist.ac.jp)`
       - `       VLESS+TLS :443  [监听中] (域名: example.com)`
     - 若全部未启用，则单行提示 `代理 : 未配置任何代理节点（推荐执行 [w] 一键开局）`
   - `WARP`：已启用时显示 `全局模式/分流模式 [运行态] (geo档位)`；未启用显示 `未启用`
   - 同步增强 [monitor.sh](file:///e:/WK/xmg/lib/monitor.sh) 的 `xmg_monitor_draw`：除保留原有 `SSH / 80 / 443` 检测（兼容 `test_monitor.sh`）外，动态追加展示当前已启用的非 80/443 代理端口（如 `8443/REALITY`、`1080/SOCKS5`）与 WARP 状态，避免多代理并行时实时监控盲区。
2. **围绕「代理配置 + VPS 维护」双主线收敛分组菜单**（不再平铺 14 项）：
   - **【代理配置与出站】**
     - `1. 节点代理管理` → `xmg_proxy_menu`（REALITY / VLESS+TLS / SOCKS5 配置、换 REALITY 域名、查看链接）
     - `2. WARP 出站与分流` → `xmg_warp_menu`（全局出口 / AI流媒体分流 / GEO 数据）
     - `3. 内核与 Xray 服务` → 新增聚合菜单 `xmg_menu_core_xray`（安装/切换版本、启停日志、机型同步）
   - **【VPS 维护与安全】**
     - `4. 防火墙与 SSH 安全` → 新增聚合菜单 `xmg_menu_security`（端口放行、防火墙开关、SSH 加固 / fail2ban）
     - `5. 系统与网络调优` → `xmg_tune_menu`（含新增**一键应用本机推荐优化**、BBR、内存缓冲分档、DNS、Swap）
     - `6. 体检自检与日常维护` → 新增聚合菜单 `xmg_menu_vps_ops`（`doctor` 健康诊断、`selftest` 一致性自检、系统更新、深度清理、磁盘与流量、进程排查）
   - **底部快捷操作栏**：
     - `w`：**一键开局向导**（当未安装内核或未配置任何代理时，在菜单顶部同时显式高亮提示 `[w] 🚀 首次使用？运行一键开局向导`）
     - `m`：进入实时监控刷屏（`xmg_monitor_loop`）
     - `u`：**XMG 自身更新与卸载**（低频工具不占主编号，点进聚合子菜单 `xmg_menu_self_mgmt` 执行升级/回滚/卸载）
     - `r`：强制刷新首页状态（`xmg_system_refresh_all force`）
     - `0` / `q`：退出面板
   - **动态插件兜底**：`xmg_menu_discover_modules` 仍照常执行；若检测到 `lib/` 下存在不属于以上内置聚合的第三方自定义 `# XMG_MENU_LABEL` 模块，自动追加在 `7+` 序号，不丢失扩展性。

---

### 5.3 一键开局向导（`xmg_onboarding_wizard`，入口 `xmg wizard` 及首页 `w`）

针对新机装完不知道从何下手的痛点，提供一条龙串行闭环（每步支持跳过既有已就绪项，不覆盖用户已有配置除非确认）：

```
步骤 1/4 [内核检查] → 检测 xray 二进制是否存在；缺失则按默认/可选通道(stable/preview)自动安装
步骤 2/4 [网络/系统基础建议] → 提示是否顺手开启 BBR+FQ 与当前机型内存调优（默认 Y，可跳过）
步骤 3/4 [选择并部署代理方案] →
  - 1. VLESS + XHTTP + REALITY (免证书，推荐；自动优选同区域名 + 自动生成 UUID/密钥对)
  - 2. VLESS + XHTTP + TLS (需自有域名，支持 ACME 或 Cloudflare Full 自签证书)
  - 3. SOCKS5 (仅用户名密码认证，可选 127.0.0.1 或公网)
  -> 原子校验并启动 Xray
步骤 4/4 [端口联动与输出节点] →
  - 检测防火墙（ufw 或 XMG-IN）是否已启用；若已启用且新代理端口未放行，一键提示并放行
  - 若当前未启用防火墙，友好提示可稍后在「4. 防火墙与 SSH 安全」一键启用（避免首次贸然开墙锁死非标 SSH）
  - 直接打印最终参数摘要与可复制的 vless:// 分享链接
```

---

### 5.4 节点代理面板重构与“属性卡片单项编辑”（[lib/proxy.sh](file:///e:/WK/xmg/lib/proxy.sh)）

#### 5.4.1 代理主面板瘦身与多代理并行视图（从 12 项 + 刷屏输出 → 紧凑状态表 + 6 项核心操作）
进入 `xmg_proxy_menu` 时：
- **顶部仅输出紧凑协议状态表**（每协议 1 行，**支持 SOCKS5 / VLESS+TLS / REALITY 同时开启并行展示**，不再打印完整 `vless://` 链接和长篇解释）：
  - `REALITY`  ：`已启用` | `0.0.0.0:8443` (外映射 `20002` 或 `-`) | `[监听中]` | `SNI: ftp.jaist.ac.jp` | `path: /xhttp`
  - `VLESS+TLS`：`已启用` | `0.0.0.0:443`  (外映射 `-`) | `[监听中]` | `域名: example.com (acme)` | `path: /`
  - `SOCKS5`   ：`未启用` / `已启用` ...
- **菜单选项精简为 6 项**：
  1. `查看分享链接与客户端参数`（**多代理并行时默认一次汇总输出全部已启用协议的链接与参数卡片**：如同时启用则先后列出 REALITY 链接、VLESS CDN + Direct 两条链接、SOCKS5 摘要，并支持按需单选只看某协议；若本机存在 `qrencode` 可选打印终端 ANSI 二维码）
  2. `配置 / 修改 VLESS + REALITY (免证书)`
  3. `更换 REALITY 伪装域名 (自动切换 / 测速挑源 / 手动验真)`
  4. `配置 / 修改 VLESS + XHTTP + TLS`
  5. `配置 / 修改 SOCKS5 代理`
  6. `启停或管理高级项`（二级子菜单：停用 SOCKS5 / 停用 VLESS / 停用 REALITY / 重新生成密钥对(保存入配置或仅打印) / 导出状态文件到 `state.export.env` / 修改全局 NAT 公网地址 `PROXY_PUBLIC_HOST`）
  0. `返回`

#### 5.4.2 多代理并行协同保护（Coexistence Guarantees）
当 `REALITY`、`VLESS + XHTTP + TLS`、`SOCKS5` 中任意 2 个或 3 个同时运行时，交互与执行层必须满足以下协同规则：
1. **变更隔离、绝不互相覆盖**：配置/修改/更换 REALITY 域名/停用任一方案时，只更新该方案自身的参数键并全量重渲染 `config.json`（保留其余已启用入站），不会意外关闭、重置端口或覆盖另一并行协议的 `UUID` / `path` / `external_port`。
2. **智能推荐不冲突默认端口 + 实时冲突拦截**：
   - 在新增或修改端口时，交互输入层即时检查其余已启用方案的端口（如 VLESS 已占用 `443`，向导推荐 REALITY 使用 `8443`；若 `443` 被 REALITY 占用，新增 VLESS 时推荐空闲备用端口如 `8443` / `2053` / `2083`）；
   - 一旦用户输入了与另一已启用协议相同的端口，**当场提示冲突并要求重输**，无需填完整个表单到末尾校验才失败退回。
3. **NAT 多映射与公网地址语义隔离**：
   - 编辑 VLESS 仅读写 `PROXY_VLESS_EXTERNAL_PORT`，编辑 REALITY 仅读写 `PROXY_REALITY_EXTERNAL_PORT`，两者互不覆盖；
   - 在属性卡片与向导中显式区分：`PROXY_VLESS_DOMAIN`（用于 VLESS+TLS 的 SNI 与 CDN 域名）与 `PROXY_PUBLIC_HOST`（用于 REALITY 及直连节点的 VPS 公网 IP/直连域名，明确提示“**若 VLESS 走了 Cloudflare CDN，切勿把套了小黄云的 CDN 域名填入 `PROXY_PUBLIC_HOST`，否则会污染并行 REALITY 节点的连接地址**”）。
4. **防火墙多端口批量体检与联动**：
   - 一键开局、新增并行节点、或修改任意入站端口后，统一检查**所有当前已启用方案**（SOCKS/VLESS/REALITY）的监听端口是否均已放行；有缺失时一次列出全部未放行端口并提示一键同步放行。
5. **独立 UUID 可选与显式提示**：
   - 保留底层自举兜底（CLI 单独启用且留空时允许补齐），但在交互属性卡片和向导中分别展示 `PROXY_REALITY_UUID` 与 `PROXY_VLESS_UUID`，修改任一方仅影响本协议。

#### 5.4.3 从“连环 9 问”改为“新增简版向导 + 已有配置属性卡片点选修改”
- **首次启用某协议时**：走极简向导——默认自动填充 `监听地址`（随单双栈自动选 `0.0.0.0`/`::`）、`UUID`（自动生成）、`path`（`/xhttp` 或 `/`）、`mode`（`auto`）、`REALITY SNI/dest`（自动测速优选）、`密钥对/shortId`（自动生成）；默认只让用户确认或回车跳过 **端口** 和 **伪装域名/自有域名**（NAT 机额外提示公网地址/外部映射端口），3 步内即可上线！
- **修改已启用协议时**：进入**属性编辑卡片**，直接列出当前参数编号：
  ```text
  ---- 修改 REALITY 配置 (输入序号修改单项, s 保存应用, q 放弃) ----
   1) 监听端口      : 8443
   2) 监听地址      : 0.0.0.0
   3) 伪装域名(SNI) : ftp.jaist.ac.jp  [进入换域名面板]
   4) 回落目标(dest): ftp.jaist.ac.jp:443
   5) 传输路径(path): /xhttp
   6) 传输模式(mode): auto
   7) UUID          : 11111111-...  (输入 new 自动重生成)
   8) NAT 外部端口  : (未设置)
   9) 公网地址      : (自动探测)
  [s] 保存并应用变更   [d] 停用此协议   [0/q] 返回不保存
  ```
  - 所有编辑暂存在局部变量，按 `s` 才一次性执行 `xmg_proxy_apply` 原子校验提交；
  - 若端口发生变更且检测到防火墙已开启，提示是否同步放行新端口；
  - 修改 `SOCKS5` 时正确回填当前 `PROXY_SOCKS_USER`（解决现有代码硬编码 `""` 的 bug），密码框提示 `留空保持原密码不变`（新建时才强制输入 ≥8 位密码）。

---

### 5.5 REALITY 域名更换与测速选源闭环（[lib/proxy.sh](file:///e:/WK/xmg/lib/proxy.sh)）

这是本次重点补齐的核心能力，覆盖**“前一个域名失效/被限流/被墙时用户怎么换”**的所有场景：

#### 5.5.1 底层能力增强与 Bug 修复
1. **修复 `xmg_proxy_apply` 中 SNI 与 `dest` 同步 Bug**（[lib/proxy.sh](file:///e:/WK/xmg/lib/proxy.sh) 第 264、342–351 行附近）：
   - 在 `_xmg_stage_param` 覆写草稿之前，先读取旧的 `_prev_sni`（`xmg_state_get PROXY_REALITY_SNI ""`）与旧的 `_prev_dest`（`xmg_state_get PROXY_REALITY_DEST ""`）。
   - 当用户传入 `--reality-sni <new>` 但未传 `--reality-dest` 时：只要 `_prev_dest` 为空、等于历史默认值（`mirrors.ocf.berkeley.edu:443` / `www.microsoft.com:443`）、**或者等于旧主 SNI 推导值 `${_prev_sni%%,*}:443`**，就自动把 `PROXY_REALITY_DEST` 同步更新为 `${_first_new_sni}:443`。仅当用户曾显式将 `dest` 设为独立于旧 SNI 的自定义回落目标时才予以保留并输出明确提示。
2. **扩展 `xmg_proxy_reality_auto_target [region_override] [exclude_csv]`**：
   - 新增第二个可选参数 `exclude_csv`（逗号分隔的需跳过域名列表），在不改变单参数调用兼容性的前提下，支持在优选时跳过当前正在使用或已被拉黑的域名；
   - 第一阶段（当前地区池）与第二阶段（跨区降级 US 池，若当前已是 US 且 US 池全被排除/不可用，则允许兜底探测其余地区池 JP/SG/HK，确保总能给出可用的替代源，仅当所有网络探测均失败时才回退静态默认并打印告警）。
3. **新增结构化池测速函数 `xmg_proxy_reality_probe_pool [region_override]`**：
   - 遍历指定地区候选池，复用 `_xmg_proxy_reality_probe_domain` 逐一实测（支持并行或短超时探测，总耗时控制在数秒内；单测模式下 `XMG_TEST_MODE=1` 支持测试桩模拟），输出结构化结果行：
     `domain|ok(1/0)|ms|country|reason`
   - 失败原因可读化：`gfw_blocked`（命中被墙高危名单）、`cdn`（检测到共享 CDN 响应头）、`redirect_or_http`（非 2xx 如 301/302/403）、`no_tls13_h2`（不支持 TLS1.3+H2 或 X25519）、`timeout`（连接超时）。
4. **新增公共域名诊断函数 `xmg_proxy_reality_check_domain <domain>`**：
   - 供交互面板“手动输入自定义域名”和 CLI 复用的单域名验真函数，直接返回可读状态与详尽告警（是否 GFW 黑名单、是否套共享 CDN、HTTP 状态码、TLS1.3/H2/X25519 与证书链长度、延迟 ms）。

#### 5.5.2 交互换域名面板（`xmg_proxy_reality_domain_menu`）
无论从代理主菜单 `3` 还是属性编辑页 `3` 进入，入口与执行均遵守以下规则：
- **未启用前置保护（设计定案）**：若从代理主菜单 `3` 进入时 `PROXY_REALITY_ENABLED != 1`，面板提示“当前 REALITY 尚未启用”，并询问 `[Y/n] 是否立即进入配置并启用 REALITY?`（确认则直接跳转到 REALITY 极简向导，取消则返回代理面板），**绝不静默修改未启用状态或意外自动开启入站**。
- **状态头**：当前 `SNI`、当前 `target(dest)`、当前判定地区（默认取 VPS 地区，支持 `[g]` 临时切换地区池浏览 `JP / SG / HK / US`）。
- **四条直接操作路径**：
  - `a`：**一键切换至下一个可用源**：调用 `xmg_proxy_reality_auto_target "$cur_region" "$cur_sni"`，自动排除当前生效域名，找到最优替代后展示目标域名并直接确认/应用。
  - `t`：**查看并测速候选池（选序号即换）**：运行 `xmg_proxy_reality_probe_pool "$cur_region"`，打印带 `[当前]` 标记、延迟 ms、TLS/CDN 检测结果的编号清单（如 `1..6`），用户直接输入序号即可选中切换。
  - `c`：**手动输入自定义域名（即时验真）**：用户输入域名后立刻调用 `xmg_proxy_reality_check_domain` 实测；
    - 若完全合规：展示延迟与检测通过摘要，确认后应用；
    - 若命中 GFW 黑名单 / 共享 CDN / 跳转 / 不通：明确列出具体风险和原因，提供 `[1] 重新输入 / [2] 查看推荐候选池 / [3] 我已知晓风险仍强制使用`（避免死板拦截导致极端场景无路可走）。
  - `g`：**切换测速地区池**：在 `JP / SG / HK / US` 之间切换（解决某些欧洲/冷门机房或需要跨区选源的场景）。
- **换完即闭环**：一旦确认目标域名 `new_sni`，自动执行 `xmg_proxy_apply --reality on --reality-sni "$new_sni" --reality-dest "${new_sni}:443"`（若此前有特殊独立 `dest` 可询问是否同步更新为 `${new_sni}:443`），校验重启后**立即打印新的 `vless://` 分享链接**，提示用户更新客户端配置。

#### 5.5.3 新增 CLI 子命令：`xmg proxy reality-sni`
方便脚本化与老手快速切换，行为约定如下（设计定案）：
- `xmg proxy reality-sni list [--region JP|SG|HK|US]`：测速并列出地区候选池状态表。
- `xmg proxy reality-sni next [--region JP|SG|HK|US] [--enable]`：若 `PROXY_REALITY_ENABLED != 1` 且未传 `--enable`，拒绝隐式启用并返回退出码 `2`（提示先执行 `xmg proxy apply --reality on` 或加 `--enable`）；已启用时自动排除当前 `PROXY_REALITY_SNI` 并切换到下一个可用候选，应用后输出新链接。
- `xmg proxy reality-sni set <domain|auto> [--dest <host:port>] [--force] [--enable]`：
  - 未启用 REALITY 且未传 `--enable` 时返回退出码 `2`；
  - 对非 `auto` 的 `<domain>` 默认先执行 `xmg_proxy_reality_check_domain` 验真：若检测失败（不合规或不可达），默认**阻断并返回退出码 `2`**，提示失败原因与可用 `--force` 强制覆盖；传入 `--force` 时打印风险告警并应用；
  - 测试模式（`XMG_TEST_MODE=1`）下默认跳过真实外网探测以保证单测离线确定性，同时支持通过 `XMG_MOCK_REALITY_CHECK_FAIL` 等测试钩子模拟验真失败。
  - 原有 `xmg proxy apply --reality-sni <domain>` 保持既有“仅告警不阻断”语义不变，保证旧脚本 100% 向后兼容。
- `xmg proxy reality-sni check <domain>`：只读检测自定义域名是否满足 REALITY 标准（返回 `0` 合规 / `1` 不合规）。

同时 `xmg proxy apply` 支持可选 `--exclude <domain1,domain2>`（配合 `--reality-sni auto` 使用），用于自动化跳过不可用源。

---

### 5.6 其他模块瘦身与断点补齐

1. **内核与 Xray 聚合菜单（`xmg_menu_core_xray`，合并原 [core.sh](file:///e:/WK/xmg/lib/core.sh) 与 [xray.sh](file:///e:/WK/xmg/lib/xray.sh)）**：
   - 顶部紧凑显示：`安装路径 / 当前内核版本 / 记录通道(stable/preview/pinned) / 服务运行态 / 内存上限(GOMEMLIMIT)`。
   - 合并为 8 个清晰操作：`1. 安装/更新内核 (自动同步通道)`、`2. 切换通道或指定版本 (stable / preview / pinned)`、`3. 启动 / 停止 / 重启 / 重载服务`、`4. 查看实时运行状态与最近 50 行日志`、`5. 校验并查看配置 (config.json)`、`6. 按当前机型重同步运行时与内存参数 (drop-in/OpenRC + bufferSize)`、`7. 高级维护 (安装诊断 / 恢复官方 systemd unit / 卸载 Xray)`、`0. 返回`。
   - 原 `xmg_core_menu` 与 `xmg_xray_menu` 函数继续保留，既可独立 CLI `xmg core menu` / `xmg xray menu` 调用，也可在模块内指向清晰操作。
2. **WARP 面板瘦身与 GEO 补齐（[lib/warp.sh](file:///e:/WK/xmg/lib/warp.sh)）**：
   - 顶部先展示 3 行紧凑摘要：**绝不在每次菜单重绘时发起阻塞式外网联网探测**（设计定案：保证秒开与低资源约束）。摘要读取本地配置及最近一次由 `status`/`test`/`apply` 顺带记录的探测缓存（若尚未探测则显示 `出口状态: 未探测（选 4 实时测试）`）：
     `状态(全局/分流/关闭) | 出口IP/清洁度(最近缓存或未探测) | Endpoint | GEO档位(effective)`。
   - 菜单从 11 条超长文案精简为 7 项：
     1. `一键配置 / 开启 WARP 全局出口`（无凭据时自动注册并优选端点，有凭据直接启用，不再拆成 1 和 2 两条重复入口）
     2. `开启 / 切换 WARP AI与流媒体分流 (并选择 GEO 档位: auto/off/slim/std/full)`
     3. `关闭 WARP 出站 (恢复直连)`
     4. `查看详细状态与解锁测试 (status + ChatGPT/Netflix/Google)`
     5. `智能优选本地低延迟 Endpoint`
     6. `GEO 规则库与凭据管理`（二级菜单：更新 `geosite.dat` / 清理 `geosite.dat` / 查看 GEO 状态 / 重注册凭据 / 导入外部凭据 / 导出 Xray Outbound / 卸载 WARP）
     0. `返回`
3. **防火墙与 SSH 安全聚合菜单（`xmg_menu_security`，联动 [firewall.sh](file:///e:/WK/xmg/lib/firewall.sh) 与 [ssh.sh](file:///e:/WK/xmg/lib/ssh.sh)）**：
   - 顶部展示：`防火墙后端与启停态 | 当前 SSH 端口与密码登录状态 | fail2ban 状态 | 已放行代理端口对照`。
   - 一级提供高频安全动作：`1. 查看防火墙规则状态`、`2. 一键放行基础与当前全部代理端口`、`3. 放行自定义端口`、`4. 启用 / 禁用防火墙`、`5. SSH 安全加固菜单 (改端口/禁密码/fail2ban)`、`0. 返回`。
   - 在 [firewall.sh](file:///e:/WK/xmg/lib/firewall.sh) 新增只读探测接口 `xmg_firewall_is_active` 与 `xmg_firewall_missing_proxy_ports`，用于控制台状态展示与代理变更后精确提示哪些端口尚未放行。
4. **系统调优一键省心闭环（[lib/tune.sh](file:///e:/WK/xmg/lib/tune.sh)）**：
   - 新增 `xmg_tune_auto`（CLI 可用 `xmg tune auto`，菜单置顶为 `1. 一键应用本机推荐优化`）：根据当前系统（Debian/Ubuntu/Alpine）与机器档位（`extreme_low`/`low`/`mid`/`high`、容器受限探测），一次顺序完成 **BBR+FQ 开启 → 内存分档网络调优 + nofile → 时区与时间同步 → 极低配(<=256MB)且无 Swap 时友好询问补充轻量 Swap**，不用在调优菜单来回点 5 次。
   - 其余单项（BBR / 网络参数 / DNS / DoT / 时间同步 / Swap / 状态查看）保留作精细控制。
5. **体检自检与日常运维聚合菜单（`xmg_menu_vps_ops`，联动 [doctor.sh](file:///e:/WK/xmg/lib/doctor.sh)、[selftest.sh](file:///e:/WK/xmg/lib/selftest.sh) 与 [maint.sh](file:///e:/WK/xmg/lib/maint.sh)）**：
   - 顶部紧凑展示：`系统负载/内存/根分区占用 | Xray 服务与自检摘要 | 上次清理/待重启提示`。
   - 一级提供日常 VPS 运维高频项：`1. 全面健康体检 (xmg doctor)`、`2. 安装一致性自检 (xmg selftest)`、`3. 一键系统更新`、`4. 一键深度磁盘清理 (journal限容 + 包缓存 + 旧日志)`、`5. 流量统计与磁盘概览 (vnstat + df)`、`6. 进程与异常排查 (TOP5 + 僵尸进程)`、`7. 急救工具 (强解 apt/dpkg 锁 / 释放 drop_caches / xray diag)`、`0. 返回`。
6. **XMG 自身升级与卸载（`xmg_menu_self_mgmt`，由主面板快捷按键 `u` 进入，联动 [update.sh](file:///e:/WK/xmg/lib/update.sh) 与 [uninstall.sh](file:///e:/WK/xmg/lib/uninstall.sh)）**：
   - [update.sh](file:///e:/WK/xmg/lib/update.sh) 普通菜单收口为“检查更新 / 执行升级 / 回滚上一版本”，将“强制重装 / 指定分支更新”收进二级高级项；
   - 卸载流程收纳在同一面板底部（标准卸载 / 保留备份卸载），**彻底不占主面板高频数字序号**，同时保留 `xmg maint` / `xmg update` / `xmg uninstall` 所有 CLI 子命令不变。

---

### 5.7 Xray 官方最优配置对齐与三系统机型自适应（[lib/render.sh](file:///e:/WK/xmg/lib/render.sh)、[lib/state.sh](file:///e:/WK/xmg/lib/state.sh)、[lib/xray.sh](file:///e:/WK/xmg/lib/xray.sh)、[lib/doctor.sh](file:///e:/WK/xmg/lib/doctor.sh)）

在保留全部既有测试约束（包括 [test_render.sh](file:///e:/WK/xmg/tests/cases/test_render.sh) 对 `"network": "xhttp"`、`"connIdle": 60` 及禁止 `"flow"`/`"mux"`/`"extra"`/`"email"` 的契约，以及 [test_state.sh](file:///e:/WK/xmg/tests/cases/test_state.sh) 对静态默认 `XMG_BUFFER_SIZE=4` 的断言）的前提下，将配置产物与运行时参数进一步对齐 **Project X (`xtls.github.io`) 官方最佳实践** 并打通 **Debian / Ubuntu / Alpine 三大系统的全链路机型自适应**：

1. **对齐 XTLS 官方配置最佳实践**：
   - **`policy.levels.0` 完整遵循官方推荐与自适应**：
     - 保持 `connIdle: 60`（快速回收空闲套接字，防止低配机与多入站并行堆积 fd），并补充官方 `policy.html` 针对 HTTP 浏览场景明确建议的 `"uplinkOnly": 0`、`"downlinkOnly": 0`，加速半关闭连接的及时回收；
     - **`bufferSize` 从全机型死锁 `4` 升级为“静态兼容默认 + 运行时按机型自适应”**：
       - 新增 `xmg_proxy_apply --buffer-size <KB|auto>`（CLI 与调优/内核同步面板共用）。在 [state.sh](file:///e:/WK/xmg/lib/state.sh) 中静态 `xmg_state_defaults` 仍保持 `XMG_BUFFER_SIZE=4` 不破坏既有单测（`test_state.sh` / `test_render_extreme.sh`），新增 `XMG_BUFFER_AUTO` 键（全新初始化默认 `1`，老版本 `state.env` 升级兼容读取缺失时视作 `0` 保持原值不被静默覆写）；
       - 在全新开局、显式传 `--buffer-size auto` 或执行「按当前机型重同步最优参数」时（非 `XMG_TEST_MODE=1` 静态测试模式，除非显式传 `--buffer-size auto`），根据 `xmg_detect_mem_profile`（cgroup 感知）自动计算写入官方协调档位：
         - `extreme_low` (<=256MB)：`4` KB（极限压低流缓存，防多并发/多协议并行 OOM）
         - `low` (<=512MB)：`32` KB（兼顾内存安全与 XHTTP/UDP 吞吐）
         - `mid` (<=2048MB)：`128` KB（中高配流畅吞吐）
         - `high` (>2048MB)：`512` KB（对齐官方 x86_64 标准默认值，消除 UDP 丢包与限速瓶颈）
       - 同步保留 [render.sh](file:///e:/WK/xmg/lib/render.sh) 纯 Bash 渲染器空参保底为 `4`，同时确保 bash 引擎与 `jq` 引擎输出结构 100% 一致（包括 `uplinkOnly: 0` / `downlinkOnly: 0`）。
   - **入站与出站官方字段精确对齐**：
     - **VLESS + XHTTP + REALITY**：`network: "xhttp"`、`xhttpSettings: { path, mode }`、`decryption: "none"`、`realitySettings: { show: false, target, dest, xver: 0, serverNames, privateKey, shortIds }`、`sniffing: { enabled: true, destOverride: ["http", "tls", "quic"], routeOnly: true }`；不注入不兼容 XHTTP 的 `mux` 或 `xtls-rprx-vision` flow（注：`inbound-reality` 中保持现行官方兼容结构）。
     - **VLESS + XHTTP + TLS**：`network: "xhttp"`、`xhttpSettings: { path, mode }`、`tlsSettings: { serverName, rejectUnknownSni: true, alpn: ["h2", "http/1.1"], minVersion: "1.2", maxVersion: "1.3", certificates: [...] }`，兼顾 Cloudflare CDN 回源与直连。
     - **WARP + Freedom 出站与单双栈路由**：保留现有依据宿主机协议族 × 隧道地址族矩阵推导 `dns.queryStrategy`、`direct` `sockopt.domainStrategy`、`warp-out` `targetStrategy`/`allowedIPs`/`remoteDNS` 及 `finalRules` 末尾 `{"action": "allow"}` 兜底。

2. **三系统（Debian / Ubuntu / Alpine）与机型硬件全链路自适应**：
   - **统一服务运行时同步**：在 `xmg_proxy_apply`（非测试模式）及 `xmg_onboarding_wizard` 应用配置前，自动检查并按当前机器真实可用内存/cgroup 配额与系统类型（Debian/Ubuntu 写 systemd drop-in `20-xmg.conf`，Alpine 写 `/etc/init.d/xray` 的 `export` 与 `rc_ulimit`）同步刷新 `GOMEMLIMIT`、`GOMAXPROCS`、`GOGC`、`nofile`，确保升配/降配或系统环境变化后不会遗留陈旧阈值。
   - **一键开局的机型感知分流**：
     - 在 `extreme_low` (<=256MB) 且无 Swap 机型上，开局向导主动提示当前属极低内存环境（如 215MB），询问是否顺手创建受磁盘保护的轻量 Swap 并应用 `extreme_low` 档位内核调优（受限 OVZ/LXC 容器若无权 swapon 或 sysctl 只读则自动友好降级而不阻断流程）；
     - 在 `mid` / `high` 机型上自动启用更大 `bufferSize`、更高 `nofile` 与更完整的 WARP `std`/`full` GEO 分流档位。
   - **`xmg doctor` 漂移检查补充**：在原有 `GOMEMLIMIT` / `GOMAXPROCS` 漂移检查之外，增加检查当前 `XMG_BUFFER_SIZE` 与主机内存档位推荐值是否一致，若漂移则输出非致命提示（`[提示]` / `[WARN]`，不置 `CRITICAL` 退出码 1，保持 `test_doctor.sh` 契约）并提示可一键同步。

---

## 6. 留给实施者的决定（What's Left to the Builder）

以下实现细节在不违反本设计原则与约束的前提下，交由后续实施计划与实现阶段自行决定：

1. **新聚合菜单函数放置位置**：放在 [lib/menu.sh](file:///e:/WK/xmg/lib/menu.sh) 或拆分为独立支撑文件（如 `lib/ui.sh`，若拆分须同步更新 `xmg.files`、测试清单断言与 `xmg` 入口校验；不拆分则直接归入 `common.sh` + `menu.sh` 亦可，建议优先复用 `common.sh` + `menu.sh` 避免增加清单维护面）。
2. **ANSI 表格边框/颜色与终端宽度细节**：在 80 列宽内合理截断超长域名或链接，确保不依赖 `tput` 或宽字符外部计算库。
3. **测速并发度**：`xmg_proxy_reality_probe_pool` 对 4~6 个域名的探测是采用有限后台并发（如最多 4~5 个并行 curl + 临时文件汇总，将总测速从 ~12s 压到 ~3s）还是顺序探测，在 215MB 低配机型内存安全范围内自行权衡（推荐并发上限 4，单次实测开销可控且交互等待体验提升明显）。
4. **单元测试文件拆分**：补充交互输入原语、主控制台路由与兼容、REALITY 换域名（`next` / `list` / `set` / `check` / SNI-dest 同步修复）、属性编辑器逻辑、防火墙端口缺口探测的完整自动化测试文件与用例。
