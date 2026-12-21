#!/usr/bin/env bash
# shellcheck shell=bash
# Xray 服务端 GEO 分流独立管理、WARP 纯全局化、协议栈选择、IPv4 优先、自连 SSH 保护、YouTube Premium 送中检测测试

set -uo pipefail

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
TEST_DIR="$(mktemp -d "${TMPDIR:-/tmp}/xmg-test-geo.XXXXXX")"
trap 'rm -rf "$TEST_DIR"' EXIT

export XMG_TEST_MODE=1
export XMG_HOME="$TEST_DIR/opt/xmg"
export XMG_ETC_DIR="$XMG_HOME/etc"
export XMG_XRAY_DIR="$XMG_HOME/xray"
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_XRAY_CONFIG="$XMG_XRAY_DIR/config.json"
export XMG_XRAY_LOG_DIR="$XMG_HOME/log/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_BACKUP_DIR="$XMG_HOME/backups"
export XMG_WARP_DIR="$XMG_HOME/warp"
export XMG_WARP_ACCOUNT_FILE="$XMG_WARP_DIR/account.json"
export XMG_WARP_ENV_FILE="$XMG_WARP_DIR/warp.env"
export XMG_WARP_XRAY_OUTBOUND="$XMG_WARP_DIR/xray_warp.json"
export XMG_XRAY_ASSET_DIR="$TEST_DIR/share/xray"
export XMG_XRAY_GEOSITE_FILE="$XMG_XRAY_ASSET_DIR/geosite.dat"
export XMG_XRAY_GEOIP_FILE="$XMG_XRAY_ASSET_DIR/geoip.dat"
export XMG_XRAY_GEOSITE_MIN_BYTES=16
export XMG_XRAY_GEOIP_MIN_BYTES=16
export XMG_PROXY_NO_RELOAD=1
export XMG_XRAY_CONFIG_TESTCMD="true"
export XMG_XRAY_RELOAD_TESTCMD="true"
export XMG_MOCK_SELF_IPS="203.0.113.10,2001:db8::10,127.0.0.1,::1,169.254.169.254"
export XMG_SSH_PORT=2222
mkdir -p "$XMG_XRAY_DIR" "$XMG_XRAY_STATE_DIR" "$XMG_XRAY_LOG_DIR" "$XMG_WARP_DIR" "$XMG_XRAY_ASSET_DIR"

# shellcheck source=/dev/null
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=/dev/null
source "$REPO_ROOT/lib/state.sh"
# shellcheck source=/dev/null
source "$REPO_ROOT/lib/render.sh"
# shellcheck source=/dev/null
source "$REPO_ROOT/lib/xray.sh"
# shellcheck source=/dev/null
source "$REPO_ROOT/lib/warp.sh"

_make_dat_files() {
    printf 'fake-geosite-payload-0123456789' > "$XMG_XRAY_GEOSITE_FILE"
    printf 'fake-geoip-payload-0123456789!!' > "$XMG_XRAY_GEOIP_FILE"
}

_make_account_json() {
    local v4="${1-172.16.0.2}" v6="${2-2606:4700:110:8a36:df92:102a:9602:fa18}"
    cat > "$XMG_WARP_ACCOUNT_FILE" <<EOF
{
  "device_id": "dev-123",
  "token": "tok-123",
  "private_key": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
  "public_key": "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=",
  "address_v4": "$v4",
  "address_v6": "$v6",
  "peer_public_key": "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=",
  "endpoint_v6": "[2606:4700:d0::a29f:c001]:2408",
  "endpoint_v4": "162.159.192.1:2408",
  "client_id": "AQID",
  "reserved": [1, 2, 3]
}
EOF
}

_RENDER_OUT=""
_render_both_check() {
    local label="$1" socks_on="${2:-1}"
    local j_out="" b_out=""
    j_out="$(xmg_render_config "$socks_on" 0)"
    b_out="$(
        jq() { return 1; }
        xmg_render_config "$socks_on" 0
    )"
    local j_norm="" b_norm=""
    j_norm="$(printf '%s' "$j_out" | builtin command jq -S '{dns:.dns.queryStrategy, outbounds:[.outbounds[].tag], direct:.outbounds[]|select(.tag=="direct")|.streamSettings.sockopt.domainStrategy, routing:.routing}')"
    b_norm="$(printf '%s' "$b_out" | builtin command jq -S '{dns:.dns.queryStrategy, outbounds:[.outbounds[].tag], direct:.outbounds[]|select(.tag=="direct")|.streamSettings.sockopt.domainStrategy, routing:.routing}')"
    t_equals "$label (jq == bash)" "$j_norm" "$b_norm"
    _RENDER_OUT="$j_out"
}

# 1. 默认状态键：全局默认拦截回国流量 + WARP_STACK=dual
xmg_state_init
t_equals "XRAY_GEO_ENABLED 默认值为 1" "$(xmg_state_get XRAY_GEO_ENABLED)" "1"
t_equals "XRAY_GEO_BLOCK_CN 默认值为 1" "$(xmg_state_get XRAY_GEO_BLOCK_CN)" "1"
t_equals "XRAY_GEO_BLOCK_ADS 默认值为 1" "$(xmg_state_get XRAY_GEO_BLOCK_ADS)" "1"
t_equals "XRAY_GEO_BLOCK_PRIVATE 默认值为 1" "$(xmg_state_get XRAY_GEO_BLOCK_PRIVATE)" "1"
t_equals "WARP_STACK 默认值为 dual" "$(xmg_state_get WARP_STACK)" "dual"

# 2. 升级兼容：旧 state.env 含 WARP_MODE=routing 与 WARP_GEO_MODE=slim 不阻断校验，重写时自动剔除
cat > "$XMG_STATE_FILE" <<'EOF'
PROXY_SOCKS_ENABLED=1
PROXY_SOCKS_PORT=1080
PROXY_SOCKS_USER=u1
PROXY_SOCKS_PASS=p12345678
WARP_ENABLED=0
WARP_MODE=routing
WARP_GEO_MODE=slim
EOF
xmg_state_load
xmg_state_validate
t_equals "旧版 WARP_MODE/WARP_GEO_MODE 不阻断 xmg_state_validate" "$?" "0"
xmg_state_stage WARP_STACK dual
xmg_state_commit_draft
_st_after="$(cat "$XMG_STATE_FILE")"
t_not_contains "重写 state.env 后剔除 WARP_MODE" "$_st_after" "WARP_MODE="
t_not_contains "重写 state.env 后剔除 WARP_GEO_MODE" "$_st_after" "WARP_GEO_MODE="

