#!/usr/bin/env bash
# shellcheck shell=bash
# coding: utf-8
#
# menu.sh - XMG 管理菜单、控制台首页与一键开局向导
#
# XMG_MENU_LABEL: 交互主菜单
#
# 说明：
#   - 本文件是 Bash 库文件，应由 xmg 主程序 source 加载
#   - 使用 Bash 数组和正则匹配，因此不支持 sh/dash
#   - 文件内容应使用 UTF-8 编码保存
#   - 模块发现：从 xmg.files 清单读取 lib/*.sh 条目，兼容动态扩展插件
#   - 标签来源：统一从目标文件头部读取规范标签 # XMG_MENU_LABEL: <显示名称>
#

# menu.sh 是 Bash 库文件，明确拒绝非 Bash 宿主
if [ -z "${BASH_VERSION:-}" ]; then
    echo "menu.sh: requires bash" >&2
    return 1 2>/dev/null || exit 1
fi

# ===== 安全加载 =====
if [ "${XMG_MENU_SH_LOADED:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi
XMG_MENU_SH_LOADED=1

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

XMG_HOME="${XMG_HOME:-/opt/xmg}"
XMG_LIB_DIR="${XMG_LIB_DIR:-$XMG_HOME/lib}"

# 基础消息函数兜底（保障独立加载且未引入 common.sh 时不崩溃）
if ! declare -F xmg_info >/dev/null 2>&1; then
    xmg_info()  { printf '[INFO] %s\n' "$*"; }
fi
if ! declare -F xmg_warn >/dev/null 2>&1; then
    xmg_warn()  { printf '[WARN] %s\n' "$*" >&2; }
fi
if ! declare -F xmg_error >/dev/null 2>&1; then
    xmg_error() { printf '[ERROR] %s\n' "$*" >&2; }
fi
if ! declare -F xmg_die >/dev/null 2>&1; then
    xmg_die()   { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
fi

# 自动发现到的模块列表（含进程内缓存标志，避免主菜单每次重绘重复扫描 20 个模块文件）
XMG_MENU_FILES=()
XMG_MENU_FUNCS=()
XMG_MENU_LABELS=()
XMG_MENU_DISCOVERED=0
_XMG_MENU_CACHE_KEY=""
_XMG_MENU_CUSTOM_IDXS=()

# ===== 懒加载与交互封装（严格不调用 xmg_state_init） =====

_xmg_menu_load_common_lib() {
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

_xmg_menu_load_system_lib() {
    declare -F xmg_system_refresh_basic >/dev/null 2>&1 && return 0
    local _self_dir="${BASH_SOURCE[0]%/*}"
    [ "$_self_dir" != "${BASH_SOURCE[0]}" ] || _self_dir="."
    local _f=""
    for _f in "$_self_dir/system.sh" "${XMG_LIB_DIR:-${XMG_HOME:-/opt/xmg}/lib}/system.sh"; do
        if [ -r "$_f" ]; then
            # shellcheck source=/dev/null
            source "$_f" >/dev/null 2>&1 || true
            declare -F xmg_system_refresh_basic >/dev/null 2>&1 && return 0
        fi
    done
    return 1
}

_xmg_menu_load_firewall_lib() {
    declare -F xmg_firewall_is_active >/dev/null 2>&1 && return 0
    local _self_dir="${BASH_SOURCE[0]%/*}"
    [ "$_self_dir" != "${BASH_SOURCE[0]}" ] || _self_dir="."
    local _f=""
    for _f in "$_self_dir/firewall.sh" "${XMG_LIB_DIR:-${XMG_HOME:-/opt/xmg}/lib}/firewall.sh"; do
        if [ -r "$_f" ]; then
            # shellcheck source=/dev/null
            source "$_f" >/dev/null 2>&1 || true
            declare -F xmg_firewall_is_active >/dev/null 2>&1 && return 0
        fi
    done
    return 1
}

_xmg_menu_ensure_func() {
    local file="$1"
    local fn="$2"

    declare -F "$fn" >/dev/null 2>&1 && return 0

    local _self_dir="${BASH_SOURCE[0]%/*}"
    [ "$_self_dir" != "${BASH_SOURCE[0]}" ] || _self_dir="."
    local _f=""
    for _f in "${XMG_LIB_DIR:-${XMG_HOME:-/opt/xmg}/lib}/$file" "$_self_dir/$file"; do
        if [ -r "$_f" ]; then
            # shellcheck source=/dev/null
            source "$_f" >/dev/null 2>&1 || true
            declare -F "$fn" >/dev/null 2>&1 && return 0
        fi
    done
    return 1
}

_xmg_menu_banner() {
    local title="${1:-}"
    local subtitle="${2:-}"
    _xmg_menu_load_common_lib >/dev/null 2>&1 || true
    if declare -F xmg_ui_banner >/dev/null 2>&1; then
        xmg_ui_banner "$title" "$subtitle"
        return 0
    fi
    if [ "${XMG_NO_CLEAR:-0}" != "1" ] && [ -t 1 ]; then
        clear 2>/dev/null || true
    fi
    printf '========== %s ==========\n' "$title"
    [ -n "$subtitle" ] && printf '%s\n' "$subtitle"
    printf '\n'
}

_xmg_menu_pause() {
    if declare -F xmg_ui_has_interactive_tty >/dev/null 2>&1; then
        xmg_ui_has_interactive_tty || return 0
    elif [ ! -t 0 ] || [ ! -t 1 ]; then
        return 0
    fi
    if declare -F xmg_pause >/dev/null 2>&1; then
        xmg_pause
    fi
}

_xmg_menu_confirm() {
    local prompt="${1:-确认?}"
    local def="${2:-N}"
    _xmg_menu_load_common_lib >/dev/null 2>&1 || true
    if declare -F xmg_ui_confirm >/dev/null 2>&1; then
        xmg_ui_confirm "$prompt" "$def"
        return $?
    fi
    local ans=""
    case "$def" in
        y|Y)
            printf '%s [Y/n]: ' "$prompt" >&2
            read -r ans || return 1
            [ -z "$ans" ] && return 0
            ;;
        *)
            printf '%s [y/N]: ' "$prompt" >&2
            read -r ans || return 1
            ;;
    esac
    case "$ans" in
        y|Y|yes|YES|Yes) return 0 ;;
        *) return 1 ;;
    esac
}

_xmg_menu_prompt() {
    local _mp_var="$1"
    local _mp_prompt="${2:-请输入}"
    local _mp_def="${3:-}"
    local _mp_allow_empty="${4:-0}"
    _xmg_menu_load_common_lib >/dev/null 2>&1 || true
    if declare -F xmg_ui_prompt_input >/dev/null 2>&1; then
        xmg_ui_prompt_input "$_mp_var" "$_mp_prompt" "$_mp_def" "$_mp_allow_empty"
        return $?
    fi
    local _mp_ans=""
    printf '%s [默认: %s, q 取消]: ' "$_mp_prompt" "$_mp_def" >&2
    read -r _mp_ans || return 1
    case "$_mp_ans" in
        q|Q) return 1 ;;
    esac
    [ -z "$_mp_ans" ] && _mp_ans="$_mp_def"
    printf -v "$_mp_var" '%s' "$_mp_ans"
    return 0
}

