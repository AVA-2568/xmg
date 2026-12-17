#!/usr/bin/env bash
# 升级链路零断连回归测试：
# 1) 已启用 REALITY 且 shortId 为空时，无参 proxy apply 不擅自生成随机 shortId 踢断现有客户端
# 2) xmg_xray_patch_systemd_unit 透传显式配置路径参数
# 3) WARP_ENABLED=1 但 WARP_PRIVATE_KEY 缺失时，render 自动从 account.json 回补或安全降级
# 4) state.env 中无活跃托管入站时，update/install 不覆写现网 config.json
# shellcheck shell=bash

_TUP_TMP="$(mktemp -d)"
trap 'rm -rf "$_TUP_TMP"' EXIT

export XMG_HOME="$_TUP_TMP/opt_xmg"
export XMG_LIB_DIR="$TESTS_DIR/../lib"
export XMG_ETC_DIR="$_TUP_TMP/etc"
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_LOG_DIR="$_TUP_TMP/log"
export XMG_BACKUP_DIR="$_TUP_TMP/backups"
export XMG_XRAY_CONFIG="$_TUP_TMP/xray/config.json"
export XMG_XRAY_BIN="$_TUP_TMP/fake-xray"
export XMG_WARP_DIR="$_TUP_TMP/warp"
export XMG_WARP_ACCOUNT_FILE="$XMG_WARP_DIR/account.json"
export XMG_SYSTEMD_DIR="$_TUP_TMP/systemd"
export XMG_NET_IPV4=1
export XMG_NET_IPV6=0

export XMG_TEST_MODE=1
export XMG_XRAY_CONFIG_TESTCMD="true"
export XMG_XRAY_RELOAD_TESTCMD="true"
export XMG_PROXY_NO_RELOAD=1

mkdir -p "$_TUP_TMP/xray" "$XMG_XRAY_STATE_DIR" "$XMG_LOG_DIR" "$XMG_BACKUP_DIR" "$XMG_WARP_DIR" "$XMG_SYSTEMD_DIR"

cat > "$XMG_XRAY_BIN" <<'FAKE'
#!/usr/bin/env bash
case "${1:-}" in
    uuid) echo "11111111-2222-4333-8444-555555555555" ;;
    x25519)
        echo "Private key: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
        echo "Public key: BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB="
        ;;
    run) exit 0 ;;
    *) exit 0 ;;
esac
FAKE
chmod +x "$XMG_XRAY_BIN"

source "$XMG_LIB_DIR/common.sh"
source "$XMG_LIB_DIR/os.sh"
source "$XMG_LIB_DIR/detect.sh"
source "$XMG_LIB_DIR/state.sh"
source "$XMG_LIB_DIR/render.sh"
source "$XMG_LIB_DIR/xray.sh"
source "$XMG_LIB_DIR/proxy.sh"

# 1. 已启用 REALITY 且 shortId 为空（老节点合法配置）时，升级触发无参 proxy apply 不得随机改写 shortId
xmg_state_init >/dev/null 2>&1
cat > "$XMG_STATE_FILE" <<'EOF'
PROXY_SOCKS_ENABLED=0
PROXY_VLESS_ENABLED=0
PROXY_REALITY_ENABLED=1
PROXY_REALITY_PORT=8443
PROXY_REALITY_LISTEN=0.0.0.0
PROXY_REALITY_UUID=11111111-2222-4333-8444-555555555555
PROXY_REALITY_PATH=/xhttp
PROXY_REALITY_MODE=auto
PROXY_REALITY_DEST=ftp.jaist.ac.jp:443
PROXY_REALITY_SNI=ftp.jaist.ac.jp
PROXY_REALITY_PRIVATE_KEY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
PROXY_REALITY_PUBLIC_KEY=BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=
PROXY_REALITY_SHORT_ID=
XMG_BUFFER_SIZE=4
XMG_BACKUP_KEEP=5
WARP_ENABLED=0
EOF
xmg_state_load >/dev/null 2>&1
xmg_proxy_apply >/dev/null 2>&1
t_equals "升级无参 proxy apply 保持老节点空 shortId 不变" "$(xmg_state_get PROXY_REALITY_SHORT_ID)" ""
t_equals "升级无参 proxy apply 保持老节点 SNI 不变" "$(xmg_state_get PROXY_REALITY_SNI)" "ftp.jaist.ac.jp"
t_contains "渲染后的 config.json 保留空 shortIds" "$(cat "$XMG_XRAY_CONFIG")" '""'
t_contains "升级重渲染 REALITY 切为 RAW" "$(cat "$XMG_XRAY_CONFIG")" '"network": "raw"'
t_contains "升级重渲染 REALITY 启用 Vision" "$(cat "$XMG_XRAY_CONFIG")" '"flow": "xtls-rprx-vision"'
t_not_contains "升级重渲染 REALITY 不含 xhttpSettings" "$(cat "$XMG_XRAY_CONFIG")" '"xhttpSettings"'

