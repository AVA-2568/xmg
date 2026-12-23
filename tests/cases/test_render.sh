#!/usr/bin/env bash
# 渲染产物精简校验（Task 12 前的测试瘦身）
#
# 背景：原 test_render_common/vless/config/socks.sh 共 154 条断言，逐字段比对
# 官方文档。用户明确「配置不用测，依据官方文档即可，我会自己测试」，
# 且全量套件在本机（每次断言 fork）耗时逼近运行器上限。
# 故只保留「能挡住静默失效」的最小集合：产物合法性、共存结构、
# 铁律禁止字段、必备字段、streamSettings 归属。字段级明细交给官方文档。
#
# shellcheck shell=bash

# --- 环境隔离 ---
# run.sh 在同一个 shell 里依次 source 多个用例，本用例对全局变量的修改会漏给
# 后面的用例；state.sh/render.sh 又是「加载一次」的。故进出各快照/恢复一次。
_TC_HAS_ETC="${XMG_ETC_DIR+x}"
_TC_HAS_STATE_DIR="${XMG_XRAY_STATE_DIR+x}"
_TC_HAS_STATE_FILE="${XMG_STATE_FILE+x}"
_TC_HAS_LOG_DIR="${XMG_LOG_DIR+x}"
_TC_HAS_XRAY_LOG_DIR="${XMG_XRAY_LOG_DIR+x}"
_TC_HAS_NET_IPV4="${XMG_NET_IPV4+x}"
_TC_HAS_NET_IPV6="${XMG_NET_IPV6+x}"
_TC_SAVED_ETC="${XMG_ETC_DIR-}"
_TC_SAVED_STATE_DIR="${XMG_XRAY_STATE_DIR-}"
_TC_SAVED_STATE_FILE="${XMG_STATE_FILE-}"
_TC_SAVED_LOG_DIR="${XMG_LOG_DIR-}"
_TC_SAVED_XRAY_LOG_DIR="${XMG_XRAY_LOG_DIR-}"
_TC_SAVED_NET_IPV4="${XMG_NET_IPV4-}"
_TC_SAVED_NET_IPV6="${XMG_NET_IPV6-}"

XMG_TMP="$(mktemp -d)"
export XMG_ETC_DIR="$XMG_TMP/etc"
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_LOG_DIR="$XMG_TMP/log"
unset XMG_XRAY_LOG_DIR

# shellcheck source=../../lib/state.sh
source "$TESTS_DIR/../lib/state.sh"
source "$TESTS_DIR/../lib/render.sh"
xmg_state_init

# ============================================================================
# 纯 bash JSON 合法性检查器（零依赖：目标机 0.5C/215MB 无 jq/python）
# 「长得像 JSON」不等于「是合法 JSON」：heredoc 少逗号、字符串落裸控制字符、
# 括号跨块不配对，都只有真机启动失败才暴露。本检查器正是为抓这些而留。
# ============================================================================
_json_err=""
_json_check() {
    local s="$1"
    local n=${#s} i=0
    local ch nx
    local -a stack=()
    _json_err=""

    while [ "$i" -lt "$n" ]; do
        ch="${s:i:1}"
        case "$ch" in
            '"')
                local closed=0
                i=$((i + 1))
                while [ "$i" -lt "$n" ]; do
                    ch="${s:i:1}"
                    if [ "$ch" = "\\" ]; then
                        nx="${s:i+1:1}"
                        case "$nx" in
                            '"'|'\'|'/'|'b'|'f'|'n'|'r'|'t'|'u') ;;
                            *)
                                _json_err="位置 $i：非法转义 \\$nx"
                                return 1
                                ;;
                        esac
                        if [ "$nx" = "u" ]; then
                            local hex="${s:i+2:4}"
                            if [[ ! "$hex" =~ ^[0-9a-fA-F]{4}$ ]]; then
                                _json_err="位置 $i：\\u 后缺 4 位十六进制"
                                return 1
                            fi
                            i=$((i + 4))
                        fi
                        i=$((i + 2))
                        continue
                    fi
                    if [[ "$ch" == [$'\x01'-$'\x1f'] ]]; then
                        _json_err="位置 $i：字符串内有未转义控制字符"
                        return 1
                    fi
                    if [ "$ch" = '"' ]; then
                        closed=1
                        break
                    fi
                    i=$((i + 1))
                done
                if [ "$closed" -ne 1 ]; then
                    _json_err="位置 $i：字符串未闭合"
                    return 1
                fi
                i=$((i + 1))
                continue
                ;;
            '{'|'[')
                stack+=("$ch")
                ;;
            '}'|']')
                local want
                if [ "${#stack[@]}" -eq 0 ]; then
                    _json_err="位置 $i：多余的 $ch"
                    return 1
                fi
                want="${stack[$((${#stack[@]} - 1))]}"
                stack=("${stack[@]:0:$((${#stack[@]} - 1))}")
                if { [ "$ch" = "}" ] && [ "$want" != "{" ]; } \
                    || { [ "$ch" = "]" ] && [ "$want" != "[" ]; }; then
                    _json_err="位置 $i：$ch 与 $want 不配对"
                    return 1
                fi
                local j=$((i - 1))
                while [ "$j" -ge 0 ]; do
                    case "${s:j:1}" in
                        ' '|$'\t'|$'\n'|$'\r') j=$((j - 1)) ;;
                        *) break ;;
                    esac
                done
                if [ "$j" -ge 0 ] && [ "${s:j:1}" = "," ]; then
                    _json_err="位置 $i：$ch 前有尾逗号"
                    return 1
                fi
                ;;
            '/')
                _json_err="位置 $i：JSON 不允许注释"
                return 1
                ;;
        esac
        i=$((i + 1))
    done

    if [ "${#stack[@]}" -ne 0 ]; then
        _json_err="有 ${#stack[@]} 个括号未闭合"
        return 1
    fi
    return 0
}

