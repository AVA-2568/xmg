# Xray GEO 可选“部分分流走 WARP”实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 `xmg xray geo` 中新增可选的“部分分流走 WARP”开关（`XRAY_GEO_WARP_SPLIT`），开启且 WARP 已启用、`geosite.dat` 就绪时，默认出站切换为 `direct`，仅预设 4 个精简域名标签（`openai`、`anthropic`、`google-gemini`、`netflix`）走 `warp-out`。

**Architecture:** 以 `lib/render.sh` 为单一真源定义分流标签集与生效判定（`_xmg_render_warp_split_tags` / `_xmg_render_warp_split_active`），由 `state.sh` 负责 `XRAY_GEO_WARP_SPLIT` 默认值与校验，`render.sh`（jq 与纯 Bash 双路径）、`warp.sh`（外部配置增量注入）和 `xray.sh`（CLI/菜单/状态/外部补丁）共同复用同一套规则，最后由 `menu.sh` 更新首页概览文案。

**Tech Stack:** Bash（零依赖 POSIX/Bash 内建为主，可选 `jq`），`tests/cases/test_xray_geo.sh` 回归测试框架。

**Spec:** [2026-12-21-xray-geo-warp-split-design.md](file:///e:/WK/xmg/docs/superpowers/specs/2026-12-21-xray-geo-warp-split-design.md)

## Global Constraints

- 仅使用方案 A 的 4 个预设 `geosite:` 标签：`openai`、`anthropic`、`google-gemini`、`netflix`。
- `XRAY_GEO_WARP_SPLIT` 默认值 `0`，合法值仅 `0` / `1`，旧 `state.env` 缺失该键不报错。
- `geosite.dat` 缺失/无效或 `XRAY_GEO_ENABLED=0` 时，绝不输出任何 `geosite:` 规则，且渲染器自动回退到 WARP 全局模式（`[warp-out, direct, blocked]`）。
- 自连 SSH 直连规则（Rule 0）与广告/回国/内网拦截规则（Rule 1–2）优先级不变，托管 `warp-out` 分流规则位于 Rule 3。
- `lib/render.sh` 的 `jq` 与纯 Bash 双路径输出必须严格等价。
- 仅使用官方 `XTLS/Xray-rules-dat`（本对话已修复 `geoip-lite.dat.gz` 映射），不引入新外部依赖。
- 本机无 Git Bash / WSL，测试脚本语法与逻辑需人工复核并通过 `git diff --check`；动态 bash 单测需在 Linux/VPS 环境补跑。

## Review Focus

1. `XRAY_GEO_WARP_SPLIT=1` 后删除 `geosite.dat` → 渲染器回退 `[warp-out, direct, blocked]` 且无 `geosite:`，在 Task 2 测试覆盖。
2. `XRAY_GEO_ENABLED=0` 时执行 `xmg xray geo config --warp-split on` → 明确返回非零错误提示先开启 GEO，不修改 `state.env`，在 Task 3 测试覆盖。
3. `XRAY_GEO_WARP_SPLIT=1` 且 `geosite.dat` 就绪时执行 `xmg_warp_enable global --stack ipv4`（外部 config `jq` 合并路径）→ 保留 `[direct, warp-out, blocked]` 顺序与 4 标签 `warp-out` 规则，不静默切回全局，在 Task 4 测试覆盖。
4. 纯 IPv6 宿主执行 `xmg xray geo config --warp-split on` → 输出未命中规则的 IPv4-only 站点直连可能失败的提醒，在 Task 3 测试覆盖。
5. 外部无托管入站配置含 `warp-out` 出站时执行 `xmg xray geo config --warp-split off` 或 `xmg xray geo off` → 将 `warp-out` 恢复置顶 `outbounds[0]` 并仅移除托管 4 标签 `warp-out` 规则（保留用户自定义 `blocked` 或非托管 `warp-out` 规则），在 Task 3 测试覆盖。

---

### Task 1: 在 `lib/state.sh` 新增 `XRAY_GEO_WARP_SPLIT` 状态键与校验

**Files:**
- Modify: `lib/state.sh:121-125,953-959`
- Test: `tests/cases/test_xray_geo.sh`

**Interfaces:**
- Produces: 状态键 `XRAY_GEO_WARP_SPLIT`（默认 `'0'`，仅允许 `0|1`）。

- [ ] **Step 1: 在 `tests/cases/test_xray_geo.sh` 增加默认值与非法值校验断言**
  - `xmg_state_init` 后断言 `XRAY_GEO_WARP_SPLIT` 默认值为 `0`。
  - `xmg_state_stage XRAY_GEO_WARP_SPLIT 2` 后 `xmg_state_validate` 返回 `2`。
- [ ] **Step 2: 在 `lib/state.sh` 的 `xmg_state_defaults` 与 `xmg_state_validate` 加入 `XRAY_GEO_WARP_SPLIT`**
  - `xmg_state_defaults` 增加 `'XRAY_GEO_WARP_SPLIT=0'`。
  - `xmg_state_validate` 的 `_geo_key` 循环加入 `XRAY_GEO_WARP_SPLIT`。
- [ ] **Step 3: 静态检查**
  - Run: `git diff --check`
  - Expected: exit 0，无空白/换行警告。

---

### Task 2: 在 `lib/render.sh` 实现单一真源与双引擎等价分流渲染

**Files:**
- Modify: `lib/render.sh`（`_xmg_render_routing_json`、`_xmg_render_config_bash`、`xmg_render_config`）
- Test: `tests/cases/test_xray_geo.sh`

**Interfaces:**
- Consumes: `XRAY_GEO_WARP_SPLIT`（Task 1）、`_xmg_xray_geo_has_geosite`。
- Produces:
  - `_xmg_render_warp_split_tags()` → 输出空格分隔 `openai anthropic google-gemini netflix`
  - `_xmg_render_warp_split_domains_json()` → 输出 JSON 数组 `["geosite:openai", "geosite:anthropic", "geosite:google-gemini", "geosite:netflix"]`
  - `_xmg_render_warp_split_active <warp_on>` → 返回 `0` 当且仅当 `warp_on=1`、`XRAY_GEO_ENABLED=1`、`XRAY_GEO_WARP_SPLIT=1` 且 `_xmg_xray_geo_has_geosite` 为真。

- [ ] **Step 1: 在 `tests/cases/test_xray_geo.sh` 增加双引擎与回退用例**
  - `WARP_ENABLED=1` + `XRAY_GEO_ENABLED=1` + `XRAY_GEO_WARP_SPLIT=1` + 有 `.dat`：
    - `_render_both_check` 验证 `jq == bash`。
    - `outbounds[0].tag == "direct"`、`outbounds[1].tag == "warp-out"`、`outbounds[2].tag == "blocked"`。
    - Rule 0 为自连 SSH `direct`，Rule 1 为 `blocked` 域名，Rule 2 为 `blocked` IP，Rule 3 为 `warp-out` 且含全部 4 个 `geosite:` 标签。
  - 删除 `geosite.dat`（仅留 `geoip.dat` 或全删）后仍保持 `XRAY_GEO_WARP_SPLIT=1`：
    - `outbounds[0].tag == "warp-out"`（回退全局），配置不含 `geosite:openai` 等分流标签。
  - `XRAY_GEO_ENABLED=0` + `XRAY_GEO_WARP_SPLIT=1` + 有 `.dat`：
    - `outbounds[0].tag == "warp-out"`（回退全局），配置不含 `geosite:`。
- [ ] **Step 2: 在 `lib/render.sh` 添加 helper 并接入双引擎渲染**
  - 实现 `_xmg_render_warp_split_tags`、`_xmg_render_warp_split_domains_json`、`_xmg_render_warp_split_active`。
  - `_xmg_render_routing_json` 在 `ip_block` 之后，若 `_xmg_render_warp_split_active "$warp_on"` 成立，追加 `{"type": "field", "domain": [...], "outboundTag": "warp-out"}`。
  - `_xmg_render_config_bash` 与 `xmg_render_config`（`jq` 分支）在 `warp_split_active` 为真时将 `outbounds` 顺序设为 `[direct, warp-out, blocked]`；否则维持 `[warp-out, direct, blocked]` 或 `[direct, blocked]`。
  - `dns.queryStrategy` 保持与全局 WARP 相同的栈互补逻辑。
- [ ] **Step 3: 静态检查**
  - Run: `git diff --check`
  - Expected: exit 0。

---

### Task 3: 在 `lib/xray.sh` 接入 CLI、菜单、状态与外部配置补丁

**Files:**
- Modify: `lib/xray.sh`（`_xmg_xray_geo_apply_state`、`xmg_xray_geo_cmd`、`xmg_xray_geo_menu`）
- Test: `tests/cases/test_xray_geo.sh`

**Interfaces:**
- Consumes: Task 1 状态键、Task 2 `_xmg_render_warp_split_domains_json` / `_xmg_render_warp_split_active`。
- Produces:
  - `xmg xray geo config --warp-split on|off`
  - `xmg xray geo status` 中的 `WARP 分流 (WARP_SPLIT)` 状态行
  - `xmg_xray_geo_menu` 菜单项 `6`（切换 WARP 分流）、`7`（强制更新）、`8`（清理缓存）。

- [ ] **Step 1: 在 `tests/cases/test_xray_geo.sh` 增加 CLI 与外部补丁回归用例**
  - `XRAY_GEO_ENABLED=0` 下 `xmg_xray_geo_cmd config --warp-split on` 返回非零且 `XRAY_GEO_WARP_SPLIT` 仍为 `0`。
  - 纯 IPv6 模拟（`XMG_NET_IPV4=0 XMG_NET_IPV6=1`）下开启 `--warp-split on` 输出 IPv4-only 直连提醒。
  - 外部配置（含 `warp-out` 出站 + 自定义 `geosite:youtube` `blocked` + 自定义 `domain:keep.warp` `warp-out` 规则）：
    - `--warp-split on` 将 `direct` 置顶、插入托管 4 标签 `warp-out` 规则并保留自定义规则；
    - `--warp-split off` 将 `warp-out` 恢复置顶 `outbounds[0]`、仅删除托管 4 标签 `warp-out` 规则并保留自定义规则；
    - `geo off` 同样恢复 `warp-out` 置顶并清理托管 4 标签规则。
- [ ] **Step 2: 更新 `lib/xray.sh`**
  - `xmg_xray_geo_cmd config` 解析 `--warp-split`，校验 `on|off`；开启时检查 `cur_on=1`（否则报错退出）、缺 `geosite.dat` 自动调用 `xmg_xray_geo_update`、纯 IPv6 打印提醒。
  - `xmg_xray_geo_cmd status` 新增 `WARP 分流 (WARP_SPLIT)` 行，区分“关 (WARP 全局出口)”、“开 (未启用 WARP，暂未生效)”、“开 (GEO 关闭或缺失 geosite.dat，已回退全局)”、“开 (AI/流媒体走 WARP，其余直连)”。
  - `_xmg_xray_geo_apply_state` 外部配置 `jq` 路径：若配置存在 `tag=="warp-out"` 出站，依据 `warp_split_active` 调整 `outbounds` 顺序（`direct` 置顶或 `warp-out` 置顶），精确剥离/插入托管 4 标签 `warp-out` 规则，保留所有用户自定义规则。
  - `xmg_xray_geo_menu` 菜单增加第 6 项切换 `XRAY_GEO_WARP_SPLIT`，将“强制更新”顺移为 7、“清理 .dat 缓存”顺移为 8。
- [ ] **Step 3: 静态检查**
  - Run: `git diff --check`
  - Expected: exit 0。

---

### Task 4: 在 `lib/warp.sh` 保留已开启的分流策略并更新状态文案

**Files:**
- Modify: `lib/warp.sh`（`xmg_warp_enable` 外部配置 `jq` 合并路径、`xmg_warp_status`）
- Test: `tests/cases/test_xray_geo.sh`

**Interfaces:**
- Consumes: Task 1 状态键、Task 2 `_xmg_render_warp_split_domains_json` / `_xmg_render_warp_split_active`。

- [ ] **Step 1: 在 `tests/cases/test_xray_geo.sh` 增加 `xmg_warp_enable` 保留分流用例**
  - 在 `XRAY_GEO_ENABLED=1`、`XRAY_GEO_WARP_SPLIT=1`、`geosite.dat` 就绪时执行 `xmg_warp_enable global --stack ipv4`：
    - `outbounds[0].tag == "direct"`、`outbounds[1].tag == "warp-out"`；
    - `routing.rules` 含托管 4 标签 `warp-out` 规则且保留既有 `geosite:cn` / `geoip:private` 与远端 SSH 自定义规则。
  - 在 `XRAY_GEO_WARP_SPLIT=0` 时保持既有断言不变（`warp-out` 置顶）。
- [ ] **Step 2: 更新 `lib/warp.sh`**
  - 在 `xmg_warp_enable` 的 `jq` 合并路径中判定 `warp_split_active`（同时检查 `XRAY_GEO_ENABLED`、`XRAY_GEO_WARP_SPLIT`、`geosite.dat` 可读且满足最小字节）：
    - 分流激活时：`outbounds` 按 `[direct, warp-out, ...其他]` 排序，移除旧托管 4 标签 `warp-out` 规则并在 `$kept_rules` 后追加托管 4 标签 `warp-out` 规则，更新日志说明“已启用部分分流”；
    - 未激活时：维持现有 `warp-out` 置顶并清除所有 `warp-out` 规则的行为。
  - 在 `xmg_warp_status` 中根据分流是否激活展示“全局出站”或“部分分流 (AI/流媒体走 WARP)”。
- [ ] **Step 3: 静态检查**
  - Run: `git diff --check`
  - Expected: exit 0。

---

### Task 5: 更新 `lib/menu.sh` 首页概览显示

**Files:**
- Modify: `lib/menu.sh:546-578,668-692`
- Test: `tests/cases/test_xray_geo.sh`（源码/断言核对）

**Interfaces:**
- Consumes: `XRAY_GEO_WARP_SPLIT` 状态键。

- [ ] **Step 1: 更新 `lib/menu.sh` 读取与渲染**
  - 读取 `XRAY_GEO_WARP_SPLIT` 到 `g_warp_split`（默认 `0`）。
  - `WARP :` 行在 `w_on=1` 且 `g_on=1` 且 `g_warp_split=1` 时显示 `分流模式`，否则 `全局模式`。
  - `GEO :` 行在 `g_on=1` 且 `g_warp_split=1` 时追加 `WARP分流`。
- [ ] **Step 2: 最终静态与 diff 审查**
  - Run: `git diff --check; git status -s`
  - Expected: exit 0，仅包含预期修改文件。
