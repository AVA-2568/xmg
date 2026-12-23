#!/usr/bin/env bash
# shellcheck shell=bash
# coding: utf-8
#
# warp.sh - XMG Cloudflare WARP 原生出站模块
#
# 架构说明 (方案 A: Xray 原生 WireGuard 进程内出站):
#   - 彻底废除宿主机网卡级接管 (wg-quick) 与第三方后台代理进程 (wireproxy)
#   - 降维解耦为纯正的【Xray 原生 WireGuard 进程内出站】(protocol: "wireguard", noKernelTun: true)
#   - 核心目标: 彻底隐藏高污染本机 IP，节点公网出站默认 100% 走 WARP 清洁出口
#   - 宿主机保护: 100% 零侵入、零网卡、零路由修改、零 DNS 篡改，SSH 物理级绝对不可能失联！
#   - 官方标准: 完整解析 Cloudflare client_id，精准填充 WireGuard 3 字节 reserved 保留字段，解决丢包假死
#   - 地理数据: 分流模式按机型分档启用官方 geosite.dat（XTLS/Xray-rules-dat），
#     极低内存（<=128MB / 0.2C 弱核）自动回退内置硬编码域名，零 dat 加载开销
#

# warp.sh 是 Bash 库文件，明确拒绝非 Bash 宿主
if [ -z "${BASH_VERSION:-}" ]; then
    echo "warp.sh: requires bash" >&2
    return 1 2>/dev/null || exit 1
fi

# ===== 安全加载 =====
if [ "${XMG_WARP_SH_LOADED:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi
XMG_WARP_SH_LOADED=1

# 依赖 os.sh（发行版 / init / 包管理器抽象）
if ! declare -F xmg_svc_supported >/dev/null 2>&1; then
    for _xmg_os_f in "${XMG_LIB_DIR:-/opt/xmg/lib}/os.sh" "$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/os.sh"; do
        if [ -r "$_xmg_os_f" ]; then
            # shellcheck source=/dev/null
            source "$_xmg_os_f"
            break
        fi
    done
    unset _xmg_os_f
fi

# 注意：xray.sh 必须「按需」加载，不能在模块加载期 source。
#   xray.sh 加载时会定型 XMG_INITD_DIR / XMG_XRAY_OPENRC_SCRIPT，并引入优先级
#   更高的 xmg_xray_get_bin；一旦在加载期引入，selftest 的内核探测就会从
#   xmg_xray_binary（认 XMG_XRAY_BIN_OVERRIDE）改走 get_bin 而失准。
_warp_load_xray_lib() {
    declare -F xmg_xray_restart_hard >/dev/null 2>&1 && return 0
    local _f=""
    for _f in "${XMG_LIB_DIR:-/opt/xmg/lib}/xray.sh" "$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/xray.sh"; do
        if [ -r "$_f" ]; then
            # shellcheck source=/dev/null
            source "$_f"
            declare -F xmg_xray_restart_hard >/dev/null 2>&1 && return 0
        fi
    done
    return 1
}

# XMG_MENU_LABEL: WARP 网络增强

# ===== 默认配置与路径 =====
XMG_WARP_DIR="${XMG_WARP_DIR:-${XMG_HOME:-/opt/xmg}/warp}"
XMG_WARP_ACCOUNT_FILE="${XMG_WARP_ACCOUNT_FILE:-$XMG_WARP_DIR/account.json}"
XMG_WARP_ENV_FILE="${XMG_WARP_ENV_FILE:-$XMG_WARP_DIR/warp.env}"
XMG_WARP_XRAY_OUTBOUND="${XMG_WARP_XRAY_OUTBOUND:-$XMG_WARP_DIR/xray_warp.json}"

# Cloudflare Anycast 官方端点
XMG_WARP_ENDPOINT_V6="${XMG_WARP_ENDPOINT_V6:-[2606:4700:d0::a29f:c001]:2408}"
XMG_WARP_ENDPOINT_V4="${XMG_WARP_ENDPOINT_V4:-162.159.192.1:2408}"
XMG_WARP_PEER_PUBKEY="${XMG_WARP_PEER_PUBKEY:-bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=}"

# ===== 安全加载必要依赖 (自包含) =====
_XMG_WARP_LIBDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 1. common.sh
if ! declare -F xmg_info >/dev/null 2>&1; then
    if [ -f "$_XMG_WARP_LIBDIR/common.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_WARP_LIBDIR/common.sh"
    elif [ -f "${XMG_LIB_DIR:-$XMG_HOME/lib}/common.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-$XMG_HOME/lib}/common.sh"
    fi
fi

# 2. detect.sh
if ! declare -F xmg_detect_network >/dev/null 2>&1; then
    if [ -f "$_XMG_WARP_LIBDIR/detect.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_WARP_LIBDIR/detect.sh"
    elif [ -f "${XMG_LIB_DIR:-$XMG_HOME/lib}/detect.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-$XMG_HOME/lib}/detect.sh"
    fi
fi

# 3. state.sh
if ! declare -F xmg_state_init >/dev/null 2>&1; then
    if [ -f "$_XMG_WARP_LIBDIR/state.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_WARP_LIBDIR/state.sh"
    elif [ -f "${XMG_LIB_DIR:-$XMG_HOME/lib}/state.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-$XMG_HOME/lib}/state.sh"
    fi
fi

# 4. render.sh
if ! declare -F xmg_render_config >/dev/null 2>&1; then
    if [ -f "$_XMG_WARP_LIBDIR/render.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_WARP_LIBDIR/render.sh"
    elif [ -f "${XMG_LIB_DIR:-$XMG_HOME/lib}/render.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-$XMG_HOME/lib}/render.sh"
    fi
fi
unset _XMG_WARP_LIBDIR

# ===== 依赖 common.sh 的兜底 =====

if ! declare -F xmg_info >/dev/null 2>&1; then
    xmg_info()  { printf '[INFO] %s\n' "$*"; }
fi
if ! declare -F xmg_warn >/dev/null 2>&1; then
    xmg_warn()  { printf '[WARN] %s\n' "$*" >&2; }
fi
if ! declare -F xmg_error >/dev/null 2>&1; then
    xmg_error() { printf '[ERROR] %s\n' "$*" >&2; }
fi
if ! declare -F xmg_pause >/dev/null 2>&1; then
    xmg_pause() {
        if [ -t 0 ]; then
            printf '\n按 Enter 返回...'
            read -r _ </dev/tty 2>/dev/null || read -r _ || true
        fi
    }
fi
if ! declare -F xmg_require_root >/dev/null 2>&1; then
    xmg_require_root() {
        if [ "$(id -u 2>/dev/null || echo 1)" != "0" ]; then
            xmg_error "此操作需要 root 特权"
            return 1
        fi
        return 0
    }
fi

# ===== JSON 解析安全兜底函数 =====

_xmg_warp_json_val() {
    local json="$1"
    local path="$2"

    if command -v jq >/dev/null 2>&1; then
        local jq_path="$path"
        [[ "$jq_path" =~ ^\. ]] || jq_path=".$jq_path"
        echo "$json" | jq -r "$jq_path // empty" 2>/dev/null || true
        return 0
    fi

    _xmg_warp_json_str "$json" "${path##*.}"
}

# 纯 Bash 零 fork 提取 JSON 文本（含片段）中首个指定字符串键值
_xmg_warp_json_str() {
    local text="$1" key="$2"
    local regex="\"$key\"[[:space:]]*:[[:space:]]*\"([^\"]*)\""
    if [[ "$text" =~ $regex ]]; then
        printf '%s\n' "${BASH_REMATCH[1]}"
    fi
    return 0
}

# ===== 凭据与 IP 清洗工具 =====

_xmg_warp_clean_ipv6() {
    local raw="$1"
    if [ -z "$raw" ]; then
        echo ""
        return 0
    fi
    local val="$raw"
    val="${val%%/*}"
    if [[ "$val" =~ ^\[(.*)\]:[0-9]+$ ]]; then
        val="${BASH_REMATCH[1]}"
    fi
    val="${val#\[}"
    val="${val%\]}"
    val="${val//[[:space:]]/}"
    if [[ "$val" =~ : ]] && [[ ! "$val" =~ [^0-9a-fA-F:] ]]; then
        echo "$val"
    else
        echo ""
    fi
}

# 严格校验 IPv6 字面量（字符集 + 组数 + hex 宽度 + 非法起止冒号 + IPv4 尾段）
#   历史脏数据会把 endpoint 端口拼在地址末尾（...:77fa:2408），这类地址字符集合法、
#   只有组数超标。旧判定用 ":[0-9]+$" 抓它，会把末组恰好全为数字的合法地址
#   （如 ...:9602:1234）一起误杀，导致每次 enable 都重注册、很快撞 CF 429。
_xmg_is_valid_ipv6() {
    local ip="${1:-}"
    [ -n "$ip" ] || return 1

    # 先校验并剥离 CIDR 后缀：wgcf 风格凭据写的是 ".../128"，
    # 不剥会被判非法，同时拒绝非法前缀如 /999、/、/abc、/08、/64/32
    if [[ "$ip" == */* ]]; then
        local _cidr_rest="${ip#*/}"
        ip="${ip%%/*}"
        [[ "$_cidr_rest" =~ ^(0|[1-9][0-9]{0,2})$ ]] || return 1
        [ "$_cidr_rest" -le 128 ] || return 1
    fi

    case "$ip" in
        *[!0-9a-fA-F:.]*) return 1 ;;
        *:::*) return 1 ;;
        *::*::*) return 1 ;;
    esac

    # 单冒号不得出现在开头或结尾（仅允许 "::" 起止）
    if [[ "$ip" == :* && "$ip" != ::* ]]; then return 1; fi
    if [[ "$ip" == *: && "$ip" != *:: ]]; then return 1; fi

    local has_dc=0 left="" right=""
    if [[ "$ip" == *"::"* ]]; then
        has_dc=1
        left="${ip%%::*}"
        right="${ip#*::}"
    else
        left="$ip"
        right=""
    fi

    local -a all_groups=() lparts=() rparts=()
    local IFS=':' p=""
    if [ -n "$left" ]; then
        read -r -a lparts <<< "$left"
        for p in "${lparts[@]}"; do
            [ -n "$p" ] || return 1
            all_groups+=("$p")
        done
    fi
    if [ -n "$right" ]; then
        read -r -a rparts <<< "$right"
        for p in "${rparts[@]}"; do
            [ -n "$p" ] || return 1
            all_groups+=("$p")
        done
    fi

    local total="${#all_groups[@]}" idx=0 units=0
    if [ "$total" -eq 0 ]; then
        # 仅 "::" 自身合法
        [ "$has_dc" -eq 1 ] && return 0
        return 1
    fi

    for ((idx = 0; idx < total; idx++)); do
        p="${all_groups[$idx]}"
        if [[ "$p" == *.* ]]; then
            # 仅允许出现在整个地址的最末段（且若存在 "::"，right 不得为空，否则形如 "1.2.3.4::"）
            [ "$idx" -eq $((total - 1)) ] || return 1
            if [ "$has_dc" -eq 1 ] && [ -z "$right" ]; then return 1; fi
            [[ "$p" =~ ^(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]] || return 1
            local o1="${BASH_REMATCH[1]}" o2="${BASH_REMATCH[2]}" o3="${BASH_REMATCH[3]}" o4="${BASH_REMATCH[4]}"
            [ "$o1" -le 255 ] && [ "$o2" -le 255 ] && [ "$o3" -le 255 ] && [ "$o4" -le 255 ] || return 1
            units=$((units + 2))
        else
            [[ "$p" =~ ^[0-9a-fA-F]{1,4}$ ]] || return 1
            units=$((units + 1))
        fi
    done

    if [ "$has_dc" -eq 1 ]; then
        [ "$units" -le 7 ] && return 0
        return 1
    fi
    [ "$units" -eq 8 ]
}

_xmg_warp_clean_ipv4() {
    local raw="$1"
    if [ -z "$raw" ]; then
        echo ""
        return 0
    fi
    local val="$raw"
    val="${val%%/*}"
    val="${val%%:0}"
    if [[ "$val" =~ :[0-9]+$ ]]; then
        val="${val%:[0-9]*}"
    fi
    val="${val//[[:space:]]/}"
    echo "$val"
}

# ===== WARP 隧道能力画像（单栈 / 双栈矩阵）=====
# 直接复用已由顶部加载的 lib/render.sh 中的 _xmg_warp_tunnel_profile 唯一真源，
# 消除双份实现与潜在逻辑漂移。

_xmg_warp_country_name() {
    local code="$1"
    case "$code" in
        SG) echo "新加坡 (SG)" ;;
        HK) echo "中国香港 (HK)" ;;
        JP) echo "日本 (JP)" ;;
        US) echo "美国 (US)" ;;
        KR) echo "韩国 (KR)" ;;
        TW) echo "中国台湾 (TW)" ;;
        GB|UK) echo "英国 (GB)" ;;
        DE) echo "德国 (DE)" ;;
        FR) echo "法国 (FR)" ;;
        NL) echo "荷兰 (NL)" ;;
        AU) echo "澳大利亚 (AU)" ;;
        CA) echo "加拿大 (CA)" ;;
        RU) echo "俄罗斯 (RU)" ;;
        IN) echo "印度 (IN)" ;;
        MY) echo "马来西亚 (MY)" ;;
        TH) echo "泰国 (TH)" ;;
        VN) echo "越南 (VN)" ;;
        PH) echo "菲律宾 (PH)" ;;
        ID) echo "印度尼西亚 (ID)" ;;
        *)  echo "${code:-未知}" ;;
    esac
}

# ===== 物理 VPS 原生地理与数据中心感知 =====

XMG_WARP_NATIVE_LOC=""
XMG_WARP_NATIVE_COLO=""

xmg_warp_detect_native_geo() {
    if [ -n "$XMG_WARP_NATIVE_LOC" ] && [ -n "$XMG_WARP_NATIVE_COLO" ]; then
        return 0
    fi

    if [ "${XMG_TEST_MODE:-0}" = "1" ]; then
        XMG_WARP_NATIVE_LOC="${XMG_MOCK_WARP_NATIVE_LOC:-SG}"
        XMG_WARP_NATIVE_COLO="${XMG_MOCK_WARP_NATIVE_COLO:-SIN}"
        return 0
    fi

    local fam
    fam="$(_xmg_warp_curl_family)"
    local curl_net=()
    [ -n "$fam" ] && curl_net=("$fam")

    local trace=""
    trace="$(curl "${curl_net[@]}" -sSL --connect-timeout 4 --max-time 6 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
    if [ -z "$trace" ] && [ -z "$fam" ]; then
        trace="$(curl -6 -sSL --connect-timeout 4 --max-time 6 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
    fi
    if [ -n "$trace" ]; then
        local _tline="" _tk="" _tv=""
        while IFS='=' read -r _tk _tv; do
            case "$_tk" in
                loc) XMG_WARP_NATIVE_LOC="${_tv//[[:space:]]/}" ;;
                colo) XMG_WARP_NATIVE_COLO="${_tv//[[:space:]]/}" ;;
            esac
        done <<< "$trace"
    fi

    if [ -z "$XMG_WARP_NATIVE_LOC" ]; then
        local ip_info=""
        ip_info="$(curl "${curl_net[@]}" -sSL --connect-timeout 4 --max-time 6 https://ipinfo.io/json 2>/dev/null || true)"
        if [ -z "$ip_info" ] && [ -z "$fam" ]; then
            ip_info="$(curl -6 -sSL --connect-timeout 4 --max-time 6 https://ipinfo.io/json 2>/dev/null || true)"
        fi
        if [ -n "$ip_info" ]; then
            XMG_WARP_NATIVE_LOC="$(_xmg_warp_json_str "$ip_info" "country")"
            XMG_WARP_NATIVE_COLO="DEFAULT"
        fi
    fi

    [ -n "$XMG_WARP_NATIVE_LOC" ] || XMG_WARP_NATIVE_LOC="UNKNOWN"
    [ -n "$XMG_WARP_NATIVE_COLO" ] || XMG_WARP_NATIVE_COLO="UNKNOWN"
    return 0
}

# ===== 网络栈与 curl 协议族参数检测 =====

_xmg_warp_curl_family() {
    if xmg_warp_is_ipv6_only; then
        echo "-6"
        return 0
    fi
    if [ "${XMG_MOCK_WARP_STACK:-${XMG_NET_STACK:-}}" = "ipv4_only" ]; then
        echo "-4"
        return 0
    fi
    if [ "${XMG_NET_IPV4:-0}" = "1" ] && [ "${XMG_NET_IPV6:-0}" = "0" ]; then
        echo "-4"
        return 0
    fi
    echo ""
}

# ===== IPv6 Endpoint 规范化 =====
# 确保 IPv6 对端端点始终为 [addr]:port，且端口 :0 修正为 :2408
_xmg_warp_norm_endpoint_v6() {
    local ep="${1:-}"
    ep="${ep//[[:space:]]/}"
    [ -n "$ep" ] || { echo ""; return 0; }

    # 已有方括号 [addr]:port
    if [[ "$ep" =~ ^\[([^]]+)\]:([0-9]+)$ ]]; then
        local h="${BASH_REMATCH[1]}" p="${BASH_REMATCH[2]}"
        [ "$p" = "0" ] && p="2408"
        printf '[%s]:%s\n' "$h" "$p"
        return 0
    fi
    # 仅有方括号 [addr]
    if [[ "$ep" =~ ^\[([^]]+)\]$ ]]; then
        printf '[%s]:2408\n' "${BASH_REMATCH[1]}"
        return 0
    fi
    # 无方括号但含冒号：可能是 addr:port（例如 2606:4700:d0::a29f:c001:2408 或 :0）或裸 IPv6
    if [[ "$ep" == *:* ]]; then
        local last="${ep##*:}"
        local head="${ep%:*}"
        # 若末尾是 :0 或 4位端口且前面仍含冒号（至少两组），且不是合法裸 :: 结尾
        if [[ "$last" =~ ^[0-9]+$ ]] && [[ "$head" == *:* ]] && { [ "$last" = "0" ] || [ "$last" = "2408" ] || [ "$last" = "500" ] || [ "$last" = "1701" ] || [ "$last" = "4500" ]; }; then
            [ "$last" = "0" ] && last="2408"
            printf '[%s]:%s\n' "$head" "$last"
            return 0
        fi
        printf '[%s]:2408\n' "$ep"
        return 0
    fi
    printf '%s\n' "$ep"
}

# ===== 确保宿主机网络栈变量 (XMG_NET_IPV4 / XMG_NET_IPV6) 已就绪 =====
_xmg_warp_ensure_net_detected() {
    if [ -n "${XMG_MOCK_WARP_STACK:-}" ]; then
        case "$XMG_MOCK_WARP_STACK" in
            ipv6_only) XMG_NET_IPV4=0; XMG_NET_IPV6=1 ;;
            ipv4_only) XMG_NET_IPV4=1; XMG_NET_IPV6=0 ;;
            dual_stack|dual) XMG_NET_IPV4=1; XMG_NET_IPV6=1 ;;
        esac
        return 0
    fi
    if [ -n "${XMG_NET_STACK:-}" ]; then
        case "$XMG_NET_STACK" in
            ipv6_only) XMG_NET_IPV4=0; XMG_NET_IPV6=1 ;;
            ipv4_only) XMG_NET_IPV4=1; XMG_NET_IPV6=0 ;;
            dual_stack|dual) XMG_NET_IPV4=1; XMG_NET_IPV6=1 ;;
        esac
        return 0
    fi
    if [ -z "${XMG_NET_IPV4:-}" ] || [ -z "${XMG_NET_IPV6:-}" ]; then
        if declare -F xmg_detect_network >/dev/null 2>&1; then
            xmg_detect_network >/dev/null 2>&1 || true
        fi
    fi
}

# ===== 判断 VPS 是否为纯 IPv6 (无公网 IPv4) =====