t_json_valid() {
    local desc="$1" doc="$2"
    if _json_check "$doc"; then
        TESTS_PASS=$((TESTS_PASS + 1))
    else
        TESTS_FAIL=$((TESTS_FAIL + 1))
        printf '  [FAIL] %s\n' "$desc" >&2
        printf '         JSON 非法: %s\n' "$_json_err" >&2
    fi
    return 0
}

# 子串判定助手（多参数直接调用，不走 eval / 不 fork）
# _t_has_all doc tok...   全部出现才返回 0
# _t_absent_tokens doc tok...  全部不出现才返回 0
_t_has_all() {
    local doc="$1"; shift
    local tok
    for tok in "$@"; do
        case "$doc" in
            *"$tok"*) ;;
            *) return 1 ;;
        esac
    done
    return 0
}
_t_absent_tokens() {
    local doc="$1"; shift
    local tok
    for tok in "$@"; do
        case "$doc" in
            *"$tok"*) return 1 ;;
        esac
    done
    return 0
}

# ============================================================================
# 造数据
# ============================================================================
CERT="$XMG_TMP/fullchain.crt"
KEY="$XMG_TMP/priv.key"
printf 'cert\n' > "$CERT"
printf 'key\n' > "$KEY"

xmg_state_set PROXY_SOCKS_ENABLED 1
xmg_state_set PROXY_SOCKS_PORT 1080
xmg_state_set PROXY_SOCKS_LISTEN "0.0.0.0"
xmg_state_set PROXY_SOCKS_USER "alice"
xmg_state_set PROXY_SOCKS_PASS "supersecret"
xmg_state_set PROXY_SOCKS_UDP 0
xmg_state_set PROXY_VLESS_ENABLED 1
xmg_state_set PROXY_VLESS_PORT 443
xmg_state_set PROXY_VLESS_LISTEN "0.0.0.0"
xmg_state_set PROXY_VLESS_DOMAIN "example.com"
xmg_state_set PROXY_VLESS_UUID "5783a3e7-e373-51cd-8642-c83782b807c5"
xmg_state_set PROXY_VLESS_ENCRYPTION "client-encryption-pair"
xmg_state_set PROXY_VLESS_DECRYPTION "server-decryption-pair"
xmg_state_set PROXY_VLESS_PATH "/xhttpx"
xmg_state_set PROXY_VLESS_MODE "auto"
xmg_state_set PROXY_VLESS_CERT_FILE "$CERT"
xmg_state_set PROXY_VLESS_KEY_FILE "$KEY"

C1="$(xmg_render_config 1 0)"   # 仅 SOCKS
C2="$(xmg_render_config 0 1)"   # 仅 VLESS
C3="$(xmg_render_config 1 1)"   # 共存

t_contains "按用户豁免保留 Freedom firewall" "$C3" '"firewall"'
t_not_contains "不再输出已弃用的 finalRules" "$C3" '"finalRules"'
t_contains "按用户豁免保留显式 allow 行为" "$C3" '"action": "allow"'

# 旧 state.env 缺少 VLESS Encryption 密钥对时必须要求重新配置，不能渲染非法 VLESS。
xmg_state_set PROXY_VLESS_ENCRYPTION ""
xmg_state_set PROXY_VLESS_DECRYPTION ""
C_LEGACY_VLESS="$(xmg_render_config 0 1)"
t_json_valid "旧版 VLESS 缺少密钥对时配置仍为合法 JSON" "$C_LEGACY_VLESS"
t_not_contains "旧版 VLESS 缺少密钥对时不得渲染 VLESS 入站" "$C_LEGACY_VLESS" '"tag": "inbound-vless"'
t_not_contains "旧版 VLESS 不得渲染空 decryption" "$C_LEGACY_VLESS" '"decryption": ""'
t_not_contains "旧版 VLESS 不得无条件注入 Vision flow" "$C_LEGACY_VLESS" '"flow": "xtls-rprx-vision"'
xmg_state_set PROXY_VLESS_ENCRYPTION "client-encryption-pair"
xmg_state_set PROXY_VLESS_DECRYPTION "server-decryption-pair"

# ============================================================================
# 1. 三种组合的产物都是合法 JSON
# ============================================================================
t_json_valid "仅 SOCKS 配置是合法 JSON" "$C1"
t_json_valid "仅 VLESS 配置是合法 JSON" "$C2"
t_json_valid "共存配置是合法 JSON" "$C3"

# ============================================================================
# 2. 共存时 inbounds 恰 2 个，tag 分别为 inbound-socks / inbound-vless，端口不同
# ============================================================================
_t_c3_inbound_tags="$(printf '%s' "$C3" | grep -c '"tag": "inbound-')"
t_equals "共存时 inbounds 恰为 2 个" "$_t_c3_inbound_tags" "2"

t_assert "共存时 tag 为 inbound-socks 与 inbound-vless" \
    _t_has_all "$C3" '"tag": "inbound-socks"' '"tag": "inbound-vless"'

_t_c3_ports="$(printf '%s' "$C3" | grep -oE '"port": [0-9]+' | awk '{print $2}' | sort -u | wc -l | tr -d ' ')"
t_equals "共存时两入站端口不同" "$_t_c3_ports" "2"

# ============================================================================
# 3. 铁律禁止字段（对产物，不对源码）：依据 https://lcuwx2016.github.io/xtls/config 规范
#    network（传输字段应为 method）/ mux（XHTTP 下不可用）
#    extra、email（用户确认不暴露）/ accounts（入站用户列表应为 users）/ noauth（SOCKS 必须强口令）
#    tcpSettings（传输字段名为 rawSettings）
# ============================================================================
t_assert "共存产物不含铁律禁止字段" \
    _t_absent_tokens "$C3" \
    '"mux"' '"extra"' '"email"' '"accounts"' 'noauth' 'tcpSettings' '"tcpFastOpen"'

