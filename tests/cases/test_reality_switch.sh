#!/usr/bin/env bash
# REALITY 域名测速、验真、SNI-Dest 同步与 reality-sni CLI 测试
# shellcheck shell=bash

_TRS_SRC="$TESTS_DIR/.."
_TRS_MAIN="$_TRS_SRC/xmg"

_TRS_TMP="$(mktemp -d)"
trap 'rm -rf "$_TRS_TMP"' EXIT

export XMG_HOME="$_TRS_TMP/opt_xmg"
export XMG_LIB_DIR="$_TRS_SRC/lib"
export XMG_ETC_DIR="$_TRS_TMP/etc"
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_LOG_DIR="$_TRS_TMP/log"
export XMG_BACKUP_DIR="$_TRS_TMP/backups"
export XMG_XRAY_CONFIG="$_TRS_TMP/xray/config.json"
export XMG_XRAY_BIN="$_TRS_TMP/fake-xray"
export XMG_NET_IPV4=1
export XMG_NET_IPV6=0
export XMG_PUBLIC_HOST="203.0.113.9"

export XMG_TEST_MODE=1
export XMG_XRAY_CONFIG_TESTCMD="true"
export XMG_XRAY_RELOAD_TESTCMD="true"
export XMG_PROXY_NO_RELOAD=1

mkdir -p "$_TRS_TMP/xray" "$XMG_XRAY_STATE_DIR" "$XMG_LOG_DIR" "$XMG_BACKUP_DIR"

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

# shellcheck source=/dev/null
source "$XMG_LIB_DIR/common.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/os.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/detect.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/state.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/render.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/xray.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/proxy.sh"

# ==================================================================
# 1. SNI-Dest 同步修复与自定义 dest 保留
# ==================================================================
xmg_state_init >/dev/null 2>&1
xmg_proxy_apply --vless off --socks off --reality on --reality-sni ftp.jaist.ac.jp >/dev/null 2>&1
t_equals "初始设置 ftp.jaist.ac.jp 时 dest 同步" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.jaist.ac.jp:443"

xmg_proxy_apply --reality on --reality-sni ftp.riken.jp >/dev/null 2>&1
t_equals "从 ftp.jaist.ac.jp 切换 ftp.riken.jp 未传 dest 时同步更新" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.riken.jp:443"

xmg_proxy_apply --reality on --reality-sni ftp.riken.jp --reality-dest custom.backend.local:8443 >/dev/null 2>&1
t_equals "显式设置自定义 dest 落盘" "$(xmg_state_get PROXY_REALITY_DEST)" "custom.backend.local:8443"

_trs_keep_rc=0
xmg_proxy_apply --reality on --reality-sni ftp.tsukuba.wide.ad.jp > "$_TRS_TMP/keep_dest.out" 2>&1 || _trs_keep_rc=$?
_trs_keep_out="$(cat "$_TRS_TMP/keep_dest.out")"
t_equals "保留自定义 dest apply 返回 0" "$_trs_keep_rc" "0"
t_equals "保留自定义 dest 不被新 SNI 覆盖" "$(xmg_state_get PROXY_REALITY_DEST)" "custom.backend.local:8443"
t_contains "保留自定义 dest 时输出明确提示" "$_trs_keep_out" "custom.backend.local:8443"

xmg_proxy_apply --reality on --reality-sni ftp.tsukuba.wide.ad.jp --reality-dest ftp.tsukuba.wide.ad.jp:443 >/dev/null 2>&1
xmg_proxy_apply --reality on --reality-sni "ftp.riken.jp, ftp.jaist.ac.jp" >/dev/null 2>&1
t_equals "多 SNI 同步 dest 到首个主域名" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.riken.jp:443"

xmg_state_set PROXY_REALITY_DEST "" >/dev/null 2>&1
xmg_proxy_apply --reality on --reality-sni ftp.jaist.ac.jp >/dev/null 2>&1
t_equals "旧 dest 为空时同步为新 SNI:443" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.jaist.ac.jp:443"

# ==================================================================
# 2. --exclude 与 xmg_proxy_reality_auto_target 排除及跨区兜底
# ==================================================================
t_equals "auto_target 跳过排除域名 ftp.jaist.ac.jp" \
    "$(XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_auto_target "" "ftp.jaist.ac.jp")" \
    "ftp.riken.jp"

t_equals "auto_target 支持大小写与空白归一排除列表" \
    "$(XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_auto_target "" " FTP.JAIST.AC.JP , ftp.riken.jp ")" \
    "ftp.tsukuba.wide.ad.jp"

t_equals "JP 池全被排除时降级到 US 池首项" \
    "$(XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_auto_target "" "ftp.jaist.ac.jp,ftp.riken.jp,ftp.tsukuba.wide.ad.jp,mirrors.xtom.jp,mirrors.cat.net")" \
    "mirrors.ocf.berkeley.edu"

t_equals "US 池全被排除时跨区兜底到 JP 池" \
    "$(XMG_MOCK_VPS_COUNTRY=US xmg_proxy_reality_auto_target "" "mirrors.ocf.berkeley.edu,mirrors.xtom.com,ftp.osuosl.org,mirrors.mit.edu,mirrors.rit.edu,mirror.math.princeton.edu")" \
    "ftp.jaist.ac.jp"

_trs_fb_pick="$(XMG_MOCK_VPS_COUNTRY=JP XMG_MOCK_REALITY_PROBE_POOL=$'ftp.jaist.ac.jp|0|0|JP|timeout\nftp.riken.jp|0|0|JP|timeout\nmirrors.ocf.berkeley.edu|0|0|US|timeout\nmirror.freedif.org|1|35|SG|ok' xmg_proxy_reality_auto_target "" "")"
t_equals "JP 与 US 探测全不可用时按剩余区池找到 SG 可用源" "$_trs_fb_pick" "mirror.freedif.org"