xmg_warp_is_ipv6_only() {
    if [ -n "${XMG_MOCK_WARP_STACK:-}" ]; then
        [ "$XMG_MOCK_WARP_STACK" = "ipv6_only" ]
        return $?
    fi

    if [ -n "${XMG_NET_STACK:-}" ]; then
        [ "$XMG_NET_STACK" = "ipv6_only" ]
        return $?
    fi

    if [ -n "${XMG_NET_IPV4:-}" ] && [ -n "${XMG_NET_IPV6:-}" ]; then
        [ "$XMG_NET_IPV4" = "0" ] && [ "$XMG_NET_IPV6" = "1" ]
        return $?
    fi

    if declare -F xmg_detect_network >/dev/null 2>&1; then
        local _sv4="${XMG_NET_IPV4:-}" _sv6="${XMG_NET_IPV6:-}"
        xmg_detect_network >/dev/null 2>&1 || true
        if [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; then
            return 0
        fi
        if [ "${XMG_NET_IPV4:-}" = "1" ]; then
            return 1
        fi
        # 仅在探测完全失败（0/0 或空）时恢复旧值
        [ -n "$_sv4" ] && XMG_NET_IPV4="$_sv4"
        [ -n "$_sv6" ] && XMG_NET_IPV6="$_sv6"
    fi

    if ! curl -4sSL --connect-timeout 2 --max-time 3 https://1.1.1.1 >/dev/null 2>&1; then
        if curl -6sSL --connect-timeout 2 --max-time 3 https://[2606:4700:4700::1111] >/dev/null 2>&1; then
            return 0
        fi
    fi

    return 1
}

# ===== Cloudflare Anycast 端点池本地低延迟优选 =====

# 解析 ping 输出，提取 "<整数丢包率>|<平均RTT_ms>"；100% 丢包或无法解析返回 1
_xmg_warp_parse_ping_stats() {
    local ping_out="${1:-}"
    local loss_raw="" loss="" rtt=""

    if [[ "$ping_out" =~ ([0-9]+(\.[0-9]+)?)%[[:space:]]*(packet[[:space:]]+loss|loss) ]]; then
        loss_raw="${BASH_REMATCH[1]}"
        # 使用 awk 做小数丢包判断并向上取整，防止 0.5%->0% 或 99.9%->99% / 100.0% 误判
        if awk -v l="$loss_raw" 'BEGIN { exit (l + 0 >= 100 ? 0 : 1) }' 2>/dev/null; then
            return 1
        fi
        loss="$(awk -v l="$loss_raw" 'BEGIN { v = int(l + 0); if (l + 0 > v) v++; print v }' 2>/dev/null || echo "")"
        [[ "$loss" =~ ^[0-9]+$ ]] && [ "$loss" -lt 100 ] || return 1
    elif [[ "$ping_out" =~ [[:space:]]is[[:space:]]alive! ]]; then
        loss="0"
    else
        return 1
    fi

    local _re_time='time[=<][[:space:]]*([0-9]+(\.[0-9]+)?)[[:space:]]*ms'
    local _re_alive='is[[:space:]]+alive![[:space:]]*\(([0-9]+(\.[0-9]+)?)[[:space:]]*ms\)'
    if [[ "$ping_out" =~ (min/avg/max|round-trip|rtt)[^=]*=[[:space:]]*[0-9.]+/([0-9.]+) ]]; then
        rtt="${BASH_REMATCH[2]}"
    elif [[ "$ping_out" =~ $_re_time ]]; then
        rtt="${BASH_REMATCH[1]}"
    elif [ "$loss" = "0" ] && [[ "$ping_out" =~ $_re_alive ]]; then
        rtt="${BASH_REMATCH[1]}"
    fi
    [ -n "$rtt" ] || return 1

    rtt="$(awk -v t="$rtt" 'BEGIN { printf "%.0f", t }' 2>/dev/null || echo "999")"
    [[ "$rtt" =~ ^[0-9]+$ ]] || rtt=999
    [ "$rtt" -le 0 ] && rtt=1
    printf '%s|%s\n' "$loss" "$rtt"
    return 0
}

xmg_warp_optimize_endpoint() {
    _xmg_warp_load_state || return 1
    [ "${XMG_TEST_MODE:-0}" = "1" ] || xmg_require_root || return 1
    xmg_info "正在探测当前 VPS 原生网络物理归属地与直连数据中心..."
    xmg_warp_detect_native_geo

    xmg_info "VPS 本地原生地区: $(_xmg_warp_country_name "$XMG_WARP_NATIVE_LOC") | 最佳直连机房: $XMG_WARP_NATIVE_COLO"
    xmg_info "正在对 Cloudflare 官方 Anycast 端点池进行本地低延迟优选..."

    # 允许通过参数/环境变量指定 WireGuard UDP 端口（Cloudflare 支持 2408/500/1701/4500）
    local req_port="${XMG_WARP_ENDPOINT_PORT:-}"
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --port)
                if [ "$#" -lt 2 ]; then
                    xmg_error "--port 需要指定端口号 (1-65535，Cloudflare 支持 2408/500/1701/4500)"
                    return 2
                fi
                req_port="$2"
                shift 2
                ;;
            --port=*)
                req_port="${1#--port=}"
                shift
                ;;
            *) shift ;;
        esac
    done
    local ep_port="2408"
    if [ -n "$req_port" ]; then
        if [[ "$req_port" =~ ^[0-9]+$ ]] && [ "$req_port" -ge 1 ] && [ "$req_port" -le 65535 ]; then
            ep_port="$req_port"
        else
            xmg_warn "非法端点端口 '$req_port'，回退默认 2408"
        fi
    fi

    if [ "${XMG_TEST_MODE:-0}" = "1" ]; then
        local mock_res="${XMG_MOCK_WARP_OPTIMIZED_EP:-}"
        if [ -z "$mock_res" ]; then
            if xmg_warp_is_ipv6_only; then
                mock_res="[2606:4700:d0::a29f:c001]:${ep_port}"
            else
                mock_res="162.159.193.1:${ep_port}"
            fi
        fi
        xmg_info "优选完成！选定最佳本地端点: $mock_res (延迟: 3ms)"

        if [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
            if xmg_warp_is_ipv6_only; then
                _xmg_warp_account_set_ep "endpoint_v6" "$mock_res"
            else
                _xmg_warp_account_set_ep "endpoint_v4" "$mock_res"
            fi
        fi

        echo "$mock_res"
        return 0
    fi

    local is_v6=0
    xmg_warp_is_ipv6_only && is_v6=1

    # 仅按主机 IP 去重探测延迟（ICMP ping / TCP 80 不区分 UDP 端口，避免同 IP 不同端口平局总选第一个）
    local candidate_hosts=()
    if [ "$is_v6" -eq 1 ]; then
        candidate_hosts=(
            "2606:4700:d0::a29f:c001"
            "2606:4700:d0::a29f:c002"
            "2606:4700:d0::a29f:c003"
            "2606:4700:d1::a29f:c001"
            "2606:4700:d1::a29f:c002"
        )
    else
        candidate_hosts=(
            "162.159.192.1"
            "162.159.193.1"
            "162.159.195.1"
            "188.114.96.1"
            "188.114.97.1"
            "188.114.98.1"
            "188.114.99.1"
        )
    fi

    local best_ep=""
    local best_loss=101
    local best_rtt=999999
    local host="" ep=""
    local has_ping=0
    if command -v ping >/dev/null 2>&1 || { [ "$is_v6" -eq 1 ] && command -v ping6 >/dev/null 2>&1; }; then
        has_ping=1
    fi

    for host in "${candidate_hosts[@]}"; do
        if [ "$is_v6" -eq 1 ]; then
            ep="[${host}]:${ep_port}"
        else
            ep="${host}:${ep_port}"
        fi
        local rtt="" ep_loss=100 is_tcp_fallback=0

        if [ "$has_ping" -eq 1 ]; then
            local -a ping_base=(ping -c 3 -W 1)
            [ "$is_v6" -eq 1 ] && ping_base=(ping -6 -c 3 -W 1)
            local ping_out="" stats=""
            ping_out="$("${ping_base[@]}" -i 0.2 "$host" 2>/dev/null || true)"
            if ! _xmg_warp_parse_ping_stats "$ping_out" >/dev/null 2>&1; then
                # BusyBox ping 不支持小数间隔 -i 0.2，自动回退无 -i 重试
                ping_out="$("${ping_base[@]}" "$host" 2>/dev/null || true)"
            fi
            if [ -z "$ping_out" ] && [ "$is_v6" -eq 1 ] && command -v ping6 >/dev/null 2>&1; then
                ping_out="$(ping6 -c 3 -W 1 -i 0.2 "$host" 2>/dev/null || true)"
                if ! _xmg_warp_parse_ping_stats "$ping_out" >/dev/null 2>&1; then
                    ping_out="$(ping6 -c 3 -W 1 "$host" 2>/dev/null || true)"
                fi
            fi
            if stats="$(_xmg_warp_parse_ping_stats "$ping_out")"; then
                IFS='|' read -r ep_loss rtt <<< "$stats"
            fi
        fi

        if [ -z "$rtt" ]; then
            local test_url="http://$host:80"
            if [ "$is_v6" -eq 1 ]; then
                test_url="http://[$host]:80"
            fi
            rtt="$(curl -s -o /dev/null -w "%{time_connect}\n" --connect-timeout 1 --max-time 2 "$test_url" 2>/dev/null || true)"
            if [ -n "$rtt" ] && [ "$rtt" != "0.000" ] && [ "$rtt" != "0.000000" ]; then
                rtt="$(awk -v t="$rtt" 'BEGIN { printf "%.0f", t * 1000 }' 2>/dev/null || echo "999")"
                [ "$rtt" -le 0 ] 2>/dev/null && rtt=1
                is_tcp_fallback=1
                [ "$has_ping" -eq 1 ] && ep_loss=1 || ep_loss=0
            else
                rtt=""
            fi
        fi

        if [ -n "$rtt" ] && [ "$rtt" -gt 0 ] && { [ "$ep_loss" -lt "$best_loss" ] || { [ "$ep_loss" -eq "$best_loss" ] && [ "$rtt" -lt "$best_rtt" ]; }; }; then
            best_loss="$ep_loss"
            best_rtt="$rtt"
            best_ep="$ep"
            if [ "$is_tcp_fallback" -eq 1 ]; then
                printf "  - 测试端点 %-36s: TCP探测 | 延迟 %4d ms [目前最优]\n" "$ep" "$rtt"
            else
                printf "  - 测试端点 %-36s: 丢包 %3d%% | 延迟 %4d ms [目前最优]\n" "$ep" "$ep_loss" "$rtt"
            fi
        elif [ -n "$rtt" ] && [ "$rtt" -gt 0 ]; then
            if [ "$is_tcp_fallback" -eq 1 ]; then
                printf "  - 测试端点 %-36s: TCP探测 | 延迟 %4d ms\n" "$ep" "$rtt"
            else
                printf "  - 测试端点 %-36s: 丢包 %3d%% | 延迟 %4d ms\n" "$ep" "$ep_loss" "$rtt"
            fi
        else
            printf "  - 测试端点 %-36s: 超时 / 不可达\n" "$ep"
        fi
    done

    if [ -z "$best_ep" ]; then
        if [ "$is_v6" -eq 1 ]; then
            best_ep="${XMG_WARP_ENDPOINT_V6%:*}:${ep_port}"
        else
            best_ep="${XMG_WARP_ENDPOINT_V4%:*}:${ep_port}"
        fi
        xmg_warn "端点探测未能获得更低延迟，使用默认端点: $best_ep"
    else
        xmg_info "优选完成！选定最佳本地端点: $best_ep (丢包: ${best_loss}%, 延迟: ${best_rtt}ms)"
    fi

    # 更新 account.json 中的端点 (若存在)
    if [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        if [ "$is_v6" -eq 1 ]; then
            _xmg_warp_account_set_ep "endpoint_v6" "$best_ep"
        else
            _xmg_warp_account_set_ep "endpoint_v4" "$best_ep"
        fi
    fi

    # 若 WARP 已处于启用状态（且非 auto_apply 内部调用），自动同步新端点到配置并重启 Xray
    if [ "${_XMG_WARP_IN_AUTO_APPLY:-0}" != "1" ] && [ "${XMG_TEST_MODE:-0}" != "1" ]; then
        if _xmg_warp_is_enabled; then
            xmg_info "检测到 WARP 已启用，正在将优选端点自动同步至 Xray 配置并重启生效..."
            if xmg_warp_enable global; then
                _xmg_warp_refresh_probe_cache || true
            else
                xmg_warn "自动同步端点失败，请检查上方报错或手动执行 xmg warp enable"
            fi
        fi
    fi

    echo "$best_ep"
    return 0
}

# 独立模块入口也必须以磁盘状态为基线，并保留调用方未提交的草稿。
_xmg_warp_load_state() {
    local -A pending=()
    local key=""
    for key in "${!XMG_STATE_STAGE[@]}"; do pending["$key"]="${XMG_STATE_STAGE[$key]}"; done
    if [ -f "$XMG_STATE_FILE" ]; then xmg_state_load || return 1; else xmg_state_init || return 1; fi
    for key in "${!pending[@]}"; do XMG_STATE["$key"]="${pending[$key]}"; done
}

# 统一判定 WARP 是否启用（优先尊重未提交草稿，其次以 state.env + warp.env 对账结果为准）
_xmg_warp_is_enabled() {
    if [ -n "${XMG_STATE_STAGE[WARP_ENABLED]+set}" ]; then
        [ "${XMG_STATE_STAGE[WARP_ENABLED]}" = "1" ]
        return $?
    fi
    local _en=0 _st="dual"
    _xmg_warp_read_local_state _en _st
    [ "$_en" -eq 1 ]
}

# 若路径是符号链接，解析为真实目标文件，避免原子 mv 破坏软链导致多份 config 分裂
_xmg_warp_resolve_cfg_target() {
    local p="${1:-}"
    [ -n "$p" ] && [ -L "$p" ] || { printf '%s' "$p"; return 0; }
    local real=""
    if command -v readlink >/dev/null 2>&1; then
        real="$(readlink -f "$p" 2>/dev/null || true)"
    fi
    if [ -n "$real" ]; then
        printf '%s' "$real"
    else
        printf '%s' "$p"
    fi
}

# 所有含私钥的文件先以 0600 创建，同目录原子替换；权限失败即失败。
_xmg_warp_write_private() {
    local target="$1" dir="" tmp=""
    dir="$(dirname "$target")"
    (umask 077; mkdir -p "$dir") && chmod 700 "$dir" || return 1
    tmp="$(umask 077; mktemp "${target}.tmp.XXXXXX")" || return 1
    if ! cat > "$tmp" || ! chmod 600 "$tmp" || ! mv -f "$tmp" "$target"; then
        rm -f "$tmp"
        return 1
    fi
}

# ===== Base64 client_id 解码为 WireGuard 3 字节保留字段 (reserved: [r0, r1, r2]) =====

_xmg_warp_decode_client_id() {
    local b64="${1:-}"
    if [ -z "$b64" ] || [ "$b64" = "null" ]; then
        echo "0 0 0"
        return 0
    fi

    # 1. 优先使用 Python3 (绝大多数现代 Linux 默认包含)
    if command -v python3 >/dev/null 2>&1; then
        local py_res=""
        py_res="$(python3 -c '
import base64, sys
try:
    b = base64.b64decode(sys.argv[1], validate=True)
    b = (b + bytes(3))[:3]
    print("%d %d %d" % tuple(b))
except (ValueError, TypeError):
    print("0 0 0")
' "$b64" 2>/dev/null || true)"
        if [ -n "$py_res" ]; then
            echo "$py_res"
            return 0
        fi
    fi

    # 2. 次选 base64 + od (POSIX 标准)
    if command -v base64 >/dev/null 2>&1 && command -v od >/dev/null 2>&1; then
        local hex=""
        hex="$(printf '%s' "$b64" | base64 -d 2>/dev/null | od -An -tx1 2>/dev/null | tr -s ' ' || true)"
        if [ -n "$hex" ]; then
            local h0="" h1="" h2=""
            read -r h0 h1 h2 _ <<< "$hex"
            if [ -n "$h0" ] && [ -n "$h1" ] && [ -n "$h2" ]; then
                printf '%d %d %d\n' "$((16#$h0))" "$((16#$h1))" "$((16#$h2))"
                return 0
            fi
        fi
    fi

    # 3. 次选 base64 + hexdump
    if command -v base64 >/dev/null 2>&1 && command -v hexdump >/dev/null 2>&1; then
        local hex=""
        hex="$(printf '%s' "$b64" | base64 -d 2>/dev/null | hexdump -v -e '/1 "%02x "' 2>/dev/null || true)"
        if [ -n "$hex" ]; then
            local h0="" h1="" h2=""
            read -r h0 h1 h2 _ <<< "$hex"
            if [ -n "$h0" ] && [ -n "$h1" ] && [ -n "$h2" ]; then
                printf '%d %d %d\n' "$((16#$h0))" "$((16#$h1))" "$((16#$h2))"
                return 0
            fi
        fi
    fi

    echo "0 0 0"
}

# ===== 标准化 Base64 编码 (解决 Xray RawURLEncoding 导致 CF 接口报 400 Invalid public key) =====

_xmg_warp_std_b64() {
    local val="$1"
    [ -n "$val" ] || return 0
    val="${val//-/+}"
    val="${val//_//}"
    while [ $(( ${#val} % 4 )) -ne 0 ]; do
        val="${val}="
    done
    echo "$val"
}

# 统一解析可用的 xray 内核二进制（兼容 xmg_xray_get_bin 与 xmg_xray_binary）
_xmg_warp_get_xray_bin() {
    local bin=""
    if declare -F xmg_xray_get_bin >/dev/null 2>&1; then
        bin="$(xmg_xray_get_bin 2>/dev/null || true)"
    fi
    if [ -z "$bin" ] && declare -F xmg_xray_binary >/dev/null 2>&1; then
        bin="$(xmg_xray_binary 2>/dev/null || true)"
    fi
    if [ -z "$bin" ] && command -v xray >/dev/null 2>&1; then
        bin="$(command -v xray)"
    fi
    if [ -z "$bin" ] && [ -x /usr/local/bin/xray ]; then
        bin="/usr/local/bin/xray"
    fi
    [ -n "$bin" ] && printf '%s\n' "$bin"
}

# 校验标准 Base64 编码的 32 字节 WireGuard 密钥（44 字符且严格字符集）
_xmg_warp_is_std_b64_key() {
    local k="${1:-}"
    [ "${#k}" -eq 44 ] && [[ "$k" =~ ^[A-Za-z0-9+/]{43}=$ ]]
}

# 纯 Bash URL 百分号编码（用于 SOCKS5 代理 URL 账号密码）
_xmg_warp_urlencode() {
    local LC_ALL=C s="${1:-}" out="" i=0 ch="" hex=""
    local len="${#s}"
    for ((i = 0; i < len; i++)); do
        ch="${s:i:1}"
        case "$ch" in
            [A-Za-z0-9._~-]) out+="$ch" ;;
            *)
                printf -v hex '%%%02X' "'$ch"
                out+="$hex"
                ;;
        esac
    done
    printf '%s' "$out"
}

# 从 account.json 提取合法的 3 字节 reserved 数组（输出 "r0 r1 r2"，缺失/null/空/非法返回 1）
_xmg_warp_extract_reserved_triple() {
    local raw="${1:-}"
    [ -n "$raw" ] || return 1
    if command -v jq >/dev/null 2>&1; then
        local jq_r=""
        jq_r="$(printf '%s' "$raw" | jq -r '
            if (.reserved | type) == "array" and (.reserved | length) >= 3
               and ([.reserved[:3][] | type == "number" and . >= 0 and . <= 255 and floor == .] | all)
            then .reserved[:3] | map(tostring) | join(" ")
            else empty end
        ' 2>/dev/null || true)"
        if [ -n "$jq_r" ]; then
            printf '%s\n' "$jq_r"
            return 0
        fi
        return 1
    fi
    local re='"reserved"[[:space:]]*:[[:space:]]*\[[[:space:]]*([0-9]+)[[:space:]]*,[[:space:]]*([0-9]+)[[:space:]]*,[[:space:]]*([0-9]+)[[:space:]]*\]'
    if [[ "$raw" =~ $re ]]; then
        local r0="${BASH_REMATCH[1]}" r1="${BASH_REMATCH[2]}" r2="${BASH_REMATCH[3]}"
        if [ "$r0" -le 255 ] && [ "$r1" -le 255 ] && [ "$r2" -le 255 ]; then
            printf '%s %s %s\n' "$r0" "$r1" "$r2"
            return 0
        fi
    fi
    return 1
}

# ===== 生成合法配对的 Curve25519 密钥对 =====

_xmg_warp_gen_keys() {
    if [ -n "${XMG_MOCK_WARP_PRIVKEY:-}" ]; then
        echo "${XMG_MOCK_WARP_PRIVKEY} ${XMG_MOCK_WARP_PUBKEY:-mockpubkey}"
        return 0
    fi

    local priv="" pub=""

    # 1. 优先通过 Xray 内核生成真实配对的 Curve25519 密钥对 (xray x25519)
    local xray_bin=""
    xray_bin="$(_xmg_warp_get_xray_bin)"

    if [ -n "$xray_bin" ] && [ -x "$xray_bin" ]; then
        local k_out=""
        k_out="$("$xray_bin" x25519 2>/dev/null || "$xray_bin" wg 2>/dev/null || true)"
        local _kl="" _klow="" _kv=""
        while IFS= read -r _kl; do
            _kl="${_kl%$'\r'}"
            _klow="${_kl,,}"
            if [ -z "$priv" ] && [[ "$_klow" =~ private[[:space:]]*key ]]; then
                _kv="${_kl#*:}"
                priv="${_kv//[[:space:]]/}"
            elif [ -z "$pub" ] && [[ "$_klow" =~ (public[[:space:]]*key|password) ]]; then
                _kv="${_kl#*:}"
                pub="${_kv//[[:space:]]/}"
            fi
        done <<< "$k_out"
        if [ -n "$priv" ] && [ -n "$pub" ]; then
            priv="$(_xmg_warp_std_b64 "$priv")"
            pub="$(_xmg_warp_std_b64 "$pub")"
            if _xmg_warp_is_std_b64_key "$priv" && _xmg_warp_is_std_b64_key "$pub"; then
                echo "$priv $pub"
                return 0
            fi
        fi
    fi

    # 2. 次选系统 openssl 原生命令生成 (所有主流 Linux 发行版均标配)
    if command -v openssl >/dev/null 2>&1; then
        local tmp_der=""
        tmp_der="$(umask 077; mktemp 2>/dev/null || true)"
        if [ -n "$tmp_der" ]; then
            if openssl genpkey -algorithm x25519 -outform DER -out "$tmp_der" 2>/dev/null; then
                priv="$(tail -c 32 "$tmp_der" 2>/dev/null | base64 2>/dev/null | tr -d '[:space:]' || true)"
                pub="$(openssl pkey -inform DER -in "$tmp_der" -pubout -outform DER 2>/dev/null | tail -c 32 2>/dev/null | base64 2>/dev/null | tr -d '[:space:]' || true)"
                rm -f "$tmp_der" 2>/dev/null || true
                priv="$(_xmg_warp_std_b64 "$priv")"
                pub="$(_xmg_warp_std_b64 "$pub")"
                if _xmg_warp_is_std_b64_key "$priv" && _xmg_warp_is_std_b64_key "$pub"; then
                    echo "$priv $pub"
                    return 0
                fi
            fi
            rm -f "$tmp_der" 2>/dev/null || true
        fi
    fi

    # 3. 次选系统 wg 工具 (wireguard-tools)
    if command -v wg >/dev/null 2>&1; then
        priv="$(wg genkey 2>/dev/null || true)"
        if [ -n "$priv" ]; then
            pub="$(echo "$priv" | wg pubkey 2>/dev/null || true)"
            priv="$(_xmg_warp_std_b64 "$priv")"
            pub="$(_xmg_warp_std_b64 "$pub")"
            if _xmg_warp_is_std_b64_key "$priv" && _xmg_warp_is_std_b64_key "$pub"; then
                echo "$priv $pub"
                return 0
            fi
        fi
    fi

    # 4. 次选 python3 cryptography 生成合法的 X25519 密钥对（兼容 <40.0 与 >=40.0）
    if command -v python3 >/dev/null 2>&1; then
        local py_keys=""
        py_keys="$(python3 -c '
import base64
try:
    from cryptography.hazmat.primitives.asymmetric import x25519
    from cryptography.hazmat.primitives import serialization
    k = x25519.X25519PrivateKey.generate()
    if hasattr(k, "private_bytes_raw"):
        priv = k.private_bytes_raw()
        pub = k.public_key().public_bytes_raw()
    else:
        priv = k.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw, serialization.NoEncryption())
        pub = k.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
    print(base64.b64encode(priv).decode(), base64.b64encode(pub).decode())
except Exception:
    pass
' 2>/dev/null || true)"
        if [ -n "$py_keys" ]; then
            read -r priv pub _ <<< "$py_keys"
            priv="$(_xmg_warp_std_b64 "$priv")"
            pub="$(_xmg_warp_std_b64 "$pub")"
            if _xmg_warp_is_std_b64_key "$priv" && _xmg_warp_is_std_b64_key "$pub"; then
                echo "$priv $pub"
                return 0
            fi
        fi
    fi

    xmg_error "生成合法的 WireGuard Curve25519 密钥对失败 (请确保已安装 xray, openssl 或 wg)"
    return 1
}

# ===== 注册 Cloudflare WARP 免费账号并持久化凭据 =====

_xmg_warp_register() {
    local force="${1:-0}"
    (umask 077; mkdir -p "$XMG_WARP_DIR") && chmod 700 "$XMG_WARP_DIR" || return 1

    # 若已存在凭据，且非强制重新注册，则核验凭据纯净度与 client_id
    if [ "$force" != "1" ] && [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        local _reg_raw="" cur_priv="" cur_v4="" cur_v6="" cur_res="" cur_cid=""
        _reg_raw="$(< "$XMG_WARP_ACCOUNT_FILE")" 2>/dev/null || true
        cur_priv="$(_xmg_warp_json_val "$_reg_raw" "private_key")"
        cur_v4="$(_xmg_warp_json_val "$_reg_raw" "address_v4")"
        cur_v6="$(_xmg_warp_json_val "$_reg_raw" "address_v6")"
        cur_cid="$(_xmg_warp_json_val "$_reg_raw" "client_id")"
        _xmg_warp_extract_reserved_triple "$_reg_raw" >/dev/null 2>&1 && cur_res="1"

        # 自愈校验 1: 若内网 IPv6 损坏（含中括号、或地址末尾被拼上端口），自动重新注册
        #   注意不能用 ":[0-9]+$" 判定端口污染 —— 合法 IPv6 末组也常是全数字
        if [ -n "$cur_v6" ]; then
            if [[ "$cur_v6" =~ \[ ]] || ! _xmg_is_valid_ipv6 "$cur_v6"; then
                xmg_warn "检测到旧 WARP 凭据内网 IP 受损或被历史 Endpoint 污染，自动重新注册纯净凭据..."
                force=1
            fi
        fi

        # 自愈校验 2: 核心保留字段自愈！若旧凭据缺失 reserved 或为全零且未记录 client_id，重新注册确保 Cloudflare 握手成功
        if [ "$force" != "1" ] && [ -z "$cur_res" ]; then
            xmg_warn "检测到旧 WARP 凭据缺失 WireGuard 3 字节保留标识 (reserved)，自动重新注册纯净凭据..."
            force=1
        fi

        if [ "$force" != "1" ] && [ -n "$cur_priv" ] && [ -n "$cur_v4" ]; then
            xmg_info "复用已有 WARP 账号凭据: $XMG_WARP_ACCOUNT_FILE"
            return 0
        fi
    fi

    local privkey="" pubkey="" keys=""
    keys="$(_xmg_warp_gen_keys)" || return 1
    read -r privkey pubkey _ <<< "$keys"

    local resp=""
    # 临时文件必须在两个分支外声明：mock 分支也会走到失败诊断，
    # 之前声明在 else 内，mock 失败时 set -u 会直接 unbound variable。
    local tmp_body="" tmp_err="" last_http="000" last_err="" first_err_body=""
    if [ -n "${XMG_MOCK_WARP_API_RESP:-}" ]; then
        resp="$XMG_MOCK_WARP_API_RESP"
    else
        xmg_info "正在向 Cloudflare 官方 API 注册免费 WARP 设备..."
        local cur_time=""
        cur_time="$(date -u +"%Y-%m-%dT%H:%M:%SZ" 2>/dev/null || true)"
        [ -n "$cur_time" ] || cur_time="2026-01-01T00:00:00Z"
        local req_body="{\"key\":\"$pubkey\",\"install_id\":\"\",\"fcm_token\":\"\",\"tos\":\"$cur_time\",\"model\":\"Linux\",\"type\":\"Android\",\"locale\":\"zh_CN\"}"

        local endpoints=(
            "https://api.cloudflareclient.com/v0a2158/reg"
            "https://api.cloudflareclient.com/v0a884/reg"
            "https://api.cloudflareclient.com/v0a1922/reg"
        )

        local net_fam
        net_fam="$(_xmg_warp_curl_family)"

        local attempts=("$net_fam")
        if [ -z "$net_fam" ] && [ "${XMG_NET_IPV6:-0}" = "1" ]; then
            attempts=("" "-6")
        fi

        tmp_body="$(umask 077; mktemp)" || return 1
        tmp_err="$(umask 077; mktemp)" || { rm -f "$tmp_body"; return 1; }

        local fam_opt="" ep_url=""
        for fam_opt in "${attempts[@]}"; do
            local curl_args=()
            [ -n "$fam_opt" ] && curl_args=("$fam_opt")

            for ep_url in "${endpoints[@]}"; do
                : > "$tmp_body"
                : > "$tmp_err"

                local http_code="000"
                http_code="$(curl "${curl_args[@]}" -sS -o "$tmp_body" -w "%{http_code}" \
                    --connect-timeout 8 --max-time 15 -X POST "$ep_url" \
                    -H "Content-Type: application/json; charset=UTF-8" \
                    -H "User-Agent: okhttp/3.12.1" \
                    -d "$req_body" 2>"$tmp_err")" || true
                [[ "$http_code" =~ ^[0-9]{3}$ ]] || http_code="000"

                if [ "$last_http" = "000" ] && [ "$http_code" != "000" ]; then
                    last_http="$http_code"
                    if [ -s "$tmp_body" ]; then
                        first_err_body="$(cat "$tmp_body" 2>/dev/null || true)"
                    fi
                fi
                if [[ "$http_code" =~ ^2[0-9]{2}$ ]] && [ -s "$tmp_body" ] && grep -q '"id"' "$tmp_body"; then
                    resp="$(cat "$tmp_body")"
                    break 2
                fi

                if [ -s "$tmp_err" ]; then
                    last_err="$(head -n 1 "$tmp_err" | tr -d '\r\n')"
                fi
            done
        done
    fi

    if [ -z "$resp" ] || [[ "$resp" != *'"id"'* ]]; then
        local cf_err_msg="" _err_src="$first_err_body"
        if [ -z "$_err_src" ] && [ "$last_http" = "000" ] && [ -s "$tmp_body" ]; then
            _err_src="$(cat "$tmp_body" 2>/dev/null || true)"
        fi
        if [ -n "$_err_src" ]; then
            cf_err_msg="$(printf '%s\n' "$_err_src" | grep -oE '"message"[[:space:]]*:[[:space:]]*"[^"]+"' 2>/dev/null | head -1 | cut -d'"' -f4 || true)"
            if [ -z "$cf_err_msg" ]; then
                cf_err_msg="$(printf '%s\n' "$_err_src" | grep -oE '"errors"[[:space:]]*:[[:space:]]*\[[^]]*\]' 2>/dev/null | head -1 || true)"
            fi
        fi

        if [ "$last_http" = "429" ]; then
            xmg_error "向 Cloudflare 注册账号失败: HTTP 429 请求频次超限 (Rate Limited)"
            xmg_warn "说明: 当前 IP 近期申请 Cloudflare WARP 设备数量已达官方上限"
        elif [ "$last_http" = "403" ]; then
            xmg_error "向 Cloudflare 注册账号失败: HTTP 403 访问被拦截 (Forbidden / Cloudflare 边缘安全防护)"
            xmg_warn "说明: 当前 VPS 机房 IP 被 Cloudflare 判定为数据中心风险流量"
        elif [ "$last_http" = "400" ]; then
            xmg_error "向 Cloudflare 注册账号失败: HTTP 400 请求被拒绝 (Bad Request)"
            [ -n "$cf_err_msg" ] && xmg_warn "Cloudflare 错误提示: $cf_err_msg"
        elif [ "$last_http" = "000" ]; then
            xmg_error "向 Cloudflare 注册账号失败: 网络连接超时或不可达 (HTTP 000)"
            [ -n "$last_err" ] && xmg_warn "底层报错: $last_err"
            if xmg_warp_is_ipv6_only; then
                xmg_warn "环境提示: 当前为纯 IPv6 VPS，请确保系统 DNS 能够解析 Cloudflare API 并具备 IPv6 外网连通性"
            fi
        else
            xmg_error "向 Cloudflare 注册账号失败: 响应异常 (HTTP $last_http)"
            [ -n "$cf_err_msg" ] && xmg_warn "提示: $cf_err_msg"
            [ -n "$last_err" ] && xmg_warn "详情: $last_err"
        fi

        xmg_warn "------------------------------------------------------------"
        xmg_warn "自愈指引: 若当前 VPS 机房受限无法在线注册，可选用以下方式一键解决:"
        xmg_warn "  1. 外部导入: 在本地电脑或未受限设备生成凭据，执行: xmg warp import <account.json>"
        xmg_warn "  2. 手动放置: 将有效凭据文件直接保存至 $XMG_WARP_ACCOUNT_FILE"
        xmg_warn "------------------------------------------------------------"
        if [ -n "$tmp_body" ]; then rm -f "$tmp_body" 2>/dev/null || true; fi
        if [ -n "$tmp_err" ]; then rm -f "$tmp_err" 2>/dev/null || true; fi
        return 1
    fi

    # 提取注册凭据前先清理临时文件（成功路径不再需要响应体）
    if [ -n "$tmp_body" ]; then rm -f "$tmp_body" 2>/dev/null || true; fi
    if [ -n "$tmp_err" ]; then rm -f "$tmp_err" 2>/dev/null || true; fi

    # 提取注册凭据（优先使用 jq 精准按路径解析，避免误命中顶层同名字段）
    local dev_id="" token="" addr_v4="" addr_v6="" peer_pub="" peer_ep_v4="" peer_ep_v6="" client_id=""
    if command -v jq >/dev/null 2>&1; then
        dev_id="$(printf '%s' "$resp" | jq -r '.id // empty' 2>/dev/null || true)"
        token="$(printf '%s' "$resp" | jq -r '.token // empty' 2>/dev/null || true)"
        addr_v4="$(printf '%s' "$resp" | jq -r '.config.interface.addresses.v4 // empty' 2>/dev/null || true)"
        addr_v6="$(printf '%s' "$resp" | jq -r '.config.interface.addresses.v6 // empty' 2>/dev/null || true)"
        peer_pub="$(printf '%s' "$resp" | jq -r '.config.peers[0].public_key // empty' 2>/dev/null || true)"
        peer_ep_v6="$(printf '%s' "$resp" | jq -r '.config.peers[0].endpoint.v6 // empty' 2>/dev/null || true)"
        peer_ep_v4="$(printf '%s' "$resp" | jq -r '.config.peers[0].endpoint.v4 // empty' 2>/dev/null || true)"
        client_id="$(printf '%s' "$resp" | jq -r '.config.client_id // .client_id // empty' 2>/dev/null || true)"
    else
        dev_id="$(_xmg_warp_json_val "$resp" ".id")"
        token="$(_xmg_warp_json_val "$resp" ".token")"

        local addr_block="${resp#*\"addresses\"}"
        addr_block="${addr_block%%\}*}"
        addr_v4="$(_xmg_warp_json_str "$addr_block" "v4")"
        addr_v6="$(_xmg_warp_json_str "$addr_block" "v6")"

        local peers_block="$resp"
        if [[ "$resp" == *'"peers"'* ]]; then
            peers_block="${resp#*\"peers\"}"
            peers_block="${peers_block%%\]*}"
        fi
        peer_pub="$(_xmg_warp_json_str "$peers_block" "public_key")"

        if [[ "$peers_block" == *"endpoint"* ]]; then
            local ep_block="${peers_block#*\"endpoint\"}"
            ep_block="${ep_block%%\}*}"
            peer_ep_v6="$(_xmg_warp_json_str "$ep_block" "v6")"
            peer_ep_v4="$(_xmg_warp_json_str "$ep_block" "v4")"
        fi

        client_id="$(_xmg_warp_json_val "$resp" ".config.client_id")"
        if [ -z "$client_id" ] || [ "$client_id" = "null" ]; then
            client_id="$(_xmg_warp_json_str "$resp" "client_id")"
        fi
    fi

    addr_v4="$(_xmg_warp_clean_ipv4 "$addr_v4")"
    addr_v6="$(_xmg_warp_clean_ipv6 "$addr_v6")"

    local r_bytes="" r0="0" r1="0" r2="0"
    r_bytes="$(_xmg_warp_decode_client_id "$client_id")"
    read -r r0 r1 r2 _ <<< "$r_bytes"
    [ -n "$r0" ] || r0="0"
    [ -n "$r1" ] || r1="0"
    [ -n "$r2" ] || r2="0"

    # 校验 Endpoint 合法性
    if [[ ! "$peer_ep_v6" =~ :[0-9]+$ ]]; then
        peer_ep_v6=""
    fi
    if [[ ! "$peer_ep_v4" =~ :[0-9]+$ ]]; then
        peer_ep_v4=""
    fi

    [ -n "$peer_pub" ] || peer_pub="$XMG_WARP_PEER_PUBKEY"
    [ -n "$peer_ep_v6" ] || peer_ep_v6="$XMG_WARP_ENDPOINT_V6"
    [ -n "$peer_ep_v4" ] || peer_ep_v4="$XMG_WARP_ENDPOINT_V4"

    peer_ep_v6="$(_xmg_warp_norm_endpoint_v6 "$peer_ep_v6")"
    if [[ "$peer_ep_v4" =~ :0$ ]]; then
        peer_ep_v4="${peer_ep_v4%:0}:2408"
    fi

    # 保存纯净凭据至 account.json (严格包含 client_id 与 reserved)
    mkdir -p "$(dirname "$XMG_WARP_ACCOUNT_FILE")"
    _xmg_warp_write_private "$XMG_WARP_ACCOUNT_FILE" <<EOF || return 1
{
  "device_id": "$dev_id",
  "token": "$token",
  "private_key": "$privkey",
  "public_key": "$pubkey",
  "address_v4": "$addr_v4",
  "address_v6": "$addr_v6",
  "peer_public_key": "$peer_pub",
  "endpoint_v6": "$peer_ep_v6",
  "endpoint_v4": "$peer_ep_v4",
  "client_id": "$client_id",
  "reserved": [$r0, $r1, $r2]
}
EOF

    _xmg_warp_env_set "WARP_DEV_ID=$dev_id" "WARP_ADDR_V4=$addr_v4" "WARP_ADDR_V6=$addr_v6" || return 1

    xmg_info "WARP 账号注册成功 (固定隧道内网 IPv4: $addr_v4${addr_v6:+, IPv6: $addr_v6}, 非公网出口 IP; 鉴权保留字段: [$r0, $r1, $r2])"
    return 0
}

# ===== 导入已有 WARP 凭据 (突破机房 IP 注册受限) =====

xmg_warp_import() {
    [ "${XMG_TEST_MODE:-0}" = "1" ] || xmg_require_root || return 1
    local src="${1:-}"

    if [ -z "$src" ]; then
        if [ -t 0 ]; then
            printf "请输入 WARP 账号凭据文件路径 (account.json): "
            read -r src || return 1
        else
            xmg_error "请指定待导入的 WARP account.json 路径"
            return 1
        fi
    fi

    if [ ! -f "$src" ]; then
        xmg_error "凭据文件不存在: $src"
        return 1
    fi

    if command -v jq >/dev/null 2>&1; then
        if ! jq -e 'type == "object"' "$src" >/dev/null 2>&1; then
            xmg_error "无效的凭据文件: 非合法 JSON 对象"
            return 1
        fi
    fi

    local priv_k cid src_raw=""
    src_raw="$(< "$src")" 2>/dev/null || true
    priv_k="$(_xmg_warp_json_val "$src_raw" "private_key")"
    if [ -z "$priv_k" ]; then
        xmg_error "无效的凭据文件: 缺少 private_key 字段"
        return 1
    fi

    local bak_acc="" had_bak=0
    if [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        bak_acc="$(umask 077; mktemp "${XMG_WARP_DIR}/.account.imp.XXXXXX" 2>/dev/null || true)"
        if [ -n "$bak_acc" ] && cp -p -- "$XMG_WARP_ACCOUNT_FILE" "$bak_acc" 2>/dev/null; then
            had_bak=1
        fi
    fi

    if ! _xmg_warp_write_private "$XMG_WARP_ACCOUNT_FILE" < "$src"; then
        [ "$had_bak" -eq 1 ] && rm -f -- "$bak_acc" 2>/dev/null || true
        return 1
    fi

    if ! _xmg_warp_extract_reserved_triple "$src_raw" >/dev/null 2>&1; then
        cid="$(_xmg_warp_json_val "$src_raw" "client_id")"
        if [ -n "$cid" ] && [ "$cid" != "null" ]; then
            local r_bytes r0="0" r1="0" r2="0"
            r_bytes="$(_xmg_warp_decode_client_id "$cid")"
            read -r r0 r1 r2 _ <<< "$r_bytes"
            [ -n "$r0" ] || r0="0"
            [ -n "$r1" ] || r1="0"
            [ -n "$r2" ] || r2="0"
            if command -v jq >/dev/null 2>&1; then
                local tmp_acc=""
                tmp_acc="$(umask 077; mktemp "${XMG_WARP_ACCOUNT_FILE}.tmp.XXXXXX")" || {
                    [ "$had_bak" -eq 1 ] && _xmg_warp_write_private "$XMG_WARP_ACCOUNT_FILE" < "$bak_acc" 2>/dev/null || true
                    [ "$had_bak" -eq 1 ] && rm -f -- "$bak_acc" 2>/dev/null || true
                    return 1
                }
                if jq ".reserved = [$r0, $r1, $r2]" "$XMG_WARP_ACCOUNT_FILE" > "$tmp_acc" 2>/dev/null \
                    && chmod 600 "$tmp_acc" && mv -f "$tmp_acc" "$XMG_WARP_ACCOUNT_FILE"; then
                    :
                else
                    rm -f "$tmp_acc" 2>/dev/null || true
                    [ "$had_bak" -eq 1 ] && _xmg_warp_write_private "$XMG_WARP_ACCOUNT_FILE" < "$bak_acc" 2>/dev/null || true
                    [ "$had_bak" -eq 1 ] && rm -f -- "$bak_acc" 2>/dev/null || true
                    return 1
                fi
            fi
        fi
    fi

    xmg_info "成功导入 WARP 账号凭据至: $XMG_WARP_ACCOUNT_FILE"
    if [ "${XMG_TEST_MODE:-0}" != "1" ] && _xmg_warp_is_enabled; then
        xmg_info "检测到 WARP 当前已启用，正在自动应用新凭据并重启 Xray..."
        if xmg_warp_enable global; then
            _xmg_warp_refresh_probe_cache || true
        else
            xmg_warn "自动应用新凭据失败，正在恢复原有凭据；可检查上方报错后重试"
            if [ "$had_bak" -eq 1 ]; then
                _xmg_warp_write_private "$XMG_WARP_ACCOUNT_FILE" < "$bak_acc" 2>/dev/null || true
            fi
            [ "$had_bak" -eq 1 ] && rm -f -- "$bak_acc" 2>/dev/null || true
            return 1
        fi
    fi
    [ "$had_bak" -eq 1 ] && rm -f -- "$bak_acc" 2>/dev/null || true
    return 0
}

# ===== Xray 原生 WireGuard 出站配置片段导出 =====

_xmg_warp_norm_stack() {
    case "${1:-dual}" in
        ipv4|v4|4) printf 'ipv4' ;;
        ipv6|v6|6) printf 'ipv6' ;;
        dual|both|v4v6|'') printf 'dual' ;;
        *) return 1 ;;
    esac
}

_xmg_warp_stack_label() {
    case "${1:-dual}" in
        ipv4) printf '仅 IPv4' ;;
        ipv6) printf '仅 IPv6' ;;
        *)    printf '双栈 (IPv4 优先)' ;;
    esac
}

