#!/usr/bin/env bash
# 代理主面板瘦身、多代理并行属性编辑、端口防冲突与 REALITY 交互换域名测试
# shellcheck shell=bash

_PMU_SRC="$TESTS_DIR/.."

_PMU_HAS_HOME="${XMG_HOME+x}"
_PMU_HAS_LIB="${XMG_LIB_DIR+x}"
_PMU_HAS_ETC="${XMG_ETC_DIR+x}"
_PMU_HAS_STATE_DIR="${XMG_XRAY_STATE_DIR+x}"
_PMU_HAS_STATE_FILE="${XMG_STATE_FILE+x}"
_PMU_HAS_LOG="${XMG_LOG_DIR+x}"
_PMU_HAS_BAK="${XMG_BACKUP_DIR+x}"
_PMU_HAS_CFG="${XMG_XRAY_CONFIG+x}"
_PMU_HAS_BIN="${XMG_XRAY_BIN+x}"
_PMU_HAS_CFG_CMD="${XMG_XRAY_CONFIG_TESTCMD+x}"
_PMU_HAS_RELOAD_CMD="${XMG_XRAY_RELOAD_TESTCMD+x}"
_PMU_HAS_TEST_MODE="${XMG_TEST_MODE+x}"
_PMU_HAS_NO_RELOAD="${XMG_PROXY_NO_RELOAD+x}"
_PMU_HAS_NO_CLEAR="${XMG_NO_CLEAR+x}"
_PMU_HAS_PUB="${XMG_PUBLIC_HOST+x}"
_PMU_HAS_V4="${XMG_NET_IPV4+x}"
_PMU_HAS_V6="${XMG_NET_IPV6+x}"
_PMU_HAS_NAT="${XMG_NET_NAT+x}"

_PMU_SAVED_HOME="${XMG_HOME-}"
_PMU_SAVED_LIB="${XMG_LIB_DIR-}"
_PMU_SAVED_ETC="${XMG_ETC_DIR-}"
_PMU_SAVED_STATE_DIR="${XMG_XRAY_STATE_DIR-}"
_PMU_SAVED_STATE_FILE="${XMG_STATE_FILE-}"
_PMU_SAVED_LOG="${XMG_LOG_DIR-}"
_PMU_SAVED_BAK="${XMG_BACKUP_DIR-}"
_PMU_SAVED_CFG="${XMG_XRAY_CONFIG-}"
_PMU_SAVED_BIN="${XMG_XRAY_BIN-}"
_PMU_SAVED_CFG_CMD="${XMG_XRAY_CONFIG_TESTCMD-}"
_PMU_SAVED_RELOAD_CMD="${XMG_XRAY_RELOAD_TESTCMD-}"
_PMU_SAVED_TEST_MODE="${XMG_TEST_MODE-}"
_PMU_SAVED_NO_RELOAD="${XMG_PROXY_NO_RELOAD-}"
_PMU_SAVED_NO_CLEAR="${XMG_NO_CLEAR-}"
_PMU_SAVED_PUB="${XMG_PUBLIC_HOST-}"
_PMU_SAVED_V4="${XMG_NET_IPV4-}"
_PMU_SAVED_V6="${XMG_NET_IPV6-}"
_PMU_SAVED_NAT="${XMG_NET_NAT-}"

_PMU_TMP="$(mktemp -d)"
trap 'rm -rf "$_PMU_TMP"' EXIT

export XMG_HOME="$_PMU_TMP/opt_xmg"
export XMG_LIB_DIR="$_PMU_SRC/lib"
export XMG_ETC_DIR="$_PMU_TMP/etc"
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_LOG_DIR="$_PMU_TMP/log"
export XMG_BACKUP_DIR="$_PMU_TMP/backups"
export XMG_XRAY_CONFIG="$_PMU_TMP/xray/config.json"
export XMG_XRAY_BIN="$_PMU_TMP/fake-xray"
export XMG_XRAY_CONFIG_TESTCMD="true"
export XMG_XRAY_RELOAD_TESTCMD="true"
export XMG_TEST_MODE=1
export XMG_PROXY_NO_RELOAD=1
export XMG_NO_CLEAR=1
export XMG_NET_IPV4=1
export XMG_NET_IPV6=0
export XMG_NET_NAT=0
export XMG_PUBLIC_HOST="203.0.113.9"

mkdir -p "$_PMU_TMP/xray" "$XMG_XRAY_STATE_DIR" "$XMG_LOG_DIR" "$XMG_BACKUP_DIR"

_PMU_CERT="$_PMU_TMP/v.crt"
_PMU_KEY="$_PMU_TMP/v.key"
printf 'cert\n' > "$_PMU_CERT"
printf 'key\n' > "$_PMU_KEY"

cat > "$XMG_XRAY_BIN" <<'FAKE'
#!/usr/bin/env bash
case "${1:-}" in
    uuid) echo "99999999-2222-4333-8444-555555555555" ;;
    x25519)
        if [ "${2:-}" = "-i" ]; then
            echo "Public key: HZhx5Hg7Zgv2lLe8Ivr3nC8v1FqPHvdKCmUIYcMli8I"
        else
            echo "Private key: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
            echo "Public key: HZhx5Hg7Zgv2lLe8Ivr3nC8v1FqPHvdKCmUIYcMli8I"
        fi
        ;;
    run) exit 0 ;;
    *) exit 0 ;;
esac
FAKE
chmod +x "$XMG_XRAY_BIN"

