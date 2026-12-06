# XMG 交互体验重构与 REALITY 域名更换闭环实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将 XMG 重构为围绕“代理配置与出站 + VPS 维护与安全”双主线的交互式终端控制台，补齐 REALITY 域名全生命周期更换闭环、多代理并行协同保护与 Xray 官方配置自适应能力。

**Architecture:** 在保留 `state.env`/`render.sh` 原子事务层与全部既有 CLI 契约的前提下，分 7 个自包含任务演进：先在 `common.sh`/`firewall.sh` 落地纯 Bash 交互原语与端口缺口只读探测，再升级 `state.sh`/`render.sh`/`xray.sh` 的官方策略与自适应参数，接着实现 REALITY 域名测速/验真/切换引擎与代理面板属性编辑，最后在 `warp.sh`/`tune.sh`/`menu.sh`/`monitor.sh`/`xmg` 完成双主线控制台、一键开局与全套静态/单元测试门禁。

**Tech Stack:** Bash 4.4+, Xray-core (`xtls.github.io` 规范), Linux `/proc` & `cgroup` v1/v2, systemd / OpenRC (Alpine BusyBox), ufw / iptables, curl / openssl

**Spec:** [docs/superpowers/specs/2026-12-06-ux-redesign-and-reality-domain-design.md](file:///e:/WK/xmg/docs/superpowers/specs/2026-12-06-ux-redesign-and-reality-domain-design.md)

## Global Constraints

- 纯 Bash 4.4+ 实现，零新增外部重依赖（`jq` / `python` / `qrencode` 全程仅作可选增强）。
- 兼容三大目标操作系统：Debian 11/12+、Ubuntu 20.04+（systemd + ufw/apt）与 Alpine 3.16+（OpenRC + BusyBox + iptables/apk），兼顾 0.5C / 215MB RAM 与受限容器。
- 必须满足 `tests/score.sh` 100/100 全部门禁：零 `sed -i` / `echo -e` / `eval` / `grep -P` / `curl -k` / `SC2155`（`local x=$(...)`）/ 无 `-r` 的 `read` / 无超时 `curl`/`wget` / 无用 `cat`/`echo` 管道 / 孤立死函数（所有 `xmg_*` 函数在生产或测试中引用数 > 1）；`xmg.files` 与 `lib/*.sh` 严格一致；每个 `lib/*.sh` 至少被 2 个测试文件引用。
- 保留全部既有模块 `# XMG_MENU_LABEL:`、`xmg_*_menu()`、`xmg_menu_discover_modules`、`xmg_monitor_*`、静态默认值（`XMG_BUFFER_SIZE=4`）与原有 CLI 路由及退出码语义（`0` 成功 / `2` 参数或校验失败 / `3` 内核校验失败 / `4` 运行失败）。
- `status`、`status --json`、摘要面板与日志绝不输出 `PROXY_SOCKS_PASS` 与 `PROXY_REALITY_PRIVATE_KEY` 明文。

## Review Focus

- 非 TTY 管道或输入 `q`/`Q`/EOF 进入 `xmg_ui_prompt_input`、向导或菜单循环时，必须立即返回取消码 `1` 或干净退出，严禁把取消当作空字符串写入 `state.env` 或在 0.5C 机器上死循环（对应 Task 1 测试）。
- 升级既有老 `state.env`（不含 `XMG_BUFFER_AUTO`）或处于 `XMG_TEST_MODE=1` 时，无参 `xmg_proxy_apply` 不得擅自覆盖原有 `XMG_BUFFER_SIZE`，而 `--buffer-size auto` 或新开局必须按 cgroup 档位写入 `4/32/128/512`（对应 Task 2 测试）。
- 更换 REALITY 域名时，若用户曾将 `PROXY_REALITY_DEST` 设为独立于旧 SNI 的自定义回落目标（非 `prev_sni:443` 且非历史默认），只传 `--reality-sni` 不得覆盖自定义 `dest`；而逗号分隔多 SNI 同步 `dest` 时必须只取主域名拼 `:443`（对应 Task 3 测试）。
- 多代理并行（REALITY + VLESS+XHTTP+TLS + SOCKS5）时，交互改端口必须即时拦截与兄弟协议的端口冲突，且修改/停用/换域名绝不改写另一协议的端口、`UUID`、`external_port` 或混淆 `PROXY_VLESS_DOMAIN` 与 `PROXY_PUBLIC_HOST`（对应 Task 4 测试）。
- 非 root、无 `xray`/`ufw`/`iptables` 或离线 `XMG_TEST_MODE=1` 下打开主控制台、`xmg_warp_menu` 或 `xmg_proxy_menu` 时，严禁发起阻塞外网探测或因 `set -e`/`set -u` 崩溃（对应 Task 5 与 Task 6 测试）。

---

## File Structure

- `lib/common.sh`：统一纯 Bash 交互原语（`xmg_ui_has_interactive_tty`、`xmg_ui_banner`、`xmg_ui_prompt_input`、`xmg_ui_prompt_secret`、`xmg_ui_confirm`）。
- `lib/firewall.sh`：只读防火墙运行态探测与代理端口缺口检查（`xmg_firewall_is_active`、`xmg_firewall_missing_proxy_ports`）。
- `lib/state.sh`、`lib/render.sh`、`templates/config.template.json`、`lib/xray.sh`、`lib/doctor.sh`：官方 `policy.levels.0`（`uplinkOnly: 0`, `downlinkOnly: 0`）与 `XMG_BUFFER_AUTO` 自适应分档、三系统运行时重同步（`xmg_xray_sync_runtime`）及非致命 `bufferSize` 漂移提示。
- `lib/proxy.sh`：SNI-`dest` 同步修复、`--exclude`/`--buffer-size` 参数、池测速 `xmg_proxy_reality_probe_pool`、单域名验真 `xmg_proxy_reality_check_domain`、`xmg proxy reality-sni` CLI 子命令、紧凑状态表、汇总链接卡片、多协议即时防冲突属性编辑器、瘦身后的 6 项 `xmg_proxy_menu` 与换域名菜单。
- `lib/warp.sh`、`lib/tune.sh`：WARP 非阻塞探测缓存与 GEO 管理菜单瘦身；`xmg_tune_auto` 一键本机推荐优化。
- `lib/menu.sh`、`lib/monitor.sh`、`lib/update.sh`、`lib/maint.sh`、`xmg`、`README.md`：无参 `xmg` 默认进主控制台、`3 + 3` 双主线首页 + `w/m/u/r/0` 快捷栏、聚合子菜单（内核服务 / 安全加固 / 运维体检 / 自身管理）、`xmg_onboarding_wizard` 一键开局、实时监控补充展示多代理与 WARP、`README.md` 与 `xmg_usage` 同步。
- `tests/cases/test_*.sh`：新增 `test_ui_primitives.sh`、`test_adaptive_profile.sh`、`test_reality_switch.sh`、`test_proxy_menu_ux.sh`、`test_warp_tune_ux.sh`、`test_dashboard_ux.sh`，更新 `test_render.sh`、`test_reality_targets.sh`、`test_cli_facade.sh`。

---

### Task 1: 纯 Bash 交互原语与防火墙端口缺口探测

**Files:**
- Modify: `lib/common.sh:175-198`
- Modify: `lib/firewall.sh:475-498`
- Test: `tests/cases/test_ui_primitives.sh` (Create)

**Interfaces:**
- Consumes: `xmg_has_tty`, `xmg_confirm` (`lib/common.sh`), `xmg_firewall_is_ufw`, `_xmg_fw_enabled_proxy_ports`, `xmg_state_get` (`lib/firewall.sh`)
- Produces:
  - `xmg_ui_has_interactive_tty()` -> exit `0`/`1`
  - `xmg_ui_banner <title> [subtitle]` -> stdout
  - `xmg_ui_prompt_input <var_name> <prompt> [default] [allow_empty]` -> exit `0` (confirmed, sets `<var_name>`), `1` (`q`/`Q`/EOF cancelled, leaves `<var_name>` untouched)
  - `xmg_ui_prompt_secret <var_name> <prompt> [has_existing]` -> exit `0` / `1`
  - `xmg_ui_confirm <prompt> [default:N|Y]` -> exit `0` / `1`
  - `xmg_firewall_is_active()` -> exit `0` (active ufw or XMG-IN in INPUT) / `1`
  - `xmg_firewall_missing_proxy_ports()` -> stdout newline-separated ports missing in firewall (empty when inactive or none missing)

- [ ] **Step 1: 编写 `tests/cases/test_ui_primitives.sh` 失败测试**

覆盖交互输入原语、Review Focus 第 1 条（`q`/EOF 取消绝不写空污染）与防火墙只读探测：

```bash
#!/usr/bin/env bash
# 纯 Bash 交互原语与防火墙端口缺口只读探测单元测试
# shellcheck shell=bash

_TUI_TMP="$(mktemp -d)"
trap 'rm -rf "$_TUI_TMP"' EXIT
export XMG_ETC_DIR="$_TUI_TMP/etc"
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_FW_RULES_DIR="$XMG_ETC_DIR/firewall"
export XMG_FW_ALLOW_FILE="$XMG_FW_RULES_DIR/allow.list"
export XMG_FW_ENABLED_FILE="$XMG_FW_RULES_DIR/enabled"
export XMG_TEST_MODE=1

mkdir -p "$XMG_XRAY_STATE_DIR" "$XMG_FW_RULES_DIR"
source "$TESTS_DIR/../lib/common.sh"
source "$TESTS_DIR/../lib/state.sh"
source "$TESTS_DIR/../lib/firewall.sh"
xmg_state_init >/dev/null 2>&1

# 1. xmg_ui_prompt_input: 空回车采用默认值、非空覆写、- 清空可选值、q/EOF 返回 1 且不改原值
_val="keep_orig"
xmg_ui_prompt_input _val "端口" "8443" <<< $'\n' 2>/dev/null
t_equals "空回车采用默认值 8443" "$?" "0"
t_equals "值为默认值 8443" "$_val" "8443"

xmg_ui_prompt_input _val "端口" "8443" <<< $'9443\n' 2>/dev/null
t_equals "输入 9443 覆盖默认值" "$_val" "9443"

_opt="20000"
xmg_ui_prompt_input _opt "外部端口" "20000" 1 <<< $'-\n' 2>/dev/null
t_equals "allow_empty=1 输入 - 清空字段" "$_opt" ""

_kept="unchanged"
xmg_ui_prompt_input _kept "端口" "8443" <<< $'q\n' 2>/dev/null
t_equals "输入 q 取消返回 1" "$?" "1"
t_equals "输入 q 取消不修改目标变量" "$_kept" "unchanged"

_eof="unchanged_eof"
xmg_ui_prompt_input _eof "端口" "8443" </dev/null 2>/dev/null
t_equals "EOF 取消返回 1" "$?" "1"
t_equals "EOF 取消不修改目标变量" "$_eof" "unchanged_eof"

# 2. xmg_ui_prompt_secret: 已有密码留空保持、q 取消返回 1
_sec="old_secret_123"
xmg_ui_prompt_secret _sec "密码" 1 <<< $'\n' 2>/dev/null
t_equals "已有密码留空保留原值返回 0" "$?" "0"
t_equals "已有密码留空返回空串供调用方识别保留" "$_sec" ""

xmg_ui_prompt_secret _sec "密码" 1 <<< $'Q\n' 2>/dev/null
t_equals "密码输入 Q 返回 1" "$?" "1"

# 3. xmg_ui_confirm: Y 默认空回车返回 0，N 默认空回车返回 1
xmg_ui_confirm "继续?" Y <<< $'\n' 2>/dev/null
t_equals "默认 Y 空回车返回 0" "$?" "0"
xmg_ui_confirm "继续?" N <<< $'\n' 2>/dev/null || _rc_n=$?
t_equals "默认 N 空回车返回 1" "${_rc_n:-0}" "1"

# 4. xmg_ui_banner 输出标题
_b="$(XMG_NO_CLEAR=1 xmg_ui_banner "测试标题" "副标题")"
t_contains "banner 包含标题" "$_b" "测试标题"
t_contains "banner 包含副标题" "$_b" "副标题"

# 5. 防火墙只读探测与多端口缺口检测（mock ufw）
cat > "$_TUI_TMP/ufw" <<'MOCK'
#!/usr/bin/env bash
if [ "$1" = "status" ]; then
    echo "Status: active"
    echo "22/tcp ALLOW Anywhere"
    echo "443/tcp ALLOW Anywhere"
fi
MOCK
chmod +x "$_TUI_TMP/ufw"
_OLD_PATH="$PATH"
export PATH="$_TUI_TMP:$PATH"
export XMG_FW_BACKEND=ufw

xmg_state_set PROXY_VLESS_ENABLED 1
xmg_state_set PROXY_VLESS_PORT 443
xmg_state_set PROXY_REALITY_ENABLED 1
xmg_state_set PROXY_REALITY_PORT 8443
xmg_state_set PROXY_SOCKS_ENABLED 1
xmg_state_set PROXY_SOCKS_PORT 1080
xmg_state_set PROXY_SOCKS_UDP 1

t_assert "ufw active 时 xmg_firewall_is_active 返回 0" xmg_firewall_is_active
_miss="$(xmg_firewall_missing_proxy_ports)"
t_contains "缺口检测识别未放行的 8443/tcp" "$_miss" "8443/tcp"
t_contains "缺口检测识别未放行的 1080/tcp" "$_miss" "1080/tcp"
t_contains "缺口检测识别未放行的 1080/udp" "$_miss" "1080/udp"
t_not_contains "已放行的 443/tcp 不在缺口中" "$_miss" "443/tcp"

# ufw inactive 时返回 1 且缺口为空
cat > "$_TUI_TMP/ufw" <<'MOCK'
#!/usr/bin/env bash
echo "Status: inactive"
MOCK
chmod +x "$_TUI_TMP/ufw"
_act_rc=0
xmg_firewall_is_active || _act_rc=$?
t_equals "ufw inactive 时返回 1" "$_act_rc" "1"
t_equals "防火墙未启用时无缺口输出" "$(xmg_firewall_missing_proxy_ports)" ""
export PATH="$_OLD_PATH"
```

- [ ] **Step 2: 运行测试确认失败**

Run: `I:/Git/bin/bash.exe tests/run.sh tests/cases/test_ui_primitives.sh`
Expected: FAIL with `xmg_ui_prompt_input: command not found` / `xmg_firewall_is_active: command not found`

- [ ] **Step 3: 在 `lib/common.sh` 实现交互原语，在 `lib/firewall.sh` 实现只读端口缺口探测**

- `lib/common.sh` 新增：
  - `xmg_ui_has_interactive_tty()`: `[ "${XMG_UI_FORCE_TTY:-0}" = "1" ] || { [ -t 0 ] && [ -t 1 ]; }`
  - `xmg_ui_banner()`: 若非 `XMG_NO_CLEAR=1` 且 `[ -t 1 ]` 执行 `clear`，打印标准分隔头（仅 2~3 行）。
  - `xmg_ui_prompt_input()`: 提示输出到 `>&2`（带默认值提示、`allow_empty=1` 时提示输入 `-` 清空、统一提示 `q 取消`），用 `IFS= read -r ans`（若 `XMG_UI_USE_TTY=1` 从 `/dev/tty` 读），遇到 EOF 或 `q`/`Q` 返回 `1` 且不改 `<var_name>`；空回车采信 `<default>`；输入 `-` 且 `allow_empty=1` 时通过 `printf -v "$var_name" ''` 清空；否则赋值后返回 `0`。全程注意无 `SC2155`（先 `local ans=""` 再赋值）。
  - `xmg_ui_prompt_secret()`: `has_existing=1` 时提示 `[留空保留原值, q 取消]`，空回车设 `""` 返回 `0`，`q`/`Q`/EOF 返回 `1`。
  - `xmg_ui_confirm()`: 默认 `N` 时 `[y/N]`，默认 `Y` 时 `[Y/n]`（空回车返回 `0`）。
- `lib/firewall.sh` 新增：
  - `xmg_firewall_is_active()`: `ufw` 后端检查 `ufw status 2>/dev/null` 是否含 `Status: active`；`iptables` 后端检查 `[ -f "$XMG_FW_ENABLED_FILE" ]` 或 `iptables -S INPUT 2>/dev/null` 是否存在 `-j $XMG_FW_CHAIN`（或 `ip6tables -S INPUT`）。
  - `xmg_firewall_missing_proxy_ports()`: 若 `xmg_firewall_is_active` 为假直接返回 0；否则枚举已启用入站端口（SOCKS tcp + `PROXY_SOCKS_UDP=1` 时的 udp、VLESS tcp、REALITY tcp），对比 `ufw status` 规则或 `XMG_FW_ALLOW_FILE`（及 `iptables -S $XMG_FW_CHAIN`），逐行输出缺失的 `<port>/<proto>`。

- [ ] **Step 4: 运行测试验证通过**

Run: `I:/Git/bin/bash.exe tests/run.sh tests/cases/test_ui_primitives.sh tests/cases/test_firewall.sh`
Expected: `FAIL=0`

- [ ] **Step 5: Commit**

```bash
git add lib/common.sh lib/firewall.sh tests/cases/test_ui_primitives.sh
git commit -m "feat(ui,firewall): add pure-bash interactive UI primitives and read-only proxy port gap check"
```

---

### Task 2: Xray 官方最优配置对齐与三系统机型自适应

**Files:**
- Modify: `lib/state.sh:74-125, 254-287, 563-580`
- Modify: `lib/render.sh:90-95, 864-872, 1323-1330`
- Modify: `templates/config.template.json:15-22`
- Modify: `lib/xray.sh:239-254, 480-515`
- Modify: `lib/proxy.sh:97-140, 240-275, 450-457`
- Modify: `lib/doctor.sh:500-560, 1080-1120`
- Modify: `tests/cases/test_render.sh`
- Create: `tests/cases/test_adaptive_profile.sh`

**Interfaces:**
- Consumes: `xmg_detect_mem_profile` (`lib/detect.sh`), `xmg_xray_patch_systemd_unit` (`lib/xray.sh`), `xmg_state_get` / `xmg_state_stage` (`lib/state.sh`)
- Produces:
  - `xmg_state_adaptive_buffer_size [mem_profile]` (`lib/state.sh`) -> prints `4` (`extreme_low`), `32` (`low`), `128` (`mid`), `512` (`high`)
  - `XMG_BUFFER_AUTO` state key (`0|1`, default `1` in `xmg_state_defaults`, treated as `0` when missing from legacy `state.env`)
  - `xmg_proxy_apply --buffer-size <KB|auto>` (`lib/proxy.sh`)
  - `xmg_xray_sync_runtime()` (`lib/xray.sh`) -> refreshes drop-in / OpenRC unit + `XMG_BUFFER_SIZE` (when `XMG_BUFFER_AUTO=1`) and re-renders config if managed inbounds exist
  - `_xmg_doctor_buffer_drift_hint()` (`lib/doctor.sh`) -> advisory `[提示]` on stdout/card when `XMG_BUFFER_SIZE` differs from `xmg_state_adaptive_buffer_size` (never increments `has_critical`)

- [ ] **Step 1: 在 `tests/cases/test_render.sh` 与新建 `tests/cases/test_adaptive_profile.sh` 编写失败测试**

1) 在 `tests/cases/test_render.sh` 第 262 行附近追加：
```bash
t_contains "Policy 配置包含官方建议 uplinkOnly: 0" "$C3" '"uplinkOnly": 0'
t_contains "Policy 配置包含官方建议 downlinkOnly: 0" "$C3" '"downlinkOnly": 0'
```
2) 创建 `tests/cases/test_adaptive_profile.sh`，覆盖 Review Focus 第 2 条与三系统自适应：
- `MOCK_MEM_TOTAL_KB=220160` (`extreme_low`) -> `xmg_state_adaptive_buffer_size` 输出 `4`
- `MOCK_MEM_TOTAL_KB=524288` (`low`) -> 输出 `32`
- `MOCK_MEM_TOTAL_KB=1048576` (`mid`) -> 输出 `128`
- `MOCK_MEM_TOTAL_KB=4194304` (`high`) -> 输出 `512`
- 遗留老 `state.env`（显式写 `XMG_BUFFER_SIZE=4` 且不含 `XMG_BUFFER_AUTO` 行）加载后 `XMG_BUFFER_AUTO` 为 `0`，跑无参 `xmg_proxy_apply` 后 `XMG_BUFFER_SIZE` 仍保持 `4`（即使 `MOCK_MEM_TOTAL_KB=4194304`）
- `MOCK_MEM_TOTAL_KB=4194304` 下跑 `xmg_proxy_apply --buffer-size auto` 后 `XMG_BUFFER_SIZE` 更新为 `512` 且 `XMG_BUFFER_AUTO` 为 `1`；再跑 `--buffer-size 64` 后 `XMG_BUFFER_SIZE` 为 `64` 且 `XMG_BUFFER_AUTO` 为 `0`
- 模拟 `MOCK_OS_ID=debian MOCK_INIT=systemd` 与 `MOCK_OS_ID=alpine MOCK_INIT=openrc` 下调用 `xmg_xray_sync_runtime` 分别生成对应服务参数文件（`20-xmg.conf` 与 OpenRC init 脚本）并保持 `XMG_BUFFER_SIZE` 同步
- `xmg_doctor_run --dry-run` 在 `bufferSize` 漂移时输出提示且不导致 exit 1