_trs_all_fail_warn=""
_trs_all_fail_pick="$(XMG_MOCK_VPS_COUNTRY=JP XMG_MOCK_REALITY_PROBE_POOL=fail xmg_proxy_reality_auto_target "" "ftp.jaist.ac.jp" 2>"$_TRS_TMP/auto_warn.log")"
_trs_all_fail_warn="$(cat "$_TRS_TMP/auto_warn.log")"
t_equals "全池探测失败时回落首个未被排除的静态兜底" "$_trs_all_fail_pick" "ftp.riken.jp"
t_assert "全池探测失败时打印告警" test -n "$_trs_all_fail_warn"

XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_apply --reality on --reality-sni auto --exclude ftp.jaist.ac.jp >/dev/null 2>&1
t_equals "proxy apply --exclude 跳过被排除源站" "$(xmg_state_get PROXY_REALITY_SNI)" "ftp.riken.jp"
t_equals "proxy apply --exclude 同步更新 dest" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.riken.jp:443"

# ==================================================================
# 3. xmg_proxy_reality_probe_pool、失败细分与 check_domain
# ==================================================================
_trs_pool_mock=$'ftp.jaist.ac.jp|0|0|JP|timeout\nftp.riken.jp|1|24|JP|ok\nftp.tsukuba.wide.ad.jp|0|0|JP|cdn'
_trs_pool_out="$(XMG_MOCK_REALITY_PROBE_POOL="$_trs_pool_mock" xmg_proxy_reality_probe_pool JP)"
t_contains "probe_pool 输出含 timeout 行" "$_trs_pool_out" "ftp.jaist.ac.jp|0|0|JP|timeout"
t_contains "probe_pool 输出含成功测速行" "$_trs_pool_out" "ftp.riken.jp|1|24|JP|ok"
t_contains "probe_pool 输出含 cdn 失败行" "$_trs_pool_out" "ftp.tsukuba.wide.ad.jp|0|0|JP|cdn"

_trs_stub_pool="$(
    _xmg_proxy_reality_probe_domain() {
        case "${1:-}" in
            ftp.riken.jp) printf '18|203.0.113.5\n'; return 0 ;;
            *) return 1 ;;
        esac
    }
    xmg_proxy_reality_probe_pool JP
)"
t_contains "测试模式桩 _xmg_proxy_reality_probe_domain 生效(失败)" "$_trs_stub_pool" "ftp.jaist.ac.jp|0|0|JP|timeout"
t_contains "测试模式桩 _xmg_proxy_reality_probe_domain 生效(成功)" "$_trs_stub_pool" "ftp.riken.jp|1|18|JP|ok"

_trs_conc_pool="$(
    export XMG_TEST_MODE=0
    _xmg_proxy_ip_country() {
        [ -n "${1:-}" ] && printf 'JP\n'
    }
    _xmg_proxy_reality_probe_domain() {
        case "${1:-}" in
            ftp.jaist.ac.jp) printf '15|203.0.113.10\n'; return 0 ;;
            ftp.riken.jp)    printf '22|203.0.113.11\n'; return 0 ;;
            *) return 1 ;;
        esac
    }
    _xmg_proxy_reality_probe_reason() {
        printf 'timeout\n'
    }
    xmg_proxy_reality_probe_pool JP
)"
t_contains "并发模式 probe_pool 收集成功项" "$_trs_conc_pool" "ftp.riken.jp|1|22|JP|ok"
t_contains "并发模式 probe_pool 收集失败项" "$_trs_conc_pool" "mirrors.cat.net|0|0|JP|timeout"

t_equals "_xmg_proxy_reality_probe_reason 识别 GFW 黑名单" \
    "$(_xmg_proxy_reality_probe_reason google.com)" \
    "gfw_blocked"

_trs_reason_cdn="$(
    export XMG_TEST_MODE=0
    curl() {
        printf 'HTTP/2 200\r\ncf-ray: 99999-NRT\r\nserver: cloudflare\r\n\r\n__XMG_META__:2|200|0.020|1.1.1.1\n'
    }
    _xmg_proxy_reality_probe_reason cdn.example.com
)"
t_equals "_xmg_proxy_reality_probe_reason 识别共享 CDN" "$_trs_reason_cdn" "cdn"

_trs_reason_redir="$(
    export XMG_TEST_MODE=0
    curl() {
        printf 'HTTP/2 301\r\nlocation: https://other.example.com/\r\n\r\n__XMG_META__:2|301|0.020|203.0.113.2\n'
    }
    _xmg_proxy_reality_probe_reason redir.example.com
)"
t_equals "_xmg_proxy_reality_probe_reason 识别 3xx 跳转" "$_trs_reason_redir" "redirect_or_http"

_trs_reason_notls="$(
    export XMG_TEST_MODE=0
    curl() {
        local _has_t13=0 _a=""
        for _a in "$@"; do
            [ "$_a" = "--tlsv1.3" ] && _has_t13=1
        done
        if [ "$_has_t13" -eq 1 ]; then
            return 35
        fi
        printf '200'
    }
    _xmg_proxy_reality_probe_reason oldtls.example.com
)"
t_equals "_xmg_proxy_reality_probe_reason 识别不支持 TLS1.3+H2" "$_trs_reason_notls" "no_tls13_h2"

_trs_reason_to="$(
    export XMG_TEST_MODE=0
    curl() { return 28; }
    _xmg_proxy_reality_probe_reason down.example.com
)"
t_equals "_xmg_proxy_reality_probe_reason 识别超时" "$_trs_reason_to" "timeout"