# ============================================================================
# 4. 必备字段必须出现（依据 https://lcuwx2016.github.io/xtls/config 规范）
# ============================================================================
t_assert "共存产物含必备字段 network/users/decryption/auth" \
    _t_has_all "$C3" '"network": "xhttp"' '"users"' '"decryption": "server-decryption-pair"' '"flow": "xtls-rprx-vision"' '"auth": "password"'

# ============================================================================
# 5. SOCKS 入站不得带 streamSettings：全产物中 streamSettings 只应出现 1 次（VLESS）
# ============================================================================
_t_c3_ss="$(printf '%s' "$C3" | jq '[.inbounds[] | select(.streamSettings != null)] | length')"
t_equals "共存产物入站中 streamSettings 恰出现在 VLESS 一处" "$_t_c3_ss" "1"
_t_c1_in_ss="$(printf '%s' "$C1" | jq '[.inbounds[] | select(.streamSettings != null)] | length')"
t_equals "仅 SOCKS 产物入站无 streamSettings" "$_t_c1_in_ss" "0"

# ============================================================================
# 6. Task 4 加固字段断言 (rejectUnknownSni, domainStrategy, connIdle, IPv6 DoH)
# ============================================================================
# SS 2022 is an independent inbound and can run beside all existing protocols.
xmg_state_set PROXY_SS2022_ENABLED 1
xmg_state_set PROXY_SS2022_PORT 8388
xmg_state_set PROXY_SS2022_PASSWORD "MDEyMzQ1Njc4OWFiY2RlZg=="
C_SS2022="$(xmg_render_config 1 1)"
t_json_valid "SOCKS/VLESS/SS2022 并行配置为合法 JSON" "$C_SS2022"
t_contains "SS2022 inbound method/password 正确" "$C_SS2022" '"tag": "inbound-ss2022"' '"method": "2022-blake3-aes-128-gcm"' '"password": "MDEyMzQ1Njc4OWFiY2RlZg=="'
_t_count_ss="$(printf '%s' "$C_SS2022" | jq '[.inbounds[] | select(.protocol == "shadowsocks")] | length')"
t_equals "并行配置含一个 SS2022 inbound" "$_t_count_ss" "1"
_t_ss_sniff="$(printf '%s' "$C_SS2022" | jq -r '.inbounds[] | select(.protocol == "shadowsocks") | [.sniffing.enabled, .sniffing.routeOnly] | @tsv')"
t_equals "jq 渲染的 SS2022 启用域名嗅探且仅用于路由" "$_t_ss_sniff" $'true\ttrue'
xmg_state_set PROXY_SS2022_ENABLED 0

# 6.1 VLESS TLS rejectUnknownSni 阻断空 SNI 探测
t_contains "VLESS 产物 tlsSettings 包含 rejectUnknownSni: true" "$C2" '"rejectUnknownSni": true'
t_contains "共存产物 tlsSettings 包含 rejectUnknownSni: true" "$C3" '"rejectUnknownSni": true'

# 6.2 Freedom 出站闭环 domainStrategy（有 IPv4 时优先 IPv4）
t_contains "默认/双栈下 freedom 出站包含 domainStrategy: UseIPv4v6" "$C3" '"domainStrategy": "UseIPv4v6"'

# 6.3 Policy 自适应档位（默认无 detect.sh 时兜底 bufsz=16 -> extreme_low: 180/1/2）
t_contains "Policy 配置包含 bufferSize: 16" "$C3" '"bufferSize": 16'
t_contains "Policy 配置包含 connIdle: 180" "$C3" '"connIdle": 180'
t_contains "Policy 配置包含 uplinkOnly: 1" "$C3" '"uplinkOnly": 1'
t_contains "Policy 配置包含 downlinkOnly: 2" "$C3" '"downlinkOnly": 2'

# 6.3.1 DNS stale 缓存字段
t_contains "DNS 配置包含 disableCache: false" "$C3" '"disableCache": false'
t_contains "DNS 配置包含 serveStale: true" "$C3" '"serveStale": true'
t_contains "DNS 配置包含 serveExpiredTTL: 3600" "$C3" '"serveExpiredTTL": 3600'

# 6.3.2 inbound-vless sockopt 存在，inbound-socks 与 inbound-ss2022 不含 streamSettings，全局无 tcpFastOpen
xmg_state_set PROXY_SS2022_ENABLED 1
C_SOCKOPT_JQ="$(xmg_render_config 1 1)"
t_equals "jq 渲染 inbound-vless streamSettings.sockopt 含 60/15/15000" \
    "$(printf '%s' "$C_SOCKOPT_JQ" | jq -r '.inbounds[] | select(.tag=="inbound-vless") | [.streamSettings.sockopt.tcpKeepAliveIdle, .streamSettings.sockopt.tcpKeepAliveInterval, .streamSettings.sockopt.tcpUserTimeout] | @tsv')" \
    $'60\t15\t15000'
t_equals "jq 渲染 inbound-socks 与 inbound-ss2022 均不含 streamSettings" \
    "$(printf '%s' "$C_SOCKOPT_JQ" | jq '[.inbounds[] | select(.tag=="inbound-socks" or .tag=="inbound-ss2022") | select(.streamSettings != null)] | length')" \
    "0"
t_not_contains "jq 渲染全局不得启用 tcpFastOpen" "$C_SOCKOPT_JQ" '"tcpFastOpen"'
xmg_state_set PROXY_SS2022_ENABLED 0