- [ ] **Step 2: 运行测试确认失败**

Run: `I:/Git/bin/bash.exe tests/run.sh tests/cases/test_render.sh tests/cases/test_adaptive_profile.sh`
Expected: FAIL (`uplinkOnly: 0` missing, `xmg_state_adaptive_buffer_size` not found)

- [ ] **Step 3: 依次实现 `state.sh`、`render.sh`、`templates/config.template.json`、`proxy.sh`、`xray.sh`、`doctor.sh`**

- `lib/state.sh`：
  - `xmg_state_defaults()` 保留 `XMG_BUFFER_SIZE=4`，末尾追加 `XMG_BUFFER_AUTO=1`。
  - `xmg_state_load()` 当 `$XMG_STATE_FILE` 已存在且文件中未出现 `XMG_BUFFER_AUTO=` 时，补 `XMG_STATE[XMG_BUFFER_AUTO]=0`（保留升级兼容性）。
  - `xmg_state_validate()` 校验 `XMG_BUFFER_AUTO` 只能为 `0` 或 `1`。
  - 新增 `xmg_state_adaptive_buffer_size()`：取 `$1` 或 `xmg_detect_mem_profile`，映射 `extreme_low->4`、`low->32`、`mid->128`、`high->512`。
- `lib/render.sh` & `templates/config.template.json`：
  - 在 `_XMG_DEFAULT_CONFIG_TEMPLATE`、`templates/config.template.json`、`_xmg_render_config_bash` 与 `xmg_render_config` jq filter 的 `.policy.levels["0"]` 统一包含 `"connIdle": 60`, `"uplinkOnly": 0`, `"downlinkOnly": 0`, `"bufferSize": <bufsz>`（注意检查 JSON 逗号与 `test_render.sh` 禁忌 token 不冲突）。
