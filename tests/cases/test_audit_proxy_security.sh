#!/usr/bin/env bash
# 审计回归：真实失败码、状态边界、WARP 敏感文件与临时进程。
# shellcheck shell=bash
XMG_TMP="$(mktemp -d)"
trap 'rm -rf -- "$XMG_TMP"' EXIT
export XMG_HOME="$XMG_TMP/xmg" XMG_LIB_DIR="$TESTS_DIR/../lib" XMG_TEST_MODE=1
export XMG_XRAY_STATE_DIR="$XMG_HOME/state" XMG_STATE_FILE="$XMG_HOME/state/state.env"
export XMG_WARP_DIR="$XMG_HOME/warp" XMG_WARP_ACCOUNT_FILE="$XMG_HOME/warp/account.json"
export XMG_WARP_ENV_FILE="$XMG_HOME/warp/warp.env" XMG_WARP_XRAY_OUTBOUND="$XMG_HOME/warp/out.json"
export XMG_ACME_DIR="$XMG_HOME/acme" XMG_ACME_CERT_FILE="$XMG_HOME/certs/cert.pem" XMG_ACME_KEY_FILE="$XMG_HOME/certs/key.pem"
source "$XMG_LIB_DIR/common.sh"
source "$XMG_LIB_DIR/state.sh"
source "$XMG_LIB_DIR/render.sh"
source "$XMG_LIB_DIR/proxy.sh"
source "$XMG_LIB_DIR/warp.sh"
xmg_state_init
printf '=bad\n' >> "$XMG_STATE_FILE"
_rc=0; xmg_state_load 2>"$XMG_TMP/state.err" || _rc=$?
t_equals 'state 拒绝空键并返回可诊断错误' "$_rc" 2
t_not_contains 'state 不触发关联数组下标异常' "$(cat "$XMG_TMP/state.err")" 'bad array subscript'
sed -i '/^=bad$/d' "$XMG_STATE_FILE"
xmg_state_load
xmg_state_stage XMG_BUFFER_SIZE 18446744073709551617
_rc=0; xmg_state_validate >/dev/null 2>&1 || _rc=$?
t_equals 'buffer 拒绝溢出值' "$_rc" 2
xmg_state_stage_clear
xmg_state_stage PROXY_SOCKS_ENABLED 1
xmg_state_stage PROXY_SOCKS_USER alice
xmg_state_stage PROXY_SOCKS_PASS password123
xmg_state_commit_draft
XMG_STATE=()
xmg_state_stage WARP_MODE routing
if declare -F _xmg_warp_load_state >/dev/null; then _xmg_warp_load_state; fi
t_equals 'WARP 独立入口加载磁盘已有入站' "$(xmg_state_get PROXY_SOCKS_ENABLED)" 1
t_equals 'WARP 加载保留调用方草稿' "$(xmg_state_get WARP_MODE)" routing
xmg_state_stage_clear
mkdir -p "$XMG_ACME_DIR" "$(dirname "$XMG_ACME_CERT_FILE")"
printf old-cert > "$XMG_ACME_CERT_FILE"; printf old-key > "$XMG_ACME_KEY_FILE"
cat > "$XMG_ACME_DIR/acme.sh" <<'ACME'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$ACME_LOG"
case " $* " in *' --issue '*) exit "${ACME_ISSUE_RC:-1}" ;; esac
while [ "$#" -gt 0 ]; do
    case "$1" in --fullchain-file|--key-file) printf new > "$2"; shift ;; esac
    shift