# ===== 模块加载与静态扫描 =====

xmg_menu_source_module() {
    local file="$1"
    local path="$XMG_LIB_DIR/$file"

    if [ ! -r "$path" ]; then
        xmg_die "模块不存在或不可读: $path"
    fi

    # shellcheck source=/dev/null
    source "$path"
}

xmg_menu_require_func() {
    local fn="$1"

    if ! declare -F "$fn" >/dev/null 2>&1; then
        xmg_die "模块接口缺失: $fn"
    fi
}

xmg_menu_is_core_file() {
    local file="$1"

    case "$file" in
        common.sh|system.sh|monitor.sh|menu.sh)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

_xmg_menu_is_builtin_consolidated() {
    case "${1:-}" in
        proxy.sh|warp.sh|core.sh|xray.sh|firewall.sh|ssh.sh|tune.sh|doctor.sh|selftest.sh|maint.sh|update.sh|uninstall.sh)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

xmg_menu_module_seen() {
    local file="$1"
    local existing=""

    for existing in "${XMG_MENU_FILES[@]}"; do
        if [ "$existing" = "$file" ]; then
            return 0
        fi
    done

    return 1
}

# 单遍零 Fork 扫描模块文件：一次遍历同时提取 # XMG_MENU_LABEL 与 xmg_*_menu 函数名
_XMG_SCAN_LABEL=""
_XMG_SCAN_FN=""
_xmg_menu_scan_module() {
    local path="$1"
    local line="" lno=0
    _XMG_SCAN_LABEL=""
    _XMG_SCAN_FN=""
    [ -r "$path" ] || return 1

    while IFS= read -r line; do
        lno=$((lno + 1))
        if [ -z "$_XMG_SCAN_LABEL" ] && [ "$lno" -le 60 ]; then
            if [[ "$line" =~ ^[[:space:]]*\#[[:space:]]*XMG_MENU_LABEL:[[:space:]]*(.+)$ ]]; then
                local lbl="${BASH_REMATCH[1]}"
                lbl="${lbl#"${lbl%%[![:space:]]*}"}"
                lbl="${lbl%"${lbl##*[![:space:]]}"}"
                _XMG_SCAN_LABEL="$lbl"
            fi
            # 前 60 行还未找到自声明标签则直接判定非顶层菜单模块，无需扫描后续数千行代码
            if [ "$lno" -eq 60 ] && [ -z "$_XMG_SCAN_LABEL" ]; then
                return 1
            fi
        fi

        case "$line" in
            ''|[[:space:]]'#'*|'#'*) continue ;;
        esac

        if [ -z "$_XMG_SCAN_FN" ]; then
            if [[ "$line" =~ ^[[:space:]]*(xmg_[A-Za-z0-9_]+_menu)[[:space:]]*\(\)[[:space:]]*\{ ]]; then
                _XMG_SCAN_FN="${BASH_REMATCH[1]}"
            elif [[ "$line" =~ ^[[:space:]]*function[[:space:]]+(xmg_[A-Za-z0-9_]+_menu)[[:space:]]*(\(\))?[[:space:]]*(\{|$) ]]; then
                _XMG_SCAN_FN="${BASH_REMATCH[1]}"
            fi
        fi

        if [ -n "$_XMG_SCAN_LABEL" ] && [ -n "$_XMG_SCAN_FN" ]; then
            return 0
        fi
    done < "$path"

    [ -n "$_XMG_SCAN_LABEL" ] && [ -n "$_XMG_SCAN_FN" ]
}

xmg_menu_add_module_if_valid() {
    local file="$1"
    local path="$XMG_LIB_DIR/$file"

    # 核心支撑模块不作为菜单项出现
    xmg_menu_is_core_file "$file" && return 0

    # 避免重复添加
    xmg_menu_module_seen "$file" && return 0

    # 不可读文件直接跳过
    [ -r "$path" ] || return 0

    # 单遍零 Fork 扫描标签与入口函数
    if ! _xmg_menu_scan_module "$path"; then
        return 0
    fi

    XMG_MENU_FILES+=("$file")
    XMG_MENU_FUNCS+=("$_XMG_SCAN_FN")
    XMG_MENU_LABELS+=("$_XMG_SCAN_LABEL")
}

xmg_menu_discover_modules() {
    local force="${1:-}"
    local path=""
    local file=""
    local manifest="${XMG_HOME}/xmg.files"
    local ckey="${XMG_HOME}|${XMG_LIB_DIR}"

    if [ "$force" != "force" ] && [ "${XMG_MENU_DISCOVERED:-0}" = "1" ] && [ "$_XMG_MENU_CACHE_KEY" = "$ckey" ] && [ "${#XMG_MENU_FILES[@]}" -gt 0 ]; then
        return 0
    fi

    XMG_MENU_FILES=()
    XMG_MENU_FUNCS=()
    XMG_MENU_LABELS=()

    # 优先从 xmg.files 清单读取模块列表（顺序即菜单顺序）
    if [ -r "$manifest" ]; then
        while IFS= read -r file || [ -n "$file" ]; do
            # 跳过空行和注释行
            case "$file" in
                ''|'#'*)
                    continue
                    ;;
            esac

            # 只处理 lib/*.sh 条目，提取文件名
            case "$file" in
                lib/*.sh)
                    file="${file##*/}"
                    xmg_menu_add_module_if_valid "$file"
                    ;;
            esac
        done < "$manifest"
    fi

    # 容错：追加清单中未列出但存在于 lib/ 的模块
    for path in "$XMG_LIB_DIR"/*.sh; do
        [ -e "$path" ] || continue

        file="${path##*/}"
        xmg_menu_add_module_if_valid "$file"
    done

    XMG_MENU_DISCOVERED=1
    _XMG_MENU_CACHE_KEY="$ckey"
}

# 按需加载某个模块并校验入口函数
xmg_menu_load_module_func() {
    local file="$1"
    local fn="$2"

    if ! declare -F "$fn" >/dev/null 2>&1; then
        xmg_menu_source_module "$file"
    fi

    xmg_menu_require_func "$fn"
}

xmg_menu_open_module_by_index() {
    local idx="$1"
    local file=""
    local fn=""

    if [[ ! "$idx" =~ ^[0-9]+$ ]]; then
        xmg_warn "无效模块索引"
        _xmg_menu_pause
        return 1
    fi

    if [ "$idx" -lt 0 ] || [ "$idx" -ge "${#XMG_MENU_FILES[@]}" ]; then
        xmg_warn "无效模块索引"
        _xmg_menu_pause
        return 1
    fi

    file="${XMG_MENU_FILES[$idx]}"
    fn="${XMG_MENU_FUNCS[$idx]}"

    xmg_menu_load_module_func "$file" "$fn"
    local rc=0
    "$fn" || rc=$?
    if [ "$rc" -ne 0 ]; then
        xmg_warn "模块 '$file' 执行退出（返回码: $rc）"
        _xmg_menu_pause
    fi
}

# ===== 只读状态读取辅助（不建目录、不初始化 state.env、不回显敏感密钥） =====

_xmg_menu_find_xray_bin() {
    if declare -F xmg_xray_get_bin >/dev/null 2>&1; then
        xmg_xray_get_bin 2>/dev/null && return 0
        return 1
    fi
    if [ -n "${XMG_XRAY_BIN_OVERRIDE:-}" ]; then
        [ -x "$XMG_XRAY_BIN_OVERRIDE" ] && { printf '%s\n' "$XMG_XRAY_BIN_OVERRIDE"; return 0; }
        return 1
    fi
    if [ -n "${XMG_XRAY_BIN:-}" ]; then
        [ -x "$XMG_XRAY_BIN" ] && { printf '%s\n' "$XMG_XRAY_BIN"; return 0; }
        return 1
    fi
    if command -v xray >/dev/null 2>&1; then
        command -v xray
        return 0
    fi
    if [ -x /usr/local/bin/xray ]; then
        printf '/usr/local/bin/xray\n'
        return 0
    fi
    if [ -x /usr/bin/xray ]; then
        printf '/usr/bin/xray\n'
        return 0
    fi
    return 1
}

_xmg_menu_port_listen_label() {
    local port="${1:-}"
    case "$port" in
        ''|*[!0-9]*)
            printf '[未知]'
            return 0
            ;;
    esac
    if declare -F xmg_proc_port_listening >/dev/null 2>&1; then
        if xmg_proc_port_listening "$port" >/dev/null 2>&1; then
            printf '[监听中]'
        else
            printf '[未监听]'
        fi
    else
        printf '[未知]'
    fi
}

