#!/usr/bin/env bash
# 防火墙自适应放行与 CLI 非交互放行测试
# shellcheck shell=bash

FW_SRC="$TESTS_DIR/../lib/firewall.sh"
FW_CONTENT="$(cat "$FW_SRC")"

# --- 1. 自声明标签验证 ---
t_contains "firewall.sh 包含标准自声明标签" "$FW_CONTENT" "# XMG_MENU_LABEL: 防火墙管理"

# --- 2. 独立加载自包含性验证 ---
_RES_FW_LOAD="$(bash -c '
    SRC="'"$TESTS_DIR/.."'"
    XMG_HOME="$(mktemp -d)"
    XMG_LIB_DIR="$SRC/lib"
    export XMG_HOME XMG_LIB_DIR
    source "$XMG_LIB_DIR/firewall.sh" || exit 10
    
    # 依赖与自身关键函数应已定义
    declare -F xmg_firewall_allow_basic >/dev/null || exit 11
    declare -F xmg_firewall_allow_custom_port >/dev/null || exit 12
    declare -F xmg_firewall_fix_ipv6 >/dev/null || exit 13
    declare -F xmg_info >/dev/null || exit 14
    rm -rf "$XMG_HOME" 2>/dev/null || true
')"
_LOAD_RC=$?
t_equals "firewall.sh 独立加载自包含测试成功" "$_LOAD_RC" "0"

# --- 3. 自适应放行 SSH 端口防锁死测试 ---
TMP_FW_DIR="$(mktemp -d)"
MOCK_LOG="$TMP_FW_DIR/ufw.log"
MOCK_BIN="$TMP_FW_DIR/bin"
MOCK_UFW_CONF="$TMP_FW_DIR/ufw_default"
mkdir -p "$MOCK_BIN"

# 创建 mock ufw
cat << 'MOCK_UFW' > "$MOCK_BIN/ufw"
#!/usr/bin/env bash
echo "$*" >> "$MOCK_UFW_LOG"
if [ "$1" = "status" ]; then
    echo "Status: active"
fi
exit 0
MOCK_UFW
chmod +x "$MOCK_BIN/ufw"

# 创建测试 ufw default 配置，初始化为 IPV6=no
cat << 'CONF' > "$MOCK_UFW_CONF"
# /etc/default/ufw
IPV6=no
DEFAULT_INPUT_POLICY="DROP"
DEFAULT_OUTPUT_POLICY="ACCEPT"
CONF

_SAVED_PATH="$PATH"
export PATH="$MOCK_BIN:$PATH"
export MOCK_UFW_LOG="$MOCK_LOG"
export XMG_UFW_DEFAULT_CONF="$MOCK_UFW_CONF"

# 运行测试：配置当前 SSH 端口为 2222
_SSH_ADAPT_OUT="$(bash -c '
    export PATH="'"$MOCK_BIN"':$PATH"
    export MOCK_UFW_LOG="'"$MOCK_LOG"'"
    export XMG_UFW_DEFAULT_CONF="'"$MOCK_UFW_CONF"'"
    source "'"$TESTS_DIR/../lib/firewall.sh"'"

    # mock root 权限和有效 ssh 端口为 2222
    xmg_require_root() { return 0; }
    xmg_ssh_effective() {
        if [ "$1" = "port" ]; then
            echo "2222"
            return 0
        fi
        echo "22"
    }

    xmg_firewall_allow_basic
')"
_ADAPT_RC=$?
t_equals "xmg_firewall_allow_basic 执行成功" "$_ADAPT_RC" "0"

_UFW_CALLS="$(cat "$MOCK_LOG" 2>/dev/null || true)"
t_contains "放行基础 22/tcp" "$_UFW_CALLS" "allow 22/tcp"
t_contains "放行基础 80/tcp" "$_UFW_CALLS" "allow 80/tcp"
t_contains "放行基础 443/tcp" "$_UFW_CALLS" "allow 443/tcp"
t_contains "自适应放行自定义 SSH 端口 2222/tcp" "$_UFW_CALLS" "allow 2222/tcp"
t_contains "输出包含自适应放行提示" "$_SSH_ADAPT_OUT" "2222"

