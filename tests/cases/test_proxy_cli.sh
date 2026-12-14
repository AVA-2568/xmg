#!/usr/bin/env bash
# proxy apply / status / disable / export
# shellcheck shell=bash

# --- 环境隔离 ---
# run.sh 在同一 shell 里顺序 source 多个用例；本用例会改一批环境变量，
# 退出时逐项恢复，避免污染后续用例（尤其是 XMG_TEST_MODE / 测试桩）。
_TP_HAS_ETC="${XMG_ETC_DIR+x}"
_TP_HAS_STATE_DIR="${XMG_XRAY_STATE_DIR+x}"
_TP_HAS_STATE_FILE="${XMG_STATE_FILE+x}"
_TP_HAS_LOG_DIR="${XMG_LOG_DIR+x}"
_TP_HAS_BACKUP_DIR="${XMG_BACKUP_DIR+x}"
_TP_HAS_XRAY_CONFIG="${XMG_XRAY_CONFIG+x}"
_TP_HAS_CFG_CMD="${XMG_XRAY_CONFIG_TESTCMD+x}"
_TP_HAS_RELOAD_CMD="${XMG_XRAY_RELOAD_TESTCMD+x}"
_TP_HAS_TEST_MODE="${XMG_TEST_MODE+x}"
_TP_HAS_NO_RELOAD="${XMG_PROXY_NO_RELOAD+x}"
_TP_SAVED_ETC="${XMG_ETC_DIR-}"
_TP_SAVED_STATE_DIR="${XMG_XRAY_STATE_DIR-}"
_TP_SAVED_STATE_FILE="${XMG_STATE_FILE-}"
_TP_SAVED_LOG_DIR="${XMG_LOG_DIR-}"
_TP_SAVED_BACKUP_DIR="${XMG_BACKUP_DIR-}"
_TP_SAVED_XRAY_CONFIG="${XMG_XRAY_CONFIG-}"
_TP_SAVED_CFG_CMD="${XMG_XRAY_CONFIG_TESTCMD-}"
_TP_SAVED_RELOAD_CMD="${XMG_XRAY_RELOAD_TESTCMD-}"
_TP_SAVED_TEST_MODE="${XMG_TEST_MODE-}"
_TP_SAVED_NO_RELOAD="${XMG_PROXY_NO_RELOAD-}"

XMG_TMP="$(mktemp -d)"
trap 'rm -rf "$XMG_TMP"' EXIT
export XMG_ETC_DIR="$XMG_TMP/etc"
# 三个路径变量必须显式齐备，否则会被上一个 source 过 state.sh 的用例污染。
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_LOG_DIR="$XMG_TMP/log"
export XMG_BACKUP_DIR="$XMG_TMP/backups"
export XMG_XRAY_CONFIG="$XMG_TMP/xray/config.json"
# 测试桩：把内核校验与 reload 分别替换为 true。
# 两个桩都只在 XMG_TEST_MODE=1 时生效（生产环境即使同名也不 eval 任意命令）。
export XMG_XRAY_CONFIG_TESTCMD="true"
export XMG_XRAY_RELOAD_TESTCMD="true"
export XMG_TEST_MODE=1
export XMG_PROXY_NO_RELOAD=1

CERT="$XMG_TMP/c.crt"; KEY="$XMG_TMP/k.key"
echo c > "$CERT"; echo k > "$KEY"
mkdir -p "$(dirname "$XMG_XRAY_CONFIG")" "$XMG_BACKUP_DIR"

# 注意实际相对层级：本文件在 tests/cases/，lib 在 xmg/lib，故是 ../lib
source "$TESTS_DIR/../lib/state.sh"
source "$TESTS_DIR/../lib/render.sh"
source "$TESTS_DIR/../lib/proxy.sh"
xmg_state_init

# ------------------------------------------------------------------
# apply：仅 SOCKS
# ------------------------------------------------------------------
xmg_proxy_apply --socks on --socks-port 1080 --socks-user alice \
                --socks-pass supersecret 2>/dev/null
t_equals "apply socks 应返回 0" "$?" "0"
t_assert "config.json 已生成" test -f "$XMG_XRAY_CONFIG"
t_contains "config 含 socks 入站" "$(cat "$XMG_XRAY_CONFIG")" '"tag": "inbound-socks"'
t_equals "state 已记录端口" "$(xmg_state_get PROXY_SOCKS_PORT)" "1080"

