#!/usr/bin/env bash
# 单栈主机 + WARP 双栈后，DNS/出站策略自适应测试
#   - 纯 IPv6 主机 + WARP 全局接管 → UseIPv6 放开为 UseIP（否则 IPv4-only 站点不可达）
#   - 纯 IPv4 主机不受影响（本来就是 UseIP）
#   - WARP 分流模式不改全局策略
#   - 停用 WARP 后反向收回 UseIPv6
# shellcheck shell=bash

SRC="$TESTS_DIR/.."

T="$(mktemp -d)"

# 模拟 render.sh 在纯 IPv6 主机上的输出
mk_cfg() {
    cat > "$1" <<'JSON'
{
  "dns": { "queryStrategy": "UseIPv6" },
  "outbounds": [
    { "tag": "direct", "protocol": "freedom",
      "streamSettings": { "sockopt": { "domainStrategy": "UseIPv6" } } },
    { "tag": "warp-out", "protocol": "wireguard" }
  ]
}
JSON
}

run_relax() {
    local cfg="$1" mode="$2" stack="$3"
    XMG_LIB_DIR="$SRC/lib" XMG_HOME="$T" XMG_NET_STACK="$stack" \
        bash -c '
            source "$XMG_LIB_DIR/common.sh" || exit 1
            source "$XMG_LIB_DIR/warp.sh" || exit 1
            _xmg_warp_relax_stack_strategy "$1" "$2" "172.16.0.2"
        ' _ "$cfg" "$mode" 2>&1
}

q_strategy() { grep -o '"queryStrategy": *"[^"]*"' "$1" 2>/dev/null | tr -d ' ' | head -1; }
d_strategy() { grep -o '"domainStrategy": *"[^"]*"' "$1" 2>/dev/null | tr -d ' ' | head -1; }

# --- 1. 纯 IPv6 主机 + 全局 WARP：放开为 UseIP ---
C1="$T/c1.json"; mk_cfg "$C1"
t_assert "执行策略同步：$C1 global ipv6_only" run_relax "$C1" global ipv6_only
t_equals "纯 IPv6 + WARP 全局：DNS 策略放开为 UseIP" "$(q_strategy "$C1")" '"queryStrategy":"UseIP"'
t_equals "纯 IPv6 + WARP 全局：出站策略放开为 UseIP" "$(d_strategy "$C1")" '"domainStrategy":"UseIP"'

# --- 2. 纯 IPv4 主机：保持 UseIP（本来即正确，不得改成 UseIPv6） ---
C2="$T/c2.json"
printf '{"dns":{"queryStrategy":"UseIP"},"outbounds":[{"tag":"direct","protocol":"freedom","streamSettings":{"sockopt":{"domainStrategy":"UseIP"}}}]}\n' > "$C2"
t_assert "执行策略同步：$C2 global ipv4_only" run_relax "$C2" global ipv4_only
t_equals "纯 IPv4 主机策略保持不变" "$(q_strategy "$C2")" '"queryStrategy":"UseIP"'

# --- 3. 双栈主机：不动 ---
C3="$T/c3.json"; mk_cfg "$C3"
t_assert "执行策略同步：$C3 global dual" run_relax "$C3" global dual
t_equals "双栈主机策略不动" "$(q_strategy "$C3")" '"queryStrategy":"UseIPv6"'

# --- 4. 分流模式：不动全局策略（未命中 WARP 的流量仍需宿主机栈） ---
C4="$T/c4.json"; mk_cfg "$C4"
t_assert "执行策略同步：$C4 routing ipv6_only" run_relax "$C4" routing ipv6_only
t_equals "WARP 分流无路由策略时保持宿主机 DNS 查询范围" "$(q_strategy "$C4")" '"queryStrategy":"UseIPv6"'
C4B="$T/c4b.json"
printf '{"dns":{"queryStrategy":"UseIPv6"},"routing":{"domainStrategy":"IPIfNonMatch","rules":[]},"outbounds":[{"tag":"warp-out","protocol":"wireguard"}]}\n' > "$C4B"
t_assert "分流检测 IPIfNonMatch 成功" run_relax "$C4B" routing ipv6_only
t_equals "WARP 分流 IPIfNonMatch 解析 IPv4 规则所需 DNS A 记录" "$(q_strategy "$C4B")" '"queryStrategy":"UseIP"'

# --- 5. 停用 WARP：纯 IPv6 主机收回 UseIPv6 ---
C5="$T/c5.json"; mk_cfg "$C5"
t_assert "执行策略同步：$C5 global ipv6_only" run_relax "$C5" global ipv6_only
t_equals "启用后为 UseIP" "$(q_strategy "$C5")" '"queryStrategy":"UseIP"'
t_assert "停用时恢复协议栈" env XMG_LIB_DIR="$SRC/lib" XMG_HOME="$T" XMG_NET_STACK=ipv6_only \
    bash -c 'source "$XMG_LIB_DIR/warp.sh" && _xmg_warp_restore_stack_strategy "$1"' _ "$C5"
t_equals "停用后 DNS 策略收回 UseIPv6" "$(q_strategy "$C5")" '"queryStrategy":"UseIPv6"'
t_equals "停用后出站策略收回 UseIPv6" "$(d_strategy "$C5")" '"domainStrategy":"UseIPv6"'


