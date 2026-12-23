#!/usr/bin/env bash
# shellcheck shell=bash
# 回归测试：WARP 模块及关联组件审计缺陷修复

AUDIT_TMP="$(mktemp -d)"
trap 'rm -rf "$AUDIT_TMP"' EXIT

export XMG_TEST_MODE=1
export XMG_LIB_DIR="${XMG_LIB_DIR:-$TESTS_DIR/../lib}"
export XMG_HOME="$AUDIT_TMP/xmg"
export XMG_ETC_DIR="$XMG_HOME/etc"
export XMG_STATE_FILE="$XMG_HOME/etc/xray/state.env"
export XMG_XRAY_CONFIG="$XMG_HOME/xray/config.json"
export XMG_WARP_DIR="$XMG_HOME/warp"
export XMG_WARP_ACCOUNT_FILE="$XMG_WARP_DIR/account.json"
export XMG_WARP_ENV_FILE="$XMG_WARP_DIR/warp.env"
export XMG_WARP_XRAY_OUTBOUND="$XMG_WARP_DIR/xray_warp.json"
export XMG_BACKUP_DIR="$AUDIT_TMP/backups"
export XMG_XRAY_ASSET_DIR="$AUDIT_TMP/assets"
export XMG_XRAY_GEOSITE_FILE="$XMG_XRAY_ASSET_DIR/geosite.dat"
export XMG_XRAY_GEOIP_FILE="$XMG_XRAY_ASSET_DIR/geoip.dat"
export XMG_SYSTEMD_DIR="$AUDIT_TMP/systemd"
export XMG_INITD_DIR="$AUDIT_TMP/init.d"
export XMG_XRAY_CONFIG_TESTCMD="true"
export XMG_XRAY_RELOAD_TESTCMD="true"
mkdir -p "$XMG_HOME/etc/xray" "$XMG_HOME/xray" "$XMG_BACKUP_DIR" "$XMG_XRAY_ASSET_DIR" "$XMG_SYSTEMD_DIR/multi-user.target.wants" "$XMG_INITD_DIR"

_mk_geodats() {
    dd if=/dev/zero of="$XMG_XRAY_GEOSITE_FILE" bs=1024 count=80 >/dev/null 2>&1
    dd if=/dev/zero of="$XMG_XRAY_GEOIP_FILE" bs=1024 count=40 >/dev/null 2>&1
}

# shellcheck source=/dev/null
source "$XMG_LIB_DIR/common.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/state.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/render.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/warp.sh"
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/doctor.sh"

# 1. _xmg_is_valid_ipv6 严格校验
t_assert "合法全量 IPv6 通过" _xmg_is_valid_ipv6 "2606:4700:110:8586:139e:b183:8c01:77fa"
t_assert "合法压缩 IPv6 CIDR 通过" _xmg_is_valid_ipv6 "2606:4700::1/128"
t_assert "合法 ::1 通过" _xmg_is_valid_ipv6 "::1"
t_assert "合法 :: 通过" _xmg_is_valid_ipv6 "::"
t_assert "合法 IPv4 映射 IPv6 通过" _xmg_is_valid_ipv6 "::ffff:192.0.2.1"
t_assert "拒绝尾随单冒号 2606:4700::1:" bash -c "source '$XMG_LIB_DIR/warp.sh'; ! _xmg_is_valid_ipv6 '2606:4700::1:'"
t_assert "拒绝前导单冒号 :1::2" bash -c "source '$XMG_LIB_DIR/warp.sh'; ! _xmg_is_valid_ipv6 ':1::2'"
t_assert "拒绝超长组 2606:4700:d0::12345" bash -c "source '$XMG_LIB_DIR/warp.sh'; ! _xmg_is_valid_ipv6 '2606:4700:d0::12345'"
t_assert "拒绝非法尾段 1.2.3.4::" bash -c "source '$XMG_LIB_DIR/warp.sh'; ! _xmg_is_valid_ipv6 '1.2.3.4::'"
t_assert "拒绝超范围 IPv4 映射 ::ffff:999.0.2.1" bash -c "source '$XMG_LIB_DIR/warp.sh'; ! _xmg_is_valid_ipv6 '::ffff:999.0.2.1'"

# 2. _xmg_warp_curl_family 识别 XMG_NET_STACK=ipv4_only
_fam_v4="$(unset XMG_MOCK_WARP_STACK; XMG_NET_STACK=ipv4_only XMG_NET_IPV4=1 XMG_NET_IPV6=1 _xmg_warp_curl_family)"
t_equals "XMG_NET_STACK=ipv4_only 返回 -4" "$_fam_v4" "-4"

# 3. _xmg_warp_parse_ping_stats 解析边界
_ps_frac="$(_xmg_warp_parse_ping_stats $'3 packets transmitted, 2 received, 0.5% packet loss, time 200ms\nrtt min/avg/max/mdev = 10.1/20.4/30.2/1.1 ms')"
t_equals "小数丢包 0.5% 不截断为 0" "$_ps_frac" "1|20"

_ps_100=0
_xmg_warp_parse_ping_stats $'3 packets transmitted, 0 received, 100.0% packet loss, time 200ms' >/dev/null 2>&1 || _ps_100=$?
t_equals "100.0% 丢包返回失败" "$_ps_100" "1"

_ps_ver=0
_xmg_warp_parse_ping_stats $'ping utility 1.2/3.4\n3 packets transmitted, 3 received, 0% packet loss' >/dev/null 2>&1 || _ps_ver=$?
t_equals "不把版本号 1.2/3.4 误匹配为 RTT" "$_ps_ver" "1"

_ps_alive="$(_xmg_warp_parse_ping_stats '162.159.192.1 is alive! (12.6 ms)')"
t_equals "兼容 is alive! (RTT ms)" "$_ps_alive" "0|13"

# 4. reserved: null / [] 不破坏导出 JSON、状态显示与自愈判定
mkdir -p "$XMG_WARP_DIR"
cat > "$XMG_WARP_ACCOUNT_FILE" <<'EOF'
{
  "private_key": "dGVzdHByaXZhdGVrZXkxMjM0NTY3ODkwMTIzNDU2Nzg=",
  "address_v4": "172.16.0.2",
  "address_v6": "2606:4700:110::2",
  "endpoint_v4": "162.159.192.1:2408",
  "reserved": null
}
EOF
_exp_null="$(XMG_MOCK_WARP_STACK=dual_stack xmg_warp_export_xray_outbound)"
t_assert "reserved: null 时导出仍为合法 JSON" "printf '%s' \"\$_exp_null\" | jq -e . >/dev/null"
t_equals "reserved: null 时导出回退 [0,0,0]" "$(printf '%s' "$_exp_null" | jq -c '.settings.reserved')" "[0,0,0]"
_st_null="$(XMG_MOCK_WARP_STACK=dual_stack xmg_warp_status)"
t_not_contains "reserved: null 时 status 不输出 [:null}]" "$_st_null" "null}"
t_contains "reserved: null 时 status 输出未记录" "$_st_null" "未记录"

# reserved: [] 在 _xmg_warp_register 0 时触发自愈重注册
cat > "$XMG_WARP_ACCOUNT_FILE" <<'EOF'
{
  "private_key": "oldkey",
  "address_v4": "172.16.0.2",
  "endpoint_v4": "162.159.192.1:2408",
  "reserved": []
}
EOF
_reg_res_out="$(
    XMG_MOCK_WARP_PRIVKEY="newpriv" \
    XMG_MOCK_WARP_PUBKEY="newpub" \
    XMG_MOCK_WARP_API_RESP='{"id":"dev-9","token":"tok-9","public_key":"WRONG_TOP_LEVEL_KEY=","config":{"client_id":"5hMK","interface":{"addresses":{"v4":"172.16.0.9","v6":"2606:4700:110::9"}},"peers":[{"public_key":"RIGHT_PEER_PUBKEY=","endpoint":{"v4":"162.159.193.1:2408","v6":"[2606:4700:d0::a29f:c002]:2408"}}]}}' \
    _xmg_warp_register 0 2>&1
)"
t_contains "reserved: [] 触发自愈重注册" "$_reg_res_out" "缺失 WireGuard 3 字节保留标识"
t_equals "register 提取 peers[0].public_key 而非顶层 public_key" "$(jq -r '.peer_public_key' "$XMG_WARP_ACCOUNT_FILE")" "RIGHT_PEER_PUBKEY="
t_equals "register 正确解码 client_id 为 reserved" "$(jq -c '.reserved' "$XMG_WARP_ACCOUNT_FILE")" "[230,19,10]"

# 5. _xmg_warp_account_set_ep 无 jq 路径免疫 Bash 5.2+ patsub_replacement (&)
_amp_acc="$AUDIT_TMP/amp_acc.json"
printf '{"private_key":"k","endpoint_v4":"162.159.192.1:2408"}\n' > "$_amp_acc"
(
    export XMG_WARP_ACCOUNT_FILE="$_amp_acc"
    jq() { return 127; }
    _xmg_warp_account_set_ep "endpoint_v4" "ep&value:2408"
)
t_assert "无 jq 设置含 & 的值仍为合法 JSON" jq -e . "$_amp_acc"
t_equals "无 jq 不误展开 &" "$(jq -r '.endpoint_v4' "$_amp_acc")" "ep&value:2408"