# 非法 WARP_STACK 校验拦截
xmg_state_stage WARP_STACK invalid_stack
xmg_state_validate >/dev/null 2>&1
t_equals "非法 WARP_STACK 返回 2" "$?" "2"
xmg_state_stage_clear

# 3. 缺 .dat 文件时不渲染 geosite:/geoip: 引用（防变砖）
export XMG_NET_IPV4=1 XMG_NET_IPV6=1
rm -f "$XMG_XRAY_GEOSITE_FILE" "$XMG_XRAY_GEOIP_FILE"
_nodat="$(xmg_render_config 1 0)"
t_not_contains "无 .dat 文件时不输出 geosite:" "$_nodat" "geosite:"
t_not_contains "无 .dat 文件时不输出 geoip:" "$_nodat" "geoip:"

# 4. 有 .dat 文件 + WARP 关：双引擎等价，含自连 SSH + CN/广告/内网拦截 + IPv4 优先
_make_dat_files
_render_both_check "WARP关+GEO开" 1
_cfg_nowarp="$_RENDER_OUT"
t_equals "双栈 direct.domainStrategy 为 UseIPv4v6（IPv4优先）" \
    "$(printf '%s' "$_cfg_nowarp" | jq -r '.outbounds[]|select(.tag=="direct")|.streamSettings.sockopt.domainStrategy')" "UseIPv4v6"
t_equals "双栈 dns.queryStrategy 为 UseIP" \
    "$(printf '%s' "$_cfg_nowarp" | jq -r '.dns.queryStrategy')" "UseIP"
t_equals "默认出站为 direct" "$(printf '%s' "$_cfg_nowarp" | jq -r '.outbounds[0].tag')" "direct"
t_equals "GEO 含 IP 拦截时 domainStrategy 为 IPIfNonMatch" \
    "$(printf '%s' "$_cfg_nowarp" | jq -r '.routing.domainStrategy')" "IPIfNonMatch"
t_equals "Rule 0 为自连 SSH 直连规则且限定 port=2222" \
    "$(printf '%s' "$_cfg_nowarp" | jq -r '.routing.rules[0] | [.outboundTag,.network,.port] | join(":")')" "direct:tcp:2222"
t_not_contains "自连 SSH IP 不包含云元数据 169.254.169.254" \
    "$(printf '%s' "$_cfg_nowarp" | jq -c '.routing.rules[0].ip')" "169.254.169.254"
t_contains "Rule 1 含 geosite:category-ads-all 和 geosite:cn" \
    "$(printf '%s' "$_cfg_nowarp" | jq -c '.routing.rules[1].domain')" "geosite:cn"
t_contains "Rule 2 含 geoip:private 和 geoip:cn" \
    "$(printf '%s' "$_cfg_nowarp" | jq -c '.routing.rules[2].ip')" "geoip:cn"

# 仅域名拦截时 domainStrategy 应为 AsIs
xmg_state_stage XRAY_GEO_BLOCK_PRIVATE 0
rm -f "$XMG_XRAY_GEOIP_FILE"
_render_both_check "仅域名拦截" 1
_cfg_domonly="$_RENDER_OUT"
t_equals "仅域名规则时 routing.domainStrategy 为 AsIs" \
    "$(printf '%s' "$_cfg_domonly" | jq -r '.routing.domainStrategy')" "AsIs"
_make_dat_files
xmg_state_stage_clear

# 5. 正交性：WARP 开 + GEO 开 + PROXY_PUBLIC_HOST 为域名
xmg_state_stage PROXY_PUBLIC_HOST "vps.example.com"
xmg_state_stage WARP_ENABLED 1
xmg_state_stage WARP_PRIVATE_KEY "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
xmg_state_stage WARP_IPV4 "172.16.0.2"
xmg_state_stage WARP_IPV6 "2606:4700:110::1"
xmg_state_stage WARP_STACK "dual"
_render_both_check "WARP开(双栈)+GEO开" 1
_cfg_both="$_RENDER_OUT"
t_equals "WARP 开时 outbounds[0] 为 warp-out" "$(printf '%s' "$_cfg_both" | jq -r '.outbounds[0].tag')" "warp-out"
t_equals "WARP 双栈+双栈宿主 targetStrategy 为 UseIPv4v6（IPv4优先）" \
    "$(printf '%s' "$_cfg_both" | jq -r '.outbounds[0].targetStrategy')" "UseIPv4v6"
t_contains "PROXY_PUBLIC_HOST 为域名时含 full:vps.example.com 自连 SSH 规则" \
    "$(printf '%s' "$_cfg_both" | jq -c '.routing.rules')" 'full:vps.example.com'

# 6. WARP_STACK=ipv4 / ipv6
xmg_state_stage WARP_STACK "ipv4"
_render_both_check "WARP栈ipv4" 1
_cfg_wv4="$_RENDER_OUT"
t_equals "WARP_STACK=ipv4 仅含 IPv4 address" \
    "$(printf '%s' "$_cfg_wv4" | jq -c '.outbounds[0].settings.address')" '["172.16.0.2/32"]'
t_equals "WARP_STACK=ipv4 targetStrategy=UseIPv4" \
    "$(printf '%s' "$_cfg_wv4" | jq -r '.outbounds[0].targetStrategy')" "UseIPv4"

xmg_state_stage WARP_STACK "ipv6"
_render_both_check "WARP栈ipv6" 1
_cfg_wv6="$_RENDER_OUT"
t_equals "WARP_STACK=ipv6 仅含 IPv6 address" \
    "$(printf '%s' "$_cfg_wv6" | jq -c '.outbounds[0].settings.address')" '["2606:4700:110::1/128"]'
t_equals "WARP_STACK=ipv6 targetStrategy=UseIPv6" \
    "$(printf '%s' "$_cfg_wv6" | jq -r '.outbounds[0].targetStrategy')" "UseIPv6"
xmg_state_stage_clear

# 7. 未知网络栈不得误判为 ipv4_only
unset XMG_NET_IPV4 XMG_NET_IPV6
_cfg_unk="$(xmg_render_config 1 0)"
t_equals "未知网络栈 dns.queryStrategy 为 UseIP" \
    "$(printf '%s' "$_cfg_unk" | jq -r '.dns.queryStrategy')" "UseIP"
