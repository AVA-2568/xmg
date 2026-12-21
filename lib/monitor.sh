#!/usr/bin/env bash
# shellcheck shell=bash
# coding: utf-8
#
# monitor.sh - XMG 实时监控界面
#
# 说明：
#   - 本模块负责绘制实时监控终端界面
#   - 依赖 common.sh 中的颜色变量和通用函数
#   - 依赖 system.sh 中的系统状态刷新函数和状态变量
#   - 依赖 menu.sh 中的 xmg_menu_loop
#   - 文件内容应使用 UTF-8 编码保存
#

# monitor.sh 是 Bash 库文件，明确拒绝非 Bash 宿主
if [ -z "${BASH_VERSION:-}" ]; then
    echo "monitor.sh: requires bash" >&2
    return 1 2>/dev/null || exit 1
fi

# ===== 安全加载 =====
if [ "${XMG_MONITOR_SH_LOADED:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi
XMG_MONITOR_SH_LOADED=1

XMG_MONITOR_INTERVAL="${XMG_MONITOR_INTERVAL:-3}"

xmg_monitor_clear() {
    printf '\033[H\033[2J'
}

xmg_monitor_hide_cursor() {
    printf '\033[?25l'
}

xmg_monitor_show_cursor() {
    printf '\033[?25h'
}

xmg_monitor_cleanup() {
    xmg_monitor_show_cursor
}

# 打印带颜色状态，避免在热路径中使用 $(xmg_status_color ...)
xmg_monitor_print_status_line() {
    local label="$1"
    local value="$2"

    printf '  %-11s : ' "$label"
    xmg_status_color "$value"
    printf '\n'
}

xmg_monitor_draw() {
    local state_file="${XMG_STATE_FILE:-${XMG_ETC_DIR:-${XMG_HOME:-/opt/xmg}/etc}/xray/state.env}"
    local warp_env="${XMG_WARP_ENV_FILE:-${XMG_WARP_DIR:-${XMG_HOME:-/opt/xmg}/warp}/warp.env}"
    local r_on="0" r_port="" v_on="0" v_port="" s_on="0" s_port=""
    local ss2022_on="0" ss2022_listen="" ss2022_port=""
    local w_on="0" w_stack="dual" g_on="1" g_cn="1" g_ads="1" g_priv="1" g_ws="0"

    if [ -r "$state_file" ]; then
        local _sk="" _sv=""
        while IFS='=' read -r _sk _sv || [ -n "$_sk" ]; do
            case "$_sk" in
                ''|'#'*) continue ;;
            esac
            _sv="${_sv%$'\r'}"
            _sv="${_sv#\"}"
            _sv="${_sv%\"}"
            _sv="${_sv//[[:space:]]/}"
            case "$_sk" in
                PROXY_REALITY_ENABLED) r_on="$_sv" ;;
                PROXY_REALITY_PORT)    r_port="$_sv" ;;
                PROXY_VLESS_ENABLED)   v_on="$_sv" ;;
                PROXY_VLESS_PORT)      v_port="$_sv" ;;
                PROXY_SOCKS_ENABLED)   s_on="$_sv" ;;
                PROXY_SOCKS_PORT)      s_port="$_sv" ;;
                PROXY_SS2022_ENABLED)  ss2022_on="$_sv" ;;
                PROXY_SS2022_LISTEN)   ss2022_listen="$_sv" ;;
                PROXY_SS2022_PORT)     ss2022_port="$_sv" ;;
                WARP_ENABLED)           [ -n "$_sv" ] && w_on="$_sv" ;;
                WARP_STACK)             [ -n "$_sv" ] && w_stack="$_sv" ;;
                XRAY_GEO_ENABLED)       [ -n "$_sv" ] && g_on="$_sv" ;;
                XRAY_GEO_BLOCK_CN)      [ -n "$_sv" ] && g_cn="$_sv" ;;
                XRAY_GEO_BLOCK_ADS)     [ -n "$_sv" ] && g_ads="$_sv" ;;
                XRAY_GEO_BLOCK_PRIVATE) [ -n "$_sv" ] && g_priv="$_sv" ;;
                XRAY_GEO_WARP_SPLIT)    [ -n "$_sv" ] && g_ws="$_sv" ;;
            esac
        done < "$state_file"
    fi

    if [ -r "$warp_env" ]; then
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
        done < "$warp_env"
    elif [ -f "${XMG_WARP_XRAY_OUTBOUND:-${XMG_WARP_DIR:-${XMG_HOME:-/opt/xmg}/warp}/xray_warp.json}" ]; then
        w_on="1"
    fi

    xmg_monitor_clear

    printf '%sXMG Monitor (Real-Time)%s\n' "$XMG_C_CYAN" "$XMG_C_RESET"
    printf '=======================\n\n'

    printf '%s系统%s\n' "$XMG_C_BOLD" "$XMG_C_RESET"
    printf '  Time       : %s\n' "$XMG_STATUS_TIME"
    printf '  Hostname   : %s\n' "$XMG_STATUS_HOSTNAME"
    printf '  Kernel     : %s\n' "$XMG_STATUS_KERNEL"
    printf '  Uptime     : %s\n' "$XMG_STATUS_UPTIME"
    printf '  Load       : %s\n' "$XMG_STATUS_LOAD"
    printf '  Memory     : %s (%s)\n' "$XMG_STATUS_MEM_PERCENT" "$XMG_STATUS_MEM_DETAIL"
    printf '  Disk /     : %s\n' "$XMG_STATUS_DISK_ROOT"
    printf '\n'

    printf '%s服务%s\n' "$XMG_C_BOLD" "$XMG_C_RESET"
    xmg_monitor_print_status_line "Xray" "$XMG_STATUS_XRAY"
    if [ "$w_on" = "1" ]; then
        local _w_mode="全局"
        if [ "${XMG_XRAY_GEO_DISABLE:-0}" != "1" ] && [ "$g_on" = "1" ] && [ "$g_ws" = "1" ]; then
            local _gs_f="${XMG_XRAY_GEOSITE_FILE:-${XMG_XRAY_ASSET_DIR:-${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}}/geosite.dat}"
            local _gs_min="${XMG_XRAY_GEOSITE_MIN_BYTES:-65536}" _gs_sz=0
            if [ -r "$_gs_f" ]; then
                _gs_sz="$(wc -c < "$_gs_f" 2>/dev/null || printf '0')"
                _gs_sz="${_gs_sz//[[:space:]]/}"
                [[ "$_gs_sz" =~ ^[0-9]+$ ]] && [ "$_gs_sz" -ge "$_gs_min" ] && _w_mode="分流"
            fi
        fi
        printf '  %-11s : ' "WARP"
        xmg_status_color "running"
        printf ' (%s/%s)\n' "$_w_mode" "${w_stack:-dual}"
    else
        xmg_monitor_print_status_line "WARP" "未启用"
    fi
    if [ "${XMG_XRAY_GEO_DISABLE:-0}" = "1" ]; then
        xmg_monitor_print_status_line "GEO" "已禁用 (环境变量)"
    elif [ "$g_on" = "1" ]; then
        local _g_desc=""
        [ "$g_cn" = "1" ] && _g_desc="${_g_desc:+$_g_desc+}回国"
        [ "$g_ads" = "1" ] && _g_desc="${_g_desc:+$_g_desc+}广告"
        [ "$g_priv" = "1" ] && _g_desc="${_g_desc:+$_g_desc+}内网"
        printf '  %-11s : 已启用 (%s)\n' "GEO" "${_g_desc:-无规则}"
    else
        xmg_monitor_print_status_line "GEO" "未启用"
    fi
    printf '\n'

    printf '%s监听端口%s\n' "$XMG_C_BOLD" "$XMG_C_RESET"
    xmg_monitor_print_status_line "${XMG_STATUS_SSH_PORT:-22}/SSH" "$XMG_STATUS_PORT_22"
    xmg_monitor_print_status_line "80/HTTP" "$XMG_STATUS_PORT_80"
    xmg_monitor_print_status_line "443/HTTPS" "$XMG_STATUS_PORT_443"

    local seen_ports=" " pair="" p_on="" p_val="" p_lbl="" p_st=""
    for pair in "REALITY:$r_on:$r_port" "VLESS:$v_on:$v_port" "SOCKS5:$s_on:$s_port" "SS 2022:$ss2022_on:$ss2022_port"; do
        p_lbl="${pair%%:*}"
        p_on="${pair#*:}"
        p_val="${p_on#*:}"
        p_on="${p_on%%:*}"
        [ "$p_on" = "1" ] || continue
        case "$p_val" in
            ''|*[!0-9]*) continue ;;
        esac
        [ "$p_val" -ge 1 ] && [ "$p_val" -le 65535 ] || continue
        case "$seen_ports" in
            *" $p_val "*) continue ;;
        esac
        seen_ports="${seen_ports}${p_val} "
        if declare -F xmg_port_status >/dev/null 2>&1; then
            p_st="$(xmg_port_status "$p_val" 2>/dev/null || printf 'unknown')"
        else
            p_st="unknown"
        fi
        if [ "$p_lbl" = "SS 2022" ] && [ -n "$ss2022_listen" ]; then
            p_lbl="${p_lbl} (${ss2022_listen})"
        fi
        xmg_monitor_print_status_line "${p_val}/${p_lbl}" "$p_st"
    done
    printf '\n'

    printf '操作: '
    printf '%s[m]%s 管理菜单  ' "$XMG_C_GREEN" "$XMG_C_RESET"
    printf '%s[q]%s 退出\n' "$XMG_C_RED" "$XMG_C_RESET"
    printf '\n'

    printf '低资源模式: UI刷新=%ss, 系统缓存=%ss, 服务缓存=%ss\n' \
        "$XMG_MONITOR_INTERVAL" "$XMG_CACHE_TTL" "$XMG_SERVICE_TTL"
}