# shellcheck source=/dev/null
source "$XMG_LIB_DIR/common.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/state.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/render.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/proxy.sh"

xmg_state_init >/dev/null 2>&1

# 初始化三协议并行配置（REALITY 8443 + VLESS 443 + SOCKS5 1080）
xmg_proxy_apply \
    --socks on --socks-port 1080 --socks-listen 0.0.0.0 --socks-user alice --socks-pass supersecretpass \
    --vless on --vless-encryption client-encryption-pair --vless-decryption server-decryption-pair --vless-port 443 --vless-listen 0.0.0.0 --vless-domain cdn.example.com \
    --vless-uuid "11111111-2222-4333-8444-555555555555" --vless-external-port 20001 \
    --vless-cert-source user --vless-cert-file "$_PMU_CERT" --vless-key-file "$_PMU_KEY" \
    --reality on --reality-port 8443 --reality-listen 0.0.0.0 \
    --reality-uuid "22222222-2222-4333-8444-555555555555" \
    --reality-sni ftp.jaist.ac.jp --reality-dest ftp.jaist.ac.jp:443 \
    --reality-external-port 20002 \
    --reality-private-key "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=" \
    --reality-public-key "HZhx5Hg7Zgv2lLe8Ivr3nC8v1FqPHvdKCmUIYcMli8I" \
    --reality-sid "ab12" \
    --public-host "203.0.113.9" >/dev/null 2>&1
t_equals "三协议并行初始化成功" "$?" "0"

# ==================================================================
# 1. xmg_proxy_print_compact_table 多代理并行视图与安全脱敏
# ==================================================================
_pmu_tbl="$(
    xmg_proc_port_listening() {
        case "${1:-}" in
            8443|443) return 0 ;;
            *) return 1 ;;
        esac
    }
    xmg_proxy_print_compact_table 2>&1
)"
t_contains "紧凑状态表包含 REALITY 与 8443" "$_pmu_tbl" "8443"
t_contains "紧凑状态表包含 VLESS 与 443" "$_pmu_tbl" "443"
t_contains "紧凑状态表包含 SOCKS5 与 1080" "$_pmu_tbl" "1080"
t_contains "紧凑状态表显示监听中状态" "$_pmu_tbl" "[监听中]"
t_contains "紧凑状态表显示未监听状态" "$_pmu_tbl" "[未监听]"
t_not_contains "紧凑状态表不泄露 SOCKS 密码明文" "$_pmu_tbl" "supersecretpass"
t_not_contains "紧凑状态表不泄露 REALITY 私钥" "$_pmu_tbl" "TEST_PRIVKEY_DO_NOT_LEAK"
t_not_contains "紧凑状态表不包含 vless:// 长链" "$_pmu_tbl" "vless://"

_pmu_tbl_lines=0
while IFS= read -r _pmu_l; do
    [ -n "$_pmu_l" ] && _pmu_tbl_lines=$((_pmu_tbl_lines + 1))
done <<< "$_pmu_tbl"
t_assert "紧凑状态表输出保持精简 (<=8 行)" test "$_pmu_tbl_lines" -le 8

# ==================================================================
# 2. xmg_proxy_links_summary 汇总视图与 SOCKS5 密码 **** 脱敏
# ==================================================================
_pmu_links="$(xmg_proxy_links_summary all 2>&1)"
t_contains "汇总链接包含 XMG-VLESS-REALITY" "$_pmu_links" "XMG-VLESS-REALITY"
t_contains "汇总链接包含 XMG-VLESS-CDN" "$_pmu_links" "XMG-VLESS-CDN"
t_contains "汇总链接包含 XMG-VLESS-Direct" "$_pmu_links" "XMG-VLESS-Direct"
t_contains "汇总链接包含 SOCKS5 摘要" "$_pmu_links" "SOCKS5"
t_contains "汇总链接包含 SOCKS5 用户名 alice" "$_pmu_links" "alice"
t_contains "汇总链接 SOCKS5 密码严格脱敏为 ****" "$_pmu_links" "****"
t_not_contains "汇总链接绝不回显 SOCKS 明文密码" "$_pmu_links" "supersecretpass"
t_not_contains "汇总链接绝不回显 REALITY 私钥" "$_pmu_links" "TEST_PRIVKEY_DO_NOT_LEAK"

_pmu_links_bad_rc=0
xmg_proxy_links_summary bogus >/dev/null 2>&1 || _pmu_links_bad_rc=$?
t_equals "links_summary 非法参数返回 2" "$_pmu_links_bad_rc" "2"

# 交互模式下 qrencode ANSI 二维码可选调用
_pmu_qr_dir="$_PMU_TMP/qr_bin"
mkdir -p "$_pmu_qr_dir"
cat > "$_pmu_qr_dir/qrencode" <<'QR'
#!/usr/bin/env bash
printf 'QR_RENDERED:%s\n' "${3:-}"
QR
chmod +x "$_pmu_qr_dir/qrencode"
_pmu_qr_out="$(
    PATH="$_pmu_qr_dir:$PATH" XMG_UI_FORCE_TTY=1 xmg_proxy_links_summary reality <<< $'y\n' 2>&1
)"
t_contains "交互模式确认后调用 qrencode 输出二维码" "$_pmu_qr_out" "QR_RENDERED:vless://"

# ==================================================================
# 3. xmg_proxy_suggest_free_port 端口智能避让
# ==================================================================
_pmu_free_both="$(xmg_proxy_suggest_free_port 443)"
t_not_contains "443 与 8443 均占用时跳过 443" ",$_pmu_free_both," ",443,"
t_not_contains "443 与 8443 均占用时跳过 8443" ",$_pmu_free_both," ",8443,"
t_equals "443 与 8443 均占用时推荐下一个空闲端口 2053" "$_pmu_free_both" "2053"