# 6.3.3 Policy 64KB / 256KB 档位映射 (jq 路径)
xmg_state_set XMG_BUFFER_SIZE 64
C_BUF64="$(xmg_render_config 1 1)"
t_contains "bufsz=64 时 connIdle=240" "$C_BUF64" '"connIdle": 240'
t_contains "bufsz=64 时 uplinkOnly=1" "$C_BUF64" '"uplinkOnly": 1'
t_contains "bufsz=64 时 downlinkOnly=3" "$C_BUF64" '"downlinkOnly": 3'
xmg_state_set XMG_BUFFER_SIZE 256
C_BUF256="$(xmg_render_config 1 1)"
t_contains "bufsz=256 时 connIdle=300" "$C_BUF256" '"connIdle": 300'
t_contains "bufsz=256 时 uplinkOnly=2" "$C_BUF256" '"uplinkOnly": 2'
t_contains "bufsz=256 时 downlinkOnly=5" "$C_BUF256" '"downlinkOnly": 5'
xmg_state_set XMG_BUFFER_SIZE 16

# 6.4 默认/双栈下 DNS DoH 与 queryStrategy
t_contains "默认/双栈下 DNS servers 包含 1.1.1.1" "$C3" '"https+local://1.1.1.1/dns-query"'
t_contains "默认/双栈下 DNS servers 包含 8.8.8.8" "$C3" '"https+local://8.8.8.8/dns-query"'
t_contains "默认/双栈下 DNS queryStrategy 为 UseIP" "$C3" '"queryStrategy": "UseIP"'

# 6.5 纯 IPv6 场景动态适配 (XMG_NET_IPV4=0 && XMG_NET_IPV6=1)
XMG_NET_IPV4=0
XMG_NET_IPV6=1
C_IPV6="$(xmg_render_config 1 1)"
t_json_valid "纯 IPv6 场景配置是合法 JSON" "$C_IPV6"
t_contains "纯 IPv6 下 freedom 出站 domainStrategy 为 UseIPv6" "$C_IPV6" '"domainStrategy": "UseIPv6"'
t_contains "纯 IPv6 下 DNS servers 包含 Cloudflare IPv6 DoH" "$C_IPV6" '"https+local://[2606:4700:4700::1111]/dns-query"'
t_contains "纯 IPv6 下 DNS servers 包含 Google IPv6 DoH" "$C_IPV6" '"https+local://[2001:4860:4860::8888]/dns-query"'
t_contains "纯 IPv6 下 DNS queryStrategy 为 UseIPv6" "$C_IPV6" '"queryStrategy": "UseIPv6"'
t_not_contains "纯 IPv6 下 DNS servers 不包含 IPv4 1.1.1.1" "$C_IPV6" '"https+local://1.1.1.1/dns-query"'
unset XMG_NET_IPV4 XMG_NET_IPV6

# 6.6 无方案启用 (0 0) 时生成空 inbounds 列表（合法且不含非法 tunnel 协议）
C0="$(xmg_render_config 0 0)"
t_json_valid "两方案均未启用配置是合法 JSON" "$C0"
t_contains "两方案均未启用时 inbounds 为空列表" "$C0" '"inbounds": []'
t_not_contains "两方案均未启用时不包含 tunnel 协议" "$C0" '"tunnel"'

# 6.7 环境变量指定自定义模板生效
C_CUSTOM_TPL="$XMG_TMP/custom_template.json"
printf '{"log":{},"dns":{},"policy":{"levels":{"0":{}}},"inbounds":[],"outbounds":[],"customMarker":"customValue"}\n' > "$C_CUSTOM_TPL"
XMG_CONFIG_TEMPLATE="$C_CUSTOM_TPL"
C_CUSTOM="$(xmg_render_config 1 0)"
t_json_valid "自定义模板配置是合法 JSON" "$C_CUSTOM"
t_contains "自定义模板字段正确透传" "$C_CUSTOM" '"customMarker": "customValue"'
unset XMG_CONFIG_TEMPLATE

# 6.8 模板文件不存在时回退到内置骨架
XMG_CONFIG_TEMPLATE="$XMG_TMP/nonexistent_template.json"
C_FALLBACK="$(xmg_render_config 1 0)"
t_json_valid "回退内置骨架模板配置是合法 JSON" "$C_FALLBACK"
t_contains "回退内置骨架时包含 socks 入站" "$C_FALLBACK" '"inbound-socks"'
unset XMG_CONFIG_TEMPLATE

# 6.9 模拟无 jq 环境下纯 Bash 内建引擎全量测试
_real_command() { builtin command "$@"; }
command() {
    if [ "$1" = "-v" ] && [ "$2" = "jq" ]; then
        return 1
    fi
    _real_command "$@"
}

C_BASH_EMPTY="$(xmg_render_config 0 0)"
t_json_valid "纯 Bash 模式两方案均未启用配置是合法 JSON" "$C_BASH_EMPTY"
t_contains "纯 Bash 模式空入站正确输出 []" "$C_BASH_EMPTY" '"inbounds": []'

C_BASH_SOCKS="$(xmg_render_config 1 0)"
t_json_valid "纯 Bash 模式仅 SOCKS 配置是合法 JSON" "$C_BASH_SOCKS"
t_contains "纯 Bash 模式包含 inbound-socks" "$C_BASH_SOCKS" '"inbound-socks"'

C_BASH_VLESS="$(xmg_render_config 0 1)"
t_json_valid "纯 Bash 模式仅 VLESS 配置是合法 JSON" "$C_BASH_VLESS"
t_contains "纯 Bash 模式包含 inbound-vless/flow/encryption" "$C_BASH_VLESS" '"inbound-vless"' '"flow": "xtls-rprx-vision"' '"decryption": "server-decryption-pair"'
t_contains "纯 Bash 模式包含 rejectUnknownSni: true" "$C_BASH_VLESS" '"rejectUnknownSni": true'