# --- 6. 关闭 jq 时只改托管字段，不依赖 symlink 或 GNU chmod --reference ---
# 每次用独立进程加载库；真实执行 stat/chmod，并记录传入权限（MSYS noacl 下 600 可能读回 644）。
run_bash_stack() {
    XMG_LIB_DIR="$SRC/lib" XMG_HOME="$T" XMG_NET_STACK=ipv6_only XMG_WARP_NO_JQ=1 \
        bash -c '
            source "$XMG_LIB_DIR/warp.sh" || exit 1
            chmod() {
                printf "%s %s\n" "$1" "$2" >> "$XMG_HOME/chmod.log"
                [[ "$1" != --reference* ]] && command chmod "$@"
            }
            jq() { : > "$XMG_HOME/jq.called"; return 1; }
            case "$2" in
                restore) _xmg_warp_restore_stack_strategy "$1" ;;
                write_error)
                    awk() { return 1; }
                    _xmg_warp_relax_stack_strategy "$1" global 172.16.0.2 ;;
                jq_error)
                    XMG_WARP_NO_JQ=0 _xmg_warp_relax_stack_strategy "$1" global 172.16.0.2 ;;
                *) _xmg_warp_relax_stack_strategy "$1" "$2" 172.16.0.2 ;;
            esac
        ' _ "$@"
}
C4C="$T/c4c.json"
printf '%s\n' '{"dns":{"queryStrategy":"UseIPv6"},"routing":{"domainStrategy":"AsIs","rules":[]},"outbounds":[{"tag":"direct","protocol":"freedom","streamSettings":{"sockopt":{"domainStrategy":"IPIfNonMatch"}}}]}' > "$C4C"
t_assert "无 jq 分流检查成功" run_bash_stack "$C4C" routing
t_equals "无 jq 分流不因直连出站策略扩大 DNS 范围" "$(q_strategy "$C4C")" '"queryStrategy":"UseIPv6"'
printf '%s\n' '{"dns":{"queryStrategy":"UseIPv6"},"routing":{"rules":[{"type":"field"}],"domainStrategy":"IPIfNonMatch"}}' > "$C4C"
t_assert "无 jq 允许 routing 字段顺序变化" run_bash_stack "$C4C" routing
t_equals "无 jq 识别 rules 之后的路由策略" "$(q_strategy "$C4C")" '"queryStrategy":"UseIP"'
printf '%s\n' '{"dns":{"queryStrategy":"UseIPv6"},"routing":{"rules":[{"domainStrategy":"IPIfNonMatch"}],"domainStrategy":"AsIs"}}' > "$C4C"
t_assert "无 jq 处理嵌套 routing 规则" run_bash_stack "$C4C" routing
t_equals "不把规则内字段当作 routing.domainStrategy" "$(q_strategy "$C4C")" '"queryStrategy":"UseIPv6"'

C6="$T/c6.json"
printf '%s\n' '{"dns":{"queryStrategy":"UseIPv6"},"outbounds":[{"tag":"direct","protocol":"freedom","streamSettings":{"sockopt":{"domainStrategy":"UseIPv6"}}}],"other":{"domainStrategy":"UseIPv6","queryStrategy":"UseIPv6"}}' > "$C6"
chmod 600 "$C6"
_C6_MODE="$(stat -c '%a' "$C6")"
t_assert "能读取配置源权限" test -n "$_C6_MODE"
: > "$T/chmod.log"
t_assert "无 jq 切换全局策略成功" run_bash_stack "$C6" global
t_equals "无 jq 紧凑 JSON 放开 queryStrategy 为 UseIP" "$(q_strategy "$C6")" '"queryStrategy":"UseIP"'
t_equals "无 jq 紧凑 JSON 放开 domainStrategy 为 UseIP" "$(d_strategy "$C6")" '"domainStrategy":"UseIP"'
t_contains "无 jq 不改其他对象中的同名字段" "$(< "$C6")" '"other":{"domainStrategy":"UseIPv6","queryStrategy":"UseIPv6"}'
t_equals "无 jq 替换后保持源文件权限" "$(stat -c '%a' "$C6")" "$_C6_MODE"
t_not_contains "无 jq 更新不依赖 GNU chmod --reference" "$(< "$T/chmod.log")" "reference"
t_contains "无 jq 更新通过八进制 chmod 保留权限" "$(< "$T/chmod.log")" "$_C6_MODE $C6.stack."
t_assert "无 jq 还原策略成功" run_bash_stack "$C6" restore
t_equals "无 jq 紧凑 JSON 收回 queryStrategy 为 UseIPv6" "$(q_strategy "$C6")" '"queryStrategy":"UseIPv6"'
t_equals "无 jq 紧凑 JSON 收回 domainStrategy 为 UseIPv6" "$(d_strategy "$C6")" '"domainStrategy":"UseIPv6"'
t_equals "禁用 WARP 的无 jq 路径也应用权限" "$(grep -c '^[0-7][0-7]* ' "$T/chmod.log")" "2"
t_assert "禁用 jq 时不尝试运行 jq" test ! -e "$T/jq.called"

# --- 7. 写入失败不能继续操作或由纯 Bash 掩盖 jq 解析错误 ---
for _fault in write_error jq_error; do
    mk_cfg "$C6"
    _before="$(< "$C6")"
    _rc=0
    run_bash_stack "$C6" "$_fault" >/dev/null 2>&1 || _rc=$?
    t_equals "策略更新失败必须返回非零：$_fault" "$_rc" "1"
    t_equals "失败保留原配置：$_fault" "$(< "$C6")" "$_before"
done
unset -f run_bash_stack run_relax q_strategy d_strategy mk_cfg
unset _C6_MODE _before _rc _fault
rm -rf "$T"