_pmu_free_one="$(
    xmg_state_set PROXY_REALITY_ENABLED 0 >/dev/null 2>&1
    xmg_proxy_suggest_free_port 443
)"
t_equals "仅 VLESS 占用 443 时推荐 8443" "$_pmu_free_one" "8443"
xmg_state_set PROXY_REALITY_ENABLED 1 >/dev/null 2>&1

t_equals "ignore_proto=reality 时保留 REALITY 自用端口 8443" "$(xmg_proxy_suggest_free_port 8443 reality)" "8443"
t_equals "ignore_proto=reality 时避让 VLESS 443 并推荐 8443" "$(xmg_proxy_suggest_free_port 443 reality)" "8443"

# ==================================================================
# 4. xmg_proxy_edit_reality 单项修改、多代理隔离与 q 取消
# ==================================================================
_pmu_snap_before="$(cat "$XMG_STATE_FILE")"
xmg_proxy_edit_reality <<< $'1\n9999\nq\n' >/dev/null 2>&1
t_equals "edit_reality 输入 q 取消不修改 state.env" "$(cat "$XMG_STATE_FILE")" "$_pmu_snap_before"

_pmu_edit_r_rc=0
xmg_proxy_edit_reality <<< $'1\n443\n9443\ns\n' > "$_PMU_TMP/edit_r.out" 2>&1 || _pmu_edit_r_rc=$?
_pmu_edit_r_out="$(cat "$_PMU_TMP/edit_r.out")"
t_equals "edit_reality 修改端口返回 0" "$_pmu_edit_r_rc" "0"
t_contains "edit_reality 实时拦截与 VLESS 443 的端口冲突" "$_pmu_edit_r_out" "端口冲突"
t_equals "edit_reality 仅将 REALITY 端口更新为 9443" "$(xmg_state_get PROXY_REALITY_PORT)" "9443"
t_equals "并行 VLESS 端口 443 完整保留" "$(xmg_state_get PROXY_VLESS_PORT)" "443"
t_equals "并行 VLESS UUID 完整保留" "$(xmg_state_get PROXY_VLESS_UUID)" "11111111-2222-4333-8444-555555555555"
t_equals "并行 VLESS 外部映射端口 20001 完整保留" "$(xmg_state_get PROXY_VLESS_EXTERNAL_PORT)" "20001"
t_equals "并行 SOCKS5 端口 1080 完整保留" "$(xmg_state_get PROXY_SOCKS_PORT)" "1080"
t_equals "并行 SOCKS5 密码完整保留" "$(xmg_state_get PROXY_SOCKS_PASS)" "supersecretpass"

# 清除 REALITY 外部端口不影响 VLESS 外部端口
xmg_proxy_edit_reality <<< $'6\n-\ns\n' >/dev/null 2>&1
t_equals "edit_reality 输入 - 可清空 REALITY 外部端口" "$(xmg_state_get PROXY_REALITY_EXTERNAL_PORT)" ""
t_equals "清空 REALITY 外部端口不影响 VLESS 外部端口" "$(xmg_state_get PROXY_VLESS_EXTERNAL_PORT)" "20001"

# ==================================================================
# 5. xmg_proxy_edit_socks 回填用户名、密码留空保留与端口冲突拦截
# ==================================================================
_pmu_edit_s_rc=0
xmg_proxy_edit_socks <<< $'1\n443\n9443\n2080\n4\n\ns\n' > "$_PMU_TMP/edit_s.out" 2>&1 || _pmu_edit_s_rc=$?
_pmu_edit_s_out="$(cat "$_PMU_TMP/edit_s.out")"
t_equals "edit_socks 修改端口并保存返回 0" "$_pmu_edit_s_rc" "0"
t_contains "edit_socks 卡片回填当前用户名 alice" "$_pmu_edit_s_out" "alice"
t_contains "edit_socks 拦截与 VLESS/REALITY 冲突端口" "$_pmu_edit_s_out" "端口冲突"
t_not_contains "edit_socks 不输出明文密码" "$_pmu_edit_s_out" "supersecretpass"
t_equals "edit_socks 更新 SOCKS 端口为 2080" "$(xmg_state_get PROXY_SOCKS_PORT)" "2080"
t_equals "edit_socks 保留用户名 alice" "$(xmg_state_get PROXY_SOCKS_USER)" "alice"
t_equals "edit_socks 密码留空保持原密码" "$(xmg_state_get PROXY_SOCKS_PASS)" "supersecretpass"

# edit_vless 并行保护与端口冲突拦截
_pmu_edit_v_rc=0
xmg_proxy_edit_vless <<< $'1\n9443\n2053\ns\n' > "$_PMU_TMP/edit_v.out" 2>&1 || _pmu_edit_v_rc=$?
_pmu_edit_v_out="$(cat "$_PMU_TMP/edit_v.out")"
t_equals "edit_vless 修改端口并保存返回 0" "$_pmu_edit_v_rc" "0"
t_contains "edit_vless 拦截与 REALITY 9443 端口冲突" "$_pmu_edit_v_out" "端口冲突"
t_equals "edit_vless 更新 VLESS 端口为 2053" "$(xmg_state_get PROXY_VLESS_PORT)" "2053"
t_equals "edit_vless 保留 REALITY 端口 9443" "$(xmg_state_get PROXY_REALITY_PORT)" "9443"
t_equals "edit_vless 保留 REALITY UUID" "$(xmg_state_get PROXY_REALITY_UUID)" "22222222-2222-4333-8444-555555555555"