t_equals "未知网络栈 direct.domainStrategy 为 UseIPv4v6" \
    "$(printf '%s' "$_cfg_unk" | jq -r '.outbounds[]|select(.tag=="direct")|.streamSettings.sockopt.domainStrategy')" "UseIPv4v6"

# 8. 自定义模板残留 warp-out 规则被彻底清理
_tpl="$TEST_DIR/custom.tpl.json"
cat > "$_tpl" <<'EOF'
{
  "log": {},
  "dns": {"servers": ["1.1.1.1"]},
  "policy": {"levels": {"0": {}}},
  "inbounds": [],
  "outbounds": [],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {"type": "field", "domain": ["domain:stale.example"], "outboundTag": "warp-out"},
      {"type": "field", "domain": ["domain:keep.example"], "outboundTag": "direct"}
    ]
  }
}
EOF
_cfg_tpl="$(XMG_NET_IPV4=1 XMG_NET_IPV6=1 XMG_CONFIG_TEMPLATE="$_tpl" xmg_render_config 1 0)"
t_not_contains "自定义模板残留 warp-out 规则被清除" "$_cfg_tpl" "stale.example"
t_contains "自定义模板非 warp-out 规则被保留" "$_cfg_tpl" "keep.example"

# 9. WARP 拒绝 routing / --geo，并保留外部配置 GEO 规则
_make_account_json "172.16.0.2" "2606:4700:110::2"
xmg_warp_enable routing >/dev/null 2>&1
t_equals "xmg_warp_enable routing 返回 2" "$?" "2"
xmg_warp_enable global --geo slim >/dev/null 2>&1
t_equals "xmg_warp_enable global --geo 返回 2" "$?" "2"

# 账号缺 IPv6 时 --stack ipv6 应报错拒绝
_make_account_json "172.16.0.2" ""
_bad_v6_rc=0
xmg_warp_export_xray_outbound "$TEST_DIR/bad_v6.json" ipv6 >/dev/null 2>&1 || _bad_v6_rc=$?
t_assert "缺 IPv6 地址时导出 ipv6 栈失败" "[ \"$_bad_v6_rc\" -ne 0 ]"

# 单行 minified JSON 下 _xmg_warp_account_set_ep 不损坏文件
printf '{"device_id":"d","endpoint_v4":"162.159.192.1:2408","endpoint_v6":"[2606:4700:d0::a29f:c001]:2408"}\n' > "$XMG_WARP_ACCOUNT_FILE"
_xmg_warp_account_set_ep "endpoint_v4" "188.114.96.1:500"
t_equals "单行 account.json 更新端点后仍是合法 JSON 且值正确" \
    "$(jq -r '.endpoint_v4' "$XMG_WARP_ACCOUNT_FILE")" "188.114.96.1:500"

# ipv6_only 下 xmg_warp_disable 未预先手动探测也能恢复 UseIPv6
_make_account_json "172.16.0.2" "2606:4700:110::2"
cat > "$XMG_XRAY_CONFIG" <<'EOF'
{
  "dns": {"queryStrategy": "UseIP"},
  "inbounds": [],
  "outbounds": [
    {"tag": "warp-out", "protocol": "wireguard"},
    {"tag": "direct", "protocol": "freedom", "streamSettings": {"sockopt": {"domainStrategy": "UseIPv4v6"}}},
    {"tag": "blocked", "protocol": "blackhole"}
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {"type": "field", "domain": ["geosite:cn"], "outboundTag": "blocked"},
      {"type": "field", "domain": ["domain:old.warp"], "outboundTag": "warp-out"}
    ]
  }
}
EOF
unset XMG_NET_IPV4 XMG_NET_IPV6
XMG_MOCK_WARP_STACK=ipv6_only xmg_warp_disable >/dev/null 2>&1
t_equals "ipv6_only 未预探测时 xmg_warp_disable 恢复 dns.queryStrategy=UseIPv6" \
    "$(jq -r '.dns.queryStrategy' "$XMG_XRAY_CONFIG")" "UseIPv6"
t_equals "ipv6_only 未预探测时 xmg_warp_disable 恢复 direct=UseIPv6" \
    "$(jq -r '.outbounds[]|select(.tag=="direct")|.streamSettings.sockopt.domainStrategy' "$XMG_XRAY_CONFIG")" "UseIPv6"
t_contains "xmg_warp_disable 完整保留 GEO blocked 规则" \
    "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geosite:cn"
t_not_contains "xmg_warp_disable 移除残留 warp-out 规则" \
    "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "old.warp"

# 10. YouTube Premium 送中解析器测试
_yt_en="$(_xmg_warp_parse_yt_premium_html 200 '<html>YouTube Premium is not available in your country</html>')"
t_equals "YouTube Premium 英文不可用判为 cn" "${_yt_en%%|*}" "cn"
_yt_zh="$(_xmg_warp_parse_yt_premium_html 200 '<html>YouTube Premium 尚未在您所在的国家/地区推出</html>')"
t_equals "YouTube Premium 中文不可用判为 cn" "${_yt_zh%%|*}" "cn"
_yt_cc="$(_xmg_warp_parse_yt_premium_html 200 '{"countryCode":"CN"}')"
t_equals "YouTube countryCode=CN 判为 cn" "${_yt_cc%%|*}" "cn"
_yt_us="$(_xmg_warp_parse_yt_premium_html 200 '{"countryCode":"US"} Get YouTube Premium')"
t_equals "YouTube Premium US 可用判为 clean" "$_yt_us" "clean|US|available"
_yt_err="$(_xmg_warp_parse_yt_premium_html 000 '')"
t_equals "YouTube HTTP 000 判为 unknown" "${_yt_err%%|*}" "unknown"

# 11. XRAY_LOCATION_ASSET 注入 drop-in 与 OpenRC
t_contains "systemd drop-in 注入 XRAY_LOCATION_ASSET" \
    "$(xmg_xray_generate_dropin_content "$XMG_XRAY_CONFIG")" "XRAY_LOCATION_ASSET=$XMG_XRAY_ASSET_DIR"
t_contains "OpenRC 脚本注入 XRAY_LOCATION_ASSET" \
    "$(xmg_xray_generate_openrc_content "$XMG_XRAY_CONFIG")" "export XRAY_LOCATION_ASSET=\"$XMG_XRAY_ASSET_DIR\""

