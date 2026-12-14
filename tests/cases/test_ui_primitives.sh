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

# 0. xmg_ui_has_interactive_tty: FORCE_TTY=1 返回 0，管道非 TTY 返回 1
_tty_rc=0
XMG_UI_FORCE_TTY=1 xmg_ui_has_interactive_tty || _tty_rc=$?
t_equals "XMG_UI_FORCE_TTY=1 时返回 0" "$_tty_rc" "0"

_nontty_rc=0
XMG_UI_FORCE_TTY=0 xmg_ui_has_interactive_tty </dev/null >/dev/null || _nontty_rc=$?
t_equals "非 TTY 管道返回 1" "$_nontty_rc" "1"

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

_dash="keep"
xmg_ui_prompt_input _dash "普通文本" "keep" 0 <<< $'-\n' 2>/dev/null
t_equals "allow_empty=0 输入 - 不清空而保留字面值" "$_dash" "-"

_kept="unchanged"
xmg_ui_prompt_input _kept "端口" "8443" <<< $'q\n' 2>/dev/null
t_equals "输入 q 取消返回 1" "$?" "1"
t_equals "输入 q 取消不修改目标变量" "$_kept" "unchanged"

_eof="unchanged_eof"
xmg_ui_prompt_input _eof "端口" "8443" </dev/null 2>/dev/null
t_equals "EOF 取消返回 1" "$?" "1"
t_equals "EOF 取消不修改目标变量" "$_eof" "unchanged_eof"

ans="orig_ans"
xmg_ui_prompt_input ans "动态作用域变量名测试" "8443" <<< $'9999\n' 2>/dev/null
t_equals "变量名为 ans 时不发生作用域遮蔽" "$ans" "9999"

# 2. xmg_ui_prompt_secret: 已有密码留空保持、新密码写入、q/Q/EOF 取消返回 1 且不改原值
_sec="old_secret_123"
xmg_ui_prompt_secret _sec "密码" 1 <<< $'\n' 2>/dev/null
t_equals "已有密码留空保留原值返回 0" "$?" "0"
t_equals "已有密码留空返回空串供调用方识别保留" "$_sec" ""

_sec2="old_secret_123"
xmg_ui_prompt_secret _sec2 "密码" 1 <<< $'Q\n' 2>/dev/null
t_equals "密码输入 Q 返回 1" "$?" "1"
t_equals "密码输入 Q 不修改原值" "$_sec2" "old_secret_123"

_sec3="old_secret_123"
xmg_ui_prompt_secret _sec3 "密码" 1 </dev/null 2>/dev/null
t_equals "密码遇到 EOF 返回 1" "$?" "1"
t_equals "密码遇到 EOF 不修改原值" "$_sec3" "old_secret_123"

_sec4=""
xmg_ui_prompt_secret _sec4 "新密码" 0 <<< $'new_pass_888\n' 2>/dev/null
t_equals "新密码输入正常写入" "$_sec4" "new_pass_888"

# 3. xmg_ui_confirm: Y 默认空回车返回 0，N 默认空回车返回 1，EOF 返回 1
xmg_ui_confirm "继续?" Y <<< $'\n' 2>/dev/null
t_equals "默认 Y 空回车返回 0" "$?" "0"
_rc_yn=0
xmg_ui_confirm "继续?" Y <<< $'n\n' 2>/dev/null || _rc_yn=$?
t_equals "默认 Y 输入 n 返回 1" "$_rc_yn" "1"
_rc_yeof=0
xmg_ui_confirm "继续?" Y </dev/null 2>/dev/null || _rc_yeof=$?
t_equals "默认 Y 遇到 EOF 返回 1" "$_rc_yeof" "1"
_rc_n=0
xmg_ui_confirm "继续?" N <<< $'\n' 2>/dev/null || _rc_n=$?
t_equals "默认 N 空回车返回 1" "$_rc_n" "1"
xmg_ui_confirm "继续?" N <<< $'y\n' 2>/dev/null
t_equals "默认 N 输入 y 返回 0" "$?" "0"

# 4. xmg_ui_banner 输出标题与副标题
_b="$(XMG_NO_CLEAR=1 xmg_ui_banner "测试标题" "副标题")"
t_contains "banner 包含标题" "$_b" "测试标题"
t_contains "banner 包含副标题" "$_b" "副标题"
_b_nosub="$(XMG_NO_CLEAR=1 xmg_ui_banner "仅标题")"
t_contains "无副标题 banner 包含标题" "$_b_nosub" "仅标题"

# 5. 防火墙只读探测与多端口缺口检测（mock ufw）
cat > "$_TUI_TMP/ufw" <<'MOCK'
#!/usr/bin/env bash
if [ "$1" = "status" ]; then
    echo "Status: active"
    echo "22/tcp ALLOW Anywhere"
    echo "443/tcp ALLOW Anywhere"
    echo "4430/tcp ALLOW Anywhere"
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
t_not_contains "已放行的 443/tcp 不在缺口中" $'\n'"$_miss"$'\n' $'\n'"443/tcp"$'\n'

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

# 6. iptables 后端只读探测与缺口检测
export XMG_FW_BACKEND=iptables
rm -f "$XMG_FW_ENABLED_FILE" "$XMG_FW_ALLOW_FILE"
cat > "$_TUI_TMP/iptables" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
chmod +x "$_TUI_TMP/iptables"

_ipt_off_rc=0
xmg_firewall_is_active || _ipt_off_rc=$?
t_equals "iptables 未启用时返回 1" "$_ipt_off_rc" "1"
t_equals "iptables 未启用时无缺口输出" "$(xmg_firewall_missing_proxy_ports)" ""

# 通过 iptables INPUT 链检测到 XMG-IN
cat > "$_TUI_TMP/iptables" <<'MOCK'
#!/usr/bin/env bash
if [ "$1" = "-S" ] && [ "$2" = "INPUT" ]; then
    echo "-P INPUT ACCEPT"
    echo "-A INPUT -j XMG-IN"
elif [ "$1" = "-S" ] && [ "$2" = "XMG-IN" ]; then
    echo "-N XMG-IN"
    echo "-A XMG-IN -p tcp -m tcp --dport 443 -j RETURN"
    echo "-A XMG-IN -p tcp -m tcp --dport 1080 -j RETURN"
fi
MOCK
chmod +x "$_TUI_TMP/iptables"
printf '22/tcp\n443/tcp\n' > "$XMG_FW_ALLOW_FILE"

t_assert "iptables INPUT 挂载 XMG-IN 时 xmg_firewall_is_active 返回 0" xmg_firewall_is_active
_ipt_miss="$(xmg_firewall_missing_proxy_ports)"
t_contains "iptables 缺口检测识别未放行的 8443/tcp" "$_ipt_miss" "8443/tcp"
t_contains "iptables 缺口检测识别未放行的 1080/udp" "$_ipt_miss" "1080/udp"
t_not_contains "iptables allow.list 已放行的 443/tcp 不在缺口中" $'\n'"$_ipt_miss"$'\n' $'\n'"443/tcp"$'\n'
t_not_contains "iptables 链中已放行的 1080/tcp 不在缺口中" $'\n'"$_ipt_miss"$'\n' $'\n'"1080/tcp"$'\n'

export PATH="$_OLD_PATH"

# --- 7. 回归：普通文本输入裁剪首尾空白但保留内部空格 ---
_space_input="unchanged"
xmg_ui_prompt_input _space_input "首尾空白" "" <<< $' \t1  \t\n' 2>/dev/null
t_equals "菜单输入裁剪首尾空格和制表符" "$_space_input" "1"