# edit_socks d\ny\n 仅停用 SOCKS，保留 REALITY 与 VLESS
xmg_proxy_edit_socks <<< $'d\ny\n' >/dev/null 2>&1
t_equals "edit_socks 输入 d 停用 SOCKS5" "$(xmg_state_get PROXY_SOCKS_ENABLED)" "0"
t_equals "停用 SOCKS5 后并行 REALITY 仍启用" "$(xmg_state_get PROXY_REALITY_ENABLED)" "1"
t_equals "停用 SOCKS5 后并行 VLESS 仍启用" "$(xmg_state_get PROXY_VLESS_ENABLED)" "1"

# ==================================================================
# 6. xmg_proxy_reality_domain_menu 交互换域名闭环
# ==================================================================
# 6.1 未启用 REALITY 时输入 n 不修改 state.env
xmg_proxy_apply --reality off >/dev/null 2>&1
_pmu_off_snap="$(cat "$XMG_STATE_FILE")"
_pmu_dom_off_rc=0
xmg_proxy_reality_domain_menu <<< $'n\n' > "$_PMU_TMP/dom_off.out" 2>&1 || _pmu_dom_off_rc=$?
_pmu_dom_off_out="$(cat "$_PMU_TMP/dom_off.out")"
t_equals "REALITY 未启用时输入 n 返回 0" "$_pmu_dom_off_rc" "0"
t_equals "REALITY 未启用时输入 n 不修改 state.env" "$(cat "$XMG_STATE_FILE")" "$_pmu_off_snap"
t_contains "REALITY 未启用时提示未启用" "$_pmu_dom_off_out" "尚未启用"

# 6.2 已启用 REALITY 时 a\ny\n0\n 自动切到下一个候选并同步 dest 与输出新链接
xmg_proxy_apply --reality on --reality-sni ftp.jaist.ac.jp --reality-dest ftp.jaist.ac.jp:443 >/dev/null 2>&1
_pmu_dom_auto_rc=0
XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_domain_menu <<< $'a\ny\n0\n' > "$_PMU_TMP/dom_auto.out" 2>&1 || _pmu_dom_auto_rc=$?
_pmu_dom_auto_out="$(cat "$_PMU_TMP/dom_auto.out")"
t_equals "domain_menu a 路径返回 0" "$_pmu_dom_auto_rc" "0"
t_equals "domain_menu a 排除 ftp.jaist.ac.jp 切至 ftp.riken.jp" "$(xmg_state_get PROXY_REALITY_SNI)" "ftp.riken.jp"
t_equals "domain_menu a 同步更新 PROXY_REALITY_DEST" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.riken.jp:443"
t_contains "domain_menu a 输出新 vless:// 链接" "$_pmu_dom_auto_out" "vless://"
t_contains "domain_menu a 新链接含新 SNI" "$_pmu_dom_auto_out" "sni=ftp.riken.jp"

# 6.3 t\n2\n0\n 从测速表选第 2 项并切换
xmg_proxy_apply --reality on --reality-sni ftp.jaist.ac.jp --reality-dest ftp.jaist.ac.jp:443 >/dev/null 2>&1
_pmu_dom_tbl_rc=0
XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_domain_menu <<< $'t\n2\n0\n' > "$_PMU_TMP/dom_tbl.out" 2>&1 || _pmu_dom_tbl_rc=$?
_pmu_dom_tbl_out="$(cat "$_PMU_TMP/dom_tbl.out")"
t_equals "domain_menu t 选号切换返回 0" "$_pmu_dom_tbl_rc" "0"
t_equals "domain_menu t 选第 2 项切换至 ftp.riken.jp" "$(xmg_state_get PROXY_REALITY_SNI)" "ftp.riken.jp"
t_equals "domain_menu t 同步更新 dest" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.riken.jp:443"
t_contains "domain_menu t 输出新链接" "$_pmu_dom_tbl_out" "sni=ftp.riken.jp"

# 6.4 g 切区 + c 自定义验真（失败强用与合规确认）
_pmu_dom_g_rc=0
XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_domain_menu <<< $'g\nSG\na\ny\n0\n' > "$_PMU_TMP/dom_g.out" 2>&1 || _pmu_dom_g_rc=$?
_pmu_dom_g_out="$(cat "$_PMU_TMP/dom_g.out")"
t_equals "domain_menu g 切区到 SG 后自动切换成功" "$_pmu_dom_g_rc" "0"
t_equals "domain_menu g 切区到 SG 选中新加坡源" "$(xmg_state_get PROXY_REALITY_SNI)" "mirror.freedif.org"
t_contains "domain_menu g 输出切区提示" "$_pmu_dom_g_out" "SG"

_pmu_dom_c_rc=0
XMG_MOCK_REALITY_CHECK_FAIL=1 xmg_proxy_reality_domain_menu <<< $'c\ncustom.bad.example\n3\n0\n' > "$_PMU_TMP/dom_c.out" 2>&1 || _pmu_dom_c_rc=$?
_pmu_dom_c_out="$(cat "$_PMU_TMP/dom_c.out")"
t_equals "domain_menu c 强制使用返回 0" "$_pmu_dom_c_rc" "0"
t_equals "domain_menu c 强制使用写入自定义域名" "$(xmg_state_get PROXY_REALITY_SNI)" "custom.bad.example"
t_contains "domain_menu c 强制使用输出风险提示" "$_pmu_dom_c_out" "风险"

