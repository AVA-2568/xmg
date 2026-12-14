#!/usr/bin/env bash
# DNS 预设境外化（Task 12）
# 服务器多位于海外，默认 DNS 必须指向境外（Cloudflare），避免阿里 DNS 高延迟
# shellcheck shell=bash

TUNE_FILE="$TESTS_DIR/../lib/tune.sh"
TUNE="$(cat "$TUNE_FILE")"

# --- 官方预设项必须齐备（境外为主，境内保留）---
t_contains "含 Cloudflare IPv4 预设" "$TUNE" "1.1.1.1 1.0.0.1"
t_contains "含 Google 预设" "$TUNE" "8.8.8.8 8.8.4.4"
t_contains "含 Quad9 预设" "$TUNE" "9.9.9.9 149.112.112.112"
t_contains "含 Cloudflare IPv6 预设" "$TUNE" "2606:4700:4700::1111"
t_contains "保留阿里境内预设" "$TUNE" "223.5.5.5 223.6.6.6"

# --- 境外默认值常量已声明且为 Cloudflare ---
t_contains "声明 XMG_TUNE_DNS_DEFAULT" "$TUNE" "XMG_TUNE_DNS_DEFAULT"
t_contains "DNS 默认为 Cloudflare(境外)" "$TUNE" 'XMG_TUNE_DNS_DEFAULT:-1.1.1.1 1.0.0.1'
t_contains "声明 XMG_TUNE_DOT_DEFAULT" "$TUNE" "XMG_TUNE_DOT_DEFAULT"
t_contains "DoT 默认为 Cloudflare(境外)" "$TUNE" 'XMG_TUNE_DOT_DEFAULT:-1.1.1.1 1.0.0.1'

# --- 默认路径不得再指向境内 DNS ---
t_not_contains "默认不指向阿里 223.5.5.5" "$TUNE" 'XMG_TUNE_DNS_DEFAULT:-223.5.5.5'

# --- 菜单提示须标注境外推荐·默认 ---
t_contains "菜单标注境外推荐·默认" "$TUNE" "境外推荐·默认"

# --- 行为：空输入归一为默认（境外），显式选择仍可用 ---
# 交互函数 UI 走 stderr、结果走 stdout，故用管道喂选择、只捕获 stdout。
source "$TESTS_DIR/../lib/tune.sh" 2>/dev/null

_out="$(printf '\n' | xmg_tune_dns_pick 2>/dev/null)"
t_equals "空输入默认 Cloudflare(境外)" "$_out" "1.1.1.1 1.0.0.1"

_out="$(printf '4\n' | xmg_tune_dns_pick 2>/dev/null)"
t_equals "显式选择 4 仍为阿里(境内)" "$_out" "223.5.5.5 223.6.6.6"

_out="$(printf '\n' | xmg_tune_dot_pick 2>/dev/null)"
t_equals "DoT 空输入默认 Cloudflare(境外)" "$_out" "1.1.1.1 1.0.0.1"


# --- 纯 IPv6 环境智能自适应测试 ---
export MOCK_NET_IPV4=0
export MOCK_NET_IPV6=1
export MOCK_NET_NAT64=0

_out_v6="$(printf "
" | xmg_tune_dns_pick 2>/dev/null)"
t_equals "纯 IPv6 环境空输入默认 Cloudflare IPv6" "$_out_v6" "2606:4700:4700::1111 2606:4700:4700::1001"

_out_v6_dot="$(printf "
" | xmg_tune_dot_pick 2>/dev/null)"
t_equals "纯 IPv6 环境 DoT 空输入默认 Cloudflare IPv6" "$_out_v6_dot" "2606:4700:4700::1111 2606:4700:4700::1001"

# NAT64 DNS transport still requires native IPv6 resolver addresses.
export MOCK_NET_IPV4=0
export MOCK_NET_IPV6=1
export MOCK_NET_NAT64=1
_out_nat64="$(printf "\n" | xmg_tune_dns_pick 2>/dev/null)"
t_equals "NAT64 环境空输入默认 IPv6 DNS" "$_out_nat64" "2606:4700:4700::1111 2606:4700:4700::1001"
unset MOCK_NET_IPV4 MOCK_NET_IPV6 MOCK_NET_NAT64 _out_v6 _out_v6_dot _out_nat64

# --- 安全与防断网策略断言 ---
t_not_contains "resolved 配置不含强制根域强占 Domains=~." "$TUNE" "Domains=~."
t_not_contains "resolv.conf 不含高风险 rotate" "$TUNE" "options timeout:2 attempts:2 rotate"

unset _out TUNE TUNE_FILE

# Unbound 失败路径完全在临时目录和函数桩内运行。
_DOT_TMP="$(mktemp -d)"
printf 'original unbound\n' > "$_DOT_TMP/unbound.conf"
printf 'nameserver 192.0.2.53\n' > "$_DOT_TMP/resolv.original"
ln -s "$_DOT_TMP/resolv.original" "$_DOT_TMP/resolv.conf"
_DOT_RC=0
if [[ "$(declare -f xmg_tune_dns_dot_openrc)" == *'cp -a /etc/resolv.conf'* || "$(declare -f xmg_tune_dns_dot_openrc)" == *'> /etc/resolv.conf'* ]]; then
    t_assert "Unbound 所有 resolver 写入支持注入路径" false
else
    XMG_TUNE_UNBOUND_CONF="$_DOT_TMP/unbound.conf" XMG_TUNE_RESOLV_CONF="$_DOT_TMP/resolv.conf" MOCK_DOT_LOG="$_DOT_TMP/calls" bash -c '
        source "$1/lib/tune.sh"
        xmg_confirm() { return 0; }
        xmg_tune_dot_prepare() { printf "1.1.1.1 1.0.0.1"; }
        xmg_tune_dot_tls_name() { printf "dns.example.test"; }
        xmg_cmd_exists() { [ "$1" = unbound ] || command -v "$1" >/dev/null 2>&1; }
        xmg_tune_has_ipv6() { return 1; }
        xmg_tune_is_ipv6_only() { return 1; }
        xmg_svc_is_active() { return 1; }
        xmg_svc_is_enabled() { return 1; }
        xmg_svc_enable() { return 0; }
        xmg_svc_restart() { printf "restart\n" >> "$MOCK_DOT_LOG"; return 1; }
        xmg_svc_logs() { return 0; }
        xmg_svc_stop() { return 0; }
        xmg_svc_disable() { return 0; }
        xmg_tune_dns_verify() { printf "verify\n" >> "$MOCK_DOT_LOG"; return 0; }
        nslookup() { printf "verify\n" >> "$MOCK_DOT_LOG"; return 0; }
        sleep() { printf "sleep\n" >> "$MOCK_DOT_LOG"; }
        xmg_tune_dns_dot_openrc
    ' _ "$TESTS_DIR/.." >/dev/null 2>&1 || _DOT_RC=$?
    t_equals "Unbound 重启失败返回非零" "$_DOT_RC" 1
    t_equals "重启失败不进入验证或等待" "$(cat "$_DOT_TMP/calls")" restart
    t_equals "Unbound 失败恢复原配置" "$(cat "$_DOT_TMP/unbound.conf")" "original unbound"
    t_assert "Unbound 失败恢复 resolver 软链接" test -L "$_DOT_TMP/resolv.conf"
    t_equals "resolver 链接目标未被覆盖" "$(cat "$_DOT_TMP/resolv.original")" "nameserver 192.0.2.53"
fi
rm -rf "$_DOT_TMP"