- `lib/proxy.sh`：
  - `xmg_proxy_parse_args()` 增加 `--buffer-size` 参数；`xmg_proxy_apply()` 处理 `--buffer-size auto`（`XMG_BUFFER_AUTO=1` 并写入 `xmg_state_adaptive_buffer_size`）或正整数（`XMG_BUFFER_AUTO=0`、`XMG_BUFFER_SIZE=<n>`）；未传 `--buffer-size` 时，若 `XMG_BUFFER_AUTO=1` 且 `XMG_TEST_MODE != 1`，同步一次 `xmg_state_adaptive_buffer_size`（使新装/重渲染天然随内存升配或降配同步）。
- `lib/xray.sh`：
  - 新增 `xmg_xray_sync_runtime()`：按当前 `os.sh` + `detect.sh` 刷新 `xmg_xray_patch_systemd_unit`（Debian/Ubuntu 写 systemd drop-in、Alpine 写 OpenRC 脚本），并在 `state.sh` 可用且 `XMG_BUFFER_AUTO=1` 时调用 `xmg_proxy_apply --buffer-size auto` 重渲染配置。
- `lib/doctor.sh`：
  - 新增 `_xmg_doctor_buffer_drift_hint()`，仅当存在 `state.env` 且当前 `XMG_BUFFER_SIZE` 与 `xmg_state_adaptive_buffer_size` 不一致时在 `[Xray]` 区块输出 `[提示] bufferSize=X，当前机型推荐 Y (可执行 xmg proxy apply --buffer-size auto 同步)`。