# 从 KEY=VALUE 文件提取单个非敏感键（纯 Bash，零 fork，不修改全局状态）
_xmg_menu_read_kv() {
    local file="$1"
    local target_key="$2"
    local line="" k="" v=""
    [ -r "$file" ] || return 1
    while IFS='=' read -r k v || [ -n "$k" ]; do
        case "$k" in
            ''|'#'*) continue ;;
        esac
        if [ "$k" = "$target_key" ]; then
            v="${v%$'\r'}"
            v="${v#\"}"
            v="${v%\"}"
            printf '%s' "$v"
            return 0
        fi
    done < "$file"
    return 1
}

# ===== 顶部只读状态摘要卡片（零外网请求、零写副作用、绝不回显明文密钥） =====

xmg_menu_draw_dashboard() {
    _xmg_menu_load_common_lib >/dev/null 2>&1 || true
    _xmg_menu_load_system_lib >/dev/null 2>&1 || true
    _xmg_menu_load_firewall_lib >/dev/null 2>&1 || true

    if declare -F xmg_system_refresh_basic >/dev/null 2>&1; then
        xmg_system_refresh_basic >/dev/null 2>&1 || true
    fi
    if declare -F xmg_system_refresh_services >/dev/null 2>&1; then
        xmg_system_refresh_services >/dev/null 2>&1 || true
    fi

    local os_str="unknown"
    if declare -F xmg_os_summary >/dev/null 2>&1; then
        os_str="$(xmg_os_summary 2>/dev/null || printf 'unknown')"
    fi
    local mem_detail="${XMG_STATUS_MEM_DETAIL:-unknown}"
    local mem_pct="${XMG_STATUS_MEM_PERCENT:-unknown}"
    local load_str="${XMG_STATUS_LOAD:-unknown}"

    local xray_installed=0 xray_ver="未安装" xray_st="${XMG_STATUS_XRAY:-unknown}" xbin=""
    if [ -n "${MOCK_XRAY_VERSION:-}" ]; then
        if [ "$MOCK_XRAY_VERSION" != "未安装" ]; then
            xray_installed=1
            xray_ver="$MOCK_XRAY_VERSION"
        fi
    elif xbin="$(_xmg_menu_find_xray_bin 2>/dev/null)"; then
        xray_installed=1
        xray_ver="$("$xbin" version 2>/dev/null | head -n 1 || true)"
        [ -n "$xray_ver" ] || xray_ver="已安装"
    fi
    if [ "$xray_installed" -eq 1 ]; then
        xray_ver="${xray_ver%% (*}"
    else
        xray_st="未安装"
    fi

    local bbr_str="unknown"
    if [ -n "${MOCK_BBR_STATUS:-}" ]; then
        bbr_str="$MOCK_BBR_STATUS"
    elif [ -r /proc/sys/net/ipv4/tcp_congestion_control ]; then
        IFS= read -r bbr_str < /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || bbr_str="unknown"
    elif command -v sysctl >/dev/null 2>&1; then
        bbr_str="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || printf 'unknown')"
    fi
    [ -n "$bbr_str" ] || bbr_str="unknown"

    local state_file="${XMG_STATE_FILE:-${XMG_ETC_DIR:-${XMG_HOME:-/opt/xmg}/etc}/xray/state.env}"
    local state_readable=0
    local r_on="0" r_port="8443" r_sni=""
    local v_on="0" v_port="443" v_dom=""
    local s_on="0" s_port="1080" s_user="" s_udp="0"
    local ss2022_on="0" ss2022_listen="" ss2022_port="8388"
    local w_on="0" w_stack="dual" g_on="1" g_cn="1" g_ads="1" g_priv="1" g_ws="0"

    if [ -r "$state_file" ]; then
        state_readable=1
        local _sk="" _sv=""
        while IFS='=' read -r _sk _sv || [ -n "$_sk" ]; do
            case "$_sk" in
                ''|'#'*) continue ;;
            esac
            _sv="${_sv%$'\r'}"
            _sv="${_sv#\"}"
            _sv="${_sv%\"}"
            case "$_sk" in
                PROXY_REALITY_ENABLED) r_on="${_sv//[[:space:]]/}" ;;
                PROXY_REALITY_PORT)    [ -n "$_sv" ] && r_port="${_sv//[[:space:]]/}" ;;
                PROXY_REALITY_SNI)     r_sni="$_sv" ;;
                PROXY_VLESS_ENABLED)   v_on="${_sv//[[:space:]]/}" ;;
                PROXY_VLESS_PORT)      [ -n "$_sv" ] && v_port="${_sv//[[:space:]]/}" ;;
                PROXY_VLESS_DOMAIN)    v_dom="$_sv" ;;
                PROXY_SOCKS_ENABLED)   s_on="${_sv//[[:space:]]/}" ;;
                PROXY_SOCKS_PORT)      [ -n "$_sv" ] && s_port="${_sv//[[:space:]]/}" ;;
                PROXY_SOCKS_USER)      s_user="$_sv" ;;
                PROXY_SOCKS_UDP)       s_udp="${_sv//[[:space:]]/}" ;;
                PROXY_SS2022_ENABLED) ss2022_on="${_sv//[[:space:]]/}" ;;
                PROXY_SS2022_LISTEN)  ss2022_listen="${_sv//[[:space:]]/}" ;;
                PROXY_SS2022_PORT)    [ -n "$_sv" ] && ss2022_port="${_sv//[[:space:]]/}" ;;
                WARP_ENABLED)           w_on="${_sv//[[:space:]]/}" ;;
                WARP_STACK)             [ -n "$_sv" ] && w_stack="${_sv//[[:space:]]/}" ;;
                XRAY_GEO_ENABLED)       [ -n "$_sv" ] && g_on="${_sv//[[:space:]]/}" ;;
                XRAY_GEO_BLOCK_CN)      [ -n "$_sv" ] && g_cn="${_sv//[[:space:]]/}" ;;
                XRAY_GEO_BLOCK_ADS)     [ -n "$_sv" ] && g_ads="${_sv//[[:space:]]/}" ;;
                XRAY_GEO_BLOCK_PRIVATE) [ -n "$_sv" ] && g_priv="${_sv//[[:space:]]/}" ;;
                XRAY_GEO_WARP_SPLIT)    [ -n "$_sv" ] && g_ws="${_sv//[[:space:]]/}" ;;
            esac
        done < "$state_file"
    fi

    local fw_str="未启用"
    if declare -F xmg_firewall_is_active >/dev/null 2>&1; then
        if xmg_firewall_is_active >/dev/null 2>&1; then
            fw_str="运行中"
            if [ "$state_readable" -eq 1 ] && declare -F xmg_firewall_missing_proxy_ports >/dev/null 2>&1; then
                local _fw_miss="" _fw_line="" _fw_inline=""
                _fw_miss="$(xmg_firewall_missing_proxy_ports 2>/dev/null || true)"
                while IFS= read -r _fw_line; do
                    [ -n "$_fw_line" ] || continue
                    _fw_inline="${_fw_inline:+$_fw_inline,}$_fw_line"
                done <<< "$_fw_miss"
                [ -n "$_fw_inline" ] && fw_str="运行中 (待放行: $_fw_inline)"
            fi
        fi
    else
        fw_str="未知"
    fi

    local warp_env="${XMG_WARP_ENV_FILE:-${XMG_WARP_DIR:-${XMG_HOME:-/opt/xmg}/warp}/warp.env}"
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

    local warp_probe_file="${XMG_WARP_DIR:-${XMG_HOME:-/opt/xmg}/warp}/.last_probe"
    local warp_probe=""
    if [ -s "$warp_probe_file" ] && [ -r "$warp_probe_file" ]; then
        IFS= read -r warp_probe < "$warp_probe_file" 2>/dev/null || warp_probe=""
        warp_probe="${warp_probe%$'\r'}"
    fi

    printf '系统 : %s | 内存 %s (%s) | 负载 %s\n' "$os_str" "$mem_detail" "$mem_pct" "$load_str"
    printf '内核 : %s [%s] | BBR: %s | 防火墙: %s\n' "$xray_ver" "$xray_st" "$bbr_str" "$fw_str"

    local any_proxy=0 proxy_prefix="代理 : "
    if [ "$r_on" = "1" ]; then
        local r_st="" r_sni_main="${r_sni%%,*}"
        r_st="$(_xmg_menu_port_listen_label "$r_port")"
        printf '%sREALITY   :%-5s %s (SNI: %s)\n' "$proxy_prefix" "$r_port" "$r_st" "${r_sni_main:--}"
        proxy_prefix="       "
        any_proxy=1
    fi
    if [ "$v_on" = "1" ]; then
        local v_st=""
        v_st="$(_xmg_menu_port_listen_label "$v_port")"
        printf '%sVLESS+TLS :%-5s %s (域名: %s)\n' "$proxy_prefix" "$v_port" "$v_st" "${v_dom:--}"
        proxy_prefix="       "
        any_proxy=1
    fi
    if [ "$s_on" = "1" ]; then
        [ "$any_proxy" -eq 1 ] || proxy_prefix="代理 : "
        local s_st="" s_udp_txt="关"
        [ "$s_udp" = "1" ] && s_udp_txt="开"
        s_st="$(_xmg_menu_port_listen_label "$s_port")"
        printf '%sSOCKS5    :%-5s %s (用户: %s | 密码: **** | UDP: %s)\n' "$proxy_prefix" "$s_port" "$s_st" "${s_user:--}" "$s_udp_txt"
        any_proxy=1
    fi
    if [ "$ss2022_on" = "1" ]; then
        local ss2022_st=""
        ss2022_st="$(_xmg_menu_port_listen_label "$ss2022_port")"
        printf '%sSS 2022   :%-5s %s (监听: %s)\n' "$proxy_prefix" "$ss2022_port" "$ss2022_st" "${ss2022_listen:--}"
        any_proxy=1
    fi

    if [ "$any_proxy" -eq 0 ]; then
        if [ -e "$state_file" ] && [ "$state_readable" -ne 1 ]; then
            printf '代理 : 状态文件无权读取 (%s，请使用 root 执行)\n' "$state_file"
        else
            printf '代理 : 未配置任何代理节点（推荐执行 [w] 一键开局）\n'
        fi
    fi

    local _gs_ok=0 _gs_file="${XMG_XRAY_GEOSITE_FILE:-${XMG_XRAY_ASSET_DIR:-${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}}/geosite.dat}"
    local _gs_min="${XMG_XRAY_GEOSITE_MIN_BYTES:-65536}" _gs_sz=0
    if [ -r "$_gs_file" ]; then
        _gs_sz="$(wc -c < "$_gs_file" 2>/dev/null || printf '0')"
        _gs_sz="${_gs_sz//[[:space:]]/}"
        [[ "$_gs_sz" =~ ^[0-9]+$ ]] && [ "$_gs_sz" -ge "$_gs_min" ] && _gs_ok=1
    fi

    if [ "$w_on" = "1" ]; then
        local _w_mode="全局模式"
        [ "${XMG_XRAY_GEO_DISABLE:-0}" != "1" ] && [ "$g_on" = "1" ] && [ "$g_ws" = "1" ] && [ "$_gs_ok" -eq 1 ] && _w_mode="分流模式"
        printf 'WARP : 已启用 (%s/%s) | 最近出口: %s\n' "$_w_mode" "${w_stack:-dual}" "${warp_probe:-未探测}"
    else
        if [ -n "$warp_probe" ]; then
            printf 'WARP : 未启用 | 最近探测: %s\n' "$warp_probe"
        else
            printf 'WARP : 未启用\n'
        fi
    fi

    if [ "${XMG_XRAY_GEO_DISABLE:-0}" != "1" ] && [ "$g_on" = "1" ]; then
        local _g_parts=() _g_desc=""
        [ "$g_cn" = "1" ] && _g_parts+=("回国")
        [ "$g_ads" = "1" ] && _g_parts+=("广告")
        [ "$g_priv" = "1" ] && _g_parts+=("内网")
        if [ "$g_ws" = "1" ]; then
            [ "$_gs_ok" -eq 1 ] && _g_parts+=("WARP分流") || _g_parts+=("WARP分流[缺dat]")
        fi
        if [ "${#_g_parts[@]}" -gt 0 ]; then
            local _gi=""
            for _gi in "${_g_parts[@]}"; do _g_desc="${_g_desc:+$_g_desc+}$_gi"; done
        else
            _g_desc="无启用规则"
        fi
        printf 'GEO  : 已启用 (%s)\n' "$_g_desc"
    else
        printf 'GEO  : 未启用\n'
    fi

    if [ "$xray_installed" -eq 0 ] || [ "$any_proxy" -eq 0 ]; then
        printf '%s%s提示 : [w] 一键开局向导 — 首次使用推荐 (装内核 -> 系统调优 -> 配代理 -> 放行端口)%s\n' \
            "${XMG_C_YELLOW:-}" "${XMG_C_BOLD:-}" "${XMG_C_RESET:-}"
    fi
}

