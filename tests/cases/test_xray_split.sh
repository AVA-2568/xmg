#!/usr/bin/env bash
# xray.sh 职责收窄：不再声称不碰配置，且保留服务生命周期能力
# shellcheck shell=bash

# --- 环境隔离 ---
# run.sh 在同一 shell 顺序 source 多个用例；本用例会 source common.sh/xray.sh，
# 后者会连带加载 state.sh/core.sh。退出时恢复路径变量，避免污染后续用例。
_TX_HAS_ETC="${XMG_ETC_DIR+x}"
_TX_HAS_STATE_DIR="${XMG_XRAY_STATE_DIR+x}"
_TX_HAS_STATE_FILE="${XMG_STATE_FILE+x}"
_TX_HAS_LIB_DIR="${XMG_LIB_DIR+x}"
_TX_SAVED_ETC="${XMG_ETC_DIR-}"
_TX_SAVED_STATE_DIR="${XMG_XRAY_STATE_DIR-}"
_TX_SAVED_STATE_FILE="${XMG_STATE_FILE-}"
_TX_SAVED_LIB_DIR="${XMG_LIB_DIR-}"

XMG_TMP="$(mktemp -d)"
trap 'rm -rf "$XMG_TMP"' EXIT
export XMG_HOME="$XMG_TMP/home"
export XMG_LIB_DIR="$XMG_TMP/home/lib"
export XMG_LOG_DIR="$XMG_TMP/home/log"
export XMG_RUN_DIR="$XMG_TMP/home/run"
export XMG_ETC_DIR="$XMG_TMP/home/etc"
# 三个路径变量必须显式齐备，否则会被上一个 source 过 state.sh 的用例污染。
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_BACKUP_DIR="$XMG_TMP/home/backups"
export XMG_BIN_DIR="$XMG_TMP/home/bin"
export XMG_XRAY_DIR="$XMG_TMP/home/xray"
export XMG_XRAY_CONFIG="$XMG_XRAY_DIR/config.json"

# 注意实际相对层级：本文件在 tests/cases/，lib 在 xmg/lib，故是 ../lib
SRC="$TESTS_DIR/../lib"

# shellcheck source=/dev/null
source "$SRC/common.sh"
# shellcheck source=/dev/null
source "$SRC/xray.sh"

# 保留能力
# 注意：函数定义不跨进程，不能用 `bash -c "declare -F ..."`（永远失败）。
# 必须在当前 shell 直接断言（t_assert 单命令字符串形式，走内建 declare）。
for fn in xmg_xray_start xmg_xray_stop xmg_xray_restart \
           xmg_xray_reload xmg_xray_status xmg_xray_validate_config \
           xmg_xray_patch_systemd_unit xmg_xray_install_update \
           xmg_xray_uninstall xmg_xray_diag; do
    t_assert "保留函数 $fn" "declare -F $fn >/dev/null"
done

# 移除的旧声明
XR="$(cat "$SRC/xray.sh")"
t_not_contains "不再声明不修改配置" "$XR" "不创建、不编辑、不修改"
t_contains "说明配置已迁移" "$XR" "配置能力已迁移至 state.sh / render.sh / proxy.sh"
t_not_contains "不再重复定义 xmg_info" "$XR" "if ! declare -F xmg_info"
t_not_contains "不再重复定义 xmg_die" "$XR" "if ! declare -F xmg_die"

# 委托内核安装：install_update 内应调用 core.sh 的 xmg_core_install
t_contains "install_update 委托内核安装" "$XR" "xmg_core_install"

# 服务生命周期函数应能解析到 core.sh 的内核安装能力
t_assert "core 安装能力已可用" "declare -F xmg_core_install >/dev/null"

# --- 审查回归：systemd/OpenRC 生命周期、安全退出码与 SS2022 ---
_dropin="$(xmg_xray_generate_dropin_content '/custom/xray/config.json')"
t_contains "systemd drop-in 明确设置 LimitNOFILE" "$_dropin" 'LimitNOFILE='