# ==================================================================
# 7. 简化向导 (SOCKS / VLESS / REALITY)、xmg_proxy_menu、高级菜单与联动
# ==================================================================
# 7.1 SOCKS5 简化向导（回填已有用户名 alice，输入新端口 3080 与新密码）
_pmu_wiz_s_rc=0
xmg_proxy_socks_wizard <<< $'y\n3080\n\nnewsecret99\n' > "$_PMU_TMP/wiz_s.out" 2>&1 || _pmu_wiz_s_rc=$?
_pmu_wiz_s_out="$(cat "$_PMU_TMP/wiz_s.out")"
t_equals "socks_wizard 完成配置返回 0" "$_pmu_wiz_s_rc" "0"
t_equals "socks_wizard 启用 SOCKS5" "$(xmg_state_get PROXY_SOCKS_ENABLED)" "1"
t_equals "socks_wizard 写入端口 3080" "$(xmg_state_get PROXY_SOCKS_PORT)" "3080"
t_equals "socks_wizard 回填已有用户名 alice" "$(xmg_state_get PROXY_SOCKS_USER)" "alice"
t_not_contains "socks_wizard 输出不泄露新密码明文" "$_pmu_wiz_s_out" "newsecret99"
t_contains "socks_wizard 摘要密码脱敏为 ****" "$_pmu_wiz_s_out" "****"

# 7.2 VLESS 简化向导（含 PROXY_PUBLIC_HOST 勿填小黄云域名提示）
xmg_proxy_apply --vless off >/dev/null 2>&1
_pmu_wiz_v_rc=0
xmg_proxy_vless_wizard <<< $'2083\nvless-new.example.com\n1\n\n\n' > "$_PMU_TMP/wiz_v.out" 2>&1 || _pmu_wiz_v_rc=$?
_pmu_wiz_v_out="$(cat "$_PMU_TMP/wiz_v.out")"
t_equals "vless_wizard 完成配置返回 0" "$_pmu_wiz_v_rc" "0"
t_equals "vless_wizard 启用 VLESS" "$(xmg_state_get PROXY_VLESS_ENABLED)" "1"
t_equals "vless_wizard 写入端口 2083" "$(xmg_state_get PROXY_VLESS_PORT)" "2083"
t_equals "vless_wizard 写入域名 vless-new.example.com" "$(xmg_state_get PROXY_VLESS_DOMAIN)" "vless-new.example.com"
t_equals "vless_wizard 不覆盖并行 PROXY_PUBLIC_HOST" "$(xmg_state_get PROXY_PUBLIC_HOST)" "203.0.113.9"
t_contains "vless_wizard 明确提示勿将 CDN 域名写入 PROXY_PUBLIC_HOST" "$_pmu_wiz_v_out" "PROXY_PUBLIC_HOST"

# 7.3 REALITY 简化向导（取消不改 state，确认正常部署且保留并行 VLESS）
xmg_proxy_apply --reality off >/dev/null 2>&1
_pmu_wiz_r_cancel_snap="$(cat "$XMG_STATE_FILE")"
xmg_proxy_reality_wizard <<< $'q\n' >/dev/null 2>&1
t_equals "reality_wizard 输入 q 取消不修改 state.env" "$(cat "$XMG_STATE_FILE")" "$_pmu_wiz_r_cancel_snap"

_pmu_wiz_r_rc=0
XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_wizard <<< $'8443\n\ny\n' > "$_PMU_TMP/wiz_r.out" 2>&1 || _pmu_wiz_r_rc=$?
_pmu_wiz_r_out="$(cat "$_PMU_TMP/wiz_r.out")"
t_equals "reality_wizard 3步上线返回 0" "$_pmu_wiz_r_rc" "0"
t_equals "reality_wizard 启用 REALITY" "$(xmg_state_get PROXY_REALITY_ENABLED)" "1"
t_equals "reality_wizard 写入端口 8443" "$(xmg_state_get PROXY_REALITY_PORT)" "8443"
t_equals "reality_wizard 自动保留并行 VLESS 端口 2083" "$(xmg_state_get PROXY_VLESS_PORT)" "2083"
t_contains "reality_wizard 输出新 vless:// 链接" "$_pmu_wiz_r_out" "vless://"

# 7.4 xmg_proxy_menu 面板行为与 EOF 保护
_pmu_menu0_out="$(xmg_proxy_menu <<< $'0\n' 2>&1)"
t_equals "xmg_proxy_menu 输入 0 干净退出" "$?" "0"
t_contains "proxy_menu 包含 6 项核心入口 1" "$_pmu_menu0_out" "1. 查看分享链接与客户端参数"
t_contains "proxy_menu 包含 6 项核心入口 3" "$_pmu_menu0_out" "3. 更换 REALITY 伪装域名"
t_contains "proxy_menu 包含 SS2022 设置入口" "$_pmu_menu0_out" "6. 配置 / 修改 Shadowsocks 2022"
t_contains "proxy_menu 高级管理移动到第 7 项" "$_pmu_menu0_out" "7. 停用与高级管理"
t_not_contains "proxy_menu 首屏不刷屏打印 vless:// 长链" "$_pmu_menu0_out" "vless://"
t_not_contains "proxy_menu 首屏不回显密码" "$_pmu_menu0_out" "newsecret99"
t_not_contains "proxy_menu 首屏不回显私钥" "$_pmu_menu0_out" "TEST_PRIVKEY_DO_NOT_LEAK"