# 验证标准 22 端口时不会多余放行 22/tcp 两次
: > "$MOCK_LOG"
bash -c '
    export PATH="'"$MOCK_BIN"':$PATH"
    export MOCK_UFW_LOG="'"$MOCK_LOG"'"
    export XMG_UFW_DEFAULT_CONF="'"$MOCK_UFW_CONF"'"
    source "'"$TESTS_DIR/../lib/firewall.sh"'"
    xmg_require_root() { return 0; }
    xmg_ssh_effective() { echo "22"; }
    xmg_firewall_allow_basic
' >/dev/null 2>&1
_UFW_CALLS_22="$(cat "$MOCK_LOG" 2>/dev/null || true)"
_COUNT_22="$(grep -c "allow 22/tcp" <<< "$_UFW_CALLS_22" || true)"
t_equals "标准 22 端口仅放行一次 22/tcp" "$_COUNT_22" "1"

# --- 4. 非交互式 CLI 传参放行测试 ---
: > "$MOCK_LOG"
bash -c '
    export PATH="'"$MOCK_BIN"':$PATH"
    export MOCK_UFW_LOG="'"$MOCK_LOG"'"
    source "'"$TESTS_DIR/../lib/firewall.sh"'"
    xmg_require_root() { return 0; }
    xmg_firewall_allow_custom_port 8443 udp
' >/dev/null 2>&1
_UFW_CALLS_CLI="$(cat "$MOCK_LOG" 2>/dev/null || true)"
t_contains "非交互放行 8443 udp" "$_UFW_CALLS_CLI" "allow 8443/udp"

: > "$MOCK_LOG"
bash -c '
    export PATH="'"$MOCK_BIN"':$PATH"
    export MOCK_UFW_LOG="'"$MOCK_LOG"'"
    source "'"$TESTS_DIR/../lib/firewall.sh"'"
    xmg_require_root() { return 0; }
    xmg_firewall_allow_custom_port 9000
' >/dev/null 2>&1
_UFW_CALLS_DEF_PROTO="$(cat "$MOCK_LOG" 2>/dev/null || true)"
t_contains "非交互放行 9000 默认 tcp" "$_UFW_CALLS_DEF_PROTO" "allow 9000/tcp"

# 非法端口拒绝
bash -c '
    export PATH="'"$MOCK_BIN"':$PATH"
    export MOCK_UFW_LOG="'"$MOCK_LOG"'"
    source "'"$TESTS_DIR/../lib/firewall.sh"'"
    xmg_require_root() { return 0; }
    xmg_firewall_allow_custom_port 70000
' >/dev/null 2>&1
_INVALID_PORT_RC=$?
t_assert "超出范围的端口应返回非零" [ "$_INVALID_PORT_RC" -ne 0 ]

# 非法协议拒绝
bash -c '
    export PATH="'"$MOCK_BIN"':$PATH"
    export MOCK_UFW_LOG="'"$MOCK_LOG"'"
    source "'"$TESTS_DIR/../lib/firewall.sh"'"
    xmg_require_root() { return 0; }
    xmg_firewall_allow_custom_port 8080 http
' >/dev/null 2>&1
_INVALID_PROTO_RC=$?
t_assert "不支持的协议应返回非零" [ "$_INVALID_PROTO_RC" -ne 0 ]

# --- 5. IPV6=yes 检查/纠偏测试 ---
_UFW_CONF_AFTER="$(cat "$MOCK_UFW_CONF" 2>/dev/null || true)"
t_contains "IPV6=no 被自动纠偏为 IPV6=yes" "$_UFW_CONF_AFTER" "IPV6=yes"
t_not_contains "不再残留 IPV6=no" "$_UFW_CONF_AFTER" "IPV6=no"
t_contains "保留原有其他配置项" "$_UFW_CONF_AFTER" 'DEFAULT_INPUT_POLICY="DROP"'

