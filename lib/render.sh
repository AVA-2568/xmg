#!/usr/bin/env bash
# shellcheck shell=bash
# coding: utf-8
#
# render.sh - Xray 配置渲染器（纯 Bash 内建引擎 + jq 模板注入双模）
#
# 说明：
#   - xmg_render_config 支持纯 Bash 零依赖内建渲染引擎与基于 jq 的模板注入引擎。
#   - 在缺少 jq 的环境（目标机 0.5C/215MB、Alpine/BusyBox、极简系统）下，
#     自动使用纯 Bash 引擎直接生成 100% 合法、符合 Xray 官方规范的 config.json。
#   - 查找模板路径优先级：
#     1. $XMG_CONFIG_TEMPLATE
#     2. $XMG_ETC_DIR/xray/config.template.json
#     3. $XMG_HOME/etc/xray/config.template.json
#     4. $SCRIPT_DIR/../templates/config.template.json 或 $SCRIPT_DIR/templates/config.template.json
#     5. 回退至内置骨架模板 / 纯 Bash 引擎
#   - 外部依赖：零强制依赖（有 jq 时支持外部模板自定义注入，无 jq 时纯 Bash 自包含）。

#===== 安全加载 =====
if [ "${XMG_RENDER_SH_LOADED:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi
XMG_RENDER_SH_LOADED=1

if [ -z "${BASH_VERSION:-}" ]; then
    echo "render.sh: requires bash" >&2
    return 1 2>/dev/null || exit 1
fi

# ===== JSON 转义接口 =====
_xmg_json_escape_into() {
    local __vname="$1" s="$2"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\b'/\\b}"
    s="${s//$'\f'/\\f}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    s="${s//$'\x01'/\\u0001}"
    s="${s//$'\x02'/\\u0002}"
    s="${s//$'\x03'/\\u0003}"
    s="${s//$'\x04'/\\u0004}"
    s="${s//$'\x05'/\\u0005}"
    s="${s//$'\x06'/\\u0006}"
    s="${s//$'\x07'/\\u0007}"
    s="${s//$'\x0b'/\\u000b}"
    s="${s//$'\x0e'/\\u000e}"
    s="${s//$'\x0f'/\\u000f}"
    s="${s//$'\x10'/\\u0010}"
    s="${s//$'\x11'/\\u0011}"
    s="${s//$'\x12'/\\u0012}"
    s="${s//$'\x13'/\\u0013}"
    s="${s//$'\x14'/\\u0014}"
    s="${s//$'\x15'/\\u0015}"
    s="${s//$'\x16'/\\u0016}"
    s="${s//$'\x17'/\\u0017}"
    s="${s//$'\x18'/\\u0018}"
    s="${s//$'\x19'/\\u0019}"
    s="${s//$'\x1a'/\\u001a}"
    s="${s//$'\x1b'/\\u001b}"
    s="${s//$'\x1c'/\\u001c}"
    s="${s//$'\x1d'/\\u001d}"
    s="${s//$'\x1e'/\\u001e}"
    s="${s//$'\x1f'/\\u001f}"
    printf -v "$__vname" '%s' "$s"
}
xmg_json_escape() {
    local out=""
    _xmg_json_escape_into out "${1-}"
    printf '%s' "$out"
}

# ===== 内置骨架模板 =====
_XMG_DEFAULT_CONFIG_TEMPLATE='{
  "log": {
    "access": "none",
    "error": "/opt/xmg/log/xray/error.log",
    "loglevel": "warning"
  },
  "dns": {
    "servers": [
      "https+local://1.1.1.1/dns-query",
      "https+local://8.8.8.8/dns-query",
      "localhost"
    ],
    "queryStrategy": "UseIP",
    "disableCache": false,
    "serveStale": true,
    "serveExpiredTTL": 3600
  },
  "policy": {
    "levels": {
      "0": {
        "connIdle": 300,
        "uplinkOnly": 2,
        "downlinkOnly": 5,
        "bufferSize": 16
      }
    }
  },
  "inbounds": [],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct",
      "settings": {
        "firewall": [
          {
            "action": "allow",
            "network": "tcp",
            "port": "22"
          },
          {
            "action": "allow"
          }
        ]
      },
      "streamSettings": {
        "sockopt": {
          "domainStrategy": "UseIP",
          "tcpKeepAliveIdle": 45,
          "tcpKeepAliveInterval": 15,
          "tcpUserTimeout": 10000,
          "happyEyeballs": {
            "tryDelayMs": 250,
            "prioritizeIPv6": false,
            "interleave": 1,
            "maxConcurrentTry": 2
          }
        }
      }
    },
    {
      "protocol": "freedom",
      "tag": "blocked",
      "settings": {
        "firewall": [
          {
            "action": "block",
            "delay": 0,
            "logLevel": "none"
          }
        ]
      }
    }
  ]
}'

# ===== 模板查找 =====
_xmg_find_config_template() {
    if [ -n "${XMG_CONFIG_TEMPLATE:-}" ] && [ -f "$XMG_CONFIG_TEMPLATE" ]; then
        printf '%s\n' "$XMG_CONFIG_TEMPLATE"
        return 0
    fi
    if [ -n "${XMG_ETC_DIR:-}" ] && [ -f "$XMG_ETC_DIR/xray/config.template.json" ]; then
        printf '%s\n' "$XMG_ETC_DIR/xray/config.template.json"
        return 0
    fi
    if [ -n "${XMG_HOME:-}" ] && [ -f "$XMG_HOME/etc/xray/config.template.json" ]; then
        printf '%s\n' "$XMG_HOME/etc/xray/config.template.json"
        return 0
    fi
    local sdir
    sdir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    if [ -f "$sdir/../templates/config.template.json" ]; then
        printf '%s\n' "$sdir/../templates/config.template.json"
        return 0
    fi
    if [ -f "$sdir/templates/config.template.json" ]; then
        printf '%s\n' "$sdir/templates/config.template.json"
        return 0
    fi
    return 1
}

# ===== 内部辅助读取 state 值 =====
_xmg_render_get_val() {
    local key="$1" def="${2:-}" val=""
    if declare -F xmg_state_get >/dev/null 2>&1; then
        val="$(xmg_state_get "$key")"
    elif [ -n "${XMG_STATE[$key]+x}" ]; then
        val="${XMG_STATE[$key]}"
    else
        val="${!key:-}"
    fi
    if [ -n "$val" ]; then
        printf '%s' "$val"
    else
        printf '%s' "$def"
    fi
}

# 数值归一：前导零在 JSON 里非法（RFC 8259 禁止 00443），且 bash 会按八进制解析。
# state 侧允许带填充写法，渲染侧必须先归一，否则纯 Bash 路径产出的配置无法被内核解析。
_xmg_render_norm_int() {
    local val="${1:-}" def="${2:-0}" min="${3:-1}" max="${4:-65535}"

    case "$val" in
        ''|*[!0-9]*) printf '%s' "$def"; return 0 ;;
    esac

    # 先剥前导零再判长度：$((10#...)) 在超长数字上会回绕，
    # 18446744073709552059 会变成 443 从而绕过区间检查
    while [ "${#val}" -gt 1 ] && [ "${val#0}" != "$val" ]; do
        val="${val#0}"
    done
    if [ "${#val}" -gt 10 ]; then
        printf '%s' "$def"
        return 0
    fi

    val="$((10#$val))"
    if [ "$val" -lt "$min" ] || [ "$val" -gt "$max" ]; then
        printf '%s' "$def"
        return 0
    fi
    printf '%s' "$val"
}

# 严格规范化 WireGuard reserved，拒绝把任意文本拼入 --argjson/纯 Bash JSON.
_xmg_render_normalize_reserved() {
    local raw="${1:-}" a="" b="" c="" extra=""
    raw="${raw#[}"; raw="${raw%]}"
    raw="${raw//$'\t'/}"; raw="${raw//$'\n'/}"; raw="${raw//$'\r'/}"; raw="${raw// /}"
    IFS=',' read -r a b c extra <<< "$raw"
    if [[ "$a" =~ ^[0-9]+$ ]] && [[ "$b" =~ ^[0-9]+$ ]] && [[ "$c" =~ ^[0-9]+$ ]] && [ -z "$extra" ] &&
       [ "$a" -le 255 ] && [ "$b" -le 255 ] && [ "$c" -le 255 ]; then
        printf '[%d, %d, %d]' "$((10#$a))" "$((10#$b))" "$((10#$c))"
    else
        printf '[0, 0, 0]'
    fi
}

# ===== DNS 服务器列表（按宿主机可用协议族下发）=====
#   双栈 / 探测失败（未知） -> IPv4 主 + IPv6 备，v4 被阻断时仍有退路
#   纯 IPv6                -> 仅 IPv6
#   纯 IPv4                -> 仅 IPv4
# 注意：https+local:// 属于 DOHL 本地模式，按 Xray 官方文档不进入路由系统，
#       即 DNS 查询永远走直连，不会经过 WARP 隧道。
_xmg_render_dns_servers_json() {
    local v4_ok=0 v6_ok=0 out="" sep=""
    local nat64="${XMG_NET_NAT64:-0}" warp_enabled="0"
    if declare -p XMG_STATE >/dev/null 2>&1; then
        warp_enabled="${XMG_STATE[WARP_ENABLED]:-0}"
    else
        warp_enabled="$(_xmg_render_get_val WARP_ENABLED 0)"
    fi
    [ "${XMG_NET_IPV4:-}" = "1" ] && v4_ok=1
    [ "${XMG_NET_IPV6:-}" = "1" ] && v6_ok=1
    if [ "$v4_ok" -eq 0 ] && [ "$v6_ok" -eq 0 ]; then v4_ok=1; v6_ok=1; fi
    # 纯 IPv6 + NAT64 优先本机解析器，让 DNS64 合成 64:ff9b::/96。
    if [ "$v4_ok" -eq 0 ] && [ "$v6_ok" -eq 1 ] && [ "$nat64" = "1" ] && [ "$warp_enabled" != "1" ]; then
        out='"localhost"'; sep=', '
    fi
    if [ "$v4_ok" -eq 1 ]; then
        out="${out}${sep}\"https+local://1.1.1.1/dns-query\", \"https+local://8.8.8.8/dns-query\""; sep=', '
    fi
    if [ "$v6_ok" -eq 1 ]; then
        out="${out}${sep}\"https+local://[2606:4700:4700::1111]/dns-query\", \"https+local://[2001:4860:4860::8888]/dns-query\""; sep=', '
    fi
    if [[ ",${out}," != *',"localhost",'* ]]; then out="${out}${sep}\"localhost\""; fi
    printf '[%s]' "$out"
}