_xmg_warp_get_stack() {
    local s=""
    if declare -F xmg_state_get >/dev/null 2>&1; then
        s="$(xmg_state_get WARP_STACK "" 2>/dev/null || true)"
    fi
    if [ -z "$s" ] && [ -r "$XMG_WARP_ENV_FILE" ]; then
        local _wk="" _wv=""
        while IFS='=' read -r _wk _wv || [ -n "$_wk" ]; do
            _wv="${_wv%$'\r'}"; _wv="${_wv//\"/}"; _wv="${_wv//[[:space:]]/}"
            if [ "$_wk" = "WARP_STACK" ] && [ -n "$_wv" ]; then
                s="$_wv"
                break
            fi
        done < "$XMG_WARP_ENV_FILE"
    fi
    _xmg_warp_norm_stack "${s:-dual}" 2>/dev/null || printf 'dual'
}

xmg_warp_export_xray_outbound() {
    local target_file="${1:-}" req_stack="${2:-}"
    if [ ! -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        _xmg_warp_register 0 || return 1
    fi

    _xmg_warp_get_account_vars || return 1
    local privkey="$WARP_ACC_PRIVKEY"
    local peer_pub="$WARP_ACC_PUBKEY"
    local raw_v4="$WARP_ACC_IPV4"
    local raw_v6="$WARP_ACC_IPV6"
    local endpoint="$WARP_ACC_ENDPOINT"
    local reserved_json="$WARP_ACC_RESERVED"

    local stack=""
    if [ -n "$req_stack" ]; then
        stack="$(_xmg_warp_norm_stack "$req_stack")" || {
            xmg_error "非法 WARP 地址栈: '$req_stack'（仅支持 ipv4 / ipv6 / dual）"
            return 2
        }
    else
        stack="$(_xmg_warp_get_stack)"
    fi

    local eff_pair="" addr_v4="" addr_v6=""
    if declare -F _xmg_warp_effective_addrs >/dev/null 2>&1; then
        eff_pair="$(_xmg_warp_effective_addrs "$stack" "$raw_v4" "$raw_v6")"
        addr_v4="${eff_pair%%|*}"
        addr_v6="${eff_pair#*|}"
    else
        case "$stack" in
            ipv4) addr_v4="$raw_v4"; addr_v6="" ;;
            ipv6) addr_v4=""; addr_v6="$raw_v6" ;;
            *)    addr_v4="$raw_v4"; addr_v6="$raw_v6" ;;
        esac
    fi

    if [ "$stack" = "ipv4" ] && [ -z "$addr_v4" ]; then
        xmg_error "WARP 账号缺少 IPv4 地址，无法启用仅 IPv4 栈（可改用 dual 或 ipv6）"
        return 1
    fi
    if [ "$stack" = "ipv6" ] && [ -z "$addr_v6" ]; then
        xmg_error "WARP 账号缺少 IPv6 地址，无法启用仅 IPv6 栈（可改用 dual 或 ipv4）"
        return 1
    fi

    # 隧道实际拥有哪些地址族，直接决定 allowedIPs / remoteDNS / targetStrategy
    _xmg_warp_ensure_net_detected
    local _host_v6_only=0
    xmg_warp_is_ipv6_only && _host_v6_only=1

    local _wprof="" w_allowed="" w_dns="" w_strat=""
    _wprof="$(_xmg_warp_tunnel_profile "$addr_v4" "$addr_v6" "$_host_v6_only")" || _wprof=""
    if [ -z "$_wprof" ]; then
        xmg_error "WARP 账号未提供任何可用地址（IPv4/IPv6 皆空），拒绝生成无承载能力的出站"
        return 1
    fi
    IFS='|' read -r w_allowed w_dns w_strat <<< "$_wprof" || true

    # address 只列真实分配到的地址族，空值拼出的 "/32" 会让内核直接拒绝启动
    local address_json=""
    [ -n "$addr_v4" ] && address_json="\"$addr_v4/32\""
    if [ -n "$addr_v6" ]; then
        if [ -n "$address_json" ]; then
            address_json="$address_json,\n      \"$addr_v6/128\""
        else
            address_json="\"$addr_v6/128\""
        fi
    fi

    local w_mtu="1280"
    if declare -F _xmg_warp_adaptive_mtu >/dev/null 2>&1; then
        w_mtu="$(_xmg_warp_adaptive_mtu "$endpoint")"
    fi

    local xray_json=""
    xray_json="$(cat <<EOF
{
  "tag": "warp-out",
  "protocol": "wireguard",
  "targetStrategy": "$w_strat",
  "settings": {
    "secretKey": "$privkey",
    "address": [
      $(printf '%b' "$address_json")
    ],
    "peers": [
      {
        "publicKey": "$peer_pub",
        "endpoint": "$endpoint",
        "keepAlive": 25,
        "allowedIPs": [
          $(printf '%b' "$w_allowed")
        ]
      }
    ],
    "reserved": $reserved_json,
    "noKernelTun": true,
    "mtu": $w_mtu,
    "remoteDNS": [
      $(printf '%b' "$w_dns")
    ]
  }
}
EOF
)"

    if [ -n "$target_file" ]; then
        _xmg_warp_write_private "$target_file" <<< "$xray_json" || return 1
        xmg_info "Xray WireGuard 出站配置片段已写入: $target_file (协议栈: $(_xmg_warp_stack_label "$stack"))"
    else
        echo "$xray_json"
    fi
}

# 智能精准定位系统当前 Xray 实际加载生效的配置文件路径
_xmg_warp_find_xray_config() {
    if [ -n "${XMG_XRAY_CONFIG:-}" ]; then
        echo "$XMG_XRAY_CONFIG"
        return 0
    fi

    if command -v pgrep >/dev/null 2>&1 || command -v ps >/dev/null 2>&1; then
        local proc_cmd=""
        # BusyBox ps 不支持 aux，退回 POSIX 的 -ef
        proc_cmd="$(ps aux 2>/dev/null | grep -E '[x]ray.*run.*-c' | head -1 || true)"
        if [ -z "$proc_cmd" ]; then
            proc_cmd="$(ps -ef 2>/dev/null | grep -E '[x]ray.*run.*-c' | head -1 || true)"
        fi
        if [ -n "$proc_cmd" ]; then
            local parsed_cfg=""
            if [[ "$proc_cmd" =~ (-c|-config)[[:space:]]+([^[:space:]]+) ]]; then
                parsed_cfg="${BASH_REMATCH[2]}"
            fi
            if [ -n "$parsed_cfg" ] && [ -f "$parsed_cfg" ]; then
                echo "$parsed_cfg"
                return 0
            fi
        fi
    fi

    if command -v systemctl >/dev/null 2>&1; then
        local svc_name="${XMG_XRAY_SERVICE:-xray}"
        local unit_exec=""
        unit_exec="$(systemctl cat "$svc_name" 2>/dev/null | grep -E '^ExecStart=' | tail -1 || true)"
        if [ -n "$unit_exec" ]; then
            local parsed_unit_cfg=""
            if [[ "$unit_exec" =~ (-c|-config)[[:space:]]+([^[:space:]]+) ]]; then
                parsed_unit_cfg="${BASH_REMATCH[2]}"
            fi
            if [ -n "$parsed_unit_cfg" ] && [ -f "$parsed_unit_cfg" ]; then
                echo "$parsed_unit_cfg"
                return 0
            fi
        fi
    fi

    local cand=""
    for cand in \
        "${XMG_HOME:-/opt/xmg}/xray/config.json" \
        "/opt/xmg/xray/config.json" \
        "/usr/local/etc/xray/config.json" \
        "/etc/xray/config.json"; do
        if [ -f "$cand" ]; then
            echo "$cand"
            return 0
        fi
    done

    echo "${XMG_HOME:-/opt/xmg}/xray/config.json"
}

_xmg_warp_backup_config() {
    local cfg="$1"
    [ -f "$cfg" ] || return 0
    local bak_dir=""
    if [ -n "${XMG_BACKUP_DIR:-}" ]; then
        bak_dir="$XMG_BACKUP_DIR"
    else
        bak_dir="${XMG_HOME:-/opt/xmg}/backups"
    fi
    (umask 077; mkdir -p "$bak_dir") && chmod 700 "$bak_dir" || return 1
    local bname="${cfg##*/}" bak_file=""
    bak_file="$(umask 077; mktemp "$bak_dir/${bname}.warp.bak.$(date +%Y%m%d%H%M%S).XXXXXX")" || return 1
    if ! cat "$cfg" > "$bak_file" || ! chmod 600 "$bak_file"; then rm -f "$bak_file"; return 1; fi

    local keep="${XMG_BACKUP_KEEP:-5}"
    case "$keep" in ''|*[!0-9]*) keep=5 ;; esac
    if [ "$keep" -gt 0 ]; then
        local -a wbaks=()
        local _wf=""
        for _wf in "$bak_dir/${bname}".warp.bak.*; do
            [ -f "$_wf" ] && wbaks+=("$_wf")
        done
        local wtotal="${#wbaks[@]}"
        if [ "$wtotal" -gt "$keep" ]; then
            local wdel=$((wtotal - keep)) widx=0
            while [ "$widx" -lt "$wdel" ]; do
                rm -f "${wbaks[$widx]}" 2>/dev/null || true
                widx=$((widx + 1))
            done
        fi
    fi

    echo "$bak_file"
}

# ===== 辅助: 纯 Bash 安全更新 account.json 端点与 warp.env 键值（零 sed -i，保持 0600 权限）=====
_xmg_warp_account_set_ep() {
    local key="$1" ep="$2"
    [ -f "$XMG_WARP_ACCOUNT_FILE" ] || return 0
    if command -v jq >/dev/null 2>&1; then
        local _jq_out=""
        if _jq_out="$(jq --arg k "$key" --arg v "$ep" '.[$k] = $v' "$XMG_WARP_ACCOUNT_FILE" 2>/dev/null)" && [ -n "$_jq_out" ]; then
            _xmg_warp_write_private "$XMG_WARP_ACCOUNT_FILE" <<< "$_jq_out"
            return $?
        fi
    fi
    local _raw="" _out="" _esc_ep="$ep"
    _esc_ep="${_esc_ep//\\/\\\\}"
    _esc_ep="${_esc_ep//\"/\\\"}"
    _raw="$(< "$XMG_WARP_ACCOUNT_FILE")" 2>/dev/null || return 1
    local _re="(\"${key}\"[[:space:]]*:[[:space:]]*\")[^\"]*(\")"
    if [[ "$_raw" =~ $_re ]]; then
        # 用前后缀切片代替 ${var/pat/rep}，避免 Bash 5.2+ patsub_replacement 展开 '&'
        local _match="${BASH_REMATCH[0]}"
        local _pre="${_raw%%"$_match"*}"
        local _suf="${_raw#*"$_match"}"
        _out="${_pre}${BASH_REMATCH[1]}${_esc_ep}${BASH_REMATCH[2]}${_suf}"
    elif [[ "$_raw" =~ ^(.*)[}]([[:space:]]*)$ ]]; then
        local _head="${BASH_REMATCH[1]}" _tail="${BASH_REMATCH[2]}"
        local _trim="${_head%"${_head##*[![:space:]]}"}"
        if [[ "$_trim" == *"{" ]]; then
            _out="${_trim}"$'\n'"  \"${key}\": \"${_esc_ep}\""$'\n'"}${_tail}"
        else
            _out="${_trim},"$'\n'"  \"${key}\": \"${_esc_ep}\""$'\n'"}${_tail}"
        fi
    else
        _out="$_raw"
    fi
    _xmg_warp_write_private "$XMG_WARP_ACCOUNT_FILE" <<< "$_out"
}

# 恢复一次启停操作开始前的状态暂存区和内存状态。
_xmg_warp_restore_stage_snapshot() {
    local snapshot_name="$1" key
    local -n snapshot_ref="$snapshot_name"
    XMG_STATE_STAGE=()
    xmg_state_load >/dev/null 2>&1 || true
    for key in "${!snapshot_ref[@]}"; do
        XMG_STATE_STAGE["$key"]="${snapshot_ref[$key]}"
        XMG_STATE["$key"]="${snapshot_ref[$key]}"
    done
}

_xmg_warp_abort_transaction() {
    local cfg="$1" config_snapshot="$2" state_file="$3" state_snapshot="$4" state_existed="$5"
    local env_file="$6" env_snapshot="$7" env_existed="$8" config_existed="$9" stage_snapshot="${10}"
    local out_file="${11:-}" out_snapshot="${12:-}" out_existed="${13:-}"
    _xmg_warp_restore_file "$cfg" "$config_snapshot" "$config_existed" 2>/dev/null || true
    _xmg_warp_restore_file "$state_file" "$state_snapshot" "$state_existed" 2>/dev/null || true
    _xmg_warp_restore_file "$env_file" "$env_snapshot" "$env_existed" 2>/dev/null || true
    if [ -n "$out_file" ] && [ -n "$out_snapshot" ] && [ -n "$out_existed" ]; then
        _xmg_warp_restore_file "$out_file" "$out_snapshot" "$out_existed" 2>/dev/null || true
    fi
    _xmg_warp_restore_stage_snapshot "$stage_snapshot"
    rm -f "$config_snapshot" "$state_snapshot" "$env_snapshot" ${out_snapshot:+"$out_snapshot"} 2>/dev/null || true
    rmdir "${config_snapshot%/*}" 2>/dev/null || true
}

_xmg_warp_snapshot_file() {
    local path="$1" snapshot="$2"
    if [ -f "$path" ]; then
        (umask 077; cat "$path" > "$snapshot") && chmod 600 "$snapshot" || return 1
        printf present
    else
        printf absent
    fi
}

_xmg_warp_restore_file() {
    local path="$1" snapshot="$2" existed="$3"
    if [ "$existed" = present ]; then
        _xmg_warp_write_private "$path" < "$snapshot"
    else
        rm -f "$path"
    fi
}