# 12. xmg_xray_geo_cmd clean 先安全关闭开关再删文件
_make_dat_files
xmg_state_set XRAY_GEO_ENABLED 1
xmg_xray_geo_cmd clean >/dev/null 2>&1
t_equals "geo clean 先将 XRAY_GEO_ENABLED 置 0" "$(xmg_state_get XRAY_GEO_ENABLED)" "0"
t_equals "geo clean 删除 geosite.dat" "$( [ -f "$XMG_XRAY_GEOSITE_FILE" ] && echo exists || echo deleted )" "deleted"
t_equals "geo clean 删除 geoip.dat" "$( [ -f "$XMG_XRAY_GEOIP_FILE" ] && echo exists || echo deleted )" "deleted"

# 13. xmg warp geo CLI 已废弃并指引 xmg xray geo
_cli_geo_rc=0
_cli_geo_out="$(XMG_LIB_DIR="$REPO_ROOT/lib" bash "$REPO_ROOT/xmg" warp geo status 2>&1)" || _cli_geo_rc=$?
t_equals "xmg warp geo 返回 2" "$_cli_geo_rc" "2"
t_contains "xmg warp geo 提示改用 xmg xray geo" "$_cli_geo_out" "xmg xray geo"

# 14. xmg_warp_enable --stack ipv4 注入后保留既有 GEO blocked 规则并置于自连 SSH 之后
_make_account_json "172.16.0.2" "2606:4700:110::2"
cat > "$XMG_XRAY_CONFIG" <<'EOF'
{
  "dns": {"queryStrategy": "UseIP"},
  "inbounds": [{"tag":"in-socks","port":1080,"protocol":"socks","settings":{"auth":"password"}}],
  "outbounds": [
    {"tag": "direct", "protocol": "freedom", "streamSettings": {"sockopt": {"domainStrategy": "UseIPv4v6"}}},
    {"tag": "blocked", "protocol": "blackhole"}
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {"type": "field", "port": "2222", "outboundTag": "direct"},
      {"type": "field", "domain": ["geosite:cn"], "outboundTag": "blocked"},
      {"type": "field", "ip": ["geoip:private","geoip:cn"], "outboundTag": "blocked"}
    ]
  }
}
EOF
export XMG_NET_IPV4=1 XMG_NET_IPV6=1
unset XMG_MOCK_WARP_STACK
xmg_warp_enable global --stack ipv4 >/dev/null 2>&1
t_equals "enable --stack ipv4 置顶 warp-out" "$(jq -r '.outbounds[0].tag' "$XMG_XRAY_CONFIG")" "warp-out"
t_equals "enable --stack ipv4 仅写入 IPv4 地址" "$(jq -c '.outbounds[0].settings.address' "$XMG_XRAY_CONFIG")" '["172.16.0.2/32"]'
t_equals "enable --stack ipv4 将无 IP 约束旧 port=2222 替换为限定本机 IP 的自连 SSH 规则" \
    "$(jq -r '.routing.rules[0] | [.outboundTag,.network,.port,((.ip|length)>0)] | join(":")' "$XMG_XRAY_CONFIG")" "direct:tcp:2222:true"
t_contains "enable --stack ipv4 保留 geosite:cn 拦截规则" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geosite:cn"
t_contains "enable --stack ipv4 保留 geoip:private 拦截规则" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geoip:private"
t_equals "warp.env 不写入 WARP_MODE" "$(grep -c '^WARP_MODE=' "$XMG_WARP_ENV_FILE" || true)" "0"
t_contains "warp.env 写入 WARP_STACK=ipv4" "$(cat "$XMG_WARP_ENV_FILE")" "WARP_STACK=ipv4"

# 15. 送中 IP 规避：连续返回 cn 达上限后不损坏原 account.json
_orig_acc="$(cat "$XMG_WARP_ACCOUNT_FILE")"
_clean_rc=0
XMG_MOCK_YT_PREMIUM_BODY='<html>YouTube Premium is not available in your country</html>' \
XMG_MOCK_YT_PREMIUM_CODE=200 \
_xmg_warp_ensure_clean_ip 1 >/dev/null 2>&1 || _clean_rc=$?
t_equals "持续送中 IP 时 _xmg_warp_ensure_clean_ip 返回 10" "$_clean_rc" "10"
t_equals "规避轮换后 account.json 仍是合法 JSON 且已换端点端口(非仅2408)" \
    "$(jq -r '.endpoint_v4' "$XMG_WARP_ACCOUNT_FILE")" "162.159.193.1:500"

# 16. xmg_warp_optimize_endpoint 支持 --port 指定 WireGuard UDP 端口（不设置 mock EP，真实验证端口透传）
_opt_out="$(unset XMG_MOCK_WARP_OPTIMIZED_EP; xmg_warp_optimize_endpoint --port 1701 2>/dev/null | tail -n 1)"
t_equals "xmg_warp_optimize_endpoint --port 1701 实际产出 1701 端口" "$_opt_out" "162.159.193.1:1701"
_opt_miss_rc=0
xmg_warp_optimize_endpoint --port >/dev/null 2>&1 || _opt_miss_rc=$?
t_equals "xmg_warp_optimize_endpoint --port 缺参返回 2" "$_opt_miss_rc" "2"

# 17. xmg_warp_auto_apply --stack 非法值快速失败返回 2
_auto_bad_rc=0
xmg_warp_auto_apply --stack bogus >/dev/null 2>&1 || _auto_bad_rc=$?
t_equals "xmg_warp_auto_apply --stack 非法值返回 2" "$_auto_bad_rc" "2"

# 18. xmg_xray_geo_cmd on --cn 缺参返回 2
_geo_miss_rc=0
xmg_xray_geo_cmd on --cn >/dev/null 2>&1 || _geo_miss_rc=$?
t_equals "xmg_xray_geo_cmd on --cn 缺参返回 2" "$_geo_miss_rc" "2"

# 19. _xmg_render_self_ssh_port 在未加载 ssh.sh 时读取 sshd_config（含 Include）自定义端口
_ssh_d="$TEST_DIR/sshd"
mkdir -p "$_ssh_d/sshd_config.d"
printf 'Port 2244\n' > "$_ssh_d/sshd_config.d/99-port.conf"
printf 'Include %s/sshd_config.d/*.conf\nPort 22\n' "$_ssh_d" > "$_ssh_d/sshd_config"
_det_ssh_p="$(unset XMG_SSH_PORT; XMG_SSH_CONFIG="$_ssh_d/sshd_config" _xmg_render_self_ssh_port)"
t_equals "未加载 ssh.sh 时从 sshd_config+Include 识别自定义 SSH 端口 2244" "$_det_ssh_p" "2244"