done
exit "${ACME_INSTALL_RC:-1}"
ACME
chmod +x "$XMG_ACME_DIR/acme.sh"
export ACME_LOG="$XMG_TMP/acme.log" ACME_ISSUE_RC=1 ACME_INSTALL_RC=1
export XMG_TEST_MODE=0 XMG_PROXY_TXN=1
xmg_proxy_acme_install() { return 0; }
ss() { return 0; }
_rc=0; xmg_proxy_acme_issue example.com >"$XMG_TMP/acme.out" 2>&1 || _rc=$?
t_equals 'ACME 签发失败返回 4' "$_rc" 4
t_equals 'ACME 失败保留原证书' "$(cat "$XMG_ACME_CERT_FILE")" old-cert
t_equals 'ACME 失败保留原私钥' "$(cat "$XMG_ACME_KEY_FILE")" old-key
t_contains 'ACME 隔离 home' "$(cat "$ACME_LOG")" '--home' '--config-home' '--cert-home'
export ACME_ISSUE_RC=0
_rc=0; xmg_proxy_acme_issue example.com >/dev/null 2>&1 || _rc=$?
t_equals 'ACME 安装失败返回 4' "$_rc" 4
t_equals 'ACME 安装部分失败不覆盖现网证书' "$(cat "$XMG_ACME_CERT_FILE")" old-cert
export ACME_INSTALL_RC=0
_rc=0; xmg_proxy_acme_issue example.com >/dev/null 2>&1 || _rc=$?
t_equals 'ACME 签发和安装均成功才返回成功' "$_rc" 0
t_equals 'ACME 发布新证书' "$(cat "$XMG_ACME_CERT_FILE")" new
export XMG_TEST_MODE=1
xmg_state_stage PROXY_SS2022_ENABLED 1
xmg_state_stage PROXY_SS2022_PORT 01080
xmg_state_stage PROXY_SS2022_PASSWORD AAAAAAAAAAAAAAAAAAAAAA==
_rc=0; xmg_state_validate >/dev/null 2>&1 || _rc=$?
t_equals 'SS2022 前导零端口与 SOCKS 发生冲突' "$_rc" 2
xmg_state_stage PROXY_SS2022_PORT 2080
xmg_state_stage PROXY_SS2022_PASSWORD AAAAAAAAAAAAAAAAAAAAAB==
_rc=0; xmg_state_validate >/dev/null 2>&1 || _rc=$?
t_equals 'SS2022 拒绝非规范 Base64 末位' "$_rc" 2
xmg_state_stage_clear
xmg_state_stage PROXY_REALITY_ENABLED 1
xmg_state_stage PROXY_REALITY_PORT 8443
xmg_state_stage PROXY_REALITY_UUID 7b7c6f87-2948-4232-ad4c-bc619443b98c
xmg_state_stage PROXY_REALITY_DEST example.com:443
xmg_state_stage PROXY_REALITY_SNI example.com
xmg_state_stage PROXY_REALITY_PRIVATE_KEY AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA-A
_rc=0; xmg_state_validate >/dev/null 2>&1 || _rc=$?
t_equals 'REALITY 接受 Xray 原生无补位 Base64URL 私钥' "$_rc" 0
xmg_state_stage PROXY_REALITY_PRIVATE_KEY AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA-B
_rc=0; xmg_state_validate >/dev/null 2>&1 || _rc=$?
t_equals 'REALITY 拒绝私钥的非规范 Base64URL 末位' "$_rc" 2
xmg_state_stage_clear
_xmg_warp_env_set WARP_ENABLED=1
_rc=0; _xmg_warp_env_set '=bad' >/dev/null 2>&1 || _rc=$?
t_equals 'warp.env 拒绝空键' "$_rc" 1
mkdir -p "$XMG_WARP_DIR"
printf '{"private_key":"test"}\n' > "$XMG_WARP_ACCOUNT_FILE"
cat > "$XMG_TMP/xray" <<'XRAY'
#!/usr/bin/env bash
case " $* " in *' -test '*) exit 0 ;; esac
exec sleep 30
XRAY
chmod +x "$XMG_TMP/xray"
xmg_xray_get_bin() { printf '%s\n' "$XMG_TMP/xray"; }
_warp_load_xray_lib() { return 0; }
xmg_warp_export_xray_outbound() { printf '{"tag":"warp-out","protocol":"freedom"}\n'; }
curl() { return 0; }
export XMG_TEST_MODE=0
_rc=0; _xmg_warp_start_ephemeral_socks >"$XMG_TMP/start.out" 2>&1 || _rc=$?
t_equals '临时 SOCKS 成功启动' "$_rc" 0
t_assert '临时 SOCKS PID 仍属于当前 shell' test -n "${_XMG_WARP_EPHEMERAL_PID:-}"
t_assert '临时 SOCKS URL 由变量返回' test -n "${_XMG_WARP_EPHEMERAL_URL:-}"
_ephdir="${_XMG_WARP_EPHEMERAL_DIR:-}"; _ephpid="${_XMG_WARP_EPHEMERAL_PID:-}"
_xmg_warp_stop_ephemeral_socks
t_assert '临时 SOCKS 私钥目录清理' test ! -e "$_ephdir"
if [ -n "$_ephpid" ] && kill -0 "$_ephpid" 2>/dev/null; then t_fail '临时 SOCKS 进程未清理'; else t_assert '临时 SOCKS 进程已清理' true; fi