_trs_chk_gfw_rc=0
_trs_chk_gfw_out="$(xmg_proxy_reality_check_domain google.com 2>&1)" || _trs_chk_gfw_rc=$?
t_equals "check google.com 返回 1" "$_trs_chk_gfw_rc" "1"
t_contains "check google.com 提示被墙黑名单" "$_trs_chk_gfw_out" "黑名单"

_trs_chk_empty_rc=0
xmg_proxy_reality_check_domain "" >/dev/null 2>&1 || _trs_chk_empty_rc=$?
t_equals "check 空域名返回 1" "$_trs_chk_empty_rc" "1"

_trs_chk_badfmt_rc=0
xmg_proxy_reality_check_domain "https://bad..host/path" >/dev/null 2>&1 || _trs_chk_badfmt_rc=$?
t_equals "check 非法格式域名返回 1" "$_trs_chk_badfmt_rc" "1"

_trs_chk_ok_rc=0
_trs_chk_ok_out="$(xmg_proxy_reality_check_domain ftp.riken.jp 2>&1)" || _trs_chk_ok_rc=$?
t_equals "测试模式下合法域名 check 返回 0" "$_trs_chk_ok_rc" "0"
t_contains "check 合规输出包含域名" "$_trs_chk_ok_out" "ftp.riken.jp"

_trs_chk_mock_rc=0
XMG_MOCK_REALITY_CHECK_FAIL=1 xmg_proxy_reality_check_domain ftp.riken.jp >/dev/null 2>&1 || _trs_chk_mock_rc=$?
t_equals "XMG_MOCK_REALITY_CHECK_FAIL=1 时 check 返回 1" "$_trs_chk_mock_rc" "1"

# ==================================================================
# 4. xmg_proxy_reality_sni_cli 与 xmg proxy reality-sni CLI 契约
# ==================================================================
xmg_proxy_apply --vless off --socks off --reality off --reality-sni ftp.jaist.ac.jp --reality-dest ftp.jaist.ac.jp:443 >/dev/null 2>&1

_trs_dis_next_rc=0
xmg_proxy_reality_sni_cli next >/dev/null 2>&1 || _trs_dis_next_rc=$?
t_equals "未启用 REALITY 时 next 返回 2" "$_trs_dis_next_rc" "2"
t_equals "未启用时 next 不开启 REALITY" "$(xmg_state_get PROXY_REALITY_ENABLED)" "0"

_trs_dis_set_rc=0
xmg_proxy_reality_sni_cli set ftp.riken.jp >/dev/null 2>&1 || _trs_dis_set_rc=$?
t_equals "未启用 REALITY 时 set 返回 2" "$_trs_dis_set_rc" "2"
t_equals "未启用时 set 不开启 REALITY" "$(xmg_state_get PROXY_REALITY_ENABLED)" "0"

_trs_en_next_rc=0
XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_sni_cli next --enable > "$_TRS_TMP/en_next.out" 2>&1 || _trs_en_next_rc=$?
_trs_en_next_out="$(cat "$_TRS_TMP/en_next.out")"
t_equals "next --enable 成功启用并切换" "$_trs_en_next_rc" "0"
t_equals "next --enable 开启 REALITY" "$(xmg_state_get PROXY_REALITY_ENABLED)" "1"
t_equals "next --enable 排除当前 ftp.jaist.ac.jp 切至 ftp.riken.jp" "$(xmg_state_get PROXY_REALITY_SNI)" "ftp.riken.jp"
t_equals "next --enable 同步更新 dest" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.riken.jp:443"
t_contains "next --enable 打印 vless:// 链接" "$_trs_en_next_out" "vless://"

xmg_proxy_apply --reality off >/dev/null 2>&1
_trs_en_set_rc=0
xmg_proxy_reality_sni_cli set ftp.tsukuba.wide.ad.jp --enable >/dev/null 2>&1 || _trs_en_set_rc=$?
t_equals "set --enable 成功启用并设定新 SNI" "$_trs_en_set_rc" "0"
t_equals "set --enable 开启 REALITY" "$(xmg_state_get PROXY_REALITY_ENABLED)" "1"
t_equals "set --enable 写入目标 SNI" "$(xmg_state_get PROXY_REALITY_SNI)" "ftp.tsukuba.wide.ad.jp"

# 启用态下的 next 排除当前 ftp.jaist.ac.jp 切换到次优源并输出链接
xmg_proxy_apply --reality on --reality-sni ftp.jaist.ac.jp >/dev/null 2>&1
_trs_next_rc=0
XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_sni_cli next > "$_TRS_TMP/next.out" 2>&1 || _trs_next_rc=$?
_trs_next_out="$(cat "$_TRS_TMP/next.out")"
t_equals "启用态 next 返回 0" "$_trs_next_rc" "0"
t_equals "启用态 next 排除 ftp.jaist.ac.jp 切到 ftp.riken.jp" "$(xmg_state_get PROXY_REALITY_SNI)" "ftp.riken.jp"
t_equals "启用态 next 同步更新 dest" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.riken.jp:443"
t_contains "启用态 next 输出 vless:// 链接" "$_trs_next_out" "vless://"
t_contains "启用态 next 链接 sni 为新域名" "$_trs_next_out" "sni=ftp.riken.jp"

# 验真失败原子保护：不改 state.env 与 config.json
_trs_state_snap="$(cat "$XMG_STATE_FILE")"
_trs_cfg_snap="$(cat "$XMG_XRAY_CONFIG")"
_trs_bad_rc=0
XMG_MOCK_REALITY_CHECK_FAIL=1 xmg_proxy_reality_sni_cli set bad.example >/dev/null 2>&1 || _trs_bad_rc=$?
t_equals "check 失败时 set 返回 2" "$_trs_bad_rc" "2"
t_equals "check 失败时 state.env 原子不变" "$(cat "$XMG_STATE_FILE")" "$_trs_state_snap"
t_equals "check 失败时 config.json 原子不变" "$(cat "$XMG_XRAY_CONFIG")" "$_trs_cfg_snap"