_xmg_warp_env_set() {
    local env_file="$XMG_WARP_ENV_FILE" env_dir tmp
    env_dir="$(dirname "$env_file")"
    (umask 077; mkdir -p "$env_dir") && chmod 700 "$env_dir" || return 1
    tmp="$(umask 077; mktemp "${env_file}.tmp.XXXXXX")" || return 1
    local -A _updates=()
    local -a _order=()
    local _kv="" _k="" _v="" _line="" _lk="" _out="" _nl=$'\n'
    for _kv in "$@"; do
        _k="${_kv%%=*}"
        _v="${_kv#*=}"
        if [[ ! "$_k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || [[ "$_v" == *$'\n'* || "$_v" == *$'\r'* ]]; then
            rm -f "$tmp"
            return 1
        fi
        _updates["$_k"]="$_v"
        _order+=("$_k")
    done
    if [ -f "$env_file" ]; then
        while IFS= read -r _line || [ -n "$_line" ]; do
            _lk="${_line%%=*}"
            if [ -n "$_lk" ] && [ -n "${_updates[$_lk]+set}" ]; then continue; fi
            [ -n "$_line" ] && _out="${_out}${_line}${_nl}"
        done < "$env_file"
    fi
    for _k in "${_order[@]}"; do _out="${_out}${_k}=${_updates[$_k]}${_nl}"; done
    if ! printf '%s' "$_out" > "$tmp" || ! chmod 600 "$tmp" 2>/dev/null || ! mv -f "$tmp" "$env_file"; then
        rm -f "$tmp" 2>/dev/null || true
        return 1
    fi
    return 0
}

# ===== 辅助: 从 account.json 提取账号变量（纯 Bash 单次内存读取，零外部子进程）=====
_xmg_warp_get_account_vars() {
    [ -f "$XMG_WARP_ACCOUNT_FILE" ] || return 1
    local acc_raw=""
    acc_raw="$(< "$XMG_WARP_ACCOUNT_FILE")" 2>/dev/null || return 1
    local privkey="" addr_v4="" addr_v6="" peer_pub="" ep_v6="" ep_v4="" reserved_json=""
    privkey="$(_xmg_warp_json_val "$acc_raw" "private_key")"
    addr_v4="$(_xmg_warp_json_val "$acc_raw" "address_v4")"
    addr_v6="$(_xmg_warp_json_val "$acc_raw" "address_v6")"
    peer_pub="$(_xmg_warp_json_val "$acc_raw" "peer_public_key")"
    ep_v6="$(_xmg_warp_json_val "$acc_raw" "endpoint_v6")"
    ep_v4="$(_xmg_warp_json_val "$acc_raw" "endpoint_v4")"
    local res_triple=""
    if res_triple="$(_xmg_warp_extract_reserved_triple "$acc_raw")"; then
        local r0="0" r1="0" r2="0"
        read -r r0 r1 r2 _ <<< "$res_triple"
        reserved_json="[${r0:-0}, ${r1:-0}, ${r2:-0}]"
    else
        local c_id=""
        c_id="$(_xmg_warp_json_val "$acc_raw" "client_id")"
        if [ -n "$c_id" ] && [ "$c_id" != "null" ]; then
            local rb="" r0="0" r1="0" r2="0"
            rb="$(_xmg_warp_decode_client_id "$c_id")"
            read -r r0 r1 r2 _ <<< "$rb"
            reserved_json="[$r0, $r1, $r2]"
        else
            reserved_json="[0, 0, 0]"
        fi
    fi

    addr_v4="$(_xmg_warp_clean_ipv4 "$addr_v4")"
    addr_v6="$(_xmg_warp_clean_ipv6 "$addr_v6")"
    [ -n "$peer_pub" ] || peer_pub="$XMG_WARP_PEER_PUBKEY"

    local endpoint=""
    if xmg_warp_is_ipv6_only; then
        endpoint="$(_xmg_warp_norm_endpoint_v6 "${ep_v6:-$XMG_WARP_ENDPOINT_V6}")"
        # 防止导入的 account.json 中 endpoint_v6 含双栈域名（如 engage.cloudflareclient.com:2408）或 IPv4 被误包成非法地址
        if [[ "$endpoint" =~ ^\[([^]]+)\]:([0-9]+)$ ]]; then
            local _v6_host="${BASH_REMATCH[1]}" _v6_port="${BASH_REMATCH[2]}"
            if ! _xmg_is_valid_ipv6 "$_v6_host"; then
                [[ "$_v6_port" =~ ^[0-9]+$ ]] && [ "$_v6_port" -gt 0 ] || _v6_port="2408"
                endpoint="${XMG_WARP_ENDPOINT_V6%:*}:${_v6_port}"
            fi
        else
            endpoint="$XMG_WARP_ENDPOINT_V6"
        fi
    else
        endpoint="${ep_v4:-$XMG_WARP_ENDPOINT_V4}"
        if [[ "$endpoint" =~ :0$ ]]; then
            endpoint="${endpoint%:0}:2408"
        fi
        # 纯 IPv4 / 双栈避免域名在 dns.queryStrategy=UseIP 下解析为 AAAA 导致 network is unreachable
        case "$endpoint" in
            engage.cloudflareclient.com:*)
                local _ep_port="${endpoint##*:}"
                [[ "$_ep_port" =~ ^[0-9]+$ ]] && [ "$_ep_port" -gt 0 ] || _ep_port="2408"
                endpoint="${XMG_WARP_ENDPOINT_V4%:*}:${_ep_port}"
                ;;
        esac
    fi

    WARP_ACC_PRIVKEY="$privkey"
    WARP_ACC_PUBKEY="$peer_pub"
    WARP_ACC_IPV4="$addr_v4"
    WARP_ACC_IPV6="$addr_v6"
    WARP_ACC_ENDPOINT="$endpoint"
    WARP_ACC_RESERVED="$reserved_json"
    return 0
}

