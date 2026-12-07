#!/usr/bin/env bash
# WARP 非阻塞缓存面板、GEO 子菜单与一键调优 (xmg_tune_auto) 测试
# shellcheck shell=bash

_WTU_SRC="$TESTS_DIR/.."

_WTU_TMP="$(mktemp -d)"
trap 'rm -rf "$_WTU_TMP"' EXIT

# ==================================================================
# 1. WARP 面板非阻塞缓存、GEO/管理子菜单与缓存更新
# ==================================================================
export XMG_HOME="$_WTU_TMP/warp_home"
export XMG_LIB_DIR="$_WTU_SRC/lib"
export XMG_ETC_DIR="$_WTU_TMP/warp_etc"
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_WARP_DIR="$_WTU_TMP/warp_dir"
export XMG_WARP_ACCOUNT_FILE="$XMG_WARP_DIR/account.json"
export XMG_WARP_ENV_FILE="$XMG_WARP_DIR/warp.env"
export XMG_WARP_XRAY_OUTBOUND="$XMG_WARP_DIR/xray_warp.json"
export XMG_XRAY_ASSET_DIR="$_WTU_TMP/xray_assets"
export XMG_XRAY_CONFIG="$_WTU_TMP/xray/config.json"
export XMG_BACKUP_DIR="$_WTU_TMP/backups"
export XMG_NO_CLEAR=1

mkdir -p "$XMG_WARP_DIR" "$XMG_XRAY_STATE_DIR" "$XMG_XRAY_ASSET_DIR" "$(dirname "$XMG_XRAY_CONFIG")" "$XMG_BACKUP_DIR"

# shellcheck source=/dev/null
source "$XMG_LIB_DIR/common.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/detect.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/state.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/render.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/warp.sh"

xmg_require_root() { return 0; }

_curl_log="$_WTU_TMP/curl_calls.log"
curl() {
    printf 'CURL:%s\n' "$*" >> "$_curl_log"
    return 99
}

# 1.1 无缓存文件时：菜单不调用 curl，显示 未探测，输入 0/q/EOF 干净退出
: > "$_curl_log"
_m_rc=0
_m_nocache="$(xmg_warp_menu <<< $'0\n' 2>&1)" || _m_rc=$?
t_equals "无缓存时 xmg_warp_menu 退出码为 0" "$_m_rc" "0"
t_equals "xmg_warp_menu 绘制期间绝未调用 curl" "$(cat "$_curl_log")" ""
t_contains "无缓存时 xmg_warp_menu 显示未探测" "$_m_nocache" "未探测"
if declare -F _xmg_warp_last_probe_summary >/dev/null 2>&1; then
    t_equals "无缓存时 _xmg_warp_last_probe_summary 返回未探测" "$(_xmg_warp_last_probe_summary)" "未探测"
else
    t_equals "无缓存时 _xmg_warp_last_probe_summary 返回未探测" "MISSING_FN" "未探测"
fi

xmg_warp_menu <<< $'q\n' >/dev/null 2>&1
t_equals "xmg_warp_menu 输入 q 退出码为 0" "$?" "0"
xmg_warp_menu </dev/null >/dev/null 2>&1
t_equals "xmg_warp_menu 遇到 EOF 退出码为 0" "$?" "0"

# 1.2 存在 .last_probe 缓存文件时：菜单正确显示缓存文本且绝不调用 curl
if declare -F _xmg_warp_save_probe_cache >/dev/null 2>&1; then
    _xmg_warp_save_probe_cache $'104.28.192.1 (US, SFO, warp=on)\r\nextra_line'
fi
: > "$_curl_log"
_mc_rc=0
_m_cached="$(xmg_warp_menu <<< $'0\n' 2>&1)" || _mc_rc=$?
t_equals "有缓存时 xmg_warp_menu 退出码为 0" "$_mc_rc" "0"
t_equals "有缓存时 xmg_warp_menu 仍绝未调用 curl" "$(cat "$_curl_log")" ""
t_contains "有缓存时摘要包含缓存 IP" "$_m_cached" "104.28.192.1 (US, SFO, warp=on)"
t_not_contains "有缓存时不再显示未探测" "$_m_cached" "未探测"