# 20. _xmg_render_norm_host_cidr 拒绝非法 CIDR 与注入字符
_bad_cidr_rc=0
_xmg_render_norm_host_cidr 'foo/bar"baz' >/dev/null 2>&1 || _bad_cidr_rc=$?
t_assert "拒绝含非法字符的伪 CIDR" "[ \"$_bad_cidr_rc\" -ne 0 ]"
_bad_cidr2_rc=0
_xmg_render_norm_host_cidr '999.999.999.999/32' >/dev/null 2>&1 || _bad_cidr2_rc=$?
t_assert "拒绝越界 IPv4 CIDR" "[ \"$_bad_cidr2_rc\" -ne 0 ]"

# 21. 自定义远端 port 2222 direct 规则与自定义 geosite:youtube / geoip:ru blocked 规则必须保留
_make_dat_files
_custom_tpl="$TEST_DIR/custom_keep.tpl.json"
cat > "$_custom_tpl" <<'EOF'
{
  "log": {},
  "dns": {"servers": ["1.1.1.1"]},
  "policy": {"levels": {"0": {}}},
  "inbounds": [],
  "outbounds": [],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {"type": "field", "network": "tcp", "port": "2222", "ip": ["192.0.2.99/32"], "outboundTag": "direct"},
      {"type": "field", "domain": ["geosite:youtube"], "outboundTag": "blocked"},
      {"type": "field", "ip": ["geoip:ru"], "outboundTag": "blocked"},
      {"type": "field", "domain": ["geosite:cn"], "outboundTag": "blocked"}
    ]
  }
}
EOF
xmg_state_stage XRAY_GEO_ENABLED 0
xmg_state_stage WARP_ENABLED 1
xmg_state_stage WARP_PRIVATE_KEY "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
xmg_state_stage WARP_IPV4 "172.16.0.2"
xmg_state_stage WARP_IPV6 "2606:4700:110::1"
xmg_state_stage WARP_STACK "dual"
_ck_out="$(XMG_CONFIG_TEMPLATE="$_custom_tpl" XMG_NET_IPV4=1 XMG_NET_IPV6=1 xmg_render_config 1 0)"
t_contains "render.sh 保留远端主机 192.0.2.99:2222 自定义 direct 规则" "$_ck_out" "192.0.2.99/32"
t_contains "render.sh 保留自定义 geosite:youtube blocked 规则" "$_ck_out" "geosite:youtube"
t_contains "render.sh 保留自定义 geoip:ru blocked 规则" "$_ck_out" "geoip:ru"
t_not_contains "render.sh 关闭 GEO 时剔除托管 geosite:cn 规则" "$_ck_out" "geosite:cn"
xmg_state_stage_clear

# xmg_warp_enable 也必须保留远端主机 192.0.2.99:2222 自定义 direct 规则
cat > "$XMG_XRAY_CONFIG" <<'EOF'
{
  "dns": {"queryStrategy": "UseIP"},
  "inbounds": [],
  "outbounds": [
    {"tag": "direct", "protocol": "freedom", "streamSettings": {"sockopt": {"domainStrategy": "UseIPv4v6"}}},
    {"tag": "blocked", "protocol": "blackhole"}
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {"type": "field", "port": "2222", "outboundTag": "direct"},
      {"type": "field", "network": "tcp", "port": "2222", "ip": ["192.0.2.99/32"], "outboundTag": "direct"},
      {"type": "field", "domain": ["geosite:youtube"], "outboundTag": "blocked"}
    ]
  }
}
EOF
export XMG_NET_IPV4=1 XMG_NET_IPV6=0
xmg_warp_enable global --stack ipv4 >/dev/null 2>&1
t_contains "xmg_warp_enable 保留远端 192.0.2.99:2222 direct 规则" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "192.0.2.99/32"
t_equals "ipv4_only 切换 WARP_STACK=ipv4 后 dns.queryStrategy 收紧为 UseIPv4" "$(jq -r '.dns.queryStrategy' "$XMG_XRAY_CONFIG")" "UseIPv4"
t_contains "xmg_warp_enable 保留自定义 geosite:youtube 规则" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geosite:youtube"
export XMG_NET_IPV4=1 XMG_NET_IPV6=1

# 22. 外部 config GEO 补丁保留自定义 geosite:youtube / geoip:ru blocked 规则
xmg_state_set PROXY_SOCKS_ENABLED 0
xmg_state_set PROXY_VLESS_ENABLED 0
xmg_state_set PROXY_REALITY_ENABLED 0
xmg_state_set PROXY_SS2022_ENABLED 0
cat > "$XMG_XRAY_CONFIG" <<'EOF'
{
  "outbounds": [{"tag":"direct","protocol":"freedom"},{"tag":"blocked","protocol":"blackhole"}],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {"type":"field","domain":["geosite:youtube"],"outboundTag":"blocked"},
      {"type":"field","ip":["geoip:ru"],"outboundTag":"blocked"},
      {"type":"field","domain":["geosite:cn"],"outboundTag":"blocked"}
    ]
  }
}
EOF
xmg_xray_geo_cmd off >/dev/null 2>&1
t_contains "外部配置 geo off 保留自定义 geosite:youtube" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geosite:youtube"
t_contains "外部配置 geo off 保留自定义 geoip:ru" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geoip:ru"
t_not_contains "外部配置 geo off 清除托管 geosite:cn" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geosite:cn"

# 23. lib/proxy.sh GEO 校验失败降级时必须保留全部暂存代理变更（不丢失新端口）
# shellcheck source=/dev/null
source "$REPO_ROOT/lib/proxy.sh"
_make_dat_files
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set PROXY_SOCKS_ENABLED 1
xmg_state_set PROXY_SOCKS_PORT 1080
xmg_state_set PROXY_SOCKS_USER "u1"
xmg_state_set PROXY_SOCKS_PASS "p12345678"
_fb_test_cmd="$TEST_DIR/reject_geo.sh"
cat > "$_fb_test_cmd" <<'EOF'
#!/usr/bin/env bash
for arg in "$@"; do last="$arg"; done
if grep -qE '"(geosite|geoip):' "$last" 2>/dev/null; then
    exit 1