# ===== WARP 隧道能力画像（单栈 / 双栈矩阵）=====
# 官方 WireGuard 出站约束（xtls.github.io/config/outbounds/wireguard.html）：
#   1. 隧道内目标地址必须是 IP，域名要靠 remoteDNS 解析，且该 DNS 走隧道内部；
#   2. allowedIPs 决定哪些目标交给该 peer，必须与 address 实际拥有的协议族一致 ——
#      隧道没有 IPv6 地址却声明 ::/0，AAA A 目标会被塞进无源地址的隧道，直接超时；
#   3. targetStrategy 在 OutboundObject 顶层，默认 AsIs（不本地解析），
#      等于把域名解析全压在隧道内 DNS 上，隧道一抖全站皆挂。
# 参数：$1=隧道 IPv4（可空）$2=隧道 IPv6（可空）$3=主机是否纯 IPv6(1/0)
# 输出：<allowedIPs 元素>|<remoteDNS 元素>|<targetStrategy>，元素不含外层方括号，
#       由调用方包 [] —— 这里再包一层会生成 [[...]]，内核直接拒绝启动。
#       隧道无任何地址时返回 1
# 当 state.env 中 WARP_ENABLED=1 但 WARP_PRIVATE_KEY 缺失时，尝试从 account.json 回补私钥
_xmg_render_recover_warp_privkey() {
    local acc_f="${XMG_WARP_ACCOUNT_FILE:-${XMG_HOME:-/opt/xmg}/warp/account.json}"
    [ -r "$acc_f" ] || return 1
    local pk=""
    if command -v jq >/dev/null 2>&1; then
        pk="$(jq -r '.private_key // .privateKey // empty' "$acc_f" 2>/dev/null || true)"
    else
        local _al=""
        while IFS= read -r _al; do
            if [[ "$_al" =~ \"private_?[Kk]ey\"[[:space:]]*:[[:space:]]*\"([^\"]+)\" ]]; then
                pk="${BASH_REMATCH[1]}"
                break
            fi
        done < <(cat "$acc_f"; printf '\n')
    fi
    [ -n "$pk" ] || return 1
    printf '%s\n' "$pk"
    return 0
}

# 按 WARP_STACK (ipv4|ipv6|dual) 过滤隧道可用地址族。
# 输出: <effective_v4>|<effective_v6>
_xmg_warp_effective_addrs() {
    local stack="${1:-dual}" raw_v4="${2:-}" raw_v6="${3:-}"
    case "$stack" in
        ipv4|v4|4) printf '%s|' "$raw_v4" ;;
        ipv6|v6|6) printf '|%s' "$raw_v6" ;;
        *)         printf '%s|%s' "$raw_v4" "$raw_v6" ;;
    esac
}

_xmg_warp_tunnel_profile() {
    local tun_v4="${1:-}" tun_v6="${2:-}" host_v6_only="${3:-0}"
    local allowed="" dns="" strat=""

    [ -n "$tun_v4" ] && allowed='"0.0.0.0/0"'
    [ -n "$tun_v4" ] && dns='"1.1.1.1", "8.8.8.8"'

    if [ -n "$tun_v6" ]; then
        if [ -n "$allowed" ]; then
            allowed="$allowed, \"::/0\""
        else
            allowed='"::/0"'
        fi
    fi

    # 没有任何地址的隧道不具备承载能力，调用方应直接不渲染 warp-out
    [ -n "$allowed" ] || return 1

    # 隧道无 IPv4 时 remoteDNS 只能用 IPv6（裸地址，官方示例不带方括号）
    [ -n "$dns" ] || dns='"2606:4700:4700::1111", "2001:4860:4860::8888"'

    if [ -z "$tun_v4" ]; then
        # 隧道只有 IPv6，目标只能解到 IPv6
        strat="UseIPv6"
    elif [ -z "$tun_v6" ]; then
        # 隧道只有 IPv4：必须锁死 v4，否则解出 AAAA 后 allowedIPs 里没有 ::/0，找不到 peer
        strat="UseIPv4"
    elif [ "$host_v6_only" = "1" ]; then
        # 纯 IPv6 主机靠隧道补 IPv4 出口，强制 v4 才能拿到 WARP 的收益
        strat="UseIPv4"
    else
        # 双栈主机 + 双栈隧道：有 IPv4 时严格优先 IPv4，无 A 记录时回退 IPv6
        strat="UseIPv4v6"
    fi

    printf '%s|%s|%s' "$allowed" "$dns" "$strat"
}

# ===== Xray 服务端 GEO 分流与防断连规则（与 WARP 完全正交） =====
xmg_xray_geo_dir() {
    printf '%s' "${XMG_XRAY_ASSET_DIR:-${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}}"
}

_xmg_xray_geo_file_ok() {
    local f="${1:-}" min_bytes="${2:-0}" sz=0
    [ "${XMG_XRAY_GEO_DISABLE:-0}" = "1" ] && return 1
    [ -n "$f" ] && [ -r "$f" ] && [ -s "$f" ] || return 1
    sz="$(wc -c < "$f" 2>/dev/null || true)"
    sz="${sz//[[:space:]]/}"
    [[ "$sz" =~ ^[0-9]+$ ]] || return 1
    [ "$sz" -ge "$min_bytes" ] || return 1
    return 0
}

_xmg_xray_geo_has_geosite() {
    local f="${XMG_XRAY_GEOSITE_FILE:-$(xmg_xray_geo_dir)/geosite.dat}"
    local min_b="${XMG_XRAY_GEOSITE_MIN_BYTES:-65536}"
    _xmg_xray_geo_file_ok "$f" "$min_b"
}

_xmg_xray_geo_has_geoip() {
    local f="${XMG_XRAY_GEOIP_FILE:-$(xmg_xray_geo_dir)/geoip.dat}"
    local min_b="${XMG_XRAY_GEOIP_MIN_BYTES:-32768}"
    _xmg_xray_geo_file_ok "$f" "$min_b"
}

_xmg_render_ssh_conf_port_in() {
    local file="$1" depth="${2:-0}" line="" k="" val="" rest="" pat="" f=""
    [ "$depth" -le 8 ] || return 1
    [ -r "$file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        case "$line" in
            ''|'#'*) continue ;;
        esac
        read -r k val rest <<< "$line"
        case "${k,,}" in
            match)
                # sshd 主段后的 Match 块仅覆盖特定条件，不作为全局监听端口
                break
                ;;
            include)
                pat="$val"
                case "$pat" in
                    '') continue ;;
                    /*|[A-Za-z]:[\\/]*) ;;
                    *) pat="/etc/ssh/$pat" ;;
                esac
                # shellcheck disable=SC2086
                for f in $pat; do
                    [ -r "$f" ] || continue
                    val="$(_xmg_render_ssh_conf_port_in "$f" $((depth + 1)) 2>/dev/null || true)"
                    [ -n "$val" ] && { printf '%s' "$val"; return 0; }
                done
                ;;
            port)
                if [[ "$val" =~ ^[0-9]+$ ]] && [ "$val" -ge 1 ] && [ "$val" -le 65535 ]; then
                    printf '%s' "$val"
                    return 0
                fi
                ;;
        esac
    done < "$file"
    return 1
}

_xmg_render_self_ssh_port() {
    local p=""
    if [ -n "${XMG_SSH_PORT:-}" ]; then
        p="$XMG_SSH_PORT"
    elif declare -F xmg_ssh_get_port >/dev/null 2>&1; then
        p="$(xmg_ssh_get_port 2>/dev/null || printf '')"
    fi
    # 当 ssh.sh 未加载时（如直接调用 xmg proxy apply / warp enable / xray geo），
    # 直接探测生效 SSH 端口，防止非 22 自定义端口 VPS 的自连 SSH 保护规则失效。
    if [ -z "$p" ] && { [ "${XMG_TEST_MODE:-0}" != "1" ] || [ -n "${XMG_SSH_CONFIG:-}" ]; }; then
        if [ "${XMG_TEST_MODE:-0}" != "1" ] && command -v sshd >/dev/null 2>&1; then
            p="$(sshd -T 2>/dev/null | awk 'tolower($1)=="port"{print $2; exit}' || true)"
        fi
        if [ -z "$p" ]; then
            local _ssh_cfg="${XMG_SSH_CONFIG:-/etc/ssh/sshd_config}"
            p="$(_xmg_render_ssh_conf_port_in "$_ssh_cfg" 0 2>/dev/null || true)"
        fi
    fi
    [[ "$p" =~ ^[0-9]+$ ]] && [ "$p" -ge 1 ] && [ "$p" -le 65535 ] || p="22"
    printf '%s' "$p"
}

_xmg_render_is_ipv4_literal() {
    local ip="${1:-}" o=""
    [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    local -a octs=()
    IFS='.' read -r -a octs <<< "$ip"
    for o in "${octs[@]}"; do
        [ "$((10#$o))" -le 255 ] 2>/dev/null || return 1
    done
    return 0
}

_xmg_render_is_ipv6_literal() {
    local ip="${1:-}"
    ip="${ip#[}"; ip="${ip%]}"
    [[ "$ip" == *:* ]] || return 1
    [[ "$ip" =~ ^[0-9A-Fa-f:]+$ ]] || return 1
    return 0
}

_xmg_render_norm_host_cidr() {
    local raw="${1:-}"
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    raw="${raw#[}"; raw="${raw%]}"
    [ -n "$raw" ] || return 1
    if [[ "$raw" == */* ]]; then
        local _addr="${raw%/*}" _plen="${raw#*/}"
        [[ "$_plen" =~ ^[0-9]+$ ]] || return 1
        if _xmg_render_is_ipv4_literal "$_addr" && [ "$((10#$_plen))" -le 32 ]; then
            printf '%s/%d' "$_addr" "$((10#$_plen))"
            return 0
        fi
        if _xmg_render_is_ipv6_literal "$_addr" && [ "$((10#$_plen))" -le 128 ]; then
            printf '%s/%d' "$_addr" "$((10#$_plen))"
            return 0
        fi
        return 1
    fi
    if _xmg_render_is_ipv4_literal "$raw"; then
        printf '%s/32' "$raw"
        return 0
    fi
    if _xmg_render_is_ipv6_literal "$raw"; then
        printf '%s/128' "$raw"
        return 0
    fi
    return 1
}