# 6. _xmg_warp_is_std_b64_key 严格字符集校验
t_assert "拒绝 44 字符非法 base64 字符" bash -c "source '$XMG_LIB_DIR/warp.sh'; ! _xmg_warp_is_std_b64_key '!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!='"
t_assert "接受合法 44 字符标准 base64 密钥" _xmg_warp_is_std_b64_key "yAn0MockPrivateKeyBase64ForTestOnly12345678="

# 7. _xmg_warp_local_socks_proxy_url 账号密码 URL 编码
cat > "$AUDIT_TMP/enc_cfg.json" <<'EOF'
{"inbounds":[{"protocol":"socks","listen":"0.0.0.0","port":1088,"settings":{"users":[{"user":"u@1","pass":"p:a/s#s"}]}}]}
EOF
_enc_url="$(XMG_XRAY_CONFIG="$AUDIT_TMP/enc_cfg.json" _xmg_warp_local_socks_proxy_url)"
t_equals "SOCKS5 URL 对账号密码进行百分号编码" "$_enc_url" "socks5h://u%401:p%3Aa%2Fs%23s@127.0.0.1:1088"

# 8. _xmg_warp_is_split_active_ro 检查 XMG_XRAY_GEO_DISABLE=1
_mk_geodats
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 1
t_assert "分流激活时 _xmg_warp_is_split_active_ro 返回 0" _xmg_warp_is_split_active_ro
t_assert "XMG_XRAY_GEO_DISABLE=1 时返回 1" bash -c "XMG_XRAY_GEO_DISABLE=1; export XMG_STATE_FILE='$XMG_STATE_FILE' XMG_XRAY_GEOSITE_FILE='$XMG_XRAY_GEOSITE_FILE' XMG_XRAY_GEO_DISABLE; source '$XMG_LIB_DIR/warp.sh'; ! _xmg_warp_is_split_active_ro"

# 9. xmg_warp_enable：缺 XMG_WARP_DIR、保留自定义 finalRules、外部配置缺 direct 补齐、不静默覆盖 alt_cfg
rm -rf "$XMG_WARP_DIR"
_ext_cfg="$AUDIT_TMP/ext_split.json"
_alt_cfg="$XMG_HOME/xray/config.json"
printf '{"sentinel":"keep-me"}\n' > "$_alt_cfg"
cat > "$_ext_cfg" <<'EOF'
{
  "outbounds": [
    {"protocol": "freedom", "tag": "custom-free", "settings": {"finalRules": [{"action": "block", "ip": ["10.0.0.0/8"]}]}}
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {"type": "field", "outboundTag": "blocked", "domain": ["geosite:category-ads-all"]}
    ]
  }
}
EOF
XMG_XRAY_CONFIG="$_ext_cfg" \
XMG_MOCK_WARP_STACK="dual_stack" \
XMG_MOCK_WARP_PRIVKEY="yAn0MockPrivateKeyBase64ForTestOnly12345678=" \
XMG_MOCK_WARP_PUBKEY="zBn0MockPublicKeyBase64ForTestOnly123456789=" \
XMG_MOCK_WARP_API_RESP='{"id":"d1","token":"t1","config":{"client_id":"5hMK","interface":{"addresses":{"v4":"172.16.0.2","v6":"2606:4700:110::2"}},"peers":[{"public_key":"bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="}]}}' \
xmg_warp_enable global >/dev/null 2>&1
t_equals "分流模式缺少 direct 出站时自动补齐并置顶" "$(jq -r '.outbounds[0].tag' "$_ext_cfg")" "direct"
t_equals "保留自定义 freedom.settings.finalRules" "$(jq -c '.outbounds[] | select(.tag=="custom-free") | .settings.finalRules' "$_ext_cfg")" '[{"action":"block","ip":["10.0.0.0/8"]}]'
t_equals "不静默覆盖独立的 alt_cfg" "$(jq -r '.sentinel' "$_alt_cfg")" "keep-me"
t_equals "routing.rules 中 blocked 规则排在 warp-out 分流前" \
    "$(jq -r '[.routing.rules[] | .outboundTag] | join(",")' "$_ext_cfg")" "direct,blocked,warp-out"

# 10. 无 jq 分流模式：_relax_mode=split 且输出文案不为「已置顶为全局出站」
_no_jq_out="$(
    export XMG_WARP_NO_JQ=1 XMG_XRAY_CONFIG="$_alt_cfg" XMG_MOCK_WARP_STACK=ipv6_only
    xmg_state_set PROXY_SOCKS_ENABLED 1
    xmg_state_set PROXY_SOCKS_USER "u1"
    xmg_state_set PROXY_SOCKS_PASS "StrongPass123456!"
    xmg_state_set XRAY_GEO_ENABLED 1
    xmg_state_set XRAY_GEO_WARP_SPLIT 1
    xmg_warp_enable global 2>&1
)"
t_not_contains "无 jq 分流模式不再误报已置顶为全局出站" "$_no_jq_out" "已置顶为全局出站"
t_contains "无 jq 分流模式输出部分分流文案" "$_no_jq_out" "部分分流"

# 10b. 无 jq _xmg_warp_relax_stack_strategy mode=split 不修改 direct.domainStrategy，仅放宽 dns.queryStrategy
_split_relax_cfg="$AUDIT_TMP/split_relax.json"
cat > "$_split_relax_cfg" <<'EOF'
{
  "dns": {"queryStrategy": "UseIPv6"},
  "outbounds": [
    {"tag": "direct", "protocol": "freedom", "streamSettings": {"sockopt": {"domainStrategy": "UseIPv6"}}}
  ],
  "routing": {"domainStrategy": "IPIfNonMatch", "rules": []}
}
EOF
XMG_WARP_NO_JQ=1 XMG_MOCK_WARP_STACK=ipv6_only _xmg_warp_relax_stack_strategy "$_split_relax_cfg" split "172.16.0.2" >/dev/null 2>&1
t_equals "无 jq split 放宽 dns.queryStrategy 为 UseIP" "$(jq -r '.dns.queryStrategy' "$_split_relax_cfg")" "UseIP"
t_equals "无 jq split 保持 direct.domainStrategy 为 UseIPv6" "$(jq -r '.outbounds[0].streamSettings.sockopt.domainStrategy' "$_split_relax_cfg")" "UseIPv6"

# 10c. xmg_warp_enable 导出失败时回滚 xray_warp.json 与 XMG_STATE_STAGE，不留 .warp-txn.* 目录
_rb_out="$XMG_WARP_XRAY_OUTBOUND"
mkdir -p "$XMG_WARP_DIR"
printf '{"orig":"outbound"}\n' > "$_rb_out"
unset XMG_STATE_STAGE; declare -gA XMG_STATE_STAGE=([KEEP_STAGE]=yes)
_rb_rc=0
(
    xmg_warp_export_xray_outbound() { printf '{"broken":true}\n' > "$1"; return 1; }
    XMG_XRAY_CONFIG="$_ext_cfg" xmg_warp_enable global >/dev/null 2>&1
) || _rb_rc=$?
t_equals "export 失败时 xmg_warp_enable 返回 1" "$_rb_rc" "1"
t_equals "export 失败时回滚 xray_warp.json" "$(jq -r '.orig' "$_rb_out")" "outbound"
t_assert "export 失败时不遗留 .warp-txn.* 目录" "test -z \"\$(find '$XMG_WARP_DIR' -maxdepth 1 -name '.warp-txn.*' 2>/dev/null)\""

# 10d. 分流模式下 _xmg_warp_select_probe_proxy 绕过主 SOCKS 改用临时探测实例
_probe_log="$AUDIT_TMP/probe.log"
: > "$_probe_log"
_sp_url="" _sp_eph=0
(
    _xmg_warp_is_split_active_ro() { return 0; }
    _xmg_warp_local_socks_proxy_url() { printf 'MAIN_SOCKS\n' >> "$_probe_log"; printf 'socks5h://127.0.0.1:1080\n'; }
    _xmg_warp_start_ephemeral_socks() { printf 'EPH_SOCKS\n' >> "$_probe_log"; _XMG_WARP_EPHEMERAL_URL='socks5h://127.0.0.1:39999'; return 0; }
    printf '{"private_key":"k"}\n' > "$XMG_WARP_ACCOUNT_FILE"
    _xmg_warp_select_probe_proxy _sp_url _sp_eph
    printf 'RES:%s|%s\n' "$_sp_url" "$_sp_eph" >> "$_probe_log"
)
t_not_contains "分流模式探测不走主 SOCKS" "$(cat "$_probe_log")" "MAIN_SOCKS"
t_contains "分流模式探测改用临时 WARP SOCKS" "$(cat "$_probe_log")" "EPH_SOCKS"
t_contains "分流模式探测返回临时 URL 与标志" "$(cat "$_probe_log")" "RES:socks5h://127.0.0.1:39999|1"

# 11. xmg_warp_disable 无 config.json 时也提交 state.env WARP_ENABLED=0
xmg_state_set WARP_ENABLED 1
_xmg_warp_env_set "WARP_ENABLED=1"
XMG_XRAY_CONFIG="$AUDIT_TMP/does_not_exist.json" xmg_warp_disable >/dev/null 2>&1
t_equals "无 config.json 停用后 state.env 为 0" "$(xmg_state_get WARP_ENABLED)" "0"
t_contains "无 config.json 停用后 warp.env 为 0" "$(cat "$XMG_WARP_ENV_FILE")" "WARP_ENABLED=0"