# ===== 聚合二级子菜单 =====

_xmg_menu_load_xray_state() {
    _xmg_menu_ensure_func state.sh xmg_state_load >/dev/null 2>&1 || return 0
    xmg_state_load >/dev/null 2>&1 || true
    return 0
}

xmg_menu_core_xray() {
    _xmg_menu_load_common_lib >/dev/null 2>&1 || true
    _xmg_menu_load_system_lib >/dev/null 2>&1 || true
    local state_file="${XMG_STATE_FILE:-${XMG_ETC_DIR:-${XMG_HOME:-/opt/xmg}/etc}/xray/state.env}"
    local choice=""

    while true; do
        local xbin="" xver="未安装" chan="stable" xst="unknown"
        if xbin="$(_xmg_menu_find_xray_bin 2>/dev/null)"; then
            xver="$("$xbin" version 2>/dev/null | head -n 1 || true)"
            [ -n "$xver" ] || xver="已安装"
        fi
        chan="$(_xmg_menu_read_kv "$state_file" XRAY_CHANNEL 2>/dev/null || printf 'stable')"
        [ -n "$chan" ] || chan="stable"
        if declare -F xmg_service_active_read >/dev/null 2>&1; then
            xst="$(xmg_service_active_read "${XMG_XRAY_SERVICE:-xray}" 2>/dev/null || printf 'unknown')"
        fi

        _xmg_menu_banner "内核与 Xray 服务" "安装切版本 / 启停日志 / 机型运行时重同步"
        printf '内核路径 : %s\n' "${xbin:-(未安装)}"
        printf '内核版本 : %s | 记录通道: %s | 服务状态: %s\n\n' "$xver" "$chan" "$xst"

        echo "1. 安装 / 更新 Xray 内核 (按当前通道)"
        echo "2. 切换版本通道或指定版本 (stable / preview / pinned)"
        echo "3. 服务启停管理 (启动 / 停止 / 重启 / 重载)"
        echo "4. 查看服务状态与最近 50 行日志"
        echo "5. 校验并查看配置文件 (config.json)"
        echo "6. 按当前机型重同步运行时与内存参数 (drop-in/OpenRC + bufferSize)"
        echo "7. GEO 分流与拦截管理 (回国/广告/内网，独立于 WARP)"
        echo "8. 高级维护 (安装诊断 / 恢复官方 unit / 卸载 Xray)"
        echo "0. 返回"
        echo
        printf '请选择: '
        read -r choice || return 0

        case "$choice" in
            1)
                if _xmg_menu_ensure_func xray.sh xmg_xray_install_update; then
                    _xmg_menu_load_xray_state
                    xmg_xray_install_update || true
                elif _xmg_menu_ensure_func core.sh xmg_core_install; then
                    _xmg_menu_load_xray_state
                    xmg_core_install || true
                else
                    xmg_warn "内核安装模块不可用"
                fi
                _xmg_menu_pause
                ;;
            2)
                if _xmg_menu_ensure_func core.sh xmg_core_channel_set; then
                    _xmg_menu_load_xray_state
                    local ch_sel="" ver_tag=""
                    if _xmg_menu_prompt ch_sel "选择通道 [1=stable, 2=preview, 3=pinned 指定版本]" "1" 0; then
                        case "$ch_sel" in
                            1|stable)
                                xmg_core_channel_set stable || true
                                if _xmg_menu_confirm "是否立即按 stable 通道安装/更新内核?" Y; then
                                    _xmg_menu_load_xray_state
                                    xmg_core_install || true
                                fi
                                ;;
                            2|preview)
                                xmg_core_channel_set preview || true
                                if _xmg_menu_confirm "是否立即按 preview 通道安装/更新内核?" Y; then
                                    _xmg_menu_load_xray_state
                                    xmg_core_install || true
                                fi
                                ;;
                            3|pinned)
                                if _xmg_menu_prompt ver_tag "请输入要锁定的 Xray 版本标签 (如 v25.8.3)" "" 0 && [ -n "$ver_tag" ]; then
                                    if xmg_core_channel_set pinned "$ver_tag"; then
                                        if _xmg_menu_confirm "是否立即安装 $ver_tag?" Y; then
                                            _xmg_menu_load_xray_state
                                            xmg_core_install || true
                                        fi
                                    fi
                                fi
                                ;;
                            *)
                                xmg_warn "无效通道选择"
                                ;;
                        esac
                    fi
                else
                    xmg_warn "core.sh 不可用"
                fi
                _xmg_menu_pause
                ;;
            3)
                if _xmg_menu_ensure_func xray.sh xmg_xray_restart; then
                    local svc_act=""
                    if _xmg_menu_prompt svc_act "服务操作 [1=启动, 2=停止, 3=重启, 4=重载]" "3" 0; then
                        case "$svc_act" in
                            1) xmg_xray_start || true ;;
                            2) xmg_xray_stop || true ;;
                            3) xmg_xray_restart || true ;;
                            4) xmg_xray_reload || true ;;
                            *) xmg_warn "无效操作" ;;
                        esac
                    fi
                else
                    xmg_warn "xray.sh 不可用"
                fi
                _xmg_menu_pause
                ;;
            4)
                if _xmg_menu_ensure_func xray.sh xmg_xray_status; then
                    xmg_xray_status || true
                    if declare -F xmg_svc_logs >/dev/null 2>&1; then
                        echo
                        echo "--- 最近 50 行日志 ---"
                        xmg_svc_logs "${XMG_XRAY_SERVICE:-xray}" 50 || true
                    fi
                fi
                _xmg_menu_pause
                ;;
            5)
                if _xmg_menu_ensure_func xray.sh xmg_xray_validate_config; then
                    xmg_xray_validate_config || true
                    echo
                    xmg_xray_show_config || true
                fi
                _xmg_menu_pause
                ;;
            6)
                if _xmg_menu_ensure_func xray.sh xmg_xray_sync_runtime; then
                    _xmg_menu_load_xray_state
                    xmg_xray_sync_runtime || true
                else
                    xmg_warn "xray.sh 不可用"
                fi
                _xmg_menu_pause
                ;;
            7)
                if _xmg_menu_ensure_func xray.sh xmg_xray_geo_menu; then
                    _xmg_menu_load_xray_state
                    xmg_xray_geo_menu || true
                else
                    xmg_warn "xray.sh 不可用"
                    _xmg_menu_pause
                fi
                ;;
            8)
                if _xmg_menu_ensure_func xray.sh xmg_xray_diag; then
                    _xmg_menu_load_xray_state
                    local adv_c=""
                    while true; do
                        _xmg_menu_banner "内核与服务高级维护" "安装诊断 / 恢复官方 unit / 卸载 Xray"
                        echo "1. 运行 Xray 安装诊断 (xmg xray diag)"
                        echo "2. 移除 XMG 服务覆盖 (恢复官方 unit)"
                        echo "3. 卸载 Xray 内核与配置"
                        echo "0. 返回"
                        echo
                        printf '请选择: '
                        read -r adv_c || break
                        case "$adv_c" in
                            1) xmg_xray_diag || true; _xmg_menu_pause ;;
                            2) xmg_xray_restore_systemd_unit || true; _xmg_menu_pause ;;
                            3) xmg_xray_uninstall || true; _xmg_menu_pause ;;
                            0|q|Q) break ;;
                            *) xmg_warn "无效选择"; _xmg_menu_pause ;;
                        esac
                    done
                fi
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                _xmg_menu_pause
                ;;
        esac
    done
}