_trs_gfw_set_rc=0
xmg_proxy_reality_sni_cli set google.com >/dev/null 2>&1 || _trs_gfw_set_rc=$?
t_equals "被墙域名 set 未加 --force 返回 2" "$_trs_gfw_set_rc" "2"
t_equals "被墙域名拒绝后 state.env 不变" "$(cat "$XMG_STATE_FILE")" "$_trs_state_snap"

_trs_force_rc=0
XMG_MOCK_REALITY_CHECK_FAIL=1 xmg_proxy_reality_sni_cli set bad.example --force > "$_TRS_TMP/force.out" 2>&1 || _trs_force_rc=$?
_trs_force_out="$(cat "$_TRS_TMP/force.out")"
t_equals "set --force 强制覆盖返回 0" "$_trs_force_rc" "0"
t_equals "set --force 写入 bad.example" "$(xmg_state_get PROXY_REALITY_SNI)" "bad.example"
t_equals "set --force 同步 dest" "$(xmg_state_get PROXY_REALITY_DEST)" "bad.example:443"
t_contains "set --force 输出风险提示" "$_trs_force_out" "风险"

_trs_auto_sg_rc=0
xmg_proxy_reality_sni_cli set auto --region SG >/dev/null 2>&1 || _trs_auto_sg_rc=$?
t_equals "set auto --region SG 返回 0" "$_trs_auto_sg_rc" "0"
t_equals "set auto --region SG 写入新加坡源站" "$(xmg_state_get PROXY_REALITY_SNI)" "mirror.freedif.org"
t_equals "set auto --region SG 同步 dest" "$(xmg_state_get PROXY_REALITY_DEST)" "mirror.freedif.org:443"

_trs_dest_rc=0
xmg_proxy_reality_sni_cli set ftp.riken.jp --dest custom.edge.local:8443 >/dev/null 2>&1 || _trs_dest_rc=$?
t_equals "set --dest 返回 0" "$_trs_dest_rc" "0"
t_equals "set --dest 写入自定义 dest" "$(xmg_state_get PROXY_REALITY_DEST)" "custom.edge.local:8443"

_trs_list_out="$(XMG_MOCK_REALITY_PROBE_POOL="$_trs_pool_mock" xmg_proxy_reality_sni_cli list --region JP 2>&1)"
_trs_list_rc=$?
t_equals "reality-sni list 返回 0" "$_trs_list_rc" "0"
t_contains "list 输出含当前域名标记" "$_trs_list_out" "[当前]"
t_contains "list 输出含测速延迟" "$_trs_list_out" "24"

# 参数校验边界返回 2
_trs_arg_err_rc=0
xmg_proxy_reality_sni_cli set >/dev/null 2>&1 || _trs_arg_err_rc=$?
t_equals "set 缺少域名参数返回 2" "$_trs_arg_err_rc" "2"
_trs_arg_chk_rc=0
xmg_proxy_reality_sni_cli check >/dev/null 2>&1 || _trs_arg_chk_rc=$?
t_equals "check 缺少域名参数返回 2" "$_trs_arg_chk_rc" "2"
_trs_arg_reg_rc=0
xmg_proxy_reality_sni_cli list --region >/dev/null 2>&1 || _trs_arg_reg_rc=$?
t_equals "list --region 缺参返回 2" "$_trs_arg_reg_rc" "2"

# CLI 顶层入口联调：bash xmg proxy reality-sni ...
_trs_cli_chk_rc=0
bash "$_TRS_MAIN" proxy reality-sni check google.com >/dev/null 2>&1 || _trs_cli_chk_rc=$?
t_equals "CLI: xmg proxy reality-sni check google.com 返回 1" "$_trs_cli_chk_rc" "1"

_trs_cli_ok_rc=0
bash "$_TRS_MAIN" proxy reality-sni check ftp.riken.jp >/dev/null 2>&1 || _trs_cli_ok_rc=$?
t_equals "CLI: xmg proxy reality-sni check ftp.riken.jp 返回 0" "$_trs_cli_ok_rc" "0"

_trs_cli_next_rc=0
_trs_cli_next_out="$(XMG_MOCK_VPS_COUNTRY=JP bash "$_TRS_MAIN" proxy reality-sni next 2>&1)" || _trs_cli_next_rc=$?
xmg_state_load >/dev/null 2>&1 || true
t_equals "CLI: xmg proxy reality-sni next 返回 0" "$_trs_cli_next_rc" "0"
t_contains "CLI: xmg proxy reality-sni next 打印 vless:// 链接" "$_trs_cli_next_out" "vless://"
t_equals "CLI: next 跳过当前 ftp.riken.jp 切回 ftp.jaist.ac.jp" "$(xmg_state_get PROXY_REALITY_SNI)" "ftp.jaist.ac.jp"
t_equals "CLI: next 保留先前显式自定义 dest" "$(xmg_state_get PROXY_REALITY_DEST)" "custom.edge.local:8443"

_trs_cli_bad_rc=0
bash "$_TRS_MAIN" proxy reality-sni bogus >/dev/null 2>&1 || _trs_cli_bad_rc=$?
t_equals "CLI: xmg proxy reality-sni bogus 返回 2" "$_trs_cli_bad_rc" "2"

t_contains "xmg help 包含 reality-sni 说明" "$(XMG_LIB_DIR="/nonexistent" bash "$_TRS_MAIN" help)" "reality-sni"

# ==================================================================
# 5. Task 8 加固：.cn/CN 国内域拦截、OpenSSL 3.2+/OCSP/ALPN、CDN ASN/CNAME、大流量与同国/三级选优
# ==================================================================