# ------------------------------------------------------------------
# 幂等：同一输入重复执行，config.json 内容不变
# ------------------------------------------------------------------
BEFORE="$(cat "$XMG_XRAY_CONFIG")"
SBEFORE="$(cat "$XMG_STATE_FILE")"
xmg_proxy_apply --socks on --socks-port 1080 --socks-user alice \
                --socks-pass supersecret 2>/dev/null
t_equals "重复 apply 应返回 0" "$?" "0"
t_equals "config 幂等不变" "$(cat "$XMG_XRAY_CONFIG")" "$BEFORE"
t_equals "state 幂等不变" "$(cat "$XMG_STATE_FILE")" "$SBEFORE"

# ------------------------------------------------------------------
# apply：追加 VLESS 实现共存
# ------------------------------------------------------------------
xmg_proxy_apply --vless on --vless-encryption client-encryption-pair --vless-decryption server-decryption-pair --vless-port 443 --vless-domain example.com \
                --vless-uuid uuid-abc --vless-mode auto \
                --vless-cert-source user \
                --vless-cert-file "$CERT" --vless-key-file "$KEY" 2>/dev/null
t_equals "apply vless 应返回 0" "$?" "0"
CFG="$(cat "$XMG_XRAY_CONFIG")"
t_contains "共存含 socks" "$CFG" '"tag": "inbound-socks"'
t_contains "共存含 vless" "$CFG" '"tag": "inbound-vless"'
# 旧 state.env 上 VLESS+TLS 缺少密钥对时，其他协议仍可更新；旧 VLESS 暂不输出，明确要求用户重新配置。
xmg_state_set PROXY_VLESS_ENCRYPTION ""
xmg_state_set PROXY_VLESS_DECRYPTION ""
_legacy_apply_out="$(xmg_proxy_apply --ss2022 on --ss2022-port 8388 --ss2022-password MDEyMzQ1Njc4OWFiY2RlZg== 2>&1)"
_legacy_apply_rc=$?
t_equals "旧 VLESS 未重配时其他协议 apply 仍成功" "$_legacy_apply_rc" "0"
t_contains "旧 VLESS apply 明确提示重新配置" "$_legacy_apply_out" "重新配置"
xmg_state_load
t_equals "旧 VLESS 升级时被明确停用等待重配" "$(xmg_state_get PROXY_VLESS_ENABLED)" "0"
t_equals "旧 VLESS 停用后磁盘保留本次新增的 SS 2022" "$(xmg_state_get PROXY_SS2022_ENABLED)" "1"
t_not_contains "旧 VLESS 缺少密钥对时 config 不含其入站" "$(cat "$XMG_XRAY_CONFIG")" '"tag": "inbound-vless"'
xmg_proxy_apply --vless on --vless-encryption client-encryption-pair --vless-decryption server-decryption-pair 2>/dev/null
t_equals "用户重新配置密钥对后 apply 成功" "$?" "0"
t_contains "重新配置后 VLESS 入站恢复" "$(cat "$XMG_XRAY_CONFIG")" '"tag": "inbound-vless"'


# NAT 端口映射：外部端口显式声明后用于客户端链接
xmg_proxy_apply --external-port 20000 2>/dev/null
t_equals "state 记录外部映射端口" "$(xmg_state_get PROXY_EXTERNAL_PORT)" "20000"
_EXT_LINK="$(MOCK_NET_NAT=1 xmg_proxy_vless_link 2>/dev/null || true)"
_EXT_DIRECT="$(printf '%s\n' "$_EXT_LINK" | grep 'XMG-VLESS-Direct' || true)"
t_contains "NAT 机型分享链接使用外部端口" "$_EXT_LINK" ":20000?"
t_contains "NAT 机型直连链接使用外部端口" "$_EXT_DIRECT" ":20000?"
t_not_contains "直连链接不再暴露内部 443" "$_EXT_DIRECT" ":443?"
# 恢复现场：外部端口是全局字段，不清理会污染后续链接用例
xmg_state_set PROXY_EXTERNAL_PORT ""