# --- 6. 代理入站端口自动纳入放行（避免开防火墙后代理端口被默认 DROP） ---
_FW_PROXY_HOME="$(mktemp -d)"
mkdir -p "$_FW_PROXY_HOME/etc/xray"
cat > "$_FW_PROXY_HOME/etc/xray/state.env" <<'EOF'
PROXY_SOCKS_ENABLED=1
PROXY_SOCKS_PORT=1080
PROXY_SOCKS_UDP=1
PROXY_VLESS_ENABLED=1
PROXY_VLESS_PORT=20000
PROXY_REALITY_ENABLED=1
PROXY_REALITY_PORT=8443
PROXY_SS2022_ENABLED=1
PROXY_SS2022_PORT=2443
EOF
_FW_PROXY_PORTS="$(XMG_HOME="$_FW_PROXY_HOME" \
    XMG_ETC_DIR="$_FW_PROXY_HOME/etc" \
    XMG_XRAY_STATE_DIR="$_FW_PROXY_HOME/etc/xray" \
    XMG_STATE_FILE="$_FW_PROXY_HOME/etc/xray/state.env" \
    bash -c 'source "'"$TESTS_DIR/../lib/firewall.sh"'"; _xmg_fw_enabled_proxy_ports' 2>/dev/null)"
t_contains "代理端口纳入放行: SOCKS5 1080" "$_FW_PROXY_PORTS" "1080"
t_contains "代理端口纳入放行: VLESS 20000" "$_FW_PROXY_PORTS" "20000"
t_contains "代理端口纳入放行: REALITY 8443" "$_FW_PROXY_PORTS" "8443"
t_contains "代理端口纳入放行: SS 2022 2443" "$_FW_PROXY_PORTS" "2443"
_FW_PROXY_UDP_PORTS="$(XMG_HOME="$_FW_PROXY_HOME" \
    XMG_ETC_DIR="$_FW_PROXY_HOME/etc" \
    XMG_XRAY_STATE_DIR="$_FW_PROXY_HOME/etc/xray" \
    XMG_STATE_FILE="$_FW_PROXY_HOME/etc/xray/state.env" \
    bash -c 'source "'"$TESTS_DIR/../lib/firewall.sh"'"; _xmg_fw_enabled_proxy_udp_ports' 2>/dev/null)"
t_contains "SS 2022 入站端口纳入 UDP 放行" "$_FW_PROXY_UDP_PORTS" "2443"
t_contains "SOCKS5 开启 UDP 时继续纳入 UDP 放行" "$_FW_PROXY_UDP_PORTS" "1080"
: > "$MOCK_LOG"
_FW_PROXY_ALLOW_OUT="$(XMG_HOME="$_FW_PROXY_HOME" \
    XMG_ETC_DIR="$_FW_PROXY_HOME/etc" \
    XMG_XRAY_STATE_DIR="$_FW_PROXY_HOME/etc/xray" \
    XMG_STATE_FILE="$_FW_PROXY_HOME/etc/xray/state.env" \
    XMG_UFW_DEFAULT_CONF="$MOCK_UFW_CONF" \
    PATH="$MOCK_BIN:$PATH" MOCK_UFW_LOG="$MOCK_LOG" \
    bash -c 'source "'"$TESTS_DIR/../lib/firewall.sh"'"; \
        xmg_require_root() { return 0; }; \
        xmg_ssh_effective() { echo 22; }; \
        xmg_firewall_is_ufw() { return 0; }; \
        xmg_firewall_allow_basic' 2>&1)"