# 12. xmg_warp_uninstall：disable 失败时中止且不删 XMG_WARP_DIR；成功时清理 state.env WARP_* 键与 systemd wants 软链
mkdir -p "$XMG_WARP_DIR"
printf '{"private_key":"keep"}\n' > "$XMG_WARP_ACCOUNT_FILE"
_uni_fail_rc=0
(
    xmg_warp_disable() { return 1; }
    xmg_warp_uninstall >/dev/null 2>&1
) || _uni_fail_rc=$?
t_equals "uninstall 在 disable 失败时返回 1" "$_uni_fail_rc" "1"
t_assert "uninstall 在 disable 失败时不删除 XMG_WARP_DIR" test -d "$XMG_WARP_DIR"

xmg_state_set WARP_ENABLED 1
xmg_state_set WARP_PRIVATE_KEY "secret-pk"
xmg_state_set PROXY_SOCKS_PORT 1080
XMG_XRAY_CONFIG="$AUDIT_TMP/does_not_exist.json" xmg_warp_uninstall >/dev/null 2>&1
t_not_contains "uninstall 清理 state.env 中的 WARP_ENABLED" "$(cat "$XMG_STATE_FILE")" "WARP_ENABLED="
t_not_contains "uninstall 清理 state.env 中的 WARP_PRIVATE_KEY" "$(cat "$XMG_STATE_FILE")" "WARP_PRIVATE_KEY="
t_contains "uninstall 保留非 WARP state 键" "$(cat "$XMG_STATE_FILE")" "PROXY_SOCKS_PORT=1080"

# 13. _xmg_doctor_get_warp_status：warp.env 优先于 state.env 且分流模式识别准确
xmg_state_set WARP_ENABLED 0
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 1
mkdir -p "$XMG_WARP_DIR"
printf 'WARP_ENABLED=1\nWARP_STACK=ipv4\n' > "$XMG_WARP_ENV_FILE"
_doc_st="$(_xmg_doctor_get_warp_status)"
t_contains "doctor 以 warp.env 优先并显示分流模式" "$_doc_st" "已启用 (分流/ipv4)"

# 14. lib/xray.sh 外部配置 IPv6-only 双向切换 --warp-split 同步 domainStrategy / queryStrategy
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/xray.sh"
_v6_ext="$AUDIT_TMP/v6_ext.json"
cat > "$_v6_ext" <<'EOF'
{
  "dns": {"queryStrategy": "UseIP"},
  "outbounds": [
    {"tag": "warp-out", "protocol": "wireguard", "settings": {"address": ["172.16.0.2/32", "2606:4700:110::2/128"]}},
    {"tag": "direct", "protocol": "freedom", "streamSettings": {"sockopt": {"domainStrategy": "UseIP"}}},
    {"tag": "blocked", "protocol": "blackhole"}
  ],
  "routing": {"domainStrategy": "AsIs", "rules": []}
}
EOF
xmg_state_set PROXY_SOCKS_ENABLED 0
xmg_state_set PROXY_VLESS_ENABLED 0
xmg_state_set PROXY_REALITY_ENABLED 0
xmg_state_set PROXY_SS2022_ENABLED 0
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 0
XMG_XRAY_CONFIG="$_v6_ext" XMG_NET_IPV4=0 XMG_NET_IPV6=1 xmg_xray_geo_cmd config --warp-split on >/dev/null 2>&1
t_equals "IPv6-only global->split 将 direct.domainStrategy 收紧为 UseIPv6" \
    "$(jq -r '.outbounds[] | select(.tag=="direct") | .streamSettings.sockopt.domainStrategy' "$_v6_ext")" "UseIPv6"
# 模拟 split 状态下 dns.queryStrategy 为 UseIPv6 后切回 global
jq '.dns.queryStrategy = "UseIPv6"' "$_v6_ext" > "$_v6_ext.tmp" && mv -f "$_v6_ext.tmp" "$_v6_ext"
XMG_XRAY_CONFIG="$_v6_ext" XMG_NET_IPV4=0 XMG_NET_IPV6=1 xmg_xray_geo_cmd config --warp-split off >/dev/null 2>&1
t_equals "IPv6-only split->global 将 dns.queryStrategy 放宽为 UseIP" \
    "$(jq -r '.dns.queryStrategy' "$_v6_ext")" "UseIP"

# 15. lib/proxy.sh：--file 导入 WARP_ENABLED=1 缺私钥拒绝 & 有私钥同步 warp.env
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/proxy.sh"
rm -f "$XMG_WARP_ACCOUNT_FILE" "$XMG_WARP_ENV_FILE"
_imp_bad="$AUDIT_TMP/bad_state.env"
printf 'PROXY_SOCKS_ENABLED=1\nPROXY_SOCKS_PORT=1080\nWARP_ENABLED=1\nWARP_PRIVATE_KEY=\n' > "$_imp_bad"
_imp_bad_rc=0
XMG_XRAY_CONFIG="$AUDIT_TMP/imp_cfg.json" xmg_proxy_apply --file "$_imp_bad" >/dev/null 2>&1 || _imp_bad_rc=$?
t_equals "proxy apply --file 缺 WARP 私钥返回 2" "$_imp_bad_rc" "2"

_imp_ok="$AUDIT_TMP/ok_state.env"
printf 'PROXY_SOCKS_ENABLED=1\nPROXY_SOCKS_PORT=1080\nPROXY_SOCKS_USER=u1\nPROXY_SOCKS_PASS=StrongPass123456!\nWARP_ENABLED=1\nWARP_STACK=ipv4\nWARP_PRIVATE_KEY=yAn0MockPrivateKeyBase64ForTestOnly12345678=\nWARP_IPV4=172.16.0.2\n' > "$_imp_ok"
XMG_XRAY_CONFIG="$AUDIT_TMP/imp_cfg.json" xmg_proxy_apply --file "$_imp_ok" >/dev/null 2>&1
t_contains "proxy apply --file 同步 warp.env WARP_ENABLED=1" "$(cat "$XMG_WARP_ENV_FILE")" "WARP_ENABLED=1"
t_contains "proxy apply --file 同步 warp.env WARP_STACK=ipv4" "$(cat "$XMG_WARP_ENV_FILE")" "WARP_STACK=ipv4"

# 16. lib/proxy.sh xmg_proxy_status DNS 策略识别 IPv6-only + WARP_STACK=ipv6 与 IPv4-only
xmg_state_set WARP_ENABLED 1
xmg_state_set WARP_STACK ipv6
xmg_state_set WARP_IPV4 172.16.0.2
_ps_v6="$(XMG_NET_STACK=ipv6_only XMG_NET_IPV4=0 XMG_NET_IPV6=1 xmg_proxy_status 2>/dev/null || true)"
t_contains "proxy status IPv6-only + WARP_STACK=ipv6 显示 UseIPv6" "$_ps_v6" "UseIPv6"
xmg_state_set WARP_STACK ipv4
xmg_state_set WARP_IPV6 ""
_ps_v4="$(XMG_NET_STACK=ipv4_only XMG_NET_IPV4=1 XMG_NET_IPV6=0 xmg_proxy_status 2>/dev/null || true)"
t_contains "proxy status IPv4-only + WARP_STACK=ipv4 显示 UseIPv4" "$_ps_v4" "UseIPv4"

# 17. lib/warp.sh _xmg_warp_register HTTP 非 2xx 与 last_http 保留测试（文件计数，避免 $(curl ...) 子 shell 计数丢失）
_reg17_cnt="$AUDIT_TMP/reg17.cnt"
printf '0' > "$_reg17_cnt"
_reg_err_out="$(
    curl() {
        case "$*" in *cloudflareclient.com*) ;; *) return 7 ;; esac
        local _c=0 _out_f="" _prev=""
        _c="$(cat "$_reg17_cnt")"; _c=$((_c + 1)); printf '%s' "$_c" > "$_reg17_cnt"
        for _a in "$@"; do [ "$_prev" = "-o" ] && _out_f="$_a"; _prev="$_a"; done
        if [ "$_c" -eq 1 ]; then
            [ -n "$_out_f" ] && printf '{"id":"err-id","message":"rate limited"}\n' > "$_out_f"
            printf '429'
            return 0
        fi
        printf '000'
        return 7
    }
    unset XMG_MOCK_WARP_API_RESP
    XMG_MOCK_WARP_STACK="ipv4_only" XMG_NET_IPV4=1 XMG_NET_IPV6=0 XMG_MOCK_WARP_PRIVKEY="priv" XMG_MOCK_WARP_PUBKEY="pub"
    _xmg_warp_register 1 2>&1 || true
)"
t_equals "register [429,000,000] 实际请求全部 3 个端点" "$(cat "$_reg17_cnt")" "3"
t_contains "register 拒绝非 2xx 且保留首个 429 状态码（不输出 000000）" "$_reg_err_out" "HTTP 429"
t_not_contains "register 不输出 000000" "$_reg_err_out" "000000"

# 18. lib/uninstall.sh xmg_uninstall_cleanup_openrc_artifacts 支持清理悬空软链
# shellcheck source=/dev/null
source "$XMG_LIB_DIR/uninstall.sh"
ln -s "/nonexistent/xmg-warp-target" "$XMG_INITD_DIR/xmg-warp" 2>/dev/null || true
if [ -L "$XMG_INITD_DIR/xmg-warp" ]; then
    xmg_uninstall_cleanup_openrc_artifacts >/dev/null 2>&1 || true
    t_assert "uninstall 清理 OpenRC 悬空软链 xmg-warp" test ! -L "$XMG_INITD_DIR/xmg-warp"
else
    printf '  [SKIP] 当前文件系统不支持 POSIX symlink，跳过悬空软链断言\n'