# 1.3 _xmg_warp_save_probe_cache 在未创建或不可写目录 + set -Eeuo pipefail 下不失败
_ro_rc=0
(
    set -Eeuo pipefail
    export XMG_WARP_DIR="$_WTU_TMP/missing_parent/sub/warp"
    _xmg_warp_save_probe_cache "safe_entry"
    [ -f "$XMG_WARP_DIR/.last_probe" ]
) >/dev/null 2>&1 || _ro_rc=$?
t_equals "_xmg_warp_save_probe_cache 自动创建缺失目录且在 pipefail 下成功" "$_ro_rc" "0"

_bad_path_file="$_WTU_TMP/not_a_dir_file"
printf 'block\n' > "$_bad_path_file"
_bad_rc=0
(
    set -Eeuo pipefail
    export XMG_WARP_DIR="$_bad_path_file/sub"
    _xmg_warp_save_probe_cache "ignored"
) >/dev/null 2>&1 || _bad_rc=$?
t_equals "_xmg_warp_save_probe_cache 目录不可创建时在 pipefail 下安全返回 0" "$_bad_rc" "0"

# 1.4 GEO 菜单与高级管理菜单
: > "$_curl_log"
_geo_rc=0
_geo_out="$(xmg_warp_geo_menu <<< $'0\n' 2>&1)" || _geo_rc=$?
t_equals "xmg_warp_geo_menu 输入 0 退出码为 0" "$_geo_rc" "0"
t_equals "xmg_warp_geo_menu 不发起 curl 请求" "$(cat "$_curl_log")" ""
t_contains "xmg_warp_geo_menu 显示当前 GEO 档位" "$_geo_out" "auto"

_geo_st_rc=0
_geo_st_out="$(xmg_warp_geo_menu <<< $'1\n0\n' 2>&1)" || _geo_st_rc=$?
t_equals "xmg_warp_geo_menu 查看状态并退出返回 0" "$_geo_st_rc" "0"
t_contains "xmg_warp_geo_menu 状态包含分流条目数" "$_geo_st_out" "分流条目数"

_mgr_rc=0
_mgr_out="$(xmg_warp_manage_menu <<< $'0\n' 2>&1)" || _mgr_rc=$?
t_equals "xmg_warp_manage_menu 输入 0 退出码为 0" "$_mgr_rc" "0"
t_contains "xmg_warp_manage_menu 包含 GEO 管理入口" "$_mgr_out" "GEO"

# 1.5 主菜单 -> 6 高级管理 -> 1 GEO 菜单 -> 0 -> 0 -> 0 完整导航闭环
_nav_rc=0
_nav_out="$(xmg_warp_menu <<< $'6\n1\n0\n0\n0\n' 2>&1)" || _nav_rc=$?
t_equals "warp_menu 导航进入 manage_menu 与 geo_menu 后完整退出返回 0" "$_nav_rc" "0"
t_contains "导航输出经过 GEO 管理标题" "$_nav_out" "GEO"

# 1.6 status / test_unlock / auto_apply 顺带更新 .last_probe 缓存
export XMG_TEST_MODE=1
export XMG_MOCK_WARP_STACK="dual_stack"
export XMG_MOCK_WARP_PRIVKEY="yAn0MockPrivateKeyBase64ForTestOnly12345678="
export XMG_MOCK_WARP_PUBKEY="zBn0MockPublicKeyBase64ForTestOnly123456789="
export XMG_MOCK_WARP_API_RESP='{"id":"dev-1","token":"tok-1","config":{"client_id":"5hMK","interface":{"addresses":{"v4":"172.16.0.2","v6":"2606:4700:110::2"}},"peers":[{"public_key":"bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="}]}}'
export XMG_MOCK_WARP_TRACE4=$'ip=104.28.88.9\nloc=JP\ncolo=NRT\nwarp=on'
export XMG_MOCK_WARP_TRACE6=$'ip=2606:4700::9\nloc=JP\ncolo=NRT\nwarp=off'

rm -f "$XMG_WARP_DIR/.last_probe"
xmg_warp_auto_apply >/dev/null 2>&1
t_equals "auto_apply 返回 0" "$?" "0"
t_assert "auto_apply 后生成 .last_probe 缓存" test -s "$XMG_WARP_DIR/.last_probe"

rm -f "$XMG_WARP_DIR/.last_probe"
xmg_warp_status >/dev/null 2>&1
if declare -F _xmg_warp_last_probe_summary >/dev/null 2>&1; then
    t_contains "xmg_warp_status 更新 .last_probe 包含实测/Trace IP" "$(_xmg_warp_last_probe_summary)" "104.28.88.9"