# 5.1 .cn 域名立即拦截（即使 XMG_TEST_MODE=1）
t_assert "_xmg_proxy_reality_is_cn_domain 拦截 .cn" _xmg_proxy_reality_is_cn_domain "example.cn"
t_assert "_xmg_proxy_reality_is_cn_domain 拦截 .com.cn" _xmg_proxy_reality_is_cn_domain "sub.example.com.cn"
_trs_cn_safe=0
_xmg_proxy_reality_is_cn_domain "ftp.riken.jp" || _trs_cn_safe=$?
t_equals "_xmg_proxy_reality_is_cn_domain 不误杀 .jp" "$_trs_cn_safe" "1"

_trs_cn_probe_rc=0
_xmg_proxy_reality_probe_domain "example.cn" >/dev/null 2>&1 || _trs_cn_probe_rc=$?
t_equals ".cn 域名在测试模式下也被 _xmg_proxy_reality_probe_domain 拒绝" "$_trs_cn_probe_rc" "1"
t_equals "_xmg_proxy_reality_probe_reason 判定 .cn 为 cn_domestic" \
    "$(_xmg_proxy_reality_probe_reason "example.cn")" \
    "cn_domestic"

_trs_cn_chk_rc=0
_trs_cn_chk_out="$(xmg_proxy_reality_check_domain "example.cn" 2>&1)" || _trs_cn_chk_rc=$?
t_equals "check example.cn 返回 1" "$_trs_cn_chk_rc" "1"
t_contains "check example.cn 报告 cn_domestic" "$_trs_cn_chk_out" "cn_domestic"

_trs_cn_snap="$(cat "$XMG_STATE_FILE")"
_trs_cn_set_rc=0
xmg_proxy_reality_sni_cli set example.cn >/dev/null 2>&1 || _trs_cn_set_rc=$?
t_equals "reality-sni set example.cn 返回 2" "$_trs_cn_set_rc" "2"
t_equals "reality-sni set example.cn 原子不修改 state.env" "$(cat "$XMG_STATE_FILE")" "$_trs_cn_snap"

# 5.2 CN 解析 IP 拦截 + _xmg_proxy_ip_meta（JSON 与 /country 兼容）
_trs_cn_ip_probe_rc=0
_trs_cn_ip_reason=""
_trs_cn_ip_chk_out=""
_trs_cn_ip_chk_rc=0
(
    export XMG_ALLOW_TEST_PROBE=1
    curl() {
        case "$*" in
            *ipinfo.io/*/json*)
                printf '{"ip":"202.108.22.5","country":"CN","org":"AS4808 China Unicom"}\n'
                ;;
            *)
                printf 'HTTP/2 200\r\nserver: nginx\r\n\r\n__XMG_META__:2|200|0.020|202.108.22.5\n'
                ;;
        esac
    }
    _xmg_proxy_reality_probe_domain "cnip.example.com" >/dev/null 2>&1
) || _trs_cn_ip_probe_rc=$?
t_equals "CN IP 目标被 _xmg_proxy_reality_probe_domain 拒绝" "$_trs_cn_ip_probe_rc" "1"

_trs_cn_ip_reason="$(
    export XMG_ALLOW_TEST_PROBE=1
    curl() {
        case "$*" in
            *ipinfo.io/*/json*)
                printf '{"ip":"202.108.22.5","country":"CN","org":"AS4808 China Unicom"}\n'
                ;;
            *)
                printf 'HTTP/2 200\r\nserver: nginx\r\n\r\n__XMG_META__:2|200|0.020|202.108.22.5\n'
                ;;
        esac
    }
    _xmg_proxy_reality_probe_reason "cnip.example.com"
)"
t_equals "CN IP 目标 probe_reason 为 cn_domestic" "$_trs_cn_ip_reason" "cn_domestic"

_trs_cn_ip_chk_out="$(
    export XMG_ALLOW_TEST_PROBE=1
    curl() {
        case "$*" in
            *ipinfo.io/*/json*)
                printf '{"ip":"202.108.22.5","country":"CN","org":"AS4808 China Unicom"}\n'
                ;;
            *)
                printf 'HTTP/2 200\r\nserver: nginx\r\n\r\n__XMG_META__:2|200|0.020|202.108.22.5\n'
                ;;
        esac
    }
    xmg_proxy_reality_check_domain "cnip.example.com" 2>&1
)" || _trs_cn_ip_chk_rc=$?
t_equals "CN IP 目标 check 返回 1" "$_trs_cn_ip_chk_rc" "1"
t_contains "CN IP 目标 check 报告 cn_domestic" "$_trs_cn_ip_chk_out" "cn_domestic"

_trs_ip_meta_fb="$(
    export XMG_ALLOW_TEST_PROBE=1
    curl() {
        case "$*" in
            *ipinfo.io/*/json*) return 1 ;;
            *ipinfo.io/*/country*) printf 'DE\n' ;;
        esac
    }
    _xmg_proxy_ip_country "198.51.100.42"
)"
t_equals "_xmg_proxy_ip_country 在 /json 失败时兼容回退 /country" "$_trs_ip_meta_fb" "DE"

# 5.3 OpenSSL 3.2+ 兼容（Negotiated TLS1.3 group: X25519 / X25519MLKEM768 + ALPN h2 + OCSP）与降级拒绝
_trs_ssl32_out="$(
    export XMG_ALLOW_TEST_PROBE=1
    curl() {
        case "$*" in
            *ipinfo.io/*/json*) printf '{"ip":"203.0.113.88","country":"JP","org":"AS2907 NII"}\n' ;;
            *) printf 'HTTP/2 200\r\nserver: nginx/1.26.0\r\n\r\n__XMG_META__:2|200|0.025|203.0.113.88\n' ;;
        esac
    }
    openssl() {
        printf '%s\n' "$*" >> "$_TRS_TMP/openssl-args.log"
        case "$*" in
            *-status*) ;;
            *) return 1 ;;
        esac
        cat <<'SSL32'