# ===== YouTube Premium 送中检测与自动规避 =====
# 纯文本解析器（便于单元测试覆盖英文/中文不可用提示、countryCode=CN、正常地区及异常 HTTP）
# 输出: <status>|<country>|<detail>
# 返回: 0=clean, 10=cn(送中), 1=unknown
_xmg_warp_parse_yt_premium_html() {
    local http_code="${1:-000}" body="${2:-}"
    if [ -z "$body" ] || [ "$http_code" = "000" ] || [ "$http_code" = "429" ]; then
        printf 'unknown||http=%s\n' "$http_code"
        return 1
    fi
    case "$http_code" in
        5*) printf 'unknown||http=%s\n' "$http_code"; return 1 ;;
    esac

    local low="${body,,}"
    local cc=""
    if [[ "$body" =~ \"countryCode\"[[:space:]]*:[[:space:]]*\"([A-Z]{2})\" ]]; then
        cc="${BASH_REMATCH[1]}"
    elif [[ "$body" =~ \"GL\"[[:space:]]*:[[:space:]]*\"([A-Z]{2})\" ]]; then
        cc="${BASH_REMATCH[1]}"
    elif [[ "$body" =~ \"gl\"[[:space:]]*:[[:space:]]*\"([a-zA-Z]{2})\" ]]; then
        cc="${BASH_REMATCH[1]^^}"
    fi

    if [[ "$low" == *"youtube premium is not available in your country"* ]] \
        || { [[ "$low" == *"not available in your country"* ]] && [[ "$low" == *"premium"* ]]; } \
        || [[ "$body" == *"尚未在您所在的国家/地区推出"* ]] \
        || [[ "$body" == *"在您所在的国家/地区不可用"* ]] \
        || [[ "$body" == *"目前无法在您所在的国家/地区使用"* ]] \
        || [[ "$body" == *"Premium 在您所在的国家"* ]]; then
        printf 'cn|%s|premium_unavailable\n' "${cc:-CN}"
        return 10
    fi

    if [ "$cc" = "CN" ]; then
        printf 'cn|CN|country_code_cn\n'
        return 10
    fi

    if [ "$http_code" = "200" ]; then
        if [ -n "$cc" ] \
            || [[ "$low" == *"get youtube premium"* ]] \
            || [[ "$low" == *"try it free"* ]] \
            || [[ "$low" == *"youtube premium"* && "$low" == *"offer"* ]] \
            || [[ "$low" == *"premium_branding"* ]]; then
            printf 'clean|%s|available\n' "${cc:-OK}"
            return 0
        fi
    fi

    printf 'unknown|%s|http=%s\n' "$cc" "$http_code"
    return 1
}

_xmg_warp_check_youtube_premium() {
    local proxy_url="${1:-}"
    local ua="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    if [ "${XMG_TEST_MODE:-0}" = "1" ]; then
        if [ -n "${XMG_MOCK_YT_PREMIUM_BODY+set}" ]; then
            _xmg_warp_parse_yt_premium_html "${XMG_MOCK_YT_PREMIUM_CODE:-200}" "${XMG_MOCK_YT_PREMIUM_BODY}"
            return $?
        fi
        if [ -n "${XMG_MOCK_YT_PREMIUM_STATUS+set}" ]; then
            printf '%s\n' "$XMG_MOCK_YT_PREMIUM_STATUS"
            case "${XMG_MOCK_YT_PREMIUM_STATUS%%|*}" in
                clean) return 0 ;;
                cn)    return 10 ;;
                *)     return 1 ;;
            esac
        fi
    fi

    local -a curl_args=()
    [ -n "$proxy_url" ] && curl_args=(-x "$proxy_url")
    local tmp_body="" http_code="000" body="" rc=0
    tmp_body="$(umask 077; mktemp)" || { printf 'unknown||mktemp_failed\n'; return 1; }
    http_code="$(curl "${curl_args[@]}" -sSL -A "$ua" \
        -H "Accept-Language: en-US,en;q=0.9" \
        -H "Cookie: CONSENT=YES+cb.20210328-17-p0.en+FX+417" \
        --connect-timeout 5 --max-time 10 \
        -o "$tmp_body" -w "%{http_code}" \
        "https://www.youtube.com/premium" 2>/dev/null)" || true
    [[ "$http_code" =~ ^[0-9]{3}$ ]] || http_code="000"
    body="$(cat "$tmp_body" 2>/dev/null || true)"
    rm -f -- "$tmp_body" 2>/dev/null || true
    _xmg_warp_parse_yt_premium_html "$http_code" "$body" || rc=$?
    return "$rc"
}

# 选择真正走 WARP 隧道的本地探测代理 URL。
# 分流模式下主 Xray 的 SOCKS 对 cloudflare/youtube/google 等非预设域名走 direct，
# 必须改用临时 WireGuard 探测实例才能反映真实 WARP 出口。
# 用法: _xmg_warp_select_probe_proxy <out_url_var> <out_used_eph_var>
_xmg_warp_select_probe_proxy() {
    local _out_url="$1" _out_eph="$2" _url="" _eph=0
    if _xmg_warp_is_split_active_ro; then
        if [ -f "$XMG_WARP_ACCOUNT_FILE" ] && _xmg_warp_start_ephemeral_socks 2>/dev/null; then
            _url="$_XMG_WARP_EPHEMERAL_URL"
            _eph=1
        fi
    else
        _url="$(_xmg_warp_local_socks_proxy_url 2>/dev/null || true)"
        if [ -z "$_url" ] && [ -f "$XMG_WARP_ACCOUNT_FILE" ] && _xmg_warp_start_ephemeral_socks 2>/dev/null; then
            _url="$_XMG_WARP_EPHEMERAL_URL"
            _eph=1
        fi
    fi
    printf -v "$_out_url" '%s' "$_url"
    printf -v "$_out_eph" '%s' "$_eph"
    [ -n "$_url" ]
}

# 探测当前 WARP 出口是否被 YouTube Premium 判定为送中 IP；若是则尝试轮换端点/重注册规避
_xmg_warp_ensure_clean_ip() (
    local _clean_bak_acc=""
    trap '_xmg_warp_stop_ephemeral_socks; [ -n "$_clean_bak_acc" ] && rm -f -- "$_clean_bak_acc" 2>/dev/null || true' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    local max_retry="${1:-${XMG_WARP_CLEAN_MAX_RETRY:-3}}"
    [[ "$max_retry" =~ ^[0-9]+$ ]] || max_retry=3
    [ "$max_retry" -le 5 ] || max_retry=5

    local attempt=0 yt_res="" yt_st="" yt_cc="" yt_why="" yt_rc=0
    local bak_acc="" had_bak=0
    if [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        bak_acc="$(umask 077; mktemp "${XMG_WARP_DIR}/.account.bak.XXXXXX" 2>/dev/null || true)"
        if [ -n "$bak_acc" ] && cp -p -- "$XMG_WARP_ACCOUNT_FILE" "$bak_acc" 2>/dev/null; then
            had_bak=1
            _clean_bak_acc="$bak_acc"
        fi
    fi

    _probe_once() {
        local p_url="" used_eph=0 res="" r=0
        if [ "${XMG_TEST_MODE:-0}" = "1" ]; then
            res="$(_xmg_warp_check_youtube_premium "")" || r=$?
            printf '%s\n' "$res"
            return "$r"
        fi
        _xmg_warp_select_probe_proxy p_url used_eph || {
            if _xmg_warp_is_split_active_ro; then
                printf 'unknown||split_mode_no_ephemeral_proxy\n'
            else
                printf 'unknown||no_local_proxy\n'
            fi
            return 1
        }
        res="$(_xmg_warp_check_youtube_premium "$p_url")" || r=$?
        [ "$used_eph" -eq 1 ] && _xmg_warp_stop_ephemeral_socks
        printf '%s\n' "$res"
        return "$r"
    }

    local -a alt_v4_eps=(
        "162.159.193.1:500"
        "188.114.96.1:1701"
        "188.114.97.1:4500"
        "162.159.195.1:2408"
    )
    local -a alt_v6_eps=(
        "[2606:4700:d0::a29f:c002]:500"
        "[2606:4700:d1::a29f:c001]:1701"
        "[2606:4700:d1::a29f:c002]:4500"
    )

    while true; do
        yt_rc=0
        yt_res="$(_probe_once)" || yt_rc=$?
        IFS='|' read -r yt_st yt_cc yt_why <<< "$yt_res"

        if [ "$yt_st" = "clean" ]; then
            xmg_info "YouTube Premium 检测通过：非送中 IP (地区: ${yt_cc:-OK})"
            [ "$had_bak" -eq 1 ] && rm -f -- "$bak_acc" 2>/dev/null || true
            return 0
        fi
        if [ "$yt_st" = "unknown" ]; then
            xmg_warn "未能确认 YouTube Premium 地区状态 (${yt_why:-unknown})，保留当前 WARP 凭据"
            [ "$had_bak" -eq 1 ] && rm -f -- "$bak_acc" 2>/dev/null || true
            return 0
        fi

        if [ "$attempt" -ge "$max_retry" ]; then
            xmg_warn "警告：连续检测到疑似送中 IP (YouTube Premium 不可用, 地区: ${yt_cc:-CN})！"
            xmg_warn "已达最大重试次数 ($max_retry)。可稍后执行 xmg warp rekey / xmg warp optimize 或导入干净凭据: xmg warp import <account.json>"
            [ "$had_bak" -eq 1 ] && rm -f -- "$bak_acc" 2>/dev/null || true
            return 10
        fi

        attempt=$((attempt + 1))
        xmg_warn "检测到当前 WARP 出口为送中 IP (YouTube Premium 不可用, 地区: ${yt_cc:-CN})，正在尝试规避 ($attempt/$max_retry)..."

        # 前两次轮换不同 Anycast 网段与 UDP 端口（不消耗注册 API 频次），之后重注册新凭据
        if [ "$attempt" -le 2 ] && [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
            local _ei=$((attempt - 1))
            if xmg_warp_is_ipv6_only; then
                _xmg_warp_account_set_ep "endpoint_v6" "${alt_v6_eps[$((_ei % ${#alt_v6_eps[@]}))]}"
            else
                _xmg_warp_account_set_ep "endpoint_v4" "${alt_v4_eps[$((_ei % ${#alt_v4_eps[@]}))]}"
            fi
        else
            if ! _xmg_warp_register 1; then
                xmg_warn "重新注册 WARP 凭据失败（可能触发 Cloudflare 429 限频），恢复原有可用凭据"
                [ "$had_bak" -eq 1 ] && cp -p -- "$bak_acc" "$XMG_WARP_ACCOUNT_FILE" 2>/dev/null || true
                [ "$had_bak" -eq 1 ] && rm -f -- "$bak_acc" 2>/dev/null || true
                return 10
            fi
        fi

        if [ "${XMG_TEST_MODE:-0}" != "1" ] && _xmg_warp_is_enabled; then
            if ! xmg_warp_enable global; then
                xmg_warn "切换候选端点后自动应用失败，恢复原有凭据；请手动执行 xmg warp enable"
                [ "$had_bak" -eq 1 ] && _xmg_warp_write_private "$XMG_WARP_ACCOUNT_FILE" < "$bak_acc" 2>/dev/null || true
            fi
        fi
    done
)

xmg_warp_check_cn_cmd() (
    trap '_xmg_warp_stop_ephemeral_socks' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    local p_url="" used_eph=0 yt_res="" yt_st="" yt_cc="" yt_why="" rc=0
    if [ "${XMG_TEST_MODE:-0}" != "1" ]; then
        if ! _xmg_warp_select_probe_proxy p_url used_eph; then
            if _xmg_warp_is_split_active_ro; then
                xmg_warn "YouTube Premium 检测: 当前为分流模式且未能启动临时 WARP 探测实例，跳过检测（避免误测直连出口）"
                return 1
            fi
        fi
    fi
    yt_res="$(_xmg_warp_check_youtube_premium "$p_url")" || rc=$?
    [ "$used_eph" -eq 1 ] && _xmg_warp_stop_ephemeral_socks
    IFS='|' read -r yt_st yt_cc yt_why <<< "$yt_res"
    case "$yt_st" in
        clean)
            xmg_info "YouTube Premium 检测: 非送中 IP (地区: ${yt_cc:-OK})"
            return 0
            ;;
        cn)
            xmg_warn "YouTube Premium 检测: 疑似送中 IP (${yt_why}, 地区: ${yt_cc:-CN})！"
            return 10
            ;;
        *)
            xmg_warn "YouTube Premium 检测: 无法确定 (${yt_why:-unknown})"
            return 1
            ;;
    esac
)

xmg_warp_rekey_cmd() {
    _xmg_warp_load_state || return 1
    [ "${XMG_TEST_MODE:-0}" = "1" ] || xmg_require_root || return 1
    _xmg_warp_register 1 || return 1
    if _xmg_warp_is_enabled; then
        xmg_warp_enable global || return 1
        _xmg_warp_refresh_probe_cache || true
    fi
    _xmg_warp_ensure_clean_ip "${XMG_WARP_CLEAN_MAX_RETRY:-3}" || true
}

# 主动轮换 WARP 出口 IP（切换至下一个 Anycast 端点/端口 + 重注册设备凭据 + 自动无感应用并刷新出口缓存）
xmg_warp_rotate_cmd() (
    local _rot_bak_acc=""
    trap '_xmg_warp_stop_ephemeral_socks; [ -n "$_rot_bak_acc" ] && rm -f -- "$_rot_bak_acc" 2>/dev/null || true' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    _xmg_warp_load_state || return 1
    [ "${XMG_TEST_MODE:-0}" = "1" ] || xmg_require_root || return 1
    _xmg_warp_ensure_net_detected

    local is_v6=0 cur_ep="" next_ep="" ep_key="endpoint_v4" old_ip="" new_ip=""
    xmg_warp_is_ipv6_only && is_v6=1
    [ "$is_v6" -eq 1 ] && ep_key="endpoint_v6"

    local -a v4_pool=(
        "162.159.192.1:2408"
        "162.159.193.1:500"
        "188.114.96.1:1701"
        "188.114.97.1:4500"
        "162.159.195.1:2408"
        "188.114.98.1:500"
        "188.114.99.1:4500"
    )
    local -a v6_pool=(
        "[2606:4700:d0::a29f:c001]:2408"
        "[2606:4700:d0::a29f:c002]:500"
        "[2606:4700:d0::a29f:c003]:1701"
        "[2606:4700:d1::a29f:c001]:4500"
        "[2606:4700:d1::a29f:c002]:2408"
    )
    local -a pool=()
    if [ "$is_v6" -eq 1 ]; then
        pool=("${v6_pool[@]}")
    else
        pool=("${v4_pool[@]}")
    fi

    if [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        local _acc_raw=""
        _acc_raw="$(< "$XMG_WARP_ACCOUNT_FILE")" 2>/dev/null || true
        cur_ep="$(_xmg_warp_json_val "$_acc_raw" "$ep_key")"
    fi

    local i=0 idx=0
    for i in "${!pool[@]}"; do
        if [ "${pool[$i]}" = "$cur_ep" ]; then
            idx=$(( (i + 1) % ${#pool[@]} ))
            break
        fi
    done
    next_ep="${pool[$idx]}"
    if [ -z "$cur_ep" ] && [ "${#pool[@]}" -gt 1 ]; then
        next_ep="${pool[1]}"
    fi

    if [ "${XMG_TEST_MODE:-0}" != "1" ] && _xmg_warp_is_enabled; then
        local _old_url="" _old_eph=0 _old_trace=""
        if _xmg_warp_select_probe_proxy _old_url _old_eph; then
            _old_trace="$(curl -x "$_old_url" -sSL --connect-timeout 3 --max-time 5 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
            [ "$_old_eph" -eq 1 ] && _xmg_warp_stop_ephemeral_socks
            old_ip="$(printf '%s\n' "$_old_trace" | awk -F= '$1=="ip"{print $2; exit}' | tr -d '\r')"
        fi
    fi

    local bak_acc="" had_bak=0
    if [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        bak_acc="$(umask 077; mktemp "${XMG_WARP_DIR}/.account.rot.XXXXXX" 2>/dev/null || true)"
        if [ -n "$bak_acc" ] && cp -p -- "$XMG_WARP_ACCOUNT_FILE" "$bak_acc" 2>/dev/null; then
            had_bak=1
            _rot_bak_acc="$bak_acc"
        fi
    fi

    xmg_info "正在切换 WARP 出口 IP（新端点: $next_ep，同时尝试重新注册新设备凭据）..."
    if ! _xmg_warp_register 1; then
        xmg_warn "重新注册新凭据失败（可能触发 Cloudflare 429 限频），保留原凭据并仅轮换对端端点为: $next_ep"
        if [ "$had_bak" -eq 1 ]; then
            _xmg_warp_write_private "$XMG_WARP_ACCOUNT_FILE" < "$bak_acc" 2>/dev/null || true
        fi
    fi

    if [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        if ! _xmg_warp_account_set_ep "$ep_key" "$next_ep"; then
            [ "$had_bak" -eq 1 ] && _xmg_warp_write_private "$XMG_WARP_ACCOUNT_FILE" < "$bak_acc" 2>/dev/null || true
            return 1
        fi
    fi

    if _xmg_warp_is_enabled; then
        if ! xmg_warp_enable global; then
            xmg_error "应用新 WARP 凭据/端点失败，已恢复原凭据"
            [ "$had_bak" -eq 1 ] && _xmg_warp_write_private "$XMG_WARP_ACCOUNT_FILE" < "$bak_acc" 2>/dev/null || true
            return 1
        fi
        new_ip="$(_xmg_warp_refresh_probe_cache --print-ip --wait 2>/dev/null || true)"
        if [ -n "$old_ip" ] && [ -n "$new_ip" ]; then
            if [ "$old_ip" != "$new_ip" ]; then
                xmg_info "WARP 出口 IP 已成功切换: $old_ip -> $new_ip (端点: $next_ep)"
            else
                xmg_warn "已重新应用新凭据与端点 ($next_ep)，但 Cloudflare Anycast 仍分配了相同出口 IP ($new_ip)"
                xmg_warn "说明: WARP 出口 IP 由 Cloudflare 边缘机房自动分配；如需换段，可尝试: 1) 再次轮换  2) 切换协议栈 (ipv4/ipv6/dual)  3) 导入其他区域注册的 account.json"
            fi
        elif [ -n "$new_ip" ]; then
            xmg_info "WARP 已切换至新端点 ($next_ep)，当前实测出口 IP: $new_ip"
        else
            xmg_info "WARP 已切换至新端点 ($next_ep) 并重启生效（请按 4 查看实测出口 IP）"
        fi
    else
        xmg_info "已更新 WARP 端点 ($next_ep) 与凭据，启用 WARP 后生效"
    fi
    return 0
)

xmg_warp_stack_cmd() {
    _xmg_warp_load_state || return 1
    local req="${1:-}"
    if [ -z "$req" ]; then
        local cur=""
        cur="$(_xmg_warp_get_stack)"
        printf '当前 WARP 协议栈: %s (%s)\n' "$cur" "$(_xmg_warp_stack_label "$cur")"
        return 0
    fi
    local norm=""
    norm="$(_xmg_warp_norm_stack "$req")" || {
        xmg_error "非法 WARP 协议栈: '$req'（仅支持 ipv4 / ipv6 / dual）"
        return 2
    }
    if _xmg_warp_is_enabled; then
        xmg_warp_enable global --stack "$norm" || return $?
        _xmg_warp_refresh_probe_cache || true
        return 0
    fi
    if declare -F xmg_state_set >/dev/null 2>&1; then
        xmg_state_set WARP_STACK "$norm" || return 1
    fi
    _xmg_warp_env_set "WARP_STACK=$norm" || true
    xmg_info "已设置 WARP 协议栈为: $norm ($(_xmg_warp_stack_label "$norm"))，启用 WARP 时生效"
    return 0
}

# ===== 无 jq 时的配置合并 =====
# XMG 托管配置（XMG_XRAY_CONFIG）由渲染器重建：WARP 出站与分流规则本来就在
# render.sh 里实现（纯 Bash），比 awk 手写 JSON 更可靠。
# 外部自定义配置无法在不解析 JSON 的前提下安全合并，直接报错，绝不写坏配置。
# 返回: 0=已渲染  1=渲染失败  2=非托管配置/渲染器不可用
_xmg_warp_render_managed_config() {
    local cfg="$1" out="$2"
    # 只认 XMG 自己的配置路径：XMG_XRAY_CONFIG 可被用户指向任意文件，
    # 用它做判据会把外部配置误当托管配置，重渲染后用户节点全丢。
    local managed="${XMG_HOME:-/opt/xmg}/xray/config.json"
    if [ "$cfg" != "$managed" ]; then
        return 2
    fi
    declare -F xmg_render_config >/dev/null 2>&1 || return 2

    local s_on="" v_on=""
    if declare -p XMG_STATE_STAGE >/dev/null 2>&1; then
        s_on="${XMG_STATE_STAGE[PROXY_SOCKS_ENABLED]:-}"
        v_on="${XMG_STATE_STAGE[PROXY_VLESS_ENABLED]:-}"
    fi
    [ -n "$s_on" ] || s_on="$(xmg_state_get PROXY_SOCKS_ENABLED 0)"
    [ -n "$v_on" ] || v_on="$(xmg_state_get PROXY_VLESS_ENABLED 0)"

    xmg_render_config "$s_on" "$v_on" > "$out" 2>/dev/null || return 1
    [ -s "$out" ] || return 1
    return 0
}

# ===== 启用 Xray 原生 WireGuard 出站 =====

xmg_warp_enable() {
    _xmg_warp_load_state || return 1
    local req_stack="" avoid_cn=0
    local -A _warp_stage_before=()
    if declare -p XMG_STATE_STAGE >/dev/null 2>&1; then
        local _stage_key
        for _stage_key in "${!XMG_STATE_STAGE[@]}"; do _warp_stage_before["$_stage_key"]="${XMG_STATE_STAGE[$_stage_key]}"; done
    fi
    [ "${XMG_TEST_MODE:-0}" = "1" ] || xmg_require_root || return 1

    while [ "$#" -gt 0 ]; do
        case "$1" in
            global)
                shift
                ;;
            routing|--geo|--geo=*)
                xmg_error "WARP 已重构为纯全局出站模式，不再支持 routing 或 --geo 参数"
                xmg_warn "如需开启 Xray 回国流量/去广告/内网拦截，请执行: xmg xray geo on"
                return 2
                ;;
            --stack)
                req_stack="${2:-}"
                [ -n "$req_stack" ] || { xmg_error "--stack 需要参数: ipv4 / ipv6 / dual"; return 2; }
                shift 2
                ;;
            --stack=*)
                req_stack="${1#--stack=}"
                shift
                ;;
            --avoid-cn)
                avoid_cn=1
                shift
                ;;
            *)
                xmg_error "非法参数: '$1'（用法: xmg warp enable [global] [--stack ipv4|ipv6|dual] [--avoid-cn]）"
                return 2
                ;;
        esac
    done

    local eff_stack=""
    if [ -n "$req_stack" ]; then
        eff_stack="$(_xmg_warp_norm_stack "$req_stack")" || {
            xmg_error "非法 WARP 协议栈: '$req_stack'（仅支持 ipv4 / ipv6 / dual）"
            return 2
        }
    else
        eff_stack="$(_xmg_warp_get_stack)"
    fi

    if _xmg_warp_is_split_active_ro; then
        xmg_info "正在启用 Xray 原生 WireGuard (WARP) 出站【部分分流模式 | 协议栈: $(_xmg_warp_stack_label "$eff_stack")】..."
        xmg_info "说明: GEO 分流已独立至 Xray 管理 (xmg xray geo)；当前已启用部分分流走 WARP (预设 AI/流媒体)"
    else
        xmg_info "正在启用 Xray 原生 WireGuard (WARP) 出站【全局清洁接管模式 | 协议栈: $(_xmg_warp_stack_label "$eff_stack")】..."
        xmg_info "说明: GEO 分流已独立至 Xray 管理 (xmg xray geo)；WARP 仅负责全局清洁出口"
    fi

    # 1. 确保账号凭据就绪 (含 client_id / reserved)
    if [ ! -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        _xmg_warp_register 0 || return 1
    fi

    # 确保宿主机网络栈变量已探测就绪，避免端点与策略误判
    _xmg_warp_ensure_net_detected

    # 2. 提取凭据并校验所选 WARP_STACK 地址可用性
    local WARP_ACC_PRIVKEY="" WARP_ACC_PUBKEY="" WARP_ACC_IPV4="" WARP_ACC_IPV6="" WARP_ACC_ENDPOINT="" WARP_ACC_RESERVED=""
    _xmg_warp_get_account_vars || return 1
    if [ "$eff_stack" = "ipv4" ] && [ -z "$WARP_ACC_IPV4" ]; then
        xmg_error "WARP 账号缺少 IPv4 地址，无法启用仅 IPv4 栈（可改用 --stack dual 或 --stack ipv6）"
        return 1
    fi
    if [ "$eff_stack" = "ipv6" ] && [ -z "$WARP_ACC_IPV6" ]; then
        xmg_error "WARP 账号缺少 IPv6 地址，无法启用仅 IPv6 栈（可改用 --stack dual 或 --stack ipv4）"
        return 1
    fi

    # 定位当前生效的 Xray 主配置并先行建目录/拍快照（包含 xray_warp.json）
    local xray_cfg=""
    xray_cfg="$(_xmg_warp_find_xray_config)"
    xray_cfg="$(_xmg_warp_resolve_cfg_target "$xray_cfg")"
    xmg_info "定位到生效的 Xray 主配置文件: $xray_cfg"
    [ -n "$xray_cfg" ] && export XMG_XRAY_CONFIG="$xray_cfg"

    (umask 077; mkdir -p "$XMG_WARP_DIR") && chmod 700 "$XMG_WARP_DIR" || {
        _xmg_warp_restore_stage_snapshot _warp_stage_before
        return 1
    }
    local bak="" txn_dir="" txn_cfg="" txn_state="" txn_env="" txn_out=""
    txn_dir="$(umask 077; mktemp -d "$XMG_WARP_DIR/.warp-txn.XXXXXX")" || {
        _xmg_warp_restore_stage_snapshot _warp_stage_before
        return 1
    }
    txn_cfg="$txn_dir/config"; txn_state="$txn_dir/state"; txn_env="$txn_dir/env"; txn_out="$txn_dir/outbound"
    local txn_cfg_existed txn_state_existed txn_env_existed txn_out_existed
    txn_cfg_existed="$(_xmg_warp_snapshot_file "$xray_cfg" "$txn_cfg")" || {
        rm -f "$txn_cfg" "$txn_state" "$txn_env" "$txn_out" 2>/dev/null || true
        rmdir "$txn_dir" 2>/dev/null || true
        _xmg_warp_restore_stage_snapshot _warp_stage_before
        return 1
    }
    txn_state_existed="$(_xmg_warp_snapshot_file "$XMG_STATE_FILE" "$txn_state")" || {
        rm -f "$txn_cfg" "$txn_state" "$txn_env" "$txn_out" 2>/dev/null || true
        rmdir "$txn_dir" 2>/dev/null || true
        _xmg_warp_restore_stage_snapshot _warp_stage_before
        return 1
    }
    txn_env_existed="$(_xmg_warp_snapshot_file "$XMG_WARP_ENV_FILE" "$txn_env")" || {
        rm -f "$txn_cfg" "$txn_state" "$txn_env" "$txn_out" 2>/dev/null || true
        rmdir "$txn_dir" 2>/dev/null || true
        _xmg_warp_restore_stage_snapshot _warp_stage_before
        return 1
    }
    txn_out_existed="$(_xmg_warp_snapshot_file "$XMG_WARP_XRAY_OUTBOUND" "$txn_out")" || {
        rm -f "$txn_cfg" "$txn_state" "$txn_env" "$txn_out" 2>/dev/null || true
        rmdir "$txn_dir" 2>/dev/null || true
        _xmg_warp_restore_stage_snapshot _warp_stage_before
        return 1
    }

    if declare -F xmg_state_stage >/dev/null 2>&1; then
        xmg_state_stage WARP_ENABLED 1
        xmg_state_stage WARP_STACK "$eff_stack"
        xmg_state_stage WARP_ENDPOINT "$WARP_ACC_ENDPOINT"
        xmg_state_stage WARP_PRIVATE_KEY "$WARP_ACC_PRIVKEY"
        xmg_state_stage WARP_PUBLIC_KEY "$WARP_ACC_PUBKEY"
        xmg_state_stage WARP_IPV4 "$WARP_ACC_IPV4"
        xmg_state_stage WARP_IPV6 "$WARP_ACC_IPV6"
        xmg_state_stage WARP_RESERVED "$WARP_ACC_RESERVED"
    fi

    # 3. 导出出站片段供兼容使用（失败时完整回滚快照与暂存区）
    if ! xmg_warp_export_xray_outbound "$XMG_WARP_XRAY_OUTBOUND" "$eff_stack"; then
        _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before "$XMG_WARP_XRAY_OUTBOUND" "$txn_out" "$txn_out_existed"
        return 1
    fi

    local _already_reloaded=0 ws_active=false

    if [ -f "$xray_cfg" ]; then
        local warp_json=""
        warp_json="$(cat "$XMG_WARP_XRAY_OUTBOUND" 2>/dev/null || true)"
        if [ -z "$warp_json" ]; then
            xmg_error "未找到 WARP 出站配置片段: $XMG_WARP_XRAY_OUTBOUND"
            _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before "$XMG_WARP_XRAY_OUTBOUND" "$txn_out" "$txn_out_existed"
            return 1
        fi

        bak="$(_xmg_warp_backup_config "$xray_cfg")"
        [ -n "$bak" ] && xmg_info "已安全备份当前原始 Xray 配置至: $bak"
        local tmp_cfg=""
        tmp_cfg="$(umask 077; mktemp "${xray_cfg}.tmp.XXXXXX.json")" || {
            _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before "$XMG_WARP_XRAY_OUTBOUND" "$txn_out" "$txn_out_existed"
            return 1
        }
        local merged_ok=0

        local ssh_p=22
        if declare -F _xmg_render_self_ssh_port >/dev/null 2>&1; then
            ssh_p="$(_xmg_render_self_ssh_port)"
        elif [ -n "${XMG_SSH_PORT:-}" ]; then
            ssh_p="$XMG_SSH_PORT"
        elif declare -F xmg_ssh_get_port >/dev/null 2>&1; then
            ssh_p="$(xmg_ssh_get_port 2>/dev/null || echo 22)"
        elif [ "${XMG_TEST_MODE:-0}" != "1" ] && command -v sshd >/dev/null 2>&1; then
            ssh_p="$(sshd -T 2>/dev/null | awk 'tolower($1)=="port"{print $2; exit}' || echo 22)"
        fi
        [[ "$ssh_p" =~ ^[0-9]+$ ]] && [ "$ssh_p" -gt 0 ] && [ "$ssh_p" -le 65535 ] || ssh_p=22

        if [ "${XMG_WARP_NO_JQ:-0}" != "1" ] && command -v jq >/dev/null 2>&1; then
            local jq_file="$txn_dir/merge.jq"
            # 构建严格限定本机 IP/域名的自连 SSH 直连规则，防止经代理 SSH 连代理机自身失联
            local self_ips_json="[]" self_dom="" self_ssh_rules="[]"
            if declare -F _xmg_render_self_ips >/dev/null 2>&1; then
                self_ips_json="$(_xmg_render_self_ips | jq -Rsc 'split("\n") | map(select(length > 0))' 2>/dev/null || printf '[]')"
            else
                self_ips_json='["127.0.0.1/32","::1/128"]'
            fi
            if declare -F _xmg_render_self_ssh_domain >/dev/null 2>&1; then
                self_dom="$(_xmg_render_self_ssh_domain 2>/dev/null || true)"
            fi
            self_ssh_rules="$(jq -nc --arg p "$ssh_p" --argjson ips "$self_ips_json" --arg dom "$self_dom" '
              (if ($ips | length) > 0 then [{"type":"field","network":"tcp","port":$p,"ip":$ips,"outboundTag":"direct"}] else [] end) +
              (if ($dom | length) > 0 then [{"type":"field","network":"tcp","port":$p,"domain":["full:"+$dom],"outboundTag":"direct"}] else [] end)
            ' 2>/dev/null || printf '[]')"

            local ws_doms='["geosite:openai", "geosite:anthropic", "geosite:google-gemini", "geosite:netflix"]'
            if declare -F _xmg_render_warp_split_domains_json >/dev/null 2>&1; then
                ws_doms="$(_xmg_render_warp_split_domains_json)"
            fi
            ws_active=false
            if _xmg_warp_is_split_active_ro; then
                ws_active=true
            fi

            cat > "$jq_file" << 'EOF_GLOBAL_JQ'
["geosite:category-ads-all", "geosite:cn"] as $m_geo_dom |
["geoip:private", "geoip:cn"] as $m_geo_ip |
def is_managed_ws:
  ((keys | sort) == ["domain","outboundTag","type"] or (keys | sort) == ["domain","outboundTag"])
  and ((.type // "field") == "field")
  and ((.outboundTag // "") == "warp-out")
  and ((.domain // []) | type) == "array"
  and (((.domain // []) | sort) == ($ws_doms | sort));
def is_managed_geo:
  ((.outboundTag // "") == "blocked") and (
    (
      ((keys | sort) == ["domain","outboundTag","type"] or (keys | sort) == ["domain","outboundTag"])
      and ((.type // "field") == "field")
      and ((.domain // []) | type) == "array"
      and ((.domain // []) | length) > 0
      and all((.domain // [])[]; . as $x | ($m_geo_dom | index($x)) != null)
    )
    or (
      ((keys | sort) == ["ip","outboundTag","type"] or (keys | sort) == ["ip","outboundTag"])
      and ((.type // "field") == "field")
      and ((.ip // []) | type) == "array"
      and ((.ip // []) | length) > 0
      and all((.ip // [])[]; . as $x | ($m_geo_ip | index($x)) != null)
    )
  );
def is_old_self_ssh:
  ((.outboundTag // "") == "direct" and ((.port // "") | tostring) == $ssh_p and (
    ((((.ip // []) | length) == 0) and (((.domain // []) | length) == 0))
    or ((.network // "") == "tcp" and ((.ip // []) | length) > 0 and all((.ip // [])[]; . as $x | ($self_ips | index($x)) != null))
    or ((.network // "") == "tcp" and $self_dom != "" and (.domain // []) == ["full:" + $self_dom])
  ));
def is_legacy_private_direct:
  ((.outboundTag // "") == "direct") and (((.ip // []) | index("10.0.0.0/8")) != null) and (((.ip // []) | index("fc00::/7")) != null);

([ (.outbounds // [])[] | select(.tag != "warp-out") |
  if .protocol == "freedom" then
    (if .settings and .settings.domainStrategy then
       .streamSettings = (.streamSettings // {}) |
       .streamSettings.sockopt = (.streamSettings.sockopt // {}) |
       .streamSettings.sockopt.domainStrategy = (.streamSettings.sockopt.domainStrategy // .settings.domainStrategy) |
       del(.settings.domainStrategy)
     else . end) |
    .settings = (.settings // {}) |
    (if ((.tag // "") != "blocked") and ((.settings.firewall // []) | length) == 0 and ((.settings.finalRules // []) | length) == 0 then
      del(.settings.finalRules) |
      .settings.firewall = [
        { "action": "allow", "network": "tcp", "port": $ssh_p },
        { "action": "allow" }
      ]
    else . end)
  else . end
]) as $non_warp_obs |
[ $non_warp_obs[] | select((.tag // "") == "direct") ] as $direct_obs |
(
  if $ws_active and ($direct_obs | length) == 0 then
    [{
      "protocol": "freedom",
      "tag": "direct",
      "settings": {
        "firewall": [
          { "action": "allow", "network": "tcp", "port": $ssh_p },
          { "action": "allow" }
        ]
      }
    }]
  else $direct_obs end
) as $effective_direct |
(
  if $ws_active then
    $effective_direct +
    [ $warp_out ] +
    [ $non_warp_obs[] | select((.tag // "") != "direct") ]
  else
    [ $warp_out ] + $non_warp_obs
  end
) as $ordered_obs |
(.outbounds = $ordered_obs) |
# 仅维护托管自连 SSH / 遗留私有直连 / 托管 4 标签 warp-out 规则；
# 完整保留托管 GEO 规则及用户自定义规则（含非托管 warp-out 条件规则）的原始相对顺序
[ ((.routing // {}).rules // [])[] |
  select((is_old_self_ssh or is_legacy_private_direct) | not)
] as $filtered_rules |
(reduce $filtered_rules[] as $r (
  {items: [], ws_idx: null};
  if ($r | is_managed_ws) then
    if .ws_idx == null then .ws_idx = (.items | length) else . end
  else
    .items += [$r]
  end
)) as $st |
(
  [ range(0; ($st.items | length)) | select($st.items[.] | is_managed_geo) ] |
  if length > 0 then (max + 1) else 0 end
) as $geo_end |
(if $ws_active then [{"type":"field","domain":$ws_doms,"outboundTag":"warp-out"}] else [] end) as $ws_rules |
(
  if ($ws_rules | length) == 0 then
    $st.items
  elif $st.ws_idx != null then
    (if $st.ws_idx >= $geo_end then $st.ws_idx else $geo_end end) as $ins |
    $st.items[0:$ins] + $ws_rules + $st.items[$ins:]
  else
    $st.items + $ws_rules
  end
) as $body_rules |
($self_ssh_rules + $body_rules) as $final_rules |
if ($final_rules | length) > 0 then
  .routing = ((.routing // { "domainStrategy": "AsIs" }) | .rules = $final_rules)
else
  del(.routing)
end
EOF_GLOBAL_JQ
            if jq --arg ssh_p "$ssh_p" --argjson warp_out "$warp_json" --argjson self_ssh_rules "$self_ssh_rules" --argjson self_ips "$self_ips_json" --arg self_dom "$self_dom" --argjson ws_doms "$ws_doms" --argjson ws_active "$ws_active" -f "$jq_file" < "$xray_cfg" > "$tmp_cfg" 2>/dev/null; then
                merged_ok=1
            fi
            rm -f "$jq_file" 2>/dev/null || true
        else
            local _rrc=0
            _xmg_warp_render_managed_config "$xray_cfg" "$tmp_cfg" || _rrc=$?
            if [ "$_rrc" -eq 0 ]; then
                merged_ok=1
                ws_active=false
                if _xmg_warp_is_split_active_ro; then
                    ws_active=true
                fi
            else
                rm -f "$tmp_cfg" 2>/dev/null || true
                if [ "$_rrc" -eq 2 ]; then
                    xmg_error "当前配置不是 XMG 托管配置，WARP 无损注入需要 jq；请安装 jq 后重试"
                else
                    xmg_error "渲染 XMG 托管配置失败，取消应用"
                fi
                _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before "$XMG_WARP_XRAY_OUTBOUND" "$txn_out" "$txn_out_existed"
                return 1
            fi
        fi

        if [ "$merged_ok" -eq 1 ]; then
            local xray_bin="" asset_dir=""
            xray_bin="$(_xmg_warp_get_xray_bin)"
            asset_dir="${XMG_XRAY_ASSET_DIR:-${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}}"

            local _eff_v4="" _eff_v6="" _relax_mode="global"
            [ "$eff_stack" != "ipv6" ] && _eff_v4="$WARP_ACC_IPV4"
            [ "$eff_stack" != "ipv4" ] && _eff_v6="$WARP_ACC_IPV6"
            [ "${ws_active:-false}" = "true" ] && _relax_mode="split"
            if ! _xmg_warp_relax_stack_strategy "$tmp_cfg" "$_relax_mode" "$_eff_v4"; then
                rm -f "$tmp_cfg" 2>/dev/null || true
                _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before "$XMG_WARP_XRAY_OUTBOUND" "$txn_out" "$txn_out_existed"
                return 1
            fi
            # 单栈宿主机切换 WARP_STACK 后，若隧道不再提供缺失协议族，必须把 dns.queryStrategy 收紧回宿主原生协议族
            if xmg_warp_is_ipv6_only && [ -z "$_eff_v4" ]; then
                _xmg_warp_restore_stack_strategy "$tmp_cfg" >/dev/null 2>&1 || true
            elif { [ "${XMG_MOCK_WARP_STACK:-${XMG_NET_STACK:-}}" = "ipv4_only" ] \
                || { [ -z "${XMG_MOCK_WARP_STACK:-${XMG_NET_STACK:-}}" ] && [ "${XMG_NET_IPV4:-}" = "1" ] && [ "${XMG_NET_IPV6:-}" = "0" ]; }; } \
                && [ -z "$_eff_v6" ]; then
                if [ "${XMG_WARP_NO_JQ:-0}" != "1" ] && command -v jq >/dev/null 2>&1; then
                    local _tight_tmp=""
                    _tight_tmp="$(umask 077; mktemp "${tmp_cfg}.tight.XXXXXX")" || _tight_tmp=""
                    if [ -n "$_tight_tmp" ]; then
                        if jq 'if (.dns // {}).queryStrategy == "UseIP" then .dns.queryStrategy = "UseIPv4" else . end' "$tmp_cfg" > "$_tight_tmp" 2>/dev/null && [ -s "$_tight_tmp" ]; then
                            mv -f "$_tight_tmp" "$tmp_cfg" || rm -f "$_tight_tmp" 2>/dev/null || true
                        else
                            rm -f "$_tight_tmp" 2>/dev/null || true
                        fi
                    fi
                else
                    _xmg_warp_json_swap_strategy "$tmp_cfg" "UseIP" "UseIPv4" 0 1 "query_only" >/dev/null 2>&1 || true
                fi
            fi

            if [ -n "$xray_bin" ] && [ -x "$xray_bin" ] && [ "${XMG_TEST_MODE:-0}" != "1" ]; then
                local test_out=""
                if ! test_out="$(XRAY_LOCATION_ASSET="$asset_dir" "$xray_bin" run -test -format json -c "$tmp_cfg" 2>&1)"; then
                    xmg_error "Xray 内核校验新配置失败，取消应用，详细错误信息如下:"
                    printf '%s\n' "$test_out" >&2
                    rm -f "$tmp_cfg" 2>/dev/null || true
                    _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before "$XMG_WARP_XRAY_OUTBOUND" "$txn_out" "$txn_out_existed"
                    return 1
                fi
            fi

            if ! _xmg_warp_preserve_file_mode "$xray_cfg" "$tmp_cfg" || ! mv -f "$tmp_cfg" "$xray_cfg"; then
                rm -f "$tmp_cfg" 2>/dev/null || true
                _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before "$XMG_WARP_XRAY_OUTBOUND" "$txn_out" "$txn_out_existed"
                xmg_error "发布 WARP 配置失败，已保留原配置"
                return 1
            fi
            local alt_cfg="${XMG_HOME:-/opt/xmg}/xray/config.json"
            if [ "$alt_cfg" != "$xray_cfg" ] && [ -f "$alt_cfg" ] && [ ! -L "$alt_cfg" ]; then
                xmg_warn "检测到另一份独立配置文件 $alt_cfg，未覆盖；仅更新了当前生效配置 $xray_cfg"
            fi

            _warp_load_xray_lib 2>/dev/null || true
            if declare -F xmg_xray_patch_systemd_unit >/dev/null 2>&1; then
                xmg_xray_patch_systemd_unit "$xray_cfg" >/dev/null 2>&1 || true
            elif declare -F xmg_core_patch_systemd_unit >/dev/null 2>&1; then
                xmg_core_patch_systemd_unit "$xray_cfg" >/dev/null 2>&1 || true
            fi

            if [ "${ws_active:-false}" = "true" ]; then
                xmg_info "Xray 配置增量注入完成: 原有入站/证书/GEO 规则完整保留，已启用部分分流走 WARP (direct 置顶)"
            else
                xmg_info "Xray 配置增量注入完成: 原有入站/证书/GEO 规则完整保留，warp-out 已置顶为全局出站"
            fi
        else
            rm -f "$tmp_cfg" 2>/dev/null || true
            xmg_error "增量注入 WARP 出站失败，取消应用"
            _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before "$XMG_WARP_XRAY_OUTBOUND" "$txn_out" "$txn_out_existed"
            return 1
        fi

        if declare -F xmg_state_commit_draft >/dev/null 2>&1 && ! xmg_state_commit_draft >/dev/null 2>&1; then
            _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before "$XMG_WARP_XRAY_OUTBOUND" "$txn_out" "$txn_out_existed"
            return 1
        fi
    else
        if declare -F xmg_state_commit >/dev/null 2>&1; then
            local _tc_set=0
            if [ "${XMG_TEST_MODE:-0}" = "1" ] && [ -z "${XMG_XRAY_CONFIG_TESTCMD:-}" ]; then
                export XMG_XRAY_CONFIG_TESTCMD="true"
                export XMG_XRAY_RELOAD_TESTCMD="true"
                _tc_set=1
            fi
            if ! xmg_state_commit; then
                [ "$_tc_set" -eq 1 ] && unset XMG_XRAY_CONFIG_TESTCMD XMG_XRAY_RELOAD_TESTCMD
                xmg_error "WARP 出站初始配置渲染失败"
                _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before "$XMG_WARP_XRAY_OUTBOUND" "$txn_out" "$txn_out_existed"
                return 1
            fi
            [ "$_tc_set" -eq 1 ] && unset XMG_XRAY_CONFIG_TESTCMD XMG_XRAY_RELOAD_TESTCMD
            _already_reloaded=1
            ws_active=false
            if _xmg_warp_is_split_active_ro; then
                ws_active=true
            fi
        fi
    fi

    _xmg_warp_env_set "WARP_ENABLED=1" "WARP_STACK=$eff_stack" || {
        _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before "$XMG_WARP_XRAY_OUTBOUND" "$txn_out" "$txn_out_existed"
        return 1
    }

    if [ "${XMG_TEST_MODE:-0}" != "1" ] && _warp_can_manage_service; then
        local _sysd_dir="${XMG_SYSTEMD_DIR:-/etc/systemd/system}"
        local _initd_dir="${XMG_INITD_DIR:-/etc/init.d}"
        xmg_svc_stop xmg-warp >/dev/null 2>&1 || true
        xmg_svc_disable xmg-warp >/dev/null 2>&1 || true
        rm -f "$_sysd_dir/xmg-warp.service" "$_sysd_dir/multi-user.target.wants/xmg-warp.service" 2>/dev/null || true
        rm -f "$_initd_dir/xmg-warp" 2>/dev/null || true
        rm -f "$XMG_WARP_DIR/wireproxy.conf" "$XMG_WARP_DIR/bin/wireproxy" 2>/dev/null || true
        xmg_svc_reload_manager
    fi

    if [ "${XMG_TEST_MODE:-0}" != "1" ] && [ "${XMG_PROXY_NO_RELOAD:-0}" != "1" ] && [ "$_already_reloaded" -eq 0 ]; then
        local s_name="${XMG_XRAY_SERVICE:-xray}"
        if ! _warp_can_manage_service; then
            _warp_warn_manual_restart "生效"
        elif ! _warp_restart_xray; then
            xmg_error "重启 $s_name 服务失败，正在自动回滚 WARP 配置..."
            _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before "$XMG_WARP_XRAY_OUTBOUND" "$txn_out" "$txn_out_existed"
            _warp_restart_xray || xmg_warn "恢复原配置后服务仍未启动，请执行 xmg xray diag"
            return 1
        else
            xmg_info "已成功重启 $s_name 服务并确认运行健康 (active)"
        fi
    fi

    rm -f "$txn_cfg" "$txn_state" "$txn_env" "$txn_out"
    rmdir "$txn_dir" 2>/dev/null || true
    if [ "${ws_active:-false}" = "true" ]; then
        xmg_info "Xray WARP 部分分流已启用 (标签: warp-out, 协议栈: $(_xmg_warp_stack_label "$eff_stack"))"
    else
        xmg_info "Xray WARP 全局出站已启用 (标签: warp-out, 协议栈: $(_xmg_warp_stack_label "$eff_stack"))"
    fi
    xmg_info "配置片段位置: $XMG_WARP_XRAY_OUTBOUND"
    if [ "$avoid_cn" -eq 1 ]; then
        _xmg_warp_ensure_clean_ip "${XMG_WARP_CLEAN_MAX_RETRY:-3}" || true
    fi
    return 0
}

# WARP 变更后重启 Xray
# 优先用 xray.sh 的硬重启（含注册文件自愈）；拿不到时退回服务抽象层
_warp_restart_xray() {
    if _warp_load_xray_lib; then
        xmg_xray_restart_hard && return 0
        return 1
    fi
    xmg_svc_restart_verified "${XMG_XRAY_SERVICE:-xray}" 8
}

# 当前环境能否托管服务生命周期（容器 / 无 init 的手工部署会返回假）
_warp_can_manage_service() {
    xmg_svc_supported 2>/dev/null || xmg_init_use_systemd_units 2>/dev/null
}

# 配置已落盘但无法自动重启时必须明确告知
#   WireGuard 出站只在进程启动时建立，不换进程 = 配置不生效。
#   静默跳过会让用户以为「启用成功」却始终没网，只能自己猜到手要重启核心。
_warp_warn_manual_restart() {
    local action="${1:-生效}"
    local svc="${XMG_XRAY_SERVICE:-xray}"
    xmg_warn "配置已写入，但当前环境未检测到可用的服务管理器，无法自动重启 ${svc} 使配置${action}。"
    xmg_warn "请手动执行以下任一命令完成${action}："
    xmg_warn "  xmg xray restart"
    xmg_warn "  systemctl restart ${svc}      # systemd"
    xmg_warn "  rc-service ${svc} restart     # OpenRC"
    return 0
}

# 以原配置权限设置临时文件；兼容 GNU/BSD stat 与非 GNU chmod。
_xmg_warp_preserve_file_mode() {
    local source="$1" target="$2" mode=""
    [ -f "$source" ] && [ -f "$target" ] || return 1
    mode="$(stat -c '%a' "$source" 2>/dev/null)" || mode="$(stat -f '%Lp' "$source" 2>/dev/null)" || return 1
    [[ "$mode" =~ ^[0-7]{3,4}$ ]] || return 1
    chmod "$mode" "$target" 2>/dev/null || return 1
    return 0
}

# 无 jq 时按 JSON 作用域更新单栈策略；仅替换 dns.queryStrategy 与
# outbounds[].streamSettings.sockopt.domainStrategy，保留其他同名业务字段。
_xmg_warp_json_swap_strategy() {
    local cfg="$1" from_val="$2" to_val="$3" swap_domain="${4:-1}" swap_query="${5:-1}" mode_override="${6:-}"
    [ -f "$cfg" ] || return 1

    local tmp="${cfg}.stack.$$" transform="global"
    if [ -n "$mode_override" ]; then
        transform="$mode_override"
    elif [ "$swap_query" = "1" ] && [ "$swap_domain" = "0" ]; then
        transform="routing"
    elif [ "$from_val" = "UseIP" ] && [ "$to_val" = "UseIPv6" ]; then
        transform="restore"
    elif [ "$swap_domain" != "1" ] || [ "$swap_query" != "1" ]; then
        transform="none"
    fi

    if ! awk -v from="$from_val" -v to="$to_val" -v transform="$transform" '
        function scan(transform_output,    i,j,k,c,esc,raw,value,nextc,ws,depth,route_ipifnonmatch,replace_value,child_label,ob_idx) {
            depth=0; ob_idx=0; route_ipifnonmatch=(transform_output ? route_flag : 0); output=""
            delete kind; delete label; delete key; delete cur_ob
            for (i=1; i<=length(text); i++) {
                c=substr(text,i,1)
                if (c=="\"") {
                    j=i+1; esc=0
                    while (j<=length(text)) {
                        c=substr(text,j,1)
                        if (esc) esc=0
                        else if (c=="\\") esc=1
                        else if (c=="\"" ) break
                        j++
                    }
                    if (j>length(text)) return 0
                    raw=substr(text,i,j-i+1); value=substr(text,i+1,j-i-1)
                    k=j+1
                    while (k<=length(text) && substr(text,k,1) ~ /[[:space:]]/) k++
                    nextc=substr(text,k,1)
                    if (depth>0 && kind[depth]=="{" && nextc==":") {
                        key[depth]=value
                        output=output raw
                    } else {
                        replace_value=0
                        if (depth==2 && label[depth]=="routing" && key[depth]=="domainStrategy" && value=="IPIfNonMatch")
                            route_ipifnonmatch=1
                        if (!transform_output && transform=="tighten_direct" && depth==3 && label[depth]=="outbounds" && key[depth]=="tag" && value=="direct")
                            direct_ob[cur_ob[depth]]=1
                        if (depth==2 && label[depth]=="dns" && key[depth]=="queryStrategy") {
                            if (transform=="global" && value==from) replace_value=1
                            if (transform=="restore" && value==from) replace_value=1
                            if (transform=="query_only" && value==from) replace_value=1
                            if (transform=="routing" && route_ipifnonmatch && value==from) replace_value=1
                        }
                        if (transform=="tighten_direct" && key[depth]=="domainStrategy" && (value=="UseIP" || value=="UseIPv4v6") &&
                            depth>=5 && label[depth]=="sockopt" && label[depth-1]=="streamSettings" &&
                            label[depth-2]=="outbounds" && kind[depth-3]=="[" && label[depth-3]=="outbounds" &&
                            direct_ob[cur_ob[depth-2]])
                            replace_value=1
                        if (transform!="routing" && transform!="none" && transform!="query_only" && transform!="tighten_direct" &&
                            key[depth]=="domainStrategy" && value==from &&
                            depth>=5 && label[depth]=="sockopt" && label[depth-1]=="streamSettings" &&
                            label[depth-2]=="outbounds" && kind[depth-3]=="[" && label[depth-3]=="outbounds")
                            replace_value=1
                        if (replace_value) output=output "\"" to "\""
                        else output=output raw
                    }
                    i=j
                    continue
                }
                if (c=="{" || c=="[") {
                    child_label=""
                    if (depth>0) {
                        if (kind[depth]=="{") child_label=key[depth]
                        else child_label=label[depth]
                    }
                    depth++; kind[depth]=c; label[depth]=child_label; key[depth]=""
                    if (c=="{" && depth==3 && label[depth]=="outbounds") {
                        ob_idx++
                        cur_ob[depth]=ob_idx
                    } else if (depth>3) {
                        cur_ob[depth]=cur_ob[depth-1]
                    } else {
                        cur_ob[depth]=0
                    }
                    output=output c
                    continue
                }
                if (c=="}" || c=="]") {
                    delete kind[depth]; delete label[depth]; delete key[depth]; delete cur_ob[depth]
                    depth--; if (depth<0) return 0
                    output=output c
                    continue
                }
                output=output c
            }
            if (depth!=0) return 0
            if (transform_output) printf "%s", output
            else { result=(route_ipifnonmatch ? "yes" : "no") }
            return 1
        }
        { text=text $0 "\n" }
        END {
            if (NR==0) exit 1
            # Routing 策略可能位于 dns 之后，先全量判断（并收集 direct outbound 索引），再执行定点替换。
            delete direct_ob
            if (scan(0)!=1) exit 1
            route_flag=(result=="yes")
            if (transform=="routing" && !route_flag) transform="none"
            if (scan(1)!=1) exit 1
        }
    ' "$cfg" > "$tmp" 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null || true
        xmg_error "解析或生成 Xray 策略配置失败，已保留原配置"
        return 1
    fi

    if [ ! -s "$tmp" ] || ! _xmg_warp_preserve_file_mode "$cfg" "$tmp"; then
        rm -f "$tmp" 2>/dev/null || true
        xmg_error "无法安全写入 Xray 策略临时配置，已保留原配置"
        return 1
    fi
    if ! mv -f "$tmp" "$cfg"; then
        rm -f "$tmp" 2>/dev/null || true
        xmg_error "替换 Xray 配置失败，已保留原配置"
        return 1
    fi
    return 0
}

# WARP 让纯 IPv6 主机获得隧道 IPv4 后，DNS / 出站策略必须与分流模式一致。
_xmg_warp_relax_stack_strategy() {
    local cfg="$1" mode="${2:-global}" v4="${3:-}"
    [ -f "$cfg" ] || return 0
    xmg_warp_is_ipv6_only || return 0
    [ -n "$v4" ] || return 0

    if [ "${XMG_WARP_NO_JQ:-0}" != "1" ] && command -v jq >/dev/null 2>&1; then
        local tmp="${cfg}.stack.$$" jq_filter='
            (if ($mode == "global" or $mode == "split" or ((.routing // {}).domainStrategy // "") == "IPIfNonMatch") and
                ((.dns // {}).queryStrategy == "UseIPv6") then .dns.queryStrategy = "UseIP" else . end)
            | (if (.dns // {}).servers then
                if ([.dns.servers[] | select(tostring | test("2606:4700|2001:4860"))] | length) == 0 and
                   ([.dns.servers[] | select(tostring | test("^https[+]local://(1[.]1[.]1[.]1|8[.]8[.]8[.]8)"))] | length) > 0
                then .dns.servers = ["https+local://[2606:4700:4700::1111]/dns-query", "https+local://[2001:4860:4860::8888]/dns-query", "localhost"] else . end
                else . end)
            | (if $mode == "global" then (.outbounds // []) |= map(
                if (((.streamSettings // {}).sockopt // {}).domainStrategy // "") == "UseIPv6"
                then .streamSettings.sockopt.domainStrategy = "UseIP" else . end)
              elif $mode == "split" then (.outbounds // []) |= map(
                if ((.tag // "") == "direct") and (
                     (((.streamSettings // {}).sockopt // {}).domainStrategy // "") == "UseIP"
                     or (((.streamSettings // {}).sockopt // {}).domainStrategy // "") == "UseIPv4v6"
                   )
                then .streamSettings.sockopt.domainStrategy = "UseIPv6" else . end)
              else . end)
        '
        if jq --arg mode "$mode" "$jq_filter" "$cfg" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
            if _xmg_warp_preserve_file_mode "$cfg" "$tmp" && mv -f "$tmp" "$cfg"; then
                if [ "$mode" = "global" ]; then
                    xmg_info "已把 DNS/出站策略放开为 UseIP：WARP 隧道为纯 IPv6 主机提供了 IPv4 出口"
                elif [ "$mode" = "split" ]; then
                    xmg_info "已按分流模式保持 DNS 为 UseIP 并收紧 direct 出站策略为 UseIPv6"
                else
                    xmg_info "已按 routing.domainStrategy 放开分流所需 DNS A 记录"
                fi
                return 0
            fi
            rm -f "$tmp" 2>/dev/null || true
            xmg_error "无法保留 Xray 配置权限或替换策略，已保留原配置"
            return 1
        fi
        rm -f "$tmp" 2>/dev/null || true
        xmg_error "jq 无法解析 Xray 配置，拒绝使用不安全的文本回退"
        return 1
    fi

    if [ "$mode" = "split" ]; then
        _xmg_warp_json_swap_strategy "$cfg" "UseIPv6" "UseIP" 0 1 "query_only" || return 1
        _xmg_warp_json_swap_strategy "$cfg" "UseIP|UseIPv4v6" "UseIPv6" 0 0 "tighten_direct" || return 1
        xmg_info "已按分流模式保持 DNS 为 UseIP 并收紧 direct 出站策略为 UseIPv6"
    elif [ "$mode" = "routing" ]; then
        _xmg_warp_json_swap_strategy "$cfg" "UseIPv6" "UseIP" 0 1 || return 1
        xmg_info "已按 routing.domainStrategy 放开分流所需 DNS A 记录"
    else
        _xmg_warp_json_swap_strategy "$cfg" "UseIPv6" "UseIP" 1 1 || return 1
        xmg_info "已把 DNS/出站策略放开为 UseIP（WARP 隧道提供 IPv4 出口）"
    fi
    return 0
}

# 停用 WARP 后反向收紧：纯 IPv6 主机没有 IPv4 直连，必须回到 UseIPv6
_xmg_warp_restore_stack_strategy() {
    local cfg="$1"

    [ -f "$cfg" ] || return 0
    _xmg_warp_ensure_net_detected
    xmg_warp_is_ipv6_only || return 0

    if [ "${XMG_WARP_NO_JQ:-0}" != "1" ] && command -v jq >/dev/null 2>&1; then
        local tmp="${cfg}.stack.$$"
        if jq '
            (if (.dns // {}).queryStrategy == "UseIP" then .dns.queryStrategy = "UseIPv6" else . end)
            | (.outbounds // []) |= map(
                if (((.streamSettings // {}).sockopt // {}).domainStrategy // "") == "UseIP"
                   or (((.streamSettings // {}).sockopt // {}).domainStrategy // "") == "UseIPv4v6"
                then .streamSettings.sockopt.domainStrategy = "UseIPv6"
                else . end)
        ' "$cfg" > "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
            if ! _xmg_warp_preserve_file_mode "$cfg" "$tmp"; then
                rm -f "$tmp" 2>/dev/null || true
                xmg_error "无法安全保留 Xray 配置权限，已取消策略更新"
                return 1
            fi
            if ! mv -f "$tmp" "$cfg"; then
                rm -f "$tmp" 2>/dev/null || true
                xmg_error "替换 Xray 配置失败，已保留原配置"
                return 1
            fi
            xmg_info "已恢复 DNS/出站策略为 UseIPv6（宿主机无 IPv4 直连）"
            return 0
        fi
        rm -f "$tmp" 2>/dev/null || true
    fi

    _xmg_warp_json_swap_strategy "$cfg" "UseIP" "UseIPv6" 1 || return 1
    xmg_info "已恢复 DNS/出站策略为 UseIPv6（宿主机无 IPv4 直连）"
    return 0
}

# ===== 停用 Xray 原生 WireGuard 出站 =====

xmg_warp_disable() {
    _xmg_warp_load_state || return 1
    # 停用前务必确保网络栈探测已完成，否则纯 IPv6 主机可能无法正确恢复 UseIPv6
    _xmg_warp_ensure_net_detected
    local -A _warp_stage_before=()
    if declare -p XMG_STATE_STAGE >/dev/null 2>&1; then
        local _stage_key
        for _stage_key in "${!XMG_STATE_STAGE[@]}"; do _warp_stage_before["$_stage_key"]="${XMG_STATE_STAGE[$_stage_key]}"; done
    fi
    [ "${XMG_TEST_MODE:-0}" = "1" ] || xmg_require_root || return 1
    xmg_info "正在停用 Xray 原生 WireGuard (WARP) 出站..."

    # warp.env 的写入放到配置真正移除成功之后：
    # 提前写 0 会让下面的失败分支（jq 解析失败、渲染失败、内核校验失败）
    # 留下「warp.env=0 而配置里 warp-out 还在」的反向漂移 —— status 只读
    # warp.env，会报「已停用」，而流量实际仍全部走 WARP。

    if declare -F xmg_state_stage >/dev/null 2>&1; then
        xmg_state_stage WARP_ENABLED 0
    fi

    local xray_cfg=""
    xray_cfg="$(_xmg_warp_find_xray_config)"
    xray_cfg="$(_xmg_warp_resolve_cfg_target "$xray_cfg")"
    xmg_info "定位到生效的 Xray 主配置文件: $xray_cfg"
    # 把实际生效路径交给 xray.sh 的硬重启：否则 unit 自愈会按默认路径回写，
    # 服务被拉起后读的是另一份配置，表现为「改了却没生效，必须手工重启」
    [ -n "$xray_cfg" ] && export XMG_XRAY_CONFIG="$xray_cfg"

    local bak="" txn_dir="" txn_cfg="" txn_state="" txn_env=""
    local txn_cfg_existed txn_state_existed txn_env_existed
    mkdir -p "$XMG_WARP_DIR" || return 1
    txn_dir="$(umask 077; mktemp -d "$XMG_WARP_DIR/.warp-txn.XXXXXX")" || return 1
    txn_cfg="$txn_dir/config"; txn_state="$txn_dir/state"; txn_env="$txn_dir/env"
    txn_cfg_existed="$(_xmg_warp_snapshot_file "$xray_cfg" "$txn_cfg")" || { rmdir "$txn_dir"; return 1; }
    txn_state_existed="$(_xmg_warp_snapshot_file "$XMG_STATE_FILE" "$txn_state")" || { rm -f "$txn_cfg"; rmdir "$txn_dir"; return 1; }
    txn_env_existed="$(_xmg_warp_snapshot_file "$XMG_WARP_ENV_FILE" "$txn_env")" || { rm -f "$txn_cfg" "$txn_state"; rmdir "$txn_dir"; return 1; }

    if [ -f "$xray_cfg" ]; then
        bak="$(_xmg_warp_backup_config "$xray_cfg")"
        [ -n "$bak" ] && xmg_info "已安全备份当前原始 Xray 配置至: $bak"
        local tmp_cfg="" jq_file=""
        tmp_cfg="$(umask 077; mktemp "${xray_cfg}.tmp.XXXXXX.json")" || {
            _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before
            return 1
        }
        local removed_ok=0

        if [ "${XMG_WARP_NO_JQ:-0}" != "1" ] && command -v jq >/dev/null 2>&1; then
            jq_file="$(umask 077; mktemp "$(dirname "$xray_cfg")/.xray.jq.XXXXXX")" || {
                rm -f "$tmp_cfg"; _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before
                return 1
            }
            cat > "$jq_file" << 'EOF_DISABLE_JQ'
(.outbounds = [ (.outbounds // [])[] | select(.tag != "warp-out") ]) |
(if (.routing and .routing.rules) then
   .routing.rules = [ .routing.rules[] | select(
     (.outboundTag // "") != "warp-out"
     and ((((.outboundTag // "") == "direct") and (((.ip // []) | index("10.0.0.0/8")) != null) and (((.ip // []) | index("fc00::/7")) != null)) | not)
   ) ]
   | (if ((.routing.rules // []) | length) == 0 then del(.routing) else . end)
 else . end)
EOF_DISABLE_JQ
            if jq -f "$jq_file" < "$xray_cfg" > "$tmp_cfg" 2>/dev/null; then
                rm -f "$jq_file" 2>/dev/null || true
                removed_ok=1
            else
                # 不能静默继续：往下走会写 state=0 并打印「已关闭」，
                # 而配置里的 warp-out 还在，用户以为已直连、实际仍全部走 WARP
                rm -f "$jq_file" "$tmp_cfg" 2>/dev/null || true
                xmg_error "解析 Xray 配置失败（文件可能已损坏或为空），已取消停用 WARP"
                xmg_warn "请先执行 xray run -test -c $xray_cfg 检查配置，再重试"
                _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before
                return 1
            fi
        else
            # 无 jq：托管配置按状态重渲染（WARP_ENABLED=0 已 stage）；外部配置报错
            local _rrc=0
            _xmg_warp_render_managed_config "$xray_cfg" "$tmp_cfg" || _rrc=$?
            if [ "$_rrc" -eq 0 ]; then
                removed_ok=1
            else
                rm -f "$tmp_cfg" 2>/dev/null || true
                if [ "$_rrc" -eq 2 ]; then
                    xmg_error "当前配置不是 XMG 托管配置，移除 WARP 出站需要 jq；请安装 jq 后重试"
                else
                    xmg_error "渲染 XMG 托管配置失败，取消停用"
                fi
                _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before
                return 1
            fi
        fi

        if [ "$removed_ok" -eq 1 ]; then
            local xray_bin=""
            xray_bin="$(_xmg_warp_get_xray_bin)"

            # 停用后纯 IPv6 主机失去隧道 IPv4，策略要收回 UseIPv6
            if ! _xmg_warp_restore_stack_strategy "$tmp_cfg"; then
                rm -f "$tmp_cfg" 2>/dev/null || true
                _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before
                return 1
            fi

            if [ -n "$xray_bin" ] && [ -x "$xray_bin" ] && [ "${XMG_TEST_MODE:-0}" != "1" ]; then
                local test_out="" _asset_dir="${XMG_XRAY_ASSET_DIR:-${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}}"
                if ! test_out="$(XRAY_LOCATION_ASSET="$_asset_dir" "$xray_bin" run -test -format json -c "$tmp_cfg" 2>&1)"; then
                    xmg_error "Xray 内核校验新配置失败，取消停用 WARP:"
                    printf '%s\n' "$test_out" >&2
                    rm -f "$tmp_cfg" 2>/dev/null || true
                    _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before
                    return 1
                fi
            fi

            if ! _xmg_warp_preserve_file_mode "$xray_cfg" "$tmp_cfg" || ! mv -f "$tmp_cfg" "$xray_cfg"; then
                rm -f "$tmp_cfg" 2>/dev/null || true
                _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before
                xmg_error "发布 WARP 配置失败，已保留原配置"
                return 1
            fi
            local alt_cfg="${XMG_HOME:-/opt/xmg}/xray/config.json"
            if [ "$alt_cfg" != "$xray_cfg" ] && [ -f "$alt_cfg" ] && [ ! -L "$alt_cfg" ]; then
                xmg_warn "检测到另一份独立配置文件 $alt_cfg，未覆盖；仅更新了当前生效配置 $xray_cfg"
            fi
            xmg_info "已从 Xray 配置中无损移除 warp-out 出站与相关分流规则 (原有所有节点与配置毫发无损)"
        else
            rm -f "$tmp_cfg" 2>/dev/null || true
            xmg_error "移除 warp-out 未成功，已保留原有状态（不写 state，避免状态谎报）"
            _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before
            return 1
        fi

        # 首装时 state.env 可能尚不存在；commit_draft 自身会建目录与文件，
        # 跳过落盘会让下一次 proxy apply 按默认值把 WARP 重新渲染回来
        if declare -F xmg_state_commit_draft >/dev/null 2>&1 && ! xmg_state_commit_draft >/dev/null 2>&1; then
            _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before
            return 1
        fi

        if [ "${XMG_TEST_MODE:-0}" != "1" ] && [ "${XMG_PROXY_NO_RELOAD:-0}" != "1" ]; then
            local s_name="${XMG_XRAY_SERVICE:-xray}"
            if ! _warp_can_manage_service; then
                _warp_warn_manual_restart "关停"
            elif _warp_restart_xray; then
                xmg_info "已成功重启 $s_name 服务应用变更"
            else
                xmg_error "$s_name 重启失败，正在恢复停用前的 WARP 配置与状态..."
                _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before
                _warp_restart_xray || xmg_warn "已恢复停用前配置，但 $s_name 仍未启动，请执行 xmg xray diag"
                return 1
            fi
        fi
    else
        # 即使当前无 config.json，也必须同步提交 WARP_ENABLED=0 到 state.env，避免与 warp.env 分裂
        if declare -F xmg_state_commit_draft >/dev/null 2>&1 && ! xmg_state_commit_draft >/dev/null 2>&1; then
            _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before
            return 1
        fi
    fi
    # 走到这里说明配置已确实移除（或本来就没有），此刻才写停用标记
    _xmg_warp_env_set "WARP_ENABLED=0" || {
        _xmg_warp_abort_transaction "$xray_cfg" "$txn_cfg" "$XMG_STATE_FILE" "$txn_state" "$txn_state_existed" "$XMG_WARP_ENV_FILE" "$txn_env" "$txn_env_existed" "$txn_cfg_existed" _warp_stage_before
        return 1
    }
    rm -f "$txn_cfg" "$txn_state" "$txn_env" 2>/dev/null || true
    rmdir "$txn_dir" 2>/dev/null || true
    if [ "${XMG_TEST_MODE:-0}" != "1" ]; then
        _xmg_warp_save_probe_cache "已停用 (已恢复直连出站)"
    fi

    xmg_info "Xray WARP 出站已关闭 (warp-out 已停用，已恢复直连出站)"
    return 0
}

# ===== 全自动配置 (方案 A) =====

xmg_warp_auto_apply() {
    [ "${XMG_TEST_MODE:-0}" = "1" ] || xmg_require_root || return 1
    local req_stack="" req_port=""
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --stack)
                if [ "$#" -lt 2 ] || [ -z "${2:-}" ]; then
                    xmg_error "--stack 需要参数: ipv4 / ipv6 / dual"
                    return 2
                fi
                req_stack="$2"
                shift 2
                ;;
            --stack=*)
                req_stack="${1#--stack=}"
                shift
                ;;
            --port)
                if [ "$#" -lt 2 ] || [ -z "${2:-}" ]; then
                    xmg_error "--port 需要指定端口号 (1-65535)"
                    return 2
                fi
                req_port="$2"
                shift 2
                ;;
            --port=*)
                req_port="${1#--port=}"
                shift
                ;;
            *) shift ;;
        esac
    done
    if [ -n "$req_stack" ]; then
        req_stack="$(_xmg_warp_norm_stack "$req_stack")" || {
            xmg_error "非法 WARP 协议栈: '$req_stack'（仅支持 ipv4 / ipv6 / dual）"
            return 2
        }
    fi
    if [ -n "$req_port" ] && { ! [[ "$req_port" =~ ^[0-9]+$ ]] || [ "$req_port" -lt 1 ] || [ "$req_port" -gt 65535 ]; }; then
        xmg_error "非法端点端口: '$req_port'（有效范围 1-65535，Cloudflare 支持 2408/500/1701/4500）"
        return 2
    fi

    xmg_info "=================================================================="
    xmg_info "正在执行 Xray 原生 WireGuard (WARP) 全局出站全自动配置..."
    xmg_info "架构设计: 宿主机零侵入、零网卡/路由修改；GEO 拦截由 Xray 独立管理"
    xmg_info "=================================================================="

    # 1. 物理机房与原生地理嗅探
    xmg_warp_detect_native_geo
    xmg_info "原生归属地感知: $(_xmg_warp_country_name "$XMG_WARP_NATIVE_LOC") [直连机房: $XMG_WARP_NATIVE_COLO]"

    # 2. 注册纯净凭据 (若已有且纯净则复用)
    _xmg_warp_register 0 || return 1

    # 3. 本地机房低延迟 Anycast 端点优选并写入 account.json
    local -a opt_args=()
    [ -n "$req_port" ] && opt_args+=(--port "$req_port")
    _XMG_WARP_IN_AUTO_APPLY=1 xmg_warp_optimize_endpoint "${opt_args[@]}" || return 1

    # 4. 导出出站并启用（纯全局模式）
    local -a en_args=(global)
    [ -n "$req_stack" ] && en_args+=(--stack "$req_stack")
    xmg_warp_enable "${en_args[@]}" || return 1

    # 5. 使用 YouTube Premium 页面检测并尽量规避送中 IP
    if [ "${XMG_WARP_AVOID_CN_IP:-1}" != "0" ]; then
        _xmg_warp_ensure_clean_ip "${XMG_WARP_CLEAN_MAX_RETRY:-3}" || true
    fi

    _xmg_warp_refresh_probe_cache --no-fallback >/dev/null 2>&1 || true
    local _cur_probe=""
    _cur_probe="$(_xmg_warp_last_probe_summary 2>/dev/null || true)"
    if [ -z "$_cur_probe" ] || [ "$_cur_probe" = "未探测" ] || [[ "$_cur_probe" == *"已停用"* ]]; then
        _xmg_warp_save_probe_cache "已启用全局清洁出站 (原生: ${XMG_WARP_NATIVE_LOC:-未知}/${XMG_WARP_NATIVE_COLO:-未知})"
    fi

    xmg_info "=================================================================="
    xmg_info "WARP 原生 Xray 全局出站配置就绪！"
    xmg_info "提示: 如需管理回国流量/广告/内网拦截，请执行: xmg xray geo status"
    xmg_info "=================================================================="
    return 0
}

# ===== 卸载与配置清理 =====

# 从 state.env 中安全移除 WARP_* 键（防止下次 xmg update 自动复活 WARP）
_xmg_warp_clear_state_keys() {
    local _sf="${XMG_STATE_FILE:-${XMG_XRAY_STATE_DIR:-${XMG_ETC_DIR:-${XMG_HOME:-/opt/xmg}/etc}/xray}/state.env}"
    if declare -p XMG_STATE >/dev/null 2>&1; then
        local _k=""
        for _k in WARP_ENABLED WARP_STACK WARP_ENDPOINT WARP_PRIVATE_KEY WARP_PUBLIC_KEY WARP_IPV4 WARP_IPV6 WARP_RESERVED WARP_MODE WARP_GEO_MODE; do
            unset "XMG_STATE[$_k]" 2>/dev/null || true
            declare -p XMG_STATE_STAGE >/dev/null 2>&1 && unset "XMG_STATE_STAGE[$_k]" 2>/dev/null || true
        done
    fi
    [ -f "$_sf" ] || return 0
    local _tmp="" _line="" _lk="" _out="" _nl=$'\n'
    _tmp="$(umask 077; mktemp "${_sf}.tmp.XXXXXX")" || return 1
    while IFS= read -r _line || [ -n "$_line" ]; do
        _lk="${_line%%=*}"
        case "$_lk" in
            WARP_ENABLED|WARP_STACK|WARP_ENDPOINT|WARP_PRIVATE_KEY|WARP_PUBLIC_KEY|WARP_IPV4|WARP_IPV6|WARP_RESERVED|WARP_MODE|WARP_GEO_MODE)
                continue
                ;;
        esac
        [ -n "$_line" ] && _out="${_out}${_line}${_nl}"
    done < "$_sf"
    if ! printf '%s' "$_out" > "$_tmp" || ! _xmg_warp_preserve_file_mode "$_sf" "$_tmp" || ! mv -f "$_tmp" "$_sf"; then
        rm -f "$_tmp" 2>/dev/null || true
        return 1
    fi
    return 0
}

xmg_warp_uninstall() {
    [ "${XMG_TEST_MODE:-0}" = "1" ] || xmg_require_root || return 1
    xmg_info "正在清理 WARP 配置与凭据..."

    # 1. 关闭 Xray 出站（失败则中止，避免误删数据目录却留下失效 warp-out）
    if ! xmg_warp_disable; then
        xmg_error "停用 Xray WARP 出站失败，已中止卸载（保留 $XMG_WARP_DIR 与状态文件，避免配置残留）"
        return 1
    fi

    # 2. 清理 state.env 中的 WARP_* 键（防止下次 xmg update 自动重新注册复活 WARP）
    if ! _xmg_warp_clear_state_keys; then
        xmg_warn "清理 state.env 中的 WARP 状态键失败，请手动检查: ${XMG_STATE_FILE:-state.env}"
    fi

    # 3. 清理 WARP 目录
    if [ -d "$XMG_WARP_DIR" ]; then
        rm -rf "$XMG_WARP_DIR"
        xmg_info "已删除 WARP 数据目录: $XMG_WARP_DIR"
    fi

    # 4. 清理历史遗留 wireproxy 与 wg-quick 服务
    if _warp_can_manage_service; then
        local _sysd_dir="${XMG_SYSTEMD_DIR:-/etc/systemd/system}"
        local _initd_dir="${XMG_INITD_DIR:-/etc/init.d}"
        xmg_svc_stop xmg-warp >/dev/null 2>&1 || true
        xmg_svc_disable xmg-warp >/dev/null 2>&1 || true
        rm -f "$_sysd_dir/xmg-warp.service" "$_sysd_dir/multi-user.target.wants/xmg-warp.service" 2>/dev/null || true
        rm -f "$_initd_dir/xmg-warp" 2>/dev/null || true
        if xmg_init_is_systemd; then
            systemctl stop wg-quick@warp >/dev/null 2>&1 || true
            systemctl disable wg-quick@warp >/dev/null 2>&1 || true
        else
            xmg_svc_stop wg-quick@warp >/dev/null 2>&1 || true
            xmg_svc_disable wg-quick@warp >/dev/null 2>&1 || true
        fi
        rm -f /etc/wireguard/warp.conf 2>/dev/null || true
        xmg_svc_reload_manager
    fi

    if [ -n "${XMG_WARP_CONF:-}" ] && [ -f "$XMG_WARP_CONF" ]; then
        rm -f "$XMG_WARP_CONF"
    fi

    xmg_info "WARP 配置与凭据已彻底清理完毕！宿主机网络纯净如初。"
    return 0
}

# ===== 运行状态与出口诊断 =====

_xmg_warp_read_local_state() {
    local _out_en="$1" _out_stack="$2"
    local _l_en=0 _l_stack="dual"
    local _state_file="${XMG_STATE_FILE:-${XMG_XRAY_STATE_DIR:-${XMG_ETC_DIR:-${XMG_HOME:-/opt/xmg}/etc}/xray}/state.env}"
    local _sk="" _sv=""
    if [ -r "$_state_file" ]; then
        while IFS='=' read -r _sk _sv || [ -n "$_sk" ]; do
            case "$_sk" in
                ''|'#'*) continue ;;
            esac
            _sv="${_sv%$'\r'}"
            _sv="${_sv#\"}"
            _sv="${_sv%\"}"
            _sv="${_sv//[[:space:]]/}"
            case "$_sk" in
                WARP_ENABLED)
                    [ "$_sv" = "1" ] && _l_en=1
                    [ "$_sv" = "0" ] && _l_en=0
                    ;;
                WARP_STACK) [ -n "$_sv" ] && _l_stack="$_sv" ;;
            esac
        done < "$_state_file"
    fi

    if [ -r "$XMG_WARP_ENV_FILE" ]; then
        local _wk="" _wv=""
        while IFS='=' read -r _wk _wv || [ -n "$_wk" ]; do
            case "$_wk" in
                ''|'#'*) continue ;;
            esac
            _wv="${_wv%$'\r'}"
            _wv="${_wv#\"}"
            _wv="${_wv%\"}"
            _wv="${_wv//[[:space:]]/}"
            case "$_wk" in
                WARP_ENABLED)
                    [ "$_wv" = "1" ] && _l_en=1
                    [ "$_wv" = "0" ] && _l_en=0
                    ;;
                WARP_STACK) [ -n "$_wv" ] && _l_stack="$_wv" ;;
            esac
        done < "$XMG_WARP_ENV_FILE"
    elif [ -f "$XMG_WARP_XRAY_OUTBOUND" ]; then
        _l_en=1
    fi

    _l_stack="$(_xmg_warp_norm_stack "$_l_stack" 2>/dev/null || printf 'dual')"
    printf -v "$_out_en" '%s' "$_l_en"
    printf -v "$_out_stack" '%s' "$_l_stack"
}

_xmg_warp_is_split_active_ro() {
    [ "${XMG_XRAY_GEO_DISABLE:-0}" = "1" ] && return 1
    if declare -F _xmg_render_warp_split_active >/dev/null 2>&1; then
        _xmg_render_warp_split_active "1"
        return $?
    fi
    local _g_en="" _g_ws="" _sk="" _sv=""
    local _state_file="${XMG_STATE_FILE:-${XMG_XRAY_STATE_DIR:-${XMG_ETC_DIR:-${XMG_HOME:-/opt/xmg}/etc}/xray}/state.env}"
    if declare -p XMG_STATE_STAGE >/dev/null 2>&1; then
        [ -n "${XMG_STATE_STAGE[XRAY_GEO_ENABLED]+set}" ] && [ -n "${XMG_STATE_STAGE[XRAY_GEO_ENABLED]}" ] && _g_en="${XMG_STATE_STAGE[XRAY_GEO_ENABLED]}"
        [ -n "${XMG_STATE_STAGE[XRAY_GEO_WARP_SPLIT]+set}" ] && [ -n "${XMG_STATE_STAGE[XRAY_GEO_WARP_SPLIT]}" ] && _g_ws="${XMG_STATE_STAGE[XRAY_GEO_WARP_SPLIT]}"
    fi
    if declare -p XMG_STATE >/dev/null 2>&1; then
        [ -z "$_g_en" ] && [ -n "${XMG_STATE[XRAY_GEO_ENABLED]+set}" ] && [ -n "${XMG_STATE[XRAY_GEO_ENABLED]}" ] && _g_en="${XMG_STATE[XRAY_GEO_ENABLED]}"
        [ -z "$_g_ws" ] && [ -n "${XMG_STATE[XRAY_GEO_WARP_SPLIT]+set}" ] && [ -n "${XMG_STATE[XRAY_GEO_WARP_SPLIT]}" ] && _g_ws="${XMG_STATE[XRAY_GEO_WARP_SPLIT]}"
    fi
    if [ -r "$_state_file" ] && { [ -z "$_g_en" ] || [ -z "$_g_ws" ]; }; then
        local _f_en="" _f_ws=""
        while IFS='=' read -r _sk _sv || [ -n "$_sk" ]; do
            case "$_sk" in
                ''|'#'*) continue ;;
            esac
            _sv="${_sv%$'\r'}"
            _sv="${_sv#\"}"
            _sv="${_sv%\"}"
            _sv="${_sv//[[:space:]]/}"
            case "$_sk" in
                XRAY_GEO_ENABLED)    [ -n "$_sv" ] && _f_en="$_sv" ;;
                XRAY_GEO_WARP_SPLIT) [ -n "$_sv" ] && _f_ws="$_sv" ;;
            esac
        done < "$_state_file"
        [ -z "$_g_en" ] && _g_en="$_f_en"
        [ -z "$_g_ws" ] && _g_ws="$_f_ws"
    fi
    if declare -F xmg_state_get >/dev/null 2>&1; then
        [ -z "$_g_en" ] && _g_en="$(xmg_state_get XRAY_GEO_ENABLED 1 2>/dev/null || true)"
        [ -z "$_g_ws" ] && _g_ws="$(xmg_state_get XRAY_GEO_WARP_SPLIT 0 2>/dev/null || true)"
    fi
    [ "${_g_en:-1}" = "1" ] && [ "${_g_ws:-0}" = "1" ] || return 1
    if declare -F _xmg_xray_geo_has_geosite >/dev/null 2>&1; then
        _xmg_xray_geo_has_geosite || return 1
    else
        local _gs_file="${XMG_XRAY_GEOSITE_FILE:-${XMG_XRAY_ASSET_DIR:-${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}}/geosite.dat}"
        local _gs_min="${XMG_XRAY_GEOSITE_MIN_BYTES:-65536}" _gs_sz=0
        [ -r "$_gs_file" ] || return 1
        _gs_sz="$(wc -c < "$_gs_file" 2>/dev/null || printf '0')"
        _gs_sz="${_gs_sz//[[:space:]]/}"
        [[ "$_gs_sz" =~ ^[0-9]+$ ]] && [ "$_gs_sz" -ge "$_gs_min" ] || return 1
    fi
    return 0
}

xmg_warp_status() (
    trap '_xmg_warp_stop_ephemeral_socks' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    _xmg_warp_ensure_net_detected
    local is_enabled=0 cur_stack="dual" _warp_mode_txt="全局出站" _is_split=0
    _xmg_warp_read_local_state is_enabled cur_stack
    if _xmg_warp_is_split_active_ro; then
        _warp_mode_txt="部分分流 (AI/流媒体走 WARP)"
        _is_split=1
    fi
    echo "==================== WARP 运行状态与出口诊断 ===================="
    printf "架构模式        : Xray 原生 WireGuard %s (GEO 分流已独立至 xmg xray geo)\n" "$_warp_mode_txt"
    printf "防失联保护      : 宿主机零网卡/路由改动 + 代理自连 SSH 直连规则\n"

    printf "服务状态        : "
    if [ "$is_enabled" -eq 1 ]; then
        echo "已启用 (${_warp_mode_txt}就绪, 协议栈: $(_xmg_warp_stack_label "$cur_stack"))"
    else
        echo "未启用 (预设协议栈: $(_xmg_warp_stack_label "$cur_stack"))"
    fi

    local _st_acc_raw=""
    if [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        _st_acc_raw="$(< "$XMG_WARP_ACCOUNT_FILE")" 2>/dev/null || true
        local cur_v4="" cur_ep_v4="" cur_ep_v6="" cur_res="未记录" _res_t=""
        cur_v4="$(_xmg_warp_json_val "$_st_acc_raw" "address_v4")"
        cur_ep_v4="$(_xmg_warp_json_val "$_st_acc_raw" "endpoint_v4")"
        cur_ep_v6="$(_xmg_warp_json_val "$_st_acc_raw" "endpoint_v6")"
        if _res_t="$(_xmg_warp_extract_reserved_triple "$_st_acc_raw")"; then
            local _rr0="" _rr1="" _rr2=""
            read -r _rr0 _rr1 _rr2 _ <<< "$_res_t"
            cur_res="[${_rr0}, ${_rr1}, ${_rr2}]"
        fi
        printf "隧道内网 IPv4   : %s (固定隧道地址，非公网出口 IP)\n" "${cur_v4:-未分配}"
        local _cur_v6=""
        _cur_v6="$(_xmg_warp_json_val "$_st_acc_raw" "address_v6")"
        printf "隧道内网 IPv6   : %s\n" "${_cur_v6:-未分配}"
        printf "握手保留字节    : %s\n" "$cur_res"
        if xmg_warp_is_ipv6_only; then
            printf "当前对端端点    : %s\n" "${cur_ep_v6:-$XMG_WARP_ENDPOINT_V6}"
        else
            printf "当前对端端点    : %s\n" "${cur_ep_v4:-$XMG_WARP_ENDPOINT_V4}"
        fi
    fi

    local trace4="" trace6=""
    if [ "${XMG_TEST_MODE:-0}" = "1" ]; then
        trace4="${XMG_MOCK_WARP_TRACE4:-ip=104.28.192.1\nloc=US\ncolo=SFO\nwarp=on}"
        trace6="${XMG_MOCK_WARP_TRACE6:-ip=2606:4700::1\nloc=US\ncolo=SFO\nwarp=off}"
    else
        trace4="$(curl -4sSL --max-time 4 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || echo 'warp=off')"
        trace6="$(curl -6sSL --max-time 4 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || echo 'warp=off')"
    fi

    local ip4="" loc4="" colo4="" warp4="" _tl="" _t4_norm="${trace4//\\n/$'\n'}"
    while IFS= read -r _tl || [ -n "$_tl" ]; do
        _tl="${_tl%$'\r'}"
        case "$_tl" in
            ip=*)   [ -n "$ip4" ]   || ip4="${_tl#ip=}" ;;
            loc=*)  [ -n "$loc4" ]  || loc4="${_tl#loc=}" ;;
            colo=*) [ -n "$colo4" ] || colo4="${_tl#colo=}" ;;
            warp=*) [ -n "$warp4" ] || warp4="${_tl#warp=}" ;;
        esac
    done <<< "$_t4_norm"

    local ip6="" loc6="" colo6="" warp6="" _t6_norm="${trace6//\\n/$'\n'}"
    while IFS= read -r _tl || [ -n "$_tl" ]; do
        _tl="${_tl%$'\r'}"
        case "$_tl" in
            ip=*)   [ -n "$ip6" ]   || ip6="${_tl#ip=}" ;;
            loc=*)  [ -n "$loc6" ]  || loc6="${_tl#loc=}" ;;
            colo=*) [ -n "$colo6" ] || colo6="${_tl#colo=}" ;;
            warp=*) [ -n "$warp6" ] || warp6="${_tl#warp=}" ;;
        esac
    done <<< "$_t6_norm"

    echo "-------------------- 宿主机直连出口 (SSH 与直连) --------------------"
    printf "说明            : 宿主机 0 网卡改动，此处的 IP 为宿主机物理真实 IP (保证 SSH 稳定)\n"
    printf "IPv4 物理出口   : %s (%s, 机房: %s)\n" "${ip4:-无 IPv4}" "${loc4:-未知}" "${colo4:-未知}"
    printf "IPv6 物理出口   : %s (%s, 机房: %s)\n" "${ip6:-无 IPv6}" "${loc6:-未知}" "${colo6:-未知}"

    xmg_warp_detect_native_geo

    local egress_loc="$loc4"
    local egress_colo="$colo4"
    [ -z "$egress_loc" ] && egress_loc="$loc6"
    [ -z "$egress_colo" ] && egress_colo="$colo6"

    echo "-------------------- Xray 节点代理清洁出口诊断 --------------------"
    if [ "$_is_split" -eq 1 ]; then
        printf "接管模式        : 部分分流 (仅 AI/流媒体预设标签走 WARP；协议栈: %s)\n" "$(_xmg_warp_stack_label "$cur_stack")"
    else
        printf "接管模式        : 全局清洁接管 (协议栈: %s；GEO 拦截请用 xmg xray geo)\n" "$(_xmg_warp_stack_label "$cur_stack")"
    fi
    local _px_ip="" _px_loc="" _px_colo="" _px_warp="" _px_failed=0
    if [ "${XMG_TEST_MODE:-0}" != "1" ] && [ "$is_enabled" -eq 1 ]; then
        local _px_url="" _px_eph=0
        if _xmg_warp_select_probe_proxy _px_url _px_eph; then
            local _px_trace=""
            _px_trace="$(curl -x "$_px_url" -sSL --connect-timeout 4 --max-time 6 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
            [ "$_px_eph" -eq 1 ] && _xmg_warp_stop_ephemeral_socks
            if [ -n "$_px_trace" ]; then
                local _ptl=""
                while IFS= read -r _ptl || [ -n "$_ptl" ]; do
                    _ptl="${_ptl%$'\r'}"
                    case "$_ptl" in
                        ip=*)   [ -n "$_px_ip" ]   || _px_ip="${_ptl#ip=}" ;;
                        loc=*)  [ -n "$_px_loc" ]  || _px_loc="${_ptl#loc=}" ;;
                        colo=*) [ -n "$_px_colo" ] || _px_colo="${_ptl#colo=}" ;;
                        warp=*) [ -n "$_px_warp" ] || _px_warp="${_ptl#warp=}" ;;
                    esac
                done <<< "$_px_trace"
                [ -n "$_px_ip" ] || _px_failed=1
                if [ "$_px_eph" -eq 1 ]; then
                    printf "WARP 隧道实测   : %s (%s, 机房: %s, warp=%s；临时探测实例)\n" "${_px_ip:-未知}" "${_px_loc:-未知}" "${_px_colo:-未知}" "${_px_warp:-off}"
                else
                    printf "代理实测出口    : %s (%s, 机房: %s, warp=%s)\n" "${_px_ip:-未知}" "${_px_loc:-未知}" "${_px_colo:-未知}" "${_px_warp:-off}"
                fi
            else
                _px_failed=1
                printf "代理实测出口    : 探测超时（请确认 Xray 运行状态与 WARP 握手）\n"
            fi
        elif [ "$_is_split" -eq 1 ]; then
            _px_failed=1
            printf "WARP 隧道实测   : 分流模式下主 SOCKS 非预设域名走 direct，未能启动临时探测实例\n"
        else
            _px_failed=1
        fi
    fi

    local _st_summary="" _mode_short="全局"
    [ "$_is_split" -eq 1 ] && _mode_short="分流"
    if [ -n "$_px_ip" ]; then
        _st_summary="${_px_ip} (${_px_loc:-未知}, ${_px_colo:-未知}, warp=${_px_warp:-off})"
    elif [ "$is_enabled" -eq 1 ] && { [ "$_px_failed" -eq 1 ] || { [ "${XMG_TEST_MODE:-0}" != "1" ] && [ "$_is_split" -eq 1 ]; }; }; then
        _st_summary="已启用 (${_mode_short}/${cur_stack}, 代理出口探测超时/未就绪)"
    elif [ "${XMG_TEST_MODE:-0}" = "1" ] && { [ -n "$ip4" ] || [ -n "$ip6" ]; }; then
        local _tr_ip="${ip4:-$ip6}"
        local _tr_warp="${warp4:-${warp6:-off}}"
        _st_summary="${_tr_ip} (${egress_loc:-未知}, ${egress_colo:-未知}, warp=${_tr_warp})"
    elif [ "$is_enabled" -eq 0 ] && { [ -n "$ip4" ] || [ -n "$ip6" ]; }; then
        local _tr_ip="${ip4:-$ip6}"
        local _tr_warp="${warp4:-${warp6:-off}}"
        _st_summary="直连 ${_tr_ip} (${egress_loc:-未知}, ${egress_colo:-未知}, warp=${_tr_warp})"
    elif [ "$is_enabled" -eq 1 ]; then
        _st_summary="已启用 (${_mode_short}/${cur_stack}, 出口探测超时)"
    else
        _st_summary="未启用 (出口未探测)"
    fi
    _xmg_warp_save_probe_cache "$_st_summary"

    printf "VPS 本地原生地区: %s | 机房 Colo: %s\n" "$(_xmg_warp_country_name "$XMG_WARP_NATIVE_LOC")" "$XMG_WARP_NATIVE_COLO"
    echo "=================================================================="
)

# (GEO 数据与拦截规则管理已迁移至 lib/xray.sh: xmg xray geo)

_XMG_WARP_EPHEMERAL_PID=""
_XMG_WARP_EPHEMERAL_DIR=""
_XMG_WARP_EPHEMERAL_URL=""

_xmg_warp_stop_ephemeral_socks() {
    _XMG_WARP_EPHEMERAL_URL=""
    if [[ "${_XMG_WARP_EPHEMERAL_PID:-}" =~ ^[0-9]+$ ]] && [ "$_XMG_WARP_EPHEMERAL_PID" -gt 1 ]; then
        kill "$_XMG_WARP_EPHEMERAL_PID" 2>/dev/null || true
        wait "$_XMG_WARP_EPHEMERAL_PID" 2>/dev/null || true
        _XMG_WARP_EPHEMERAL_PID=""
    fi
    if [ -n "${_XMG_WARP_EPHEMERAL_DIR:-}" ] && [ -d "$_XMG_WARP_EPHEMERAL_DIR" ]; then
        rm -rf "$_XMG_WARP_EPHEMERAL_DIR" 2>/dev/null || true
        _XMG_WARP_EPHEMERAL_DIR=""
    fi
}

_xmg_warp_start_ephemeral_socks() {
    [ "${XMG_TEST_MODE:-0}" = "1" ] && return 1
    [ -f "$XMG_WARP_ACCOUNT_FILE" ] || return 1

    _warp_load_xray_lib 2>/dev/null || true
    local xray_bin=""
    xray_bin="$(_xmg_warp_get_xray_bin)"
    [ -n "$xray_bin" ] && [ -x "$xray_bin" ] || return 1

    local tdir="" tport=""
    tdir="$(umask 077; mktemp -d)" || return 1

    if command -v python3 >/dev/null 2>&1; then
        tport="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()' 2>/dev/null || true)"
    fi
    [[ "$tport" =~ ^[0-9]+$ ]] && [ "$tport" -gt 1024 ] || tport="$(( 30000 + (RANDOM % 20000) ))"

    local out_frag=""
    out_frag="$(xmg_warp_export_xray_outbound 2>/dev/null || true)"
    if [ -z "$out_frag" ]; then
        rm -rf "$tdir" 2>/dev/null || true
        return 1
    fi

    _xmg_warp_write_private "$tdir/config.json" <<EOF || { rm -rf "$tdir"; return 1; }
{
  "log": { "loglevel": "none" },
  "inbounds": [
    {
      "tag": "eph-socks",
      "listen": "127.0.0.1",
      "port": $tport,
      "protocol": "socks",
      "settings": { "auth": "noauth", "udp": false }
    }
  ],
  "outbounds": [
    $out_frag
  ]
}
EOF
    if ! "$xray_bin" run -test -format json -c "$tdir/config.json" >/dev/null 2>&1; then
        rm -rf "$tdir" 2>/dev/null || true
        return 1
    fi

    "$xray_bin" run -c "$tdir/config.json" >/dev/null 2>&1 &
    _XMG_WARP_EPHEMERAL_PID="$!"
    _XMG_WARP_EPHEMERAL_DIR="$tdir"

    local i=0
    while [ "$i" -lt 20 ]; do
        if curl -x "socks5h://127.0.0.1:${tport}" -s --connect-timeout 1 --max-time 1 https://www.cloudflare.com/cdn-cgi/trace >/dev/null 2>&1; then
            _XMG_WARP_EPHEMERAL_URL="socks5h://127.0.0.1:${tport}"
            return 0
        fi
        kill -0 "$_XMG_WARP_EPHEMERAL_PID" 2>/dev/null || break
        i=$((i + 1))
        sleep 0.1
    done

    _xmg_warp_stop_ephemeral_socks
    return 1
}

# ===== 获取本机 Xray SOCKS5 代理地址（供实测 WARP 出站） =====
_xmg_warp_local_socks_proxy_url() {
    _xmg_warp_load_state || return 1
    local cfg="" listen="" port="" user="" pass=""
    cfg="$(_xmg_warp_find_xray_config 2>/dev/null || true)"

    if [ -n "$cfg" ] && [ -f "$cfg" ] && command -v jq >/dev/null 2>&1; then
        local line=""
        line="$(jq -r '
            [.inbounds[]? | select(.protocol=="socks")][0] // empty |
            [(.listen // "127.0.0.1"), ((.port // 0) | tostring), (.settings.users[0].user // ""), (.settings.users[0].pass // "")] |
            @tsv
        ' "$cfg" 2>/dev/null || true)"
        if [ -n "$line" ]; then
            IFS=$'\t' read -r listen port user pass <<< "$line"
        fi
    fi

    if [ -z "$port" ] || [ "$port" = "0" ]; then
        if declare -F xmg_state_get >/dev/null 2>&1; then
            [ "$(xmg_state_get PROXY_SOCKS_ENABLED 0 2>/dev/null)" = "1" ] || return 1
            listen="$(xmg_state_get PROXY_SOCKS_LISTEN "127.0.0.1" 2>/dev/null)"
            port="$(xmg_state_get PROXY_SOCKS_PORT "1080" 2>/dev/null)"
            user="$(xmg_state_get PROXY_SOCKS_USER "" 2>/dev/null)"
            pass="$(xmg_state_get PROXY_SOCKS_PASS "" 2>/dev/null)"
        else
            return 1
        fi
    fi

    [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -gt 0 ] && [ "$port" -le 65535 ] || return 1
    case "$listen" in
        ""|"0.0.0.0") listen="127.0.0.1" ;;
        "::"|"[::]")  listen="[::1]" ;;
        *:*)
            [[ "$listen" == \[*\] ]] || listen="[$listen]"
            ;;
    esac

    if [ -n "$user" ] && [ -n "$pass" ]; then
        local enc_user="" enc_pass=""
        enc_user="$(_xmg_warp_urlencode "$user")"
        enc_pass="$(_xmg_warp_urlencode "$pass")"
        printf 'socks5h://%s:%s@%s:%s\n' "$enc_user" "$enc_pass" "$listen" "$port"
    else
        printf 'socks5h://%s:%s\n' "$listen" "$port"
    fi
    return 0
}

# ===== 流媒体与 IP 清洁度测试 =====

xmg_warp_test_unlock() (
    trap '_xmg_warp_stop_ephemeral_socks' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    echo "==================== WARP 流媒体与 IP 清洁度测试 ===================="
    echo "正在测试常见平台连通性与解锁状态，请稍候..."
    echo

    if [ "${XMG_TEST_MODE:-0}" = "1" ]; then
        echo "[模拟] OpenAI / ChatGPT  : 支持 (测试模式未实测)"
        echo "[模拟] Netflix           : 支持 (测试模式未实测)"
        echo "[模拟] YouTube Premium   : 支持 (测试模式未实测)"
        echo "[模拟] Google Search     : 支持 (测试模式未实测)"
        _xmg_warp_save_probe_cache "模拟测试完成 (测试模式: OpenAI/Netflix/YouTube/Google 未实测)"
        echo "=================================================================="
        return 0
    fi

    local proxy_url=""
    local curl_proxy_args=()
    local ua="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    local used_ephemeral=0 _is_split=0
    _xmg_warp_is_split_active_ro && _is_split=1
    local _probe_ip="" _probe_loc="" _probe_colo="" _probe_warp=""
    if [ "$_is_split" -eq 0 ]; then
        proxy_url="$(_xmg_warp_local_socks_proxy_url 2>/dev/null || true)"
        if [ -n "$proxy_url" ]; then
            local px_trace=""
            px_trace="$(curl -x "$proxy_url" -sSL --connect-timeout 4 --max-time 6 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
            if [ -n "$px_trace" ]; then
                curl_proxy_args=(-x "$proxy_url")
                local px_ip="" px_loc="" px_colo="" px_warp="" _tk="" _tv=""
                while IFS='=' read -r _tk _tv; do
                    _tv="${_tv%$'\r'}"
                    case "$_tk" in
                        ip)   [ -z "$px_ip" ]   && px_ip="$_tv" ;;
                        loc)  [ -z "$px_loc" ]  && px_loc="$_tv" ;;
                        colo) [ -z "$px_colo" ] && px_colo="$_tv" ;;
                        warp) [ -z "$px_warp" ] && px_warp="$_tv" ;;
                    esac
                done <<< "$px_trace"
                _probe_ip="$px_ip"; _probe_loc="$px_loc"; _probe_colo="$px_colo"; _probe_warp="$px_warp"
                xmg_info "测试路径: 通过 Xray 本机 SOCKS5 代理 (实测 WARP 出站)"
                printf "当前代理出口 IP             : %s (%s, 机房: %s, warp=%s)\n" "${px_ip:-未知}" "${px_loc:-未知}" "${px_colo:-未知}" "${px_warp:-off}"
            else
                proxy_url=""
            fi
        fi
    fi

    if [ -z "$proxy_url" ] && [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        if _xmg_warp_start_ephemeral_socks 2>/dev/null; then proxy_url="$_XMG_WARP_EPHEMERAL_URL"; fi
        if [ -n "$proxy_url" ]; then
            used_ephemeral=1
            curl_proxy_args=(-x "$proxy_url")
            local eph_trace="" eph_ip="" eph_loc="" eph_colo="" eph_warp="" _etk="" _etv=""
            eph_trace="$(curl -x "$proxy_url" -sSL --connect-timeout 4 --max-time 6 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
            while IFS='=' read -r _etk _etv; do
                _etv="${_etv%$'\r'}"
                case "$_etk" in
                    ip)   [ -z "$eph_ip" ]   && eph_ip="$_etv" ;;
                    loc)  [ -z "$eph_loc" ]  && eph_loc="$_etv" ;;
                    colo) [ -z "$eph_colo" ] && eph_colo="$_etv" ;;
                    warp) [ -z "$eph_warp" ] && eph_warp="$_etv" ;;
                esac
            done <<< "$eph_trace"
            _probe_ip="$eph_ip"; _probe_loc="$eph_loc"; _probe_colo="$eph_colo"; _probe_warp="$eph_warp"
            if [ "$_is_split" -eq 1 ]; then
                xmg_info "测试路径: 分流模式下使用临时本地 WARP 探测实例 (确保全域名均经 WARP 出口，测完自动销毁)"
            else
                xmg_info "测试路径: 通过临时本地 WARP 探测实例 (不暴露公网端口，测完自动销毁)"
            fi
            printf "当前 WARP 实测出口 IP       : %s (%s, 机房: %s, warp=%s)\n" "${eph_ip:-未知}" "${eph_loc:-未知}" "${eph_colo:-未知}" "${eph_warp:-off}"
        fi
    fi

    if [ ${#curl_proxy_args[@]} -eq 0 ]; then
        xmg_warn "未检测到可用的本机 WARP 代理实例，以下为宿主机直连测试（非 WARP 出口）"
    fi

    # 1. OpenAI / ChatGPT
    printf "测试 OpenAI / ChatGPT       : "
    local oai_api_code="" oai_web_code=""
    oai_api_code="$(curl "${curl_proxy_args[@]}" -sSL --connect-timeout 5 --max-time 8 -o /dev/null -w "%{http_code}" https://api.openai.com/v1/models 2>/dev/null)" || true
    [[ "$oai_api_code" =~ ^[0-9]{3}$ ]] || oai_api_code="000"
    oai_web_code="$(curl "${curl_proxy_args[@]}" -sSL -A "$ua" --connect-timeout 5 --max-time 8 -o /dev/null -w "%{http_code}" https://chatgpt.com 2>/dev/null)" || true
    [[ "$oai_web_code" =~ ^[0-9]{3}$ ]] || oai_web_code="000"
    if [ "$oai_api_code" = "401" ] || [ "$oai_api_code" = "200" ]; then
        if [ "$oai_web_code" = "200" ] || [ "$oai_web_code" = "301" ] || [ "$oai_web_code" = "302" ]; then
            echo "完全支持 (API HTTP $oai_api_code / Web HTTP $oai_web_code)"
        else
            echo "API 可用 (HTTP $oai_api_code)，Web 受风控 (HTTP $oai_web_code)"
        fi
    elif [ "$oai_api_code" = "403" ] || [ "$oai_api_code" = "451" ] || [ "$oai_web_code" = "403" ]; then
        echo "被拦截或地区受限 (API HTTP $oai_api_code / Web HTTP $oai_web_code)"
    else
        echo "受限或超时 (API HTTP $oai_api_code / Web HTTP $oai_web_code)"
    fi

    # 2. Netflix
    printf "测试 Netflix 原生解锁       : "
    local nflx_nonorig_code="" nflx_orig_code=""
    nflx_nonorig_code="$(curl "${curl_proxy_args[@]}" -sSL -A "$ua" --connect-timeout 5 --max-time 8 -o /dev/null -w "%{http_code}" "https://www.netflix.com/title/80018499" 2>/dev/null)" || true
    [[ "$nflx_nonorig_code" =~ ^[0-9]{3}$ ]] || nflx_nonorig_code="000"
    if [ "$nflx_nonorig_code" = "200" ]; then
        echo "已解锁 (支持完整自制剧与版权内容)"
    else
        nflx_orig_code="$(curl "${curl_proxy_args[@]}" -sSL -A "$ua" --connect-timeout 5 --max-time 8 -o /dev/null -w "%{http_code}" "https://www.netflix.com/title/81280792" 2>/dev/null)" || true
        [[ "$nflx_orig_code" =~ ^[0-9]{3}$ ]] || nflx_orig_code="000"
        if [ "$nflx_orig_code" = "200" ]; then
            echo "仅解锁自制剧 (HTTP $nflx_nonorig_code / $nflx_orig_code)"
        else
            echo "未解锁或连接受阻 (HTTP $nflx_nonorig_code)"
        fi
    fi

    # 3. YouTube Premium 送中检测
    printf "测试 YouTube Premium/送中   : "
    local yt_res="" yt_st="" yt_cc="" yt_why=""
    yt_res="$(_xmg_warp_check_youtube_premium "${curl_proxy_args[1]:-}" 2>/dev/null || true)"
    IFS='|' read -r yt_st yt_cc yt_why <<< "$yt_res"
    case "$yt_st" in
        clean)
            echo "支持，非送中 IP ($(_xmg_warp_country_name "${yt_cc:-OK}"))"
            ;;
        cn)
            echo "警告：疑似送中 IP (${yt_why}, 地区: ${yt_cc:-CN})！建议执行 xmg warp rekey 或 xmg warp optimize"
            ;;
        *)
            echo "未能确定地区状态 (${yt_why:-unknown})"
            ;;
    esac

    # 4. Google 搜索验证码防风控
    printf "测试 Google 搜索风控状态    : "
    local g_tmp="" g_code="" g_res=""
    g_tmp="$(umask 077; mktemp)" || return 1
    g_code="$(curl "${curl_proxy_args[@]}" -sSL -A "$ua" --connect-timeout 5 --max-time 8 -o "$g_tmp" -w "%{http_code}" "https://www.google.com/search?q=test" 2>/dev/null)" || true
    [[ "$g_code" =~ ^[0-9]{3}$ ]] || g_code="000"
    g_res="$(cat "$g_tmp" 2>/dev/null || true)"
    rm -f "$g_tmp" 2>/dev/null || true
    local _g_low="${g_res,,}"
    if [ "$g_code" = "429" ] || [[ "$_g_low" == *recaptcha* || "$_g_low" == *"unusual traffic"* || "$_g_low" == *"/sorry/"* ]]; then
        echo "检测到异常流量验证码 (HTTP $g_code, WARN)"
    elif [ "$g_code" = "200" ] || [ "$g_code" = "301" ] || [ "$g_code" = "302" ]; then
        echo "清洁通过 (HTTP $g_code，无验证码拦截)"
    else
        echo "无法连接 (HTTP $g_code)"
    fi

    [ "$used_ephemeral" -eq 1 ] && _xmg_warp_stop_ephemeral_socks

    local _tu_summary=""
    if [ -n "$_probe_ip" ]; then
        _tu_summary="${_probe_ip} (${_probe_loc:-未知}, ${_probe_colo:-未知}, warp=${_probe_warp:-off}, OAI:${oai_api_code}, NF:${nflx_nonorig_code})"
    elif [ ${#curl_proxy_args[@]} -gt 0 ]; then
        if [ "$used_ephemeral" -eq 1 ]; then
            _tu_summary="临时代理探测超时 (trace 未返回 IP, OAI:${oai_api_code}, NF:${nflx_nonorig_code}, Google:${g_code})"
        else
            _tu_summary="代理探测超时 (trace 未返回 IP, OAI:${oai_api_code}, NF:${nflx_nonorig_code}, Google:${g_code})"
        fi
    else
        _tu_summary="直连探测完成 (OAI:${oai_api_code}, NF:${nflx_nonorig_code}, Google:${g_code})"
    fi
    _xmg_warp_save_probe_cache "$_tu_summary"

    echo "=================================================================="
)

# ===== 非阻塞探测缓存与懒加载 UI 原语 =====

_xmg_warp_load_common_lib() {
    declare -F xmg_ui_banner >/dev/null 2>&1 && return 0
    local _self_dir="${BASH_SOURCE[0]%/*}"
    [ "$_self_dir" != "${BASH_SOURCE[0]}" ] || _self_dir="."
    local _f=""
    for _f in "$_self_dir/common.sh" "${XMG_LIB_DIR:-${XMG_HOME:-/opt/xmg}/lib}/common.sh"; do
        if [ -r "$_f" ]; then
            # shellcheck source=/dev/null
            source "$_f" >/dev/null 2>&1 || true
            declare -F xmg_ui_banner >/dev/null 2>&1 && return 0
        fi
    done
    return 1
}

_xmg_warp_probe_cache_file() {
    printf '%s/.last_probe' "${XMG_WARP_DIR:-${XMG_HOME:-/opt/xmg}/warp}"
}

_xmg_warp_save_probe_cache() {
    local raw="${1:-}"
    local line=""
    line="${raw%%$'\n'*}"
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [ -n "$line" ] || return 0

    local cache_f="" cache_dir=""
    cache_f="$(_xmg_warp_probe_cache_file)"
    cache_dir="${cache_f%/*}"
    mkdir -p "$cache_dir" 2>/dev/null || return 0
    printf '%s\n' "$line" > "$cache_f" 2>/dev/null || return 0
    return 0
}

_xmg_warp_last_probe_summary() {
    local cache_f="" line=""
    cache_f="$(_xmg_warp_probe_cache_file)"
    if [ -s "$cache_f" ]; then
        IFS= read -r line < "$cache_f" 2>/dev/null || line=""
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
    fi
    if [ -n "$line" ]; then
        printf '%s\n' "$line"
    else
        printf '未探测\n'
    fi
}

_xmg_warp_refresh_probe_cache() (
    trap '_xmg_warp_stop_ephemeral_socks' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM

    local print_ip=0 wait_hs=0 no_fallback=0 _arg=""
    for _arg in "$@"; do
        case "$_arg" in
            --print-ip)    print_ip=1 ;;
            --wait)        wait_hs=1 ;;
            --no-fallback) no_fallback=1 ;;
        esac
    done
    [ "${XMG_TEST_MODE:-0}" = "1" ] && return 0

    local p_url="" p_eph=0 tr="" ip="" loc="" colo="" warp="" tl="" tries=1 t_i=0
    [ "$wait_hs" -eq 1 ] && tries=5
    if _xmg_warp_select_probe_proxy p_url p_eph; then
        while [ "$t_i" -lt "$tries" ]; do
            t_i=$((t_i + 1))
            tr="$(curl -x "$p_url" -sSL --connect-timeout 3 --max-time 5 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
            if [ -n "$tr" ]; then
                ip=""; loc=""; colo=""; warp=""
                while IFS= read -r tl || [ -n "$tl" ]; do
                    tl="${tl%$'\r'}"
                    case "$tl" in
                        ip=*)   [ -n "$ip" ]   || ip="${tl#ip=}" ;;
                        loc=*)  [ -n "$loc" ]  || loc="${tl#loc=}" ;;
                        colo=*) [ -n "$colo" ] || colo="${tl#colo=}" ;;
                        warp=*) [ -n "$warp" ] || warp="${tl#warp=}" ;;
                    esac
                done <<< "$tr"
                [ -n "$ip" ] && break
            fi
            [ "$t_i" -lt "$tries" ] && sleep 0.5
        done
        [ "$p_eph" -eq 1 ] && _xmg_warp_stop_ephemeral_socks
    fi

    if [ -n "$ip" ]; then
        _xmg_warp_save_probe_cache "${ip} (${loc:-未知}, ${colo:-未知}, warp=${warp:-off})"
        [ "$print_ip" -eq 1 ] && printf '%s\n' "$ip"
        return 0
    fi

    if [ "$no_fallback" -eq 1 ]; then
        return 1
    fi

    _xmg_warp_ensure_net_detected
    local _ep="" _st="" _acc_raw=""
    _st="$(_xmg_warp_get_stack)"
    if [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        _acc_raw="$(< "$XMG_WARP_ACCOUNT_FILE")" 2>/dev/null || true
        if xmg_warp_is_ipv6_only; then
            _ep="$(_xmg_warp_json_str "$_acc_raw" "endpoint_v6")"
        else
            _ep="$(_xmg_warp_json_str "$_acc_raw" "endpoint_v4")"
        fi
    fi
    _xmg_warp_save_probe_cache "配置已更新 (${_ep:-默认}/${_st})，请按 4 实测出口"
    return 1
)

_xmg_warp_read_local_summary() {
    _xmg_warp_ensure_net_detected
    local is_enabled=0 cur_stack="dual" _sum_mode="全局接管"
    _xmg_warp_read_local_state is_enabled cur_stack
    _xmg_warp_is_split_active_ro && _sum_mode="部分分流"

    local status_str="未启用 (直连出站, 预设栈: $(_xmg_warp_stack_label "$cur_stack"))"
    if [ "$is_enabled" -eq 1 ]; then
        status_str="已启用 (${_sum_mode}, 协议栈: $(_xmg_warp_stack_label "$cur_stack"))"
    fi

    local cred_str="未注册 (可一键配置或导入)"
    if [ -f "$XMG_WARP_ACCOUNT_FILE" ]; then
        local _acc_raw="" _ep_v4="" _ep_v6="" _ep=""
        _acc_raw="$(< "$XMG_WARP_ACCOUNT_FILE")" 2>/dev/null || true
        _ep_v4="$(_xmg_warp_json_str "$_acc_raw" "endpoint_v4")"
        _ep_v6="$(_xmg_warp_json_str "$_acc_raw" "endpoint_v6")"
        if xmg_warp_is_ipv6_only; then
            _ep="${_ep_v6:-$_ep_v4}"
        else
            _ep="${_ep_v4:-$_ep_v6}"
        fi
        if [ -z "$_ep" ]; then
            local _state_f="${XMG_STATE_FILE:-${XMG_XRAY_STATE_DIR:-${XMG_ETC_DIR:-${XMG_HOME:-/opt/xmg}/etc}/xray}/state.env}" _sk="" _sv=""
            if [ -r "$_state_f" ]; then
                while IFS='=' read -r _sk _sv || [ -n "$_sk" ]; do
                    if [ "$_sk" = "WARP_ENDPOINT" ]; then
                        _sv="${_sv%$'\r'}"; _sv="${_sv#\"}"; _sv="${_sv%\"}"; _sv="${_sv//[[:space:]]/}"
                        [ -n "$_sv" ] && _ep="$_sv"
                        break
                    fi
                done < "$_state_f"
            fi
        fi
        cred_str="已就绪 (端点: ${_ep:-默认})"
    fi

    local probe_str=""
    probe_str="$(_xmg_warp_last_probe_summary)"

    printf '运行状态   : %s\n' "$status_str"
    printf '凭据与端点 : %s\n' "$cred_str"
    printf '最近出口   : %s\n' "$probe_str"
}

# ===== 交互菜单 (xmg_warp_menu 必须位于其他 xmg_warp_*_menu 之前，保证 menu.sh 扫描命中) =====

xmg_warp_menu() {
    _xmg_warp_load_common_lib || true
    local choice=""

    while true; do
        if declare -F xmg_ui_banner >/dev/null 2>&1; then
            xmg_ui_banner "WARP 全局出站管理 (Xray WireGuard)" "零网卡零路由修改 | GEO 分流请前往 Xray 管理"
        else
            [ "${XMG_NO_CLEAR:-0}" = "1" ] || clear 2>/dev/null || true
            echo "========== WARP 全局出站管理 (Xray WireGuard) =========="
            echo
        fi

        _xmg_warp_read_local_summary
        echo "------------------------------------------------------------"
        echo "1. 一键全自动配置 WARP 全局出站 (含端点优选与送中检测)"
        echo "2. 切换 WARP 协议栈 (仅 IPv4 / 仅 IPv6 / 双栈 IPv4 优先)"
        echo "3. 关闭 WARP 出站 (恢复直连)"
        echo "4. 查看运行状态 / YouTube Premium 送中与解锁测试"
        echo "5. 优选低延迟本地 Anycast 端点 (支持 --port 指定端口)"
        echo "6. 凭据与高级管理 (重注册避送中/导入/导出/卸载)"
        echo "7. 切换 / 轮换 WARP 出口 IP (换端点+重注册并自动生效)"
        echo "0. 返回"
        echo
        printf "请选择: "

        read -r choice || return 0

        case "$choice" in
            1)
                xmg_warp_auto_apply || true
                xmg_pause
                ;;
            2)
                local _cur_st="" _st_sel=""
                _cur_st="$(_xmg_warp_get_stack)"
                if declare -F xmg_ui_prompt_input >/dev/null 2>&1; then
                    if xmg_ui_prompt_input _st_sel "选择 WARP 协议栈 (ipv4 / ipv6 / dual)" "$_cur_st" 0; then
                        xmg_warp_stack_cmd "$_st_sel" || true
                        xmg_pause
                    fi
                else
                    printf "输入 WARP 协议栈 [ipv4/ipv6/dual] (当前 %s): " "$_cur_st"
                    read -r _st_sel || true
                    [ -n "$_st_sel" ] && xmg_warp_stack_cmd "$_st_sel" || true
                    xmg_pause
                fi
                ;;
            3)
                xmg_warp_disable || true
                xmg_pause
                ;;
            4)
                xmg_warp_status || true
                if declare -F xmg_ui_confirm >/dev/null 2>&1; then
                    if xmg_ui_confirm "是否继续执行流媒体 / YouTube Premium 送中 / ChatGPT 测试?" N; then
                        xmg_warp_test_unlock || true
                    fi
                fi
                xmg_pause
                ;;
            5)
                xmg_warp_optimize_endpoint || true
                xmg_pause
                ;;
            6)
                xmg_warp_manage_menu
                ;;
            7)
                xmg_warp_rotate_cmd || true
                xmg_pause
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                xmg_pause
                ;;
        esac
    done
}

xmg_warp_manage_menu() {
    _xmg_warp_load_common_lib || true
    local choice=""

    while true; do
        if declare -F xmg_ui_banner >/dev/null 2>&1; then
            xmg_ui_banner "WARP 高级管理与凭据维护" "协议栈 / 送中检测 / 凭据重注册 / 导入导出 / 卸载"
        else
            [ "${XMG_NO_CLEAR:-0}" = "1" ] || clear 2>/dev/null || true
            echo "========== WARP 高级管理与凭据维护 =========="
            echo
        fi

        echo "1. 启用 / 刷新 WARP 全局出站"
        echo "2. YouTube Premium 送中检测"
        echo "3. 导出 / 查看 Xray 原生 WireGuard 出站配置片段"
        echo "4. 重新注册 Cloudflare WARP 凭据 (含送中自动规避)"
        echo "5. 导入已有 WARP 凭据 (account.json)"
        echo "6. 清理 / 卸载 WARP 配置与凭据"
        echo "0. 返回"
        echo
        printf "请选择: "

        read -r choice || return 0

        case "$choice" in
            1)
                xmg_warp_enable global || true
                xmg_pause
                ;;
            2)
                xmg_warp_check_cn_cmd || true
                xmg_pause
                ;;
            3)
                xmg_warp_export_xray_outbound || true
                xmg_pause
                ;;
            4)
                xmg_warp_rekey_cmd || true
                xmg_pause
                ;;
            5)
                xmg_warp_import || true
                xmg_pause
                ;;
            6)
                xmg_warp_uninstall || true
                xmg_pause
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                xmg_pause
                ;;
        esac
    done
}