# ------------------------------------------------------------------
# 校验失败：返回 2 且绝不触碰现网（config 与 state 都不变）
# ------------------------------------------------------------------
GOOD="$(cat "$XMG_XRAY_CONFIG")"
SGOOD="$(cat "$XMG_STATE_FILE")"
xmg_proxy_apply --socks-pass short 2>/dev/null
t_equals "密码过短应返回 2" "$?" "2"
t_equals "校验失败后 config 不变" "$(cat "$XMG_XRAY_CONFIG")" "$GOOD"
t_equals "校验失败后 state 不变" "$(cat "$XMG_STATE_FILE")" "$SGOOD"

# ------------------------------------------------------------------
# 端口冲突：返回 2
# ------------------------------------------------------------------
xmg_proxy_apply --vless-port 1080 2>/dev/null
t_equals "端口冲突应返回 2" "$?" "2"

# ------------------------------------------------------------------
# NAT 外部端口：非法值必须在校验阶段拒绝，不得静默落盘
# ------------------------------------------------------------------
SGOOD_EXT="$(cat "$XMG_STATE_FILE")"
xmg_proxy_apply --external-port 70000 2>/dev/null
t_equals "外部端口 70000 应返回 2" "$?" "2"
xmg_proxy_apply --external-port abc 2>/dev/null
t_equals "非数字外部端口应返回 2" "$?" "2"
t_equals "非法外部端口不落盘" "$(cat "$XMG_STATE_FILE")" "$SGOOD_EXT"

# ------------------------------------------------------------------
# disable：只影响目标方案
# ------------------------------------------------------------------
xmg_proxy_disable vless 2>/dev/null
t_equals "disable vless 应返回 0" "$?" "0"
CFG2="$(cat "$XMG_XRAY_CONFIG")"
t_not_contains "vless 已移除" "$CFG2" '"tag": "inbound-vless"'
t_contains "socks 仍在" "$CFG2" '"tag": "inbound-socks"'

# ------------------------------------------------------------------
# status：文本输出
# ------------------------------------------------------------------
OUT="$(xmg_proxy_status 2>&1)"
t_contains "status 显示 socks" "$OUT" "SOCKS5"
t_contains "status 显示 vless" "$OUT" "VLESS"
t_contains "status 显示端口" "$OUT" "1080"
t_not_contains "status 不泄露密码" "$OUT" "supersecret"

# ------------------------------------------------------------------
# status --json
# ------------------------------------------------------------------
JOUT="$(xmg_proxy_status --json 2>/dev/null)"
t_contains "JSON 含 socks_enabled" "$JOUT" '"socks_enabled"'
t_contains "JSON 含 vless_enabled" "$JOUT" '"vless_enabled"'
t_contains "JSON 含 reality_enabled" "$JOUT" '"reality_enabled"'
t_contains "JSON 含 external_port" "$JOUT" '"external_port"'
t_contains "JSON 含 buffer_size" "$JOUT" '"buffer_size"'
t_not_contains "JSON 不含密码" "$JOUT" "supersecret"
t_contains "JSON 首字符为 {" "${JOUT:0:1}" "{"

# ------------------------------------------------------------------
# export
# ------------------------------------------------------------------
EOUT="$(xmg_proxy_export 2>/dev/null)"
t_contains "export 含 SOCKS 端口" "$EOUT" "PROXY_SOCKS_PORT=1080"

# ------------------------------------------------------------------
# 非法方案名
# ------------------------------------------------------------------
xmg_proxy_disable bogus 2>/dev/null
t_equals "非法方案名应返回 2" "$?" "2"

# ------------------------------------------------------------------
# acme 来源防损坏与证书文件不存在时的防御性处理
# ------------------------------------------------------------------
xmg_proxy_apply --vless on --vless-encryption client-encryption-pair --vless-decryption server-decryption-pair --vless-port 8443 --vless-domain acme.test \
                --vless-uuid acme-uuid-123 --vless-cert-source acme 2>/dev/null