xmg_state_set PROXY_SS2022_ENABLED 1
C_BASH_SS2022="$(xmg_render_config 1 1)"
t_json_valid "纯 Bash 模式三协议并行配置为合法 JSON" "$C_BASH_SS2022"
t_contains "纯 Bash 模式输出 SS2022 inbound" "$C_BASH_SS2022" '"inbound-ss2022"' '"2022-blake3-aes-128-gcm"'
_t_bash_ss_sniff="$(printf '%s' "$C_BASH_SS2022" | jq -r '.inbounds[] | select(.protocol == "shadowsocks") | [.sniffing.enabled, .sniffing.routeOnly] | @tsv')"
t_equals "纯 Bash 渲染的 SS2022 启用域名嗅探且仅用于路由" "$_t_bash_ss_sniff" $'true\ttrue'
xmg_state_set PROXY_SS2022_ENABLED 0

C_BASH_DUAL="$(xmg_render_config 1 1)"
t_json_valid "纯 Bash 模式双方案共存配置是合法 JSON" "$C_BASH_DUAL"
t_contains "纯 Bash 模式双方案包含 inbound-socks" "$C_BASH_DUAL" '"inbound-socks"'
t_contains "纯 Bash 模式双方案包含 inbound-vless" "$C_BASH_DUAL" '"inbound-vless"'
t_contains "纯 Bash 模式 Policy 包含 bufferSize: 16" "$C_BASH_DUAL" '"bufferSize": 16'
t_contains "纯 Bash 模式 Policy 包含 connIdle: 180" "$C_BASH_DUAL" '"connIdle": 180'
t_contains "纯 Bash 模式 Policy 包含 uplinkOnly: 1" "$C_BASH_DUAL" '"uplinkOnly": 1'
t_contains "纯 Bash 模式 Policy 包含 downlinkOnly: 2" "$C_BASH_DUAL" '"downlinkOnly": 2'
t_contains "纯 Bash 模式 DNS 包含 disableCache/serveStale/serveExpiredTTL" "$C_BASH_DUAL" '"disableCache": false' '"serveStale": true' '"serveExpiredTTL": 3600'

xmg_state_set PROXY_SS2022_ENABLED 1
C_SOCKOPT_BASH="$(xmg_render_config 1 1)"
t_equals "纯 Bash 渲染 inbound-vless streamSettings.sockopt 含 60/15/15000" \
    "$(printf '%s' "$C_SOCKOPT_BASH" | jq -r '.inbounds[] | select(.tag=="inbound-vless") | [.streamSettings.sockopt.tcpKeepAliveIdle, .streamSettings.sockopt.tcpKeepAliveInterval, .streamSettings.sockopt.tcpUserTimeout] | @tsv')" \
    $'60\t15\t15000'
t_equals "纯 Bash 渲染 inbound-socks 与 inbound-ss2022 均不含 streamSettings" \
    "$(printf '%s' "$C_SOCKOPT_BASH" | jq '[.inbounds[] | select(.tag=="inbound-socks" or .tag=="inbound-ss2022") | select(.streamSettings != null)] | length')" \
    "0"
t_not_contains "纯 Bash 渲染全局不得启用 tcpFastOpen" "$C_SOCKOPT_BASH" '"tcpFastOpen"'
xmg_state_set PROXY_SS2022_ENABLED 0

xmg_state_set XMG_BUFFER_SIZE 64
C_BASH_BUF64="$(xmg_render_config 1 1)"
t_contains "纯 Bash bufsz=64 时 connIdle=240" "$C_BASH_BUF64" '"connIdle": 240'
t_contains "纯 Bash bufsz=64 时 uplinkOnly=1" "$C_BASH_BUF64" '"uplinkOnly": 1'
t_contains "纯 Bash bufsz=64 时 downlinkOnly=3" "$C_BASH_BUF64" '"downlinkOnly": 3'
xmg_state_set XMG_BUFFER_SIZE 256
C_BASH_BUF256="$(xmg_render_config 1 1)"
t_contains "纯 Bash bufsz=256 时 connIdle=300" "$C_BASH_BUF256" '"connIdle": 300'
t_contains "纯 Bash bufsz=256 时 uplinkOnly=2" "$C_BASH_BUF256" '"uplinkOnly": 2'
t_contains "纯 Bash bufsz=256 时 downlinkOnly=5" "$C_BASH_BUF256" '"downlinkOnly": 5'
xmg_state_set XMG_BUFFER_SIZE 16

XMG_NET_IPV4=0
XMG_NET_IPV6=1
C_BASH_V6="$(xmg_render_config 0 1)"
t_json_valid "纯 Bash 模式纯 IPv6 配置是合法 JSON" "$C_BASH_V6"
t_contains "纯 Bash 模式纯 IPv6 出站为 UseIPv6" "$C_BASH_V6" '"domainStrategy": "UseIPv6"'
t_contains "纯 Bash 模式纯 IPv6 DNS 包含 Cloudflare IPv6 DoH" "$C_BASH_V6" '"https+local://[2606:4700:4700::1111]/dns-query"'
unset XMG_NET_IPV4 XMG_NET_IPV6

unset -f command _real_command

# ============================================================================
# 7. REALITY RAW + Vision 渲染（jq 与纯 Bash 双引擎）
# ============================================================================
xmg_state_set PROXY_REALITY_ENABLED 1
xmg_state_set PROXY_REALITY_LISTEN "0.0.0.0"
xmg_state_set PROXY_REALITY_PORT 8443
xmg_state_set PROXY_REALITY_UUID "22222222-3333-4444-5555-666666666666"
xmg_state_set PROXY_REALITY_DEST "mirrors.ocf.berkeley.edu:443"
xmg_state_set PROXY_REALITY_SNI "mirrors.ocf.berkeley.edu"
xmg_state_set PROXY_REALITY_PRIVATE_KEY "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAE="
xmg_state_set PROXY_REALITY_SHORT_ID "ab12"