- [ ] **Step 4: 运行相关测试验证通过**

Run: `I:/Git/bin/bash.exe tests/run.sh tests/cases/test_render.sh tests/cases/test_render_extreme.sh tests/cases/test_state.sh tests/cases/test_upgrade_preserve.sh tests/cases/test_doctor.sh tests/cases/test_core.sh tests/cases/test_os_alpine.sh tests/cases/test_adaptive_profile.sh`
Expected: 全部 `FAIL=0`

- [ ] **Step 5: Commit**

```bash
git add lib/state.sh lib/render.sh templates/config.template.json lib/xray.sh lib/proxy.sh lib/doctor.sh tests/cases/test_render.sh tests/cases/test_adaptive_profile.sh
git commit -m "feat(render,runtime): align Xray policy best practices and 3-OS adaptive bufferSize/runtime sync"
```

---

### Task 3: REALITY 域名测速、验真、SNI-Dest 同步修复与 `reality-sni` CLI

**Files:**
- Modify: `lib/proxy.sh:97-140, 216-360, 1688-1775`
- Modify: `xmg:213-229, 28-40`
- Test: `tests/cases/test_reality_switch.sh` (Create)
- Modify: `tests/cases/test_reality_targets.sh`

**Interfaces:**
- Consumes: `_xmg_proxy_reality_pool_for_region`, `_xmg_proxy_reality_probe_domain`, `_xmg_proxy_reality_is_gfw_blocked_domain`, `_xmg_proxy_reality_is_cdn_headers`, `_xmg_proxy_ip_country`, `xmg_proxy_apply`, `xmg_proxy_reality_link` (`lib/proxy.sh`)
- Produces:
  - `xmg_proxy_apply --exclude <csv>`
  - `xmg_proxy_reality_auto_target [region_override] [exclude_csv]`
  - `xmg_proxy_reality_probe_pool [region_override]` -> stdout lines `domain|ok(1/0)|ms|country|reason`
  - `xmg_proxy_reality_check_domain <domain>` -> stdout details, exit `0`/`1`
  - `xmg_proxy_reality_sni_cli [list|next|set|check] ...` (`xmg proxy reality-sni ...`)

- [ ] **Step 1: 编写 `tests/cases/test_reality_switch.sh` 失败测试**

覆盖 Review Focus 第 3 条及所有 Spec 定案边界：
1) **SNI-Dest 同步修复**：
   - 曾设定 `ftp.jaist.ac.jp` (`dest=ftp.jaist.ac.jp:443`)，再跑 `xmg_proxy_apply --reality on --reality-sni ftp.riken.jp`（未传 `--reality-dest`），`PROXY_REALITY_DEST` 必须同步变为 `ftp.riken.jp:443`。
   - 若曾显式设自定义 `--reality-dest custom.backend.local:8443`，再跑 `xmg_proxy_apply --reality on --reality-sni ftp.tsukuba.wide.ad.jp`（未传 `--reality-dest`），`PROXY_REALITY_DEST` 必须保留 `custom.backend.local:8443` 不被覆盖！
   - 传入逗号分隔多 SNI `--reality-sni "ftp.riken.jp,ftp.jaist.ac.jp"` 时，`PROXY_REALITY_DEST` 同步为主域名 `ftp.riken.jp:443`。