# 2. 首次新开 REALITY（从 0 -> 1）未传 shortId 时仍自动生成随机 shortId
xmg_state_set PROXY_REALITY_ENABLED 0 >/dev/null 2>&1
xmg_proxy_apply --reality on >/dev/null 2>&1
_new_sid="$(xmg_state_get PROXY_REALITY_SHORT_ID "")"
t_assert "首次启用 REALITY 自动生成非空 shortId" test -n "$_new_sid"

# 3. xmg_xray_patch_systemd_unit 透传自定义配置路径
touch "$XMG_SYSTEMD_DIR/xray.service"
XMG_INIT_SYSTEM="systemd" _xmg_xray_patch_systemd_unit_impl "/custom/xray/my.json" >/dev/null 2>&1 || true
t_contains "drop-in 使用显式传入的配置路径" "$(cat "$XMG_SYSTEMD_DIR/xray.service.d/20-xmg.conf" 2>/dev/null || true)" "ExecStart="
t_contains "drop-in 写入 /custom/xray/my.json" "$(cat "$XMG_SYSTEMD_DIR/xray.service.d/20-xmg.conf" 2>/dev/null || true)" "/custom/xray/my.json"

# 4. WARP_ENABLED=1 但 state.env 缺失 WARP_PRIVATE_KEY 时自动从 account.json 回补，不渲染空 secretKey
cat > "$XMG_WARP_ACCOUNT_FILE" <<'JSON'
{"private_key":"RECOVERED_WARP_KEY_12345678901234567890123=","endpoint":"162.159.192.1:2408"}
JSON
XMG_STATE[WARP_ENABLED]=1
XMG_STATE[WARP_MODE]="global"
XMG_STATE[WARP_PRIVATE_KEY]=""
XMG_STATE[WARP_IPV4]="172.16.0.2"
XMG_STATE[WARP_IPV6]=""
_rendered_rec="$(xmg_render_config 0 0)"
t_contains "WARP 私钥缺失时自动从 account.json 回补" "$_rendered_rec" "RECOVERED_WARP_KEY_12345678901234567890123="

# 4b. 若 account.json 也不存在，安全降级关闭 warp-out，绝不输出空 secretKey
rm -f "$XMG_WARP_ACCOUNT_FILE"
_rendered_deg="$(xmg_render_config 0 0)"
t_not_contains "无可用 WARP 私钥时不渲染空 secretKey" "$_rendered_deg" '"secretKey": ""'
t_not_contains "无可用 WARP 私钥时安全降级不注入 warp-out" "$_rendered_deg" '"tag": "warp-out"'

# 5. lib/update.sh 与 install.sh 均包含空入站保护（state.env 全 0 时不跑 proxy apply 清空现网 config.json）
t_contains "update.sh 检查托管入站开关再决定是否重渲染" "$(cat "$XMG_LIB_DIR/update.sh")" "_has_managed_inbound"
t_contains "install.sh 检查托管入站开关再决定是否重渲染" "$(cat "$TESTS_DIR/../install.sh")" "has_managed_inbound"

# 6. VLESS+TLS 有效密钥对（含末尾 = 填充）允许升级同步与重启；legacy (none/空/相同) 仍阻断
_tup_vless_dir="$_TUP_TMP/vless_upgrade"
mkdir -p "$_tup_vless_dir/bin" "$_tup_vless_dir/etc/xray" "$_tup_vless_dir/warp" "$_tup_vless_dir/xray"
_tup_fake_xmg="$_tup_vless_dir/bin/xmg"
_tup_call_log="$_tup_vless_dir/xmg_calls.log"
cat > "$_tup_fake_xmg" <<'FAKE_XMG'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${_TUP_CALL_LOG:?}"
exit 0
FAKE_XMG
chmod +x "$_tup_fake_xmg"

# 6a. 有效且不同、含末尾 = 的 encryption/decryption 应放行 proxy apply 与 xray restart
cat > "$_tup_vless_dir/etc/xray/state.env" <<'EOF'
PROXY_VLESS_ENABLED=1
PROXY_VLESS_ENCRYPTION=mlkem768x25519plus.native.0rtt.ENCKEYBASE64=
PROXY_VLESS_DECRYPTION=mlkem768x25519plus.native.0rtt.DECKEYBASE64=
WARP_ENABLED=0
EOF
: > "$_tup_call_log"
_tup_upd_valid_out="$(
    export XMG_HOME="$_tup_vless_dir" XMG_BIN="$_tup_fake_xmg" XMG_ETC_DIR="$_tup_vless_dir/etc"
    export XMG_STATE_FILE="$_tup_vless_dir/etc/xray/state.env" XMG_WARP_ENV_FILE="$_tup_vless_dir/warp/warp.env"
    export XMG_XRAY_CONFIG="$_tup_vless_dir/xray/config.json" _TUP_CALL_LOG="$_tup_call_log"
    source "$XMG_LIB_DIR/update.sh"
    xmg_require_root() { return 0; }
    xmg_update_pull() { return 0; }
    xmg_update_run main 1 1 2>&1
)"
_tup_upd_valid_rc=$?
t_equals "VLESS 有效密钥对升级同步返回 0" "$_tup_upd_valid_rc" "0"
t_contains "VLESS 有效密钥对升级触发 proxy apply" "$(cat "$_tup_call_log")" "proxy apply"
t_contains "VLESS 有效密钥对升级触发 xray restart" "$(cat "$_tup_call_log")" "xray restart"
t_not_contains "VLESS 有效密钥对升级不报旧节点阻断警告" "$_tup_upd_valid_out" "检测到缺少有效密钥的旧 VLESS+TLS 节点"