fi

# 19. lib/proxy.sh GEO 降级重试时告警 WARP 分流已切为全局接管
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 1
xmg_state_set WARP_ENABLED 1
xmg_state_set WARP_STACK dual
xmg_state_set WARP_PRIVATE_KEY "yAn0MockPrivateKeyBase64ForTestOnly12345678="
xmg_state_set WARP_IPV4 "172.16.0.2"
_dg_out="$(
    _dg_calls=0
    xmg_state_commit() {
        _dg_calls=$((_dg_calls + 1))
        if [ "$_dg_calls" -eq 1 ]; then
            xmg_state_stage_clear
            return 3
        fi
        return 0
    }
    XMG_XRAY_CONFIG="$AUDIT_TMP/dg_cfg.json" xmg_proxy_apply --socks on --socks-user u1 --socks-pass StrongPass123456! 2>&1
)"
t_contains "GEO 降级重试时明确告警 WARP 分流被切为全局" "$_dg_out" "全局接管"

# 20. [P1.1 + P3.8] 规则仅维护托管 geo_rules / ws_rules，保留用户自定义相对顺序与非托管 warp-out 规则
_mk_geodats
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 1
_ord_split_cfg="$AUDIT_TMP/ord_split.json"
cat > "$_ord_split_cfg" <<'EOF'
{
  "outbounds": [
    {"tag": "direct", "protocol": "freedom"},
    {"tag": "proxy-alt", "protocol": "freedom"},
    {"tag": "blocked", "protocol": "blackhole"}
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {"type": "field", "domain": ["domain:cn-allow.example"], "outboundTag": "direct"},
      {"type": "field", "domain": ["geosite:category-ads-all"], "outboundTag": "blocked"},
      {"type": "field", "domain": ["domain:openai.com"], "outboundTag": "direct"},
      {"type": "field", "domain": ["geosite:netflix"], "outboundTag": "proxy-alt"},
      {"type": "field", "domain": ["geosite:youtube"], "outboundTag": "blocked"}
    ]
  }
}
EOF
XMG_XRAY_CONFIG="$_ord_split_cfg" \
XMG_MOCK_WARP_STACK="dual_stack" \
XMG_MOCK_WARP_PRIVKEY="yAn0MockPrivateKeyBase64ForTestOnly12345678=" \
XMG_MOCK_WARP_PUBKEY="zBn0MockPublicKeyBase64ForTestOnly123456789=" \
XMG_MOCK_WARP_API_RESP='{"id":"d1","token":"t1","config":{"client_id":"5hMK","interface":{"addresses":{"v4":"172.16.0.2","v6":"2606:4700:110::2"}},"peers":[{"public_key":"bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="}]}}' \
xmg_warp_enable global >/dev/null 2>&1
t_equals "warp.sh 分流保留自定义白名单/AI直连/第三方出站/自定义阻断顺序且托管 ws 位于其后" \
    "$(jq -r '[.routing.rules[] | (if .domain then (.domain[0] + "->" + .outboundTag) else ("ssh->" + .outboundTag) end)] | join(",")' "$_ord_split_cfg")" \
    "ssh->direct,domain:cn-allow.example->direct,geosite:category-ads-all->blocked,domain:openai.com->direct,geosite:netflix->proxy-alt,geosite:youtube->blocked,geosite:openai->warp-out"

# 已存在托管 ws_rule 且其后有自定义 catchall 时，原地替换保持托管 ws 在 catchall 之前且自定义 AI 例外在 ws 之前
_ord_ws_cfg="$AUDIT_TMP/ord_ws.json"
cat > "$_ord_ws_cfg" <<'EOF'
{
  "outbounds": [
    {"tag": "direct", "protocol": "freedom"},
    {"tag": "warp-out", "protocol": "wireguard", "settings": {"address": ["172.16.0.2/32"]}},
    {"tag": "blocked", "protocol": "blackhole"}
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {"type": "field", "domain": ["domain:cn-allow.example"], "outboundTag": "direct"},
      {"type": "field", "domain": ["geosite:cn"], "outboundTag": "blocked"},
      {"type": "field", "domain": ["domain:openai.com"], "outboundTag": "direct"},
      {"type": "field", "domain": ["geosite:openai","geosite:anthropic","geosite:google-gemini","geosite:netflix"], "outboundTag": "warp-out"},
      {"type": "field", "network": "tcp,udp", "outboundTag": "direct"}
    ]
  }
}
EOF
xmg_state_set PROXY_SOCKS_ENABLED 0
xmg_state_set PROXY_VLESS_ENABLED 0
xmg_state_set PROXY_REALITY_ENABLED 0
xmg_state_set PROXY_SS2022_ENABLED 0
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 1
XMG_XRAY_CONFIG="$_ord_ws_cfg" XMG_NET_IPV4=1 XMG_NET_IPV6=1 xmg_xray_geo_cmd config --ads on --cn on --private on --warp-split on >/dev/null 2>&1
t_equals "xray.sh 保留白名单在托管 geo 前、AI 直连在托管 ws 前、catchall 在托管 ws 后" \
    "$(jq -r '[.routing.rules[] | (if .domain then (.domain[0] + "->" + .outboundTag) elif .ip then (.ip[0] + "->" + .outboundTag) else ("catchall->" + .outboundTag) end)] | join(",")' "$_ord_ws_cfg")" \
    "domain:cn-allow.example->direct,geosite:category-ads-all->blocked,geoip:private->blocked,domain:openai.com->direct,geosite:openai->warp-out,catchall->direct"

# 全局模式：保留自定义 direct/blocked 相对顺序与带额外条件的自定义 warp-out 规则，移除托管 4 标签规则
xmg_state_set XRAY_GEO_WARP_SPLIT 0
_ord_glob_cfg="$AUDIT_TMP/ord_glob.json"
cat > "$_ord_glob_cfg" <<'EOF'
{
  "outbounds": [
    {"tag": "direct", "protocol": "freedom"},
    {"tag": "blocked", "protocol": "blackhole"}
  ],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {"type": "field", "domain": ["domain:allow-first.example"], "outboundTag": "direct"},
      {"type": "field", "domain": ["geosite:youtube"], "outboundTag": "blocked"},
      {"type": "field", "inboundTag": ["vip"], "domain": ["domain:vip.example"], "outboundTag": "warp-out"},
      {"type": "field", "domain": ["geosite:openai","geosite:anthropic","geosite:google-gemini","geosite:netflix"], "outboundTag": "warp-out"}
    ]
  }
}
EOF
XMG_XRAY_CONFIG="$_ord_glob_cfg" XMG_MOCK_WARP_STACK="dual_stack" xmg_warp_enable global >/dev/null 2>&1
t_equals "全局模式保留自定义 direct/blocked 相对顺序与带额外条件 warp-out，剥离托管 4 标签" \
    "$(jq -r '[.routing.rules[] | (if .domain then (.domain[0] + "->" + .outboundTag) else ("ssh->" + .outboundTag) end)] | join(",")' "$_ord_glob_cfg")" \
    "ssh->direct,domain:allow-first.example->direct,geosite:youtube->blocked,domain:vip.example->warp-out"

# 重复托管 ws_rules 且托管 ws_rule 位于自定义 direct 之前：去重并保留相对顺序
_ord_dup_cfg="$AUDIT_TMP/ord_dup.json"
cat > "$_ord_dup_cfg" <<'EOF'
{
  "outbounds": [
    {"tag": "direct", "protocol": "freedom"},
    {"tag": "warp-out", "protocol": "wireguard", "settings": {"address": ["172.16.0.2/32"]}},
    {"tag": "blocked", "protocol": "blackhole"}
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {"type": "field", "domain": ["geosite:netflix","geosite:google-gemini","geosite:anthropic","geosite:openai"], "outboundTag": "warp-out"},
      {"type": "field", "domain": ["domain:keep.example"], "outboundTag": "direct"},
      {"type": "field", "domain": ["geosite:openai","geosite:anthropic","geosite:google-gemini","geosite:netflix"], "outboundTag": "warp-out"},
      {"type": "field", "domain": ["geosite:cn"], "outboundTag": "blocked"},
      {"type": "field", "domain": ["domain:tail.example"], "outboundTag": "direct"}
    ]
  }
}
EOF
xmg_state_set PROXY_SOCKS_ENABLED 0
xmg_state_set PROXY_VLESS_ENABLED 0
xmg_state_set PROXY_REALITY_ENABLED 0
xmg_state_set PROXY_SS2022_ENABLED 0
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 1
XMG_XRAY_CONFIG="$_ord_dup_cfg" XMG_NET_IPV4=1 XMG_NET_IPV6=1 xmg_xray_geo_cmd config --ads on --cn on --private on --warp-split on >/dev/null 2>&1
t_equals "xray.sh 去重重复托管 ws_rules 且保留 keep/tail 自定义规则相对顺序" \
    "$(jq -r '[.routing.rules[] | (if .domain then (.domain[0] + "->" + .outboundTag) else (.ip[0] + "->" + .outboundTag) end)] | join(",")' "$_ord_dup_cfg")" \
    "domain:keep.example->direct,geosite:category-ads-all->blocked,geoip:private->blocked,geosite:openai->warp-out,domain:tail.example->direct"