2) **`--exclude` 与 `xmg_proxy_reality_auto_target` 排除当前源**：
   - `XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_auto_target "" "ftp.jaist.ac.jp"` 返回 `ftp.riken.jp`（跳过 `ftp.jaist.ac.jp`）。
   - `xmg_proxy_apply --reality on --reality-sni auto --exclude ftp.jaist.ac.jp` 写入 `ftp.riken.jp`。
3) **`xmg_proxy_reality_probe_pool` 与 `check`**：
   - 测试桩 `XMG_MOCK_REALITY_PROBE_POOL` 或 `_xmg_proxy_reality_probe_domain` 下，`probe_pool JP` 输出 `domain|ok|ms|country|reason`；`check google.com` 返回 `1` 并提示被墙黑名单；`XMG_MOCK_REALITY_CHECK_FAIL=1` 下 `check` 返回 `1`。
4) **`xmg_proxy_reality_sni_cli` 契约**：
   - `PROXY_REALITY_ENABLED=0` 时执行 `next` 或 `set ftp.riken.jp` 返回 `2` 且 `PROXY_REALITY_ENABLED` 仍为 `0`；加 `--enable` 时启用并应用。
   - `PROXY_REALITY_ENABLED=1` 时，`next` 排除当前 `ftp.jaist.ac.jp` 并切换到次优源且打印 `vless://` 链接。
   - `set bad.example` 在 `XMG_MOCK_REALITY_CHECK_FAIL=1` 下返回 `2` 且不改写 `state.env`；加 `--force` 返回 `0` 并应用写入。
   - `bash "$MAIN" proxy reality-sni check google.com` 返回 `1`。

- [ ] **Step 2: 运行测试确认失败**

Run: `I:/Git/bin/bash.exe tests/run.sh tests/cases/test_reality_switch.sh`
Expected: FAIL

- [ ] **Step 3: 在 `lib/proxy.sh` 与 `xmg` 实现全部逻辑**

- `lib/proxy.sh`:
  - `xmg_proxy_parse_args()` 新增 `--exclude`。
  - `xmg_proxy_apply()` 在覆写草稿前记录 `_prev_sni="$(xmg_state_get PROXY_REALITY_SNI "")"` 与 `_prev_dest="$(xmg_state_get PROXY_REALITY_DEST "")"`；计算 `_prev_primary="${_prev_sni%%,*}"`（去空白）；若 `PARAMS[reality_sni]` 非空且 `PARAMS[reality_dest]` 为空：当 `_prev_dest` 为空、等于历史默认值或等于 `${_prev_primary}:443` 时，将 `PROXY_REALITY_DEST` 同步为 `${_first_new_sni}:443`；否则保留 `_prev_dest` 并打印提示。当 `reality_sni=auto` 或 `_need_auto=1` 时把 `${PARAMS[exclude]:-}` 传给 `xmg_proxy_reality_auto_target`。
  - `xmg_proxy_reality_auto_target [region_override] [exclude_csv]`：支持逗号分隔排除列表（忽略空白、大小写归一）；当地区池全被排除/不可用且当前为非 US 或 US 池全不可用时，按优先级探测剩余区池找到可用替代源，全失败才回落首个未被排除的静态兜底。
  - `xmg_proxy_reality_probe_pool [region_override]`：在非测试模式（`XMG_TEST_MODE != 1`）下对当前池（最多 4~6 个域名）用受控后台并发（最多 4 个并发子任务写各自临时文件后 `wait` 汇总，避免 `curl` 串行卡 15 秒；测试模式直接顺序/走桩）输出 `domain|ok|ms|country|reason`。拆出 `_xmg_proxy_reality_probe_reason <domain>` 返回细分失败原因（`gfw_blocked` / `cdn` / `redirect_or_http` / `no_tls13_h2` / `timeout`），不留孤立死函数。
  - `xmg_proxy_reality_check_domain <domain>`：校验格式、GFW 名单及实测（`XMG_TEST_MODE=1` 时跳过外网探测除非设置 `XMG_MOCK_REALITY_CHECK_FAIL=1`），打印人类可读结果并返回 `0`/`1`。
  - `xmg_proxy_reality_sni_cli` 实现 `list` / `next` / `set` / `check` 及 `--region` / `--dest` / `--force` / `--enable` 参数解析与完整退出码约定（`0`/`1`/`2`）。
- `xmg`：在 `proxy)` 分支增加 `reality-sni)` 路由至 `xmg_proxy_reality_sni_cli`，并在 `xmg_usage` 补充说明。

- [ ] **Step 4: 运行相关测试验证通过**

Run: `I:/Git/bin/bash.exe tests/run.sh tests/cases/test_reality_targets.sh tests/cases/test_reality_switch.sh tests/cases/test_proxy_cli.sh tests/cases/test_share_link.sh`
Expected: 全部 `FAIL=0`

- [ ] **Step 5: Commit**

```bash
git add lib/proxy.sh xmg tests/cases/test_reality_switch.sh
git commit -m "feat(reality): add domain benchmark/check/switch CLI and fix SNI-dest sync"
```

---

### Task 4: 代理主面板瘦身、多代理并行属性编辑与交互换域名面板

**Files:**
- Modify: `lib/proxy.sh:1777-2018`
- Test: `tests/cases/test_proxy_menu_ux.sh` (Create)

**Interfaces:**
- Consumes: `xmg_ui_*` (`lib/common.sh`), `xmg_firewall_missing_proxy_ports`, `xmg_firewall_allow_basic` (`lib/firewall.sh`, 按需加载), `xmg_proxy_reality_probe_pool`, `xmg_proxy_reality_check_domain`, `xmg_proxy_reality_auto_target`, `xmg_proxy_apply`, `xmg_proxy_reality_link`, `xmg_proxy_vless_link` (`lib/proxy.sh`)
- Produces:
  - `xmg_proxy_print_compact_table()`
  - `xmg_proxy_links_summary [all|reality|vless|socks]`
  - `xmg_proxy_suggest_free_port <preferred_port>`
  - `xmg_proxy_reality_domain_menu()`
  - `xmg_proxy_edit_reality()`, `xmg_proxy_edit_vless()`, `xmg_proxy_edit_socks()`
  - `xmg_proxy_vless_wizard()`, `xmg_proxy_socks_wizard()`, `xmg_proxy_advanced_menu()`
  - Refactored `xmg_proxy_menu()` (6 core options + compact table)

- [ ] **Step 1: 编写 `tests/cases/test_proxy_menu_ux.sh` 失败测试**