t_equals "acme apply 应返回 0" "$?" "0"
CFG_ACME="$(cat "$XMG_XRAY_CONFIG")"
t_contains "acme 配置含 inbound-vless" "$CFG_ACME" '"tag": "inbound-vless"'
t_contains "acme 配置含 serverName" "$CFG_ACME" '"serverName": "acme.test"'
t_contains "acme 配置以 { 开头" "${CFG_ACME:0:1}" "{"
t_equals "state 记录来源为 acme" "$(xmg_state_get PROXY_VLESS_CERT_SOURCE)" "acme"
OUT_ACME="$(xmg_proxy_status 2>&1)"
t_contains "status 正确展示 acme 证书来源" "$OUT_ACME" "证书: acme"

# ------------------------------------------------------------------
# ------------------------------------------------------------------
# link：VLESS 分享链接生成测试（含 IPv6 方括号规范化）
# ------------------------------------------------------------------
xmg_state_set PROXY_VLESS_UUID "test-uuid-1111-2222"
xmg_state_set PROXY_VLESS_DOMAIN "example.com"
xmg_state_set PROXY_VLESS_PORT "443"
xmg_state_set PROXY_VLESS_ENABLED "1"
LINK_DOMAIN="$(xmg_proxy_vless_link 2>&1)"
t_contains "普通域名直连链接正确生成" "$LINK_DOMAIN" "vless://test-uuid-1111-2222@example.com:443"

xmg_state_set PROXY_VLESS_DOMAIN "2001:db8::1"
xmg_state_set PROXY_VLESS_PORT "8443"
LINK_IPV6="$(xmg_proxy_vless_link 2>&1)"
t_contains "IPv6 字面量地址直连自动包裹方括号" "$LINK_IPV6" "vless://test-uuid-1111-2222@[2001:db8::1]:8443"
t_contains "IPv6 字面量 sni 保持原始地址" "$LINK_IPV6" "sni=2001:db8::1"

# ------------------------------------------------------------------
# status --json：空值 / 非数字 / 前导零数字归一为合法十进制整数
# ------------------------------------------------------------------
_TP_SNAP_JSON="$XMG_TMP/state.before_json"
cp -f "$XMG_STATE_FILE" "$_TP_SNAP_JSON"

xmg_state_set PROXY_SOCKS_ENABLED ""
xmg_state_set PROXY_VLESS_ENABLED "bogus"
xmg_state_set PROXY_SOCKS_PORT "notaport"
xmg_state_set PROXY_VLESS_PORT ""
xmg_state_set XMG_BUFFER_SIZE "nan"
JBAD="$(xmg_proxy_status --json 2>/dev/null)"
t_contains "status --json 空/非数字 socks_enabled 归一为 0" "$JBAD" '"socks_enabled": 0,'
t_contains "status --json 空/非数字 socks_port 归一为 0" "$JBAD" '"socks_port": 0,'
t_contains "status --json 空/非数字 vless_enabled 归一为 0" "$JBAD" '"vless_enabled": 0,'
t_contains "status --json 空/非数字 vless_port 归一为 0" "$JBAD" '"vless_port": 0,'
t_contains "status --json 空/非数字 buffer_size 归一为 0" "$JBAD" '"buffer_size": 0,'
if command -v jq >/dev/null 2>&1; then
    printf '%s\n' "$JBAD" > "$XMG_TMP/jbad.json"
    t_assert "status --json 异常字段仍输出合法 JSON" jq -e . "$XMG_TMP/jbad.json"
fi

xmg_state_set PROXY_SOCKS_ENABLED "01"
xmg_state_set PROXY_VLESS_ENABLED "1"
xmg_state_set PROXY_SOCKS_PORT "0080"
xmg_state_set PROXY_VLESS_PORT "0443"
xmg_state_set XMG_BUFFER_SIZE "08"
JLEAD="$(xmg_proxy_status --json 2>/dev/null)"
t_contains "status --json 前导零 socks_enabled 归一为 1" "$JLEAD" '"socks_enabled": 1,'
t_contains "status --json 前导零 socks_port 归一为 80" "$JLEAD" '"socks_port": 80,'
t_contains "status --json 前导零 vless_port 归一为 443" "$JLEAD" '"vless_port": 443,'
t_contains "status --json 前导零 buffer_size 归一为 8" "$JLEAD" '"buffer_size": 8,'
if command -v jq >/dev/null 2>&1; then
    printf '%s\n' "$JLEAD" > "$XMG_TMP/jlead.json"
    t_assert "status --json 前导零字段仍输出合法 JSON" jq -e . "$XMG_TMP/jlead.json"