# 21. [P1.2] 无 render.sh 回退与空值键一致性（_xmg_render_warp_split_active == _xmg_warp_is_split_active_ro）
_mk_geodats
xmg_state_set XRAY_GEO_ENABLED 0
xmg_state_set XRAY_GEO_WARP_SPLIT 1
_div_render=0; _div_warp=0
(
    unset XMG_STATE XMG_STATE_STAGE
    declare -gA XMG_STATE=([XRAY_GEO_ENABLED]="" [XRAY_GEO_WARP_SPLIT]="") XMG_STATE_STAGE=()
    _xmg_render_warp_split_active "1" && _div_render=1 || _div_render=0
    _xmg_warp_is_split_active_ro && _div_warp=1 || _div_warp=0
    printf '%s|%s\n' "$_div_render" "$_div_warp"
) > "$AUDIT_TMP/div_res"
t_equals "空值键时 _xmg_render_warp_split_active 与 _xmg_warp_is_split_active_ro 均读 state.env 返回 0|0" \
    "$(cat "$AUDIT_TMP/div_res")" "0|0"

xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 1
_norender_cfg="$AUDIT_TMP/norender.json"
cat > "$_norender_cfg" <<'EOF'
{"outbounds":[{"tag":"direct","protocol":"freedom"},{"tag":"blocked","protocol":"blackhole"}]}
EOF
(
    unset -f _xmg_render_warp_split_active
    unset XMG_STATE XMG_STATE_STAGE
    declare -gA XMG_STATE=() XMG_STATE_STAGE=()
    XMG_XRAY_CONFIG="$_norender_cfg" XMG_MOCK_WARP_STACK="dual_stack" xmg_warp_enable global >/dev/null 2>&1
)
t_equals "无 render.sh 且未加载 XMG_STATE 时 xmg_warp_enable 仍识别分流并保持 direct 置顶" \
    "$(jq -r '.outbounds[0].tag' "$_norender_cfg")" "direct"

# 22. [P1.3] xmg_warp_status 包入子 shell 且安装 EXIT/INT/TERM trap 回收临时 SOCKS（含真实后台子进程与临时目录）
_st_trap_log="$AUDIT_TMP/st_trap.log"
: > "$_st_trap_log"
_st_trap_pid_f="$AUDIT_TMP/st_trap.pid"
_st_trap_dir="$AUDIT_TMP/st_trap_eph"
mkdir -p "$_st_trap_dir"
_st_trap_rc=0
(
    _xmg_warp_read_local_state() { printf -v "$1" '%s' 1; printf -v "$2" '%s' dual; }
    _xmg_warp_is_split_active_ro() { return 0; }
    _xmg_warp_select_probe_proxy() {
        sleep 60 &
        _XMG_WARP_EPHEMERAL_PID="$!"
        _XMG_WARP_EPHEMERAL_DIR="$_st_trap_dir"
        _XMG_WARP_EPHEMERAL_URL='socks5h://127.0.0.1:39998'
        printf '%s' "$_XMG_WARP_EPHEMERAL_PID" > "$_st_trap_pid_f"
        printf -v "$1" '%s' "$_XMG_WARP_EPHEMERAL_URL"
        printf -v "$2" '%s' 1
        return 0
    }
    curl() {
        case "$*" in
            *-x*) kill -TERM "$BASHPID" 2>/dev/null || exit 143 ;;
            *) printf 'ip=203.0.113.1\nloc=US\ncolo=SFO\nwarp=off\n' ;;
        esac
    }
    XMG_TEST_MODE=0 xmg_warp_status >/dev/null 2>&1
) || _st_trap_rc=$?
_st_child_pid="$(cat "$_st_trap_pid_f" 2>/dev/null || true)"
sleep 0.1
t_assert "xmg_warp_status 收到 TERM 后杀死真实后台子进程" "test -n \"\$_st_child_pid\" && ! kill -0 \"\$_st_child_pid\" 2>/dev/null"
t_assert "xmg_warp_status 收到 TERM 后清理临时目录" test ! -d "$_st_trap_dir"

# 23. [P1.4 + P3.12] lib/xray.sh 先解析软链目标再在目标目录 mktemp，且 commit_draft 失败时回滚
_sym_real_dir="$AUDIT_TMP/sym_real"
_sym_link_dir="$AUDIT_TMP/sym_link"
mkdir -p "$_sym_real_dir" "$_sym_link_dir"
cat > "$_sym_real_dir/real.json" <<'EOF'
{"outbounds":[{"tag":"direct","protocol":"freedom"},{"tag":"blocked","protocol":"blackhole"}],"routing":{"domainStrategy":"AsIs","rules":[]}}
EOF
ln -s "$_sym_real_dir/real.json" "$_sym_link_dir/config.json" 2>/dev/null || true
if [ -L "$_sym_link_dir/config.json" ]; then
    _mktemp_log="$AUDIT_TMP/mktemp_xray.log"
    : > "$_mktemp_log"
    _rb_geo_rc=0
    (
        xmg_state_commit_draft() { return 1; }
        mktemp() { printf '%s\n' "$*" >> "$_mktemp_log"; command mktemp "$@"; }
        XMG_XRAY_CONFIG="$_sym_link_dir/config.json" xmg_xray_geo_cmd config --cn on --ads on --private on >/dev/null 2>&1
    ) || _rb_geo_rc=$?
    t_equals "xmg_state_commit_draft 失败时 geo 更新返回 1" "$_rb_geo_rc" "1"
    t_contains "mktemp 在真实软链目标目录创建临时文件" "$(cat "$_mktemp_log")" "$_sym_real_dir/real.json.geo."
    t_equals "xmg_state_commit_draft 失败时回滚真实配置文件内容" "$(jq -c '.routing.rules' "$_sym_real_dir/real.json")" "[]"
else
    printf '  [SKIP] 当前文件系统不支持 POSIX symlink，跳过软链 mktemp 与回滚断言\n'
    _rb_direct_cfg="$_sym_real_dir/direct_rb.json"
    printf '{"outbounds":[{"tag":"direct","protocol":"freedom"}],"routing":{"domainStrategy":"AsIs","rules":[]}}\n' > "$_rb_direct_cfg"
    _rb_d_rc=0
    (
        xmg_state_commit_draft() { return 1; }
        XMG_XRAY_CONFIG="$_rb_direct_cfg" xmg_xray_geo_cmd config --cn on --ads on --private on >/dev/null 2>&1
    ) || _rb_d_rc=$?
    t_equals "xmg_state_commit_draft 失败时返回 1（非软链）" "$_rb_d_rc" "1"
    t_equals "xmg_state_commit_draft 失败时回滚配置（非软链）" "$(jq -c '.routing.rules' "$_rb_direct_cfg")" "[]"
fi

# 24. [P1.5] xmg_proxy_apply --file 仅传 WARP_STACK 时不覆盖 warp.env 的 WARP_ENABLED，且内联写回失败隐藏 mkdir stderr 并告警
xmg_state_set WARP_ENABLED 0
xmg_state_set WARP_STACK dual
mkdir -p "$XMG_WARP_DIR"
printf 'WARP_ENABLED=1\nWARP_STACK=dual\n' > "$XMG_WARP_ENV_FILE"
_only_stack="$AUDIT_TMP/only_stack.env"
printf 'PROXY_SOCKS_ENABLED=1\nPROXY_SOCKS_PORT=1080\nPROXY_SOCKS_USER=u1\nPROXY_SOCKS_PASS=StrongPass123456!\nWARP_STACK=ipv4\n' > "$_only_stack"
XMG_XRAY_CONFIG="$AUDIT_TMP/only_stack.json" xmg_proxy_apply --file "$_only_stack" >/dev/null 2>&1
t_contains "proxy apply --file 仅传 WARP_STACK 时保留 warp.env 的 WARP_ENABLED=1" "$(cat "$XMG_WARP_ENV_FILE")" "WARP_ENABLED=1"
t_contains "proxy apply --file 仅传 WARP_STACK 时更新 warp.env 的 WARP_STACK=ipv4" "$(cat "$XMG_WARP_ENV_FILE")" "WARP_STACK=ipv4"

_blocker_file="$AUDIT_TMP/not_a_dir"
printf 'blocker\n' > "$_blocker_file"
_inline_err="$(
    unset -f _xmg_warp_env_set
    XMG_WARP_ENV_FILE="$_blocker_file/warp.env" \
    XMG_XRAY_CONFIG="$AUDIT_TMP/only_stack2.json" \
    xmg_proxy_apply --file "$_only_stack" 2>&1
)"
t_not_contains "内联写回 warp.env 失败时不泄漏原始 mkdir stderr" "$_inline_err" "mkdir:"
t_contains "内联写回 warp.env 失败时发出清晰告警" "$_inline_err" "同步 WARP 状态失败"

# 仅传 WARP_ENABLED=1（不含 WARP_STACK）时保留 warp.env 的 WARP_STACK=ipv6
xmg_state_set WARP_ENABLED 0
xmg_state_set WARP_STACK dual
printf 'WARP_ENABLED=0\nWARP_STACK=ipv6\n' > "$XMG_WARP_ENV_FILE"
_only_en="$AUDIT_TMP/only_en.env"
printf 'PROXY_SOCKS_ENABLED=1\nPROXY_SOCKS_PORT=1080\nPROXY_SOCKS_USER=u1\nPROXY_SOCKS_PASS=StrongPass123456!\nWARP_ENABLED=1\nWARP_PRIVATE_KEY=yAn0MockPrivateKeyBase64ForTestOnly12345678=\nWARP_IPV4=172.16.0.2\n' > "$_only_en"
XMG_XRAY_CONFIG="$AUDIT_TMP/only_en.json" xmg_proxy_apply --file "$_only_en" >/dev/null 2>&1
t_contains "proxy apply --file 仅传 WARP_ENABLED=1 时更新 warp.env WARP_ENABLED=1" "$(cat "$XMG_WARP_ENV_FILE")" "WARP_ENABLED=1"
t_contains "proxy apply --file 仅传 WARP_ENABLED=1 时保留 warp.env WARP_STACK=ipv6" "$(cat "$XMG_WARP_ENV_FILE")" "WARP_STACK=ipv6"