CONNECTED(00000003)
-----BEGIN CERTIFICATE-----
FAKE-CERT-SSL32-1
-----END CERTIFICATE-----
-----BEGIN CERTIFICATE-----
FAKE-CERT-SSL32-2
-----END CERTIFICATE-----
Certificate chain
 0 s:CN = ftp.riken.jp
 1 s:C = US, O = Let's Encrypt, CN = R10
---
New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384
ALPN protocol: h2
OCSP response:
======================================
OCSP Response Data:
    OCSP Response Status: successful (0x0)
---
SSL-Session:
    Protocol  : TLSv1.3
    Negotiated TLS1.3 group: X25519
    Verify return code: 0 (ok)
SSL32
    }
    _xmg_proxy_reality_probe_domain "ftp.riken.jp"
)"
t_equals "OpenSSL 3.2+ + -status + h2 + OCSP 通过并返回 3 字段" "$_trs_ssl32_out" "25|203.0.113.88|1"
t_contains "OpenSSL 显式验证证书链与主机名" "$(cat "$_TRS_TMP/openssl-args.log")" "-verify 3 -verify_return_error -verify_hostname ftp.riken.jp -showcerts"

_trs_ssl35_noocsp="$(
    export XMG_ALLOW_TEST_PROBE=1
    curl() {
        case "$*" in
            *ipinfo.io/*/json*) printf '{"ip":"203.0.113.88","country":"JP","org":"AS2907 NII"}\n' ;;
            *) printf 'HTTP/2 200\r\nserver: nginx\r\n\r\n__XMG_META__:2|200|0.030|203.0.113.88\n' ;;
        esac
    }
    openssl() {
        cat <<'SSL35'
CONNECTED(00000003)
-----BEGIN CERTIFICATE-----
FAKE-CERT-SSL35-1
-----END CERTIFICATE-----
Certificate chain
 0 s:CN = ftp.riken.jp
---
New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384
ALPN protocol: h2
OCSP response: no response sent
SSL-Session:
    Protocol  : TLSv1.3
    Negotiated TLS1.3 group: X25519MLKEM768
    Verify return code: 0 (ok)
SSL35
    }
    _xmg_proxy_reality_probe_domain "ftp.riken.jp"
)"
t_equals "OpenSSL 3.5+ X25519MLKEM768 无 OCSP 时仍通过且 has_ocsp=0" "$_trs_ssl35_noocsp" "30|203.0.113.88|0"

_trs_ssl_bad_alpn_rc=0
(
    export XMG_ALLOW_TEST_PROBE=1
    curl() {
        case "$*" in
            *ipinfo.io/*/json*) printf '{"ip":"203.0.113.88","country":"JP","org":"AS2907 NII"}\n' ;;
            *) printf 'HTTP/2 200\r\nserver: nginx\r\n\r\n__XMG_META__:2|200|0.025|203.0.113.88\n' ;;
        esac
    }
    openssl() {
        cat <<'SSL_H1'
CONNECTED(00000003)
-----BEGIN CERTIFICATE-----
FAKE-CERT-SSL_H1-1
-----END CERTIFICATE-----
New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384
ALPN protocol: http/1.1
SSL-Session:
    Protocol  : TLSv1.3
    Negotiated TLS1.3 group: X25519
    Verify return code: 0 (ok)
SSL_H1
    }
    _xmg_proxy_reality_probe_domain "ftp.riken.jp" >/dev/null 2>&1
) || _trs_ssl_bad_alpn_rc=$?
t_equals "拒绝 ALPN protocol: http/1.1" "$_trs_ssl_bad_alpn_rc" "1"

_trs_ssl_bad_grp_rc=0
(
    export XMG_ALLOW_TEST_PROBE=1
    curl() {
        case "$*" in
            *ipinfo.io/*/json*) printf '{"ip":"203.0.113.88","country":"JP","org":"AS2907 NII"}\n' ;;
            *) printf 'HTTP/2 200\r\nserver: nginx\r\n\r\n__XMG_META__:2|200|0.025|203.0.113.88\n' ;;
        esac
    }
    openssl() {
        cat <<'SSL_P256'
CONNECTED(00000003)
-----BEGIN CERTIFICATE-----
FAKE-CERT-SSL_P256-1
-----END CERTIFICATE-----
New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384
ALPN protocol: h2
SSL-Session:
    Protocol  : TLSv1.3
    Negotiated TLS1.3 group: P-256
    Verify return code: 0 (ok)
SSL_P256
    }
    _xmg_proxy_reality_probe_domain "ftp.riken.jp" >/dev/null 2>&1
) || _trs_ssl_bad_grp_rc=$?
t_equals "拒绝非 X25519 密钥交换组 P-256" "$_trs_ssl_bad_grp_rc" "1"
_trs_ssl_long_chain_rc=0
(
    export XMG_ALLOW_TEST_PROBE=1
    curl() {
        case "$*" in
            *ipinfo.io/*/json*) printf '%s\n' '{"ip":"203.0.113.88","country":"JP","org":"AS2907 NII"}' ;;
            *) printf 'HTTP/2 200\r\nserver: nginx\r\n\r\n__XMG_META__:2|200|0.025|203.0.113.88\n' ;;
        esac
    }
    openssl() {
        cat <<'SSL_CHAIN4'
CONNECTED(00000003)
-----BEGIN CERTIFICATE-----
CERT-1
-----END CERTIFICATE-----
-----BEGIN CERTIFICATE-----
CERT-2
-----END CERTIFICATE-----
-----BEGIN CERTIFICATE-----
CERT-3
-----END CERTIFICATE-----
-----BEGIN CERTIFICATE-----
CERT-4
-----END CERTIFICATE-----
New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384
ALPN protocol: h2
SSL-Session:
    Protocol  : TLSv1.3
    Negotiated TLS1.3 group: X25519
    Verify return code: 0 (ok)
SSL_CHAIN4
    }
    _xmg_proxy_reality_probe_domain "ftp.riken.jp" >/dev/null 2>&1
) || _trs_ssl_long_chain_rc=$?
t_equals "超过 3 个证书的 REALITY 目标被拒绝" "$_trs_ssl_long_chain_rc" "1"