else
    t_contains "xmg_warp_status 更新 .last_probe 包含实测/Trace IP" "MISSING_FN" "104.28.88.9"
fi

rm -f "$XMG_WARP_DIR/.last_probe"
xmg_warp_test_unlock >/dev/null 2>&1
t_assert "xmg_warp_test_unlock 更新 .last_probe 非空" test -s "$XMG_WARP_DIR/.last_probe"
if declare -F _xmg_warp_last_probe_summary >/dev/null 2>&1; then
    _tu_cache="$(_xmg_warp_last_probe_summary)"
else
    _tu_cache="未探测"
fi
t_assert "test_unlock 缓存摘要不再是未探测" test "$_tu_cache" != "未探测"

unset -f curl xmg_require_root 2>/dev/null || true
unset XMG_TEST_MODE XMG_MOCK_WARP_STACK XMG_MOCK_WARP_PRIVKEY XMG_MOCK_WARP_PUBKEY \
      XMG_MOCK_WARP_API_RESP XMG_MOCK_WARP_TRACE4 XMG_MOCK_WARP_TRACE6

# ==================================================================
# 2. 模块扫描器不变量与独立加载验证
# ==================================================================
export XMG_HOME="$_WTU_TMP/scan_home"
export XMG_LIB_DIR="$_WTU_SRC/lib"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/menu.sh"

_xmg_menu_scan_module "$XMG_LIB_DIR/warp.sh"
t_equals "menu 扫描 warp.sh 首个菜单函数仍为 xmg_warp_menu" "$_XMG_SCAN_FN" "xmg_warp_menu"
t_equals "menu 扫描 warp.sh 标签保持不变" "$_XMG_SCAN_LABEL" "WARP 网络增强"

_xmg_menu_scan_module "$XMG_LIB_DIR/tune.sh"
t_equals "menu 扫描 tune.sh 首个菜单函数仍为 xmg_tune_menu" "$_XMG_SCAN_FN" "xmg_tune_menu"

_std_warp_rc=0
bash -c '
    set -Eeuo pipefail
    export XMG_HOME="'"$_WTU_TMP/std_warp"'"
    export XMG_LIB_DIR="'"$_WTU_SRC/lib"'"
    export XMG_WARP_DIR="'"$_WTU_TMP/std_warp/warp"'"
    export XMG_NO_CLEAR=1
    source "$XMG_LIB_DIR/warp.sh"
    declare -F xmg_xray_restart_hard >/dev/null && exit 91
    xmg_warp_menu <<< "0" >/dev/null
    xmg_warp_geo_menu <<< "0" >/dev/null
' >/dev/null 2>&1 || _std_warp_rc=$?
t_equals "warp.sh 独立加载并在 pipefail 下运行菜单退出 0 且不提前加载 xray.sh" "$_std_warp_rc" "0"

_std_tune_rc=0
bash -c '
    set -Eeuo pipefail
    export XMG_HOME="'"$_WTU_TMP/std_tune"'"
    export XMG_LIB_DIR="'"$_WTU_SRC/lib"'"
    export XMG_NO_CLEAR=1
    source "$XMG_LIB_DIR/tune.sh"
    xmg_tune_menu <<< "0" >/dev/null
' >/dev/null 2>&1 || _std_tune_rc=$?
t_equals "tune.sh 独立加载并在 pipefail 下运行菜单退出 0" "$_std_tune_rc" "0"

# ==================================================================
# 3. xmg_tune_auto 容器容错、极低内存 Swap 引导与 xmg_tune_menu 排序
# ==================================================================
export XMG_HOME="$_WTU_TMP/tune_home"
export XMG_LIB_DIR="$_WTU_SRC/lib"
export XMG_NO_CLEAR=1

# shellcheck source=/dev/null
source "$XMG_LIB_DIR/tune.sh"

xmg_require_root() { return 0; }
_tune_calls="$_WTU_TMP/tune_calls.log"
_bbr_rc=1
_net_rc=0
_time_rc=1

xmg_tune_bbr_enable()  { printf 'BBR\n'  >> "$_tune_calls"; return "$_bbr_rc"; }
xmg_tune_net_optimize(){ printf 'NET\n'  >> "$_tune_calls"; return "$_net_rc"; }
xmg_tune_time_sync()   { printf 'TIME\n' >> "$_tune_calls"; return "$_time_rc"; }
xmg_tune_swap_create() { printf 'SWAP:%s\n' "$*" >> "$_tune_calls"; return 0; }