C_REALITY_JQ="$(xmg_render_config 0 0)"
t_json_valid "jq 渲染 REALITY RAW+Vision 为合法 JSON" "$C_REALITY_JQ"
t_contains "jq 渲染 REALITY 包含 RAW 与 Vision" "$C_REALITY_JQ" '"network": "raw"' '"rawSettings"' '"flow": "xtls-rprx-vision"' '"tcpKeepAliveIdle": 60' '"tcpUserTimeout": 15000'
t_equals "jq 渲染 REALITY rawSettings.header.type 为 none" \
    "$(printf '%s' "$C_REALITY_JQ" | jq -r '.inbounds[] | select(.tag=="inbound-reality") | .streamSettings.rawSettings.header.type')" \
    "none"
t_not_contains "jq 渲染 REALITY 不含 tcpSettings 或旧 xhttpSettings 或 tcpFastOpen" "$C_REALITY_JQ" '"tcpSettings"' '"xhttpSettings"' '"tcpFastOpen"'

_real_command() { builtin command "$@"; }
command() {
    if [ "$1" = "-v" ] && [ "$2" = "jq" ]; then
        return 1
    fi
    _real_command "$@"
}
C_REALITY_BASH="$(xmg_render_config 0 0)"
unset -f command _real_command
t_json_valid "纯 Bash 渲染 REALITY RAW+Vision 为合法 JSON" "$C_REALITY_BASH"
t_contains "纯 Bash 渲染 REALITY 包含 RAW 与 Vision" "$C_REALITY_BASH" '"network": "raw"' '"rawSettings"' '"flow": "xtls-rprx-vision"' '"tcpKeepAliveIdle": 60' '"tcpUserTimeout": 15000'
t_equals "纯 Bash 渲染 REALITY rawSettings.header.type 为 none" \
    "$(printf '%s' "$C_REALITY_BASH" | jq -r '.inbounds[] | select(.tag=="inbound-reality") | .streamSettings.rawSettings.header.type')" \
    "none"
t_not_contains "纯 Bash 渲染 REALITY 不含 tcpSettings 或旧 xhttpSettings 或 tcpFastOpen" "$C_REALITY_BASH" '"tcpSettings"' '"xhttpSettings"' '"tcpFastOpen"'
xmg_state_set PROXY_REALITY_ENABLED 0

# ============================================================================
# 8. Review Focus #1 & #3: happyEyeballs 协议栈约束 + XMG_BUFFER_AUTO/TEST_MODE（双引擎）
# ============================================================================
# 8.1 dual (XMG_NET_IPV4=1 XMG_NET_IPV6=1): 有 IPv4 时优先 IPv4 (UseIPv4v6)
XMG_NET_IPV4=1
XMG_NET_IPV6=1
xmg_state_set XMG_BUFFER_SIZE 16
C_DUAL_16_JQ="$(xmg_render_config 1 1)"
t_equals "jq dual+16 direct sockopt 优先 IPv4 (UseIPv4v6)" \
    "$(printf '%s' "$C_DUAL_16_JQ" | jq -r '.outbounds[] | select(.tag=="direct") | .streamSettings.sockopt | [.domainStrategy, .tcpKeepAliveIdle, .tcpUserTimeout] | @tsv')" \
    $'UseIPv4v6\t45\t10000'
t_not_contains "jq dual UseIPv4v6 不注入冗余 happyEyeballs" "$C_DUAL_16_JQ" '"happyEyeballs"'
xmg_state_set XMG_BUFFER_SIZE 64
C_DUAL_64_JQ="$(xmg_render_config 1 1)"
t_equals "jq dual+64 policy.levels.0.bufferSize 为 64" \
    "$(printf '%s' "$C_DUAL_64_JQ" | jq -r '.policy.levels["0"].bufferSize')" \
    "64"

_real_command() { builtin command "$@"; }
command() {
    if [ "$1" = "-v" ] && [ "$2" = "jq" ]; then
        return 1
    fi
    _real_command "$@"
}
xmg_state_set XMG_BUFFER_SIZE 16
C_DUAL_16_BASH="$(xmg_render_config 1 1)"
t_equals "纯 Bash dual+16 direct sockopt 优先 IPv4 (UseIPv4v6)" \
    "$(printf '%s' "$C_DUAL_16_BASH" | builtin command jq -r '.outbounds[] | select(.tag=="direct") | .streamSettings.sockopt | [.domainStrategy, .tcpKeepAliveIdle, .tcpUserTimeout] | @tsv')" \
    $'UseIPv4v6\t45\t10000'
t_not_contains "纯 Bash dual UseIPv4v6 不注入冗余 happyEyeballs" "$C_DUAL_16_BASH" '"happyEyeballs"'
xmg_state_set XMG_BUFFER_SIZE 64
C_DUAL_64_BASH="$(xmg_render_config 1 1)"
t_equals "纯 Bash dual+64 policy.levels.0.bufferSize 为 64" \
    "$(printf '%s' "$C_DUAL_64_BASH" | builtin command jq -r '.policy.levels["0"].bufferSize')" \
    "64"
unset -f command _real_command
xmg_state_set XMG_BUFFER_SIZE 16

# 8.2 ipv4_only (XMG_NET_IPV4=1 XMG_NET_IPV6=0): direct 不含 happyEyeballs
XMG_NET_IPV4=1
XMG_NET_IPV6=0
C_V4_JQ="$(xmg_render_config 1 1)"
t_not_contains "jq ipv4_only direct 不含 happyEyeballs" "$C_V4_JQ" '"happyEyeballs"'
_real_command() { builtin command "$@"; }
command() {
    if [ "$1" = "-v" ] && [ "$2" = "jq" ]; then
        return 1
    fi
    _real_command "$@"
}
C_V4_BASH="$(xmg_render_config 1 1)"
unset -f command _real_command
t_not_contains "纯 Bash ipv4_only direct 不含 happyEyeballs" "$C_V4_BASH" '"happyEyeballs"'