XMG_INITD_DIR="$XMG_TMP/openrc/init.d"
XMG_XRAY_OPENRC_SCRIPT="$XMG_INITD_DIR/xray"
XMG_XRAY_LOG_DIR="$XMG_TMP/openrc/log/xray"
XMG_CUSTOM_CFG="$XMG_TMP/openrc/custom/config.json"
XMG_TEST_XRAY_BIN="$XMG_TMP/fake-xray"
mkdir -p "$(dirname "$XMG_CUSTOM_CFG")"
printf '#!/bin/sh\nexit 0\n' > "$XMG_TEST_XRAY_BIN"
chmod 0755 "$XMG_TEST_XRAY_BIN"
xmg_init_use_systemd_units() { return 1; }
xmg_init_is_openrc() { return 0; }
xmg_xray_get_bin() { printf '%s\n' "$XMG_TEST_XRAY_BIN"; }
xmg_svc_enable() { return 0; }
xmg_svc_reload_manager() { return 0; }
xmg_xray_patch_systemd_unit "$XMG_CUSTOM_CFG" >/dev/null 2>&1
_openrc_rc=$?
t_equals "OpenRC 注册路径接受显式配置文件参数" "$_openrc_rc" "0"
_openrc_content="$(cat "$XMG_XRAY_OPENRC_SCRIPT" 2>/dev/null)"
t_contains "OpenRC command_args 使用调用者传入配置路径" "$_openrc_content" "command_args=\"run -config $XMG_CUSTOM_CFG\""
t_contains "OpenRC start_pre 会创建日志目录" "$_openrc_content" 'mkdir -p'
t_assert "OpenRC 服务生成时未执行但记录 log dir 创建命令" "[[ '$_openrc_content' == *'mkdir -p '* ]]"

xmg_require_root() { return 0; }
xmg_systemctl() { return 6; }
_start_out="$(xmg_xray_start 2>&1)"
_start_rc=$?
t_equals "Xray 启动失败状态向调用者传播" "$_start_rc" "6"
t_not_contains "Xray 启动失败不误报成功" "$_start_out" 'Xray 已启动'
_stop_out="$(xmg_xray_stop 2>&1)"
_stop_rc=$?
t_equals "Xray 停止失败状态向调用者传播" "$_stop_rc" "6"
t_not_contains "Xray 停止失败不误报成功" "$_stop_out" 'Xray 已停止'

xmg_state_load() { return 0; }
xmg_state_get() {
    case "${1:-}" in
        XMG_BUFFER_AUTO) printf '1' ;;
        PROXY_SS2022_ENABLED) printf '1' ;;
        PROXY_SOCKS_ENABLED|PROXY_VLESS_ENABLED|PROXY_REALITY_ENABLED) printf '0' ;;
        *) printf '%s' "${2:-}" ;;
    esac
}
xmg_xray_patch_systemd_unit() { return 0; }
_XRAY_PROXY_APPLY_LOG="$XMG_TMP/proxy-apply.log"
: > "$_XRAY_PROXY_APPLY_LOG"
xmg_proxy_apply() { printf '%s\n' "$*" >> "$_XRAY_PROXY_APPLY_LOG"; return 0; }
xmg_xray_sync_runtime >/dev/null 2>&1
_sync_rc=$?
t_equals "SS2022-only state still synchronizes adaptive runtime" "$_sync_rc" "0"
t_assert "SS2022-only state triggers managed proxy apply" "grep -q -- '--buffer-size auto' '$_XRAY_PROXY_APPLY_LOG'"

xmg_state_get() {
    case "${1:-}" in
        XMG_BUFFER_AUTO|PROXY_SS2022_ENABLED|PROXY_VLESS_ENABLED) printf '1' ;;
        PROXY_SOCKS_ENABLED|PROXY_REALITY_ENABLED) printf '0' ;;
        *) printf '%s' "${2:-}" ;;
    esac
}
: > "$_XRAY_PROXY_APPLY_LOG"
xmg_xray_sync_runtime >/dev/null 2>&1
_sync_rc=$?
t_equals "启用 VLESS 时运行时同步仍安全返回" "$_sync_rc" "0"
t_assert "已有 VLESS TLS 不被运行时自动重渲染" "[ ! -s '$_XRAY_PROXY_APPLY_LOG' ]"
_xray_content="$(cat "$SRC/xray.sh")"
t_not_contains "xray.sh 不含第三方镜像卸载回退" "$_xray_content" "ghfast.top"
t_not_contains "xray.sh 不含备用镜像卸载回退" "$_xray_content" "ghproxy"
# set -e 必须在真实子 Bash 中生效，不能把被测调用放在 ||/if 中屏蔽。
_hard_restart_out="$(bash -c '
    set -Eeuo pipefail
    source "$1/lib/common.sh"
    source "$1/lib/xray.sh"
    XMG_TEST_MODE=1
    xmg_svc_supported() { return 0; }
    xmg_xray_patch_systemd_unit() { return 0; }
    xmg_core_patch_systemd_unit() { return 0; }
    xmg_svc_reload_manager() { return 0; }
    xmg_svc_restart_verified() { return 37; }
    xmg_xray_restart_hard
    echo FALSE_SUCCESS