# 6b. 仅末尾 = 不同的键值不得因 IFS='=' 截断而误判为相同
cat > "$_tup_vless_dir/etc/xray/state.env" <<'EOF'
PROXY_VLESS_ENABLED=1
PROXY_VLESS_ENCRYPTION=mlkem768x25519plus.native.0rtt.PADKEY=
PROXY_VLESS_DECRYPTION=mlkem768x25519plus.native.0rtt.PADKEY
WARP_ENABLED=0
EOF
: > "$_tup_call_log"
(
    export XMG_TEST_MODE=0 XMG_HOME="$_tup_vless_dir" XMG_BIN="$_tup_fake_xmg" XMG_ETC_DIR="$_tup_vless_dir/etc"
    export XMG_XRAY_CONFIG="$_tup_vless_dir/xray/config.json" _TUP_CALL_LOG="$_tup_call_log"
    source "$TESTS_DIR/../install.sh"
    auto_refresh_on_upgrade >/dev/null 2>&1
)
t_contains "install.sh 保留末尾 = 且允许有效密钥对执行 proxy apply" "$(cat "$_tup_call_log")" "proxy apply"
t_contains "install.sh 保留末尾 = 且允许有效密钥对执行 xray restart" "$(cat "$_tup_call_log")" "xray restart"

# 6c. legacy VLESS (none / 空 / 相同) 必须仍被阻断，不触发 proxy apply 或 xray restart
for _tup_case_desc in "decryption=none" "decryption_empty" "identical_keys"; do
    case "$_tup_case_desc" in
        decryption=none)
            printf 'PROXY_VLESS_ENABLED=1\nPROXY_VLESS_ENCRYPTION=none\nPROXY_VLESS_DECRYPTION=none\n' > "$_tup_vless_dir/etc/xray/state.env"
            ;;
        decryption_empty)
            printf 'PROXY_VLESS_ENABLED=1\nPROXY_VLESS_ENCRYPTION=mlkem_enc=\nPROXY_VLESS_DECRYPTION=\n' > "$_tup_vless_dir/etc/xray/state.env"
            ;;
        identical_keys)
            printf 'PROXY_VLESS_ENABLED=1\nPROXY_VLESS_ENCRYPTION=same_key=\nPROXY_VLESS_DECRYPTION=same_key=\n' > "$_tup_vless_dir/etc/xray/state.env"
            ;;
    esac
    : > "$_tup_call_log"
    _tup_blk_out="$(
        export XMG_HOME="$_tup_vless_dir" XMG_BIN="$_tup_fake_xmg" XMG_ETC_DIR="$_tup_vless_dir/etc"
        export XMG_STATE_FILE="$_tup_vless_dir/etc/xray/state.env" XMG_WARP_ENV_FILE="$_tup_vless_dir/warp/warp.env"
        export XMG_XRAY_CONFIG="$_tup_vless_dir/xray/config.json" _TUP_CALL_LOG="$_tup_call_log"
        source "$XMG_LIB_DIR/update.sh"
        xmg_require_root() { return 0; }
        xmg_update_pull() { return 0; }
        xmg_update_run main 1 1 2>&1
    )"
    t_equals "update.sh 阻断旧 VLESS 场景 ($_tup_case_desc) 不调用 proxy/xray" "$(cat "$_tup_call_log")" ""
    t_contains "update.sh 阻断旧 VLESS 场景 ($_tup_case_desc) 输出提示" "$_tup_blk_out" "VLESS+TLS"

    : > "$_tup_call_log"
    _tup_inst_blk_out="$(
        export XMG_TEST_MODE=0 XMG_HOME="$_tup_vless_dir" XMG_BIN="$_tup_fake_xmg" XMG_ETC_DIR="$_tup_vless_dir/etc"
        export XMG_XRAY_CONFIG="$_tup_vless_dir/xray/config.json" _TUP_CALL_LOG="$_tup_call_log"
        source "$TESTS_DIR/../install.sh"
        auto_refresh_on_upgrade 2>&1
    )"
    t_equals "install.sh 阻断旧 VLESS 场景 ($_tup_case_desc) 不调用 proxy/xray" "$(cat "$_tup_call_log")" ""
    t_contains "install.sh 阻断旧 VLESS 场景 ($_tup_case_desc) 输出提示" "$_tup_inst_blk_out" "VLESS+TLS"
done
unset _tup_vless_dir _tup_fake_xmg _tup_call_log _tup_upd_valid_out _tup_upd_valid_rc _tup_case_desc _tup_blk_out _tup_inst_blk_out
