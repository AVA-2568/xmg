#!/usr/bin/env bash
# 主控制台双主线首页、一键开局向导、聚合子菜单与多代理监控测试
# shellcheck shell=bash

_DU_SRC="$TESTS_DIR/.."

_DU_HAS_HOME="${XMG_HOME+x}"
_DU_HAS_LIB="${XMG_LIB_DIR+x}"
_DU_HAS_ETC="${XMG_ETC_DIR+x}"
_DU_HAS_STATE_DIR="${XMG_XRAY_STATE_DIR+x}"
_DU_HAS_STATE_FILE="${XMG_STATE_FILE+x}"
_DU_HAS_WARP_DIR="${XMG_WARP_DIR+x}"
_DU_HAS_WARP_ENV="${XMG_WARP_ENV_FILE+x}"
_DU_HAS_NO_CLEAR="${XMG_NO_CLEAR+x}"
_DU_HAS_TEST_MODE="${XMG_TEST_MODE+x}"
_DU_HAS_IN_MON="${_XMG_IN_MONITOR+x}"

_DU_SAVED_HOME="${XMG_HOME-}"
_DU_SAVED_LIB="${XMG_LIB_DIR-}"
_DU_SAVED_ETC="${XMG_ETC_DIR-}"
_DU_SAVED_STATE_DIR="${XMG_XRAY_STATE_DIR-}"
_DU_SAVED_STATE_FILE="${XMG_STATE_FILE-}"
_DU_SAVED_WARP_DIR="${XMG_WARP_DIR-}"
_DU_SAVED_WARP_ENV="${XMG_WARP_ENV_FILE-}"
_DU_SAVED_NO_CLEAR="${XMG_NO_CLEAR-}"
_DU_SAVED_TEST_MODE="${XMG_TEST_MODE-}"
_DU_SAVED_IN_MON="${_XMG_IN_MONITOR-}"

_DU_TMP="$(mktemp -d)"
_DU_ROOT_BASHPID="${BASHPID:-$$}"
# monitor 子 shell 会恢复继承的 EXIT trap；只允许根测试 shell 清理临时目录。
trap 'if [ "${BASHPID:-$$}" = "$_DU_ROOT_BASHPID" ]; then rm -rf "$_DU_TMP"; fi' EXIT

# ==================================================================
# 1. xmg 入口路由：无参默认进 menu、monitor 进实时监控、wizard 进开局向导
# ==================================================================
_DU_MOCK_LIB="$_DU_TMP/mock_lib"
mkdir -p "$_DU_MOCK_LIB"

cat > "$_DU_MOCK_LIB/common.sh" <<'EOF'
xmg_color_init() { :; }
xmg_info() { echo "[INFO] $*"; }
xmg_warn() { echo "[WARN] $*"; }
xmg_error() { echo "[ERROR] $*"; }
xmg_die() { echo "[DIE] $*"; exit 1; }
xmg_cmd_exists() { command -v "$1" >/dev/null 2>&1; }
EOF

cat > "$_DU_MOCK_LIB/system.sh" <<'EOF'
xmg_system_refresh_all() { :; }
xmg_system_print_summary() { :; }
EOF

cat > "$_DU_MOCK_LIB/menu.sh" <<'EOF'
xmg_menu_loop() { echo "MOCK_MENU_LOOP"; }
xmg_onboarding_wizard() { echo "MOCK_ONBOARDING_WIZARD:$*"; }
EOF

cat > "$_DU_MOCK_LIB/monitor.sh" <<'EOF'
xmg_monitor_loop() { echo "MOCK_MONITOR_LOOP"; }
EOF

_du_noarg_out="$(XMG_LIB_DIR="$_DU_MOCK_LIB" bash "$_DU_SRC/xmg" 2>&1 || true)"
t_equals "xmg 无参默认进入 xmg_menu_loop" "$_du_noarg_out" "MOCK_MENU_LOOP"
t_not_contains "xmg 无参不再进入 xmg_monitor_loop" "$_du_noarg_out" "MOCK_MONITOR_LOOP"

_du_mon_out="$(XMG_LIB_DIR="$_DU_MOCK_LIB" bash "$_DU_SRC/xmg" monitor 2>&1 || true)"
t_equals "xmg monitor 仍进入 xmg_monitor_loop" "$_du_mon_out" "MOCK_MONITOR_LOOP"

_du_wiz_out="$(XMG_LIB_DIR="$_DU_MOCK_LIB" bash "$_DU_SRC/xmg" wizard 2>&1 || true)"
t_equals "xmg wizard 路由到 xmg_onboarding_wizard" "$_du_wiz_out" "MOCK_ONBOARDING_WIZARD:"

_du_help="$(XMG_LIB_DIR="/nonexistent" bash "$_DU_SRC/xmg" help 2>&1 || true)"
t_contains "xmg help 包含 xmg wizard" "$_du_help" "xmg wizard"
t_contains "xmg help 包含 xmg monitor" "$_du_help" "xmg monitor"
t_contains "xmg help 包含 xmg menu" "$_du_help" "xmg menu"

# ==================================================================
# 2. 模块发现兼容性与 7+ 外部自定义模块挂载
# ==================================================================
unset XMG_MENU_SH_LOADED XMG_COMMON_SH_LOADED XMG_SYSTEM_SH_LOADED XMG_MONITOR_SH_LOADED \
      XMG_STATE_SH_LOADED XMG_UPDATE_SH_LOADED XMG_MAINT_SH_LOADED XMG_OS_SH_LOADED
export XMG_HOME="$_DU_SRC"
export XMG_LIB_DIR="$_DU_SRC/lib"
export XMG_NO_CLEAR=1