xmg_menu_security() {
    _xmg_menu_load_common_lib >/dev/null 2>&1 || true
    _xmg_menu_load_firewall_lib >/dev/null 2>&1 || true
    local choice=""

    while true; do
        local fw_be="unknown" fw_st="未启用" ssh_p="22" ssh_pwd="未知" f2b_st="未安装"
        if declare -F xmg_firewall_backend >/dev/null 2>&1; then
            fw_be="$(xmg_firewall_backend 2>/dev/null || printf 'unknown')"
        fi
        if declare -F xmg_firewall_is_active >/dev/null 2>&1 && xmg_firewall_is_active >/dev/null 2>&1; then
            fw_st="运行中"
        fi
        if _xmg_menu_ensure_func ssh.sh xmg_ssh_effective >/dev/null 2>&1; then
            ssh_p="$(xmg_ssh_effective port 2>/dev/null || printf '22')"
            ssh_pwd="$(xmg_ssh_effective passwordauthentication 2>/dev/null || printf '未知')"
        fi
        if command -v fail2ban-client >/dev/null 2>&1; then
            if fail2ban-client status sshd >/dev/null 2>&1; then
                f2b_st="sshd jail 运行中"
            else
                f2b_st="已安装(未启用)"
            fi
        fi

        _xmg_menu_banner "防火墙与 SSH 安全" "端口联动放行 / SSH 加固 / fail2ban 防爆破"
        printf '防火墙后端 : %s (%s)\n' "$fw_be" "$fw_st"
        printf 'SSH 配置   : 端口=%s | 密码登录=%s | fail2ban=%s\n\n' "$ssh_p" "$ssh_pwd" "$f2b_st"

        echo "1. 查看防火墙规则状态"
        echo "2. 一键放行基础与当前全部代理端口"
        echo "3. 放行自定义端口"
        echo "4. 启用 / 禁用 / 安装防火墙"
        echo "5. SSH 安全加固菜单 (改端口 / 禁密码 / fail2ban)"
        echo "0. 返回"
        echo
        printf '请选择: '
        read -r choice || return 0

        case "$choice" in
            1)
                _xmg_menu_ensure_func firewall.sh xmg_firewall_status && { xmg_firewall_status || true; }
                _xmg_menu_pause
                ;;
            2)
                _xmg_menu_ensure_func firewall.sh xmg_firewall_allow_basic && { xmg_firewall_allow_basic || true; }
                _xmg_menu_pause
                ;;
            3)
                _xmg_menu_ensure_func firewall.sh xmg_firewall_allow_custom_port && { xmg_firewall_allow_custom_port || true; }
                _xmg_menu_pause
                ;;
            4)
                if _xmg_menu_ensure_func firewall.sh xmg_firewall_enable; then
                    local fw_act=""
                    if _xmg_menu_prompt fw_act "防火墙操作 [1=启用防火墙, 2=禁用防火墙, 3=安装防火墙组件]" "1" 0; then
                        case "$fw_act" in
                            1) xmg_firewall_enable || true ;;
                            2) xmg_firewall_disable || true ;;
                            3) xmg_firewall_install || true ;;
                            *) xmg_warn "无效选择" ;;
                        esac
                    fi
                fi
                _xmg_menu_pause
                ;;
            5)
                _xmg_menu_ensure_func ssh.sh xmg_ssh_menu && { xmg_ssh_menu || true; }
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                _xmg_menu_pause
                ;;
        esac
    done
}