# 5.4 扩展共享 CDN 响应头 + CDN ASN/Org + DNS CNAME 拦截
t_assert "识别 EdgeOne x-edgeone-id" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nx-edgeone-id: eo123'
t_assert "识别 x-cache-lookup" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nx-cache-lookup: Cache Hit'
t_assert "识别 cf-mitigated" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\ncf-mitigated: challenge'
t_assert "识别 ali-swift-global-savetime" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nali-swift-global-savetime: 1700000000'
t_assert "识别 server: EdgeOne" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nServer: EdgeOne'
t_assert "识别 x-cache 含 CloudFront" _xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nX-Cache: Hit from cloudfront'
_trs_clean_xcache_rc=0
_xmg_proxy_reality_is_cdn_headers $'HTTP/2 200\nServer: nginx/1.26.0\nX-Cache: HIT' || _trs_clean_xcache_rc=$?
t_equals "独立源站通用 X-Cache: HIT 不被误判为 CDN" "$_trs_clean_xcache_rc" "1"

t_assert "识别 CDN ASN AS13335 Cloudflare" _xmg_proxy_reality_is_cdn_org "AS13335 Cloudflare, Inc."
t_assert "识别 CDN ASN AS54113 Fastly" _xmg_proxy_reality_is_cdn_org "AS54113 Fastly, Inc."
t_assert "识别 CDN ASN AS200325 Bunny" _xmg_proxy_reality_is_cdn_org "AS200325 BunnyWay d.o.o."
_trs_hetzner_org_rc=0
_xmg_proxy_reality_is_cdn_org "AS24940 Hetzner Online GmbH" || _trs_hetzner_org_rc=$?
t_equals "独立机房 Hetzner AS24940 不被误判为共享 CDN" "$_trs_hetzner_org_rc" "1"

_trs_asn_cdn_reason="$(
    export XMG_ALLOW_TEST_PROBE=1
    curl() {
        case "$*" in
            *ipinfo.io/*/json*) printf '{"ip":"104.16.1.1","country":"US","org":"AS13335 Cloudflare, Inc."}\n' ;;
            *) printf 'HTTP/2 200\r\nserver: custom-proxy\r\n\r\n__XMG_META__:2|200|0.015|104.16.1.1\n' ;;
        esac
    }
    _xmg_proxy_reality_probe_reason "cf-masked.example.com"
)"
t_equals "CDN ASN/Org 隐藏响应头时 probe_reason 仍判 cdn" "$_trs_asn_cdn_reason" "cdn"

_trs_cname_cdn_reason="$(
    export XMG_TEST_MODE=0
    dig() { printf 'd123abc.cloudfront.net.\n'; }
    curl() {
        printf 'HTTP/2 200\r\nserver: nginx\r\n\r\n__XMG_META__:2|200|0.015|203.0.113.55\n'
    }
    _xmg_proxy_reality_probe_reason "cname-cdn.example.com"
)"
t_equals "DNS CNAME 指向 CloudFront 时 probe_reason 判 cdn" "$_trs_cname_cdn_reason" "cdn"

# 5.5 大流量特征评估 + check_domain 汇总输出 + _xmg_proxy_reality_warn_if_cdn 同国修复
_trs_tp_mirror="$(_xmg_proxy_reality_traffic_profile "ftp.jaist.ac.jp")"
t_equals "精选池域名流量特征返回 0" "$?" "0"
t_contains "精选池域名标注大流量特征显著" "$_trs_tp_mirror" "大流量特征显著"

_trs_tp_custom_rc=0
_trs_tp_custom="$(_xmg_proxy_reality_traffic_profile "corp.example.com")" || _trs_tp_custom_rc=$?
t_equals "普通自定义域名流量特征返回 1" "$_trs_tp_custom_rc" "1"
t_contains "普通自定义域名给出确认大流量提示" "$_trs_tp_custom" "普通自定义域名"

_trs_chk_de_out="$(
    export XMG_ALLOW_TEST_PROBE=1 XMG_MOCK_VPS_COUNTRY=DE
    curl() {
        case "$*" in
            *ipinfo.io/*/json*) printf '{"ip":"198.51.100.77","country":"DE","org":"AS24940 Hetzner Online GmbH"}\n' ;;
            *) printf 'HTTP/2 200\r\nserver: nginx/1.26.0\r\n\r\n__XMG_META__:2|200|0.019|198.51.100.77\n' ;;
        esac
    }
    openssl() {
        cat <<'SSL_DE'
CONNECTED(00000003)
-----BEGIN CERTIFICATE-----
FAKE-CERT-SSL_DE-1
-----END CERTIFICATE-----
New, TLSv1.3, Cipher is TLS_AES_256_GCM_SHA384
ALPN protocol: h2
OCSP Response Status: successful (0x0)
SSL-Session:
    Protocol  : TLSv1.3
    Negotiated TLS1.3 group: X25519
    Verify return code: 0 (ok)
SSL_DE
    }
    xmg_proxy_reality_check_domain "mirror.hetzner.de" 2>&1
)"
t_equals "DE VPS 检测同国 DE 独立源站通过" "$?" "0"
t_contains "check 输出包含同国一致" "$_trs_chk_de_out" "同国一致"
t_contains "check 输出包含 OCSP Stapling 加分项" "$_trs_chk_de_out" "加分项"
t_contains "check 输出包含大流量特征显著" "$_trs_chk_de_out" "大流量特征显著"