' bash "$TESTS_DIR/.." 2>&1)"
_hard_restart_rc=$?
t_equals "严格模式下硬重启传播服务失败状态" "$_hard_restart_rc" 37
t_not_contains "严格模式重启失败不继续执行成功路径" "$_hard_restart_out" FALSE_SUCCESS
# 有效 VLESS 与 SS2022 共存不应被旧节点保护误拦截。
xmg_state_get() {
    case "${1:-}" in
        XMG_BUFFER_AUTO|PROXY_SS2022_ENABLED|PROXY_VLESS_ENABLED) printf 1 ;;
        PROXY_VLESS_ENCRYPTION) printf client-encryption ;;
        PROXY_VLESS_DECRYPTION) printf server-decryption ;;
        *) printf '%s' "${2:-0}" ;;
    esac
}
: > "$_XRAY_PROXY_APPLY_LOG"
xmg_xray_sync_runtime >/dev/null 2>&1
_sync_rc=$?
t_equals "有效 VLESS 与 SS2022 共存时可同步运行时" "$_sync_rc" 0
t_assert "有效 VLESS 不阻断 SS2022 同步" "[ -s '$_XRAY_PROXY_APPLY_LOG' ]"
# SS2022 运行态同步独立于自适应 buffer 模式；有效 VLESS 不应阻断。
xmg_state_get() {
    case "${1:-}" in
        XMG_BUFFER_AUTO) printf 0 ;;
        PROXY_SS2022_ENABLED|PROXY_VLESS_ENABLED) printf 1 ;;
        PROXY_VLESS_ENCRYPTION) printf client-encryption ;;
        PROXY_VLESS_DECRYPTION) printf server-decryption ;;
        PROXY_SOCKS_ENABLED|PROXY_REALITY_ENABLED) printf 0 ;;
        *) printf '%s' "${2:-0}" ;;
    esac
}
: > "$_XRAY_PROXY_APPLY_LOG"
xmg_proxy_apply() { printf 'argc=%s\n' "$#" >> "$_XRAY_PROXY_APPLY_LOG"; return 0; }
xmg_xray_sync_runtime >/dev/null 2>&1
_sync_rc=$?
t_equals "buffer_auto=0 时有效 VLESS + SS2022 仍同步" "$_sync_rc" 0
t_contains "非自适应模式同步不强制传 buffer 参数" "$(cat "$_XRAY_PROXY_APPLY_LOG")" 'argc=0'
unset _hard_restart_out _hard_restart_rc

unset _dropin XMG_INITD_DIR XMG_XRAY_OPENRC_SCRIPT XMG_XRAY_LOG_DIR XMG_CUSTOM_CFG XMG_TEST_XRAY_BIN _openrc_rc _openrc_content _start_out _start_rc _stop_out _stop_rc _XRAY_PROXY_APPLY_LOG _sync_rc _xray_content
# --- 环境恢复 ---
XMG_ETC_DIR="$_TX_SAVED_ETC"
XMG_XRAY_STATE_DIR="$_TX_SAVED_STATE_DIR"
XMG_STATE_FILE="$_TX_SAVED_STATE_FILE"
XMG_LIB_DIR="$_TX_SAVED_LIB_DIR"
[ -n "$_TX_HAS_ETC" ] || unset XMG_ETC_DIR
[ -n "$_TX_HAS_STATE_DIR" ] || unset XMG_XRAY_STATE_DIR
[ -n "$_TX_HAS_STATE_FILE" ] || unset XMG_STATE_FILE
[ -n "$_TX_HAS_LIB_DIR" ] || unset XMG_LIB_DIR
unset _TX_HAS_ETC _TX_HAS_STATE_DIR _TX_HAS_STATE_FILE _TX_HAS_LIB_DIR
unset _TX_SAVED_ETC _TX_SAVED_STATE_DIR _TX_SAVED_STATE_FILE _TX_SAVED_LIB_DIR