_FW_PROXY_ALLOW_CALLS="$(cat "$MOCK_LOG" 2>/dev/null || true)"
t_contains "UFW 自动放行 SS 2022 TCP 端口" "$_FW_PROXY_ALLOW_CALLS" "allow 2443/tcp"
t_contains "UFW 自动放行 SS 2022 UDP 端口" "$_FW_PROXY_ALLOW_CALLS" "allow 2443/udp"
t_contains "UFW 自动放行 SOCKS5 UDP 端口" "$_FW_PROXY_ALLOW_CALLS" "allow 1080/udp"

# 未启用任何方案时不得凭空多放端口
_FW_EMPTY_HOME="$(mktemp -d)"
mkdir -p "$_FW_EMPTY_HOME/etc/xray"
: > "$_FW_EMPTY_HOME/etc/xray/state.env"
_FW_EMPTY_PORTS="$(XMG_HOME="$_FW_EMPTY_HOME" \
    XMG_ETC_DIR="$_FW_EMPTY_HOME/etc" \
    XMG_XRAY_STATE_DIR="$_FW_EMPTY_HOME/etc/xray" \
    XMG_STATE_FILE="$_FW_EMPTY_HOME/etc/xray/state.env" \
    bash -c 'source "'"$TESTS_DIR/../lib/firewall.sh"'"; _xmg_fw_enabled_proxy_ports' 2>/dev/null)"
t_equals "未启用方案时无额外放行端口" "$_FW_EMPTY_PORTS" ""

# 清理环境
export PATH="$_SAVED_PATH"
unset MOCK_UFW_LOG XMG_UFW_DEFAULT_CONF
rm -rf "$TMP_FW_DIR" "$_FW_PROXY_HOME" "$_FW_EMPTY_HOME"
# --- 7. UFW inactive 时需从 show added 验证 SSH 规则 ---
_FW_INACTIVE_TMP="$(mktemp -d)"
_FW_INACTIVE_LOG="$_FW_INACTIVE_TMP/ufw.log"
_FW_INACTIVE_RULES="$_FW_INACTIVE_TMP/rules"
: > "$_FW_INACTIVE_LOG"
: > "$_FW_INACTIVE_RULES"
_FW_INACTIVE_RC=0
_FW_INACTIVE_OUT="$(MOCK_UFW_LOG="$_FW_INACTIVE_LOG" MOCK_UFW_RULES="$_FW_INACTIVE_RULES" bash -c '
    source "$1/lib/firewall.sh"
    xmg_firewall_is_ufw() { return 0; }
    xmg_ssh_effective() { printf 2222; }
    ufw() {
        printf "%s\\n" "$*" >> "$MOCK_UFW_LOG"
        case "$*" in
            status*) printf "Status: inactive\\n" ;;
            "show added") cat "$MOCK_UFW_RULES" ;;
            "allow 2222/tcp"*) printf "ufw allow 2222/tcp\\n" >> "$MOCK_UFW_RULES" ;;
        esac
        return 0
    }
    _xmg_fw_ensure_ssh_allowed
' _ "$TESTS_DIR/.." 2>&1)" || _FW_INACTIVE_RC=$?
t_equals "UFW inactive 时成功添加并复核 SSH 端口" "$_FW_INACTIVE_RC" "0"
t_contains "UFW inactive 时用 show added 检查规则" "$(cat "$_FW_INACTIVE_LOG")" "show added"