# 空值 WARP_STACK= 不覆盖 warp.env 已有 WARP_STACK=ipv6
_empty_stack="$AUDIT_TMP/empty_stack.env"
printf 'PROXY_SOCKS_ENABLED=1\nPROXY_SOCKS_PORT=1080\nPROXY_SOCKS_USER=u1\nPROXY_SOCKS_PASS=StrongPass123456!\nWARP_ENABLED=1\nWARP_STACK=\nWARP_PRIVATE_KEY=yAn0MockPrivateKeyBase64ForTestOnly12345678=\nWARP_IPV4=172.16.0.2\n' > "$_empty_stack"
XMG_XRAY_CONFIG="$AUDIT_TMP/empty_stack.json" xmg_proxy_apply --file "$_empty_stack" >/dev/null 2>&1
t_contains "proxy apply --file 含空 WARP_STACK= 时保留 warp.env WARP_STACK=ipv6" "$(cat "$XMG_WARP_ENV_FILE")" "WARP_STACK=ipv6"

# 25. [P2.6] IPv6-only global->split 对称收紧 direct.domainStrategy（jq 与无 jq）及 xray.sh 放宽 dns + detect_network
_v6_g2s_jq="$AUDIT_TMP/v6_g2s_jq.json"
cat > "$_v6_g2s_jq" <<'EOF'
{
  "dns": {"queryStrategy": "UseIPv6"},
  "outbounds": [
    {"tag": "direct", "protocol": "freedom", "streamSettings": {"sockopt": {"domainStrategy": "UseIPv4v6"}}},
    {"tag": "warp-out", "protocol": "wireguard", "settings": {"address": ["172.16.0.2/32"]}}
  ],
  "routing": {"domainStrategy": "IPIfNonMatch", "rules": []}
}
EOF
XMG_MOCK_WARP_STACK=ipv6_only _xmg_warp_relax_stack_strategy "$_v6_g2s_jq" split "172.16.0.2" >/dev/null 2>&1
t_equals "jq IPv6-only split 放宽 dns.queryStrategy=UseIP" "$(jq -r '.dns.queryStrategy' "$_v6_g2s_jq")" "UseIP"
t_equals "jq IPv6-only split 收紧 direct.domainStrategy=UseIPv6" "$(jq -r '.outbounds[]|select(.tag=="direct")|.streamSettings.sockopt.domainStrategy' "$_v6_g2s_jq")" "UseIPv6"

_v6_g2s_nojq="$AUDIT_TMP/v6_g2s_nojq.json"
cat > "$_v6_g2s_nojq" <<'EOF'
{
  "dns": {"queryStrategy": "UseIPv6"},
  "outbounds": [
    {"protocol": "freedom", "streamSettings": {"sockopt": {"domainStrategy": "UseIP"}}, "tag": "direct"},
    {"tag": "warp-out", "protocol": "wireguard", "streamSettings": {"sockopt": {"domainStrategy": "UseIP"}}}
  ],
  "routing": {"domainStrategy": "IPIfNonMatch", "rules": []}
}
EOF
XMG_WARP_NO_JQ=1 XMG_MOCK_WARP_STACK=ipv6_only _xmg_warp_relax_stack_strategy "$_v6_g2s_nojq" split "172.16.0.2" >/dev/null 2>&1
t_equals "无 jq IPv6-only split 放宽 dns.queryStrategy=UseIP" "$(jq -r '.dns.queryStrategy' "$_v6_g2s_nojq")" "UseIP"
t_equals "无 jq IPv6-only split 收紧 direct.domainStrategy=UseIPv6 (即使 tag 在后)" "$(jq -r '.outbounds[]|select(.tag=="direct")|.streamSettings.sockopt.domainStrategy' "$_v6_g2s_nojq")" "UseIPv6"
t_equals "无 jq IPv6-only split 不误改 warp-out.domainStrategy" "$(jq -r '.outbounds[]|select(.tag=="warp-out")|.streamSettings.sockopt.domainStrategy' "$_v6_g2s_nojq")" "UseIP"

_v6_g2s_asis="$AUDIT_TMP/v6_g2s_asis.json"
cat > "$_v6_g2s_asis" <<'EOF'
{
  "dns": {"queryStrategy": "UseIPv6"},
  "outbounds": [
    {"tag": "direct", "protocol": "freedom", "streamSettings": {"sockopt": {"domainStrategy": "UseIP"}}}
  ],
  "routing": {"domainStrategy": "AsIs", "rules": []}
}
EOF
XMG_WARP_NO_JQ=1 XMG_MOCK_WARP_STACK=ipv6_only _xmg_warp_relax_stack_strategy "$_v6_g2s_asis" split "172.16.0.2" >/dev/null 2>&1
t_equals "无 jq IPv6-only split 在 AsIs 路由下仍放宽 dns.queryStrategy=UseIP" "$(jq -r '.dns.queryStrategy' "$_v6_g2s_asis")" "UseIP"
t_equals "无 jq IPv6-only split 在 AsIs 路由下收紧 direct.domainStrategy=UseIPv6" "$(jq -r '.outbounds[0].streamSettings.sockopt.domainStrategy' "$_v6_g2s_asis")" "UseIPv6"

_v6_xray_g2s="$AUDIT_TMP/v6_xray_g2s.json"
cat > "$_v6_xray_g2s" <<'EOF'
{
  "dns": {"queryStrategy": "UseIPv6"},
  "outbounds": [
    {"tag": "warp-out", "protocol": "wireguard", "settings": {"address": ["172.16.0.2/32"]}},
    {"tag": "direct", "protocol": "freedom", "streamSettings": {"sockopt": {"domainStrategy": "UseIP"}}}
  ],
  "routing": {"domainStrategy": "AsIs", "rules": []}
}
EOF
xmg_state_set PROXY_SOCKS_ENABLED 0
xmg_state_set PROXY_VLESS_ENABLED 0
xmg_state_set PROXY_REALITY_ENABLED 0
xmg_state_set PROXY_SS2022_ENABLED 0
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 0
_ws_stack_warn="$(XMG_XRAY_CONFIG="$_v6_xray_g2s" XMG_NET_STACK=ipv6_only XMG_NET_IPV4=1 XMG_NET_IPV6=1 xmg_xray_geo_cmd config --warp-split on 2>&1)"
t_equals "xray.sh IPv6-only global->split 含 IPv4 隧道时放宽 dns.queryStrategy=UseIP" "$(jq -r '.dns.queryStrategy' "$_v6_xray_g2s")" "UseIP"
t_equals "xray.sh IPv6-only global->split 收紧 direct.domainStrategy=UseIPv6" "$(jq -r '.outbounds[]|select(.tag=="direct")|.streamSettings.sockopt.domainStrategy' "$_v6_xray_g2s")" "UseIPv6"
t_contains "xray.sh XMG_NET_STACK=ipv6_only 输出 IPv4-only 提醒" "$_ws_stack_warn" "IPv4-only"

_det_log="$AUDIT_TMP/det_close.log"
: > "$_det_log"
(
    unset XMG_MOCK_WARP_STACK XMG_NET_STACK XMG_NET_IPV4 XMG_NET_IPV6
    xmg_detect_network() { printf 'DETECTED\n' >> "$_det_log"; XMG_NET_IPV4=0; XMG_NET_IPV6=1; }
    XMG_TEST_MODE=0 XMG_PROXY_NO_RELOAD=1 XMG_XRAY_CONFIG="$_v6_xray_g2s" xmg_xray_geo_cmd config --warp-split off >/dev/null 2>&1
)
t_contains "xray.sh 关闭分流时也调用 xmg_detect_network" "$(cat "$_det_log")" "DETECTED"

# 26. [P2.7] _xmg_warp_register 保留首个非 000 状态码与对应响应体（文件计数，避免 $(curl ...) 子 shell 计数丢失）
_reg26a_cnt="$AUDIT_TMP/reg26a.cnt"; printf '0' > "$_reg26a_cnt"
_reg_429_403="$(
    curl() {
        case "$*" in *cloudflareclient.com*) ;; *) return 7 ;; esac
        local _c=0 _out_f="" _prev=""
        _c="$(cat "$_reg26a_cnt")"; _c=$((_c + 1)); printf '%s' "$_c" > "$_reg26a_cnt"
        for _a in "$@"; do [ "$_prev" = "-o" ] && _out_f="$_a"; _prev="$_a"; done
        if [ "$_c" -eq 1 ]; then
            [ -n "$_out_f" ] && printf '{"message":"first rate limit"}\n' > "$_out_f"
            printf '429'
        elif [ "$_c" -eq 2 ]; then
            [ -n "$_out_f" ] && printf '{"message":"second forbidden"}\n' > "$_out_f"
            printf '403'
        else
            printf '000'
        fi
    }
    unset XMG_MOCK_WARP_API_RESP
    XMG_MOCK_WARP_STACK="ipv4_only" XMG_NET_IPV4=1 XMG_NET_IPV6=0 XMG_MOCK_WARP_PRIVKEY="priv" XMG_MOCK_WARP_PUBKEY="pub"
    _xmg_warp_register 1 2>&1 || true
)"
t_equals "register [429,403,000] 实际请求 3 个端点" "$(cat "$_reg26a_cnt")" "3"
t_contains "register [429,403,000] 保留首个 429" "$_reg_429_403" "HTTP 429"

