#!/usr/bin/env bash
# SS 2022 firewall, doctor, monitor and dashboard operations coverage
# shellcheck shell=bash

_SS_ROOT="$TESTS_DIR/.."
_SS_TMP="$(mktemp -d)"
trap 'rm -rf "$_SS_TMP"' EXIT

export XMG_HOME="$_SS_TMP/home"
export XMG_LIB_DIR="$_SS_ROOT/lib"
export XMG_ETC_DIR="$_SS_TMP/etc"
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_WARP_DIR="$_SS_TMP/warp"
export XMG_WARP_ENV_FILE="$XMG_WARP_DIR/warp.env"
export XMG_NO_CLEAR=1
export XMG_TEST_MODE=1
mkdir -p "$XMG_XRAY_STATE_DIR" "$XMG_WARP_DIR"
cat > "$XMG_STATE_FILE" <<'EOF_STATE'
PROXY_SS2022_ENABLED=1
PROXY_SS2022_LISTEN=127.0.0.1
PROXY_SS2022_PORT=2443
EOF_STATE

source "$XMG_LIB_DIR/common.sh"
source "$XMG_LIB_DIR/state.sh"
source "$XMG_LIB_DIR/system.sh"
source "$XMG_LIB_DIR/firewall.sh"
source "$XMG_LIB_DIR/doctor.sh"
source "$XMG_LIB_DIR/menu.sh"
source "$XMG_LIB_DIR/monitor.sh"
xmg_state_load >/dev/null 2>&1 || true

_SS_FW_PORTS="$(_xmg_fw_enabled_proxy_ports)"
t_contains "防火墙端口清单包含启用的 SS 2022 端口" "$_SS_FW_PORTS" "2443"
_SS_FW_UDP_PORTS="$(_xmg_fw_enabled_proxy_udp_ports)"
t_contains "防火墙 UDP 端口清单包含 SS 2022 入站端口" "$_SS_FW_UDP_PORTS" "2443"
xmg_firewall_is_active() { return 0; }
xmg_firewall_is_ufw() { return 0; }
ufw() { [ "${1:-}" = status ] && printf 'Status: active\n'; }
_SS_FW_MISSING="$(xmg_firewall_missing_proxy_ports)"
t_contains "doctor 前的防火墙缺口检查识别 SS 2022 TCP 端口" "$_SS_FW_MISSING" "2443/tcp"
t_contains "防火墙缺口检查识别 SS 2022 UDP 端口" "$_SS_FW_MISSING" "2443/udp"

xmg_port_status() {
    [ "$1" = "2443" ] && printf 'listen\n' || printf 'closed\n'
}
_SS_DOCTOR_PORTS="$(_xmg_doctor_get_listening_ports)"
t_contains "doctor 将已监听的 SS 2022 端口纳入健康列表" "$_SS_DOCTOR_PORTS" "2443"

XMG_STATUS_TIME="2026-12-13 12:00:00"
XMG_STATUS_HOSTNAME="ss2022-test"
XMG_STATUS_KERNEL="test-kernel"
XMG_STATUS_UPTIME="up 1 day"
XMG_STATUS_LOAD="0.01"
XMG_STATUS_MEM_PERCENT="10%"
XMG_STATUS_MEM_DETAIL="10MB/100MB"
XMG_STATUS_DISK_ROOT="10%"
XMG_STATUS_XRAY="ACTIVE"
XMG_STATUS_PORT_22="listen"
XMG_STATUS_PORT_80="closed"
XMG_STATUS_PORT_443="closed"
XMG_STATUS_SSH_PORT=22
XMG_CACHE_TTL=5
XMG_SERVICE_TTL=10
_SS_MONITOR="$(xmg_monitor_draw 2>&1)"
t_contains "monitor 状态包含 SS 2022 与绑定地址" "$_SS_MONITOR" "2443/SS 2022 (127.0.0.1)"

MOCK_XRAY_VERSION="未安装"
xmg_system_refresh_basic() { :; }
xmg_system_refresh_services() { :; }
xmg_firewall_is_active() { return 1; }
_xmg_menu_port_listen_label() { [ "$1" = "2443" ] && printf '监听中' || printf '未监听'; }
_SS_MENU="$(xmg_menu_draw_dashboard 2>&1)"
t_contains "菜单概要包含 SS 2022 端口与绑定地址" "$_SS_MENU" "SS 2022"
t_contains "菜单概要显示 SS 2022 绑定地址" "$_SS_MENU" "127.0.0.1"
t_contains "菜单概要显示 SS 2022 端口" "$_SS_MENU" "2443"