# 8.3 ipv6_only + WARP global: direct.domainStrategy 保持 UseIPv6 且严禁出现 happyEyeballs；dns.queryStrategy 放开为 UseIP
XMG_NET_IPV4=0
XMG_NET_IPV6=1
xmg_state_set WARP_ENABLED 1
xmg_state_set WARP_STACK dual
xmg_state_set WARP_ENDPOINT "162.159.192.1:2408"
xmg_state_set WARP_PRIVATE_KEY "test_private_key_abc="
xmg_state_set WARP_PUBLIC_KEY "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="
xmg_state_set WARP_IPV4 "172.16.0.2"
xmg_state_set WARP_IPV6 "2606:4700:110:8f6a::"
xmg_state_set WARP_RESERVED "[230, 19, 10]"

C_V6_WARP_JQ="$(xmg_render_config 0 1)"
t_equals "jq ipv6_only+WARP global direct.domainStrategy 保持 UseIPv6" \
    "$(printf '%s' "$C_V6_WARP_JQ" | jq -r '.outbounds[] | select(.tag=="direct") | .streamSettings.sockopt.domainStrategy')" \
    "UseIPv6"
t_equals "jq ipv6_only+WARP global dns.queryStrategy 为 UseIP" \
    "$(printf '%s' "$C_V6_WARP_JQ" | jq -r '.dns.queryStrategy')" \
    "UseIP"
t_not_contains "jq ipv6_only+WARP global 严禁注入 happyEyeballs" "$C_V6_WARP_JQ" '"happyEyeballs"'

_real_command() { builtin command "$@"; }
command() {
    if [ "$1" = "-v" ] && [ "$2" = "jq" ]; then
        return 1
    fi
    _real_command "$@"
}
C_V6_WARP_BASH="$(xmg_render_config 0 1)"
unset -f command _real_command
t_equals "纯 Bash ipv6_only+WARP global direct.domainStrategy 保持 UseIPv6" \
    "$(printf '%s' "$C_V6_WARP_BASH" | jq -r '.outbounds[] | select(.tag=="direct") | .streamSettings.sockopt.domainStrategy')" \
    "UseIPv6"
t_equals "纯 Bash ipv6_only+WARP global dns.queryStrategy 为 UseIP" \
    "$(printf '%s' "$C_V6_WARP_BASH" | jq -r '.dns.queryStrategy')" \
    "UseIP"
t_not_contains "纯 Bash ipv6_only+WARP global 严禁注入 happyEyeballs" "$C_V6_WARP_BASH" '"happyEyeballs"'

xmg_state_set WARP_ENABLED 0
unset XMG_NET_IPV4 XMG_NET_IPV6

# 8.4 detect.sh 已加载且 MOCK_MEM_TOTAL_KB=4194304 (high) 时，XMG_BUFFER_AUTO=0 / XMG_TEST_MODE=1 不得漂移，AUTO=1 & TEST_MODE=0 跟随 high 档
_t_run_detect_policy() {
    local engine="$1" auto="$2" tmode="$3" bufsz="$4"
    bash -c '
        set -euo pipefail
        _sub_tmp="$(mktemp -d)"
        trap "rm -rf \"$_sub_tmp\"" EXIT
        export XMG_ETC_DIR="$_sub_tmp/etc" XMG_XRAY_STATE_DIR="$_sub_tmp/etc/xray" XMG_STATE_FILE="$_sub_tmp/etc/xray/state.env" XMG_LOG_DIR="$_sub_tmp/log"
        export MOCK_MEM_TOTAL_KB=4194304 XMG_NET_IPV4=1 XMG_NET_IPV6=1 XMG_TEST_MODE="$3"
        source "$1/lib/detect.sh"
        source "$1/lib/state.sh"
        source "$1/lib/render.sh"
        xmg_state_init >/dev/null
        xmg_state_set XMG_BUFFER_AUTO "$2"
        xmg_state_set XMG_BUFFER_SIZE "$4"
        if [ "$5" = "bash" ]; then
            _real_cmd() { builtin command "$@"; }
            command() { [ "$1" = "-v" ] && [ "$2" = "jq" ] && return 1; _real_cmd "$@"; }
        fi
        cfg="$(xmg_render_config 0 0)"
        printf "%s" "$cfg" | builtin command jq -r "[.policy.levels.\"0\".connIdle, .policy.levels.\"0\".uplinkOnly, .policy.levels.\"0\".downlinkOnly, (.outbounds[] | select(.tag==\"direct\") | .streamSettings.sockopt.domainStrategy)] | @tsv"
    ' _ "$TESTS_DIR/.." "$auto" "$tmode" "$bufsz" "$engine"
}
t_equals "jq detect+4GB 下 XMG_BUFFER_AUTO=0 保持 180/1/2/UseIPv4v6" "$(_t_run_detect_policy jq 0 0 16)" $'180\t1\t2\tUseIPv4v6'
t_equals "Bash detect+4GB 下 XMG_BUFFER_AUTO=0 保持 180/1/2/UseIPv4v6" "$(_t_run_detect_policy bash 0 0 16)" $'180\t1\t2\tUseIPv4v6'
t_equals "jq detect+4GB 下 XMG_TEST_MODE=1 保持 180/1/2/UseIPv4v6" "$(_t_run_detect_policy jq 1 1 16)" $'180\t1\t2\tUseIPv4v6'
t_equals "Bash detect+4GB 下 XMG_TEST_MODE=1 保持 180/1/2/UseIPv4v6" "$(_t_run_detect_policy bash 1 1 16)" $'180\t1\t2\tUseIPv4v6'
t_equals "jq detect+4GB 下 AUTO=1&TEST_MODE=0 使用 300/2/5/UseIPv4v6" "$(_t_run_detect_policy jq 1 0 256)" $'300\t2\t5\tUseIPv4v6'
t_equals "Bash detect+4GB 下 AUTO=1&TEST_MODE=0 使用 300/2/5/UseIPv4v6" "$(_t_run_detect_policy bash 1 0 256)" $'300\t2\t5\tUseIPv4v6'
unset -f _t_run_detect_policy