# 3.1 某步骤在受限容器返回非 0 时，不中断后续步骤；extreme_low + Swap=0 输入 n\n 跳过建 Swap
: > "$_tune_calls"
export MOCK_MEM_TOTAL_KB=220160
export MOCK_SWAP_TOTAL_MB=0
export MOCK_CONTAINER_RESTRICTED=0
_ta_skip_rc=0
_ta_skip_out="$(xmg_tune_auto <<< $'n\n' 2>&1)" || _ta_skip_rc=$?
t_equals "xmg_tune_auto 子步骤返回非 0 且拒绝 Swap 时总体返回 0" "$_ta_skip_rc" "0"
t_equals "xmg_tune_auto 依次调用 BBR -> NET -> TIME 且跳过 SWAP" \
    "$(tr '\n' ',' < "$_tune_calls")" "BBR,NET,TIME,"
t_contains "xmg_tune_auto 输出 extreme_low 档位" "$_ta_skip_out" "extreme_low"
t_contains "xmg_tune_auto 输出极低内存 Swap 引导提示" "$_ta_skip_out" "检测到极低内存(<=256MB)且无 Swap，是否创建轻量 Swap 防 OOM?"

# 3.2 extreme_low + Swap=0 遇到 EOF 时优雅跳过建 Swap
: > "$_tune_calls"
xmg_tune_auto </dev/null >/dev/null 2>&1
t_equals "xmg_tune_auto 遇 EOF 返回 0" "$?" "0"
t_equals "xmg_tune_auto 遇 EOF 不调用 xmg_tune_swap_create" \
    "$(tr '\n' ',' < "$_tune_calls")" "BBR,NET,TIME,"

# 3.3 extreme_low + Swap=0 输入 y\n 时触发建 Swap
: > "$_tune_calls"
xmg_tune_auto <<< $'y\n' >/dev/null 2>&1
t_equals "xmg_tune_auto 确认创建 Swap 返回 0" "$?" "0"
t_contains "xmg_tune_auto 确认后调用 xmg_tune_swap_create" "$(cat "$_tune_calls")" "SWAP:"

# 3.4 容器禁 Swap (MOCK_CONTAINER_RESTRICTED=1) 时跳过 Swap 提示与创建
: > "$_tune_calls"
export MOCK_CONTAINER_RESTRICTED=1
_ta_rest_rc=0
_ta_rest_out="$(xmg_tune_auto <<< $'y\n' 2>&1)" || _ta_rest_rc=$?
t_equals "容器受限时 xmg_tune_auto 返回 0" "$_ta_rest_rc" "0"
t_not_contains "容器受限时跳过 xmg_tune_swap_create" "$(cat "$_tune_calls")" "SWAP:"
t_not_contains "容器受限时不再弹出确认创建 Swap 询问" "$_ta_rest_out" "是否创建轻量 Swap"

# 3.5 mid 内存档位 (1024MB) 且 Swap=0 时不提示建 Swap
: > "$_tune_calls"
export MOCK_MEM_TOTAL_KB=1048576
export MOCK_CONTAINER_RESTRICTED=0
_ta_mid_rc=0
_ta_mid_out="$(xmg_tune_auto <<< $'y\n' 2>&1)" || _ta_mid_rc=$?
t_equals "mid 内存档位 xmg_tune_auto 返回 0" "$_ta_mid_rc" "0"
t_not_contains "mid 内存档位不调用 xmg_tune_swap_create" "$(cat "$_tune_calls")" "SWAP:"
t_not_contains "mid 内存档位不输出极低内存 Swap 提示" "$_ta_mid_out" "极低内存"

# 3.6 xmg_tune_menu 置顶选项 1. 一键应用本机推荐优化，支持 0/q/EOF
_tm_rc=0
_tm_out="$(xmg_tune_menu <<< $'0\n' 2>&1)" || _tm_rc=$?
t_equals "xmg_tune_menu 输入 0 退出码为 0" "$_tm_rc" "0"
t_contains "xmg_tune_menu 选项 1 置顶一键应用本机推荐优化" "$_tm_out" "1. 一键应用本机推荐优化"
_tm_line1="$(printf '%s\n' "$_tm_out" | grep -E '^[[:space:]]*[0-9]+\.' | head -n 1 || true)"
t_contains "xmg_tune_menu 首条编号确认为一键应用本机推荐优化" "$_tm_line1" "一键应用本机推荐优化"