_xmg_monitor_restore_trap() {
    local sig="$1"
    local saved="${2:-}"

    if [ -z "$saved" ]; then
        trap - "$sig"
        return 0
    fi

    local cmd="$saved"
    case "$cmd" in
        "trap -- "*) cmd="${cmd#trap -- }" ;;
        "trap "*)    cmd="${cmd#trap }" ;;
        *)           return 1 ;;
    esac

    # 剥离尾部信号名（如 " SIGINT" / " EXIT"）
    cmd="${cmd%"${cmd##*[![:space:]]}"}"
    cmd="${cmd%[[:space:]][^[:space:]]*}"

    if [ "$cmd" = "''" ] || [ -z "$cmd" ]; then
        trap -- '' "$sig"
        return 0
    fi

    if [ "$cmd" = "\\'" ]; then
        cmd="'"
    elif [[ "$cmd" == \'*\' ]]; then
        cmd="${cmd#\'}"
        cmd="${cmd%\'}"
        local _sq="'\''" _q="'"
        cmd="${cmd//"$_sq"/"$_q"}"
    fi

    trap -- "$cmd" "$sig"
}

xmg_monitor_loop() {
    local key="" saved_int="" saved_term="" saved_exit=""
    saved_int="$(trap -p INT)"; saved_term="$(trap -p TERM)"; saved_exit="$(trap -p EXIT)"

    trap 'xmg_monitor_cleanup; exit 130' INT TERM
    trap 'xmg_monitor_cleanup' EXIT

    xmg_monitor_hide_cursor
    xmg_system_refresh_all force

    while true; do
        xmg_system_refresh_all
        xmg_monitor_draw

        key=""
        if read -rsn1 -t "$XMG_MONITOR_INTERVAL" key; then
            case "$key" in
                m|M)
                    xmg_monitor_show_cursor
                    if ! declare -F xmg_menu_loop >/dev/null 2>&1; then
                        local _self_dir="${BASH_SOURCE[0]%/*}"
                        [ "$_self_dir" != "${BASH_SOURCE[0]}" ] || _self_dir="."
                        local _mf=""
                        for _mf in "${XMG_LIB_DIR:-${XMG_HOME:-/opt/xmg}/lib}/menu.sh" "$_self_dir/menu.sh"; do
                            if [ -r "$_mf" ]; then
                                # shellcheck source=/dev/null
                                source "$_mf" >/dev/null 2>&1 || true
                                break
                            fi
                        done
                    fi
                    local _prev_in_mon="${_XMG_IN_MONITOR:-0}"
                    _XMG_IN_MONITOR=1
                    xmg_menu_loop || true
                    _XMG_IN_MONITOR="$_prev_in_mon"
                    xmg_monitor_hide_cursor
                    xmg_system_refresh_all force
                    ;;
                q|Q)
                    xmg_monitor_show_cursor
                    xmg_monitor_clear
                    trap - INT TERM EXIT
                    _xmg_monitor_restore_trap INT "$saved_int"
                    _xmg_monitor_restore_trap TERM "$saved_term"
                    _xmg_monitor_restore_trap EXIT "$saved_exit"
                    return 0
                    ;;
                *)
                    ;;
            esac
        else
            # read -t 超时返回 >128（正常刷新）；其余非 0 是 EOF——
            # stdin 关闭（Ctrl-D、</dev/null、cron、SSH 断链）时 read 立即失败，
            # 不退出就会变成无间隔重绘，0.5 核机器上直接打满 CPU
            local _rc=$?
            if [ "$_rc" -le 128 ]; then
                xmg_monitor_show_cursor
                xmg_monitor_clear
                trap - INT TERM EXIT
                _xmg_monitor_restore_trap INT "$saved_int"
                _xmg_monitor_restore_trap TERM "$saved_term"
                _xmg_monitor_restore_trap EXIT "$saved_exit"
                return 0
            fi
        fi
    done
}