_xmg_menu_vps_emergency() {
    local em_c=""
    while true; do
        _xmg_menu_banner "VPS 急救修复与回滚工具" "低频抢救工具：解锁 apt / 释放内存 / Xray 诊断 / 回滚"
        echo "1. 强解 apt/dpkg 锁并修复包数据库 (Debian 系)"
        echo "2. 释放系统内存缓存 (sync && drop_caches)"
        echo "3. Xray 安装异常诊断 (xmg xray diag)"
        echo "4. XMG 版本与配置回滚 (xmg update rollback)"
        echo "0. 返回"
        echo
        printf '请选择: '
        read -r em_c || return 0

        case "$em_c" in
            1)
                _xmg_menu_load_common_lib >/dev/null 2>&1 || true
                if declare -F xmg_apt_unlock_and_repair >/dev/null 2>&1; then
                    xmg_warn "仅在确认后台包管理进程已僵死时执行强行解锁！"
                    if _xmg_menu_confirm "确认强制解除 apt/dpkg 锁并修复状态?" N; then
                        xmg_apt_unlock_and_repair || true
                    fi
                else
                    xmg_warn "当前环境不支持 apt_unlock_and_repair"
                fi
                _xmg_menu_pause
                ;;
            2)
                _xmg_menu_ensure_func maint.sh xmg_maint_drop_caches && { xmg_maint_drop_caches || true; }
                _xmg_menu_pause
                ;;
            3)
                _xmg_menu_ensure_func xray.sh xmg_xray_diag && { xmg_xray_diag || true; }
                _xmg_menu_pause
                ;;
            4)
                _xmg_menu_ensure_func update.sh xmg_update_rollback && { xmg_update_rollback || true; }
                _xmg_menu_pause
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                _xmg_menu_pause
                ;;
        esac
    done
}