fi

cp -f "$_TP_SNAP_JSON" "$XMG_STATE_FILE"
xmg_state_load >/dev/null 2>&1 || true

# ------------------------------------------------------------------
# edit_vless：7/8 选项取消隔离与 _tmp_venc/_tmp_vdec 不泄漏
# ------------------------------------------------------------------
xmg_proxy_apply --vless on --vless-encryption orig-enc --vless-decryption orig-dec \
                --vless-port 8443 --vless-domain example.com \
                --vless-uuid test-uuid-1111-2222 --vless-cert-source user \
                --vless-cert-file "$CERT" --vless-key-file "$KEY" >/dev/null 2>&1
unset _tmp_venc _tmp_vdec
xmg_proxy_edit_vless <<< $'7\ntemp-enc\n7\nq\n8\ntemp-dec\n8\nq\nq\n' >/dev/null 2>&1
t_assert "edit_vless 取消后 _tmp_venc 不泄漏到外部作用域" test -z "${_tmp_venc+x}"
t_assert "edit_vless 取消后 _tmp_vdec 不泄漏到外部作用域" test -z "${_tmp_vdec+x}"
t_equals "edit_vless q 取消后保留原 encryption" "$(xmg_state_get PROXY_VLESS_ENCRYPTION)" "orig-enc"
t_equals "edit_vless q 取消后保留原 decryption" "$(xmg_state_get PROXY_VLESS_DECRYPTION)" "orig-dec"

_tmp_venc="stale-enc"
_tmp_vdec="stale-dec"
xmg_proxy_edit_vless <<< $'7\nq\n8\nq\ns\n' >/dev/null 2>&1
t_equals "edit_vless 取消 7 不读取外部残留 _tmp_venc" "$(xmg_state_get PROXY_VLESS_ENCRYPTION)" "orig-enc"
t_equals "edit_vless 取消 8 不读取外部残留 _tmp_vdec" "$(xmg_state_get PROXY_VLESS_DECRYPTION)" "orig-dec"

unset _tmp_venc _tmp_vdec
xmg_proxy_edit_vless <<< $'7\nupdated-enc\n7\nq\n8\nq\ns\n' >/dev/null 2>&1
t_equals "edit_vless 同轮先改后取消仍保留本轮新 encryption" "$(xmg_state_get PROXY_VLESS_ENCRYPTION)" "updated-enc"
t_equals "edit_vless 未改并取消 8 时保留原 decryption" "$(xmg_state_get PROXY_VLESS_DECRYPTION)" "orig-dec"
t_assert "edit_vless 保存后 _tmp_venc 不泄漏到外部作用域" test -z "${_tmp_venc+x}"
t_assert "edit_vless 保存后 _tmp_vdec 不泄漏到外部作用域" test -z "${_tmp_vdec+x}"

cp -f "$_TP_SNAP_JSON" "$XMG_STATE_FILE"
xmg_state_load >/dev/null 2>&1 || true

# ------------------------------------------------------------------
# xmg_proxy_acme_issue：未探测网络时自动调用 xmg_detect_network 并传递 --listen-v6
# ------------------------------------------------------------------
_TP_ACME_LOG="$XMG_TMP/acme_args.log"
: > "$_TP_ACME_LOG"
_TP_ACME_RC=0
(
    export XMG_ACME_DIR="$XMG_TMP/acme_home"
    export XMG_ACME_CERT_FILE="$XMG_TMP/acme_out/fullchain.crt"
    export XMG_ACME_KEY_FILE="$XMG_TMP/acme_out/priv.key"
    mkdir -p "$XMG_ACME_DIR" "$XMG_TMP/acme_out"
    cat > "$XMG_ACME_DIR/acme.sh" <<EOF_ACME
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$_TP_ACME_LOG"
while [ "\$#" -gt 0 ]; do
    case "\$1" in
        --fullchain-file) printf 'cert\n' > "\$2"; shift 2 ;;
        --key-file) printf 'key\n' > "\$2"; shift 2 ;;
        *) shift ;;
    esac