覆盖 Review Focus 第 4 条（多代理并行协同）与全部代理 UX 行为：
1) 同时启用 REALITY (`8443`)、VLESS (`443`)、SOCKS (`1080`) 时，`xmg_proxy_print_compact_table` 逐行展示三者端口/状态且绝不回显密码与私钥，且不包含 `vless://` 长串。
2) `xmg_proxy_links_summary all` 同时包含 `XMG-VLESS-REALITY`、`XMG-VLESS-CDN`、`XMG-VLESS-Direct` 与 SOCKS5 连接摘要（不回显明文密码或提示已隐藏/按需确认）。
3) `xmg_proxy_suggest_free_port 443` 当 VLESS 已占用 `443` 时自动避让并返回空闲备用端口（如 `8443` 或 `2053`）；当 `443` 和 `8443` 均被占用时跳过两者推荐下一个空闲端口。
4) `xmg_proxy_edit_reality` 单项修改端口（例如通过管道输入 `1\n9443\ns\n`）仅改 `PROXY_REALITY_PORT=9443`，并行运行中的 `PROXY_VLESS_PORT`、`PROXY_VLESS_UUID`、`PROXY_VLESS_EXTERNAL_PORT` 完整保留不变；输入 `q` 放弃时不改 `state.env`。
5) `xmg_proxy_edit_socks` 正确回填当前 `PROXY_SOCKS_USER`，密码留空保持原密码，且输入与 VLESS/REALITY 冲突的端口时即时拦截提示。
6) `xmg_proxy_reality_domain_menu`：
   - 当 `PROXY_REALITY_ENABLED=0` 输入 `n` 时不修改 `state.env` 并返回；
   - 当 `PROXY_REALITY_ENABLED=1` 输入 `a\ny\n0\n` 时自动切换到下一个候选域名并同步更新 `PROXY_REALITY_DEST` 且输出新链接；
   - 输入 `t\n2\n0\n` 从测速列表选第 2 项并切换。
7) `xmg_proxy_menu <<< "0"` 干净退出返回 0。

- [ ] **Step 2: 运行测试确认失败**

Run: `I:/Git/bin/bash.exe tests/run.sh tests/cases/test_proxy_menu_ux.sh`
Expected: FAIL (`xmg_proxy_print_compact_table: command not found`)

- [ ] **Step 3: 重构 `lib/proxy.sh` 交互层**

- 实现 `xmg_proxy_print_compact_table`（通过 `/proc/net/tcp{,6}` 或 `xmg_proc_port_listening` 只读标出 `[监听中]`/`[未监听]`，输出仅 ~5 行，绝不吐出私钥/密码/长链接）。
- 实现 `xmg_proxy_links_summary`（汇总打印所有已启用方案链接及参数卡片；若检测到 `qrencode` 且处于交互模式提示可选打印 ANSI 二维码）。
- 实现 `xmg_proxy_suggest_free_port` 与 `_xmg_proxy_read_port`（输入端口时实时检查另外两项已启用协议端口，若冲突立即提示重输）。
- 实现简化版首次向导（`xmg_proxy_reality_wizard`、`xmg_proxy_vless_wizard`、`xmg_proxy_socks_wizard`：自动生成 UUID/密钥/默认值，仅确认核心项；明确提示 `PROXY_PUBLIC_HOST` 勿填套用 Cloudflare 小黄云域名以免污染并行 REALITY 链接）与独立**属性编辑卡片**（`xmg_proxy_edit_reality` / `xmg_proxy_edit_vless` / `xmg_proxy_edit_socks`：已启用协议点 `2`/`4`/`5` 自动进属性卡片，支持按号单项修改、`s` 保存、`d` 停用、`q` 取消）。
- 实现 `xmg_proxy_reality_domain_menu`（`a` 自动下一跳 / `t` 测速表选号 / `c` 自定义验真重试或强制 / `g` 切区，换完自动输出新链接，并检测 `xmg_firewall_missing_proxy_ports` 提示同步放行）。
- 重构 `xmg_proxy_menu` 为 6 项核心菜单 + `xmg_proxy_advanced_menu`（收容停用、独立 keygen、导出 `state.export.env`、修改全局 `PROXY_PUBLIC_HOST`）。

- [ ] **Step 4: 运行测试验证通过**

Run: `I:/Git/bin/bash.exe tests/run.sh tests/cases/test_proxy_menu_ux.sh tests/cases/test_proxy_cli.sh tests/cases/test_reality_switch.sh`
Expected: 全部 `FAIL=0`

- [ ] **Step 5: Commit**

```bash
git add lib/proxy.sh tests/cases/test_proxy_menu_ux.sh
git commit -m "feat(proxy): redesign 6-item proxy panel, property editors, multi-proxy guards, and REALITY switcher UI"
```

---

### Task 5: WARP 面板瘦身、GEO 菜单与 VPS 一键推荐调优 (`xmg_tune_auto`)

**Files:**
- Modify: `lib/warp.sh:2317-2347, 2388-2535, 2771-2995`
- Modify: `lib/tune.sh:2197-2273`
- Modify: `xmg:265-280`
- Test: `tests/cases/test_warp_tune_ux.sh` (Create)

**Interfaces:**
- Consumes: `xmg_ui_*` (`lib/common.sh`), `xmg_warp_geo_cmd`, `xmg_warp_enable`, `xmg_warp_disable`, `xmg_warp_auto_apply`, `xmg_tune_bbr_enable`, `xmg_tune_net_optimize`, `xmg_tune_time_sync`, `xmg_tune_mem_profile`, `xmg_tune_swap_total_mb`
- Produces:
  - `_xmg_warp_save_probe_cache <summary>` & `_xmg_warp_last_probe_summary()` (`lib/warp.sh`)
  - `xmg_warp_geo_menu()`, `xmg_warp_manage_menu()`, slimmed 6-item `xmg_warp_menu()` (`lib/warp.sh`)
  - `xmg_tune_auto()` (`lib/tune.sh`) & `xmg tune auto` route (`xmg`), updated `xmg_tune_menu()` placing `一键应用本机推荐优化` first

- [ ] **Step 1: 编写 `tests/cases/test_warp_tune_ux.sh` 失败测试**

覆盖 Review Focus 第 5 条（非阻塞 WARP 菜单）与一键调优：
1) 注入会失败报错的 `curl()` 桩函数后运行 `XMG_NO_CLEAR=1 xmg_warp_menu <<< "0"`：菜单正常渲染并退出 0，且绝未调用 `curl`；若存在 `.last_probe` 缓存文件，摘要正确显示缓存文本；无缓存时显示 `未探测`。
2) `xmg_warp_geo_menu <<< "0"` 正常显示当前 GEO 档位并退出。
3) `xmg_tune_auto` 在 mock 环境下依次调用 `xmg_tune_bbr_enable`、`xmg_tune_net_optimize`、`xmg_tune_time_sync`（即使某一非致命项在受限容器返回非 0 也不中断后续步骤）；在 `MOCK_MEM_TOTAL_KB=220160`（`extreme_low`）且 `MOCK_SWAP_TOTAL_MB=0`、非测试或管道输入 `n\n` 时优雅跳过创建 Swap。
4) CLI 路由：`xmg tune auto` 调用 `xmg_tune_auto`；`xmg tune bogus` 仍返回 2。

- [ ] **Step 2: 运行测试确认失败**

Run: `I:/Git/bin/bash.exe tests/run.sh tests/cases/test_warp_tune_ux.sh`
Expected: FAIL (`xmg_tune_auto: command not found` / `xmg_warp_geo_menu: command not found`)