_trs_warn_de_ok="$(
    export XMG_ALLOW_TEST_PROBE=1 XMG_MOCK_VPS_COUNTRY=DE
    curl() {
        case "$*" in
            *ipinfo.io/*/json*) printf '{"ip":"198.51.100.77","country":"DE","org":"AS24940 Hetzner Online GmbH"}\n' ;;
            *) printf 'HTTP/2 200\r\nserver: nginx\r\n\r\n__XMG_META__:2|200|0.019|198.51.100.77\n' ;;
        esac
    }
    _xmg_proxy_reality_warn_if_cdn "mirror.hetzner.de" 2>&1
)"
t_not_contains "VPS=DE 选 DE 镜像不误报跨区不一致" "$_trs_warn_de_ok" "不一致"
t_not_contains "VPS=DE 选 DE 镜像不误报普通域名提示" "$_trs_warn_de_ok" "普通自定义域名"

_trs_warn_jp_us="$(
    export XMG_ALLOW_TEST_PROBE=1 XMG_MOCK_VPS_COUNTRY=JP
    curl() {
        case "$*" in
            *ipinfo.io/*/json*) printf '{"ip":"198.51.100.99","country":"US","org":"AS16509 Amazon.com, Inc."}\n' ;;
            *) printf 'HTTP/2 200\r\nserver: nginx\r\n\r\n__XMG_META__:2|200|0.080|198.51.100.99\n' ;;
        esac
    }
    _xmg_proxy_reality_warn_if_cdn "corp.example.com" 2>&1
)"
t_contains "VPS=JP 选 US 域名时输出跨区不一致告警" "$_trs_warn_jp_us" "不一致"
t_contains "非镜像普通域名输出流量特征提示" "$_trs_warn_jp_us" "普通自定义域名"

# 5.6 3 级池优选（同国优先 > 同区匹配 > 池内兜底）与跳过 CN
_trs_tier_mock=$'ftp.osuosl.org|1|5|CN|ok\nmirrors.mit.edu|1|8|JP|ok\nmirrors.ocf.berkeley.edu|1|10|US|ok\nmirrors.xtom.com|1|30|DE|ok'
t_equals "3级选优：VPS=DE 优先同国 DE(30ms) 胜过更快 US(10ms)/JP(8ms) 且跳过 CN(5ms)" \
    "$(XMG_MOCK_VPS_COUNTRY=DE XMG_MOCK_REALITY_PROBE_POOL="$_trs_tier_mock" xmg_proxy_reality_auto_target "" "")" \
    "mirrors.xtom.com"
t_equals "3级选优：排除 DE 后同区 US(10ms) 胜过跨区 JP(8ms) 且跳过 CN(5ms)" \
    "$(XMG_MOCK_VPS_COUNTRY=DE XMG_MOCK_REALITY_PROBE_POOL="$_trs_tier_mock" xmg_proxy_reality_auto_target "" "mirrors.xtom.com")" \
    "mirrors.ocf.berkeley.edu"
_trs_cn_only_fb=$'mirrors.ocf.berkeley.edu|1|5|CN|ok\nmirrors.xtom.com|1|45|JP|ok'
t_equals "3级选优：跳过 CN(5ms) 后回退同池可用源" \
    "$(XMG_MOCK_VPS_COUNTRY=US XMG_MOCK_REALITY_PROBE_POOL="$_trs_cn_only_fb" xmg_proxy_reality_auto_target "" "")" \
    "mirrors.xtom.com"

unset _trs_keep_rc _trs_keep_out _trs_fb_pick _trs_all_fail_warn _trs_all_fail_pick
unset _trs_pool_mock _trs_pool_out _trs_stub_pool _trs_conc_pool
unset _trs_reason_cdn _trs_reason_redir _trs_reason_notls _trs_reason_to
unset _trs_chk_gfw_rc _trs_chk_gfw_out _trs_chk_empty_rc _trs_chk_badfmt_rc _trs_chk_ok_rc _trs_chk_ok_out _trs_chk_mock_rc
unset _trs_dis_next_rc _trs_dis_set_rc _trs_en_next_out _trs_en_next_rc _trs_en_set_rc
unset _trs_next_out _trs_next_rc _trs_state_snap _trs_cfg_snap _trs_bad_rc _trs_gfw_set_rc
unset _trs_force_out _trs_force_rc _trs_auto_sg_rc _trs_dest_rc _trs_list_out _trs_list_rc
unset _trs_arg_err_rc _trs_arg_chk_rc _trs_arg_reg_rc
unset _trs_cli_chk_rc _trs_cli_ok_rc _trs_cli_next_out _trs_cli_next_rc _trs_cli_bad_rc
unset _trs_cn_safe _trs_cn_probe_rc _trs_cn_chk_rc _trs_cn_chk_out _trs_cn_snap _trs_cn_set_rc
unset _trs_cn_ip_probe_rc _trs_cn_ip_reason _trs_cn_ip_chk_out _trs_cn_ip_chk_rc _trs_ip_meta_fb
unset _trs_ssl32_out _trs_ssl35_noocsp _trs_ssl_bad_alpn_rc _trs_ssl_bad_grp_rc _trs_ssl_long_chain_rc
unset _trs_tier_mock _trs_cn_only_fb
unset _trs_clean_xcache_rc _trs_hetzner_org_rc _trs_asn_cdn_reason _trs_cname_cdn_reason
unset _trs_tp_mirror _trs_tp_custom_rc _trs_tp_custom _trs_chk_de_out _trs_warn_de_ok _trs_warn_jp_us
unset _TRS_SRC _TRS_MAIN