# shellcheck source=/dev/null
source "$_DU_SRC/lib/common.sh"
# shellcheck source=/dev/null
source "$_DU_SRC/lib/system.sh"
# shellcheck source=/dev/null
source "$_DU_SRC/lib/menu.sh"

xmg_menu_discover_modules force
_du_disc_funcs="$(printf '%s\n' "${XMG_MENU_FUNCS[@]}")"
t_contains "xmg_menu_discover_modules 保留发现 xmg_proxy_menu" "$_du_disc_funcs" "xmg_proxy_menu"
t_contains "xmg_menu_discover_modules 保留发现 xmg_core_menu" "$_du_disc_funcs" "xmg_core_menu"
t_contains "xmg_menu_discover_modules 保留发现 xmg_doctor_menu" "$_du_disc_funcs" "xmg_doctor_menu"
t_contains "xmg_menu_discover_modules 保留发现 xmg_maint_menu" "$_du_disc_funcs" "xmg_maint_menu"
t_contains "xmg_menu_discover_modules 保留发现 xmg_update_menu" "$_du_disc_funcs" "xmg_update_menu"

# 构造带自定义模块的隔离目录，验证内置已聚合模块不重复占 7+，仅外部自定义模块挂到 7+
_du_ext_home="$_DU_TMP/ext_home"
mkdir -p "$_du_ext_home/lib"
cp "$_DU_SRC/lib"/*.sh "$_du_ext_home/lib/"
cp "$_DU_SRC/xmg.files" "$_du_ext_home/xmg.files"
cat > "$_du_ext_home/lib/custom_addon.sh" <<'EOF'
#!/usr/bin/env bash
# XMG_MENU_LABEL: 自定义插件模块
xmg_custom_addon_menu() {
    echo "CUSTOM_ADDON_CALLED"
    return 0
}
EOF

_du_ext_out="$(
    XMG_HOME="$_du_ext_home"
    XMG_LIB_DIR="$_du_ext_home/lib"
    XMG_ETC_DIR="$_DU_TMP/ext_etc"
    XMG_STATE_FILE="$_DU_TMP/ext_etc/xray/state.env"
    XMG_WARP_DIR="$_DU_TMP/ext_warp"
    XMG_WARP_ENV_FILE="$_DU_TMP/ext_warp/warp.env"
    XMG_NO_CLEAR=1
    xmg_menu_discover_modules force
    xmg_menu_show
    xmg_menu_loop <<< $'7\n0\n'
)"
t_contains "存在自定义模块时主菜单渲染 7. 扩展入口" "$_du_ext_out" "7. 自定义插件模块"
t_not_contains "内置已聚合模块核心架构引擎不占 7+ 动态序号" "$_du_ext_out" "7. 核心架构引擎"
t_not_contains "内置已聚合模块节点代理管理不占 7+ 动态序号" "$_du_ext_out" "7. 节点代理管理"
t_contains "输入 7 成功分发调用自定义插件模块" "$_du_ext_out" "CUSTOM_ADDON_CALLED"

# 恢复主源环境重新发现
export XMG_HOME="$_DU_SRC"
export XMG_LIB_DIR="$_DU_SRC/lib"
xmg_menu_discover_modules force

# ==================================================================
# 3. xmg_menu_draw_dashboard 只读/离线/未配置引导/多代理并行/秘钥脱敏
# ==================================================================
export XMG_ETC_DIR="$_DU_TMP/dash_etc"
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_WARP_DIR="$_DU_TMP/dash_warp"
export XMG_WARP_ENV_FILE="$XMG_WARP_DIR/warp.env"
export XMG_WARP_XRAY_OUTBOUND="$XMG_WARP_DIR/xray_warp.json"
export XMG_TEST_MODE=1

_du_curl_log="$_DU_TMP/curl_calls.log"
curl() {
    printf 'CURL:%s\n' "$*" >> "$_du_curl_log"
    return 99
}

# 3.1 state.env 不存在时：绝不调用 xmg_state_init 创建文件、绝不调用 curl、高亮提示 [w] 一键开局
rm -rf "$XMG_ETC_DIR" "$XMG_WARP_DIR"
: > "$_du_curl_log"
_du_dash_empty_rc=0
_du_dash_empty="$(
    set -Eeuo pipefail
    XMG_XRAY_BIN="/nonexistent/xray"
    XMG_XRAY_BIN_OVERRIDE="/nonexistent/xray"
    xmg_xray_get_bin() { return 1; }
    xmg_firewall_is_active() { return 1; }
    xmg_menu_draw_dashboard 2>&1
)" || _du_dash_empty_rc=$?
t_equals "未配置状态下 xmg_menu_draw_dashboard 返回 0" "$_du_dash_empty_rc" "0"
t_assert "xmg_menu_draw_dashboard 不得创建缺失的 state.env" test ! -e "$XMG_STATE_FILE"
t_equals "xmg_menu_draw_dashboard 绝不发起 curl 网络请求" "$(cat "$_du_curl_log")" ""
t_contains "未配置状态下摘要提示未配置" "$_du_dash_empty" "未配置"
t_contains "未配置状态下高亮提示 [w] 一键开局" "$_du_dash_empty" "[w]"

# 3.2 多代理并行 state.env（REALITY 8443 + VLESS 443 + SOCKS5 1080）+ WARP + .last_probe + 秘钥绝不泄露
mkdir -p "$XMG_XRAY_STATE_DIR" "$XMG_WARP_DIR"
cat > "$XMG_STATE_FILE" <<'EOF'
PROXY_REALITY_ENABLED=1
PROXY_REALITY_PORT=8443
PROXY_REALITY_SNI=ftp.jaist.ac.jp
PROXY_REALITY_PRIVATE_KEY=SUPER_SECRET_PRIVKEY_999
PROXY_VLESS_ENABLED=1
PROXY_VLESS_PORT=443
PROXY_VLESS_DOMAIN=cdn.example.com
PROXY_SOCKS_ENABLED=1
PROXY_SOCKS_PORT=1080
PROXY_SOCKS_USER=alice
PROXY_SOCKS_PASS=SUPER_SECRET_PASS_999
PROXY_SOCKS_UDP=1
EOF
cat > "$XMG_WARP_ENV_FILE" <<'EOF'
WARP_ENABLED=1
WARP_MODE=routing
WARP_GEO_MODE=slim
EOF
printf '104.28.55.66 (JP, NRT, warp=on)\n' > "$XMG_WARP_DIR/.last_probe"

: > "$_du_curl_log"
_du_dash_multi_rc=0
_du_dash_multi="$(
    set -Eeuo pipefail
    MOCK_XRAY_VERSION="Xray 26.1.1 (Xray, Penetrates Everything.)"
    XMG_STATUS_XRAY="running"
    XMG_STATUS_MEM_PERCENT="35%"
    XMG_STATUS_MEM_DETAIL="180Mi/512Mi"
    XMG_STATUS_LOAD="0.12 0.08 0.05"
    MOCK_BBR_STATUS="bbr"
    xmg_system_refresh_basic() { :; }
    xmg_system_refresh_services() { :; }
    xmg_proc_port_listening() {
        case "${1:-}" in
            8443|443) return 0 ;;
            *) return 1 ;;
        esac
    }
    xmg_firewall_is_active() { return 0; }
    xmg_firewall_missing_proxy_ports() { return 0; }
    xmg_menu_draw_dashboard 2>&1
)" || _du_dash_multi_rc=$?
t_equals "多代理状态下 xmg_menu_draw_dashboard 返回 0" "$_du_dash_multi_rc" "0"
t_equals "多代理绘制期间绝不调用 curl" "$(cat "$_du_curl_log")" ""
t_contains "仪表盘显示系统内存摘要" "$_du_dash_multi" "180Mi/512Mi"
t_contains "仪表盘显示 Xray 版本与状态" "$_du_dash_multi" "26.1.1"
t_contains "仪表盘显示 BBR 状态" "$_du_dash_multi" "bbr"
t_contains "仪表盘显示防火墙运行态" "$_du_dash_multi" "防火墙"
t_contains "仪表盘展示并行 REALITY 行" "$_du_dash_multi" "REALITY"
t_contains "仪表盘展示 REALITY 端口 8443" "$_du_dash_multi" "8443"
t_contains "仪表盘展示 REALITY SNI" "$_du_dash_multi" "ftp.jaist.ac.jp"
t_contains "仪表盘展示并行 VLESS+TLS 行" "$_du_dash_multi" "VLESS+TLS"
t_contains "仪表盘展示 VLESS 域名" "$_du_dash_multi" "cdn.example.com"
t_contains "仪表盘展示并行 SOCKS5 行" "$_du_dash_multi" "SOCKS5"
t_contains "仪表盘展示脱敏 SOCKS5 掩码 ****" "$_du_dash_multi" "****"
t_contains "仪表盘展示 WARP 状态与缓存摘要" "$_du_dash_multi" "104.28.55.66"
t_not_contains "仪表盘绝不输出 SOCKS 明文密码" "$_du_dash_multi" "SUPER_SECRET_PASS_999"
t_not_contains "仪表盘绝不输出 REALITY 私钥明文" "$_du_dash_multi" "SUPER_SECRET_PRIVKEY_999"

# ==================================================================
# 4. xmg_menu_show 双主线布局与 xmg_menu_loop 退出/m 防递归语义
# ==================================================================
_du_show_out="$(xmg_menu_show 2>&1)"
t_contains "主面板包含【代理配置与出站】主线" "$_du_show_out" "【代理配置与出站】"
t_contains "主面板包含【VPS 维护与安全】主线" "$_du_show_out" "【VPS 维护与安全】"
t_contains "主面板包含 1. 节点代理管理" "$_du_show_out" "1. 节点代理管理"
t_contains "主面板包含 2. WARP 出站与分流" "$_du_show_out" "2. WARP 出站与分流"
t_contains "主面板包含 3. 内核与 Xray 服务" "$_du_show_out" "3. 内核与 Xray 服务"
t_contains "主面板包含 4. 防火墙与 SSH 安全" "$_du_show_out" "4. 防火墙与 SSH 安全"
t_contains "主面板包含 5. 系统与网络调优" "$_du_show_out" "5. 系统与网络调优"
t_contains "主面板包含 6. 体检自检与日常维护" "$_du_show_out" "6. 体检自检与日常维护"
t_contains "主面板包含快捷栏 [w] [m] [u] [r] [0/q]" "$_du_show_out" "[u]"

# 4.1 同进程调用 xmg_menu_loop 输入 0 / q / Q / EOF 必须 return 0（绝不 exit 0 杀死测试壳！）
_du_loop_after="not_reached"
xmg_menu_loop <<< $'0\n' >/dev/null 2>&1
_du_rc_0=$?
_du_loop_after="reached"
t_equals "xmg_menu_loop 输入 0 返回 0" "$_du_rc_0" "0"
t_equals "xmg_menu_loop 使用 return 0 而非 exit 0（后续语句可执行）" "$_du_loop_after" "reached"

xmg_menu_loop <<< $'q\n' >/dev/null 2>&1
t_equals "xmg_menu_loop 输入 q 返回 0" "$?" "0"

xmg_menu_loop <<< $'Q\n' >/dev/null 2>&1
t_equals "xmg_menu_loop 输入 Q 返回 0" "$?" "0"

xmg_menu_loop </dev/null >/dev/null 2>&1
t_equals "xmg_menu_loop 遇 EOF 返回 0" "$?" "0"

# 4.2 m 防递归保护：_XMG_IN_MONITOR=1 时按 m 直接 return 0 不递归调用 xmg_monitor_loop
_du_mon_calls="$_DU_TMP/mon_calls.log"
: > "$_du_mon_calls"
_du_anti_rec_rc=0
_du_anti_rec_out="$(
    xmg_monitor_loop() { printf 'MON_CALLED\n' >> "$_du_mon_calls"; }
    _XMG_IN_MONITOR=1 xmg_menu_loop <<< $'m\n' 2>&1
)" || _du_anti_rec_rc=$?
t_equals "_XMG_IN_MONITOR=1 时按 m 返回 0" "$_du_anti_rec_rc" "0"
t_equals "_XMG_IN_MONITOR=1 时按 m 绝不递归调用 xmg_monitor_loop" "$(cat "$_du_mon_calls")" ""

: > "$_du_mon_calls"
_du_mon_switch_rc=0
(
    xmg_monitor_loop() { printf 'MON_CALLED\n' >> "$_du_mon_calls"; }
    _XMG_IN_MONITOR=0 xmg_menu_loop <<< $'m\n0\n' >/dev/null 2>&1
) || _du_mon_switch_rc=$?
t_equals "主控制台按 m 切换实时监控后再按 0 返回 0" "$_du_mon_switch_rc" "0"
t_equals "主控制台按 m 调用了一次 xmg_monitor_loop" "$(cat "$_du_mon_calls")" "MON_CALLED"

# ==================================================================
# 5. 聚合子菜单：core_xray / security / vps_ops / self_mgmt
# ==================================================================
_du_cx_rc=0
_du_cx_out="$(xmg_menu_core_xray <<< $'0\n' 2>&1)" || _du_cx_rc=$?
t_equals "xmg_menu_core_xray 输入 0 返回 0" "$_du_cx_rc" "0"
t_contains "xmg_menu_core_xray 包含版本通道与重同步选项" "$_du_cx_out" "重同步"

_du_sec_rc=0
_du_sec_out="$(xmg_menu_security <<< $'0\n' 2>&1)" || _du_sec_rc=$?
t_equals "xmg_menu_security 输入 0 返回 0" "$_du_sec_rc" "0"
t_contains "xmg_menu_security 包含防火墙与 SSH 加固" "$_du_sec_out" "SSH"

_du_vps_rc=0
_du_vps_out="$(xmg_menu_vps_ops <<< $'7\n0\n0\n' 2>&1)" || _du_vps_rc=$?
t_equals "xmg_menu_vps_ops 进入急救二级菜单并退出返回 0" "$_du_vps_rc" "0"
t_contains "xmg_menu_vps_ops 包含 doctor 与 selftest" "$_du_vps_out" "selftest"
t_contains "xmg_menu_vps_ops 包含急救工具" "$_du_vps_out" "急救"

_du_self_rc=0
_du_self_out="$(xmg_menu_self_mgmt <<< $'0\n' 2>&1)" || _du_self_rc=$?
t_equals "xmg_menu_self_mgmt 输入 0 返回 0" "$_du_self_rc" "0"
t_contains "xmg_menu_self_mgmt 包含升级回滚与卸载" "$_du_self_out" "卸载"

# ==================================================================
# 6. xmg_onboarding_wizard 四步管道闭环与取消保护
# ==================================================================
_du_wiz_log="$_DU_TMP/wiz_calls.log"
: > "$_du_wiz_log"
_du_wiz_rc=0
(
    _xmg_menu_find_xray_bin() { return 1; }
    xmg_core_install() { printf 'CORE_INSTALL\n' >> "$_du_wiz_log"; return 0; }
    xmg_tune_auto() { printf 'TUNE_AUTO\n' >> "$_du_wiz_log"; return 0; }
    xmg_proxy_reality_wizard() { printf 'REALITY_WIZARD\n' >> "$_du_wiz_log"; return 0; }
    xmg_firewall_is_active() { return 0; }
    xmg_firewall_missing_proxy_ports() { printf '8443/tcp\n'; }
    xmg_firewall_allow_basic() { printf 'FW_ALLOW_BASIC\n' >> "$_du_wiz_log"; return 0; }
    xmg_onboarding_wizard <<< $'y\ny\n1\ny\n' >/dev/null 2>&1
) || _du_wiz_rc=$?
t_equals "xmg_onboarding_wizard 四步闭环返回 0" "$_du_wiz_rc" "0"
t_equals "xmg_onboarding_wizard 依次触发 4 步能力函数" \
    "$(tr '\n' ',' < "$_du_wiz_log")" "CORE_INSTALL,TUNE_AUTO,REALITY_WIZARD,FW_ALLOW_BASIC,"

# 方案 4 必须把新机向导接到 SS 2022 配置向导。
: > "$_du_wiz_log"
_du_wiz_ss_rc=0
(
    _xmg_menu_find_xray_bin() { printf '/usr/bin/xray\n'; return 0; }
    xmg_tune_auto() { printf 'TUNE_AUTO\n' >> "$_du_wiz_log"; return 0; }
    xmg_proxy_ss2022_wizard() { printf 'SS2022_WIZARD\n' >> "$_du_wiz_log"; return 0; }
    # 此用例只验证向导分发，模拟未启用防火墙，避免调用真实防火墙 helper。
    xmg_firewall_is_active() { return 1; }
    xmg_onboarding_wizard <<< $'y\nn\n4\n' >/dev/null 2>&1
) || _du_wiz_ss_rc=$?
t_equals "xmg_onboarding_wizard SS 2022 方案选择返回 0" "$_du_wiz_ss_rc" "0"
t_equals "xmg_onboarding_wizard 方案 4 调用 SS 2022 配置向导" "$(cat "$_du_wiz_log")" "SS2022_WIZARD"

# 第 3 步输入 q 取消时安全中止后续代理部署与防火墙放行
: > "$_du_wiz_log"
_du_wiz_cancel_rc=0
(
    _xmg_menu_find_xray_bin() { return 1; }
    xmg_core_install() { printf 'CORE_INSTALL\n' >> "$_du_wiz_log"; return 0; }
    xmg_tune_auto() { printf 'TUNE_AUTO\n' >> "$_du_wiz_log"; return 0; }
    xmg_proxy_reality_wizard() { printf 'REALITY_WIZARD\n' >> "$_du_wiz_log"; return 0; }
    xmg_firewall_is_active() { return 0; }
    xmg_firewall_missing_proxy_ports() { printf '8443/tcp\n'; }
    xmg_firewall_allow_basic() { printf 'FW_ALLOW_BASIC\n' >> "$_du_wiz_log"; return 0; }
    xmg_onboarding_wizard <<< $'n\nn\nq\n' >/dev/null 2>&1
) || _du_wiz_cancel_rc=$?
t_equals "xmg_onboarding_wizard 中途取消返回 0" "$_du_wiz_cancel_rc" "0"
t_equals "xmg_onboarding_wizard 中途取消不触发代理与防火墙写入" "$(cat "$_du_wiz_log")" ""

# ==================================================================
# 7. monitor.sh 升级：兼容原有断言 + 展示非 80/443 代理端口 & WARP + _XMG_IN_MONITOR=1
# ==================================================================
# shellcheck source=/dev/null
source "$_DU_SRC/lib/monitor.sh"

_du_mon_nofile_state="$_DU_TMP/nonexistent_state/state.env"
_du_mon_empty="$(
    XMG_STATE_FILE="$_du_mon_nofile_state"
    XMG_WARP_ENV_FILE="$_DU_TMP/nonexistent_warp.env"
    XMG_WARP_XRAY_OUTBOUND="$_DU_TMP/nonexistent_outbound.json"
    XMG_STATUS_TIME="2026-12-07 12:00:00"
    XMG_STATUS_HOSTNAME="vps-test"
    XMG_STATUS_KERNEL="6.1.0"
    XMG_STATUS_UPTIME="up 1 day"
    XMG_STATUS_LOAD="0.05"
    XMG_STATUS_MEM_PERCENT="32%"
    XMG_STATUS_MEM_DETAIL="68MB/215MB"
    XMG_STATUS_DISK_ROOT="25%"
    XMG_STATUS_XRAY="running"
    XMG_STATUS_SSH_PORT="2222"
    XMG_STATUS_PORT_22="listen"
    XMG_STATUS_PORT_80="closed"
    XMG_STATUS_PORT_443="listen"
    xmg_monitor_draw
)"
t_assert "xmg_monitor_draw 不得在 state.env 缺失时创建文件" test ! -e "$_du_mon_nofile_state"
t_contains "xmg_monitor_draw 保持原有标题" "$_du_mon_empty" "XMG Monitor (Real-Time)"
t_contains "xmg_monitor_draw 保持 [q] 退出提示" "$_du_mon_empty" "[q]"
t_contains "xmg_monitor_draw 保持 2222/SSH" "$_du_mon_empty" "2222/SSH"

_du_mon_state="$_DU_TMP/mon_state.env"
cat > "$_du_mon_state" <<'EOF'
PROXY_REALITY_ENABLED=1
PROXY_REALITY_PORT=8443
PROXY_REALITY_PRIVATE_KEY=MON_PRIVKEY_DO_NOT_LEAK
PROXY_VLESS_ENABLED=1
PROXY_VLESS_PORT=2083
PROXY_SOCKS_ENABLED=1
PROXY_SOCKS_PORT=1080
PROXY_SOCKS_PASS=MON_PASS_DO_NOT_LEAK
EOF
_du_mon_warp="$_DU_TMP/mon_warp.env"
cat > "$_du_mon_warp" <<'EOF'
WARP_ENABLED=1
WARP_MODE=routing
WARP_GEO_MODE=slim
EOF
_du_mon_multi="$(
    XMG_STATE_FILE="$_du_mon_state"
    XMG_WARP_ENV_FILE="$_du_mon_warp"
    XMG_STATUS_TIME="2026-12-07 12:00:00"
    XMG_STATUS_HOSTNAME="vps-test"
    XMG_STATUS_KERNEL="6.1.0"
    XMG_STATUS_UPTIME="up 1 day"
    XMG_STATUS_LOAD="0.05"
    XMG_STATUS_MEM_PERCENT="32%"
    XMG_STATUS_MEM_DETAIL="68MB/215MB"
    XMG_STATUS_DISK_ROOT="25%"
    XMG_STATUS_XRAY="running"
    XMG_STATUS_SSH_PORT="2222"
    XMG_STATUS_PORT_22="listen"
    XMG_STATUS_PORT_80="closed"
    XMG_STATUS_PORT_443="listen"
    xmg_port_status() { echo "listen"; }
    xmg_monitor_draw
)"
t_contains "监控页面保持 XMG Monitor (Real-Time)" "$_du_mon_multi" "XMG Monitor (Real-Time)"
t_contains "监控页面保持 2222/SSH" "$_du_mon_multi" "2222/SSH"
t_contains "监控页面补充展示 8443/REALITY" "$_du_mon_multi" "8443/REALITY"
t_contains "监控页面补充展示 2083/VLESS" "$_du_mon_multi" "2083/VLESS"
t_contains "监控页面补充展示 1080/SOCKS5" "$_du_mon_multi" "1080/SOCKS5"
t_contains "监控页面补充展示 WARP 服务状态" "$_du_mon_multi" "WARP"
t_not_contains "监控页面绝不泄露 SOCKS 密码" "$_du_mon_multi" "MON_PASS_DO_NOT_LEAK"
t_not_contains "监控页面绝不泄露 REALITY 私钥" "$_du_mon_multi" "MON_PRIVKEY_DO_NOT_LEAK"

# 验证 monitor 按 m 调用 xmg_menu_loop 时置 _XMG_IN_MONITOR=1
_du_mon_flag_file="$_DU_TMP/mon_flag"
(
    xmg_system_refresh_all() { :; }
    xmg_monitor_draw() { :; }
    xmg_menu_loop() { printf '%s\n' "${_XMG_IN_MONITOR:-0}" > "$_du_mon_flag_file"; return 0; }
    XMG_MONITOR_INTERVAL=1
    printf 'mq' | xmg_monitor_loop >/dev/null 2>&1
)
t_equals "xmg_monitor_loop 按 m 调用 xmg_menu_loop 时传递 _XMG_IN_MONITOR=1" \
    "$(cat "$_du_mon_flag_file" 2>/dev/null || true)" "1"

# ==================================================================
# 8. update.sh / maint.sh 菜单分层收紧与独立加载 pipefail 兼容
# ==================================================================
# shellcheck source=/dev/null
source "$_DU_SRC/lib/update.sh"
# shellcheck source=/dev/null
source "$_DU_SRC/lib/maint.sh"

_du_upd_out="$(xmg_update_menu <<< $'4\n0\n0\n' 2>&1)"
t_equals "xmg_update_menu 进入高级项并返回退出 0" "$?" "0"
t_contains "xmg_update_menu 包含高级更新与安装验证分级" "$_du_upd_out" "强制更新"

xmg_update_menu <<< $'q\n' >/dev/null 2>&1
t_equals "xmg_update_menu 输入 q 退出 0" "$?" "0"

_du_mnt_out="$(xmg_maint_menu <<< $'6\n0\n0\n' 2>&1)"
t_equals "xmg_maint_menu 进入急救子菜单并返回退出 0" "$?" "0"
t_contains "xmg_maint_menu 包含急救工具子菜单项" "$_du_mnt_out" "drop_caches"

xmg_maint_menu <<< $'q\n' >/dev/null 2>&1
t_equals "xmg_maint_menu 输入 q 退出 0" "$?" "0"

_du_std_menu_rc=0
bash -c '
    set -Eeuo pipefail
    export XMG_HOME="'"$_DU_SRC"'"
    export XMG_LIB_DIR="'"$_DU_SRC/lib"'"
    export XMG_STATE_FILE="'"$_DU_TMP/nonexistent_std_state.env"'"
    export XMG_NO_CLEAR=1
    source "$XMG_LIB_DIR/menu.sh"
    xmg_menu_loop <<< "0" >/dev/null
' >/dev/null 2>&1 || _du_std_menu_rc=$?
t_equals "menu.sh 独立加载并在 strict pipefail 下运行退出 0" "$_du_std_menu_rc" "0"

# ==================================================================
# 9. Review Round 1 回归：通道状态载入 / SIGPIPE / 高级更新直达
# ==================================================================
_du_stable_state="$_DU_TMP/stable_state.env"
printf 'XRAY_CHANNEL=stable\n' > "$_du_stable_state"

_du_core_load_rc=0
_du_core_load_out="$(
    bash -c '
        set -Eeuo pipefail
        export XMG_HOME="'"$_DU_SRC"'"
        export XMG_LIB_DIR="'"$_DU_SRC/lib"'"
        export XMG_STATE_FILE="'"$_du_stable_state"'"
        export XMG_NO_CLEAR=1
        source "$XMG_LIB_DIR/menu.sh"
        xmg_xray_install_update() {
            source "$XMG_LIB_DIR/core.sh"
            printf "CORE_ARGS=[%s]\n" "$(xmg_core_install_args)"
            return 0
        }
        xmg_menu_core_xray
    ' <<< $'1\n0\n' 2>&1
)" || _du_core_load_rc=$?
t_equals "xmg_menu_core_xray 选项 1 独立加载载入 state.env 返回 0" "$_du_core_load_rc" "0"
t_contains "xmg_menu_core_xray 选项 1 遵循 XRAY_CHANNEL=stable" "$_du_core_load_out" "CORE_ARGS=[]"
t_not_contains "xmg_menu_core_xray 选项 1 不得回退为 --beta" "$_du_core_load_out" "CORE_ARGS=[--beta]"

_du_core_real_rc=0
_du_core_real_out="$(
    bash -c '
        set -Eeuo pipefail
        export XMG_HOME="'"$_DU_SRC"'"
        export XMG_LIB_DIR="'"$_DU_SRC/lib"'"
        export XMG_STATE_FILE="'"$_du_stable_state"'"
        export XMG_XRAY_LOG_DIR="'"$_DU_TMP/xray_log"'"
        export XMG_XRAY_CONFIG="'"$_DU_TMP/nonexistent_cfg.json"'"
        export XMG_NO_CLEAR=1
        source "$XMG_LIB_DIR/common.sh"
        source "$XMG_LIB_DIR/menu.sh"
        source "$XMG_LIB_DIR/xray.sh"
        xmg_require_root() { return 0; }
        xmg_mkdirs() { return 0; }
        xmg_core_memcheck() { return 0; }
        xmg_init_is_systemd() { return 0; }
        xmg_core_install() {
            source "$XMG_LIB_DIR/core.sh"
            printf "CORE_ARGS=[%s]\n" "$(xmg_core_install_args)"
            return 0
        }
        xmg_core_patch_systemd_unit() { return 0; }
        xmg_xray_patch_systemd_unit() { return 0; }
        xmg_svc_supported() { return 1; }
        xmg_svc_reload_manager() { return 0; }
        xmg_core_version() { return 0; }
        xmg_menu_core_xray
    ' <<< $'1\n0\n' 2>&1
)" || _du_core_real_rc=$?
t_equals "xmg_menu_core_xray 选项 1 真实安装链路返回 0" "$_du_core_real_rc" "0"
t_contains "xmg_menu_core_xray 选项 1 实际安装入口遵循 stable 通道" "$_du_core_real_out" "CORE_ARGS=[]"

_du_wiz_stable_rc=0
_du_wiz_stable_out="$(
    bash -c '
        set -Eeuo pipefail
        export XMG_HOME="'"$_DU_SRC"'"
        export XMG_LIB_DIR="'"$_DU_SRC/lib"'"
        export XMG_STATE_FILE="'"$_du_stable_state"'"
        export XMG_NO_CLEAR=1
        source "$XMG_LIB_DIR/menu.sh"
        _xmg_menu_find_xray_bin() { return 1; }
        xmg_core_install() {
            source "$XMG_LIB_DIR/core.sh"
            printf "WIZ_ARGS=[%s]\n" "$(xmg_core_install_args)"
            return 0
        }
        xmg_onboarding_wizard
    ' <<< $'y\nn\nq\n' 2>&1
)" || _du_wiz_stable_rc=$?
t_equals "xmg_onboarding_wizard 步骤 1 遵循 stable 通道返回 0" "$_du_wiz_stable_rc" "0"
t_contains "xmg_onboarding_wizard 步骤 1 解析 XRAY_CHANNEL=stable" "$_du_wiz_stable_out" "WIZ_ARGS=[]"
t_not_contains "xmg_onboarding_wizard 步骤 1 不得回退为 --beta" "$_du_wiz_stable_out" "WIZ_ARGS=[--beta]"

_du_missing_xray_state="$_DU_TMP/never_created_xray/state.env"
_du_missing_xray_rc=0
_du_missing_xray_out="$(
    bash -c '
        set -Eeuo pipefail
        export XMG_HOME="'"$_DU_SRC"'"
        export XMG_LIB_DIR="'"$_DU_SRC/lib"'"
        export XMG_STATE_FILE="'"$_du_missing_xray_state"'"
        export XMG_NO_CLEAR=1
        source "$XMG_LIB_DIR/menu.sh"
        xmg_xray_install_update() {
            source "$XMG_LIB_DIR/core.sh"
            printf "MISSING_ARGS=[%s]\n" "$(xmg_core_install_args)"
            return 0
        }
        xmg_menu_core_xray
    ' <<< $'1\n0\n' 2>&1
)" || _du_missing_xray_rc=$?
t_equals "xmg_menu_core_xray 在 state.env 缺失时运行返回 0" "$_du_missing_xray_rc" "0"
t_contains "xmg_menu_core_xray 在 state.env 缺失时默认 stable 参数" "$_du_missing_xray_out" "MISSING_ARGS=[]"
t_not_contains "xmg_menu_core_xray 在 state.env 缺失时不得回退为 --beta" "$_du_missing_xray_out" "MISSING_ARGS=[--beta]"
t_assert "_xmg_menu_load_xray_state 不得在 state.env 缺失时创建文件" test ! -e "$_du_missing_xray_state"

_du_sigpipe_dir="$_DU_TMP/sigpipe_bin"
mkdir -p "$_du_sigpipe_dir"
cat > "$_du_sigpipe_dir/xray" <<'EOF'
#!/usr/bin/env bash
printf 'Xray 25.1.1 (sigpipe-ok)\n'
for _n in 1 2 3 4 5 6 7 8 9 10 11 12; do
    printf '%08192d\n' 0 2>/dev/null || exit 0
done
EOF
chmod +x "$_du_sigpipe_dir/xray"
_du_sigpipe_rc=0
_du_sigpipe_out="$(
    bash -c '
        set -Eeuo pipefail
        export XMG_HOME="'"$_DU_SRC"'"
        export XMG_LIB_DIR="'"$_DU_SRC/lib"'"
        export XMG_STATE_FILE="'"$_du_missing_xray_state"'"
        export XMG_NO_CLEAR=1
        source "$XMG_LIB_DIR/menu.sh"
        _xmg_menu_find_xray_bin() { printf "%s\n" "'"$_du_sigpipe_dir/xray"'"; }
        xmg_menu_core_xray
    ' <<< $'0\n' 2>&1
)" || _du_sigpipe_rc=$?
t_equals "xmg_menu_core_xray 版本读取在 pipefail 下免疫 SIGPIPE" "$_du_sigpipe_rc" "0"
t_contains "xmg_menu_core_xray 正确显示首行版本" "$_du_sigpipe_out" "Xray 25.1.1 (sigpipe-ok)"

_du_self_adv_rc=0
_du_self_adv_out="$(
    bash -c '
        set -Eeuo pipefail
        export XMG_HOME="'"$_DU_SRC"'"
        export XMG_LIB_DIR="'"$_DU_SRC/lib"'"
        export XMG_STATE_FILE="'"$_du_missing_xray_state"'"
        export XMG_NO_CLEAR=1
        source "$XMG_LIB_DIR/menu.sh"
        xmg_menu_self_mgmt
    ' <<< $'5\n0\n0\n' 2>&1
)" || _du_self_adv_rc=$?
t_equals "xmg_menu_self_mgmt 选项 5 直达高级更新并退出 0" "$_du_self_adv_rc" "0"
t_contains "xmg_menu_self_mgmt 选项 5 显示高级更新子菜单" "$_du_self_adv_out" "XMG 高级更新与安装验证"
t_contains "xmg_menu_self_mgmt 选项 5 包含强制更新项" "$_du_self_adv_out" "强制更新"
t_not_contains "xmg_menu_self_mgmt 选项 5 跳过冗余顶层 xmg_update_menu" "$_du_self_adv_out" "XMG 自身更新与管理"

# ==================================================================
# 清理恢复环境
# ==================================================================
unset -f curl xmg_monitor_loop xmg_port_status xmg_system_refresh_all xmg_system_refresh_basic \
         xmg_system_refresh_services xmg_proc_port_listening xmg_firewall_is_active \
         xmg_firewall_missing_proxy_ports xmg_xray_get_bin 2>/dev/null || true

if [ -n "$_DU_HAS_HOME" ]; then export XMG_HOME="$_DU_SAVED_HOME"; else unset XMG_HOME; fi
if [ -n "$_DU_HAS_LIB" ]; then export XMG_LIB_DIR="$_DU_SAVED_LIB"; else unset XMG_LIB_DIR; fi
if [ -n "$_DU_HAS_ETC" ]; then export XMG_ETC_DIR="$_DU_SAVED_ETC"; else unset XMG_ETC_DIR; fi
if [ -n "$_DU_HAS_STATE_DIR" ]; then export XMG_XRAY_STATE_DIR="$_DU_SAVED_STATE_DIR"; else unset XMG_XRAY_STATE_DIR; fi
if [ -n "$_DU_HAS_STATE_FILE" ]; then export XMG_STATE_FILE="$_DU_SAVED_STATE_FILE"; else unset XMG_STATE_FILE; fi
if [ -n "$_DU_HAS_WARP_DIR" ]; then export XMG_WARP_DIR="$_DU_SAVED_WARP_DIR"; else unset XMG_WARP_DIR; fi
if [ -n "$_DU_HAS_WARP_ENV" ]; then export XMG_WARP_ENV_FILE="$_DU_SAVED_WARP_ENV"; else unset XMG_WARP_ENV_FILE; fi
if [ -n "$_DU_HAS_NO_CLEAR" ]; then export XMG_NO_CLEAR="$_DU_SAVED_NO_CLEAR"; else unset XMG_NO_CLEAR; fi
if [ -n "$_DU_HAS_TEST_MODE" ]; then export XMG_TEST_MODE="$_DU_SAVED_TEST_MODE"; else unset XMG_TEST_MODE; fi
if [ -n "$_DU_HAS_IN_MON" ]; then export _XMG_IN_MONITOR="$_DU_SAVED_IN_MON"; else unset _XMG_IN_MONITOR; fi

unset _DU_HAS_HOME _DU_HAS_LIB _DU_HAS_ETC _DU_HAS_STATE_DIR _DU_HAS_STATE_FILE
unset _DU_HAS_WARP_DIR _DU_HAS_WARP_ENV _DU_HAS_NO_CLEAR _DU_HAS_TEST_MODE _DU_HAS_IN_MON
unset _DU_SAVED_HOME _DU_SAVED_LIB _DU_SAVED_ETC _DU_SAVED_STATE_DIR _DU_SAVED_STATE_FILE
unset _DU_SAVED_WARP_DIR _DU_SAVED_WARP_ENV _DU_SAVED_NO_CLEAR _DU_SAVED_TEST_MODE _DU_SAVED_IN_MON
unset _DU_SRC _DU_MOCK_LIB _du_noarg_out _du_mon_out _du_wiz_out _du_help
unset _du_disc_funcs _du_ext_home _du_ext_out _du_curl_log _du_dash_empty_rc _du_dash_empty
unset _du_dash_multi_rc _du_dash_multi _du_show_out _du_loop_after _du_rc_0
unset _du_mon_calls _du_anti_rec_rc _du_anti_rec_out _du_mon_switch_rc
unset _du_cx_rc _du_cx_out _du_sec_rc _du_sec_out _du_vps_rc _du_vps_out _du_self_rc _du_self_out
unset _du_wiz_log _du_wiz_rc _du_wiz_cancel_rc _du_mon_nofile_state _du_mon_empty
unset _du_mon_state _du_mon_warp _du_mon_multi _du_mon_flag_file _du_upd_out _du_mnt_out _du_std_menu_rc
unset _du_stable_state _du_core_load_rc _du_core_load_out _du_core_real_rc _du_core_real_out
unset _du_wiz_stable_rc _du_wiz_stable_out _du_missing_xray_state _du_missing_xray_rc _du_missing_xray_out
unset _du_sigpipe_dir _du_sigpipe_rc _du_sigpipe_out _du_self_adv_rc _du_self_adv_out