# ============================================================================
# 负例：证明 JSON 检查器真的会响（否则「合法 JSON」断言在检查器恒 0 时也会全绿）
# ============================================================================
_json_rc=0
_json_check '{"a":1,}' || _json_rc=$?
t_equals "负例：尾逗号应被判非法" "$_json_rc" "1"

# ============================================================================
# 恢复环境 + 清理
# ============================================================================

# 6.8 Task 2 回归：黑洞出站迁移为 freedom + blocking firewall 与模板缺失回退
t_contains "默认渲染结果包含 blocked 拦截出站" "$C1" '"tag": "blocked"'
t_not_contains "默认渲染结果不再输出已弃用的 blackhole 协议" "$C1" '"protocol": "blackhole"'
t_not_contains "默认渲染结果不再输出已弃用的 finalRules" "$C1" '"finalRules"'
if command -v jq >/dev/null 2>&1; then
    t_equals "默认渲染结果 blocked 协议为 freedom" \
        "$(printf '%s' "$C1" | jq -r '.outbounds[] | select(.tag=="blocked") | .protocol')" \
        "freedom"
    t_equals "默认渲染结果 blocked 使用无延迟静默阻断 firewall 规则" \
        "$(printf '%s' "$C1" | jq -c '.outbounds[] | select(.tag=="blocked") | .settings.firewall')" \
        '[{"action":"block","delay":0,"logLevel":"none"}]'
fi

C_FALLBACK_TEST="$(XMG_CONFIG_TEMPLATE="/nonexistent/missing_template.json" xmg_render_config 0 0)"
t_json_valid "模板文件缺失时回退默认骨架生成合法 JSON" "$C_FALLBACK_TEST"
t_contains "回退骨架生成的配置包含 direct 出站" "$C_FALLBACK_TEST" '"tag": "direct"'
t_contains "回退骨架生成的配置包含 blocked 出站" "$C_FALLBACK_TEST" '"tag": "blocked"'
t_not_contains "回退骨架不再输出已弃用的 blackhole 协议" "$C_FALLBACK_TEST" '"protocol": "blackhole"'
t_not_contains "回退骨架不再输出已弃用的 finalRules" "$C_FALLBACK_TEST" '"finalRules"'
if command -v jq >/dev/null 2>&1; then
    t_equals "回退骨架 blocked 使用无延迟静默阻断 firewall 规则" \
        "$(printf '%s' "$C_FALLBACK_TEST" | jq -c '.outbounds[] | select(.tag=="blocked") | .settings.firewall')" \
        '[{"action":"block","delay":0,"logLevel":"none"}]'
    t_equals "纯 Bash 回退引擎 direct 与 blocked 出站同样迁移至 firewall" \
        "$(printf '%s' "$(XMG_TEST_MODE=1 XMG_SSH_PORT=22 _xmg_render_config_bash 0 0 "" 16 false "" 1080 "" "" false "" 443 "" "" "/" auto "" "" 0 "" "" "" "" "" "" "[0,0,0]")" | jq -c '[.outbounds[] | {tag, protocol, firewall: .settings.firewall}]' 2>/dev/null || true)" \
        '[{"tag":"direct","protocol":"freedom","firewall":[{"action":"allow","network":"tcp","port":"22"},{"action":"allow"}]},{"tag":"blocked","protocol":"freedom","firewall":[{"action":"block","delay":0,"logLevel":"none"}]}]'
fi

eval "XMG_ETC_DIR=\"\$_TC_SAVED_ETC\""
eval "XMG_XRAY_STATE_DIR=\"\$_TC_SAVED_STATE_DIR\""
eval "XMG_STATE_FILE=\"\$_TC_SAVED_STATE_FILE\""
eval "XMG_LOG_DIR=\"\$_TC_SAVED_LOG_DIR\""
eval "XMG_XRAY_LOG_DIR=\"\$_TC_SAVED_XRAY_LOG_DIR\""
eval "XMG_NET_IPV4=\"\$_TC_SAVED_NET_IPV4\""
eval "XMG_NET_IPV6=\"\$_TC_SAVED_NET_IPV6\""
[ -n "$_TC_HAS_ETC" ] || unset XMG_ETC_DIR
[ -n "$_TC_HAS_STATE_DIR" ] || unset XMG_XRAY_STATE_DIR
[ -n "$_TC_HAS_STATE_FILE" ] || unset XMG_STATE_FILE
[ -n "$_TC_HAS_LOG_DIR" ] || unset XMG_LOG_DIR
[ -n "$_TC_HAS_XRAY_LOG_DIR" ] || unset XMG_XRAY_LOG_DIR
[ -n "$_TC_HAS_NET_IPV4" ] || unset XMG_NET_IPV4
[ -n "$_TC_HAS_NET_IPV6" ] || unset XMG_NET_IPV6
unset _TC_SAVED_ETC _TC_SAVED_STATE_DIR _TC_SAVED_STATE_FILE
unset _TC_SAVED_LOG_DIR _TC_SAVED_XRAY_LOG_DIR
unset _TC_SAVED_NET_IPV4 _TC_SAVED_NET_IPV6
unset _TC_HAS_ETC _TC_HAS_STATE_DIR _TC_HAS_STATE_FILE
unset _TC_HAS_LOG_DIR _TC_HAS_XRAY_LOG_DIR
unset _TC_HAS_NET_IPV4 _TC_HAS_NET_IPV6
unset _t_c3_inbound_tags _t_c3_ports _t_c3_ss _json_rc _json_err
XMG_STATE=()
rm -rf "$XMG_TMP"
unset XMG_TMP CERT KEY C1 C2 C3 C_IPV6
