# Xray GEO 可选“部分分流走 WARP”设计（短设计稿）

- 日期：2026-12-21
- 规模：小改动（`state.sh`、`render.sh`、`xray.sh`、`warp.sh`、`menu.sh` 及回归测试）
- 状态：待确认

## 1. 背景与目标

当前 WARP 启用后，`warp-out` 固定置顶为默认出站（`outbounds[0]`），全部未被拦截/保护的流量都经 Xray 用户态 WireGuard（`noKernelTun: true`, `mtu=1280`）转发。在低配机（如 136MB RAM / `GOMEMLIMIT=40MiB`）或本机线路较好的 VPS 上，会带来额外的加解密、RTT 与 MTU 开销。

目标是在保持 WARP 模块“纯隧道 + 协议栈开关”职责不变的前提下，于 `xmg xray geo` 中增加一个可选开关：**WARP 启用时，改为仅让预设精简域名（AI + 主流流媒体）走 `warp-out`，其余流量直连 `direct`**。

## 2. 非目标与红线

- **非目标**：不恢复多档位（`slim`/`std`/`full`），不做自定义域名编辑器，不改变 `WARP_ENABLED` / `WARP_STACK` 默认语义。
- **红线**：
  1. `geosite.dat` 缺失/无效或 `XRAY_GEO_ENABLED=0` 时，绝不渲染 `geosite:` 规则。
  2. 不破坏自连 SSH 直连保护（Rule 0）以及广告/回国/内网拦截规则（Rule 1–2）。
  3. `xmg_warp_enable` / `xmg_warp_optimize_endpoint` 绝不静默覆盖用户已开启的分流策略。
  4. `lib/render.sh` 的 `jq` 与纯 Bash 双引擎输出保持严格等价。

## 3. 方案对比与选择

- **方案 A（已选）**：单开关 + 固定精简预设（`openai`、`anthropic`、`google-gemini`、`netflix`），沿用历史 `slim` 标签。低内存负担最小，零配置即用，改动面最小。
- **方案 B（未选）**：提供 `slim` / `std` / `full` 多档位。增加标签扫描开销与菜单层级。
- **方案 C（未选）**：增加自定义域名增删编辑器。需额外维护列表解析、校验和菜单 UI，超出当前需求。

## 4. 关键设计决策

### 4.1 状态键
- 新增 `XRAY_GEO_WARP_SPLIT`，默认 `0`（保持全局 WARP 现状），合法值仅 `0` / `1`。
- `xmg_state_validate` 校验 `0|1`；旧 `state.env` 缺少该键时默认 `0`。

### 4.2 生效条件与回退（我的决定）
定义 `warp_split_active = 1` 当且仅当：
`WARP_ENABLED=1` 且 `XRAY_GEO_ENABLED=1` 且 `XRAY_GEO_WARP_SPLIT=1` 且 `geosite.dat` 校验有效。

- **渲染期安全回退**：若 `XRAY_GEO_WARP_SPLIT=1` 但 `XRAY_GEO_ENABLED=0` 或 `geosite.dat` 缺失，渲染器回退为 WARP 全局模式（`outbounds = [warp-out, direct, blocked]`，不输出 `geosite:`），保证 Xray 稳定启动且不让纯 IPv6 宿主断网。
- **交互/CLI 启用检查**：执行 `xmg xray geo config --warp-split on` 时：
  - 若 `XRAY_GEO_ENABLED=0`：明确报错提示先开启 GEO 总开关。
  - 若 `geosite.dat` 缺失：复用现有逻辑自动调用 `xmg_xray_geo_update` 下载校验官方资产，失败则中止且不改 `state.env`。
  - 若宿主机为纯 IPv6：打印提醒——未命中预设标签的 IPv4-only 站点直连 `direct` 可能无法访问。

### 4.3 路由与出站规则（`lib/render.sh`）
当 `warp_split_active=1` 时：
- `outbounds` 顺序：`[direct, warp-out, blocked]`（默认出站为 `direct`）。
- `routing.rules` 顺序：
  1. Rule 0：自连 SSH 保护 → `direct`（不变）
  2. Rule 1：GEO 域名拦截（`category-ads-all` / `cn`）→ `blocked`（若开启）
  3. Rule 2：GEO IP 拦截（`private` / `cn`）→ `blocked`（若开启）
  4. Rule 3：`["geosite:openai", "geosite:anthropic", "geosite:google-gemini", "geosite:netflix"]` → `warp-out`
- `dns.queryStrategy`：保持与全局 WARP 一致的栈互补逻辑（`warp-out` 仍能承载另一协议族时保持 `UseIP`）。
- `routing.domainStrategy`：含 IP 拦截规则时 `IPIfNonMatch`，否则 `AsIs`。

### 4.4 各模块联动
- `lib/warp.sh`：`xmg_warp_enable` 合并外部 `config.json` 时，若 `XRAY_GEO_ENABLED=1`、`XRAY_GEO_WARP_SPLIT=1` 且 `geosite.dat` 有效，则保留 `[direct, warp-out, blocked]` 顺序并在拦截规则后挂载托管 4 标签 `warp-out` 规则，而非强制置顶 `warp-out` 并清除所有 `warp-out` 规则；用户自定义非托管规则仍完整保留。
- `lib/xray.sh`：
  - `xmg_xray_geo_cmd config` 支持 `--warp-split on|off`。
  - `xmg_xray_geo_cmd status` 新增一行显示 `WARP 分流 (WARP_SPLIT)` 及实际生效状态（未启用 WARP / 缺 `geosite.dat` 回退全局 / 生效中）。
  - `_xmg_xray_geo_apply_state` 的外部配置 `jq` 补丁同步维护 `outbounds` 顺序与托管 `warp-out` 规则。
  - `xmg_xray_geo_menu` 增加开关选项“切换：部分分流走 WARP (仅 WARP 启用时生效)”，菜单编号顺移：6=切换 WARP 分流，7=强制更新，8=清理缓存。
- `lib/menu.sh`：首页概览中，当 `WARP_ENABLED=1` 且 `XRAY_GEO_ENABLED=1` 且 `XRAY_GEO_WARP_SPLIT=1` 时，`WARP :` 行显示 `分流模式`（否则 `全局模式`）；`GEO :` 行追加 `WARP分流`。
- `tests/cases/test_xray_geo.sh`：补齐默认值、双引擎等价（`direct` 置顶 + 4 标签 `warp-out` 规则）、缺 `.dat` 安全回退全局、`xmg_warp_enable` 保留分流策略、状态键非法值校验等用例。

## 5. 交由实现者处理的细节

- 封装单一真源函数（如 `_xmg_render_warp_split_tags` / 常量）供 `lib/render.sh`、`lib/xray.sh`、`lib/warp.sh` 共用，避免 4 标签列表多处硬编码漂移。
- 复用既有 `jq` 校验与原子写入流程，不引入新依赖。