_reg26b_cnt="$AUDIT_TMP/reg26b.cnt"; printf '0' > "$_reg26b_cnt"
_reg_400_000="$(
    curl() {
        case "$*" in *cloudflareclient.com*) ;; *) return 7 ;; esac
        local _c=0 _out_f="" _prev=""
        _c="$(cat "$_reg26b_cnt")"; _c=$((_c + 1)); printf '%s' "$_c" > "$_reg26b_cnt"
        for _a in "$@"; do [ "$_prev" = "-o" ] && _out_f="$_a"; _prev="$_a"; done
        if [ "$_c" -eq 1 ]; then
            [ -n "$_out_f" ] && printf '{"message":"bad device key"}\n' > "$_out_f"
            printf '400'
        else
            printf '000'
        fi
    }
    unset XMG_MOCK_WARP_API_RESP
    XMG_MOCK_WARP_STACK="ipv4_only" XMG_NET_IPV4=1 XMG_NET_IPV6=0 XMG_MOCK_WARP_PRIVKEY="priv" XMG_MOCK_WARP_PUBKEY="pub"
    _xmg_warp_register 1 2>&1 || true
)"
t_equals "register [400,000,000] 实际请求 3 个端点" "$(cat "$_reg26b_cnt")" "3"
t_contains "register [400,000,000] 保留 HTTP 400" "$_reg_400_000" "HTTP 400"
t_contains "register [400,000,000] 保留首个响应体的 cf_err_msg" "$_reg_400_000" "bad device key"

# 首个非 000 响应体为空时，不得误用后续端点的错误体
_reg26c_cnt="$AUDIT_TMP/reg26c.cnt"; printf '0' > "$_reg26c_cnt"
_reg_400_empty="$(
    curl() {
        case "$*" in *cloudflareclient.com*) ;; *) return 7 ;; esac
        local _c=0 _out_f="" _prev=""
        _c="$(cat "$_reg26c_cnt")"; _c=$((_c + 1)); printf '%s' "$_c" > "$_reg26c_cnt"
        for _a in "$@"; do [ "$_prev" = "-o" ] && _out_f="$_a"; _prev="$_a"; done
        if [ "$_c" -eq 1 ]; then
            printf '400'
        else
            [ -n "$_out_f" ] && printf '{"message":"wrong_ep_msg_%s"}\n' "$_c" > "$_out_f"
            printf '500'
        fi
    }
    unset XMG_MOCK_WARP_API_RESP
    XMG_MOCK_WARP_STACK="ipv4_only" XMG_NET_IPV4=1 XMG_NET_IPV6=0 XMG_MOCK_WARP_PRIVKEY="priv" XMG_MOCK_WARP_PUBKEY="pub"
    _xmg_warp_register 1 2>&1 || true
)"
t_equals "register [400空体,500,500] 实际请求 3 个端点" "$(cat "$_reg26c_cnt")" "3"
t_contains "register [400空体,500,500] 保留 HTTP 400" "$_reg_400_empty" "HTTP 400"
t_not_contains "register [400空体,500,500] 不串用后续端点错误体" "$_reg_400_empty" "wrong_ep_msg_"

# [000, 400(ep2), 403(ep3)] 保留第二个端点的 400 与 ep2 错误体
_reg26d_cnt="$AUDIT_TMP/reg26d.cnt"; printf '0' > "$_reg26d_cnt"
_reg_000_400_403="$(
    curl() {
        case "$*" in *cloudflareclient.com*) ;; *) return 7 ;; esac
        local _c=0 _out_f="" _prev=""
        _c="$(cat "$_reg26d_cnt")"; _c=$((_c + 1)); printf '%s' "$_c" > "$_reg26d_cnt"
        for _a in "$@"; do [ "$_prev" = "-o" ] && _out_f="$_a"; _prev="$_a"; done
        if [ "$_c" -eq 1 ]; then
            printf '000'
        elif [ "$_c" -eq 2 ]; then
            [ -n "$_out_f" ] && printf '{"message":"ep2 bad key"}\n' > "$_out_f"
            printf '400'
        else
            [ -n "$_out_f" ] && printf '{"message":"ep3 forbidden"}\n' > "$_out_f"
            printf '403'
        fi
    }
    unset XMG_MOCK_WARP_API_RESP
    XMG_MOCK_WARP_STACK="ipv4_only" XMG_NET_IPV4=1 XMG_NET_IPV6=0 XMG_MOCK_WARP_PRIVKEY="priv" XMG_MOCK_WARP_PUBKEY="pub"
    _xmg_warp_register 1 2>&1 || true
)"
t_equals "register [000,400,403] 实际请求 3 个端点" "$(cat "$_reg26d_cnt")" "3"
t_contains "register [000,400,403] 保留首个非 000 状态码 400" "$_reg_000_400_403" "HTTP 400"
t_contains "register [000,400,403] 保留 ep2 错误体" "$_reg_000_400_403" "ep2 bad key"

# 27. [P3.8] IPv4-only XMG_NET_STACK=ipv4_only 在无 jq 时也能收紧 dns.queryStrategy=UseIPv4
_v4_tight_cfg="$XMG_HOME/xray/config.json"
cat > "$_v4_tight_cfg" <<'EOF'
{
  "dns": {"queryStrategy": "UseIP"},
  "outbounds": [{"tag": "direct", "protocol": "freedom"}]
}
EOF
xmg_state_set PROXY_SOCKS_ENABLED 1
xmg_state_set PROXY_SOCKS_USER "u1"
xmg_state_set PROXY_SOCKS_PASS "StrongPass123456!"
xmg_state_set XRAY_GEO_ENABLED 0
XMG_WARP_NO_JQ=1 XMG_NET_STACK=ipv4_only XMG_NET_IPV4=1 XMG_NET_IPV6=1 \
XMG_MOCK_WARP_PRIVKEY="yAn0MockPrivateKeyBase64ForTestOnly12345678=" \
XMG_MOCK_WARP_PUBKEY="zBn0MockPublicKeyBase64ForTestOnly123456789=" \
XMG_MOCK_WARP_API_RESP='{"id":"d4","token":"t4","config":{"client_id":"5hMK","interface":{"addresses":{"v4":"172.16.0.4","v6":"2606:4700:110::4"}},"peers":[{"public_key":"bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="}]}}' \
XMG_XRAY_CONFIG="$_v4_tight_cfg" \
xmg_warp_enable global --stack ipv4 >/dev/null 2>&1
t_equals "无 jq 且 XMG_NET_STACK=ipv4_only 时收紧 dns.queryStrategy=UseIPv4" \
    "$(jq -r '.dns.queryStrategy' "$_v4_tight_cfg")" "UseIPv4"

# 直接验证 _xmg_warp_json_swap_strategy query_only 模式在非 IPIfNonMatch 路由下仍收紧 dns.queryStrategy 且不改 outbounds
_v4_qo_cfg="$AUDIT_TMP/v4_qo.json"
cat > "$_v4_qo_cfg" <<'EOF'
{"dns":{"queryStrategy":"UseIP"},"outbounds":[{"tag":"direct","protocol":"freedom","streamSettings":{"sockopt":{"domainStrategy":"UseIP"}}}],"routing":{"domainStrategy":"AsIs","rules":[]}}
EOF
_xmg_warp_json_swap_strategy "$_v4_qo_cfg" "UseIP" "UseIPv4" 0 1 "query_only"
t_equals "query_only 在 AsIs 路由下将 dns.queryStrategy 改为 UseIPv4" "$(jq -r '.dns.queryStrategy' "$_v4_qo_cfg")" "UseIPv4"
t_equals "query_only 不修改 outbounds domainStrategy" "$(jq -r '.outbounds[0].streamSettings.sockopt.domainStrategy' "$_v4_qo_cfg")" "UseIP"

# 28. [P3.9] xmg xray geo status 与 monitor.sh 对齐 XMG_XRAY_GEO_DISABLE=1 与 warp.env > state.env
_mk_geodats
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 1
xmg_state_set WARP_ENABLED 0
printf 'WARP_ENABLED=1\nWARP_STACK=ipv4\n' > "$XMG_WARP_ENV_FILE"
_geo_dis_st="$(XMG_XRAY_GEO_DISABLE=1 xmg_xray_geo_cmd status)"
t_contains "geo status 在 XMG_XRAY_GEO_DISABLE=1 时显示已禁用" "$_geo_dis_st" "XMG_XRAY_GEO_DISABLE=1"
t_contains "geo status 在 XMG_XRAY_GEO_DISABLE=1 时注明回退全局" "$_geo_dis_st" "回退全局"

