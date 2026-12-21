#!/usr/bin/env bash
# shellcheck shell=bash
# coding: utf-8
#
# doctor.sh - XMG 远程 VPS 一键健康诊断工具
#
# 说明：
#   - 输出紧凑、信息密集的终端自检报告卡片
#   - 检查 [环境]、[网络]、[资源]、[内核]、[Xray]、[DNS] 六大核心维度的运行状态
#   - 纯 Bash 内建实现，零 jq / 零 python 外部依赖
#   - 支持 xmg doctor [--dry-run] 非交互 CLI 调用，返回码 0(正常) 或 1(严重故障)
#   - 在主菜单提供交互自检入口
#

if [ -z "${BASH_VERSION:-}" ]; then
    echo "doctor.sh: requires bash" >&2
    return 1 2>/dev/null || exit 1
fi

# ===== 安全加载 =====
if [ "${XMG_DOCTOR_SH_LOADED:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi
XMG_DOCTOR_SH_LOADED=1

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

# XMG_MENU_LABEL: 系统健康体检

# ===== 依赖安全引入 =====
_XMG_DOCTOR_LIBDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! declare -F xmg_detect_virt >/dev/null 2>&1; then
    if [ -f "$_XMG_DOCTOR_LIBDIR/detect.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_DOCTOR_LIBDIR/detect.sh"
    elif [ -f "${XMG_LIB_DIR:-/opt/xmg/lib}/detect.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-/opt/xmg/lib}/detect.sh"
    fi
fi

# 机型期望值（GOMEMLIMIT/GOMAXPROCS）来自 xray.sh，随安装包一同落盘
if ! declare -F xmg_xray_gomemlimit >/dev/null 2>&1; then
    if [ -f "$_XMG_DOCTOR_LIBDIR/xray.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_DOCTOR_LIBDIR/xray.sh"
    elif [ -f "${XMG_LIB_DIR:-/opt/xmg/lib}/xray.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-/opt/xmg/lib}/xray.sh"
    fi
fi

if ! declare -F xmg_service_active_read >/dev/null 2>&1; then
    if [ -f "$_XMG_DOCTOR_LIBDIR/system.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_DOCTOR_LIBDIR/system.sh"
    elif [ -f "${XMG_LIB_DIR:-/opt/xmg/lib}/system.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-/opt/xmg/lib}/system.sh"
    fi
fi

if ! declare -F xmg_color_init >/dev/null 2>&1; then
    if [ -f "$_XMG_DOCTOR_LIBDIR/common.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_DOCTOR_LIBDIR/common.sh"
    elif [ -f "${XMG_LIB_DIR:-/opt/xmg/lib}/common.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-/opt/xmg/lib}/common.sh"
    fi
fi
if ! declare -F xmg_state_get >/dev/null 2>&1; then
    # shellcheck source=state.sh
    source "$_XMG_DOCTOR_LIBDIR/state.sh"
fi
if ! declare -F xmg_firewall_missing_proxy_ports >/dev/null 2>&1; then
    # shellcheck source=firewall.sh
    source "$_XMG_DOCTOR_LIBDIR/firewall.sh"
fi
unset _XMG_DOCTOR_LIBDIR

# 基础日志兜底
if ! declare -F xmg_info >/dev/null 2>&1; then
    xmg_info()  { printf '[INFO] %s\n' "$*"; }
    xmg_warn()  { printf '[WARN] %s\n' "$*" >&2; }
    xmg_error() { printf '[ERROR] %s\n' "$*" >&2; }
    xmg_pause() { printf '\n按 Enter 返回...'; read -r _ || true; }
fi

# ==================================================================
# 核心采集函数
# ==================================================================

# 1. 采集内核 BBR 与队列算法
_xmg_doctor_get_congestion() {
    if [ -n "${MOCK_BBR_STATUS:-}" ]; then
        printf '%s' "$MOCK_BBR_STATUS"
        return 0
    fi
    local cc=""
    if [ -r /proc/sys/net/ipv4/tcp_congestion_control ]; then
        read -r cc < /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || true
    fi
    if [ -z "$cc" ] && command -v sysctl >/dev/null 2>&1; then
        cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || true)"
    fi
    printf '%s' "${cc:-unknown}"
}

_xmg_doctor_get_qdisc() {
    if [ -n "${MOCK_QDISC_STATUS:-}" ]; then
        printf '%s' "$MOCK_QDISC_STATUS"
        return 0
    fi
    local qd=""
    if [ -r /proc/sys/net/core/default_qdisc ]; then
        read -r qd < /proc/sys/net/core/default_qdisc 2>/dev/null || true
    fi
    if [ -z "$qd" ] && command -v sysctl >/dev/null 2>&1; then
        qd="$(sysctl -n net.core.default_qdisc 2>/dev/null || true)"
    fi
    # 部分 LXC/容器内核不暴露 default_qdisc，退回 tc 读根队列
    if [ -z "$qd" ] && command -v tc >/dev/null 2>&1; then
        qd="$(tc qdisc show 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "qdisc") {print $(i + 1); exit}}' || true)"
    fi
    printf '%s' "${qd:-未知}"
}

# 2. 采集 TCP 缓冲与连接跟踪上限
_xmg_doctor_get_tcp_buf() {
    local rmem=""
    if [ -r /proc/sys/net/ipv4/tcp_rmem ]; then
        read -r rmem < /proc/sys/net/ipv4/tcp_rmem 2>/dev/null || true
    fi
    if [ -z "$rmem" ] && [ -r /proc/sys/net/core/rmem_max ]; then
        read -r rmem < /proc/sys/net/core/rmem_max 2>/dev/null || true
    fi
    if [ -n "$rmem" ]; then
        printf '%s' "$rmem"
    else
        printf '系统默认'
    fi
}

_xmg_doctor_get_conntrack_max() {
    local ct=""
    local ct_file="${XMG_TUNE_CONNTRACK_FILE:-/proc/sys/net/netfilter/nf_conntrack_max}"
    if [ -r "$ct_file" ]; then
        read -r ct < "$ct_file" 2>/dev/null || true
    elif [ -r /proc/sys/net/nf_conntrack_max ]; then
        read -r ct < /proc/sys/net/nf_conntrack_max 2>/dev/null || true
    fi
    if [ -n "$ct" ]; then
        printf '%s' "$ct"
    else
        printf '未加载/无限制'
    fi
}

# 3. 采集内存与 Swap 概况
_xmg_doctor_get_memory_summary() {
    local total_mb=0 avail_mb=0
    total_mb="$(xmg_detect_mem_total_mb)"
    if { [ -n "${MOCK_MEM_TOTAL_KB:-}" ] || [ -n "${MOCK_MEM_TOTAL_MB:-}" ]; } && [ "${XMG_MEMINFO_FILE:-/proc/meminfo}" = "/proc/meminfo" ]; then
        avail_mb=$((total_mb * 7 / 10))
    else
        avail_mb="$(xmg_mem_available_mb 2>/dev/null || printf 0)"
    fi
    [ "$avail_mb" -le "$total_mb" ] || avail_mb="$total_mb"
    if [ "$total_mb" -gt 0 ]; then
        printf '%dMB (可用: %dMB, 已用: %d%%)' "$total_mb" "$avail_mb" "$(((total_mb - avail_mb) * 100 / total_mb))"
    else
        printf '未知'
    fi
}

_xmg_doctor_get_swap_summary() {
    local swap_total_kb=0
    local swap_free_kb=0
    local k="" v="" rest=""

    if [ -r /proc/meminfo ]; then
        while IFS=': ' read -r k v rest; do
            case "$k" in
                SwapTotal) swap_total_kb="${v//[!0-9]/}" ;;
                SwapFree) swap_free_kb="${v//[!0-9]/}" ;;
            esac
        done < /proc/meminfo
    fi

    if [ "$swap_total_kb" -gt 0 ]; then
        local total_mb=$((swap_total_kb / 1024))
        local free_mb=$((swap_free_kb / 1024))
        local used_mb=$((total_mb - free_mb))
        [ "$used_mb" -lt 0 ] && used_mb=0
        printf '%dMB (已用 %dMB)' "$total_mb" "$used_mb"
    else
        printf '未挂载'
    fi
}

# 3.1 磁盘占用：小盘机（20G 甚至更小）最常见的故障源是磁盘写满，
# Xray 日志/证书一旦写不进去就是整机不可用，必须进体检。
_xmg_doctor_disk_pct() {
    if [ -n "${MOCK_DISK_PCT:-}" ]; then
        printf '%s' "$MOCK_DISK_PCT"
        return 0
    fi
    local _fs="" _sz="" _used="" _avail="" _usep="" _mnt="" _pct=""
    while read -r _fs _sz _used _avail _usep _mnt; do
        [ "$_fs" = "Filesystem" ] && continue
        [ -n "$_usep" ] && _pct="${_usep//%/}"
    done < <(LC_ALL=C df -P / 2>/dev/null)
    [[ "$_pct" =~ ^[0-9]+$ ]] && printf '%s' "$_pct"
}

_xmg_doctor_get_disk_summary() {
    if [ -n "${MOCK_DISK_STATUS:-}" ]; then
        printf '%s' "$MOCK_DISK_STATUS"
        return 0
    fi
    local _fs="" _sz="" _u="" _a="" _p="" _m="" total="" used="" pct=""
    while read -r _fs _sz _u _a _p _m; do
        [ "$_fs" = "Filesystem" ] && continue
        if [ -n "$_sz" ] && [ -n "$_u" ]; then
            total="$_sz"; used="$_u"; pct="${_p//%/}"
        fi
    done < <(LC_ALL=C df -Ph / 2>/dev/null)
    if [ -z "$total" ]; then
        while read -r _fs _sz _u _a _p _m; do
            [ "$_fs" = "Filesystem" ] && continue
            if [ -n "$_sz" ] && [ -n "$_u" ]; then
                total="$_sz"; used="$_u"; pct="${_p//%/}"
            fi
        done < <(LC_ALL=C df -P / 2>/dev/null)
    fi
    if [ -n "${MOCK_DISK_PCT:-}" ]; then
        pct="$MOCK_DISK_PCT"
    fi
    if [ -n "$total" ] && [ -n "$used" ]; then
        printf '%s/%s (%s%%)' "$used" "$total" "${pct:-?}"
    else
        printf '未知'
    fi
}

# 4. 采集 Xray 状态与配置校验
_xmg_doctor_get_xray_version() {
    if [ -n "${MOCK_XRAY_VERSION:-}" ]; then
        printf '%s' "$MOCK_XRAY_VERSION"
        return 0
    fi
    local bin=""
    if declare -F xmg_xray_get_bin >/dev/null 2>&1; then
        bin="$(xmg_xray_get_bin 2>/dev/null || true)"
    elif command -v xray >/dev/null 2>&1; then
        bin="$(command -v xray)"
    elif [ -x /usr/local/bin/xray ]; then
        bin="/usr/local/bin/xray"
    elif [ -x /usr/bin/xray ]; then
        bin="/usr/bin/xray"
    fi

    if [ -n "$bin" ] && [ -x "$bin" ]; then
        local v=""
        v="$("$bin" version 2>/dev/null | head -n 1 || true)"
        printf '%s' "${v:-未知版本}"
    else
        printf '未安装'
    fi
}

_xmg_doctor_get_xray_status() {
    if [ -n "${MOCK_XRAY_STATUS:-}" ]; then
        printf '%s' "$MOCK_XRAY_STATUS"
        return 0
    fi

    # 内核都没装时，"stopped" 会被误读成服务异常；这里直接给"未安装"
    local bin=""
    if declare -F xmg_xray_get_bin >/dev/null 2>&1; then
        bin="$(xmg_xray_get_bin 2>/dev/null || true)"
    fi
    if [ -z "$bin" ]; then
        bin="$(command -v xray 2>/dev/null || true)"
    fi
    if [ -z "$bin" ] && [ -x /usr/local/bin/xray ]; then
        bin="/usr/local/bin/xray"
    fi
    if [ -z "$bin" ]; then
        printf '未安装'
        return 0
    fi

    if declare -F xmg_service_active_read >/dev/null 2>&1; then
        xmg_service_active_read "${XMG_XRAY_SERVICE:-xray}"
        return 0
    fi
    if command -v systemctl >/dev/null 2>&1; then
        if systemctl is-active --quiet "${XMG_XRAY_SERVICE:-xray}" 2>/dev/null; then
            printf 'running'
        else
            printf 'stopped'
        fi
        return 0
    fi
    printf 'unknown'
}

_xmg_doctor_validate_xray_config() {
    if [ -n "${MOCK_XRAY_CONFIG_VALID:-}" ]; then
        if [ "$MOCK_XRAY_CONFIG_VALID" = "1" ]; then
            return 0
        else
            return 1
        fi
    fi

    local cfg="${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}"
    if [ ! -f "$cfg" ]; then
        # 配置文件尚未创建：返回 2「未配置」，与「校验通过」区分开，
        # 否则全新机器上会显示「配置校验: OK」而实际一个配置都没有
        return 2
    fi

    local bin=""
    if declare -F xmg_xray_get_bin >/dev/null 2>&1; then
        bin="$(xmg_xray_get_bin 2>/dev/null || true)"
    elif command -v xray >/dev/null 2>&1; then
        bin="$(command -v xray)"
    fi

    if [ -n "$bin" ] && [ -x "$bin" ]; then
        if "$bin" run -test -format json -c "$cfg" >/dev/null 2>&1 || "$bin" run -test -c "$cfg" >/dev/null 2>&1 || "$bin" -test -config "$cfg" >/dev/null 2>&1; then
            return 0
        else
            return 1
        fi
    fi

    # 兜底：纯 Bash 基础 JSON 结构完整性校验（首字符 { 尾字符 }）
    local content=""
    content="$(tr -d '[:space:]' < "$cfg" 2>/dev/null || true)"
    if [[ "$content" == "{"*"}" ]]; then
        return 0
    fi
    return 1
}

_xmg_doctor_get_gomemlimit() {
    if [ -n "${MOCK_GOMEMLIMIT:-}" ]; then
        printf '%s' "$MOCK_GOMEMLIMIT"
        return 0
    fi
    local dropin="${XMG_SYSTEMD_DIR:-/etc/systemd/system}/${XMG_XRAY_SERVICE:-xray}.service.d/20-xmg.conf"
    if [ -r "$dropin" ]; then
        local line=""
        while IFS= read -r line || [ -n "$line" ]; do
            if [[ "$line" =~ GOMEMLIMIT=([^[:space:]\"]+) ]]; then
                printf '%s' "${BASH_REMATCH[1]}"
                return 0
            fi
        done < "$dropin"
    fi

    # OpenRC（Alpine）：内存抑制写在 XMG 生成的 init 脚本里
    local openrc_script="${XMG_INITD_DIR:-/etc/init.d}/${XMG_XRAY_SERVICE:-xray}"
    if [ -r "$openrc_script" ]; then
        local oline=""
        while IFS= read -r oline || [ -n "$oline" ]; do
            if [[ "$oline" =~ ^export[[:space:]]+GOMEMLIMIT=([^[:space:]]+) ]]; then
                printf '%s' "${BASH_REMATCH[1]}"
                return 0
            fi
        done < "$openrc_script"
    fi

    printf '未配置'
}

_xmg_doctor_get_gomaxprocs() {
    if [ -n "${MOCK_GOMAXPROCS:-}" ]; then
        printf '%s' "$MOCK_GOMAXPROCS"
        return 0
    fi
    local dropin="${XMG_SYSTEMD_DIR:-/etc/systemd/system}/${XMG_XRAY_SERVICE:-xray}.service.d/20-xmg.conf"
    if [ -r "$dropin" ]; then
        local line=""
        while IFS= read -r line || [ -n "$line" ]; do
            if [[ "$line" =~ GOMAXPROCS=([^[:space:]\"]+) ]]; then
                printf '%s' "${BASH_REMATCH[1]}"
                return 0
            fi
        done < "$dropin"
    fi
    local openrc_script="${XMG_INITD_DIR:-/etc/init.d}/${XMG_XRAY_SERVICE:-xray}"
    if [ -r "$openrc_script" ]; then
        local oline=""
        while IFS= read -r oline || [ -n "$oline" ]; do
            if [[ "$oline" =~ ^export[[:space:]]+GOMAXPROCS=([^[:space:]]+) ]]; then
                printf '%s' "${BASH_REMATCH[1]}"
                return 0
            fi
        done < "$openrc_script"
    fi
    printf '未配置'
}

# 机型升配/降配后，落盘的 Go 参数不会自动变化；体检时把差异显式告警
_xmg_doctor_go_param_drift() {
    declare -F xmg_xray_gomemlimit >/dev/null 2>&1 || return 0
    local actual_limit="" actual_procs="" expected_limit="" expected_procs="" msg=""
    actual_limit="$(_xmg_doctor_get_gomemlimit)"
    actual_procs="$(_xmg_doctor_get_gomaxprocs)"
    expected_limit="$(xmg_xray_gomemlimit 2>/dev/null || true)"
    if declare -F xmg_xray_gomaxprocs >/dev/null 2>&1; then
        expected_procs="$(xmg_xray_gomaxprocs 2>/dev/null || true)"
    fi
    if [ -n "$expected_limit" ] && [ -n "$actual_limit" ] && [ "$actual_limit" != "未配置" ] && [ "$actual_limit" != "$expected_limit" ]; then
        msg="GOMEMLIMIT ${actual_limit} -> ${expected_limit}"
    fi
    if [ -n "$expected_procs" ] && [ -n "$actual_procs" ] && [ "$actual_procs" != "未配置" ] && [ "$actual_procs" != "$expected_procs" ]; then
        if [ -n "$msg" ]; then
            msg="${msg}, "
        fi
        msg="${msg}GOMAXPROCS ${actual_procs} -> ${expected_procs}"
    fi
    if [ -n "$msg" ]; then
        printf '%s' "$msg"
    fi
    return 0
}

# NAT 端口映射机型：外部公网端口无法从本机探测，只能靠 --external-port 声明。
# 已启用代理却没声明时，客户端拿到的是内网端口，连不上却看不出原因，体检时先点出来。
_xmg_doctor_external_port_hint() {
    [ "${XMG_NET_NAT:-0}" = "1" ] || return 0
    if ! declare -F xmg_state_get >/dev/null 2>&1; then
        local lib_dir="${XMG_LIB_DIR:-/opt/xmg/lib}"
        [ -r "$lib_dir/state.sh" ] || return 0
        # shellcheck source=/dev/null
        source "$lib_dir/state.sh" >/dev/null 2>&1 || return 0
    fi
    declare -F xmg_state_load >/dev/null 2>&1 && xmg_state_load >/dev/null 2>&1 || true

    local global_ext="" missing="" name="" on="" ext=""
    global_ext="$(xmg_state_get PROXY_EXTERNAL_PORT "" 2>/dev/null || true)"
    case "$global_ext" in
        ''|*[!0-9]*) global_ext="" ;;
        *)
            if [ "$global_ext" -lt 1 ] || [ "$global_ext" -gt 65535 ]; then
                global_ext=""
            fi
            ;;
    esac

    for name in VLESS REALITY SS2022; do
        on="$(xmg_state_get "PROXY_${name}_ENABLED" 0 2>/dev/null || printf 0)"
        [ "$on" = "1" ] || continue
        ext="$(xmg_state_get "PROXY_${name}_EXTERNAL_PORT" "" 2>/dev/null || true)"
        case "$ext" in
            ''|*[!0-9]*) ext="" ;;
            *)
                if [ "$ext" -lt 1 ] || [ "$ext" -gt 65535 ]; then
                    ext=""
                fi
                ;;
        esac
        [ -n "$ext" ] || ext="$global_ext"
        [ -n "$ext" ] || missing="$missing $name"
    done

    [ -n "$missing" ] || return 0
    printf 'NAT 机型未声明外部映射端口 (%s)，客户端链接将使用内网端口；可执行: xmg proxy apply --external-port <公网端口>' "${missing# }"
    return 0
}

# bufferSize 与当前机型推荐分档不一致时的非致命建议提示（绝不影响退出码）
_xmg_doctor_buffer_drift_hint() {
    local sf="${XMG_STATE_FILE:-${XMG_ETC_DIR:-${XMG_HOME:-/opt/xmg}/etc}/xray/state.env}"
    [ -f "$sf" ] || return 0

    if ! declare -F xmg_state_adaptive_buffer_size >/dev/null 2>&1 || ! declare -F xmg_state_get >/dev/null 2>&1; then
        local _lib_dir="" _sf_lib=""
        _lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
        for _sf_lib in "$_lib_dir/state.sh" "${XMG_LIB_DIR:-${XMG_HOME:-/opt/xmg}/lib}/state.sh"; do
            if [ -r "$_sf_lib" ]; then
                # shellcheck source=/dev/null
                source "$_sf_lib" >/dev/null 2>&1 || true
                break
            fi
        done
    fi
    declare -F xmg_state_get >/dev/null 2>&1 || return 0
    declare -F xmg_state_adaptive_buffer_size >/dev/null 2>&1 || return 0
    declare -F xmg_state_load >/dev/null 2>&1 && xmg_state_load >/dev/null 2>&1 || true

    [ "$(xmg_state_get XMG_BUFFER_AUTO 1)" != 0 ] || return 0
    local cur_buf="" rec_buf=""
    cur_buf="$(xmg_state_get XMG_BUFFER_SIZE "" 2>/dev/null || true)"
    rec_buf="$(xmg_state_adaptive_buffer_size 2>/dev/null || true)"
    if [ -n "$cur_buf" ] && [ -n "$rec_buf" ] && [ "$cur_buf" != "$rec_buf" ]; then
        printf 'bufferSize=%s，当前机型推荐 %s (可执行 xmg proxy apply --buffer-size auto 同步)' "$cur_buf" "$rec_buf"
    fi
    return 0
}

_xmg_doctor_udp_port_listening() {
    local port="$1" hex="" file="" sl="" addr="" rem="" state="" rest=""
    case "$port" in ''|*[!0-9]*) return 1 ;; esac
    [ "${#port}" -le 5 ] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || return 1
    printf -v hex '%04X' "$port"
    for file in "${XMG_PROC_NET_UDP_FILE:-/proc/net/udp}" "${XMG_PROC_NET_UDP6_FILE:-/proc/net/udp6}"; do
        [ -r "$file" ] || continue
        while read -r sl addr rem state rest; do
            if [ "${addr##*:}" = "$hex" ] || [ "${addr##*:}" = "${hex,,}" ]; then
                [ "${state^^}" = 07 ] && return 0
            fi
        done < "$file"
    done
    return 1
}

_xmg_doctor_get_listening_ports() {
    if [ -n "${MOCK_LISTENING_PORTS:-}" ]; then
        printf '%s' "$MOCK_LISTENING_PORTS"
        return 0
    fi
    local name="" port="" status="" result="" udp=0 any=0
    for name in SOCKS VLESS REALITY SS2022; do
        [ "$(xmg_state_get "PROXY_${name}_ENABLED" 0)" = 1 ] || continue
        any=1
        port="$(xmg_state_get "PROXY_${name}_PORT" '')"
        case "$port" in ''|*[!0-9]*) result="${result}${result:+,}FAIL($name 无效端口)"; continue ;; esac
        status="$(xmg_port_status "$port" 2>/dev/null || printf closed)"
        if [ "$status" = listen ]; then
            result="${result}${result:+,}${port}/tcp"
        else
            result="${result}${result:+,}FAIL(${port}/tcp 未监听)"
        fi
        udp=0
        [ "$name" != SS2022 ] || udp=1
        if [ "$name" = SOCKS ] && [ "$(xmg_state_get PROXY_SOCKS_UDP 0)" = 1 ]; then udp=1; fi
        if [ "$udp" = 1 ]; then
            if _xmg_doctor_udp_port_listening "$port"; then
                result="${result},${port}/udp"
            else
                result="${result},FAIL(${port}/udp 未监听)"
            fi
        fi
    done
    if [ "$any" = 0 ]; then
        printf '未配置入站'
    else
        printf '%s' "$result"
    fi
}

# 5. 提取 Xray 生效或预期的 DoH 配置
_xmg_doctor_xray_dns() {
    if [ -n "${MOCK_DOH_ADDR:-}" ]; then
        printf '%s' "$MOCK_DOH_ADDR"
        return 0
    fi
    local cfg="${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}"
    local doh=""
    if [ -r "$cfg" ]; then
        doh="$(grep -oE 'https\+local://[^"]+' "$cfg" 2>/dev/null | head -n 1 || true)"
    fi
    if [ -z "$doh" ]; then
        if [ "${XMG_NET_IPV4:-0}" = "0" ] && [ "${XMG_NET_IPV6:-0}" = "1" ]; then
            doh="https+local://[2606:4700:4700::1111]/dns-query"
        else
            doh="https+local://1.1.1.1/dns-query"
        fi
    fi
    printf '%s' "$doh"
}

_xmg_doctor_get_dns_info() {
    local doh="" out_strat=""
    doh="$(_xmg_doctor_xray_dns)"

    local cfg="${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}"
    if [ -n "${MOCK_DOMAIN_STRATEGY:-}" ]; then
        out_strat="$MOCK_DOMAIN_STRATEGY"
    elif [ -r "$cfg" ]; then
        out_strat="$(grep -oE '"domainStrategy"[[:space:]]*:[[:space:]]*"[^"]+"' "$cfg" 2>/dev/null | head -n 1 | cut -d'"' -f4 || true)"
    fi
    if [ -z "$out_strat" ]; then
        if [ "${XMG_NET_IPV4:-0}" = "0" ] && [ "${XMG_NET_IPV6:-0}" = "1" ]; then
            out_strat="UseIPv6"
        else
            out_strat="UseIP"
        fi
    fi

    printf '%s|%s\n' "$doh" "$out_strat"
}

# 5.1 检查 TLS 证书剩余有效天数
_xmg_doctor_get_cert_status() {
    if [ -n "${MOCK_CERT_STATUS:-}" ]; then
        printf '%s' "$MOCK_CERT_STATUS"
        return 0
    fi
    local cert_file=""
    if declare -F xmg_state_get >/dev/null 2>&1; then
        cert_file="$(xmg_state_get PROXY_VLESS_CERT_FILE "" 2>/dev/null || true)"
    fi
    if [ -z "$cert_file" ] || [ ! -f "$cert_file" ]; then
        local def_cert="${XMG_HOME:-/opt/xmg}/etc/xray/certs/fullchain.crt"
        if [ -f "$def_cert" ]; then
            cert_file="$def_cert"
        fi
    fi

    if [ -z "$cert_file" ] || [ ! -f "$cert_file" ]; then
        printf '未配置'
        return 0
    fi

    if command -v openssl >/dev/null 2>&1; then
        # 用 -checkend 判有效期，不解析日期字符串：
        # openssl 输出 "Nov  7 13:49:17 2026 GMT"，BusyBox date -d 解析不了，
        # 在 Alpine 上会把有效证书误判成「已过期」。
        if ! openssl x509 -checkend 0 -noout -in "$cert_file" >/dev/null 2>&1; then
            printf '已过期'
            return 0
        fi
        if ! openssl x509 -checkend $((15 * 86400)) -noout -in "$cert_file" >/dev/null 2>&1; then
            printf '即将过期 (剩余不足 15 天)'
            return 0
        fi
        local days=""
        days="$(_xmg_doctor_cert_days_left "$cert_file" 2>/dev/null || true)"
        if [ -n "$days" ]; then
            printf '有效 (剩余 %d 天)' "$days"
        else
            printf '有效'
        fi
        return 0
    fi
    printf '已就绪'
}

# 剩余天数：仅在 date 能解析 openssl 日期（GNU coreutils）时给出，
# BusyBox 环境返回空由调用方降级为「有效」，绝不给出错误天数。
_xmg_doctor_cert_days_left() {
    local cert_file="$1"
    local end_date="" end_ts="" now_ts=""

    end_date="$(LC_ALL=C openssl x509 -enddate -noout -in "$cert_file" 2>/dev/null | cut -d= -f2 || true)"
    [ -n "$end_date" ] || return 1
    end_ts="$(LC_ALL=C date -d "$end_date" +%s 2>/dev/null || true)"
    case "$end_ts" in
        ''|0|*[!0-9]*) return 1 ;;
    esac
    now_ts="$(date +%s)"
    printf '%d' $(( (end_ts - now_ts) / 86400 ))
}

# 5.2 探测当前 DoH 解析连通性与网络延迟
_xmg_doctor_get_doh_latency() {
    if [ "${_XMG_DOCTOR_DRY_RUN:-0}" = 1 ]; then printf "跳过 (dry-run)"; return 0; fi
    if [ -n "${MOCK_DOH_LATENCY:-}" ]; then
        printf '%s' "$MOCK_DOH_LATENCY"
        return 0
    fi
    if [ "${XMG_TEST_MODE:-0}" = "1" ]; then
        printf '35ms (优秀)'
        return 0
    fi

    local doh_addr="${1:-}"
    if [ -z "$doh_addr" ]; then
        doh_addr="$(_xmg_doctor_xray_dns)"
    fi
    local doh_url=""
    case "$doh_addr" in
        https+local://*) doh_url="https://${doh_addr#https+local://}" ;;
        https://*)        doh_url="$doh_addr" ;;
        *)
            if [ "${XMG_NET_IPV4:-0}" = "0" ] && [ "${XMG_NET_IPV6:-0}" = "1" ]; then
                doh_url="https://[2606:4700:4700::1111]/dns-query"
            else
                doh_url="https://1.1.1.1/dns-query"
            fi
            ;;
    esac

    if command -v curl >/dev/null 2>&1; then
        local rtt=""
        rtt="$(curl -s -o /dev/null -w "%{time_connect}\n" --connect-timeout 2 --max-time 4 "$doh_url" 2>/dev/null || true)"
        if [ -n "$rtt" ] && [ "$rtt" != "0.000" ] && [ "$rtt" != "0.000000" ]; then
            local ms
            ms="$(awk -v t="$rtt" 'BEGIN { printf "%.0f", t * 1000 }' 2>/dev/null || echo 0)"
            if [ "$ms" -lt 80 ]; then
                printf '%dms (优秀)' "$ms"
            elif [ "$ms" -lt 200 ]; then
                printf '%dms (良好)' "$ms"
            else
                printf '%dms (较高)' "$ms"
            fi
            return 0
        fi
    fi
    printf '超时/不可达'
}

# 5.3 检查 WARP 出站状态
_xmg_doctor_get_warp_status() {
    local w_on="" w_stack=""
    if declare -F xmg_state_get >/dev/null 2>&1; then
        w_on="$(xmg_state_get WARP_ENABLED "" 2>/dev/null || true)"
        w_stack="$(xmg_state_get WARP_STACK "" 2>/dev/null || true)"
    fi
    # 与 warp.sh/menu.sh/monitor.sh 保持统一权威优先级：warp.env 覆盖 state.env
    local w_env="${XMG_WARP_ENV_FILE:-${XMG_HOME:-/opt/xmg}/warp/warp.env}"
    if [ -f "$w_env" ]; then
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
                WARP_ENABLED) [ -n "$_wv" ] && w_on="$_wv" ;;
                WARP_STACK)   [ -n "$_wv" ] && w_stack="$_wv" ;;
            esac
        done < "$w_env"
    fi
    if [ "$w_on" != "1" ]; then
        printf '未启用'
        return 0
    fi
    [ -n "$w_stack" ] || w_stack="dual"

    local _is_split=0 _g_en="1" _g_ws="0"
    if [ "${XMG_XRAY_GEO_DISABLE:-0}" != "1" ]; then
        if declare -F _xmg_warp_is_split_active_ro >/dev/null 2>&1; then
            _xmg_warp_is_split_active_ro && _is_split=1
        else
            if declare -F xmg_state_get >/dev/null 2>&1; then
                _g_en="$(xmg_state_get XRAY_GEO_ENABLED 1 2>/dev/null || echo 1)"
                _g_ws="$(xmg_state_get XRAY_GEO_WARP_SPLIT 0 2>/dev/null || echo 0)"
            fi
            if [ "$_g_en" = "1" ] && [ "$_g_ws" = "1" ]; then
                local _gs_f="${XMG_XRAY_GEOSITE_FILE:-${XMG_XRAY_ASSET_DIR:-${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}}/geosite.dat}"
                local _gs_min="${XMG_XRAY_GEOSITE_MIN_BYTES:-65536}" _gs_sz=0
                if [ -r "$_gs_f" ]; then
                    _gs_sz="$(wc -c < "$_gs_f" 2>/dev/null || printf '0')"
                    _gs_sz="${_gs_sz//[[:space:]]/}"
                    [[ "$_gs_sz" =~ ^[0-9]+$ ]] && [ "$_gs_sz" -ge "$_gs_min" ] && _is_split=1
                fi
            fi
        fi
    fi
    local _mode_lbl="全局"
    [ "$_is_split" -eq 1 ] && _mode_lbl="分流"

    if [ "${XMG_TEST_MODE:-0}" = "1" ] || [ "${_XMG_DOCTOR_DRY_RUN:-0}" = 1 ]; then
        printf '已启用 (%s/%s)' "$_mode_lbl" "$w_stack"
        return 0
    fi

    local cfg="${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}"
    if [ -r "$cfg" ] && ! grep -q '"warp-out"' "$cfg" 2>/dev/null; then
        printf '状态异常 (已启用但配置缺少 warp-out，建议执行 xmg warp enable)'
        return 0
    fi

    # 分流模式下 cloudflare.com/cdn-cgi/trace 走 direct 而非 warp-out，不得经主 SOCKS 误报为 warp=off
    if [ "$_is_split" -eq 1 ]; then
        printf '已启用 (分流/%s, 配置就绪; 非预设域名走直连)' "$w_stack"
        return 0
    fi

    if declare -F _xmg_warp_local_socks_proxy_url >/dev/null 2>&1; then
        local p_url="" p_trace="" p_warp="" p_ip=""
        p_url="$(_xmg_warp_local_socks_proxy_url 2>/dev/null || true)"
        if [ -n "$p_url" ]; then
            p_trace="$(curl -x "$p_url" -sSL --connect-timeout 3 --max-time 5 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
            if [ -n "$p_trace" ]; then
                local _tk="" _tv=""
                while IFS='=' read -r _tk _tv; do
                    case "$_tk" in
                        warp) [ -z "$p_warp" ] && p_warp="${_tv%$'\r'}" ;;
                        ip)   [ -z "$p_ip" ]   && p_ip="${_tv%$'\r'}" ;;
                    esac
                done <<< "$p_trace"
                printf '已启用 (全局/%s, 握手正常: warp=%s, 出口: %s)' "$w_stack" "${p_warp:-off}" "${p_ip:-未知}"
                return 0
            fi
        fi
    fi

    printf '已启用 (全局/%s, 配置就绪)' "$w_stack"
}

# 5.4 检查 Xray 服务端 GEO 分流与资产完整性
_xmg_doctor_get_geo_status() {
    local g_on="" asset_dir="" site_f="" ip_f=""
    if declare -F xmg_state_get >/dev/null 2>&1; then
        g_on="$(xmg_state_get XRAY_GEO_ENABLED 1 2>/dev/null || echo 1)"
    else
        g_on="1"
    fi
    if [ "$g_on" != "1" ]; then
        printf '未启用'
        return 0
    fi
    asset_dir="${XMG_XRAY_ASSET_DIR:-${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}}"
    site_f="${XMG_XRAY_GEOSITE_FILE:-$asset_dir/geosite.dat}"
    ip_f="${XMG_XRAY_GEOIP_FILE:-$asset_dir/geoip.dat}"
    local min_site="${XMG_XRAY_GEOSITE_MIN_BYTES:-65536}" min_ip="${XMG_XRAY_GEOIP_MIN_BYTES:-32768}"
    local site_sz=0 ip_sz=0 miss=""
    [ -r "$site_f" ] && site_sz="$(wc -c < "$site_f" 2>/dev/null | tr -d '[:space:]')"
    [ -r "$ip_f" ] && ip_sz="$(wc -c < "$ip_f" 2>/dev/null | tr -d '[:space:]')"
    [[ "$site_sz" =~ ^[0-9]+$ ]] || site_sz=0
    [[ "$ip_sz" =~ ^[0-9]+$ ]] || ip_sz=0
    if [ "$site_sz" -lt "$min_site" ]; then miss="geosite.dat"; fi
    if [ "$ip_sz" -lt "$min_ip" ]; then miss="${miss:+$miss, }geoip.dat"; fi
    if [ -n "$miss" ]; then
        printf '已启用 (缺少或异常 %s，建议执行 xmg xray geo update)' "$miss"
        return 0
    fi
    printf '已启用 (geosite.dat + geoip.dat 就绪)'
}

# 6. 采集防火墙状态
_xmg_doctor_get_firewall_status() {
    if [ -n "${MOCK_FIREWALL_STATUS:-}" ]; then
        printf '%s' "$MOCK_FIREWALL_STATUS"
        return 0
    fi
    if command -v ufw >/dev/null 2>&1; then
        local ufw_out
        ufw_out="$(ufw status 2>/dev/null || true)"
        if [[ "$ufw_out" == *"Status: active"* ]]; then
            printf 'ufw (active)'
            return 0
        fi
    fi
    # XMG iptables 后端（Alpine）：XMG-IN 链挂到 INPUT 才算真正生效
    if command -v iptables >/dev/null 2>&1; then
        if iptables -S INPUT 2>/dev/null | grep -- '-j XMG-IN' >/dev/null; then
            printf 'xmg-iptables (active)'
            return 0
        fi
    fi
    if command -v nft >/dev/null 2>&1; then
        local nft_rules
        nft_rules="$(nft list ruleset 2>/dev/null || true)"
        if [ -n "$nft_rules" ]; then
            printf 'nftables (active)'
            return 0
        fi
    fi
    printf '未启用/未配置'
}

# 7. 采集真实 SSH 端口
_xmg_doctor_get_ssh_port() {
    if [ -n "${MOCK_SSH_PORT:-}" ]; then
        printf '%s' "$MOCK_SSH_PORT"
        return 0
    fi
    if declare -F xmg_ssh_get_port >/dev/null 2>&1; then
        local p
        p="$(xmg_ssh_get_port 2>/dev/null || true)"
        if [ -n "$p" ]; then
            printf '%s' "$p"
            return 0
        fi
    fi
    local sshd_bin=""
    if command -v sshd >/dev/null 2>&1; then
        sshd_bin="$(command -v sshd)"
    elif [ -x /usr/sbin/sshd ]; then
        sshd_bin="/usr/sbin/sshd"
    fi
    if [ -n "$sshd_bin" ]; then
        local val
        val="$("$sshd_bin" -T 2>/dev/null | awk '$1=="port"{print $2; exit}' || true)"
        if [ -n "$val" ]; then
            printf '%s' "$val"
            return 0
        fi
    fi
    local _ssh_f="" _ssh_line="" _ssh_k="" _ssh_v=""
    for _ssh_f in "${XMG_SSH_DROPIN_CONF:-/etc/ssh/sshd_config.d/00-xmg-security.conf}" /etc/ssh/sshd_config.d/*.conf "${XMG_SSH_CONFIG:-/etc/ssh/sshd_config}"; do
        [ -r "$_ssh_f" ] || continue
        while IFS= read -r _ssh_line || [ -n "$_ssh_line" ]; do
            _ssh_line="${_ssh_line#"${_ssh_line%%[![:space:]]*}"}"
            case "$_ssh_line" in ''|'#'*) continue ;; esac
            _ssh_k="${_ssh_line%%[[:space:]]*}"
            if [ "${_ssh_k,,}" = "port" ]; then
                _ssh_v="${_ssh_line#*[[:space:]]}"
                _ssh_v="${_ssh_v%%[[:space:]]*}"
                if [[ "$_ssh_v" =~ ^[0-9]+$ ]]; then
                    printf '%s' "$_ssh_v"
                    return 0
                fi
            fi
        done < "$_ssh_f"
    done
    printf '22'
}

# 8. 采集 NTP 时钟同步状态与偏差
_xmg_doctor_get_ntp_status() {
    if [ -n "${MOCK_NTP_STATUS:-}" ]; then
        printf '%s' "$MOCK_NTP_STATUS"
        return 0
    fi
    local offset=""
    local synced=""
    if command -v timedatectl >/dev/null 2>&1; then
        synced="$(timedatectl show -p NTPSynchronized --value 2>/dev/null || true)"
        if [ "$synced" = "yes" ]; then
            offset="$(timedatectl timesync-status 2>/dev/null | awk -F': ' '/Offset:/ {print $2; exit}' || true)"
            if [ -n "$offset" ]; then
                printf '已同步 (偏差: %s)' "$offset"
            else
                printf '已同步'
            fi
            return 0
        fi
        local status_out
        status_out="$(timedatectl status 2>/dev/null || true)"
        if [[ "$status_out" == *"synchronized: yes"* ]]; then
            printf '已同步'
            return 0
        fi
    fi
    if command -v chronyc >/dev/null 2>&1; then
        local sys_time
        sys_time="$(chronyc tracking 2>/dev/null | awk -F': ' '/System time/ {print $2; exit}' || true)"
        if [ -n "$sys_time" ]; then
            printf '已同步 (偏差: %s)' "$sys_time"
            return 0
        fi
    fi
    # Alpine 常见：openntpd / busybox ntpd —— 没有 timedatectl，也没有 chronyc
    if command -v ntpctl >/dev/null 2>&1; then
        if [ -n "$(ntpctl -s status 2>/dev/null || true)" ]; then
            printf '已启用 (openntpd)'
            return 0
        fi
    fi
    if declare -F xmg_svc_is_active >/dev/null 2>&1 && xmg_svc_is_active ntpd 2>/dev/null; then
        printf '已启用 (busybox ntpd)'
        return 0
    fi
    printf '未同步/未配置'
}

# ==================================================================
# 自检主运行器
# ==================================================================
xmg_doctor_run() {
    local dry_run=0
    local arg=""
    for arg in "$@"; do
        if [ "$arg" = "--dry-run" ]; then
            dry_run=1
        fi
    done

    local _XMG_DOCTOR_DRY_RUN="$dry_run"
    # dry-run 仅禁止主动网络探测；本地只读采集仍执行。
    local XMG_TEST_MODE="${XMG_TEST_MODE:-0}"
    [ "$dry_run" != 1 ] || XMG_TEST_MODE=1

    # 初始化颜色
    if declare -F xmg_color_init >/dev/null 2>&1; then
        xmg_color_init
    fi

    # 体检要读入站开关、端口、证书路径，而 state.env 不会自动进内存。
    # 必须在主 shell 加载：放进 $(...) 采集函数里只影响子 shell，
    # 证书那一段照样读不到 PROXY_VLESS_CERT_FILE。
    if [ -f "${XMG_STATE_FILE:-${XMG_HOME:-/opt/xmg}/etc/xray/state.env}" ]; then
        xmg_state_load >/dev/null 2>&1 || true
    fi

    local c_reset="${XMG_C_RESET:-}"
    local c_bold="${XMG_C_BOLD:-}"
    local c_green="${XMG_C_GREEN:-}"
    local c_red="${XMG_C_RED:-}"
    local c_yellow="${XMG_C_YELLOW:-}"
    local c_cyan="${XMG_C_CYAN:-}"

    local has_critical=0

    # 1. 环境采集
    local virt="unknown"
    if declare -F xmg_detect_virt >/dev/null 2>&1; then
        virt="$(xmg_detect_virt)"
    fi

    local mem_prof="mid"
    if declare -F xmg_detect_mem_profile >/dev/null 2>&1; then
        mem_prof="$(xmg_detect_mem_profile)"
    fi

    local container_status="特权 (正常)"
    if declare -F xmg_detect_container_restricted >/dev/null 2>&1; then
        if ! xmg_detect_container_restricted; then
            container_status="受限容器"
        fi
    fi

    # 2. 网络采集
    if declare -F xmg_detect_network >/dev/null 2>&1; then
        xmg_detect_network
    fi
    local net_v4="${XMG_NET_IPV4:-0}"
    local net_v6="${XMG_NET_IPV6:-0}"
    local net_nat="${XMG_NET_NAT:-0}"
    local net_nat64="${XMG_NET_NAT64:-0}"

    local v4_str="禁用/无"
    [ "$net_v4" = "1" ] && v4_str="正常"
    local v6_str="禁用/无"
    [ "$net_v6" = "1" ] && v6_str="正常"
    local nat_str="否"
    [ "$net_nat" = "1" ] && nat_str="是 (NAT)"
    local nat64_str="不支持"
    [ "$net_nat64" = "1" ] && nat64_str="支持"

    # 3. 资源采集
    local mem_summary=""
    mem_summary="$(_xmg_doctor_get_memory_summary)"
    local swap_summary=""
    swap_summary="$(_xmg_doctor_get_swap_summary)"
    local disk_summary=""
    disk_summary="$(_xmg_doctor_get_disk_summary)"

    # 4. 内核与网络调优采集
    local bbr_cc=""
    bbr_cc="$(_xmg_doctor_get_congestion)"
    local qdisc=""
    qdisc="$(_xmg_doctor_get_qdisc)"
    local tcp_buf=""
    tcp_buf="$(_xmg_doctor_get_tcp_buf)"
    local conntrack_max=""
    conntrack_max="$(_xmg_doctor_get_conntrack_max)"

    # 5. Xray 核心运行状态
    local xray_ver=""
    xray_ver="$(_xmg_doctor_get_xray_version)"
    local xray_st=""
    xray_st="$(_xmg_doctor_get_xray_status)"
    local cfg_valid_str="OK"
    local cfg_rc=0
    _xmg_doctor_validate_xray_config || cfg_rc=$?
    case "$cfg_rc" in
        0) cfg_valid_str="OK" ;;
        2) cfg_valid_str="未配置" ;;
        *) cfg_valid_str="FAIL"; has_critical=1 ;;
    esac
    local gomemlimit=""
    gomemlimit="$(_xmg_doctor_get_gomemlimit)"
    local listen_ports=""
    listen_ports="$(_xmg_doctor_get_listening_ports)"

    case "$xray_st" in stopped|failed|inactive|dead) has_critical=1 ;; esac
    [[ "$listen_ports" != *FAIL* ]] || has_critical=1
    local missing_fw=""
    missing_fw="$(xmg_firewall_missing_proxy_ports 2>/dev/null || true)"
    if [ -n "$missing_fw" ]; then
        listen_ports="$listen_ports; FAIL(防火墙未放行 $missing_fw)"
        has_critical=1
    fi

    # 6. DNS 与出站解析（真实读取，绝不无条件覆写）
    local dns_info=""
    dns_info="$(_xmg_doctor_get_dns_info)"
    local doh_addr="${dns_info%%|*}"
    local out_resolve="${dns_info##*|}"

    # 7. 安全与系统体检项（防火墙、SSH 端口、NTP 时钟）
    local fw_status=""
    fw_status="$(_xmg_doctor_get_firewall_status)"
    local ssh_port=""
    ssh_port="$(_xmg_doctor_get_ssh_port)"
    local ntp_status=""
    ntp_status="$(_xmg_doctor_get_ntp_status)"

    # 8. Critical 联合判定规则
    # 磁盘写满（>=95%）与配置语法错误同级：Xray 写不了日志/证书就整机不可用
    local disk_pct=""
    disk_pct="$(_xmg_doctor_disk_pct)"
    if [ -n "$disk_pct" ] && [ "$disk_pct" -ge 95 ] 2>/dev/null; then
        has_critical=1
    fi
    if [ "${MOCK_NTP_CRITICAL:-0}" = "1" ]; then
        has_critical=1
    fi
    # 显式故障模拟覆盖
    if [ "${MOCK_DOCTOR_FAIL:-0}" = "1" ]; then
        has_critical=1
    fi

    local width="${COLUMNS:-80}" rule="" divider=""
    case "$width" in ''|*[!0-9]*) width=80 ;; esac
    [ "$width" -le 80 ] || width=80
    [ "$width" -ge 20 ] || width=20
    printf -v rule '%*s' "$width" ''
    divider="${rule// /-}"; rule="${rule// /=}"
    # ================= 终端卡片输出 =================
    printf '%s%s%s\n' "$c_cyan" "$rule" "$c_reset"
    printf '%sXMG VPS 健康诊断报告 (Doctor)%s\n' "$c_bold" "$c_reset"
    printf '%s%s%s\n' "$c_cyan" "$rule" "$c_reset"

    local render_mode="纯Bash (零依赖)"
    if command -v jq >/dev/null 2>&1; then
        render_mode="jq + 纯Bash"
    fi

    # [环境]
    printf '%s[环境]%s 架构: %s%s%s | 内存分档: %s%s%s | 容器特权: %s%s%s | 渲染引擎: %s%s%s\n' \
        "$c_bold" "$c_reset" \
        "$c_cyan" "$virt" "$c_reset" \
        "$c_cyan" "$mem_prof" "$c_reset" \
        "$c_cyan" "$container_status" "$c_reset" \
        "$c_cyan" "$render_mode" "$c_reset"

    # [系统] 发行版 / init / 包管理器（Alpine 与 Debian 系的差异在此一览）
    xmg_os_detect
    printf '%s[系统]%s 发行版: %s%s%s | Init: %s%s%s | 包管理: %s%s%s\n' \
        "$c_bold" "$c_reset" \
        "$c_cyan" "${XMG_OS_PRETTY:-unknown}" "$c_reset" \
        "$c_cyan" "${XMG_INIT_SYSTEM:-unknown}" "$c_reset" \
        "$c_cyan" "$(xmg_pkg_mgr)" "$c_reset"

    # [网络]
    printf '%s[网络]%s IPv4: %s%s%s | IPv6: %s%s%s | NAT: %s%s%s | NAT64: %s%s%s\n' \
        "$c_bold" "$c_reset" \
        "$c_cyan" "$v4_str" "$c_reset" \
        "$c_cyan" "$v6_str" "$c_reset" \
        "$c_cyan" "$nat_str" "$c_reset" \
        "$c_cyan" "$nat64_str" "$c_reset"

    local ext_hint=""
    ext_hint="$(_xmg_doctor_external_port_hint)"
    if [ -n "$ext_hint" ]; then
        printf '%s[提示]%s %s\n' "$c_yellow" "$c_reset" "$ext_hint"
    fi

    # [资源]
    printf '%s[资源]%s 物理内存: %s%s%s | Swap: %s%s%s | 磁盘 /: %s%s%s\n' \
        "$c_bold" "$c_reset" \
        "$c_cyan" "$mem_summary" "$c_reset" \
        "$c_cyan" "$swap_summary" "$c_reset" \
        "$c_cyan" "$disk_summary" "$c_reset"

    # [内核]
    printf '%s[内核]%s 拥塞控制: %s%s%s | 队列算法: %s%s%s | TCP 缓冲: %s | 连接跟踪上限: %s%s%s\n' \
        "$c_bold" "$c_reset" \
        "$c_cyan" "$bbr_cc" "$c_reset" \
        "$c_cyan" "$qdisc" "$c_reset" \
        "$tcp_buf" \
        "$c_cyan" "$conntrack_max" "$c_reset"

    # [Xray]
    local cfg_color="$c_green"
    case "$cfg_valid_str" in
        FAIL)   cfg_color="$c_red" ;;
        未配置) cfg_color="$c_yellow" ;;
    esac
    local cert_st=""
    cert_st="$(_xmg_doctor_get_cert_status)"
    printf '%s[Xray]%s 版本: %s%s%s | 状态: %s%s%s | 配置校验: %s%s%s | 证书: %s%s%s | 内存抑制: %s%s%s | 监听端口: %s%s%s\n' \
        "$c_bold" "$c_reset" \
        "$c_cyan" "$xray_ver" "$c_reset" \
        "$c_cyan" "$xray_st" "$c_reset" \
        "$cfg_color" "$cfg_valid_str" "$c_reset" \
        "$c_cyan" "$cert_st" "$c_reset" \
        "$c_cyan" "$gomemlimit" "$c_reset" \
        "$c_cyan" "$listen_ports" "$c_reset"

    local go_drift=""
    go_drift="$(_xmg_doctor_go_param_drift)"
    if [ -n "$go_drift" ]; then
        printf '%s[提示]%s Go 参数已过期（%s），请重跑 xmg xray restart 刷新\n' \
            "$c_yellow" "$c_reset" "$go_drift"
    fi

    local buf_hint=""
    buf_hint="$(_xmg_doctor_buffer_drift_hint)"
    if [ -n "$buf_hint" ]; then
        printf '%s[提示]%s %s\n' "$c_yellow" "$c_reset" "$buf_hint"
    fi

    # [DNS]
    local doh_lat=""
    doh_lat="$(_xmg_doctor_get_doh_latency "$doh_addr")"
    printf '%s[DNS]%s  内置 DoH: %s%s%s | 延迟: %s%s%s | 出站解析模式: %s%s%s\n' \
        "$c_bold" "$c_reset" \
        "$c_cyan" "$doh_addr" "$c_reset" \
        "$c_cyan" "$doh_lat" "$c_reset" \
        "$c_cyan" "$out_resolve" "$c_reset"

    # [WARP]
    local warp_st=""
    warp_st="$(_xmg_doctor_get_warp_status)"
    printf '%s[WARP]%s 出站状态: %s%s%s\n' \
        "$c_bold" "$c_reset" \
        "$c_cyan" "$warp_st" "$c_reset"

    local geo_st=""
    geo_st="$(_xmg_doctor_get_geo_status)"
    printf '%s[GEO]%s  分流状态: %s%s%s\n' \
        "$c_bold" "$c_reset" \
        "$c_cyan" "$geo_st" "$c_reset"

    # [安全]
    printf '%s[安全]%s 防火墙: %s%s%s | SSH 端口: %s%s%s | NTP 时钟: %s%s%s\n' \
        "$c_bold" "$c_reset" \
        "$c_cyan" "$fw_status" "$c_reset" \
        "$c_cyan" "$ssh_port" "$c_reset" \
        "$c_cyan" "$ntp_status" "$c_reset"

    printf '%s%s%s\n' "$c_cyan" "$divider" "$c_reset"

    if [ "$has_critical" -eq 0 ]; then
        printf '%s结论: 系统运行正常，无关键故障 (PASS)%s\n' "$c_green" "$c_reset"
    else
        printf '%s结论: 存在严重故障或配置异常，请核对上述标记为 FAIL 或异常的项目 (CRITICAL)%s\n' "$c_red" "$c_reset"
    fi
    printf '%s%s%s\n' "$c_cyan" "$rule" "$c_reset"

    return "$has_critical"
}

# ==================================================================
# CLI 入口与菜单接口
# ==================================================================
xmg_doctor_cli() {
    local dry_run=0
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --dry-run)
                dry_run=1
                shift
                ;;
            -h|--help)
                cat <<EOF
用法:
  xmg doctor [--dry-run]

说明:
  运行 VPS 一键健康诊断，输出环境、网络、资源、内核、Xray、DNS 等自检卡片。
  返回码: 0 正常，1 存在严重故障。
EOF
                return 0
                ;;
            *)
                shift
                ;;
        esac
    done

    if [ "$dry_run" -eq 1 ]; then
        xmg_doctor_run --dry-run
    else
        xmg_doctor_run
    fi
}

xmg_doctor_menu() {
    if [ "${XMG_NO_CLEAR:-0}" != "1" ] && [ -t 1 ]; then
        clear 2>/dev/null || true
    fi
    xmg_doctor_run || true
    if declare -F xmg_ui_has_interactive_tty >/dev/null 2>&1; then
        xmg_ui_has_interactive_tty || return 0
    elif [ ! -t 0 ] || [ ! -t 1 ]; then
        return 0
    fi
    if declare -F xmg_pause >/dev/null 2>&1; then
        xmg_pause
    fi
}