- [ ] **Step 3: 实现 `lib/warp.sh`、`lib/tune.sh` 与 `xmg`**

- `lib/warp.sh`:
  - 新增 `_xmg_warp_save_probe_cache` / `_xmg_warp_last_probe_summary`（写入 `${XMG_WARP_DIR:-$XMG_HOME/warp}/.last_probe`）；在 `xmg_warp_status` / `xmg_warp_test_unlock` / `xmg_warp_auto_apply` 获得出口状态后顺带更新缓存。
  - 重构 `xmg_warp_menu` 为 3 行只读摘要 + 6 个简洁选项（1 一键配置/开全局、2 分流+选 GEO 档位、3 关闭、4 状态与解锁测试、5 优选端点、6 GEO 与凭据高级管理 `xmg_warp_geo_menu` / `xmg_warp_manage_menu`、0 返回）。
- `lib/tune.sh`:
  - 新增 `xmg_tune_auto()`: 打印当前系统与机型档位 → 执行 `xmg_tune_bbr_enable || true` → `xmg_tune_net_optimize || true` → `xmg_tune_time_sync || true` → 检测若 `extreme_low` 且 Swap 为 0 且未受容器禁 swap 时用 `xmg_ui_confirm "检测到极低内存(<=256MB)且无 Swap，是否创建轻量 Swap 防 OOM?" Y` 引导建 Swap。
  - 更新 `xmg_tune_menu()` 把 `1. 一键应用本机推荐优化 (BBR + 网络分档 + 时间同步)` 置顶。
- `xmg`: 在 `tune)` 子命令增加 `auto) shift; xmg_tune_auto "$@" ;;` 并更新 `xmg_usage`。

- [ ] **Step 4: 运行测试验证通过**

Run: `I:/Git/bin/bash.exe tests/run.sh tests/cases/test_warp_tune_ux.sh tests/cases/test_warp.sh tests/cases/test_tune_oom_guard.sh`
Expected: 全部 `FAIL=0`

- [ ] **Step 5: Commit**

```bash
git add lib/warp.sh lib/tune.sh xmg tests/cases/test_warp_tune_ux.sh
git commit -m "feat(warp,tune): streamline WARP panel with non-blocking cache, GEO menu, and one-click tune auto"
```

---

### Task 6: 主控制台首页 (`menu.sh`)、一键开局 (`wizard`)、聚合运维菜单与 `monitor.sh` 升级

**Files:**
- Modify: `xmg:28-74, 188-200, 445-451`
- Modify: `lib/menu.sh:253-340`
- Modify: `lib/monitor.sh:55-134`
- Modify: `lib/update.sh:731-793`
- Modify: `lib/maint.sh:567-644`
- Modify: `tests/cases/test_cli_facade.sh`
- Test: `tests/cases/test_dashboard_ux.sh` (Create)

**Interfaces:**
- Consumes: `xmg_ui_*`, `xmg_system_refresh_basic`, `xmg_proc_port_listening`, `xmg_firewall_is_active`, `xmg_firewall_missing_proxy_ports`, `xmg_firewall_allow_basic`, `xmg_proxy_*`, `xmg_warp_menu`, `xmg_core_install`, `xmg_xray_*`, `xmg_tune_auto`, `xmg_tune_menu`, `xmg_ssh_menu`, `xmg_doctor_run`, `xmg_selftest_run`, `xmg_maint_*`, `xmg_update_*`, `xmg_uninstall_*`
- Produces:
  - `xmg_menu_draw_dashboard()`
  - `xmg_menu_core_xray()`
  - `xmg_menu_security()`
  - `xmg_menu_vps_ops()`
  - `xmg_menu_self_mgmt()`
  - `xmg_onboarding_wizard()` (CLI `xmg wizard` + dashboard `w`)
  - Refactored `xmg_menu_show()` & `xmg_menu_loop()` (3+3 dual-pillar layout + `w/m/u/r/0/q` + custom module fallback `7+`)
  - Enhanced `xmg_monitor_draw()` & non-recursive `xmg_monitor_loop()`

- [ ] **Step 1: 编写 `tests/cases/test_dashboard_ux.sh` 失败测试并检查 `test_cli_facade.sh`**

覆盖 Review Focus 第 5 条与全部控制台/入口/向导契约：
1) `xmg` 无参调用 mocked `xmg_menu_loop`（而不是 `xmg_monitor_loop`）；`xmg monitor` 仍调用 `xmg_monitor_loop`；`xmg wizard` 调用 `xmg_onboarding_wizard`。
2) `xmg_menu_discover_modules` 仍发现所有带 `# XMG_MENU_LABEL:` 的模块（保障 `test_entrypoint.sh`、`test_doctor.sh` 等）。
3) 构造多代理并行 `state.env`（REALITY 8443 + VLESS 443），运行 `xmg_menu_draw_dashboard` 验证输出包含：`【代理配置与出站】`、`【VPS 维护与安全】`（在 `xmg_menu_show`）、并行 `REALITY` 与 `VLESS+TLS` 状态行、绝不含 `PROXY_SOCKS_PASS` 或 `PROXY_REALITY_PRIVATE_KEY`、不发起外部网络请求。
4) `xmg_menu_loop <<< "0"` 与 `xmg_menu_loop <<< "q"`、`xmg_menu_loop </dev/null` 均返回 `0`（注意避免 `exit 0` 直接杀掉测试壳进程，使用 `return 0` 退出菜单循环！）。
5) `xmg_onboarding_wizard` 在 mock `xmg_core_install` / `xmg_tune_auto` / `xmg_proxy_reality_wizard` / `xmg_firewall_allow_basic` 下完成 4 步管道驱动闭环。
6) `xmg_monitor_draw` 保持 `test_monitor.sh` 全部既有断言（`XMG Monitor (Real-Time)`、`[q]`、`2222/SSH`）并额外渲染已启用代理端口与 WARP 状态。

- [ ] **Step 2: 运行测试确认失败**

Run: `I:/Git/bin/bash.exe tests/run.sh tests/cases/test_dashboard_ux.sh tests/cases/test_monitor.sh`
Expected: FAIL (`xmg_menu_draw_dashboard: command not found` / `xmg wizard` unknown)

- [ ] **Step 3: 实现 `xmg`、`lib/menu.sh`、`lib/monitor.sh`、`lib/update.sh`、`lib/maint.sh`**

- `xmg`:
  - 默认 `local sub="${1:-menu}"`；新增 `wizard)` 分支调用 `xmg_menu_source_module` 或直接加载所需模块执行 `xmg_onboarding_wizard`（或把 `xmg_onboarding_wizard` 放 `menu.sh` 内按需 source `core.sh`/`xray.sh`/`tune.sh`/`proxy.sh`/`firewall.sh`）；更新 `xmg_usage` 文本。
  - 注意：`xmg_menu_loop` 退出输入 `0` / `q` 时应 `return 0`（而非 `exit 0`），这样无论作为顶层或被 `monitor` 调用、或在单元测试同进程执行都安全可控！