# shellcheck source=/dev/null
source "$XMG_LIB_DIR/monitor.sh"
XMG_STATUS_TIME="t" XMG_STATUS_HOSTNAME="h" XMG_STATUS_KERNEL="k" XMG_STATUS_UPTIME="u"
XMG_STATUS_LOAD="0" XMG_STATUS_MEM_PERCENT="1%" XMG_STATUS_MEM_DETAIL="1/1" XMG_STATUS_DISK_ROOT="1%"
XMG_STATUS_XRAY="ACTIVE" XMG_STATUS_PORT_22="LISTEN" XMG_STATUS_PORT_80="CLOSED" XMG_STATUS_PORT_443="CLOSED"
_mon_split="$(xmg_monitor_draw)"
t_contains "monitor.sh 识别 warp.env>state.env 并显示分流/ipv4" "$_mon_split" "分流/ipv4"
_mon_dis="$(XMG_XRAY_GEO_DISABLE=1 xmg_monitor_draw)"
t_contains "monitor.sh 在 XMG_XRAY_GEO_DISABLE=1 时回退全局并标明 GEO 禁用" "$_mon_dis" "全局/ipv4"
t_contains "monitor.sh 在 XMG_XRAY_GEO_DISABLE=1 时 GEO 显示已禁用" "$_mon_dis" "已禁用"

# 29. [P3.10] _xmg_is_valid_ipv6 严格校验 CIDR 前缀与内嵌 IPv4 前导零
t_assert "合法 ::/0 通过" _xmg_is_valid_ipv6 "::/0"
t_assert "拒绝 /999 非法 CIDR" bash -c "source '$XMG_LIB_DIR/warp.sh'; ! _xmg_is_valid_ipv6 '2606:4700::1/999'"
t_assert "拒绝空 / CIDR" bash -c "source '$XMG_LIB_DIR/warp.sh'; ! _xmg_is_valid_ipv6 '2606:4700::1/'"
t_assert "拒绝 /abc 非数字 CIDR" bash -c "source '$XMG_LIB_DIR/warp.sh'; ! _xmg_is_valid_ipv6 '2606:4700::1/abc'"
t_assert "拒绝 /08 前导零 CIDR" bash -c "source '$XMG_LIB_DIR/warp.sh'; ! _xmg_is_valid_ipv6 '2606:4700::1/08'"
t_assert "拒绝内嵌 IPv4 前导零 ::ffff:01.02.03.04" bash -c "source '$XMG_LIB_DIR/warp.sh'; ! _xmg_is_valid_ipv6 '::ffff:01.02.03.04'"

# 30. [P3.11] 探测超时时不把宿主机物理 IP 缓存为 WARP 出口，test_unlock 临时代理 trace 超时不缓存为直连探测完成
rm -f "$XMG_WARP_DIR/.last_probe"
(
    _xmg_warp_read_local_state() { printf -v "$1" '%s' 1; printf -v "$2" '%s' dual; }
    _xmg_warp_is_split_active_ro() { return 0; }
    _xmg_warp_select_probe_proxy() { printf -v "$1" '%s' 'socks5h://127.0.0.1:39997'; printf -v "$2" '%s' 1; return 0; }
    _xmg_warp_stop_ephemeral_socks() { :; }
    curl() {
        case "$*" in
            *-x*) return 28 ;;
            *cdn-cgi/trace*) printf 'ip=203.0.113.55\nloc=US\ncolo=SFO\nwarp=off\n' ;;
        esac
    }
    XMG_TEST_MODE=0 xmg_warp_status >/dev/null 2>&1
)
t_not_contains "xmg_warp_status 代理超时时不将宿主机直连 IP 误记为 WARP 缓存" "$(_xmg_warp_last_probe_summary)" "203.0.113.55"
t_contains "xmg_warp_status 代理超时时缓存明确标注超时/未就绪" "$(_xmg_warp_last_probe_summary)" "探测超时"

rm -f "$XMG_WARP_DIR/.last_probe"
(
    _xmg_warp_read_local_state() { printf -v "$1" '%s' 1; printf -v "$2" '%s' dual; }
    _xmg_warp_is_split_active_ro() { return 1; }
    _xmg_warp_select_probe_proxy() { printf -v "$1" '%s' 'socks5h://127.0.0.1:1080'; printf -v "$2" '%s' 0; return 0; }
    curl() {
        case "$*" in
            *-x*) return 28 ;;
            *cdn-cgi/trace*) printf 'ip=203.0.113.66\nloc=US\ncolo=SFO\nwarp=off\n' ;;
        esac
    }
    XMG_TEST_MODE=0 xmg_warp_status >/dev/null 2>&1
)
t_not_contains "xmg_warp_status 全局模式代理超时时不误记宿主机直连 IP" "$(_xmg_warp_last_probe_summary)" "203.0.113.66"
t_contains "xmg_warp_status 全局模式代理超时标注全局及探测超时" "$(_xmg_warp_last_probe_summary)" "全局/dual"

rm -f "$XMG_WARP_DIR/.last_probe"
(
    _xmg_warp_is_split_active_ro() { return 0; }
    _xmg_warp_start_ephemeral_socks() { _XMG_WARP_EPHEMERAL_URL='socks5h://127.0.0.1:39996'; return 0; }
    _xmg_warp_stop_ephemeral_socks() { :; }
    curl() { return 28; }
    printf '{"private_key":"k"}\n' > "$XMG_WARP_ACCOUNT_FILE"
    XMG_TEST_MODE=0 xmg_warp_test_unlock >/dev/null 2>&1
)
t_not_contains "xmg_warp_test_unlock 临时代理 trace 超时不误记为直连探测完成" "$(_xmg_warp_last_probe_summary)" "直连探测完成"
t_contains "xmg_warp_test_unlock 临时代理 trace 超时标注临时代理探测超时" "$(_xmg_warp_last_probe_summary)" "临时代理探测超时"

# 回归：外部配置使用 freedom+firewall（含 migrated blocked）时，xmg_warp_enable 不得覆盖 blocked 且新补 direct 使用 firewall
rm -f "$XMG_WARP_ACCOUNT_FILE"
_fw_ext_cfg="$AUDIT_TMP/ext_firewall_blocked.json"
cat > "$_fw_ext_cfg" <<'EOF'
{
  "outbounds": [
    {"protocol": "freedom", "tag": "blocked", "settings": {"firewall": [{"action": "block", "delay": 0, "logLevel": "none"}]}}
  ],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": []
  }
}
EOF
_fw_rc=0
XMG_XRAY_CONFIG="$_fw_ext_cfg" \
XMG_MOCK_WARP_STACK="dual_stack" \
XMG_MOCK_WARP_PRIVKEY="yAn0MockPrivateKeyBase64ForTestOnly12345678=" \
XMG_MOCK_WARP_PUBKEY="zBn0MockPublicKeyBase64ForTestOnly123456789=" \
XMG_MOCK_WARP_API_RESP='{"id":"d1","token":"t1","config":{"client_id":"5hMK","interface":{"addresses":{"v4":"172.16.0.2","v6":"2606:4700:110::2"}},"peers":[{"public_key":"bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="}]}}' \
xmg_warp_enable global >/dev/null 2>&1 || _fw_rc=$?
t_equals "外部配置使用 freedom+firewall 时 xmg_warp_enable 返回 0" "$_fw_rc" "0"
t_equals "外部配置补齐 direct 时使用 firewall 而非 finalRules" \
    "$(jq -c '.outbounds[] | select(.tag=="direct") | {has_fw: (.settings | has("firewall")), has_fr: (.settings | has("finalRules"))}' "$_fw_ext_cfg")" \
    '{"has_fw":true,"has_fr":false}'
t_equals "外部配置 blocked(freedom+firewall) 规则保持原样不被追加 allow" \
    "$(jq -c '.outbounds[] | select(.tag=="blocked") | .settings.firewall' "$_fw_ext_cfg")" \
    '[{"action":"block","delay":0,"logLevel":"none"}]'

# 回归：direct 含空 finalRules:[] 时迁移至 firewall 并删除空 finalRules；blocked(freedom) 含空 firewall:[] 不被注入 allow
_fw_empty_cfg="$AUDIT_TMP/ext_empty_fw_fr.json"
cat > "$_fw_empty_cfg" <<'EOF'
{
  "outbounds": [
    {"protocol": "freedom", "tag": "direct", "settings": {"finalRules": []}},
    {"protocol": "freedom", "tag": "blocked", "settings": {"firewall": []}}
  ],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": []
  }
}
EOF
_fw_empty_rc=0
XMG_XRAY_CONFIG="$_fw_empty_cfg" \
XMG_MOCK_WARP_STACK="dual_stack" \
XMG_MOCK_WARP_PRIVKEY="yAn0MockPrivateKeyBase64ForTestOnly12345678=" \
XMG_MOCK_WARP_PUBKEY="zBn0MockPublicKeyBase64ForTestOnly123456789=" \
XMG_MOCK_WARP_API_RESP='{"id":"d1","token":"t1","config":{"client_id":"5hMK","interface":{"addresses":{"v4":"172.16.0.2","v6":"2606:4700:110::2"}},"peers":[{"public_key":"bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="}]}}' \
xmg_warp_enable global >/dev/null 2>&1 || _fw_empty_rc=$?
t_equals "外部配置空 finalRules/firewall 时 xmg_warp_enable 返回 0" "$_fw_empty_rc" "0"
t_equals "direct 含空 finalRules:[] 时补齐 firewall 并删除 finalRules" \
    "$(jq -c '.outbounds[] | select(.tag=="direct") | {has_fw: (.settings | has("firewall")), has_fr: (.settings | has("finalRules"))}' "$_fw_empty_cfg")" \
    '{"has_fw":true,"has_fr":false}'
t_equals "blocked(freedom) 含空 firewall:[] 时不被注入 allow" \
    "$(jq -c '.outbounds[] | select(.tag=="blocked") | .settings.firewall' "$_fw_empty_cfg")" \
    '[]'