xmg_proxy_menu </dev/null >/dev/null 2>&1
t_equals "xmg_proxy_menu 遇到 EOF 干净退出不死循环" "$?" "0"

_pmu_menu1_out="$(xmg_proxy_menu <<< $'1\n0\n' 2>&1)"
t_equals "xmg_proxy_menu 选 1 再按 0 退出返回 0" "$?" "0"
t_contains "proxy_menu 选 1 展示汇总链接" "$_pmu_menu1_out" "XMG-VLESS-REALITY"

_pmu_adv_out="$(xmg_proxy_menu <<< $'7\n0\n0\n' 2>&1)"
t_equals "xmg_proxy_menu 进入高级菜单并退回成功" "$?" "0"
t_contains "高级菜单包含停用与导出与公网地址修改" "$_pmu_adv_out" "PROXY_PUBLIC_HOST"

# 7.5 防火墙缺口联动探测（在子 shell 中注入 mock，绝不污染父 shell）
_pmu_fw_log="$_PMU_TMP/fw_allow.log"
_pmu_fw_out="$(
    xmg_firewall_missing_proxy_ports() { printf '7443/tcp\n'; }
    xmg_firewall_allow_basic() { printf 'ALLOW_CALLED\n' >> "$_pmu_fw_log"; return 0; }
    xmg_proxy_edit_reality <<< $'1\n7443\ns\ny\n' 2>&1
)"
t_contains "端口修改后提示未放行端口" "$_pmu_fw_out" "7443/tcp"
t_contains "确认放行后调用 xmg_firewall_allow_basic" "$(cat "$_pmu_fw_log" 2>/dev/null || true)" "ALLOW_CALLED"

# 7.6 真实孤立目录环境（无 system.sh / firewall.sh）安全降级
_pmu_iso_lib="$_PMU_TMP/iso_lib"
_pmu_iso_home="$_PMU_TMP/iso_home"
mkdir -p "$_pmu_iso_lib" "$_pmu_iso_home/etc/xray"
cp "$_PMU_SRC/lib/os.sh" "$_PMU_SRC/lib/common.sh" "$_PMU_SRC/lib/state.sh" \
   "$_PMU_SRC/lib/render.sh" "$_PMU_SRC/lib/core.sh" "$_PMU_SRC/lib/proxy.sh" "$_pmu_iso_lib/"
_pmu_iso_out="$(
    bash -c '
        export XMG_HOME="'"$_pmu_iso_home"'"
        export XMG_LIB_DIR="'"$_pmu_iso_lib"'"
        export XMG_ETC_DIR="'"$_pmu_iso_home/etc"'"
        export XMG_XRAY_STATE_DIR="'"$_pmu_iso_home/etc/xray"'"
        export XMG_STATE_FILE="'"$_pmu_iso_home/etc/xray/state.env"'"
        source "'"$_pmu_iso_lib"'/common.sh"
        source "'"$_pmu_iso_lib"'/proxy.sh"
        xmg_state_init >/dev/null 2>&1
        xmg_state_set PROXY_REALITY_ENABLED 1 >/dev/null 2>&1
        xmg_proxy_print_compact_table
        _xmg_proxy_check_firewall_gap
    ' 2>&1
)"
t_equals "孤立目录缺少 system/firewall 时安全降级返回 0" "$?" "0"
t_contains "孤立环境缺少 system.sh 时监听状态降级为 [未知]" "$_pmu_iso_out" "[未知]"

# ==================================================================
# 8. Fix Round 1 回归验证：VLESS 证书延后提交与 q 取消隔离、_xmg_proxy_pause 触达与边界修整
# ==================================================================
# 8.1 edit_vless 选项 7 选择 acme / user 证书操作后按 q 取消，不得提前修改 state.env 或触发签发/自签
_pmu_cert_snap="$(cat "$XMG_STATE_FILE")"
_pmu_cert_log="$_PMU_TMP/cert_calls.log"
: > "$_pmu_cert_log"
(
    xmg_proxy_acme_issue() { printf 'ACME:%s\n' "$*" >> "$_pmu_cert_log"; return 0; }
    xmg_proxy_self_sign_cert() { printf 'SELF:%s\n' "$*" >> "$_pmu_cert_log"; return 0; }
    xmg_proxy_edit_vless <<< $'9\nacme\ny\nq\n' >/dev/null 2>&1
    xmg_proxy_edit_vless <<< $'9\nuser\nq\nq\n' >/dev/null 2>&1
    xmg_proxy_edit_vless <<< $'9\nuser\n'"$_PMU_TMP/miss_a.crt"$'\nq\nq\n' >/dev/null 2>&1
    xmg_proxy_edit_vless <<< $'9\nuser\n'"$_PMU_TMP/miss_b.crt"$'\n'"$_PMU_TMP/miss_b.key"$'\ny\nq\n' >/dev/null 2>&1
    XMG_NET_NAT=1 xmg_proxy_vless_wizard <<< $'2087\nwiz-cancel.example.com\n1\nq\n' >/dev/null 2>&1
)
t_equals "edit_vless 选项 7 及 wizard 中途 q 取消不提前触发 acme/self_sign" "$(cat "$_pmu_cert_log")" ""
t_equals "edit_vless 选项 7 及 wizard 中途 q 取消不修改 state.env" "$(cat "$XMG_STATE_FILE")" "$_pmu_cert_snap"
t_assert "q 取消后未在磁盘创建 miss_b.crt" test ! -e "$_PMU_TMP/miss_b.crt"