xmg_menu_vps_ops() {
    _xmg_menu_load_common_lib >/dev/null 2>&1 || true
    _xmg_menu_load_system_lib >/dev/null 2>&1 || true
    local choice=""

    while true; do
        if declare -F xmg_system_refresh_basic >/dev/null 2>&1; then
            xmg_system_refresh_basic >/dev/null 2>&1 || true
        fi
        local rb_note=""
        [ -f /var/run/reboot-required ] && rb_note=" | 提示: 系统需要重启(reboot-required)"

        _xmg_menu_banner "体检自检与日常维护" "doctor 诊断 / selftest 自检 / 系统更新 / 清理 / 急救"
        printf '负载: %s | 内存: %s (%s) | 磁盘/: %s%s\n\n' \
            "${XMG_STATUS_LOAD:-unknown}" "${XMG_STATUS_MEM_DETAIL:-unknown}" \
            "${XMG_STATUS_MEM_PERCENT:-unknown}" "${XMG_STATUS_DISK_ROOT:-unknown}" "$rb_note"

        echo "1. 全面健康体检 (xmg doctor)"
        echo "2. 安装一致性自检 (xmg selftest)"
        echo "3. 一键系统更新"
        echo "4. 一键深度磁盘清理 (journal 限容 + 包缓存 + 旧日志)"
        echo "5. 流量统计与磁盘概览 (vnstat + df)"
        echo "6. 进程与异常排查 (TOP 5 负载 / 僵尸进程)"
        echo "7. 急救工具 (解 apt 锁 / 释放缓存 / xray diag / 回滚)"
        echo "0. 返回"
        echo
        printf '请选择: '
        read -r choice || return 0

        case "$choice" in
            1)
                _xmg_menu_ensure_func doctor.sh xmg_doctor_menu && { xmg_doctor_menu || true; }
                ;;
            2)
                _xmg_menu_ensure_func selftest.sh xmg_selftest_run && { xmg_selftest_run || true; }
                _xmg_menu_pause
                ;;
            3)
                _xmg_menu_ensure_func maint.sh xmg_maint_update && { xmg_maint_update || true; }
                _xmg_menu_pause
                ;;
            4)
                _xmg_menu_ensure_func maint.sh xmg_maint_clean && { xmg_maint_clean || true; }
                _xmg_menu_pause
                ;;
            5)
                if _xmg_menu_ensure_func maint.sh xmg_maint_disk_overview; then
                    local view_c=""
                    if _xmg_menu_prompt view_c "查看方式 [1=磁盘占用概览(只读), 2=vnstat 流量统计]" "1" 0; then
                        if [ "$view_c" = "2" ]; then
                            xmg_maint_vnstat || true
                        else
                            xmg_maint_disk_overview || true
                        fi
                    fi
                fi
                _xmg_menu_pause
                ;;
            6)
                _xmg_menu_ensure_func maint.sh xmg_maint_process_inspect && { xmg_maint_process_inspect || true; }
                _xmg_menu_pause
                ;;
            7)
                _xmg_menu_vps_emergency || true
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                _xmg_menu_pause
                ;;
        esac
    done
}

xmg_menu_self_mgmt() {
    _xmg_menu_load_common_lib >/dev/null 2>&1 || true
    local choice=""

    while true; do
        local cur_v="${XMG_VERSION:-unknown}"
        if _xmg_menu_ensure_func update.sh xmg_update_current_version >/dev/null 2>&1; then
            cur_v="$(xmg_update_current_version 2>/dev/null || printf '%s' "${XMG_VERSION:-unknown}")"
        fi

        _xmg_menu_banner "XMG 自身更新与卸载" "当前版本: $cur_v | 安装目录: ${XMG_HOME:-/opt/xmg}"
        echo "1. 检查可用更新"
        echo "2. 执行在线升级"
        echo "3. 验证安装完整性"
        echo "4. 回滚到上一备份版本"
        echo "5. 高级更新选项 (强制重装 / 指定分支)"
        echo "6. 卸载 XMG (标准卸载 / 保留备份)"
        echo "0. 返回"
        echo
        printf '请选择: '
        read -r choice || return 0

        case "$choice" in
            1)
                _xmg_menu_ensure_func update.sh xmg_update_check_updates && { xmg_update_check_updates || true; }
                _xmg_menu_pause
                ;;
            2)
                _xmg_menu_ensure_func update.sh xmg_update_run && { xmg_update_run || true; }
                _xmg_menu_pause
                ;;
            3)
                _xmg_menu_ensure_func update.sh xmg_update_verify && { xmg_update_verify || true; }
                _xmg_menu_pause
                ;;
            4)
                _xmg_menu_ensure_func update.sh xmg_update_rollback && { xmg_update_rollback || true; }
                _xmg_menu_pause
                ;;
            5)
                if _xmg_menu_ensure_func update.sh _xmg_update_advanced_menu; then
                    _xmg_update_advanced_menu || true
                elif _xmg_menu_ensure_func update.sh xmg_update_menu; then
                    xmg_update_menu || true
                fi
                ;;
            6)
                _xmg_menu_ensure_func uninstall.sh xmg_uninstall_menu && { xmg_uninstall_menu || true; }
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                _xmg_menu_pause
                ;;
        esac
    done
}

# ===== 新机一键开局向导 (xmg wizard / 主面板 w) =====

xmg_onboarding_wizard() {
    _xmg_menu_load_common_lib >/dev/null 2>&1 || true
    _xmg_menu_load_firewall_lib >/dev/null 2>&1 || true

    _xmg_menu_banner "XMG 新机一键开局向导" "4 步完成：内核检查 -> 系统调优 -> 部署代理 -> 端口联动"

    # 步骤 1/4: 内核检查与按需安装
    local xbin=""
    if xbin="$(_xmg_menu_find_xray_bin 2>/dev/null)"; then
        xmg_info "步骤 1/4 [内核检查]: 已检测到 Xray 内核 ($xbin)"
        if ! _xmg_menu_confirm "是否保留现有 Xray 内核直接继续?" Y; then
            if _xmg_menu_ensure_func core.sh xmg_core_install; then
                _xmg_menu_load_xray_state
                xmg_core_install || { xmg_error "Xray 内核更新失败，开局向导已中止"; return 1; }
            fi
        fi
    else
        xmg_warn "步骤 1/4 [内核检查]: 未检测到 Xray 内核"
        if _xmg_menu_confirm "是否立即安装 Xray 内核?" Y; then
            if _xmg_menu_ensure_func core.sh xmg_core_install; then
                _xmg_menu_load_xray_state
                xmg_core_install || { xmg_error "Xray 内核安装失败，开局向导已中止"; return 1; }
            else
                xmg_error "缺少 core.sh 模块，无法安装内核"
                return 1
            fi
        else
            xmg_info "已跳过内核安装，退出一键开局向导"
            return 0
        fi
    fi

    # 步骤 2/4: 本机推荐系统调优
    echo
    if _xmg_menu_confirm "步骤 2/4 [系统调优]: 是否立即应用本机推荐优化 (BBR+FQ / 网络分档 / 时间同步)?" Y; then
        if _xmg_menu_ensure_func tune.sh xmg_tune_auto; then
            xmg_tune_auto || xmg_warn "部分调优项未能完整生效，继续后续配置"
        else
            xmg_warn "未加载 tune.sh，跳过自动调优"
        fi
    else
        xmg_info "已跳过系统调优"
    fi

    # 步骤 3/4: 选择并部署代理方案
    echo
    echo "步骤 3/4 [选择代理方案]:"
    echo "  1. VLESS + RAW + REALITY + Vision (免证书，推荐；自动优选同区域名)"
    echo "  2. VLESS + XHTTP + TLS (需自有域名，支持 ACME/CF Full)"
    echo "  3. SOCKS5 (仅用户名密码认证)"
    echo "  4. Shadowsocks 2022 (强加密)"
    echo "  0. 跳过此步"
    local proto_choice=""
    if ! _xmg_menu_prompt proto_choice "请选择代理方案 (1-4, 0 跳过)" "1" 0; then
        xmg_info "已取消一键开局向导"
        return 0
    fi

    case "$proto_choice" in
        1)
            if _xmg_menu_ensure_func proxy.sh xmg_proxy_reality_wizard; then
                xmg_proxy_reality_wizard || return 1
            else
                xmg_error "缺少 proxy.sh，无法配置 REALITY"
                return 1
            fi
            ;;
        2)
            if _xmg_menu_ensure_func proxy.sh xmg_proxy_vless_wizard; then
                xmg_proxy_vless_wizard || return 1
            else
                xmg_error "缺少 proxy.sh，无法配置 VLESS+TLS"
                return 1
            fi
            ;;
        3)
            if _xmg_menu_ensure_func proxy.sh xmg_proxy_socks_wizard; then
                xmg_proxy_socks_wizard || return 1
            else
                xmg_error "缺少 proxy.sh，无法配置 SOCKS5"
                return 1
            fi
            ;;
        4)
            if _xmg_menu_ensure_func proxy.sh xmg_proxy_ss2022_wizard; then
                xmg_proxy_ss2022_wizard || return 1
            else
                xmg_error "缺少 proxy.sh，无法配置 Shadowsocks 2022"
                return 1
            fi
            ;;
        0)
            xmg_info "已跳过代理部署步骤"
            ;;
        *)
            xmg_warn "无效选择 '$proto_choice'，跳过代理部署"
            ;;
    esac

    # 步骤 4/4: 防火墙端口联动与汇总输出
    echo
    if declare -F xmg_firewall_is_active >/dev/null 2>&1 && xmg_firewall_is_active >/dev/null 2>&1; then
        local missing="" line="" inline=""
        if declare -F xmg_firewall_missing_proxy_ports >/dev/null 2>&1; then
            missing="$(xmg_firewall_missing_proxy_ports 2>/dev/null || true)"
        fi
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            inline="${inline:+$inline, }$line"
        done <<< "$missing"
        if [ -n "$inline" ]; then
            xmg_warn "步骤 4/4 [端口联动]: 防火墙已启用，但未放行代理端口: $inline"
            if _xmg_menu_confirm "是否立即放行基础端口与当前代理端口?" Y; then
                xmg_firewall_allow_basic || xmg_warn "自动放行失败，请稍后执行 xmg firewall allow"
            fi
        else
            xmg_info "步骤 4/4 [端口联动]: 防火墙已就绪，代理端口均已放行"
        fi
    else
        xmg_info "步骤 4/4 [端口联动]: 当前防火墙未启用，可稍后在「4. 防火墙与 SSH 安全」放行端口并启用"
    fi

    if declare -F xmg_proxy_print_compact_table >/dev/null 2>&1; then
        echo
        xmg_proxy_print_compact_table || true
    fi
    xmg_info "一键开局向导完成！可随时按 [1] 查看分享链接或 [m] 进入实时监控。"
    return 0
}