# --- 8. 缺少 conntrack/state 时绝不安装会丢弃回包的 INPUT DROP 链 ---
_FW_CONNTRACK_TMP="$(mktemp -d)"
mkdir -p "$_FW_CONNTRACK_TMP/rules"
printf '22/tcp\n' > "$_FW_CONNTRACK_TMP/rules/allow.list"
: > "$_FW_CONNTRACK_TMP/rules/enabled"
_FW_CONNTRACK_LOG="$_FW_CONNTRACK_TMP/iptables.log"
_FW_CONNTRACK_RC=0
XMG_FW_RULES_DIR="$_FW_CONNTRACK_TMP/rules" XMG_FW_ALLOW_FILE="$_FW_CONNTRACK_TMP/rules/allow.list" \
XMG_FW_ENABLED_FILE="$_FW_CONNTRACK_TMP/rules/enabled" MOCK_IPT_LOG="$_FW_CONNTRACK_LOG" \
bash -c '
    source "$1/lib/firewall.sh"
    xmg_fw_ipt_ensure_tools() { return 0; }
    xmg_fw_families() { printf "4\\n"; }
    xmg_fw_ipt_bin() { printf iptables; }
    iptables() {
        case " $* " in
            *" -m conntrack "*|*" -m state "*) return 1 ;;
        esac
        printf "%s\\n" "$*" >> "$MOCK_IPT_LOG"
        return 0
    }
    xmg_fw_ipt_apply
' _ "$TESTS_DIR/.." 2>&1 || _FW_CONNTRACK_RC=$?
t_assert "无 conntrack/state 时规则应用必须返回失败" [ "$_FW_CONNTRACK_RC" -ne 0 ]
t_not_contains "无状态回包规则时不追加 DROP" "$(cat "$_FW_CONNTRACK_LOG")" "-j DROP"
t_not_contains "无状态回包规则时不挂载到 INPUT" "$(cat "$_FW_CONNTRACK_LOG")" "-I INPUT"

# --- 9. 防火墙服务 reload/flush 遵循 UFW 后端 ---
_FW_UFW_BACKEND_LOG="$(XMG_FW_BACKEND=ufw bash -c '
    source "$1/lib/firewall.sh"
    xmg_require_root() { return 0; }
    ufw() { printf "ufw %s\\n" "$*"; }
    _xmg_fw_ipt_apply_marker() { printf "iptables apply\\n"; }
    xmg_fw_ipt_apply() { _xmg_fw_ipt_apply_marker; }
    xmg_fw_ipt_flush() { printf "iptables flush\\n"; }
    xmg_firewall_reload
    xmg_firewall_flush
' _ "$TESTS_DIR/.." 2>&1)"
t_contains "UFW reload 调用 ufw reload" "$_FW_UFW_BACKEND_LOG" "ufw reload"
t_not_contains "UFW reload/flush 不操作 iptables 链" "$_FW_UFW_BACKEND_LOG" "iptables"
rm -rf "$_FW_INACTIVE_TMP" "$_FW_CONNTRACK_TMP"

# apply 失败必须可返回，且不能再打印“已放行”。
_FW_CUSTOM_RESULT="$(bash -c '
    source "$1/lib/firewall.sh"
    xmg_require_root() { return 0; }
    xmg_firewall_is_ufw() { return 1; }
    xmg_fw_ipt_ensure_tools() { return 0; }
    xmg_fw_allow_add() { return 0; }
    xmg_fw_ipt_apply() { return 7; }
    if xmg_firewall_allow_custom_port 2222 tcp; then rc=0; else rc=$?; fi
    printf "returned:%s" "$rc"
' _ "$TESTS_DIR/.." 2>&1)"
t_contains "自定义端口应用失败传播返回码" "$_FW_CUSTOM_RESULT" "returned:1"
t_not_contains "应用失败不得显示已放行" "$_FW_CUSTOM_RESULT" "已放行"

# 回归：UFW 放行命令失败必须向调用方返回非零。
_FW_ALLOW_FAIL_RC=0
bash -c '
    source "'"$TESTS_DIR/../lib/firewall.sh"'"
    xmg_require_root() { return 0; }
    xmg_firewall_backend() { printf "ufw\n"; }
    xmg_firewall_is_ufw() { return 0; }
    xmg_cmd_exists() { return 0; }
    ufw() { return 17; }
    xmg_firewall_allow_custom_port 8443 tcp
' >/dev/null 2>&1 || _FW_ALLOW_FAIL_RC=$?
t_assert "UFW 放行失败通过非零返回给调用方" test "$_FW_ALLOW_FAIL_RC" -ne 0