# 8.2 edit_vless 选项 7 在真正按 s 保存时才触发延后的自签证书并随单一事务落盘
_pmu_def_crt="$_PMU_TMP/deferred.crt"
_pmu_def_key="$_PMU_TMP/deferred.key"
(
    xmg_proxy_self_sign_cert() {
        printf 'SELF_SAVED:%s\n' "$2" >> "$_pmu_cert_log"
        printf 'stub_cert\n' > "$2"
        printf 'stub_key\n' > "$3"
        xmg_state_stage PROXY_VLESS_CERT_SOURCE "user"
        xmg_state_stage PROXY_VLESS_CERT_FILE "$2"
        xmg_state_stage PROXY_VLESS_KEY_FILE "$3"
        return 0
    }
    xmg_proxy_edit_vless <<< $'9\nuser\n'"$_pmu_def_crt"$'\n'"$_pmu_def_key"$'\ny\ns\n' >/dev/null 2>&1
)
xmg_state_load >/dev/null 2>&1 || true
t_contains "edit_vless 按 s 保存时触发延后 self_sign_cert" "$(cat "$_pmu_cert_log")" "SELF_SAVED:$_pmu_def_crt"
t_equals "edit_vless 保存后写入新证书路径" "$(xmg_state_get PROXY_VLESS_CERT_FILE)" "$_pmu_def_crt"

# 8.3 _xmg_proxy_pause 在保存/停用/换域名/未启用引导进入向导后均被调用（非 TTY 无阻塞）
_pmu_pause_log="$_PMU_TMP/pause.log"
: > "$_pmu_pause_log"
(
    _xmg_proxy_pause() { printf 'PAUSE\n' >> "$_pmu_pause_log"; }
    XMG_MOCK_VPS_COUNTRY=JP _xmg_proxy_reality_apply_sni "ftp.riken.jp" >/dev/null 2>&1
    xmg_proxy_edit_reality <<< $'1\n9444\ns\n' >/dev/null 2>&1
    xmg_proxy_edit_vless <<< $'1\n2087\ns\n' >/dev/null 2>&1
    xmg_proxy_edit_socks <<< $'1\n3081\ns\n' >/dev/null 2>&1
    xmg_proxy_edit_socks <<< $'d\ny\n' >/dev/null 2>&1
    xmg_proxy_apply --reality off >/dev/null 2>&1
    XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_domain_menu <<< $'y\n8443\n\ny\n' >/dev/null 2>&1
)
_pmu_pause_cnt=0
while IFS= read -r _pmu_pl; do
    [ "$_pmu_pl" = "PAUSE" ] && _pmu_pause_cnt=$((_pmu_pause_cnt + 1))
done < "$_pmu_pause_log"
t_equals "6 条交互路径全部触达 _xmg_proxy_pause" "$_pmu_pause_cnt" "6"
xmg_state_load >/dev/null 2>&1 || true

# 8.4 次要修整与导出校验：空行自定义域名不报错、逗号前后空格裁剪、state.export.env 写入
xmg_proxy_apply --reality on --reality-sni "ftp.jaist.ac.jp" --reality-dest "ftp.jaist.ac.jp:443" >/dev/null 2>&1
_pmu_empty_c_out="$(XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_domain_menu <<< $'c\n\nftp.tsukuba.wide.ad.jp\ny\n0\n' 2>&1)"
t_not_contains "domain_menu c 空回车不触发空域名报错" "$_pmu_empty_c_out" "未提供待检测域名"
xmg_state_load >/dev/null 2>&1 || true
t_equals "domain_menu c 空回车后仍可正常输入新域名切换" "$(xmg_state_get PROXY_REALITY_SNI)" "ftp.tsukuba.wide.ad.jp"

xmg_proxy_apply --reality off >/dev/null 2>&1
XMG_MOCK_VPS_COUNTRY=JP xmg_proxy_reality_wizard <<< $'8443\n ftp.riken.jp , ftp.jaist.ac.jp \ny\n' >/dev/null 2>&1
t_equals "reality_wizard 多 SNI 逗号前后空格裁剪后同步 dest" "$(xmg_state_get PROXY_REALITY_DEST)" "ftp.riken.jp:443"

xmg_proxy_advanced_menu <<< $'5\n0\n' >/dev/null 2>&1
t_assert "高级菜单选项 5 生成 state.export.env" test -f "$XMG_ETC_DIR/xray/state.export.env"
t_contains "state.export.env 包含代理配置键" "$(cat "$XMG_ETC_DIR/xray/state.export.env")" "PROXY_REALITY_SNI=ftp.riken.jp,ftp.jaist.ac.jp"