xmg_tune_menu <<< $'q\n' >/dev/null 2>&1
t_equals "xmg_tune_menu 输入 q 退出码为 0" "$?" "0"
xmg_tune_menu </dev/null >/dev/null 2>&1
t_equals "xmg_tune_menu 遇 EOF 退出码为 0" "$?" "0"

unset -f xmg_require_root xmg_tune_bbr_enable xmg_tune_net_optimize \
         xmg_tune_time_sync xmg_tune_swap_create 2>/dev/null || true

# ==================================================================
# 4. xmg CLI 路由：xmg tune auto 与 xmg tune bogus
# ==================================================================
_WTU_MOCK_LIB="$_WTU_TMP/mock_lib"
mkdir -p "$_WTU_MOCK_LIB"

cat > "$_WTU_MOCK_LIB/common.sh" <<'EOF'
xmg_color_init() { :; }
xmg_info() { echo "[INFO] $*"; }
xmg_warn() { echo "[WARN] $*"; }
xmg_error() { echo "[ERROR] $*"; }
xmg_die() { echo "[DIE] $*"; exit 1; }
xmg_cmd_exists() { command -v "$1" >/dev/null 2>&1; }
EOF
cat > "$_WTU_MOCK_LIB/system.sh" <<'EOF'
xmg_system_refresh_all() { :; }
xmg_system_print_summary() { :; }
EOF
cat > "$_WTU_MOCK_LIB/menu.sh" <<'EOF'
xmg_menu_loop() { :; }
EOF
cat > "$_WTU_MOCK_LIB/monitor.sh" <<'EOF'
xmg_monitor_loop() { :; }
EOF
cat > "$_WTU_MOCK_LIB/tune.sh" <<'EOF'
xmg_tune_auto() { echo "MOCK_TUNE_AUTO:$*"; }
xmg_tune_bbr_enable() { echo "MOCK_TUNE_BBR:$*"; }
xmg_tune_net_optimize() { echo "MOCK_TUNE_NET:$*"; }
xmg_tune_dns_optimize() { echo "MOCK_TUNE_DNS:$*"; }
xmg_tune_dns_dot() { echo "MOCK_TUNE_DOT:$*"; }
xmg_tune_swap_panel() { echo "MOCK_TUNE_SWAP:$*"; }
xmg_tune_time_sync() { echo "MOCK_TUNE_TIME:$*"; }
xmg_tune_status() { echo "MOCK_TUNE_STATUS:$*"; }
xmg_tune_menu() { echo "MOCK_TUNE_MENU:$*"; }
EOF

_cli_auto_out="$(XMG_LIB_DIR="$_WTU_MOCK_LIB" bash "$_WTU_SRC/xmg" tune auto 2>&1)" || true
t_equals "xmg tune auto CLI 路由正确分发到 xmg_tune_auto" "$_cli_auto_out" "MOCK_TUNE_AUTO:"

_cli_bogus_rc=0
XMG_LIB_DIR="$_WTU_MOCK_LIB" bash "$_WTU_SRC/xmg" tune bogus >/dev/null 2>&1 || _cli_bogus_rc=$?
t_equals "xmg tune bogus 仍返回退出码 2" "$_cli_bogus_rc" "2"

_cli_help="$(XMG_LIB_DIR="/nonexistent" bash "$_WTU_SRC/xmg" help)"
t_contains "xmg help 包含 xmg tune [auto|" "$_cli_help" "xmg tune [auto|"

unset _WTU_SRC _WTU_MOCK_LIB _cli_auto_out _cli_bogus_rc _cli_help _std_warp_rc _std_tune_rc \
      _m_nocache _m_rc _mc_rc _m_cached _ro_rc _bad_rc _bad_path_file _geo_rc _geo_out \
      _geo_st_rc _geo_st_out _mgr_rc _mgr_out _nav_rc _nav_out _tu_cache _curl_log \
      _tune_calls _bbr_rc _net_rc _time_rc _ta_skip_rc _ta_skip_out _ta_rest_rc _ta_rest_out \
      _ta_mid_rc _ta_mid_out _tm_rc _tm_out _tm_line1