# 收集代理机自身的 IP（供自连 SSH 直连规则使用，避免经代理 SSH 连本机时被 WARP 或 geoip:private/cn 阻断）
_xmg_render_self_ips() {
    local -A seen=()
    local -a out=()
    local item="" cidr=""

    _add_ip() {
        local c=""
        c="$(_xmg_render_norm_host_cidr "$1")" || return 0
        # 跳过 link-local / 云元数据地址，避免放开 SSRF 风险
        case "${c,,}" in
            169.254.*|fe80:*|0.0.0.0/*|::/*) return 0 ;;
        esac
        if [ -z "${seen[$c]+set}" ]; then
            seen["$c"]=1
            out+=("$c")
        fi
    }

    if [ "${XMG_TEST_MODE:-0}" = "1" ] && [ -n "${XMG_MOCK_SELF_IPS+set}" ]; then
        local _mraw="${XMG_MOCK_SELF_IPS//,/ }"
        for item in $_mraw; do
            _add_ip "$item"
        done
    else
        local pub_h=""
        pub_h="$(_xmg_render_get_val PROXY_PUBLIC_HOST "")"
        [ -n "$pub_h" ] && _add_ip "$pub_h"

        if [ "${XMG_TEST_MODE:-0}" != "1" ] && command -v ip >/dev/null 2>&1; then
            local _line="" _addr=""
            while IFS= read -r _line; do
                if [[ "$_line" =~ inet6?[[:space:]]+([0-9A-Fa-f:.]+)/[0-9]+ ]]; then
                    _addr="${BASH_REMATCH[1]}"
                    _add_ip "$_addr"
                fi
            done < <(ip -o addr show scope global 2>/dev/null || true)
        fi
        _add_ip "127.0.0.1"
        _add_ip "::1"
    fi

    for cidr in "${out[@]}"; do
        printf '%s\n' "$cidr"
    done
}

_xmg_render_self_ssh_domain() {
    local pub_h=""
    pub_h="$(_xmg_render_get_val PROXY_PUBLIC_HOST "")"
    pub_h="${pub_h#"${pub_h%%[![:space:]]*}"}"
    pub_h="${pub_h%"${pub_h##*[![:space:]]}"}"
    [ -n "$pub_h" ] || return 1
    _xmg_render_is_ipv4_literal "$pub_h" && return 1
    _xmg_render_is_ipv6_literal "$pub_h" && return 1
    [[ "$pub_h" =~ ^[A-Za-z0-9.-]+$ ]] || return 1
    printf '%s' "$pub_h"
}

# WARP 部分分流预设标签（精简档，低内存友好，唯一真源）
_xmg_render_warp_split_tags() {
    printf '%s' 'openai anthropic google-gemini netflix'
}

_xmg_render_warp_split_domains_json() {
    local IFS=' ' t="" out=""
    for t in $(_xmg_render_warp_split_tags); do
        out="${out:+$out, }\"geosite:$t\""
    done
    printf '[%s]' "$out"
}

# 读取 GEO/WARP 分流开关（统一语义：stage -> mem -> state.env -> xmg_state_get -> default）
# 确保未加载 XMG_STATE 或存在空值键时，与 lib/warp.sh:_xmg_warp_is_split_active_ro 结果完全一致。
_xmg_render_read_geo_state_key() {
    local _k="$1" _def="${2:-}" _v="" _sf="" _sk="" _sv=""
    if declare -p XMG_STATE_STAGE >/dev/null 2>&1 && [ -n "${XMG_STATE_STAGE[$_k]+set}" ] && [ -n "${XMG_STATE_STAGE[$_k]}" ]; then
        printf '%s' "${XMG_STATE_STAGE[$_k]}"
        return 0
    fi
    if declare -p XMG_STATE >/dev/null 2>&1 && [ -n "${XMG_STATE[$_k]+set}" ] && [ -n "${XMG_STATE[$_k]}" ]; then
        printf '%s' "${XMG_STATE[$_k]}"
        return 0
    fi
    _sf="${XMG_STATE_FILE:-${XMG_XRAY_STATE_DIR:-${XMG_ETC_DIR:-${XMG_HOME:-/opt/xmg}/etc}/xray}/state.env}"
    if [ -r "$_sf" ]; then
        while IFS='=' read -r _sk _sv || [ -n "$_sk" ]; do
            case "$_sk" in ''|'#'*) continue ;; esac
            _sv="${_sv%$'\r'}"
            _sv="${_sv#\"}"
            _sv="${_sv%\"}"
            _sv="${_sv//[[:space:]]/}"
            if [ "$_sk" = "$_k" ] && [ -n "$_sv" ]; then
                _v="$_sv"
            fi
        done < "$_sf"
        if [ -n "$_v" ]; then
            printf '%s' "$_v"
            return 0
        fi
    fi
    if declare -F xmg_state_get >/dev/null 2>&1; then
        _v="$(xmg_state_get "$_k" "$_def" 2>/dev/null || true)"
        if [ -n "$_v" ]; then
            printf '%s' "$_v"
            return 0
        fi
    fi
    printf '%s' "$_def"
}

# 返回 0 当且仅当 WARP 已启用 + GEO 总开关开启 + WARP_SPLIT 开启 + geosite.dat 有效
_xmg_render_warp_split_active() {
    local warp_on="${1:-0}"
    [ "$warp_on" = "1" ] || return 1
    [ "${XMG_XRAY_GEO_DISABLE:-0}" = "1" ] && return 1
    [ "$(_xmg_render_read_geo_state_key XRAY_GEO_ENABLED 1)" = "1" ] || return 1
    [ "$(_xmg_render_read_geo_state_key XRAY_GEO_WARP_SPLIT 0)" = "1" ] || return 1
    _xmg_xray_geo_has_geosite || return 1
    return 0
}

# 生成纯 Bash / jq 共用的 Xray routing JSON（唯一真源）。
# 返回空串表示当前无需任何 routing 规则。
_xmg_render_routing_json() {
    local warp_on="${1:-0}"
    local geo_on="" block_cn="" block_ads="" block_priv=""
    geo_on="$(_xmg_render_get_val XRAY_GEO_ENABLED 1)"
    block_cn="$(_xmg_render_get_val XRAY_GEO_BLOCK_CN 1)"
    block_ads="$(_xmg_render_get_val XRAY_GEO_BLOCK_ADS 1)"
    block_priv="$(_xmg_render_get_val XRAY_GEO_BLOCK_PRIVATE 1)"
    [ "${XMG_XRAY_GEO_DISABLE:-0}" = "1" ] && geo_on="0"

    local warp_split_active=0
    _xmg_render_warp_split_active "$warp_on" && warp_split_active=1

    local -a dom_block=() ip_block=()
    if [ "$geo_on" = "1" ]; then
        if _xmg_xray_geo_has_geosite; then
            [ "$block_ads" = "1" ] && dom_block+=("geosite:category-ads-all")
            [ "$block_cn" = "1" ] && dom_block+=("geosite:cn")
        fi
        if _xmg_xray_geo_has_geoip; then
            [ "$block_priv" = "1" ] && ip_block+=("geoip:private")
            [ "$block_cn" = "1" ] && ip_block+=("geoip:cn")
        fi
    fi

    local geo_active=0
    if [ "${#dom_block[@]}" -gt 0 ] || [ "${#ip_block[@]}" -gt 0 ]; then
        geo_active=1
    fi

    local -a rules=()
    # Rule 0: 经代理 SSH 访问代理机自身时强制直连（严格限定 tcp + ssh_port + 本机 IP/域名，绝不泄漏其他 22 端口流量）
    if [ "$warp_on" = "1" ] || [ "$geo_active" -eq 1 ]; then
        local ssh_p="" self_dom="" _sip="" _sip_json="" _esc=""
        ssh_p="$(_xmg_render_self_ssh_port)"
        while IFS= read -r _sip; do
            [ -n "$_sip" ] || continue
            _xmg_json_escape_into _esc "$_sip"
            _sip_json="${_sip_json:+$_sip_json, }\"$_esc\""
        done < <(_xmg_render_self_ips)
        if [ -n "$_sip_json" ]; then
            rules+=("{\"type\": \"field\", \"network\": \"tcp\", \"port\": \"$ssh_p\", \"ip\": [$_sip_json], \"outboundTag\": \"direct\"}")
        fi
        self_dom="$(_xmg_render_self_ssh_domain 2>/dev/null || true)"
        if [ -n "$self_dom" ]; then
            _xmg_json_escape_into _esc "$self_dom"
            rules+=("{\"type\": \"field\", \"network\": \"tcp\", \"port\": \"$ssh_p\", \"domain\": [\"full:$_esc\"], \"outboundTag\": \"direct\"}")
        fi
    fi

    # Rule 1: 域名拦截（广告 / 回国域名优先拦截，命中即阻断，省去多余 DNS 解析与 WARP 负载）
    if [ "${#dom_block[@]}" -gt 0 ]; then
        local _d="" _dj=""
        for _d in "${dom_block[@]}"; do
            _dj="${_dj:+$_dj, }\"$_d\""
        done
        rules+=("{\"type\": \"field\", \"domain\": [$_dj], \"outboundTag\": \"blocked\"}")
    fi

    # Rule 2: IP 拦截（私有内网防 SSRF + 回国 IP）
    if [ "${#ip_block[@]}" -gt 0 ]; then
        local _i="" _ij=""
        for _i in "${ip_block[@]}"; do
            _ij="${_ij:+$_ij, }\"$_i\""
        done
        rules+=("{\"type\": \"field\", \"ip\": [$_ij], \"outboundTag\": \"blocked\"}")
    fi

    # Rule 3: WARP 部分分流（仅在 warp_split_active=1 时挂载，默认出站此时为 direct）
    if [ "$warp_split_active" -eq 1 ]; then
        local _ws_json=""
        _ws_json="$(_xmg_render_warp_split_domains_json)"
        rules+=("{\"type\": \"field\", \"domain\": $_ws_json, \"outboundTag\": \"warp-out\"}")
    fi

    [ "${#rules[@]}" -gt 0 ] || return 0

    local strategy="AsIs"
    # 存在 IP 拦截规则时必须 IPIfNonMatch，防止未收录国内域名或 DNS rebind 绕过拦截
    [ "${#ip_block[@]}" -gt 0 ] && strategy="IPIfNonMatch"

    local r="" r_json=""
    for r in "${rules[@]}"; do
        r_json="${r_json:+$r_json,
      }$r"
    done
    printf '{\n    "domainStrategy": "%s",\n    "rules": [\n      %s\n    ]\n  }' "$strategy" "$r_json"
}

# ===== 自适应策略与 WARP MTU 辅助（jq 与纯 Bash 双路径共用）=====
# 输出: connIdle|uplinkOnly|downlinkOnly|he_max_concurrent
_xmg_render_policy_params() {
    local bufsz="${1:-16}"
    local buf_auto="" prof=""

    buf_auto="$(_xmg_render_get_val XMG_BUFFER_AUTO 1)"
    if [ "$buf_auto" = "1" ] && [ "${XMG_TEST_MODE:-0}" != "1" ] && declare -F xmg_detect_mem_profile >/dev/null 2>&1; then
        prof="$(xmg_detect_mem_profile 2>/dev/null || printf 'low')"
    else
        [[ "$bufsz" =~ ^[0-9]+$ ]] || bufsz=16
        if [ "$bufsz" -le 16 ]; then
            prof="extreme_low"
        elif [ "$bufsz" -le 64 ]; then
            prof="low"
        else
            prof="mid"
        fi
    fi

    case "$prof" in
        extreme_low) printf '180|1|2|2\n' ;;
        low)         printf '240|1|3|4\n' ;;
        *)           printf '300|2|5|4\n' ;;
    esac
}

# 按归一化 WARP endpoint 与虚拟化类型计算最优 WireGuard MTU
_xmg_warp_adaptive_mtu() {
    local endpoint="${1:-}" virt="unknown"

    if [[ "$endpoint" == *'['* ]]; then
        printf '1280\n'
        return 0
    fi

    if { [ "${XMG_TEST_MODE:-0}" != "1" ] || [ -n "${MOCK_VIRT:-}" ]; } && declare -F xmg_detect_virt >/dev/null 2>&1; then
        virt="$(xmg_detect_virt 2>/dev/null || printf 'unknown')"
    fi

    case "$virt" in
        kvm|vmware|xen|hyperv|virtualbox|baremetal|none) printf '1420\n' ;;
        *) printf '1280\n' ;;
    esac
}

# 生成 direct (freedom) 出站 sockopt JSON（双栈与未知栈按默认启用 happyEyeballs，确认单栈绝不启用）
_xmg_render_direct_sockopt_json() {
    local out_strat="${1:-UseIP}" is_ipv6_only="${2:-false}" he_max="${3:-2}"
    local esc_strat=""

    _xmg_json_escape_into esc_strat "$out_strat"
    [[ "$he_max" =~ ^[0-9]+$ ]] && [ "$he_max" -ge 1 ] || he_max=2

    if [ "$out_strat" = "UseIP" ] && [ "$is_ipv6_only" != "true" ]; then
        printf '{\n          "domainStrategy": "%s",\n          "tcpKeepAliveIdle": 45,\n          "tcpKeepAliveInterval": 15,\n          "tcpUserTimeout": 10000,\n          "happyEyeballs": {\n            "tryDelayMs": 250,\n            "prioritizeIPv6": false,\n            "interleave": 1,\n            "maxConcurrentTry": %s\n          }\n        }' \
            "$esc_strat" "$he_max"
    else
        printf '{\n          "domainStrategy": "%s",\n          "tcpKeepAliveIdle": 45,\n          "tcpKeepAliveInterval": 15,\n          "tcpUserTimeout": 10000\n        }' \
            "$esc_strat"
    fi
}

# ===== REALITY 入站（VLESS + RAW + REALITY + Vision）=====
# REALITY 不需要证书：对 target 站点做真实 TLS 握手，靠 privateKey/shortId 区分客户端。
# serverNames 支持逗号分隔多值 —— 这就是「同一端口服务多个域名」的真实端口复用。
_xmg_render_json_str_array() {
    local raw="$1"
    local item="" esc="" out="" first=1
    local oldifs="$IFS"

    local -a items=()
    IFS=',' read -r -a items <<< "$raw"
    for item in "${items[@]}"; do
        item="${item#"${item%%[![:space:]]*}"}"
        item="${item%"${item##*[![:space:]]}"}"
        [ -n "$item" ] || continue
        _xmg_json_escape_into esc "$item"
        if [ "$first" -eq 1 ]; then
            out="\"$esc\""
            first=0
        else
            out="$out, \"$esc\""
        fi
    done
    IFS="$oldifs"
    printf '[%s]' "$out"
}

# 生成 REALITY 入站的 JSON 片段（已缩进到 inbounds 数组元素层级）
_xmg_render_reality_inbound_json() {
    local listen="$1" port="$2" uuid="$3"
    local dest="$4" sni="$5" privkey="$6" shortid="$7"
    local esc_listen esc_uuid esc_dest esc_privkey esc_sid

    _xmg_json_escape_into esc_listen "$listen"
    _xmg_json_escape_into esc_uuid "$uuid"
    _xmg_json_escape_into esc_dest "$dest"
    _xmg_json_escape_into esc_privkey "$privkey"
    _xmg_json_escape_into esc_sid "$shortid"

    local names_json ids_json
    names_json="$(_xmg_render_json_str_array "$sni")"
    if [ -n "$shortid" ]; then
        ids_json="$(_xmg_render_json_str_array "$shortid")"
    else
        # 空 shortId 也要显式给一个空串，否则部分客户端与服务端对不上
        ids_json='[""]'
    fi

    printf '    {\n'
    printf '      "tag": "inbound-reality",\n'
    printf '      "listen": "%s",\n' "$esc_listen"
    printf '      "port": %s,\n' "$port"
    printf '      "protocol": "vless",\n'
    printf '      "settings": {\n'
    printf '        "users": [\n'
    printf '          {\n'
    printf '            "id": "%s",\n' "$esc_uuid"
    printf '            "flow": "xtls-rprx-vision",\n'
    printf '            "level": 0\n'
    printf '          }\n'
    printf '        ],\n'
    printf '        "decryption": "none"\n'
    printf '      },\n'
    printf '      "streamSettings": {\n'
    printf '        "network": "raw",\n'
    printf '        "rawSettings": {\n'
    printf '          "header": {\n'
    printf '            "type": "none"\n'
    printf '          }\n'
    printf '        },\n'
    printf '        "security": "reality",\n'
        printf '        "realitySettings": {\n'
        printf '          "show": false,\n'
        # 官方当前字段名是 target（旧名 dest，两者互为别名）；同时下发两份，
        # 兼顾仍只认 dest 的旧内核：新内核 target 优先覆盖 dest，旧内核忽略未知 target。
        printf '          "target": "%s",\n' "$esc_dest"
        printf '          "dest": "%s",\n' "$esc_dest"
        printf '          "xver": 0,\n'
    printf '          "serverNames": %s,\n' "$names_json"
    printf '          "privateKey": "%s",\n' "$esc_privkey"
    printf '          "shortIds": %s\n' "$ids_json"
    printf '        },\n'
    printf '        "sockopt": {\n'
    printf '          "tcpKeepAliveIdle": 60,\n'
    printf '          "tcpKeepAliveInterval": 15,\n'
    printf '          "tcpUserTimeout": 15000\n'
    printf '        }\n'
    printf '      },\n'
    printf '      "sniffing": {\n'
    printf '        "enabled": true,\n'
    printf '        "destOverride": ["http", "tls", "quic"],\n'
    printf '        "routeOnly": true\n'
    printf '      }\n'
    printf '    }'
}

# WireGuard endpoint 归一化：显式 IPv6 使用 [host]:port；裸 IPv6 始终视为无端口地址。
# 纯 IPv4 主机无法连接 IPv6 endpoint，改用官方 IPv4 Anycast 并保留端口。
_xmg_render_normalize_warp_endpoint() {
    local endpoint="${1:-}" ipv6_only="${2:-false}" net_ipv4="${3:-}" net_ipv6="${4:-}"
    local host="" port="2408" host_is_v6=0 ipv4_only=0
    [[ "$net_ipv4" = 1 && "$net_ipv6" = 0 ]] && ipv4_only=1

    if [[ "$endpoint" =~ ^\[([^]]+)\](:([0-9]+))?$ ]]; then
        host="${BASH_REMATCH[1]}"
        [ -n "${BASH_REMATCH[3]:-}" ] && port="${BASH_REMATCH[3]}"
        if declare -F _xmg_is_ipv6 >/dev/null 2>&1 && _xmg_is_ipv6 "$host"; then
            host_is_v6=1
        fi
    elif declare -F _xmg_is_ipv6 >/dev/null 2>&1 && _xmg_is_ipv6 "$endpoint"; then
        host="$endpoint"
        host_is_v6=1
    elif [[ "$endpoint" =~ ^([^:]+):([0-9]+)$ ]]; then
        host="${BASH_REMATCH[1]}"
        port="${BASH_REMATCH[2]}"
    elif [[ "$endpoint" =~ ^(.+):([0-9]+)$ ]]; then
        host="${BASH_REMATCH[1]}"
        port="${BASH_REMATCH[2]}"
        if declare -F _xmg_is_ipv6 >/dev/null 2>&1 && _xmg_is_ipv6 "$host"; then
            host_is_v6=1
        fi
    else
        host="$endpoint"
    fi

    [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -gt 0 ] && [ "$port" -le 65535 ] || port=2408
    if [ -z "$host" ] || [ "$host" = engage.cloudflareclient.com ]; then
        if [ "$ipv6_only" = true ]; then
            host="2606:4700:d0::a29f:c001"
            host_is_v6=1
        else
            host="162.159.192.1"
            host_is_v6=0
        fi
    fi
    if [ "$ipv4_only" -eq 1 ] && [ "$host_is_v6" -eq 1 ]; then
        host="162.159.192.1"
        host_is_v6=0
    elif [ "$ipv6_only" = true ] && [ "$host_is_v6" -eq 0 ] \
         && { [[ "$host" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || [ "$host" = engage.cloudflareclient.com ]; }; then
        host="2606:4700:d0::a29f:c001"
        host_is_v6=1
    fi

    if [ "$host_is_v6" -eq 1 ]; then
        printf '[%s]:%s' "$host" "$port"
    else
        printf '%s:%s' "$host" "$port"
    fi
}

# ===== 纯 Bash 零依赖内建渲染引擎 =====
_xmg_render_config_bash() {
    local socks_on="$1" vless_on="$2"
    local error_log="$3" bufsz="$4" is_ipv6_only="$5"
    local socks_listen="$6" socks_port="$7" socks_user="$8" socks_pass="$9" socks_udp_bool="${10}"
    local vless_listen="${11}" vless_port="${12}" vless_domain="${13}" vless_uuid="${14}"
    local vless_path="${15}" vless_mode="${16}" vless_cert_file="${17}" vless_key_file="${18}"
    local warp_on="" warp_stack="" warp_endpoint="" warp_privkey=""
    local warp_pubkey="" warp_v4="" warp_v6="" warp_reserved=""
    warp_on="${19:-$(_xmg_render_get_val WARP_ENABLED 0)}"
    warp_stack="$(_xmg_render_get_val WARP_STACK dual)"
    warp_endpoint="${21:-$(_xmg_render_get_val WARP_ENDPOINT "")}"
    warp_privkey="${22:-$(_xmg_render_get_val WARP_PRIVATE_KEY "")}"
    warp_pubkey="${23:-$(_xmg_render_get_val WARP_PUBLIC_KEY "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=")}"
    warp_v4="${24:-$(_xmg_render_get_val WARP_IPV4 "")}"
    warp_v6="${25:-$(_xmg_render_get_val WARP_IPV6 "")}"
    warp_reserved="${26:-$(_xmg_render_get_val WARP_RESERVED "[0,0,0]")}"

    # 数字保底
    bufsz="$(_xmg_render_norm_int "$bufsz" 16 1 4096)"
    socks_port="$(_xmg_render_norm_int "$socks_port" 1080 1 65535)"
    vless_port="$(_xmg_render_norm_int "$vless_port" 443 1 65535)"

    [ -n "$error_log" ] || error_log="/opt/xmg/log/xray/error.log"
    local default_listen="0.0.0.0"
    [ "$is_ipv6_only" = "true" ] && default_listen="::"
    [ -n "$socks_listen" ] || socks_listen="$default_listen"
    [ -n "$vless_listen" ] || vless_listen="$default_listen"
    [ -n "$vless_path" ] || vless_path="/"
    [ -n "$vless_mode" ] || vless_mode="auto"
    [ -n "$socks_udp_bool" ] || socks_udp_bool=false
    if [ "$is_ipv6_only" = "true" ]; then
        [ "$socks_listen" = "0.0.0.0" ] && socks_listen="::"
        [ "$vless_listen" = "0.0.0.0" ] && vless_listen="::"
    fi

    local vless_decryption ss_on ss_listen ss_port ss_method ss_password
    vless_decryption="$(_xmg_render_get_val PROXY_VLESS_DECRYPTION '')"
    ss_on="$(_xmg_render_get_val PROXY_SS2022_ENABLED 0)"
    ss_listen="$(_xmg_render_get_val PROXY_SS2022_LISTEN "$default_listen")"
    ss_port="$(_xmg_render_get_val PROXY_SS2022_PORT 8388)"
    ss_method="$(_xmg_render_get_val PROXY_SS2022_METHOD 2022-blake3-aes-128-gcm)"
    ss_password="$(_xmg_render_get_val PROXY_SS2022_PASSWORD '')"
    if [ "$vless_on" = "1" ] && { [ -z "$vless_decryption" ] || [ "$vless_decryption" = "none" ]; }; then
        vless_on=0
    fi
    [ -n "$ss_listen" ] || ss_listen="$default_listen"
    [ "$is_ipv6_only" = "true" ] && [ "$ss_listen" = "0.0.0.0" ] && ss_listen="::"
    ss_port="$(_xmg_render_norm_int "$ss_port" 8388 1 65535)"


    # REALITY 参数（VLESS + RAW + REALITY + Vision，无需证书）
    local reality_on reality_listen reality_port reality_uuid
    local reality_dest reality_sni reality_pk reality_sid
    reality_on="$(_xmg_render_get_val PROXY_REALITY_ENABLED 0)"
    reality_listen="$(_xmg_render_get_val PROXY_REALITY_LISTEN "$default_listen")"
    reality_port="$(_xmg_render_get_val PROXY_REALITY_PORT "8443")"
    reality_uuid="$(_xmg_render_get_val PROXY_REALITY_UUID "")"
    reality_dest="$(_xmg_render_get_val PROXY_REALITY_DEST "mirrors.ocf.berkeley.edu:443")"
    reality_sni="$(_xmg_render_get_val PROXY_REALITY_SNI "mirrors.ocf.berkeley.edu")"
    reality_pk="$(_xmg_render_get_val PROXY_REALITY_PRIVATE_KEY "")"
    reality_pk="${reality_pk//+/-}"
    reality_pk="${reality_pk//\//_}"
    reality_pk="${reality_pk%=}"
    reality_sid="$(_xmg_render_get_val PROXY_REALITY_SHORT_ID "")"

    [ -n "$reality_listen" ] || reality_listen="$default_listen"
    if [ "$is_ipv6_only" = "true" ] && [ "$reality_listen" = "0.0.0.0" ]; then
        reality_listen="::"
    fi
    reality_port="$(_xmg_render_norm_int "$reality_port" 8443 1 65535)"
    [ -n "$reality_dest" ] || reality_dest="mirrors.ocf.berkeley.edu:443"
    [ -n "$reality_sni" ] || reality_sni="mirrors.ocf.berkeley.edu"
    # 缺私钥或 UUID 的 REALITY 入站会被 Xray 拒绝，直接不渲染，避免整份配置起不来
    if [ -z "$reality_pk" ] || [ -z "$reality_uuid" ]; then
        reality_on=0
    fi

    # WARP 参数清洗与兜底
    if [ "$warp_on" = "1" ] && [ -z "$warp_privkey" ]; then
        warp_privkey="$(_xmg_render_recover_warp_privkey 2>/dev/null || true)"
        if [ -z "$warp_privkey" ]; then
            warp_on="0"
        fi
    fi
    [ -n "$warp_stack" ] || warp_stack="dual"
    warp_endpoint="$(_xmg_render_normalize_warp_endpoint "$warp_endpoint" "$is_ipv6_only" "${XMG_NET_IPV4:-}" "${XMG_NET_IPV6:-}")"
    [ -n "$warp_pubkey" ] || warp_pubkey="bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="
    # 仅当账号没有提供任何地址族且未指定纯 IPv6 时使用旧版 IPv4 默认值；纯 IPv6 账号/栈不得伪造 IPv4。
    if [ -z "$warp_v4" ] && [ -z "$warp_v6" ] && [ "$warp_stack" != "ipv6" ]; then warp_v4="172.16.0.2"; fi
    local _weff=""
    _weff="$(_xmg_warp_effective_addrs "$warp_stack" "$warp_v4" "$warp_v6")"
    warp_v4="${_weff%%|*}"
    warp_v6="${_weff#*|}"
    [[ -z "$warp_v4" || "$warp_v4" == */* ]] || warp_v4="${warp_v4}/32"
    if [ -n "$warp_v6" ] && [[ "$warp_v6" != */* ]]; then
        warp_v6="${warp_v6}/128"
    fi
    warp_reserved="$(_xmg_render_normalize_reserved "$warp_reserved")"

    local esc_error_log esc_socks_listen esc_socks_user esc_socks_pass
    local esc_vless_listen esc_vless_domain esc_vless_uuid esc_vless_path esc_vless_mode esc_vless_cert_file esc_vless_key_file esc_vless_decryption esc_ss_listen esc_ss_password
    local esc_warp_privkey esc_warp_pubkey esc_warp_endpoint esc_ss_method

    _xmg_json_escape_into esc_error_log "$error_log"
    _xmg_json_escape_into esc_socks_listen "$socks_listen"
    _xmg_json_escape_into esc_socks_user "$socks_user"
    _xmg_json_escape_into esc_socks_pass "$socks_pass"
    _xmg_json_escape_into esc_vless_listen "$vless_listen"
    _xmg_json_escape_into esc_vless_domain "$vless_domain"
    _xmg_json_escape_into esc_vless_uuid "$vless_uuid"
    _xmg_json_escape_into esc_vless_path "$vless_path"
    _xmg_json_escape_into esc_vless_mode "$vless_mode"
    _xmg_json_escape_into esc_vless_cert_file "$vless_cert_file"
    _xmg_json_escape_into esc_vless_key_file "$vless_key_file"
    _xmg_json_escape_into esc_vless_decryption "$vless_decryption"
    _xmg_json_escape_into esc_ss_listen "$ss_listen"
    _xmg_json_escape_into esc_ss_method "$ss_method"
    _xmg_json_escape_into esc_ss_password "$ss_password"
    _xmg_json_escape_into esc_warp_privkey "$warp_privkey"
    _xmg_json_escape_into esc_warp_pubkey "$warp_pubkey"
    _xmg_json_escape_into esc_warp_endpoint "$warp_endpoint"

    local dns_servers dns_query_strat out_strat
    dns_servers="$(_xmg_render_dns_servers_json)"
    # 纯 IPv6 宿主默认锁 UseIPv6，避免解析出根本没有出口的 A 记录。
    # 但 WARP 隧道补上 IPv4 出口后必须放开为 UseIP：
    # UseIPv6 只查 AAAA，IPv4-only 的域名永远解析不出 A，隧道再能承载也没用。
    local _is_ipv4_only="false"
    if [ "$is_ipv6_only" != "true" ] && [ "${XMG_NET_IPV4:-}" = "1" ] && [ "${XMG_NET_IPV6:-}" = "0" ]; then
        _is_ipv4_only="true"
    fi
    if [ "$is_ipv6_only" = "true" ] && { [ "$warp_on" != "1" ] || [ -z "$warp_v4" ]; }; then
        dns_query_strat="UseIPv6"
        out_strat="UseIPv6"
    elif [ "$is_ipv6_only" = "true" ]; then
        dns_query_strat="UseIP"
        out_strat="UseIPv6"
    elif [ "$_is_ipv4_only" = "true" ] && { [ "$warp_on" != "1" ] || [ -z "$warp_v6" ]; }; then
        dns_query_strat="UseIPv4"
        out_strat="UseIPv4"
    elif [ "$_is_ipv4_only" = "true" ]; then
        dns_query_strat="UseIP"
        out_strat="UseIPv4"
    else
        # 双栈或未知网络栈：dns.queryStrategy 保持 UseIP；direct 优先 IPv4，无 A 记录回退 IPv6
        dns_query_strat="UseIP"
        out_strat="UseIPv4v6"
    fi

    local policy_params="" conn_idle=180 uplink_only=1 downlink_only=2 he_max_concurrent=2
    policy_params="$(_xmg_render_policy_params "$bufsz")"
    IFS='|' read -r conn_idle uplink_only downlink_only he_max_concurrent <<< "$policy_params" || true

    printf '{\n'
    printf '  "log": {\n'
    printf '    "access": "none",\n'
    printf '    "error": "%s",\n' "$esc_error_log"
    printf '    "loglevel": "warning"\n'
    printf '  },\n'
    printf '  "dns": {\n'
    printf '    "servers": %s,\n' "$dns_servers"
    printf '    "queryStrategy": "%s",\n' "$dns_query_strat"
    printf '    "disableCache": false,\n'
    printf '    "serveStale": true,\n'
    printf '    "serveExpiredTTL": 3600\n'
    printf '  },\n'
    printf '  "policy": {\n'
    printf '    "levels": {\n'
    printf '      "0": {\n'
    printf '        "connIdle": %s,\n' "$conn_idle"
    printf '        "uplinkOnly": %s,\n' "$uplink_only"
    printf '        "downlinkOnly": %s,\n' "$downlink_only"
    printf '        "bufferSize": %s\n' "$bufsz"
    printf '      }\n'
    printf '    }\n'
    printf '  },\n'

    if [ "$socks_on" != "1" ] && [ "$vless_on" != "1" ] && [ "$reality_on" != "1" ] && [ "$ss_on" != "1" ]; then
        printf '  "inbounds": [],\n'
    else
        printf '  "inbounds": [\n'
        local need_comma=0
        if [ "$socks_on" = "1" ]; then
            printf '    {\n'
            printf '      "tag": "inbound-socks",\n'
            printf '      "listen": "%s",\n' "$esc_socks_listen"
            printf '      "port": %s,\n' "$socks_port"
            printf '      "protocol": "socks",\n'
            printf '      "settings": {\n'
            printf '        "auth": "password",\n'
            printf '        "users": [\n'
            printf '          {\n'
            printf '            "user": "%s",\n' "$esc_socks_user"
            printf '            "pass": "%s"\n' "$esc_socks_pass"
            printf '          }\n'
            printf '        ],\n'
            printf '        "udp": %s\n' "$socks_udp_bool"
            printf '      },\n'
            printf '      "sniffing": {\n'
            printf '        "enabled": true,\n'
            printf '        "destOverride": ["http", "tls", "quic"],\n'
            printf '        "routeOnly": true\n'
            printf '      }\n'
            printf '    }'
            need_comma=1
        fi
        if [ "$vless_on" = "1" ]; then
            [ "$need_comma" -eq 1 ] && printf ',\n'
            printf '    {\n'
            printf '      "tag": "inbound-vless",\n'
            printf '      "listen": "%s",\n' "$esc_vless_listen"
            printf '      "port": %s,\n' "$vless_port"
            printf '      "protocol": "vless",\n'
            printf '      "settings": {\n'
            printf '        "users": [\n'
            printf '          {\n'
            printf '            "id": "%s",\n' "$esc_vless_uuid"
            if [ -n "$vless_decryption" ] && [ "$vless_decryption" != "none" ]; then
                printf '            "flow": "xtls-rprx-vision",\n'
            fi
            printf '            "level": 0\n'
            printf '          }\n'
            printf '        ],\n'
            printf '        "decryption": "%s"\n' "$esc_vless_decryption"
            printf '      },\n'
            printf '      "streamSettings": {\n'
            printf '        "network": "xhttp",\n'
            printf '        "xhttpSettings": {\n'
            printf '          "path": "%s",\n' "$esc_vless_path"
            printf '          "mode": "%s"\n' "$esc_vless_mode"
            printf '        },\n'
            printf '        "security": "tls",\n'
            printf '        "tlsSettings": {\n'
            printf '          "serverName": "%s",\n' "$esc_vless_domain"
            printf '          "rejectUnknownSni": true,\n'
            printf '          "alpn": [\n'
            printf '            "h2",\n'
            printf '            "http/1.1"\n'
            printf '          ],\n'
            printf '          "minVersion": "1.2",\n'
            printf '          "maxVersion": "1.3",\n'
            printf '          "certificates": [\n'
            printf '            {\n'
            printf '              "usage": "encipherment",\n'
            printf '              "certificateFile": "%s",\n' "$esc_vless_cert_file"
            printf '              "keyFile": "%s"\n' "$esc_vless_key_file"
            printf '            }\n'
            printf '          ]\n'
            printf '        },\n'
            printf '        "sockopt": {\n'
            printf '          "tcpKeepAliveIdle": 60,\n'
            printf '          "tcpKeepAliveInterval": 15,\n'
            printf '          "tcpUserTimeout": 15000\n'
            printf '        }\n'
            printf '      },\n'
            printf '      "sniffing": {\n'
            printf '        "enabled": true,\n'
            printf '        "destOverride": ["http", "tls", "quic"],\n'
            printf '        "routeOnly": true\n'
            printf '      }\n'
            printf '    }'
            need_comma=1
        fi

        if [ "$ss_on" = "1" ]; then
            [ "$need_comma" -eq 1 ] && printf ',\n'
            printf '    {\n'
            printf '      "tag": "inbound-ss2022",\n'
            printf '      "listen": "%s",\n' "$esc_ss_listen"
            printf '      "port": %s,\n' "$ss_port"
            printf '      "protocol": "shadowsocks",\n'
            printf '      "settings": {"network": "tcp,udp", "method": "%s", "password": "%s"},\n' "$esc_ss_method" "$esc_ss_password"
            printf '      "sniffing": {"enabled": true, "destOverride": ["http", "tls", "quic"], "routeOnly": true}\n'
            printf '    }'
            need_comma=1
        fi
        if [ "$reality_on" = "1" ]; then
            [ "$need_comma" -eq 1 ] && printf ',\n'
            _xmg_render_reality_inbound_json \
                "$reality_listen" "$reality_port" "$reality_uuid" \
                "$reality_dest" "$reality_sni" \
                "$reality_pk" "$reality_sid"
        fi
        printf '\n  ],\n'
    fi

    local ssh_port=""
    ssh_port="$(_xmg_render_self_ssh_port)"
    local direct_sockopt_json=""
    direct_sockopt_json="$(_xmg_render_direct_sockopt_json "$out_strat" "$is_ipv6_only" "$he_max_concurrent")"
    local direct_outbound
    direct_outbound='    {
      "protocol": "freedom",
      "tag": "direct",
      "settings": {
        "firewall": [
          {
            "action": "allow",
            "network": "tcp",
            "port": "'"$ssh_port"'"
          },
          {
            "action": "allow"
          }
        ]
      },
      "streamSettings": {
        "sockopt": '"$direct_sockopt_json"'
      }
    }'

    local warp_outbound=""
    if [ "$warp_on" = "1" ]; then
        local _host_v6_only=0
        [ "$is_ipv6_only" = "true" ] && _host_v6_only=1

        local _wprof="" warp_allowed="" warp_dns="" warp_strat=""
        _wprof="$(_xmg_warp_tunnel_profile "$warp_v4" "$warp_v6" "$_host_v6_only")" || _wprof=""

        if [ -z "$_wprof" ]; then
            # 隧道没有任何地址族可用于承载目标，写进配置只会让内核起不来
            warp_on=0
            warp_outbound=""
        else
            IFS='|' read -r warp_allowed warp_dns warp_strat <<< "$_wprof" || true

            local esc_warp_v4="" esc_warp_v6="" warp_addr_json=""
            if [ -n "$warp_v4" ]; then
                _xmg_json_escape_into esc_warp_v4 "$warp_v4"
                warp_addr_json="\"$esc_warp_v4\""
            fi
            if [ -n "$warp_v6" ]; then
                _xmg_json_escape_into esc_warp_v6 "$warp_v6"
                if [ -n "$warp_addr_json" ]; then
                    warp_addr_json="${warp_addr_json},
          \"$esc_warp_v6\""
                else
                    warp_addr_json="\"$esc_warp_v6\""
                fi
            fi

            local warp_mtu="1280"
            warp_mtu="$(_xmg_warp_adaptive_mtu "$warp_endpoint")"
            warp_outbound='    {
      "tag": "warp-out",
      "protocol": "wireguard",
      "targetStrategy": "'"$warp_strat"'",
      "settings": {
        "secretKey": "'"$esc_warp_privkey"'",
        "address": [
          '"$warp_addr_json"'
        ],
        "peers": [
          {
            "publicKey": "'"$esc_warp_pubkey"'",
            "endpoint": "'"$esc_warp_endpoint"'",
            "keepAlive": 25,
            "allowedIPs": [
              '"$warp_allowed"'
            ]
          }
        ],
        "reserved": '"$warp_reserved"',
        "noKernelTun": true,
        "mtu": '"$warp_mtu"',
        "remoteDNS": [
          '"$warp_dns"'
        ]
      }
    }'
        fi
    fi

    local blocked_outbound='    {
      "protocol": "freedom",
      "tag": "blocked",
      "settings": {
        "firewall": [
          {
            "action": "block",
            "delay": 0,
            "logLevel": "none"
          }
        ]
      }
    }'

    local _warp_split_active=0
    if [ "$warp_on" = "1" ] && _xmg_render_warp_split_active "1"; then
        _warp_split_active=1
    fi

    printf '  "outbounds": [\n'
    if [ "$warp_on" = "1" ] && [ "$_warp_split_active" -eq 1 ]; then
        printf '%s,\n%s,\n%s\n' "$direct_outbound" "$warp_outbound" "$blocked_outbound"
    elif [ "$warp_on" = "1" ]; then
        printf '%s,\n%s,\n%s\n' "$warp_outbound" "$direct_outbound" "$blocked_outbound"
    else
        printf '%s,\n%s\n' "$direct_outbound" "$blocked_outbound"
    fi
    printf '  ]'

    # 独立路由模块：Self-SSH 保护（Rule 0）+ Xray 服务端 GEO 拦截规则（与 WARP 正交）
    local _routing_json=""
    _routing_json="$(_xmg_render_routing_json "$warp_on")"
    if [ -n "$_routing_json" ]; then
        printf ',\n  "routing": %s\n' "$_routing_json"
    else
        printf '\n'
    fi
    printf '}\n'
}

# ===== 组装完整配置 =====
# $1 = socks 开关 0/1, $2 = vless 开关 0/1
xmg_render_config() {
    local socks_on="${1:-0}" vless_on="${2:-0}"
    local socks_bool=false vless_bool=false
    [ "$socks_on" = "1" ] && socks_bool=true
    [ "$vless_on" = "1" ] && vless_bool=true

    if [ -z "${XMG_NET_IPV4:-}" ] || [ -z "${XMG_NET_IPV6:-}" ]; then
        if declare -F xmg_detect_network >/dev/null 2>&1; then
            xmg_detect_network >/dev/null 2>&1 || true
        fi
    fi

    local is_ipv6_only=false
    if [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; then
        is_ipv6_only=true
    fi

    local default_listen="0.0.0.0"
    [ "$is_ipv6_only" = "true" ] && default_listen="::"

    # 提取 SOCKS 参数
    local socks_listen socks_port socks_user socks_pass socks_udp socks_udp_bool
    socks_listen="$(_xmg_render_get_val PROXY_SOCKS_LISTEN "$default_listen")"
    socks_port="$(_xmg_render_get_val PROXY_SOCKS_PORT "1080")"
    socks_user="$(_xmg_render_get_val PROXY_SOCKS_USER "")"
    socks_pass="$(_xmg_render_get_val PROXY_SOCKS_PASS "")"
    socks_udp="$(_xmg_render_get_val PROXY_SOCKS_UDP "0")"
    socks_udp_bool=false
    [ "$socks_udp" = "1" ] && socks_udp_bool=true

    # 提取 VLESS 参数
    local vless_listen vless_port vless_domain vless_uuid vless_path vless_mode vless_cert_file vless_key_file
    vless_listen="$(_xmg_render_get_val PROXY_VLESS_LISTEN "$default_listen")"
    if [ "$is_ipv6_only" = "true" ]; then
        [ "$socks_listen" = "0.0.0.0" ] && socks_listen="::"
        [ "$vless_listen" = "0.0.0.0" ] && vless_listen="::"
    fi
    vless_port="$(_xmg_render_get_val PROXY_VLESS_PORT "443")"
    vless_domain="$(_xmg_render_get_val PROXY_VLESS_DOMAIN "")"
    vless_uuid="$(_xmg_render_get_val PROXY_VLESS_UUID "")"
    vless_path="$(_xmg_render_get_val PROXY_VLESS_PATH "/")"
    [ -n "$vless_path" ] || vless_path="/"
    vless_mode="$(_xmg_render_get_val PROXY_VLESS_MODE "auto")"
    vless_cert_file="$(_xmg_render_get_val PROXY_VLESS_CERT_FILE "")"
    vless_key_file="$(_xmg_render_get_val PROXY_VLESS_KEY_FILE "")"
    local vless_encryption=""
    vless_encryption="$(_xmg_render_get_val PROXY_VLESS_ENCRYPTION "")"
    vless_decryption="$(_xmg_render_get_val PROXY_VLESS_DECRYPTION "")"
    if [ "$vless_on" = "1" ] && { [ -z "$vless_encryption" ] || [ -z "$vless_decryption" ] || [ "$vless_decryption" = "none" ]; }; then
        xmg_warn "检测到旧版 VLESS+TLS 缺少有效加密密钥对；当前先不渲染 VLESS，请重新配置（xray vlessenc），其他协议不受影响。"
        vless_on=0
        vless_bool=false
    fi

    local ss_on ss_listen ss_port ss_method ss_password
    ss_on="$(_xmg_render_get_val PROXY_SS2022_ENABLED 0)"
    ss_listen="$(_xmg_render_get_val PROXY_SS2022_LISTEN "$default_listen")"
    ss_port="$(_xmg_render_get_val PROXY_SS2022_PORT 8388)"
    ss_method="$(_xmg_render_get_val PROXY_SS2022_METHOD 2022-blake3-aes-128-gcm)"
    ss_password="$(_xmg_render_get_val PROXY_SS2022_PASSWORD "")"
    [ -n "$ss_listen" ] || ss_listen="$default_listen"
    [ "$is_ipv6_only" = "true" ] && [ "$ss_listen" = "0.0.0.0" ] && ss_listen="::"
    ss_port="$(_xmg_render_norm_int "$ss_port" 8388 1 65535)"

    # 提取 REALITY 参数（与纯 Bash 引擎同一套兜底，保证两条渲染路径输出一致）
    local reality_on reality_listen reality_port reality_uuid
    local reality_dest reality_sni reality_pk reality_sid reality_json="null"
    reality_on="$(_xmg_render_get_val PROXY_REALITY_ENABLED 0)"
    reality_listen="$(_xmg_render_get_val PROXY_REALITY_LISTEN "$default_listen")"
    reality_port="$(_xmg_render_get_val PROXY_REALITY_PORT "8443")"
    reality_uuid="$(_xmg_render_get_val PROXY_REALITY_UUID "")"
    reality_dest="$(_xmg_render_get_val PROXY_REALITY_DEST "mirrors.ocf.berkeley.edu:443")"
    reality_sni="$(_xmg_render_get_val PROXY_REALITY_SNI "mirrors.ocf.berkeley.edu")"
    reality_pk="$(_xmg_render_get_val PROXY_REALITY_PRIVATE_KEY "")"
    reality_pk="${reality_pk//+/-}"
    reality_pk="${reality_pk//\//_}"
    reality_pk="${reality_pk%=}"
    reality_sid="$(_xmg_render_get_val PROXY_REALITY_SHORT_ID "")"

    [ -n "$reality_listen" ] || reality_listen="$default_listen"
    if [ "$is_ipv6_only" = "true" ] && [ "$reality_listen" = "0.0.0.0" ]; then
        reality_listen="::"
    fi
    reality_port="$(_xmg_render_norm_int "$reality_port" 8443 1 65535)"
    [ -n "$reality_dest" ] || reality_dest="mirrors.ocf.berkeley.edu:443"
    [ -n "$reality_sni" ] || reality_sni="mirrors.ocf.berkeley.edu"
    if [ -z "$reality_pk" ] || [ -z "$reality_uuid" ]; then
        reality_on=0
    fi
    if [ "$reality_on" = "1" ]; then
        reality_json="$(_xmg_render_reality_inbound_json \
            "$reality_listen" "$reality_port" "$reality_uuid" \
            "$reality_dest" "$reality_sni" \
            "$reality_pk" "$reality_sid")"
    fi

    # 提取全局 policy bufferSize 与端口保底
    local bufsz
    bufsz="$(_xmg_render_get_val XMG_BUFFER_SIZE "16")"
    bufsz="$(_xmg_render_norm_int "$bufsz" 16 1 4096)"
    socks_port="$(_xmg_render_norm_int "$socks_port" 1080 1 65535)"
    vless_port="$(_xmg_render_norm_int "$vless_port" 443 1 65535)"

    # 提取日志参数
    local logdir error_log
    logdir="${XMG_XRAY_LOG_DIR:-${XMG_LOG_DIR:-/opt/xmg/log}/xray}"
    mkdir -p "$logdir" 2>/dev/null || true
    chmod 750 "$logdir" 2>/dev/null || true
    error_log="$logdir/error.log"
    touch "$error_log" 2>/dev/null || true
    chmod 640 "$error_log" 2>/dev/null || true

    # IPv6 模式判断已在顶部处理

    # 提取 WARP 参数（纯全局出站模式；WARP_STACK 控制隧道 IPv4 / IPv6 / 双栈）
    local warp_on warp_stack warp_endpoint warp_privkey warp_pubkey warp_v4 warp_v6 warp_reserved
    warp_on="$(_xmg_render_get_val WARP_ENABLED 0)"
    warp_stack="$(_xmg_render_get_val WARP_STACK dual)"
    warp_endpoint="$(_xmg_render_get_val WARP_ENDPOINT "")"
    warp_privkey="$(_xmg_render_get_val WARP_PRIVATE_KEY "")"
    warp_pubkey="$(_xmg_render_get_val WARP_PUBLIC_KEY "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=")"
    warp_v4="$(_xmg_render_get_val WARP_IPV4 "")"
    warp_v6="$(_xmg_render_get_val WARP_IPV6 "")"
    warp_reserved="$(_xmg_render_get_val WARP_RESERVED "[0,0,0]")"

    if [ "$warp_on" = "1" ] && [ -z "$warp_privkey" ]; then
        warp_privkey="$(_xmg_render_recover_warp_privkey 2>/dev/null || true)"
        if [ -z "$warp_privkey" ]; then
            warp_on="0"
        fi
    fi
    [ -n "$warp_stack" ] || warp_stack="dual"
    warp_endpoint="$(_xmg_render_normalize_warp_endpoint "$warp_endpoint" "$is_ipv6_only" "${XMG_NET_IPV4:-}" "${XMG_NET_IPV6:-}")"
    [ -n "$warp_pubkey" ] || warp_pubkey="bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="
    # 仅当账号没有提供任何地址族且未指定纯 IPv6 时使用旧版 IPv4 默认值；纯 IPv6 账号/栈不得伪造 IPv4。
    if [ -z "$warp_v4" ] && [ -z "$warp_v6" ] && [ "$warp_stack" != "ipv6" ]; then warp_v4="172.16.0.2"; fi
    local _weff=""
    _weff="$(_xmg_warp_effective_addrs "$warp_stack" "$warp_v4" "$warp_v6")"
    warp_v4="${_weff%%|*}"
    warp_v6="${_weff#*|}"
    [[ -z "$warp_v4" || "$warp_v4" == */* ]] || warp_v4="${warp_v4}/32"
    if [ -n "$warp_v6" ] && [[ "$warp_v6" != */* ]]; then
        warp_v6="${warp_v6}/128"
    fi
    warp_reserved="$(_xmg_render_normalize_reserved "$warp_reserved")"

    local warp_bool=false
    [ "$warp_on" = "1" ] && warp_bool=true

    local warp_addr_json="["
    if [ -n "$warp_v4" ]; then warp_addr_json="${warp_addr_json}\"$(xmg_json_escape "$warp_v4")\""; fi
    if [ -n "$warp_v6" ]; then
        [ "$warp_addr_json" = "[" ] || warp_addr_json="${warp_addr_json}, "
        warp_addr_json="${warp_addr_json}\"$(xmg_json_escape "$warp_v6")\""
    fi
    warp_addr_json="${warp_addr_json}]"

    # 单栈/双栈矩阵：allowedIPs / remoteDNS / targetStrategy 三者必须同源
    local _host_v6_only=0
    [ "$is_ipv6_only" = "true" ] && _host_v6_only=1
    local warp_allowed_ips='["0.0.0.0/0"]' warp_remote_dns='["1.1.1.1"]' warp_target_strategy="UseIPv4"
    local _wprof=""
    _wprof="$(_xmg_warp_tunnel_profile "$warp_v4" "$warp_v6" "$_host_v6_only")" || _wprof=""
    if [ -n "$_wprof" ]; then
        local _wa="" _wd="" _ws=""
        IFS='|' read -r _wa _wd _ws <<< "$_wprof" || true
        warp_allowed_ips="[$_wa]"
        warp_remote_dns="[$_wd]"
        warp_target_strategy="$_ws"
    else
        # 隧道无可用地址族，等同未启用，避免渲染出内核拒绝的配置
        warp_bool=false
    fi

    local warp_split_bool=false
    if [ "$warp_bool" = "true" ] && _xmg_render_warp_split_active "1"; then
        warp_split_bool=true
    fi

    local has_jq=0
    if command -v jq >/dev/null 2>&1; then
        has_jq=1
    fi

    # 模板查找
    local tpl_file=""
    tpl_file="$(_xmg_find_config_template || true)"

    local rendered=0
    if [ "$has_jq" -eq 1 ]; then
        local jq_filter='
.log.error = $error_log |
.log.access = "none" |
.log.loglevel = "warning" |
.policy.levels["0"].connIdle = ($conn_idle | tonumber) |
.policy.levels["0"].uplinkOnly = ($uplink_only | tonumber) |
.policy.levels["0"].downlinkOnly = ($downlink_only | tonumber) |
.policy.levels["0"].bufferSize = ($buffer_size | tonumber) |
.dns.servers = $dns_servers |
.dns.queryStrategy = $stack_strategy |
.dns.disableCache = false |
.dns.serveStale = true |
.dns.serveExpiredTTL = 3600 |
(
  if $warp_on then
    {
      "tag": "warp-out",
      "protocol": "wireguard",
      "targetStrategy": $warp_target_strategy,
      "settings": {
        "secretKey": $warp_privkey,
        "address": $warp_address,
        "peers": [
          {
            "publicKey": $warp_pubkey,
            "endpoint": $warp_endpoint,
            "keepAlive": 25,
            "allowedIPs": $warp_allowed_ips
          }
        ],
        "reserved": $warp_reserved,
        "noKernelTun": true,
        "mtu": ($warp_mtu | tonumber),
        "remoteDNS": $warp_remote_dns
      }
    }
  else null end
) as $warp_out |
(
  {
    "protocol": "freedom",
    "tag": "direct",
    "settings": {
      "firewall": [
        {
          "action": "allow",
          "network": "tcp",
          "port": $ssh_port
        },
        {
          "action": "allow"
        }
      ]
    },
    "streamSettings": {
      "sockopt": $direct_sockopt
    }
  }
) as $direct_out |
{
  "protocol": "freedom",
  "tag": "blocked",
  "settings": {
    "firewall": [
      {
        "action": "block",
        "delay": 0,
        "logLevel": "none"
      }
    ]
  }
} as $blocked_out |
(
  if $warp_on and $warp_split_active then
    .outbounds = [ $direct_out, $warp_out, $blocked_out ]
  elif $warp_on then
    .outbounds = [ $warp_out, $direct_out, $blocked_out ]
  else
    .outbounds = [ $direct_out, $blocked_out ]
  end
) |
(
  # 无论 WARP 开关状态如何，一律清除自定义模板中残留的历史 warp-out 规则；
  # 仅精确剥离 XMG 托管的自连 SSH 规则与 GEO blocked 规则，完整保留用户自定义规则。
  ["geosite:category-ads-all", "geosite:cn"] as $m_geo_dom |
  ["geoip:private", "geoip:cn"] as $m_geo_ip |
  [ ((.routing // {}).rules // [])[] |
    select(
      (.outboundTag // "") != "warp-out"
      and (
        ((.outboundTag // "") == "direct" and ((.port // "") | tostring) == $ssh_port and (
          ((((.ip // []) | length) == 0) and (((.domain // []) | length) == 0))
          or ((.network // "") == "tcp" and ((.ip // []) | length) > 0 and all((.ip // [])[]; . as $x | ($self_ips | index($x)) != null))
          or ((.network // "") == "tcp" and $self_dom != "" and (.domain // []) == ["full:" + $self_dom])
        )) | not
      )
      and (
        ((.outboundTag // "") == "blocked" and (
          (((.domain // []) | length) > 0 and ((.ip // []) | length) == 0 and all((.domain // [])[]; . as $x | ($m_geo_dom | index($x)) != null))
          or (((.ip // []) | length) > 0 and ((.domain // []) | length) == 0 and all((.ip // [])[]; . as $x | ($m_geo_ip | index($x)) != null))
        )) | not
      )
    )
  ] as $custom_rules |
  (($managed_routing.rules // []) + $custom_rules) as $all_rules |
  if ($all_rules | length) > 0 then
    .routing = {
      "domainStrategy": (
        if ($managed_routing.domainStrategy // "") == "IPIfNonMatch" then "IPIfNonMatch"
        else ((.routing // {}).domainStrategy // ($managed_routing.domainStrategy // "AsIs"))
        end
      ),
      "rules": $all_rules
    }
  else
    del(.routing)
  end
) |
(
  (if $socks_on then [
    {
      "tag": "inbound-socks",
      "listen": $socks_listen,
      "port": ($socks_port | tonumber),
      "protocol": "socks",
      "settings": {
        "auth": "password",
        "users": [
          {
            "user": $socks_user,
            "pass": $socks_pass
          }
        ],
        "udp": $socks_udp
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls", "quic"],
        "routeOnly": true
      }
    }
  ] else [] end) +
  (if $vless_on then [
    {
      "tag": "inbound-vless",
      "listen": $vless_listen,
      "port": ($vless_port | tonumber),
      "protocol": "vless",
      "settings": {
        "users": [
          {"id": $vless_uuid, "level": 0} +
          (if $vless_decryption != "" and $vless_decryption != "none" then {"flow": "xtls-rprx-vision"} else {} end)
        ],
        "decryption": $vless_decryption
      },
      "streamSettings": {
        "network": "xhttp",
        "xhttpSettings": {
          "path": $vless_path,
          "mode": $vless_mode
        },
        "security": "tls",
        "tlsSettings": {
          "serverName": $vless_domain,
          "rejectUnknownSni": true,
          "alpn": [
            "h2",
            "http/1.1"
          ],
          "minVersion": "1.2",
          "maxVersion": "1.3",
          "certificates": [
            {
              "usage": "encipherment",
              "certificateFile": $vless_cert_file,
              "keyFile": $vless_key_file
            }
          ]
        },
        "sockopt": {
          "tcpKeepAliveIdle": 60,
          "tcpKeepAliveInterval": 15,
          "tcpUserTimeout": 15000
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls", "quic"],
        "routeOnly": true
      }
    }
  ] else [] end) +
  (if $ss_on then [{
    "tag": "inbound-ss2022",
    "listen": $ss_listen,
    "port": ($ss_port | tonumber),
    "protocol": "shadowsocks",
    "settings": {"network": "tcp,udp", "method": $ss_method, "password": $ss_password},
    "sniffing": {
      "enabled": true,
      "destOverride": ["http", "tls", "quic"],
      "routeOnly": true
    }
  }] else [] end) +
  (if $reality_on then [$reality_inbound] else [] end)
) as $active_inbounds |
.inbounds = $active_inbounds'

        # 协议族策略矩阵：jq 路径与纯 Bash 路径严格一致
        # 有 IPv4 时优先 IPv4（direct=UseIPv4v6，dns.queryStrategy 保持 UseIP）
        local _stack_strategy="UseIP" _out_strategy="UseIPv4v6" _is_ipv4_only="false"
        if [ "$is_ipv6_only" != "true" ] && [ "${XMG_NET_IPV4:-}" = "1" ] && [ "${XMG_NET_IPV6:-}" = "0" ]; then
            _is_ipv4_only="true"
        fi
        if [ "$is_ipv6_only" = "true" ] && { [ "$warp_bool" != "true" ] || [ -z "$warp_v4" ]; }; then
            _stack_strategy="UseIPv6"
            _out_strategy="UseIPv6"
        elif [ "$is_ipv6_only" = "true" ]; then
            _stack_strategy="UseIP"
            _out_strategy="UseIPv6"
        elif [ "$_is_ipv4_only" = "true" ] && { [ "$warp_bool" != "true" ] || [ -z "$warp_v6" ]; }; then
            _stack_strategy="UseIPv4"
            _out_strategy="UseIPv4"
        elif [ "$_is_ipv4_only" = "true" ]; then
            _stack_strategy="UseIP"
            _out_strategy="UseIPv4"
        fi

        local _warp_on_eff="0" _managed_routing="null" _ssh_port="" _self_ips_json="[]" _self_dom=""
        [ "$warp_bool" = "true" ] && _warp_on_eff="1"
        _managed_routing="$(_xmg_render_routing_json "$_warp_on_eff")"
        [ -n "$_managed_routing" ] || _managed_routing="null"
        _ssh_port="$(_xmg_render_self_ssh_port)"
        _self_dom="$(_xmg_render_self_ssh_domain 2>/dev/null || true)"
        _self_ips_json="$(_xmg_render_self_ips | jq -Rsc 'split("\n") | map(select(length > 0))' 2>/dev/null || printf '[]')"

        local policy_params="" conn_idle=180 uplink_only=1 downlink_only=2 he_max_concurrent=2
        policy_params="$(_xmg_render_policy_params "$bufsz")"
        IFS='|' read -r conn_idle uplink_only downlink_only he_max_concurrent <<< "$policy_params" || true
        local direct_sockopt_json="" warp_mtu="1280"
        direct_sockopt_json="$(_xmg_render_direct_sockopt_json "$_out_strategy" "$is_ipv6_only" "$he_max_concurrent")"
        warp_mtu="$(_xmg_warp_adaptive_mtu "$warp_endpoint")"

        local jq_args=(
            --arg error_log "$error_log"
            --argjson conn_idle "$conn_idle"
            --argjson uplink_only "$uplink_only"
            --argjson downlink_only "$downlink_only"
            --argjson buffer_size "$bufsz"
            --argjson direct_sockopt "$direct_sockopt_json"
            --argjson warp_mtu "$warp_mtu"
            --argjson dns_servers "$(_xmg_render_dns_servers_json)"
            --argjson is_ipv6_only "$is_ipv6_only"
            --arg stack_strategy "$_stack_strategy"
            --arg out_strategy "$_out_strategy"
            --arg ssh_port "$_ssh_port"
            --argjson self_ips "$_self_ips_json"
            --arg self_dom "$_self_dom"
            --argjson managed_routing "$_managed_routing"
            --argjson socks_on "$socks_bool"
            --arg socks_listen "$socks_listen"
            --argjson socks_port "$socks_port"
            --arg socks_user "$socks_user"
            --arg socks_pass "$socks_pass"
            --argjson socks_udp "$socks_udp_bool"
            --argjson vless_on "$vless_bool"
            --arg vless_listen "$vless_listen"
            --argjson vless_port "$vless_port"
            --arg vless_domain "$vless_domain"
            --arg vless_uuid "$vless_uuid"
            --arg vless_path "$vless_path"
            --arg vless_mode "$vless_mode"
            --arg vless_cert_file "$vless_cert_file"
            --arg vless_key_file "$vless_key_file"
            --arg vless_decryption "$vless_decryption"
            --arg ss_listen "$ss_listen"
            --arg ss_port "$ss_port"
            --arg ss_method "$ss_method"
            --arg ss_password "$ss_password"
            --argjson ss_on "$([ "$ss_on" = "1" ] && printf true || printf false)"
            --argjson reality_on "$([ "$reality_on" = "1" ] && printf 'true' || printf 'false')"
            --argjson reality_inbound "$reality_json"
            --argjson warp_on "$warp_bool"
            --argjson warp_split_active "$warp_split_bool"
            --arg warp_endpoint "$warp_endpoint"
            --arg warp_privkey "$warp_privkey"
            --arg warp_pubkey "$warp_pubkey"
            --argjson warp_address "$warp_addr_json"
            --argjson warp_reserved "$warp_reserved"
            --argjson warp_allowed_ips "$warp_allowed_ips"
            --argjson warp_remote_dns "$warp_remote_dns"
            --arg warp_target_strategy "$warp_target_strategy"
        )

        if [ -n "$tpl_file" ] && [ -f "$tpl_file" ]; then
            if MSYS_NO_PATHCONV=1 jq "${jq_args[@]}" "$jq_filter" < "$tpl_file"; then
                rendered=1
            fi
        else
            if printf '%s\n' "$_XMG_DEFAULT_CONFIG_TEMPLATE" | MSYS_NO_PATHCONV=1 jq "${jq_args[@]}" "$jq_filter"; then
                rendered=1
            fi
        fi
    fi

    # 纯 Bash 零依赖内建引擎（目标机 0.5C/215MB、BusyBox 或未安装 jq 时安全兜底与保底渲染）
    if [ "$rendered" -ne 1 ]; then
        _xmg_render_config_bash \
            "$socks_on" "$vless_on" \
            "$error_log" "$bufsz" "$is_ipv6_only" \
            "$socks_listen" "$socks_port" "$socks_user" "$socks_pass" "$socks_udp_bool" \
            "$vless_listen" "$vless_port" "$vless_domain" "$vless_uuid" \
            "$vless_path" "$vless_mode" "$vless_cert_file" "$vless_key_file" \
            "$warp_on" "global" "$warp_endpoint" "$warp_privkey" "$warp_pubkey" \
            "$warp_v4" "$warp_v6" "$warp_reserved"
    fi
}