fi
exit 0
EOF
chmod +x "$_fb_test_cmd"
(
    unset XMG_XRAY_CONFIG_TESTCMD
    xmg_xray_binary() { printf '%s\n' "$_fb_test_cmd"; }
    xmg_proxy_apply --socks on --socks-port 2080 >/dev/null 2>&1
)
xmg_state_load
t_equals "GEO 降级提交后自动关闭 XRAY_GEO_ENABLED=0" "$(xmg_state_get XRAY_GEO_ENABLED)" "0"
t_equals "GEO 降级提交后保留新的 PROXY_SOCKS_PORT=2080" "$(xmg_state_get PROXY_SOCKS_PORT)" "2080"
t_equals "GEO 降级提交后 config.json 写入端口 2080" "$(jq -r '.inbounds[]|select(.tag=="inbound-socks")|.port' "$XMG_XRAY_CONFIG")" "2080"
t_not_contains "GEO 降级提交后 config.json 不含 geosite:" "$(cat "$XMG_XRAY_CONFIG")" "geosite:"

# 24. doctor.sh 校验 .dat 最小体积（过小损坏文件告警）
# shellcheck source=/dev/null
source "$REPO_ROOT/lib/doctor.sh"
xmg_state_set XRAY_GEO_ENABLED 1
printf 'tiny' > "$XMG_XRAY_GEOSITE_FILE"
_doc_geo="$(XMG_XRAY_GEOSITE_MIN_BYTES=65536 XMG_XRAY_GEOIP_MIN_BYTES=16 _xmg_doctor_get_geo_status)"
t_contains "doctor.sh 识别过小损坏 geosite.dat" "$_doc_geo" "geosite.dat"

# 25. install.sh 旧版 WARP_MODE=routing 升级不再调用已移除的 routing --geo
t_not_contains "install.sh 不再调用 warp enable routing" "$(cat "$REPO_ROOT/install.sh")" "warp enable routing"
t_contains "install.sh 升级同步使用 warp enable global" "$(cat "$REPO_ROOT/install.sh")" "warp enable global"

# 26. 官方源资产映射回归：geoip.dat 必须拉取 geoip-lite.dat.gz 并解压落盘为 geoip.dat
_dl_log="$TEST_DIR/geo_dl.log"
: > "$_dl_log"
_dl_fixture="$TEST_DIR/geo_fixture"
mkdir -p "$_dl_fixture"
printf 'fake-geosite-official-payload-0123456789' | gzip -c > "$_dl_fixture/geosite.dat.gz"
printf 'fake-geoip-lite-official-payload-012345' | gzip -c > "$_dl_fixture/geoip-lite.dat.gz"
(
    cd "$_dl_fixture" || exit 1
    _xmg_xray_geo_sha256 "$_dl_fixture/geosite.dat.gz" | awk '{print $1 "  geosite.dat.gz"}' > "$_dl_fixture/geosite.dat.gz.sha256sum"
    _xmg_xray_geo_sha256 "$_dl_fixture/geoip-lite.dat.gz" | awk '{print $1 "  geoip-lite.dat.gz"}' > "$_dl_fixture/geoip-lite.dat.gz.sha256sum"
)
rm -f "$XMG_XRAY_GEOSITE_FILE" "$XMG_XRAY_GEOIP_FILE"
_dl_rc=0
(
    _xmg_xray_geo_fetch() {
        local url="$1" out="$2" fname=""
        printf '%s\n' "$url" >> "$_dl_log"
        fname="${url##*/}"
        [ -f "$_dl_fixture/$fname" ] || return 1
        cp -f -- "$_dl_fixture/$fname" "$out"
    }
    xmg_xray_geo_update >/dev/null 2>&1
) || _dl_rc=$?
t_equals "xmg_xray_geo_update 使用官方映射下载成功" "$_dl_rc" "0"
t_contains "geosite 拉取 geosite.dat.gz" "$(cat "$_dl_log")" "/geosite.dat.gz"
t_contains "geoip 拉取 geoip-lite.dat.gz" "$(cat "$_dl_log")" "/geoip-lite.dat.gz"
t_not_contains "geoip 不再请求不存在的 geoip.dat.gz" "$(cat "$_dl_log")" "/geoip.dat.gz"
t_equals "解压后落盘为 geoip.dat 且内容正确" "$(cat "$XMG_XRAY_GEOIP_FILE" 2>/dev/null || true)" "fake-geoip-lite-official-payload-012345"

# 27. XRAY_GEO_WARP_SPLIT 默认值、合法值校验与双引擎等价分流渲染
xmg_state_init
t_equals "XRAY_GEO_WARP_SPLIT 默认值为 0" "$(xmg_state_get XRAY_GEO_WARP_SPLIT)" "0"
xmg_state_stage XRAY_GEO_WARP_SPLIT 2
xmg_state_validate >/dev/null 2>&1
t_equals "非法 XRAY_GEO_WARP_SPLIT 返回 2" "$?" "2"
xmg_state_stage_clear

_make_dat_files
export XMG_NET_IPV4=1 XMG_NET_IPV6=1
xmg_state_stage XRAY_GEO_ENABLED 1
xmg_state_stage XRAY_GEO_WARP_SPLIT 1
xmg_state_stage WARP_ENABLED 1
xmg_state_stage WARP_PRIVATE_KEY "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
xmg_state_stage WARP_IPV4 "172.16.0.2"
xmg_state_stage WARP_IPV6 "2606:4700:110::1"
xmg_state_stage WARP_STACK "dual"
_render_both_check "WARP开+GEO开+WARP_SPLIT开" 1
_cfg_ws="$_RENDER_OUT"
t_equals "WARP_SPLIT 激活时 outbounds[0] 为 direct" "$(printf '%s' "$_cfg_ws" | jq -r '.outbounds[0].tag')" "direct"
t_equals "WARP_SPLIT 激活时 outbounds[1] 为 warp-out" "$(printf '%s' "$_cfg_ws" | jq -r '.outbounds[1].tag')" "warp-out"
t_equals "WARP_SPLIT 激活时 outbounds[2] 为 blocked" "$(printf '%s' "$_cfg_ws" | jq -r '.outbounds[2].tag')" "blocked"
t_equals "WARP_SPLIT Rule 0 为自连 SSH direct" \
    "$(printf '%s' "$_cfg_ws" | jq -r '.routing.rules[0] | [.outboundTag,.network,.port] | join(":")')" "direct:tcp:2222"