# 恢复环境
if [ -n "$_PMU_HAS_HOME" ]; then export XMG_HOME="$_PMU_SAVED_HOME"; else unset XMG_HOME; fi
if [ -n "$_PMU_HAS_LIB" ]; then export XMG_LIB_DIR="$_PMU_SAVED_LIB"; else unset XMG_LIB_DIR; fi
if [ -n "$_PMU_HAS_ETC" ]; then export XMG_ETC_DIR="$_PMU_SAVED_ETC"; else unset XMG_ETC_DIR; fi
if [ -n "$_PMU_HAS_STATE_DIR" ]; then export XMG_XRAY_STATE_DIR="$_PMU_SAVED_STATE_DIR"; else unset XMG_XRAY_STATE_DIR; fi
if [ -n "$_PMU_HAS_STATE_FILE" ]; then export XMG_STATE_FILE="$_PMU_SAVED_STATE_FILE"; else unset XMG_STATE_FILE; fi
if [ -n "$_PMU_HAS_LOG" ]; then export XMG_LOG_DIR="$_PMU_SAVED_LOG"; else unset XMG_LOG_DIR; fi
if [ -n "$_PMU_HAS_BAK" ]; then export XMG_BACKUP_DIR="$_PMU_SAVED_BAK"; else unset XMG_BACKUP_DIR; fi
if [ -n "$_PMU_HAS_CFG" ]; then export XMG_XRAY_CONFIG="$_PMU_SAVED_CFG"; else unset XMG_XRAY_CONFIG; fi
if [ -n "$_PMU_HAS_BIN" ]; then export XMG_XRAY_BIN="$_PMU_SAVED_BIN"; else unset XMG_XRAY_BIN; fi
if [ -n "$_PMU_HAS_CFG_CMD" ]; then export XMG_XRAY_CONFIG_TESTCMD="$_PMU_SAVED_CFG_CMD"; else unset XMG_XRAY_CONFIG_TESTCMD; fi
if [ -n "$_PMU_HAS_RELOAD_CMD" ]; then export XMG_XRAY_RELOAD_TESTCMD="$_PMU_SAVED_RELOAD_CMD"; else unset XMG_XRAY_RELOAD_TESTCMD; fi
if [ -n "$_PMU_HAS_TEST_MODE" ]; then export XMG_TEST_MODE="$_PMU_SAVED_TEST_MODE"; else unset XMG_TEST_MODE; fi
if [ -n "$_PMU_HAS_NO_RELOAD" ]; then export XMG_PROXY_NO_RELOAD="$_PMU_SAVED_NO_RELOAD"; else unset XMG_PROXY_NO_RELOAD; fi
if [ -n "$_PMU_HAS_NO_CLEAR" ]; then export XMG_NO_CLEAR="$_PMU_SAVED_NO_CLEAR"; else unset XMG_NO_CLEAR; fi
if [ -n "$_PMU_HAS_PUB" ]; then export XMG_PUBLIC_HOST="$_PMU_SAVED_PUB"; else unset XMG_PUBLIC_HOST; fi
if [ -n "$_PMU_HAS_V4" ]; then export XMG_NET_IPV4="$_PMU_SAVED_V4"; else unset XMG_NET_IPV4; fi
if [ -n "$_PMU_HAS_V6" ]; then export XMG_NET_IPV6="$_PMU_SAVED_V6"; else unset XMG_NET_IPV6; fi
if [ -n "$_PMU_HAS_NAT" ]; then export XMG_NET_NAT="$_PMU_SAVED_NAT"; else unset XMG_NET_NAT; fi

unset _PMU_HAS_HOME _PMU_HAS_LIB _PMU_HAS_ETC _PMU_HAS_STATE_DIR _PMU_HAS_STATE_FILE
unset _PMU_HAS_LOG _PMU_HAS_BAK _PMU_HAS_CFG _PMU_HAS_BIN _PMU_HAS_CFG_CMD _PMU_HAS_RELOAD_CMD
unset _PMU_HAS_TEST_MODE _PMU_HAS_NO_RELOAD _PMU_HAS_NO_CLEAR _PMU_HAS_PUB _PMU_HAS_V4 _PMU_HAS_V6 _PMU_HAS_NAT
unset _PMU_SAVED_HOME _PMU_SAVED_LIB _PMU_SAVED_ETC _PMU_SAVED_STATE_DIR _PMU_SAVED_STATE_FILE
unset _PMU_SAVED_LOG _PMU_SAVED_BAK _PMU_SAVED_CFG _PMU_SAVED_BIN _PMU_SAVED_CFG_CMD _PMU_SAVED_RELOAD_CMD
unset _PMU_SAVED_TEST_MODE _PMU_SAVED_NO_RELOAD _PMU_SAVED_NO_CLEAR _PMU_SAVED_PUB _PMU_SAVED_V4 _PMU_SAVED_V6 _PMU_SAVED_NAT
unset _PMU_SRC _PMU_CERT _PMU_KEY _pmu_tbl _pmu_tbl_lines _pmu_l _pmu_links _pmu_links_bad_rc
unset _pmu_qr_dir _pmu_qr_out _pmu_free_both _pmu_free_one _pmu_snap_before
unset _pmu_edit_r_rc _pmu_edit_r_out _pmu_edit_s_rc _pmu_edit_s_out _pmu_edit_v_rc _pmu_edit_v_out
unset _pmu_off_snap _pmu_dom_off_rc _pmu_dom_off_out _pmu_dom_auto_rc _pmu_dom_auto_out
unset _pmu_dom_tbl_rc _pmu_dom_tbl_out _pmu_dom_g_rc _pmu_dom_g_out _pmu_dom_c_rc _pmu_dom_c_out
unset _pmu_wiz_s_rc _pmu_wiz_s_out _pmu_wiz_v_rc _pmu_wiz_v_out _pmu_wiz_r_cancel_snap _pmu_wiz_r_rc _pmu_wiz_r_out
unset _pmu_menu0_out _pmu_menu1_out _pmu_adv_out _pmu_fw_log _pmu_fw_out _pmu_iso_lib _pmu_iso_home _pmu_iso_out
unset _pmu_cert_snap _pmu_cert_log _pmu_def_crt _pmu_def_key _pmu_pause_log _pmu_pause_cnt _pmu_pl _pmu_empty_c_out
XMG_STATE=()
