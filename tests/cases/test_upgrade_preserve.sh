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