t_equals "WARP_SPLIT Rule 1 为 blocked 域名" "$(printf '%s' "$_cfg_ws" | jq -r '.routing.rules[1].outboundTag')" "blocked"
t_equals "WARP_SPLIT Rule 2 为 blocked IP" "$(printf '%s' "$_cfg_ws" | jq -r '.routing.rules[2].outboundTag')" "blocked"
t_equals "WARP_SPLIT Rule 3 为 warp-out 且含 4 预设标签" \
    "$(printf '%s' "$_cfg_ws" | jq -c '.routing.rules[3] | {tag:.outboundTag,domain:(.domain|sort)}')" \
    '{"tag":"warp-out","domain":["geosite:anthropic","geosite:google-gemini","geosite:netflix","geosite:openai"]}'

# 缺 geosite.dat 时回退 WARP 全局模式（绝不输出 geosite:）
rm -f "$XMG_XRAY_GEOSITE_FILE"
_cfg_ws_nodat="$(xmg_render_config 1 0)"
t_equals "缺 geosite.dat 时 WARP_SPLIT 回退 warp-out 置顶" "$(printf '%s' "$_cfg_ws_nodat" | jq -r '.outbounds[0].tag')" "warp-out"
t_not_contains "缺 geosite.dat 时不输出 geosite:" "$_cfg_ws_nodat" "geosite:"

# XRAY_GEO_ENABLED=0 时即使有 geosite.dat 也回退 WARP 全局模式
_make_dat_files
xmg_state_stage XRAY_GEO_ENABLED 0
_cfg_ws_geooff="$(xmg_render_config 1 0)"
t_equals "GEO 关闭时 WARP_SPLIT 回退 warp-out 置顶" "$(printf '%s' "$_cfg_ws_geooff" | jq -r '.outbounds[0].tag')" "warp-out"
t_not_contains "GEO 关闭时不输出 geosite:" "$_cfg_ws_geooff" "geosite:"
xmg_state_stage_clear

# 28. CLI 校验：GEO 关闭时禁止开启 --warp-split；纯 IPv6 下输出提醒
xmg_state_set XRAY_GEO_ENABLED 0
xmg_state_set XRAY_GEO_WARP_SPLIT 0
_ws_geooff_rc=0
xmg_xray_geo_cmd config --warp-split on >/dev/null 2>&1 || _ws_geooff_rc=$?
t_assert "GEO 关闭时 --warp-split on 返回非零" "[ \"$_ws_geooff_rc\" -ne 0 ]"
t_equals "GEO 关闭时 --warp-split on 不修改 state.env" "$(xmg_state_get XRAY_GEO_WARP_SPLIT)" "0"

_make_dat_files
xmg_state_set XRAY_GEO_ENABLED 1
_ws_v6_warn="$(XMG_NET_IPV4=0 XMG_NET_IPV6=1 xmg_xray_geo_cmd config --warp-split on 2>&1)"
t_contains "纯 IPv6 下开启 --warp-split on 输出 IPv4-only 提醒" "$_ws_v6_warn" "IPv4-only"
export XMG_NET_IPV4=1 XMG_NET_IPV6=1

# 29. 外部配置补丁与 xmg_warp_enable 保留 WARP_SPLIT 策略及用户自定义规则
xmg_state_set PROXY_SOCKS_ENABLED 0
xmg_state_set PROXY_VLESS_ENABLED 0
xmg_state_set PROXY_REALITY_ENABLED 0
xmg_state_set PROXY_SS2022_ENABLED 0
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 0
cat > "$XMG_XRAY_CONFIG" <<'EOF'
{
  "outbounds": [
    {"tag": "warp-out", "protocol": "wireguard"},
    {"tag": "direct", "protocol": "freedom"},
    {"tag": "blocked", "protocol": "blackhole"}
  ],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {"type":"field","network":"tcp","port":"2222","ip":["127.0.0.1/32"],"outboundTag":"direct"},
      {"type":"field","domain":["geosite:youtube"],"outboundTag":"blocked"},
      {"type":"field","domain":["domain:keep.warp"],"outboundTag":"warp-out"}
    ]
  }
}
EOF
_ws_cmd_rc=0
xmg_xray_geo_cmd config --warp-split on >/dev/null 2>&1 || _ws_cmd_rc=$?
t_equals "外部配置 --warp-split on 返回 0" "$_ws_cmd_rc" "0"
t_equals "外部配置 --warp-split on 将 direct 置顶" "$(jq -r '.outbounds[0].tag' "$XMG_XRAY_CONFIG")" "direct"
t_equals "外部配置 --warp-split on 保持自连 SSH 在 Rule 0（高于 geoip:private）" \
    "$(jq -r '.routing.rules[0] | [.outboundTag,.network,.port] | join(":")' "$XMG_XRAY_CONFIG")" "direct:tcp:2222"
t_contains "外部配置 --warp-split on 挂载 geosite:openai" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geosite:openai"
t_contains "外部配置 --warp-split on 保留自定义 geosite:youtube" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geosite:youtube"
t_contains "外部配置 --warp-split on 保留自定义 domain:keep.warp" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "domain:keep.warp"

_ws_cmd_rc=0
xmg_xray_geo_cmd config --warp-split off >/dev/null 2>&1 || _ws_cmd_rc=$?
t_equals "外部配置 --warp-split off 返回 0" "$_ws_cmd_rc" "0"
t_equals "外部配置 --warp-split off 将 warp-out 恢复置顶" "$(jq -r '.outbounds[0].tag' "$XMG_XRAY_CONFIG")" "warp-out"
t_not_contains "外部配置 --warp-split off 移除托管 geosite:openai" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geosite:openai"
t_contains "外部配置 --warp-split off 保留自定义 geosite:youtube" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geosite:youtube"
t_contains "外部配置 --warp-split off 保留自定义 domain:keep.warp" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "domain:keep.warp"

_ws_cmd_rc=0
xmg_xray_geo_cmd config --warp-split on >/dev/null 2>&1 || _ws_cmd_rc=$?
t_equals "外部配置二次 --warp-split on 返回 0" "$_ws_cmd_rc" "0"
_ws_cmd_rc=0
xmg_xray_geo_cmd off >/dev/null 2>&1 || _ws_cmd_rc=$?
t_equals "外部配置 geo off 返回 0" "$_ws_cmd_rc" "0"
t_equals "外部配置 geo off 将 warp-out 恢复置顶" "$(jq -r '.outbounds[0].tag' "$XMG_XRAY_CONFIG")" "warp-out"
t_not_contains "外部配置 geo off 移除托管 geosite:openai" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geosite:openai"
t_contains "外部配置 geo off 保留自定义 geosite:youtube" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geosite:youtube"
t_contains "外部配置 geo off 保留自定义 domain:keep.warp" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "domain:keep.warp"