# ===== 主控制台显示与交互循环 =====

xmg_menu_show() {
    _xmg_menu_banner "XMG 主控制台" "代理配置与出站 + VPS 维护与安全"

    xmg_menu_draw_dashboard
    echo

    xmg_menu_discover_modules

    _XMG_MENU_CUSTOM_IDXS=()
    local i=0
    for i in "${!XMG_MENU_FILES[@]}"; do
        if ! _xmg_menu_is_builtin_consolidated "${XMG_MENU_FILES[$i]}"; then
            _XMG_MENU_CUSTOM_IDXS+=("$i")
        fi
    done

    cat <<'EOF'
【代理配置与出站】
  1. 节点代理管理        (REALITY / VLESS+TLS / SS2022 / SOCKS5 / 链接)
  2. WARP 全局出站       (全局清洁出口 / IPv4|IPv6|双栈 / 避送中)
  3. 内核与 Xray 服务    (安装切换版本 / GEO 分流 / 启停日志)

【VPS 维护与安全】
  4. 防火墙与 SSH 安全   (端口放行 / 防火墙开关 / SSH 加固 / fail2ban)
  5. 系统与网络调优      (一键推荐优化 / BBR / 缓冲分档 / DNS / Swap)
  6. 体检自检与日常维护  (doctor 体检 / selftest 自检 / 更新 / 清理 / 急救)
EOF

    if [ "${#_XMG_MENU_CUSTOM_IDXS[@]}" -gt 0 ]; then
        echo
        echo "【扩展模块】"
        local cnum=7
        for i in "${_XMG_MENU_CUSTOM_IDXS[@]}"; do
            printf '  %d. %s\n' "$cnum" "${XMG_MENU_LABELS[$i]}"
            cnum=$((cnum + 1))
        done
    fi

    echo
    echo "快捷: [w] 一键开局  [m] 实时监控  [u] XMG 更新/卸载  [r] 刷新状态  [0/q] 退出"
    echo
}

xmg_menu_loop() {
    local choice=""
    local n=0
    local custom_count=0
    local max_custom=6

    while true; do
        xmg_menu_show

        printf '请选择: '
        read -r choice || return 0

        case "$choice" in
            0|q|Q)
                if [ "${XMG_NO_CLEAR:-0}" != "1" ] && [ -t 1 ]; then
                    clear 2>/dev/null || true
                fi
                return 0
                ;;
            1)
                if _xmg_menu_ensure_func proxy.sh xmg_proxy_menu; then
                    xmg_proxy_menu || true
                else
                    xmg_warn "proxy.sh 模块不可用"
                    _xmg_menu_pause
                fi
                ;;
            2)
                if _xmg_menu_ensure_func warp.sh xmg_warp_menu; then
                    xmg_warp_menu || true
                else
                    xmg_warn "warp.sh 模块不可用"
                    _xmg_menu_pause
                fi
                ;;
            3)
                xmg_menu_core_xray || true
                ;;
            4)
                xmg_menu_security || true
                ;;
            5)
                if _xmg_menu_ensure_func tune.sh xmg_tune_menu; then
                    xmg_tune_menu || true
                else
                    xmg_warn "tune.sh 模块不可用"
                    _xmg_menu_pause
                fi
                ;;
            6)
                xmg_menu_vps_ops || true
                ;;
            w|W)
                xmg_onboarding_wizard || true
                _xmg_menu_pause
                ;;
            u|U)
                xmg_menu_self_mgmt || true
                ;;
            r|R)
                _xmg_menu_load_system_lib >/dev/null 2>&1 || true
                if declare -F xmg_system_refresh_all >/dev/null 2>&1; then
                    xmg_system_refresh_all force >/dev/null 2>&1 || true
                fi
                ;;
            m|M)
                if [ "${_XMG_IN_MONITOR:-0}" = "1" ]; then
                    return 0
                fi
                if declare -F xmg_monitor_loop >/dev/null 2>&1 || _xmg_menu_ensure_func monitor.sh xmg_monitor_loop; then
                    xmg_monitor_loop || true
                else
                    xmg_warn "实时监控模块不可用"
                    _xmg_menu_pause
                fi
                ;;
            '')
                xmg_warn "无效选择"
                _xmg_menu_pause
                ;;
            *)
                if [[ "$choice" =~ ^[0-9]+$ ]] && [ "${#choice}" -le 4 ]; then
                    n=$((10#$choice))
                    custom_count="${#_XMG_MENU_CUSTOM_IDXS[@]}"
                    max_custom=$((6 + custom_count))
                    if [ "$n" -ge 7 ] && [ "$n" -le "$max_custom" ]; then
                        xmg_menu_open_module_by_index "${_XMG_MENU_CUSTOM_IDXS[$((n - 7))]}"
                        continue
                    fi
                fi
                xmg_warn "无效选择"
                _xmg_menu_pause
                ;;
        esac
    done
}