done
EOF_ACME
    chmod +x "$XMG_ACME_DIR/acme.sh"
    unset XMG_NET_IPV4 XMG_NET_IPV6 XMG_ACME_TESTCMD
    _xmg_proxy_http80_busy() { return 1; }
    xmg_proxy_acme_install() { return 0; }
    xmg_detect_network() { XMG_NET_IPV4=0; XMG_NET_IPV6=1; return 0; }
    XMG_PROXY_TXN=1 xmg_proxy_acme_issue "v6only.example.com" >/dev/null 2>&1
) || _TP_ACME_RC=$?
t_equals "xmg_proxy_acme_issue 自动探测纯 IPv6 后签发成功" "$_TP_ACME_RC" "0"
t_contains "xmg_proxy_acme_issue 自动探测纯 IPv6 后携带 --listen-v6" "$(cat "$_TP_ACME_LOG")" "--listen-v6"

# 恢复环境
# ------------------------------------------------------------------
XMG_ETC_DIR="$_TP_SAVED_ETC"
XMG_XRAY_STATE_DIR="$_TP_SAVED_STATE_DIR"
XMG_STATE_FILE="$_TP_SAVED_STATE_FILE"
XMG_LOG_DIR="$_TP_SAVED_LOG_DIR"
XMG_BACKUP_DIR="$_TP_SAVED_BACKUP_DIR"
XMG_XRAY_CONFIG="$_TP_SAVED_XRAY_CONFIG"
[ -n "$_TP_HAS_ETC" ] || unset XMG_ETC_DIR
[ -n "$_TP_HAS_STATE_DIR" ] || unset XMG_XRAY_STATE_DIR
[ -n "$_TP_HAS_STATE_FILE" ] || unset XMG_STATE_FILE
[ -n "$_TP_HAS_LOG_DIR" ] || unset XMG_LOG_DIR
[ -n "$_TP_HAS_BACKUP_DIR" ] || unset XMG_BACKUP_DIR
[ -n "$_TP_HAS_XRAY_CONFIG" ] || unset XMG_XRAY_CONFIG
if [ -n "$_TP_HAS_CFG_CMD" ]; then XMG_XRAY_CONFIG_TESTCMD="$_TP_SAVED_CFG_CMD"; else unset XMG_XRAY_CONFIG_TESTCMD; fi
if [ -n "$_TP_HAS_RELOAD_CMD" ]; then XMG_XRAY_RELOAD_TESTCMD="$_TP_SAVED_RELOAD_CMD"; else unset XMG_XRAY_RELOAD_TESTCMD; fi
if [ -n "$_TP_HAS_TEST_MODE" ]; then XMG_TEST_MODE="$_TP_SAVED_TEST_MODE"; else unset XMG_TEST_MODE; fi
if [ -n "$_TP_HAS_NO_RELOAD" ]; then XMG_PROXY_NO_RELOAD="$_TP_SAVED_NO_RELOAD"; else unset XMG_PROXY_NO_RELOAD; fi
unset _TP_HAS_ETC _TP_HAS_STATE_DIR _TP_HAS_STATE_FILE _TP_HAS_LOG_DIR
unset _TP_HAS_BACKUP_DIR _TP_HAS_XRAY_CONFIG _TP_HAS_CFG_CMD _TP_HAS_RELOAD_CMD
unset _TP_HAS_TEST_MODE _TP_HAS_NO_RELOAD
unset _TP_SAVED_ETC _TP_SAVED_STATE_DIR _TP_SAVED_STATE_FILE _TP_SAVED_LOG_DIR
unset _TP_SAVED_BACKUP_DIR _TP_SAVED_XRAY_CONFIG _TP_SAVED_CFG_CMD _TP_SAVED_RELOAD_CMD
unset _TP_SAVED_TEST_MODE _TP_SAVED_NO_RELOAD
# XMG_STATE 是 state.sh 的全局关联数组，本用例改过它；清空让下一个用例重新填充。
XMG_STATE=()
# 不 unset XMG_TMP：文件头 EXIT trap 会在退出时引用它（set -u 下会报错）。
unset BEFORE SBEFORE CFG GOOD SGOOD CFG2 OUT JOUT EOUT CERT KEY _TP_SNAP_JSON JBAD JLEAD _TP_ACME_LOG _TP_ACME_RC