# 未启用托管分流且用户自定义 direct 置顶时，geo off 不得强行劫持 warp-out 到 outbounds[0]
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 0
cat > "$XMG_XRAY_CONFIG" <<'EOF'
{
  "outbounds": [
    {"tag": "direct", "protocol": "freedom"},
    {"tag": "warp-out", "protocol": "wireguard"},
    {"tag": "blocked", "protocol": "blackhole"}
  ],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {"type":"field","domain":["domain:keep.warp"],"outboundTag":"warp-out"}
    ]
  }
}
EOF
xmg_xray_geo_cmd off >/dev/null 2>&1
t_equals "未启用托管分流时 geo off 保留用户自定义 direct 置顶" "$(jq -r '.outbounds[0].tag' "$XMG_XRAY_CONFIG")" "direct"

# xmg_warp_enable 在 WARP_SPLIT=1 且 geosite.dat 就绪时保留 direct 置顶与托管 4 标签规则
_make_account_json "172.16.0.2" "2606:4700:110::2"
xmg_state_set XRAY_GEO_ENABLED 1
xmg_state_set XRAY_GEO_WARP_SPLIT 1
cat > "$XMG_XRAY_CONFIG" <<'EOF'
{
  "dns": {"queryStrategy": "UseIP"},
  "inbounds": [{"tag":"in-socks","port":1080,"protocol":"socks","settings":{"auth":"password"}}],
  "outbounds": [
    {"tag": "direct", "protocol": "freedom", "streamSettings": {"sockopt": {"domainStrategy": "UseIPv4v6"}}},
    {"tag": "blocked", "protocol": "blackhole"}
  ],
  "routing": {
    "domainStrategy": "IPIfNonMatch",
    "rules": [
      {"type": "field", "network": "tcp", "port": "2222", "ip": ["192.0.2.99/32"], "outboundTag": "direct"},
      {"type": "field", "domain": ["geosite:cn"], "outboundTag": "blocked"},
      {"type": "field", "ip": ["geoip:private","geoip:cn"], "outboundTag": "blocked"}
    ]
  }
}
EOF
export XMG_NET_IPV4=1 XMG_NET_IPV6=1
unset XMG_MOCK_WARP_STACK
_we_rc=0
xmg_warp_enable global --stack ipv4 >/dev/null 2>&1 || _we_rc=$?
t_equals "WARP_SPLIT=1 时 xmg_warp_enable 返回 0" "$_we_rc" "0"
t_equals "WARP_SPLIT=1 时 xmg_warp_enable 保持 direct 置顶" "$(jq -r '.outbounds[0].tag' "$XMG_XRAY_CONFIG")" "direct"
t_equals "WARP_SPLIT=1 时 xmg_warp_enable 将 warp-out 置于索引 1" "$(jq -r '.outbounds[1].tag' "$XMG_XRAY_CONFIG")" "warp-out"
t_equals "WARP_SPLIT=1 时 xmg_warp_enable 将 blocked 置于索引 2" "$(jq -r '.outbounds[2].tag' "$XMG_XRAY_CONFIG")" "blocked"
t_equals "WARP_SPLIT=1 时 xmg_warp_enable 精确挂载 4 标签 warp-out 规则" \
    "$(jq -c '.routing.rules[] | select(.outboundTag=="warp-out") | .domain | sort' "$XMG_XRAY_CONFIG")" \
    '["geosite:anthropic","geosite:google-gemini","geosite:netflix","geosite:openai"]'
t_contains "WARP_SPLIT=1 时 xmg_warp_enable 保留远端 192.0.2.99:2222 规则" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "192.0.2.99/32"
t_contains "WARP_SPLIT=1 时 xmg_warp_enable 保留 geosite:cn 拦截规则" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geosite:cn"
t_contains "WARP_SPLIT=1 时 xmg_warp_enable 保留 geoip:private 拦截规则" "$(jq -c '.routing.rules' "$XMG_XRAY_CONFIG")" "geoip:private"
t_contains "geo status 显示 WARP 分流生效中" "$(xmg_xray_geo_cmd status)" "开 (AI/流媒体走 WARP"

# 新子进程仅读 state.env 时 xmg_warp_status 也必须正确识别分流模式
_fresh_warp_st="$(
    unset XMG_STATE XMG_STATE_STAGE
    declare -gA XMG_STATE=() XMG_STATE_STAGE=()
    xmg_warp_status 2>/dev/null || true
)"
t_contains "未加载 state 内存态时 xmg_warp_status 正确显示部分分流" "$_fresh_warp_st" "部分分流 (AI/流媒体走 WARP)"

# 30. 回归：未预载 XMG_STATE 时 xmg_xray_geo_cmd 自动加载 state.env，且 geo on 缺 dat 时对 update 传 --no-reload
_geo_fresh_log="$TEST_DIR/geo_fresh.log"
: > "$_geo_fresh_log"
xmg_state_set PROXY_REALITY_ENABLED 1
xmg_state_set XRAY_GEO_ENABLED 0
(
    unset XMG_STATE XMG_STATE_STAGE
    declare -gA XMG_STATE=() XMG_STATE_STAGE=()
    _xmg_xray_geo_has_geosite() { return 1; }
    _xmg_xray_geo_has_geoip() { return 1; }
    xmg_xray_geo_update() { printf 'UPDATE:%s\n' "$*" >> "$_geo_fresh_log"; return 0; }
    _xmg_xray_geo_apply_state() {
        _xmg_xray_geo_has_managed_inbound && printf 'MANAGED=1\n' >> "$_geo_fresh_log" || printf 'MANAGED=0\n' >> "$_geo_fresh_log"
        return 0
    }
    xmg_xray_geo_cmd on >/dev/null 2>&1
)
t_contains "geo on 缺 dat 时向 update 传入 --no-reload 避免双重启" "$(cat "$_geo_fresh_log")" "UPDATE:--no-reload"
t_contains "未预载 XMG_STATE 时 xmg_xray_geo_cmd 正确识别托管入站" "$(cat "$_geo_fresh_log")" "MANAGED=1"