- `lib/menu.sh`:
  - 保留 `xmg_menu_discover_modules` 与静态扫描全部逻辑，记录内置已被 3+3 聚合接管的模块文件名（`proxy.sh`, `warp.sh`, `core.sh`, `xray.sh`, `firewall.sh`, `ssh.sh`, `tune.sh`, `doctor.sh`, `selftest.sh`, `maint.sh`, `update.sh`, `uninstall.sh`），未在内置集合中的自定义模块自动挂到 `7+`。
  - 实现 `xmg_menu_draw_dashboard`（只读状态文件与 `/proc`：OS+内存+负载、Xray 版本+状态+BBR+防火墙、多代理并行逐行、WARP 状态；未部署时高亮提示 `[w] 一键开局`）。
  - 实现 `xmg_menu_core_xray`、`xmg_menu_security`、`xmg_menu_vps_ops`（含急救二级子菜单）、`xmg_menu_self_mgmt`（由 `u` 触发）、`xmg_onboarding_wizard`。
  - `xmg_menu_loop` 支持 `1..6`、`7+`（动态扩展）、`w`/`W`、`m`/`M`（若 `_XMG_IN_MONITOR=1` 则 `return 0` 回到外层监控防止嵌套递归！）、`u`/`U`、`r`/`R`、`0`/`q`/`Q`。
- `lib/monitor.sh`:
  - 设置 `_XMG_IN_MONITOR=1` 调用 `xmg_menu_loop`；增强 `xmg_monitor_draw` 在 `监听端口` 下追加已启用的非 80/443 代理端口（只读读取 `$XMG_STATE_FILE` 若存在，不调用 `xmg_state_init` 创建文件！）及 WARP 状态。
- `lib/update.sh` & `lib/maint.sh`:
  - 收紧各自交互菜单文案与高低频次级菜单分层（保留全部函数名与已有菜单单元测试兼容）。
- `tests/cases/test_cli_facade.sh`: 补充 `xmg` 无参走 `MOCK_MENU_LOOP`、`xmg monitor` 走 `MOCK_MONITOR_LOOP`、`xmg wizard`、`xmg tune auto` 与 `xmg proxy` 门面检查。

- [ ] **Step 4: 运行相关测试验证通过**

Run: `I:/Git/bin/bash.exe tests/run.sh tests/cases/test_dashboard_ux.sh tests/cases/test_monitor.sh tests/cases/test_entrypoint.sh tests/cases/test_cli_facade.sh tests/cases/test_maint.sh`
Expected: 全部 `FAIL=0`

- [ ] **Step 5: Commit**

```bash
git add xmg lib/menu.sh lib/monitor.sh lib/update.sh lib/maint.sh tests/cases/test_dashboard_ux.sh tests/cases/test_cli_facade.sh
git commit -m "feat(panel): launch dual-pillar dashboard, onboarding wizard, consolidated submenus, and multi-proxy monitor"
```

---

### Task 7: 文档同步、清单校验与全量 100 分质量门禁验收

**Files:**
- Modify: `README.md`
- Verify: `xmg.files`, `tests/score.sh`, `tests/run.sh`

**Interfaces:**
- Consumes: 全部 `lib/*.sh`、`xmg`、`tests/score.sh`、`tests/run.sh`
- Produces: 最新 `README.md` 与 `100 / 100` 全绿验收基线

- [ ] **Step 1: 同步更新 `README.md` 与检查 `xmg.files` / 测试覆盖率**

更新 `README.md` 中的命令示例与核心功能介绍：反映 `xmg` 默认进主控制台、`xmg monitor`、`xmg wizard`、`xmg tune auto`、`xmg proxy reality-sni [list|next|set|check]` 与 `--buffer-size` 说明；核对所有 `lib/*.sh` 在 `tests/cases/` 均被 `>= 2` 个测试文件引用且在 `xmg.files` 中登记完整。

- [ ] **Step 2: 运行全量单元测试套件**

Run: `I:/Git/bin/bash.exe tests/run.sh`
Expected: 所有用例文件（原 34 个 + 新增 6 个）全部通过，`FAIL=0`

- [ ] **Step 3: 运行 100 分自动化工程质量评分器与框架自检**

Run: `I:/Git/bin/bash.exe tests/score.sh`
Expected: 5 个维度全部 `20 / 20`，`综合总分 : 100 / 100`，退出码 `0`

- [ ] **Step 4: 检查若有扣分项（`SC2155` / 孤立函数 / `read` 缺 `-r` / 管道 / 覆盖度）立即修复并复跑 Step 2 & Step 3**

- [ ] **Step 5: Commit**

```bash
git add README.md
git commit -m "docs: update README for redesigned console, wizard, tune auto, and reality-sni commands"
```

---

## Self-Review Check (Completed)

1. **Spec Coverage**:
   - §5.1 UI primitives -> Task 1
   - §5.2 Dashboard (`xmg` default `menu`, 3+3 dual-pillar layout, `monitor.sh` multi-proxy) -> Task 6
   - §5.3 Onboarding wizard (`xmg wizard` / `w`) -> Task 6
   - §5.4 Proxy panel slimdown, property editors, multi-proxy coexistence guards -> Task 4
   - §5.5 REALITY switching engine, SNI-`dest` bug fix, `--exclude`, `reality-sni` CLI, interactive switcher -> Task 3 & Task 4
   - §5.6 Consolidated menus (`core+xray`, `firewall+ssh`, `vps_ops`, `self_mgmt`), WARP slim + GEO + cache, `tune auto` -> Task 5 & Task 6
   - §5.7 Xray official `policy.levels.0` (`uplinkOnly: 0`, `downlinkOnly: 0`, adaptive `bufferSize`) + 3-OS runtime sync & `doctor` hint -> Task 2
2. **Step Scan**: Every task has concrete file paths, line ranges, signatures, concrete assertions, exact Windows Git Bash test commands, and commit messages. No `TBD` or hand-wavy steps.
3. **Type / Name Consistency**: Verified exact names across all tasks (`xmg_ui_prompt_input`, `xmg_ui_prompt_secret`, `xmg_ui_confirm`, `xmg_ui_banner`, `xmg_firewall_is_active`, `xmg_firewall_missing_proxy_ports`, `xmg_state_adaptive_buffer_size`, `xmg_xray_sync_runtime`, `xmg_proxy_reality_probe_pool`, `xmg_proxy_reality_check_domain`, `xmg_proxy_reality_sni_cli`, `xmg_proxy_reality_domain_menu`, `xmg_proxy_print_compact_table`, `xmg_proxy_links_summary`, `xmg_proxy_suggest_free_port`, `xmg_tune_auto`, `xmg_onboarding_wizard`, `xmg_menu_draw_dashboard`, `xmg_menu_core_xray`, `xmg_menu_security`, `xmg_menu_vps_ops`, `xmg_menu_self_mgmt`).
4. **Review Focus**: All 5 uncovered input/failure classes listed in `## Review Focus` are explicitly mapped to concrete assertions in Tasks 1–6.
5. **Proportion**: Plan stays concise and specification-driven without pre-writing whole production module implementations.
