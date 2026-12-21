#!/usr/bin/env bash
# shellcheck shell=bash
# coding: utf-8
#
# XMG_MENU_LABEL: 节点代理管理
# proxy.sh - 代理方案管理与命令入口
#
# 说明：
#   - apply / status / disable / export 均以 state 为唯一真相，幂等
#   - apply 采用「内存草稿 + 校验通过后才落盘」的事务式流程：
#       * schema 校验失败 -> 返回 2，state.env 与 config.json 都不被触碰
#       * 内核校验失败   -> 返回 3（现网已按 state.sh 的规则回滚/保留）
#       * 运行失败       -> 返回 4
#   - 交互向导与 CLI 共用同一套函数，不重复实现逻辑
#
# 退出码约定：0 成功 / 2 校验失败 / 3 内核校验失败 / 4 运行失败

#===== 安全加载 =====
if [ "${XMG_PROXY_SH_LOADED:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi
XMG_PROXY_SH_LOADED=1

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

if [ -z "${BASH_VERSION:-}" ]; then
    echo "proxy.sh: requires bash" >&2
    return 1 2>/dev/null || exit 1
fi

XMG_HOME="${XMG_HOME:-/opt/xmg}"

# 基本日志函数回退
if ! declare -F xmg_info >/dev/null 2>&1; then
    xmg_info()  { printf '[INFO] %s\n' "$*"; }
    xmg_warn()  { printf '[WARN] %s\n' "$*" >&2; }
    xmg_error() { printf '[ERROR] %s\n' "$*" >&2; }
fi

# ===== 依赖加载 =====
# proxy.sh 依赖 state.sh (状态管理与事务)、render.sh (配置渲染) 与 core.sh (内核版本/控制)
_XMG_PROXY_LIBDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ! declare -F xmg_state_init >/dev/null 2>&1; then
    if [ -f "$_XMG_PROXY_LIBDIR/state.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_PROXY_LIBDIR/state.sh"
    elif [ -f "${XMG_LIB_DIR:-$XMG_HOME/lib}/state.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-$XMG_HOME/lib}/state.sh"
    fi
fi

if ! declare -F xmg_render_config >/dev/null 2>&1; then
    if [ -f "$_XMG_PROXY_LIBDIR/render.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_PROXY_LIBDIR/render.sh"
    elif [ -f "${XMG_LIB_DIR:-$XMG_HOME/lib}/render.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-$XMG_HOME/lib}/render.sh"
    fi
fi

if ! declare -F xmg_core_version >/dev/null 2>&1; then
    if [ -f "$_XMG_PROXY_LIBDIR/core.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_PROXY_LIBDIR/core.sh"
    elif [ -f "${XMG_LIB_DIR:-$XMG_HOME/lib}/core.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-$XMG_HOME/lib}/core.sh"
    fi
fi
unset _XMG_PROXY_LIBDIR

# 按需加载 xray.sh：不在加载期引入，避免覆盖 xmg_xray_binary（selftest 测试桩）
_xmg_proxy_load_xray_lib() {
    declare -F xmg_xray_sync_runtime >/dev/null 2>&1 && return 0
    local _f=""
    for _f in "${XMG_LIB_DIR:-$XMG_HOME/lib}/xray.sh" "$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)/xray.sh"; do
        if [ -r "$_f" ]; then
            # shellcheck source=/dev/null
            source "$_f"
            declare -F xmg_xray_sync_runtime >/dev/null 2>&1 && return 0
        fi
    done
    return 1
}

# acme.sh 证书申请路径。
# 安装目录自包含约束：acme.sh 与证书产物都必须落在 XMG_HOME 单一目录树内，
# 不得散落到 $HOME（默认 ~/.acme.sh）或 /etc/letsencrypt。
XMG_ACME_DIR="${XMG_ACME_DIR:-$XMG_HOME/acme.sh}"
XMG_ACME_CERT_FILE="${XMG_ACME_CERT_FILE:-$XMG_HOME/etc/xray/certs/fullchain.crt}"
XMG_ACME_KEY_FILE="${XMG_ACME_KEY_FILE:-$XMG_HOME/etc/xray/certs/priv.key}"
export XMG_HOME XMG_ACME_DIR XMG_ACME_CERT_FILE XMG_ACME_KEY_FILE

# ===== 参数解析 =====
# 把 --key value 形式的参数存入关联数组 PARAMS。
# 键名用下划线（socks_port）而非连字符，便于后续当变量名拼接。
declare -gA PARAMS=()

xmg_proxy_parse_args() {
    PARAMS=()
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --file)              PARAMS["file"]="${2:-}";              shift 2 || return 2 ;;
            --socks)             PARAMS["socks"]="${2:-}";             shift 2 || return 2 ;;
            --socks-port)        PARAMS["socks_port"]="${2:-}";        shift 2 || return 2 ;;
            --socks-listen)      PARAMS["socks_listen"]="${2:-}";      shift 2 || return 2 ;;
            --socks-user)        PARAMS["socks_user"]="${2:-}";        shift 2 || return 2 ;;
            --socks-pass)        PARAMS["socks_pass"]="${2:-}";        shift 2 || return 2 ;;
            --socks-udp)         PARAMS["socks_udp"]="${2:-}";         shift 2 || return 2 ;;
            --vless)             PARAMS["vless"]="${2:-}";             shift 2 || return 2 ;;
            --vless-encryption)  PARAMS["vless_encryption"]="${2:-}";  shift 2 || return 2 ;;
            --vless-decryption)  PARAMS["vless_decryption"]="${2:-}";  shift 2 || return 2 ;;
            --ss2022)            PARAMS["ss2022"]="${2:-}";            shift 2 || return 2 ;;
            --ss2022-port)       PARAMS["ss2022_port"]="${2:-}";       shift 2 || return 2 ;;
            --ss2022-listen)     PARAMS["ss2022_listen"]="${2:-}";     shift 2 || return 2 ;;
            --ss2022-password)   PARAMS["ss2022_password"]="${2:-}";   shift 2 || return 2 ;;
            --ss2022-external-port) PARAMS["ss2022_external_port"]="${2:-}"; shift 2 || return 2 ;;
            --vless-port)        PARAMS["vless_port"]="${2:-}";        shift 2 || return 2 ;;
            --public-host)       PARAMS["public_host"]="${2:-}";       shift 2 || return 2 ;;
            --external-port)     PARAMS["external_port"]="${2:-}";     shift 2 || return 2 ;;
            --vless-external-port)   PARAMS["vless_external_port"]="${2:-}";   shift 2 || return 2 ;;
            --reality-external-port) PARAMS["reality_external_port"]="${2:-}"; shift 2 || return 2 ;;
            --vless-listen)      PARAMS["vless_listen"]="${2:-}";      shift 2 || return 2 ;;
            --vless-domain)      PARAMS["vless_domain"]="${2:-}";      shift 2 || return 2 ;;
            --vless-uuid)        PARAMS["vless_uuid"]="${2:-}";        shift 2 || return 2 ;;
            --vless-path)        PARAMS["vless_path"]="${2:-}";        shift 2 || return 2 ;;
            --vless-mode)        PARAMS["vless_mode"]="${2:-}";        shift 2 || return 2 ;;
            --vless-cert-source) PARAMS["vless_cert_source"]="${2:-}"; shift 2 || return 2 ;;
            --vless-cert-file)   PARAMS["vless_cert_file"]="${2:-}";   shift 2 || return 2 ;;
            --vless-key-file)    PARAMS["vless_key_file"]="${2:-}";    shift 2 || return 2 ;;
            --reality)           PARAMS["reality"]="${2:-}";           shift 2 || return 2 ;;
            --reality-port)      PARAMS["reality_port"]="${2:-}";      shift 2 || return 2 ;;
            --reality-listen)    PARAMS["reality_listen"]="${2:-}";    shift 2 || return 2 ;;
            --reality-uuid)      PARAMS["reality_uuid"]="${2:-}";      shift 2 || return 2 ;;
            --reality-dest)      PARAMS["reality_dest"]="${2:-}";      shift 2 || return 2 ;;
            --reality-sni)       PARAMS["reality_sni"]="${2:-}";       shift 2 || return 2 ;;
            --reality-private-key) PARAMS["reality_private_key"]="${2:-}"; shift 2 || return 2 ;;
            --reality-public-key|--reality-pbk) PARAMS["reality_public_key"]="${2:-}"; shift 2 || return 2 ;;
            --reality-sid)       PARAMS["reality_sid"]="${2:-}";       shift 2 || return 2 ;;
            --exclude)           PARAMS["exclude"]="${2:-}";           shift 2 || return 2 ;;
            --buffer-size)       PARAMS["buffer_size"]="${2:-}";       shift 2 || return 2 ;;
            *)
                xmg_error "未知参数: $1"
                return 2
                ;;
        esac
    done
    return 0
}

# on/off -> 1/0。合法时把结果打印到 stdout 并返回 0，非法返回 1。
# 注意：返回值是"是否合法"，取值靠 stdout，调用方必须用 $(...) 取。
_xmg_onoff() {
    case "${1:-}" in
        on|1|true|yes)   printf '1' ;;
        off|0|false|no)  printf '0' ;;
        *) return 1 ;;
    esac
    return 0
}

# ===== UUID 生成器（VLESS / REALITY 共用唯一真源）=====
# 优先级：1. xray uuid -> 2. /proc/sys/kernel/random/uuid -> 3. openssl rand -> 4. 纯 Bash v4 兜底
xmg_proxy_gen_uuid() {
    local u="" _xbin=""
    if declare -F xmg_xray_binary >/dev/null 2>&1; then
        _xbin="$(xmg_xray_binary 2>/dev/null || true)"
    fi
    if [ -n "$_xbin" ] && [ -x "$_xbin" ]; then
        u="$("$_xbin" uuid 2>/dev/null || true)"
        u="${u%%$'\n'*}"
        u="${u//$'\r'/}"
        u="${u//[[:space:]]/}"
    fi
    if [ -z "$u" ] && [ -r /proc/sys/kernel/random/uuid ]; then
        IFS= read -r u < /proc/sys/kernel/random/uuid 2>/dev/null || true
        u="${u//$'\r'/}"
        u="${u//[[:space:]]/}"
    fi
    if [ -z "$u" ] && command -v openssl >/dev/null 2>&1; then
        local hex=""
        hex="$(openssl rand -hex 16 2>/dev/null || true)"
        hex="${hex//[[:space:]]/}"
        if [ "${#hex}" -eq 32 ]; then
            u="${hex:0:8}-${hex:8:4}-${hex:12:4}-${hex:16:4}-${hex:20:12}"
        fi
    fi
    if [ -z "$u" ]; then
        printf -v u '%04x%04x-%04x-4%03x-%04x-%04x%04x%04x' \
            $RANDOM $RANDOM $RANDOM $((RANDOM & 0x0fff)) \
            $(((RANDOM & 0x3fff) | 0x8000)) $RANDOM $RANDOM $RANDOM
    fi
    printf '%s' "$u"
}

# ===== 事务式草稿 =====
# apply 先在内存里改 state，schema 校验通过才落盘。
# 采用 lib/state.sh 提供的暂存与单一事务落盘机制，消除 N+1 写放大。
_xmg_stage_reset() {
    xmg_state_stage_clear
}

_xmg_stage() {
    local __k="$1" __v="$2"
    xmg_state_stage "$__k" "$__v"
}

# 暂存一个"可空"参数：空值视为未提供，不暂存。
_xmg_stage_param() {
    [ -n "${2:-}" ] || return 0
    _xmg_stage "$1" "$2"
}

# 暂存一个开关参数：非法取值返回 2。
_xmg_stage_onoff() {
    local __key="$1" __raw="$2" __v=""
    __v="$(_xmg_onoff "$__raw")" || {
        xmg_error "$__key 的取值非法: '$__raw'（只能是 on/off、1/0、true/false）"
        return 2
    }
    _xmg_stage "$__key" "$__v"
}

# ===== apply =====
xmg_proxy_apply() {
    # 事务标记：apply 全程只 stage，不中途落盘。
    # 子函数（自签证书兜底等）据此跳过 commit_draft，统一由结尾的
    # xmg_state_commit 提交；否则校验失败时 state 已被写脏。
    local XMG_PROXY_TXN=1

    declare -F xmg_state_init >/dev/null 2>&1 && xmg_state_init
    xmg_proxy_parse_args "$@" || return 2
    local _vless_explicit=0 _vless_param=""
    if [ -n "${PARAMS[file]:-}" ]; then
        _vless_explicit=1
    else
        for _vless_param in vless vless_port vless_external_port vless_listen vless_domain vless_uuid vless_encryption vless_decryption vless_path vless_mode vless_cert_source vless_cert_file vless_key_file; do
            if [ -n "${PARAMS[$_vless_param]+set}" ]; then
                _vless_explicit=1
                break
            fi
        done
    fi
    _xmg_stage_reset

    local _prev_sni="" _prev_dest="" _prev_primary=""
    _prev_sni="$(xmg_state_get PROXY_REALITY_SNI "")"
    _prev_dest="$(xmg_state_get PROXY_REALITY_DEST "")"
    _prev_primary="${_prev_sni%%,*}"
    _prev_primary="${_prev_primary#"${_prev_primary%%[![:space:]]*}"}"
    _prev_primary="${_prev_primary%"${_prev_primary##*[![:space:]]}"}"

    # --file：覆盖式导入一份 state 文件到草稿（也参与落盘，保证幂等）
    local _imported_from_file=0 _file_staged_warp_en=0 _file_staged_warp_stack=0
    if [ -n "${PARAMS[file]:-}" ]; then
        [ -r "${PARAMS[file]}" ] || {
            xmg_error "状态文件不可读: ${PARAMS[file]}"
            return 2
        }
        _imported_from_file=1
        local line key val
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in ''|'#'*) continue ;; esac
            case "$line" in *=*) ;; *) continue ;; esac
            key="${line%%=*}"; val="${line#*=}"; val="${val%$'\r'}"
            _xmg_stage "$key" "$val"
            case "$key" in
                WARP_ENABLED) [ -n "$val" ] && _file_staged_warp_en=1 ;;
                WARP_STACK)   [ -n "$val" ] && _file_staged_warp_stack=1 ;;
            esac
        done < "${PARAMS[file]}"
    fi

    # 显式参数覆盖草稿
    _xmg_stage_param PROXY_SOCKS_PORT   "${PARAMS[socks_port]:-}"
    _xmg_stage_param PROXY_SOCKS_LISTEN "${PARAMS[socks_listen]:-}"
    _xmg_stage_param PROXY_SOCKS_USER   "${PARAMS[socks_user]:-}"
    _xmg_stage_param PROXY_SOCKS_PASS   "${PARAMS[socks_pass]:-}"
    _xmg_stage_param PROXY_VLESS_PORT   "${PARAMS[vless_port]:-}"
    [ -z "${PARAMS[public_host]+set}" ]           || _xmg_stage PROXY_PUBLIC_HOST "${PARAMS[public_host]}"
    [ -z "${PARAMS[external_port]+set}" ]         || _xmg_stage PROXY_EXTERNAL_PORT "${PARAMS[external_port]}"
    [ -z "${PARAMS[vless_external_port]+set}" ]   || _xmg_stage PROXY_VLESS_EXTERNAL_PORT "${PARAMS[vless_external_port]}"
    [ -z "${PARAMS[reality_external_port]+set}" ] || _xmg_stage PROXY_REALITY_EXTERNAL_PORT "${PARAMS[reality_external_port]}"
    _xmg_stage_param PROXY_VLESS_LISTEN "${PARAMS[vless_listen]:-}"
    _xmg_stage_param PROXY_VLESS_DOMAIN "${PARAMS[vless_domain]:-}"
    _xmg_stage_param PROXY_VLESS_UUID   "${PARAMS[vless_uuid]:-}"
    [ -z "${PARAMS[vless_encryption]+set}" ] || _xmg_stage PROXY_VLESS_ENCRYPTION "${PARAMS[vless_encryption]}"
    [ -z "${PARAMS[vless_decryption]+set}" ] || _xmg_stage PROXY_VLESS_DECRYPTION "${PARAMS[vless_decryption]}"
    _xmg_stage_param PROXY_SS2022_PORT "${PARAMS[ss2022_port]:-}"
    _xmg_stage_param PROXY_SS2022_LISTEN "${PARAMS[ss2022_listen]:-}"
    [ -z "${PARAMS[ss2022_password]+set}" ] || _xmg_stage PROXY_SS2022_PASSWORD "${PARAMS[ss2022_password]}"
    [ -z "${PARAMS[ss2022_external_port]+set}" ] || _xmg_stage PROXY_SS2022_EXTERNAL_PORT "${PARAMS[ss2022_external_port]}"
    _xmg_stage_param PROXY_VLESS_PATH   "${PARAMS[vless_path]:-}"
    _xmg_stage_param PROXY_VLESS_MODE   "${PARAMS[vless_mode]:-}"
    _xmg_stage_param PROXY_VLESS_CERT_SOURCE "${PARAMS[vless_cert_source]:-}"
    _xmg_stage_param PROXY_VLESS_CERT_FILE   "${PARAMS[vless_cert_file]:-}"
    _xmg_stage_param PROXY_VLESS_KEY_FILE    "${PARAMS[vless_key_file]:-}"
    _xmg_stage_param PROXY_REALITY_PORT      "${PARAMS[reality_port]:-}"
    _xmg_stage_param PROXY_REALITY_LISTEN    "${PARAMS[reality_listen]:-}"
    _xmg_stage_param PROXY_REALITY_UUID      "${PARAMS[reality_uuid]:-}"
    _xmg_stage_param PROXY_REALITY_DEST      "${PARAMS[reality_dest]:-}"
    if [ -n "${PARAMS[reality_sni]:-}" ]; then
        local _sni_raw="" _sni_trimmed="" _sni_joined=""
        local -a _sni_parts=()
        IFS=',' read -r -a _sni_parts <<< "${PARAMS[reality_sni]}"
        for _sni_raw in "${_sni_parts[@]}"; do
            _sni_trimmed="${_sni_raw#"${_sni_raw%%[![:space:]]*}"}"
            _sni_trimmed="${_sni_trimmed%"${_sni_trimmed##*[![:space:]]}"}"
            [ -z "$_sni_joined" ] || _sni_joined+=","
            _sni_joined+="$_sni_trimmed"
        done
        _xmg_stage PROXY_REALITY_SNI "$_sni_joined"
    fi
    _xmg_stage_param PROXY_REALITY_PRIVATE_KEY "${PARAMS[reality_private_key]:-}"
    _xmg_stage_param PROXY_REALITY_PUBLIC_KEY  "${PARAMS[reality_public_key]:-}"
    [ -z "${PARAMS[reality_sid]+set}" ]           || _xmg_stage PROXY_REALITY_SHORT_ID "${PARAMS[reality_sid]}"

    if [ -n "${PARAMS[buffer_size]+set}" ]; then
        local _buf_arg="${PARAMS[buffer_size]}"
        if [ "$_buf_arg" = "auto" ]; then
            local _buf_auto_val=""
            _buf_auto_val="$(xmg_state_adaptive_buffer_size)"
            _xmg_stage XMG_BUFFER_AUTO "1"
            _xmg_stage XMG_BUFFER_SIZE "$_buf_auto_val"
        elif [[ "$_buf_arg" =~ ^[0-9]+$ ]] && [ "${#_buf_arg}" -le 9 ] && [ "$((10#$_buf_arg))" -ge 1 ]; then
            _xmg_stage XMG_BUFFER_AUTO "0"
            _xmg_stage XMG_BUFFER_SIZE "$((10#$_buf_arg))"
        else
            xmg_error "buffer-size 必须为 auto 或正整数: '$_buf_arg'"
            xmg_state_stage_clear
            return 2
        fi
    elif [ "$(xmg_state_get XMG_BUFFER_AUTO 0)" = "1" ] && [ "${XMG_TEST_MODE:-0}" != "1" ]; then
        local _buf_sync_val=""
        _buf_sync_val="$(xmg_state_adaptive_buffer_size)"
        if [ -n "$_buf_sync_val" ] && [ "$_buf_sync_val" != "$(xmg_state_get XMG_BUFFER_SIZE "")" ]; then
            _xmg_stage XMG_BUFFER_SIZE "$_buf_sync_val"
        fi
    fi

    if [ -n "${PARAMS[socks]:-}" ]; then
        _xmg_stage_onoff PROXY_SOCKS_ENABLED "${PARAMS[socks]}" || {
            xmg_state_stage_clear; return 2
        }
    fi
    if [ -n "${PARAMS[socks_udp]:-}" ]; then
        _xmg_stage_onoff PROXY_SOCKS_UDP "${PARAMS[socks_udp]}" || {
            xmg_state_stage_clear; return 2
        }
    fi
    if [ -n "${PARAMS[vless]:-}" ]; then
        _xmg_stage_onoff PROXY_VLESS_ENABLED "${PARAMS[vless]}" || {
            xmg_state_stage_clear; return 2
        }
    fi
    if [ -n "${PARAMS[ss2022]:-}" ]; then
        _xmg_stage_onoff PROXY_SS2022_ENABLED "${PARAMS[ss2022]}" || {
            xmg_state_stage_clear; return 2
        }
    fi
    local _was_reality_on=""
    _was_reality_on="$(xmg_state_get PROXY_REALITY_ENABLED 0)"
    if [ -n "${PARAMS[reality]:-}" ]; then
        _xmg_stage_onoff PROXY_REALITY_ENABLED "${PARAMS[reality]}" || {
            xmg_state_stage_clear; return 2
        }
    fi

    # VLESS 自举：启用 VLESS 且未显式提供 UUID 时自动生成，避免 CLI/向导留空直接报错
    if [ "$(xmg_state_get PROXY_VLESS_ENABLED 0)" = "1" ]; then
        local _v_uuid=""
        _v_uuid="$(xmg_state_get PROXY_VLESS_UUID "")"
        if [ -z "$_v_uuid" ]; then
            _v_uuid="$(xmg_proxy_gen_uuid 2>/dev/null || true)"
            if [ -n "$_v_uuid" ]; then
                _xmg_stage PROXY_VLESS_UUID "$_v_uuid"
                xmg_info "已自动生成 VLESS UUID: $_v_uuid"
            fi
        fi
    fi

    # REALITY 自举：UUID / privateKey / shortId 缺失时自动补齐。
    # 必须在 schema 校验之前完成，否则校验会直接以「不能为空」失败。
    if [ "$(xmg_state_get PROXY_REALITY_ENABLED 0)" = "1" ]; then
        local r_uuid="" r_pk="" r_pub="" r_sid="" _kp="" _uuid_generated=0
        r_uuid="$(xmg_state_get PROXY_REALITY_UUID "")"
        [ -n "$r_uuid" ] || r_uuid="$(xmg_state_get PROXY_VLESS_UUID "")"
        if [ -z "$r_uuid" ]; then
            r_uuid="$(xmg_proxy_gen_uuid 2>/dev/null || true)"
            [ -n "$r_uuid" ] && _uuid_generated=1
        fi
        [ -n "$r_uuid" ] && _xmg_stage PROXY_REALITY_UUID "$r_uuid"

        local _cur_sni="" _cur_dest="" _auto_sni="" _need_auto=0
        _cur_sni="$(xmg_state_get PROXY_REALITY_SNI "")"
        _cur_dest="$(xmg_state_get PROXY_REALITY_DEST "")"
        if [ "$_cur_sni" = "auto" ] || [ "$_cur_dest" = "auto" ]; then
            _need_auto=1
        elif [ "${XMG_TEST_MODE:-0}" != "1" ]; then
            if [ -z "$_cur_sni" ]; then
                _need_auto=1
            elif [ "${_was_reality_on:-0}" != "1" ] && [ -z "${PARAMS[reality_sni]:-}" ]; then
                case "$_cur_sni" in
                    mirrors.ocf.berkeley.edu|www.microsoft.com) _need_auto=1 ;;
                esac
            fi
        fi
        if [ "$_need_auto" = "1" ]; then
            _auto_sni="$(xmg_proxy_reality_auto_target "" "${PARAMS[exclude]:-}" 2>/dev/null || printf 'mirrors.ocf.berkeley.edu\n')"
            _xmg_stage PROXY_REALITY_SNI "$_auto_sni"
            if [ -z "${PARAMS[reality_dest]:-}" ] || [ "${PARAMS[reality_dest]:-}" = "auto" ]; then
                if [ "${PARAMS[reality_dest]:-}" = "auto" ] || _xmg_proxy_reality_should_sync_dest "$_prev_dest" "$_prev_primary"; then
                    _xmg_stage PROXY_REALITY_DEST "${_auto_sni}:443"
                else
                    xmg_info "检测到自定义 REALITY 回落目标(dest=$_prev_dest)，已予以保留；如需同步为 ${_auto_sni}:443 请显式传 --reality-dest"
                fi
            fi
            xmg_info "已按本机地区自动优选 REALITY 伪装目标(无 CDN / 大流量独立源站): $_auto_sni ($(xmg_state_get PROXY_REALITY_DEST ""))"
        elif [ -n "$_cur_sni" ]; then
            if [ -n "${PARAMS[reality_sni]:-}" ] && [ -z "${PARAMS[reality_dest]:-}" ]; then
                local _first_sni="${_cur_sni%%,*}"
                _first_sni="${_first_sni#"${_first_sni%%[![:space:]]*}"}"
                _first_sni="${_first_sni%"${_first_sni##*[![:space:]]}"}"
                if _xmg_proxy_reality_should_sync_dest "$_prev_dest" "$_prev_primary"; then
                    [ -n "$_first_sni" ] && _xmg_stage PROXY_REALITY_DEST "${_first_sni}:443"
                elif [ -n "$_first_sni" ] && [ "$_prev_dest" != "${_first_sni}:443" ]; then
                    xmg_info "检测到自定义 REALITY 回落目标(dest=$_prev_dest)，已予以保留；如需同步为 ${_first_sni}:443 请显式传 --reality-dest"
                fi
            fi
            _xmg_proxy_reality_warn_if_cdn "$_cur_sni"
        fi
        if [ "$_uuid_generated" = "1" ]; then
            xmg_info "已自动生成 REALITY UUID: $r_uuid（客户端链接使用同一值）"
        fi

        r_pk="$(xmg_state_get PROXY_REALITY_PRIVATE_KEY "")"
        if [ -z "$r_pk" ]; then
            _kp="$(xmg_proxy_reality_keygen_raw 2>/dev/null || true)"
            if [ -n "$_kp" ]; then
                read -r r_pk r_pub <<< "$_kp"
                _xmg_stage PROXY_REALITY_PRIVATE_KEY "$r_pk"
                if [ -n "$r_pub" ]; then
                    _xmg_stage PROXY_REALITY_PUBLIC_KEY "$r_pub"
                fi
                xmg_info "已自动生成 REALITY 密钥对（公钥: ${r_pub:-推导失败}）"
            fi
        fi

        # 私钥已在、公钥缺失（旧版本升级或手工导入）：能推导就补，link 不再依赖运行时反推
        if [ -n "$r_pk" ] && [ -z "$(xmg_state_get PROXY_REALITY_PUBLIC_KEY "")" ]; then
            local _derived_pub=""
            _derived_pub="$(_xmg_proxy_reality_pubkey "$r_pk" 2>/dev/null || true)"
            if [ -n "$_derived_pub" ]; then
                _xmg_stage PROXY_REALITY_PUBLIC_KEY "$_derived_pub"
            fi
        fi

        # 公私钥成对性校验：两者都有但不成对时按私钥重推，否则客户端会收到真实证书
        local _pub_now="" _pub_derived=""
        _pub_now="$(xmg_state_get PROXY_REALITY_PUBLIC_KEY "")"
        if [ -n "$r_pk" ] && [ -n "$_pub_now" ]; then
            _pub_derived="$(_xmg_proxy_reality_pubkey "$r_pk" 2>/dev/null || true)"
            if [ -n "$_pub_derived" ] && [ "$_pub_derived" != "$(_xmg_proxy_normalize_pbk "$_pub_now")" ]; then
                xmg_warn "REALITY 公钥与私钥不匹配，已按私钥重新推导并覆盖"
                _xmg_stage PROXY_REALITY_PUBLIC_KEY "$_pub_derived"
            fi
        fi

        r_sid="$(xmg_state_get PROXY_REALITY_SHORT_ID "")"
        # 仅在首次启用 REALITY 时自动生成随机 shortId；
        # 若现网原本就是启用态且 shortId 为空（合法配置），升级重渲染绝不擅自随机生成新 shortId 踢断现有客户端
        if [ -z "$r_sid" ] && [ "${_was_reality_on:-0}" != "1" ] && command -v openssl >/dev/null 2>&1; then
            r_sid="$(openssl rand -hex 8 2>/dev/null || true)"
            [ -n "$r_sid" ] && _xmg_stage PROXY_REALITY_SHORT_ID "$r_sid"
        fi
        if [ "${_was_reality_on:-0}" = "1" ] && [ -n "${XMG_STATE[PROXY_REALITY_PATH]:-}" ]; then
            xmg_info "检测到历史 XHTTP REALITY 配置，已自动升级为 RAW + Vision；请执行 xmg proxy link reality 更新客户端分享链接。"
        fi
    fi

    # 升级时遇到旧 state 中已启用但没有 VLESS Encryption 密钥对的节点：
    # 明确停用旧入站并要求用户重新配置；不生成空 decryption，也不阻塞其他协议。
    if [ "$_vless_explicit" != "1" ] && [ "$(xmg_state_get PROXY_VLESS_ENABLED 0)" = "1" ]; then
        local _legacy_vless_encryption="" _legacy_vless_decryption=""
        _legacy_vless_encryption="$(xmg_state_get PROXY_VLESS_ENCRYPTION "")"
        _legacy_vless_decryption="$(xmg_state_get PROXY_VLESS_DECRYPTION "")"
        if [ -z "$_legacy_vless_encryption" ] || [ -z "$_legacy_vless_decryption" ] || [ "$_legacy_vless_decryption" = "none" ]; then
            _xmg_stage PROXY_VLESS_ENABLED 0
            xmg_warn "检测到旧版 VLESS+TLS 缺少有效加密密钥对，已停用旧入站；请重新配置（执行 xray vlessenc），其他协议更新不受影响。"
        fi
    fi
    # schema 校验：读内存草稿。失败时丢弃草稿（state 文件从未被写），绝不触碰现网。
    if ! xmg_state_validate; then
        xmg_state_stage_clear
        return 2
    fi

    # apply 只应用明确配置的证书；签发失败不得自动换成自签证书。
    if [ "${XMG_STATE[PROXY_VLESS_ENABLED]:-0}" = 1 ] && [ "${XMG_TEST_MODE:-0}" != 1 ]; then
        if [ ! -s "${XMG_STATE[PROXY_VLESS_CERT_FILE]:-}" ] || [ ! -s "${XMG_STATE[PROXY_VLESS_KEY_FILE]:-}" ]; then
            xmg_error "VLESS 证书或私钥未就绪，请先申请证书或明确选择自签证书"
            xmg_state_stage_clear
            return 4
        fi
    fi

    # --file 导入 WARP_ENABLED=1 时校验私钥可用性（state 或 account.json），
    # 防止静默渲染出无 warp-out 配置却返回 0 并写入 WARP_ENABLED=1。
    if [ "$_imported_from_file" -eq 1 ] && [ "${XMG_STATE_STAGE[WARP_ENABLED]:-${XMG_STATE[WARP_ENABLED]:-0}}" = "1" ]; then
        local _imp_pk="" _imp_acc="${XMG_WARP_ACCOUNT_FILE:-${XMG_WARP_DIR:-${XMG_HOME:-/opt/xmg}/warp}/account.json}"
        _imp_pk="${XMG_STATE_STAGE[WARP_PRIVATE_KEY]:-${XMG_STATE[WARP_PRIVATE_KEY]:-}}"
        if [ -z "$_imp_pk" ] && declare -F _xmg_render_recover_warp_privkey >/dev/null 2>&1; then
            _imp_pk="$(_xmg_render_recover_warp_privkey 2>/dev/null || true)"
        elif [ -z "$_imp_pk" ] && [ -r "$_imp_acc" ]; then
            _imp_pk="$(grep -o '"private_key"[[:space:]]*:[[:space:]]*"[^"]*"' "$_imp_acc" 2>/dev/null | head -1 | cut -d'"' -f4 || true)"
        fi
        if [ -z "$_imp_pk" ]; then
            xmg_error "导入失败：state 文件启用了 WARP_ENABLED=1，但缺少 WARP_PRIVATE_KEY 且未找到含 private_key 的 $_imp_acc"
            xmg_state_stage_clear
            return 2
        fi
    fi

    # 渲染到临时文件（从已通过校验的草稿读出）
    # 注意：Xray 依赖 .json 后缀识别配置格式（无后缀时 xray run -test 会报 Failed to get format）
    local socks_on vless_on tmpdir tmp rc
    socks_on="${XMG_STATE[PROXY_SOCKS_ENABLED]:-0}"
    vless_on="${XMG_STATE[PROXY_VLESS_ENABLED]:-0}"
    tmpdir="$(mktemp -d)" || { xmg_error "无法创建临时目录"; xmg_state_stage_clear; return 4; }
    tmp="$tmpdir/config.json"
    if ! xmg_render_config "$socks_on" "$vless_on" > "$tmp"; then
        rm -rf "$tmpdir"
        xmg_state_stage_clear
        xmg_error "渲染配置失败"
        return 4
    fi

    if [ "${XMG_TEST_MODE:-0}" != "1" ] && [ "${XMG_PROXY_NO_RELOAD:-0}" != "1" ]; then
        _xmg_proxy_load_xray_lib >/dev/null 2>&1 || true
    fi

    # 双文件联合两阶段原子提交：由 xmg_state_commit 执行（Phase 1 预检失败绝不污染 state.env）。
    # 在 set -e/pipefail 下必须显式捕获失败，保证临时目录始终清理。
    local -A _stage_snap=()
    local _sk=""
    for _sk in "${!XMG_STATE_STAGE[@]}"; do
        _stage_snap["$_sk"]="${XMG_STATE_STAGE[$_sk]}"
    done
    local _geo_on_before="" _warp_split_before=""
    _geo_on_before="$(xmg_state_get XRAY_GEO_ENABLED 1 2>/dev/null || echo 1)"
    _warp_split_before="$(xmg_state_get XRAY_GEO_WARP_SPLIT 0 2>/dev/null || echo 0)"
    local _warp_on_before=""
    _warp_on_before="$(xmg_state_get WARP_ENABLED 0 2>/dev/null || echo 0)"

    rc=0
    xmg_state_commit "$tmp" || rc=$?
    if [ "$rc" -eq 3 ] && [ "$_geo_on_before" = "1" ] \
        && grep -qE '"(geosite|geoip):' "$tmp" 2>/dev/null; then
        xmg_warn "含 GEO 规则的配置未通过 Xray 校验（.dat 可能缺失或损坏），正在尝试降级关闭 GEO 后重试..."
        # xmg_state_commit 返回 3 前已执行 xmg_state_stage_clear，必须先恢复全部暂存草稿，
        # 否则本次 proxy apply 的端口/密码/UUID 等变更会被静默丢弃。
        for _sk in "${!_stage_snap[@]}"; do
            _xmg_stage "$_sk" "${_stage_snap[$_sk]}" || true
        done
        _xmg_stage XRAY_GEO_ENABLED 0
        local _fb_tmp="$tmpdir/config-nogeo.json"
        if XMG_XRAY_GEO_DISABLE=1 xmg_render_config "$socks_on" "$vless_on" > "$_fb_tmp"; then
            local _fb_rc=0
            xmg_state_commit "$_fb_tmp" || _fb_rc=$?
            if [ "$_fb_rc" -eq 0 ]; then
                rc=0
                xmg_warn "已降级提交并自动关闭 XRAY_GEO_ENABLED=0（本次代理变更已保留）；请执行 xmg xray geo update 修复 .dat 后再开启"
                if [ "$_warp_on_before" = "1" ] && [ "$_warp_split_before" = "1" ]; then
                    xmg_warn "注意：由于 GEO 已降级关闭，WARP 部分分流 (XRAY_GEO_WARP_SPLIT=1) 已被自动切换为全局接管 (global WARP)！"
                fi
            else
                rc="$_fb_rc"
            fi
        else
            xmg_state_stage_clear
        fi
    fi

    # --file 导入含 WARP 状态且提交成功时，仅同步文件实际 stage 的键到 warp.env，避免用 state.env 旧值覆盖权威 warp.env
    if [ "$rc" -eq 0 ] && [ "$_imported_from_file" -eq 1 ] && { [ "$_file_staged_warp_en" -eq 1 ] || [ "$_file_staged_warp_stack" -eq 1 ]; }; then
        local _sync_env="${XMG_WARP_ENV_FILE:-${XMG_WARP_DIR:-${XMG_HOME:-/opt/xmg}/warp}/warp.env}"
        local -a _sync_pairs=() _sync_keys=()
        if [ "$_file_staged_warp_en" -eq 1 ]; then
            local _sync_we=""
            _sync_we="$(xmg_state_get WARP_ENABLED 0 2>/dev/null || echo 0)"
            _sync_pairs+=("WARP_ENABLED=$_sync_we")
            _sync_keys+=("WARP_ENABLED")
        fi
        if [ "$_file_staged_warp_stack" -eq 1 ]; then
            local _sync_ws=""
            _sync_ws="$(xmg_state_get WARP_STACK dual 2>/dev/null || echo dual)"
            _sync_pairs+=("WARP_STACK=$_sync_ws")
            _sync_keys+=("WARP_STACK")
        fi
        if declare -F _xmg_warp_env_set >/dev/null 2>&1; then
            if ! _xmg_warp_env_set "${_sync_pairs[@]}" >/dev/null 2>&1; then
                xmg_warn "同步 WARP 状态至 $_sync_env 失败，请检查目录权限与磁盘空间"
            fi
        else
            local _sdir="" _stmp="" _sline="" _slk="" _sk_skip=0 _sk_i="" _sout="" _sp=""
            _sdir="$(dirname "$_sync_env")"
            if ! (umask 077; mkdir -p "$_sdir") 2>/dev/null \
                || ! chmod 700 "$_sdir" 2>/dev/null; then
                xmg_warn "同步 WARP 状态失败：无法创建或设置目录权限 $_sdir"
            elif _stmp="$(umask 077; mktemp "${_sync_env}.tmp.XXXXXX" 2>/dev/null)" && [ -n "$_stmp" ]; then
                if [ -f "$_sync_env" ]; then
                    while IFS= read -r _sline || [ -n "$_sline" ]; do
                        _slk="${_sline%%=*}"
                        _sk_skip=0
                        for _sk_i in "${_sync_keys[@]}"; do
                            [ "$_slk" = "$_sk_i" ] && { _sk_skip=1; break; }
                        done
                        [ "$_sk_skip" -eq 1 ] && continue
                        [ -n "$_sline" ] && _sout="${_sout}${_sline}"$'\n'
                    done < "$_sync_env"
                fi
                for _sp in "${_sync_pairs[@]}"; do
                    _sout="${_sout}${_sp}"$'\n'
                done
                if printf '%s' "$_sout" > "$_stmp" 2>/dev/null \
                    && chmod 600 "$_stmp" 2>/dev/null \
                    && mv -f "$_stmp" "$_sync_env" 2>/dev/null; then
                    :
                else
                    rm -f "$_stmp" 2>/dev/null || true
                    xmg_warn "同步 WARP 状态至 $_sync_env 失败，请检查文件权限与磁盘空间"
                fi
            else
                xmg_warn "同步 WARP 状态失败：无法创建临时文件 ($_sync_env)"
            fi
        fi
    fi

    rm -rf "$tmpdir"
    return "$rc"
}

# ===== disable =====
# 只关掉目标方案；另一个方案与其余配置保持不变。
# 走 apply 的 --socks/--vless off，复用同一套校验与提交逻辑。
xmg_proxy_disable() {
    declare -F xmg_state_init >/dev/null 2>&1 && xmg_state_init
    case "${1:-}" in
        socks) xmg_proxy_apply --socks off ;;
        vless) xmg_proxy_apply --vless off ;;
        reality) xmg_proxy_apply --reality off ;;
        ss2022) xmg_proxy_apply --ss2022 off ;;
        *)
            xmg_error "用法: xmg_proxy_disable <socks|vless|reality|ss2022>"
            return 2
            ;;
    esac
}

# ===== REALITY 密钥 =====
# 输出 "privateKey publicKey"（一行两列），失败返回 1。
# 兼容 xray 新旧两种输出：PrivateKey/Public key 与 Private key/Password。
xmg_proxy_reality_keygen_raw() {
    local bin=""
    if declare -F xmg_xray_binary >/dev/null 2>&1; then
        bin="$(xmg_xray_binary 2>/dev/null || true)"
    fi
    [ -n "$bin" ] || bin="$(command -v xray 2>/dev/null || true)"
    [ -n "$bin" ] && [ -x "$bin" ] || return 1

    local out="" priv="" pub="" _line="" _val=""
    out="$("$bin" x25519 2>/dev/null || true)"
    [ -n "$out" ] || return 1
    while IFS= read -r _line; do
        _line="${_line%$'\r'}"
        if [ -z "$priv" ] && [[ "$_line" =~ ^[Pp]rivate[[:space:]]*[Kk]ey:[[:space:]]*(.*)$ ]]; then
            priv="${BASH_REMATCH[1]}"
        elif [ -z "$pub" ] && [[ "$_line" =~ ^[Pp]ublic[[:space:]]*[Kk]ey:[[:space:]]*(.*)$ ]]; then
            pub="${BASH_REMATCH[1]}"
        elif [ -z "$pub" ] && [[ "$_line" =~ ^Password[^:]*:[[:space:]]*(.*)$ ]]; then
            _val="${BASH_REMATCH[1]}"
        fi
    done <<< "$out"
    [ -n "$pub" ] || pub="$_val"
    [ -n "$priv" ] || return 1
    pub="$(_xmg_proxy_normalize_pbk "$pub")"
    printf '%s %s\n' "$priv" "$pub"
}

# 由私钥反推公钥（客户端链接里的 pbk）。失败时输出空串。
_xmg_proxy_reality_pubkey() {
    local pk="$1" bin=""
    [ -n "$pk" ] || return 1
    if declare -F xmg_xray_binary >/dev/null 2>&1; then
        bin="$(xmg_xray_binary 2>/dev/null || true)"
    fi
    [ -n "$bin" ] || bin="$(command -v xray 2>/dev/null || true)"
    [ -n "$bin" ] && [ -x "$bin" ] || return 1

    local out="" pub="" pk_norm="" _line="" _pwd_pub="" _tok_pub=""
    pk_norm="$(_xmg_proxy_normalize_pbk "$pk")"
    out="$("$bin" x25519 -i "$pk_norm" 2>/dev/null || true)"
    [ -n "$out" ] || return 1
    while IFS= read -r _line; do
        _line="${_line%$'\r'}"
        if [ -z "$pub" ] && [[ "$_line" =~ ^[Pp]ublic[[:space:]]*[Kk]ey:[[:space:]]*(.*)$ ]]; then
            pub="${BASH_REMATCH[1]}"
        elif [ -z "$_pwd_pub" ] && [[ "$_line" =~ ^Password[^:]*:[[:space:]]*(.*)$ ]]; then
            _pwd_pub="${BASH_REMATCH[1]}"
        fi
        # 兼容不带标签的输出：排除 Hash32 行后提取最后一个 43/44 位 base64 token
        if [[ "$_line" != Hash32:* ]]; then
            local _rest="$_line"
            while [[ "$_rest" =~ ([A-Za-z0-9_+/-]{43}=?) ]]; do
                _tok_pub="${BASH_REMATCH[1]}"
                _rest="${_rest#*"${BASH_REMATCH[1]}"}"
            done
        fi
    done <<< "$out"
    [ -n "$pub" ] || pub="$_pwd_pub"
    [ -n "$pub" ] || pub="$_tok_pub"
    [ -n "$pub" ] || return 1
    pub="$(_xmg_proxy_normalize_pbk "$pub")"
    # 推导结果等于输入私钥，说明解析到了回显行；这是错的，宁可失败也不能把私钥当公钥下发
    [ "$pub" != "$pk_norm" ] || return 1
    printf '%s' "$pub"
}

xmg_proxy_reality_keygen() {
    local kp="" priv="" pub="" sid=""
    kp="$(xmg_proxy_reality_keygen_raw 2>/dev/null || true)"
    if [ -z "$kp" ]; then
        xmg_error "未找到 xray 内核，无法生成 REALITY 密钥（先执行 xmg core install）"
        return 1
    fi
    read -r priv pub <<< "$kp"
    command -v openssl >/dev/null 2>&1 && sid="$(openssl rand -hex 8 2>/dev/null || true)"

    echo "REALITY 密钥对（privateKey 填服务端，pbk 填客户端）:"
    echo "  privateKey: $priv"
    echo "  publicKey : ${pub:-（当前内核未输出，可用 xray x25519 -i <privateKey> 反推）}"
    [ -n "$sid" ] && echo "  shortId   : $sid（1-16 位十六进制，可留空）"
    return 0
}

# ===== REALITY 分享链接 =====
# REALITY 不需要域名：节点地址是 VPS 公网 IP，伪装目标是 sni/dest。
# 私网 / 不可全局路由地址判定（域名返回 1，按"非私网"处理）
_xmg_proxy_ip_is_private() {
    local ip="${1:-}"
    case "$ip" in
        ''|*[!0-9A-Fa-f:.]*) return 1 ;;
    esac
    if [[ "$ip" == *:* ]]; then
        case "$ip" in
            ::1|::|[fF][eE]80:*|[fF][cC]*|[fF][dD]*) return 0 ;;
            *) return 1 ;;
        esac
    fi
    [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
    local a="" b=""
    IFS=. read -r a b _ <<< "$ip"
    case "$a" in
        10|127|0) return 0 ;;
        169) [ "$b" = "254" ] && return 0 ;;
        172) [ "$b" -ge 16 ] && [ "$b" -le 31 ] && return 0 ;;
        192) [ "$b" = "168" ] && return 0 ;;
        100) [ "$b" -ge 64 ] && [ "$b" -le 127 ] && return 0 ;;
    esac
    return 1
}

# 返回用于客户端链接的主机地址。
# 优先级：XMG_PUBLIC_HOST 环境变量 → state 中的 PROXY_PUBLIC_HOST → 本机全局地址 →
# Cloudflare trace 探测出口公网 IP。NAT / 容器里本机只能看到私网地址，必须探测或显式声明，
# 否则链接里会出现 10.x / 172.17.x，客户端根本连不上。
_xmg_proxy_server_host() {
    local h=""
    if [ -n "${XMG_PUBLIC_HOST:-}" ]; then
        h="$XMG_PUBLIC_HOST"
    fi
    if [ -z "$h" ] && declare -F xmg_state_get >/dev/null 2>&1; then
        h="$(xmg_state_get PROXY_PUBLIC_HOST "")"
    fi
    h="${h#[}"
    h="${h%]}"
    if [ -n "$h" ]; then
        printf '%s' "$h"
        return 0
    fi

    local cand="" c=""
    if command -v ip >/dev/null 2>&1; then
        cand="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") {print $(i + 1); exit}}' || true)"
    fi
    if [ -z "$cand" ]; then
        # BusyBox hostname 没有 -I
        cand="$(hostname -I 2>/dev/null || true)"
    fi
    if [ -z "$cand" ] && command -v ip >/dev/null 2>&1; then
        cand="$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 || true)"
    fi
    if [ -z "$cand" ] && command -v ip >/dev/null 2>&1; then
        cand="$(ip -6 route get 2606:4700:4700::1111 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") {print $(i + 1); exit}}' || true)"
    fi
    if [ -z "$cand" ] && command -v ip >/dev/null 2>&1; then
        cand="$(ip -6 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 || true)"
    fi

    for c in $cand; do
        c="${c%%/*}"
        if ! _xmg_proxy_ip_is_private "$c"; then
            h="$c"
            break
        fi
    done
    if [ -n "$h" ]; then
        printf '%s' "$h"
        return 0
    fi

    # 本机只有私网地址：探测出口公网 IP（NAT/OVZ 场景）
    if command -v curl >/dev/null 2>&1; then
        local trace="" _line=""
        trace="$(curl -4 -sS --connect-timeout 3 --max-time 4 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
        while IFS= read -r _line; do
            case "$_line" in
                ip=*) h="${_line#ip=}"; h="${h%$'\r'}"; break ;;
            esac
        done <<< "$trace"
        if _xmg_proxy_ip_is_private "$h"; then
            h=""
        fi
        if [ -z "$h" ] && [ "${XMG_NET_IPV6:-0}" = "1" ]; then
            trace="$(curl -6 -sS --connect-timeout 3 --max-time 4 https://www.cloudflare.com/cdn-cgi/trace 2>/dev/null || true)"
            while IFS= read -r _line; do
                case "$_line" in
                    ip=*) h="${_line#ip=}"; h="${h%$'\r'}"; break ;;
                esac
            done <<< "$trace"
            if _xmg_proxy_ip_is_private "$h"; then
                h=""
            fi
        fi
    fi

    [ -n "$h" ] || return 1
    printf '%s' "$h"
}

# NAT 端口映射机型：外部公网端口无法从本机可靠探测，只接受显式声明。
# 已声明则客户端链接用外部端口；未声明且识别为 NAT 机型时给出明确提示。
_xmg_proxy_client_port() {
    local listen_port="$1" specific_key="${2:-}" ext="" specific=""
    # 方案级映射优先（VLESS 443 与 REALITY 8443 在 NAT 上通常映射到不同公网端口），
    # 未声明时回落到全局 PROXY_EXTERNAL_PORT，兼容单入站旧配置。
    if [ -n "$specific_key" ]; then
        specific="$specific_key"
        ext="$(xmg_state_get "$specific_key" "" 2>/dev/null || true)"
        case "$ext" in
            ''|*[!0-9]*) ext="" ;;
            *)
                if [ "$ext" -lt 1 ] || [ "$ext" -gt 65535 ]; then
                    ext=""
                fi
                ;;
        esac
    fi
    if [ -z "$ext" ]; then
        ext="$(xmg_state_get PROXY_EXTERNAL_PORT "" 2>/dev/null || true)"
        case "$ext" in
            ''|*[!0-9]*) ext="" ;;
            *)
                if [ "$ext" -lt 1 ] || [ "$ext" -gt 65535 ]; then
                    ext=""
                fi
                ;;
        esac
    fi
    if [ -n "$ext" ]; then
        printf '%s' "$ext"
        return 0
    fi
    if [ -z "${XMG_NET_NAT:-}" ] && declare -F xmg_detect_network >/dev/null 2>&1; then
        xmg_detect_network >/dev/null 2>&1 || true
    fi
    if [ "${XMG_NET_NAT:-0}" = "1" ]; then
        xmg_warn "NAT 端口映射机型未声明外部端口，客户端链接暂用内部监听端口 ${listen_port}"
        case "$specific" in
            PROXY_VLESS_EXTERNAL_PORT)   xmg_warn "请执行: xmg proxy apply --vless-external-port <公网端口>" ;;
            PROXY_REALITY_EXTERNAL_PORT) xmg_warn "请执行: xmg proxy apply --reality-external-port <公网端口>" ;;
            *)                           xmg_warn "请执行: xmg proxy apply --external-port <映射后的公网端口>" ;;
        esac
    fi
    printf '%s' "$listen_port"
}

# ===== 分享链接取值编码 =====
# VLESS URI 的 query 值必须按 RFC 3986 百分号编码。
# 过去只把 "/" 替换成 %2F：path 里出现 ? & # 空格 或非 ASCII 时链接会被截断/串参数，
# 客户端解析出的 path 与 SNI 对不上，表现为「节点导入成功但连不上」。
_xmg_urlencode() {
    local s="${1-}" out="" c=""
    local i=0
    # 必须是字节语义：UTF-8 多字节字符逐字符替换会得到错误编码
    local LC_ALL=C

    for ((i = 0; i < ${#s}; i++)); do
        c="${s:i:1}"
        case "$c" in
            # ":" / "@" 属于 RFC 3986 query 的 pchar，保留原样：
            # IPv6 字面量 SNI 若被编码成 %3A，部分客户端会解析失败。
            [A-Za-z0-9.~_:@-]) out="$out$c" ;;
            *)
                printf -v c '%%%02X' "'$c"
                out="$out$c"
                ;;
        esac
    done
    printf '%s' "$out"
}

# X25519 公钥统一成 URL-safe 形式（43 字符、无 padding），避免 + / 在 query 里被误解析
_xmg_proxy_normalize_pbk() {
    local k="${1-}"
    k="${k//+/-}"
    k="${k//\//_}"
    k="${k%%=*}"
    printf '%s' "$k"
}

# 自签证书判定：0=自签，1=CA 签发，2=无法判定。
# 只有自签才在直连链接里附带 allowInsecure=1，ACME/CA 证书带这个参数
# 等于让客户端放弃校验，属于无谓的安全降级；无法判定时按自签处理（保连通）。
_xmg_proxy_cert_self_signed() {
    local f="${1:-}" subj="" iss=""
    if [ -z "$f" ] || [ ! -r "$f" ]; then
        return 2
    fi
    command -v openssl >/dev/null 2>&1 || return 2
    subj="$(openssl x509 -in "$f" -noout -subject 2>/dev/null || true)"
    iss="$(openssl x509 -in "$f" -noout -issuer 2>/dev/null || true)"
    if [ -z "$subj" ] || [ -z "$iss" ]; then
        return 2
    fi
    if [ "$subj" = "$iss" ]; then
        return 0
    fi
    return 1
}

# 从运行中的 config.json 读取 REALITY 实际生效值。
# 链接必须匹配“服务端正在跑的配置”，state 只是期望值；两者不一致时以配置为准并告警。
_xmg_proxy_runtime_reality_pk() {
    local cfg="${1:-}"
    [ -n "$cfg" ] && [ -r "$cfg" ] || return 1
    if command -v jq >/dev/null 2>&1; then
        jq -r '[.inbounds[]? | select(.streamSettings.security == "reality") | .streamSettings.realitySettings.privateKey] | map(select(. != null and . != "")) | first // empty' "$cfg" 2>/dev/null && return 0
    fi
    grep -o '"privateKey"[[:space:]]*:[[:space:]]*"[^"]*"' "$cfg" 2>/dev/null | head -n 1 | cut -d'"' -f4
}

_xmg_proxy_runtime_reality_sids() {
    local cfg="${1:-}"
    [ -n "$cfg" ] && [ -r "$cfg" ] || return 1
    command -v jq >/dev/null 2>&1 || return 1
    jq -r '.inbounds[]? | select(.streamSettings.security == "reality") | .streamSettings.realitySettings.shortIds[]?' "$cfg" 2>/dev/null
}

xmg_proxy_reality_link() {
    declare -F xmg_state_init >/dev/null 2>&1 && xmg_state_init

    # 客户端链接只在服务端确实启用时才有意义，避免给出连不上的节点
    if [ "$(xmg_state_get PROXY_REALITY_ENABLED 0)" != "1" ]; then
        xmg_error "REALITY 未启用，没有可用的客户端链接"
        return 1
    fi

    local uuid="" port="" sni="" pk="" sid="" pub="" host=""
    uuid="$(xmg_state_get PROXY_REALITY_UUID "")"
    port="$(_xmg_proxy_client_port "$(xmg_state_get PROXY_REALITY_PORT 8443)" PROXY_REALITY_EXTERNAL_PORT)"
    sni="$(xmg_state_get PROXY_REALITY_SNI "mirrors.ocf.berkeley.edu")"
    # serverNames 允许逗号分隔多值（服务端口径），客户端只能选一个 SNI
    sni="${sni%%,*}"
    sni="${sni#"${sni%%[![:space:]]*}"}"
    sni="${sni%"${sni##*[![:space:]]}"}"
    pk="$(xmg_state_get PROXY_REALITY_PRIVATE_KEY "")"
    sid="$(xmg_state_get PROXY_REALITY_SHORT_ID "")"
    if [ -z "$uuid" ]; then
        xmg_error "REALITY 已启用但缺少 UUID，先执行 xmg proxy apply --reality on 补全"
        return 1
    fi

    # 链接必须匹配“正在运行的 config.json”：state 可能改了但没 apply/重启
    local cfg_pk="" cfg_sids="" sid_new="" pk_changed=0
    cfg_pk="$(_xmg_proxy_runtime_reality_pk "${XMG_XRAY_CONFIG:-}" 2>/dev/null || true)"
    if [ -n "$cfg_pk" ] && [ "$cfg_pk" != "$pk" ]; then
        xmg_warn "运行配置的 privateKey 与 state 不一致，链接按运行配置生成（请重新 apply 同步 state）"
        pk="$cfg_pk"
        pk_changed=1
    fi
    cfg_sids="$(_xmg_proxy_runtime_reality_sids "${XMG_XRAY_CONFIG:-}" 2>/dev/null || true)"
    if [ -n "$cfg_sids" ]; then
        local _sid_found=0 _s_line=""
        sid_new=""
        while IFS= read -r _s_line; do
            _s_line="${_s_line%$'\r'}"
            [ -n "$_s_line" ] && [ -z "$sid_new" ] && sid_new="$_s_line"
            if [ "$_s_line" = "$sid" ]; then
                _sid_found=1
                break
            fi
        done <<< "$cfg_sids"
        if [ "$_sid_found" -eq 0 ]; then
            if [ -n "$sid" ]; then
                xmg_warn "运行配置的 shortIds 不包含 state 的 shortId，已改用运行配置中的值"
            elif [ -n "$sid_new" ]; then
                xmg_warn "state 未设置 shortId，已改用运行配置中的值"
            fi
            sid="$sid_new"
        fi
    fi

    # 公钥优先取 state（apply 时已随密钥对落盘），旧数据再从私钥反推一次。
    # 两边都有时必须校验是否成对：pbk 与服务端 privateKey 不匹配 = 客户端收到真实证书。
    pub="$(xmg_state_get PROXY_REALITY_PUBLIC_KEY "")"
    local derived_pub="" pub_verified=0
    derived_pub="$(_xmg_proxy_reality_pubkey "$pk" 2>/dev/null || true)"
    if [ -n "$pub" ]; then
        pub="$(_xmg_proxy_normalize_pbk "$pub")"
        if [ -n "$derived_pub" ]; then
            if [ "$pub" != "$derived_pub" ]; then
                xmg_warn "state 中的 pbk 与 privateKey 不匹配，已按私钥重新推导"
                xmg_warn "请执行 xmg proxy apply --reality on 重新落盘，并用新链接重新导入客户端"
                pub="$derived_pub"
            else
                pub_verified=1
            fi
        fi
    else
        pub="$derived_pub"
    fi
    if [ -z "$pub" ]; then
        xmg_error "缺少 REALITY 公钥 (pbk)，无法生成可用链接"
        xmg_warn "执行 xmg proxy apply --reality on 让 XMG 自动补全，或用 xmg proxy keygen 生成后导入"
        return 1
    fi
    # 运行配置的私钥与 state 不同、又推导不出它的公钥：宁可不给链接，也不能给错 pbk
    if [ "$pk_changed" = "1" ] && [ -z "$derived_pub" ]; then
        xmg_error "运行配置的 privateKey 与 state 不一致，且无法推导对应公钥"
        xmg_warn "请执行 xmg proxy apply --reality on 重新同步，或确认 xray 内核可用"
        return 1
    fi
    pub="$(_xmg_proxy_normalize_pbk "$pub")"
    host="$(_xmg_proxy_server_host)"
    if [ -z "$host" ] || [ "$host" = "<SERVER_IP>" ]; then
        xmg_error "无法确定本机公网地址，REALITY 链接不可用"
        xmg_warn "请设置环境变量 XMG_PUBLIC_HOST=<公网 IP> 后重试（NAT 机型填映射后的公网地址）"
        return 1
    fi
    if [[ "$host" =~ : ]] && [[ ! "$host" =~ ^\[.*\]$ ]]; then
        host="[${host}]"
    fi

    # 结构遵循 vless://<uuid>@<host>:<port>?<query>#<remark>
    # spx 是 REALITY 的 spiderX，官方示例显式给出；缺省时部分客户端会留空导致回落异常。
    local q_uuid="" q_sni="" q_pbk="" q_sid=""
    q_uuid="$(_xmg_urlencode "$uuid")"
    q_sni="$(_xmg_urlencode "$sni")"
    q_pbk="$(_xmg_urlencode "$pub")"
    q_sid="$(_xmg_urlencode "$sid")"

    # shortId 未启用时不发空 sid 参数，避免部分客户端把它当成非法值
    local sid_q=""
    if [ -n "$q_sid" ]; then
        sid_q="&sid=${q_sid}"
    fi

    local link="vless://${q_uuid}@${host}:${port}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${q_sni}&fp=chrome&pbk=${q_pbk}${sid_q}&spx=%2F&type=tcp&headerType=none#XMG-VLESS-REALITY"

    echo "==================== REALITY 节点链接 ===================="
    echo "服务端 privateKey: 不写入链接（REALITY 的安全要求，客户端只需要公钥）"
    echo "客户端 pbk(公钥): $pub"
    if [ "$pub_verified" = "1" ]; then
        echo "公钥校验: 与 privateKey 匹配"
    fi
    if [ -n "$sid" ]; then
        echo "客户端 sid(shortId): $sid"
    else
        echo "客户端 sid(shortId): 未启用（服务端 shortIds 含空串）"
    fi
    printf '%s\n' "$link"
    echo "=========================================================="
    return 0
}

# ===== 客户端节点分享链接生成器 =====
xmg_proxy_ss2022_link() {
    declare -F xmg_state_init >/dev/null 2>&1 && xmg_state_init
    [ "$(xmg_state_get PROXY_SS2022_ENABLED 0)" = "1" ] || {
        xmg_error "SS 2022 未启用"
        return 1
    }
    local method password host port encoded
    method="$(xmg_state_get PROXY_SS2022_METHOD 2022-blake3-aes-128-gcm)"
    password="$(xmg_state_get PROXY_SS2022_PASSWORD "")"
    host="$(_xmg_proxy_server_host 2>/dev/null || true)"
    port="$(_xmg_proxy_client_port "$(xmg_state_get PROXY_SS2022_PORT 8388)" PROXY_SS2022_EXTERNAL_PORT)"
    if [ -z "$password" ]; then
        xmg_error "SS 2022 密钥为空，无法生成客户端链接"
        return 1
    fi
    if [ -z "$host" ]; then
        xmg_error "无法确定本机公网地址，SS 2022 链接不可用"
        xmg_warn "请设置 XMG_PUBLIC_HOST=<公网 IP/域名> 后重试"
        return 1
    fi
    encoded="$(printf '%s' "$method:$password" | base64 2>/dev/null | tr -d '\r\n' | tr '+/' '-_' | tr -d '=')"
    [ -n "$encoded" ] || return 1
    case "$host" in *:*) host="[$host]" ;; esac
    printf '==================== Shadowsocks 2022 客户端链接 ====================\n'
    printf 'ss://%s@%s:%s#XMG-SS2022\n' "$encoded" "$host" "$port"
}

xmg_proxy_vless_link() {
    declare -F xmg_state_init >/dev/null 2>&1 && xmg_state_init
    if [ "$(xmg_state_get PROXY_VLESS_ENABLED 0)" != "1" ]; then
        xmg_error "VLESS 未启用，没有可用的客户端链接"
        return 1
    fi
    local uuid domain path mode port encryption
    uuid="$(xmg_state_get PROXY_VLESS_UUID)"
    encryption="$(xmg_state_get PROXY_VLESS_ENCRYPTION "")"
    domain="$(xmg_state_get PROXY_VLESS_DOMAIN)"
    path="$(xmg_state_get PROXY_VLESS_PATH "/")"
    mode="$(xmg_state_get PROXY_VLESS_MODE "auto")"
    port="$(_xmg_proxy_client_port "$(xmg_state_get PROXY_VLESS_PORT "443")" PROXY_VLESS_EXTERNAL_PORT)"

    if [ -z "$uuid" ] || [ -z "$domain" ] || [ -z "$encryption" ]; then
        return 1
    fi

    local q_uuid="" q_domain="" q_path="" q_encryption=""
    q_encryption="$(_xmg_urlencode "$encryption")"
    q_uuid="$(_xmg_urlencode "$uuid")"
    q_domain="$(_xmg_urlencode "$domain")"
    q_path="$(_xmg_urlencode "$path")"

    # 1. CDN 代理模式（客户端连接 443，走 Cloudflare CDN 隐藏真实 IP）
    # 注意：XHTTP 是 TCP/TLS 传输，没有 QUIC/HTTP3 分支，ALPN 只能是 h2 / http1.1。
    # 早期写的 alpn=h3 属于无效声明，严格客户端会握手失败。
    local cdn_link="vless://${q_uuid}@${q_domain}:443?encryption=${q_encryption}&flow=xtls-rprx-vision&security=tls&sni=${q_domain}&fp=chrome&alpn=h2%2Chttp%2F1.1&type=xhttp&host=${q_domain}&path=${q_path}&mode=${mode}#XMG-VLESS-CDN"

    # 2. 直连模式（直连当前主机端口；仅自签证书才附带 allowInsecure=1）
    local direct_host="$domain"
    if [[ "$direct_host" =~ : ]] && [[ ! "$direct_host" =~ ^\[.*\]$ ]]; then
        direct_host="[${direct_host}]"
    fi
    local insecure=""
    if [ "$(xmg_state_get PROXY_VLESS_CERT_SOURCE "user")" = "user" ]; then
        local cert_rc=2
        if _xmg_proxy_cert_self_signed "$(xmg_state_get PROXY_VLESS_CERT_FILE "")"; then
            cert_rc=0
        else
            cert_rc=$?
        fi
        # 0=自签 / 2=无法判定（没有 openssl 或路径不可读）→ 保守附带
        if [ "$cert_rc" -eq 0 ] || [ "$cert_rc" -eq 2 ]; then
            insecure="&allowInsecure=1"
        fi
    fi
    local direct_link="vless://${q_uuid}@${direct_host}:${port}?encryption=${q_encryption}&flow=xtls-rprx-vision&security=tls&sni=${q_domain}&fp=chrome&alpn=h2%2Chttp%2F1.1&type=xhttp&host=${q_domain}&path=${q_path}&mode=${mode}${insecure}#XMG-VLESS-Direct"

    echo "==================== 客户端节点分享链接 ===================="
    echo "[方案 A：Cloudflare CDN 代理模式] (推荐，走 443 端口):"
    printf '%s\n' "$cdn_link"
    echo
    printf '[方案 B：源站直连模式] (直连端口 %s；证书校验策略随证书来源自动适配):\n' "$port"
    printf '%s\n' "$direct_link"
    echo "============================================================"
    return 0
}

# ===== status =====
# 内核版本回显兜底：CLI 子命令按需加载，core.sh 可能未加载。
_xmg_proxy_kernel_version() {
    local v=""
    if declare -F xmg_core_version >/dev/null 2>&1; then
        v="$(xmg_core_version 2>/dev/null)" || true
    fi
    if [ -n "$v" ]; then
        printf '%s' "$v"
    else
        printf '(未安装)'
    fi
}

_xmg_proxy_json_int() {
    local val="${1:-}"
    case "$val" in
        ''|*[!0-9]*) printf '0'; return 0 ;;
    esac
    while [ "${#val}" -gt 1 ] && [ "${val#0}" != "$val" ]; do
        val="${val#0}"
    done
    printf '%s' "$val"
}

xmg_proxy_status() {
    declare -F xmg_state_init >/dev/null 2>&1 && xmg_state_init
    local json=0
    [ "${1:-}" = "--json" ] && json=1

    local socks_on vless_on socks_port vless_port vless_domain vless_path vless_mode
    socks_on="$(xmg_state_get PROXY_SOCKS_ENABLED)"
    vless_on="$(xmg_state_get PROXY_VLESS_ENABLED)"
    socks_port="$(xmg_state_get PROXY_SOCKS_PORT)"
    vless_port="$(xmg_state_get PROXY_VLESS_PORT)"
    vless_domain="$(xmg_state_get PROXY_VLESS_DOMAIN)"
    vless_path="$(xmg_state_get PROXY_VLESS_PATH)"
    vless_mode="$(xmg_state_get PROXY_VLESS_MODE)"

    # JSON 分支：绝不输出任何密码/私钥字段
    if [ "$json" -eq 1 ]; then
        local json_socks_on json_vless_on json_socks_port json_vless_port json_bufsz
        local reality_on reality_port reality_sni ext_port ext_json="null"
        local vless_ext_json="null" reality_ext_json="null" tmp_ext=""
        json_socks_on="$(_xmg_proxy_json_int "$socks_on")"
        json_vless_on="$(_xmg_proxy_json_int "$vless_on")"
        json_socks_port="$(_xmg_proxy_json_int "$socks_port")"
        json_vless_port="$(_xmg_proxy_json_int "$vless_port")"
        json_bufsz="$(_xmg_proxy_json_int "$(xmg_state_get XMG_BUFFER_SIZE)")"
        reality_on="$(xmg_state_get PROXY_REALITY_ENABLED 0)"
        reality_port="$(xmg_state_get PROXY_REALITY_PORT 8443)"
        reality_sni="$(xmg_state_get PROXY_REALITY_SNI "mirrors.ocf.berkeley.edu")"
        # state.env 可能被手工改坏：非 0/1 或非数字一律归一，避免输出非法 JSON
        [ "$reality_on" = "1" ] || reality_on=0
        case "$reality_port" in
            ''|*[!0-9]*) reality_port=8443 ;;
            *) reality_port="$(_xmg_proxy_json_int "$reality_port")" ;;
        esac
        ext_port="$(xmg_state_get PROXY_EXTERNAL_PORT "")"
        tmp_ext="$(xmg_state_get PROXY_VLESS_EXTERNAL_PORT "")"
        case "$tmp_ext" in ''|*[!0-9]*) ;; *) vless_ext_json="$(_xmg_proxy_json_int "$tmp_ext")" ;; esac
        tmp_ext="$(xmg_state_get PROXY_REALITY_EXTERNAL_PORT "")"
        case "$tmp_ext" in ''|*[!0-9]*) ;; *) reality_ext_json="$(_xmg_proxy_json_int "$tmp_ext")" ;; esac
        case "$ext_port" in
            ''|*[!0-9]*) ;;
            *) ext_json="$(_xmg_proxy_json_int "$ext_port")" ;;
        esac

        printf '{\n'
        printf '  "socks_enabled": %s,\n' "$json_socks_on"
        printf '  "socks_listen": "%s",\n' "$(xmg_json_escape "$(xmg_state_get PROXY_SOCKS_LISTEN)")"
        printf '  "socks_port": %s,\n' "$json_socks_port"
        printf '  "socks_user": "%s",\n' "$(xmg_json_escape "$(xmg_state_get PROXY_SOCKS_USER)")"
        printf '  "vless_enabled": %s,\n' "$json_vless_on"
        printf '  "vless_listen": "%s",\n' "$(xmg_json_escape "$(xmg_state_get PROXY_VLESS_LISTEN)")"
        printf '  "vless_port": %s,\n' "$json_vless_port"
        printf '  "vless_domain": "%s",\n' "$(xmg_json_escape "$vless_domain")"
        printf '  "vless_path": "%s",\n' "$(xmg_json_escape "$vless_path")"
        printf '  "vless_mode": "%s",\n' "$(xmg_json_escape "$vless_mode")"
        local ss_enabled ss_port ss_external
        ss_enabled="$(xmg_state_get PROXY_SS2022_ENABLED 0)"
        ss_port="$(xmg_state_get PROXY_SS2022_PORT 8388)"
        ss_external="$(xmg_state_get PROXY_SS2022_EXTERNAL_PORT "")"
        [ "$ss_enabled" = "1" ] || ss_enabled=0
        case "$ss_port" in ''|*[!0-9]*) ss_port=8388 ;; *) ss_port="$(_xmg_proxy_json_int "$ss_port")" ;; esac
        case "$ss_external" in ''|*[!0-9]*) ss_external=null ;; *) ss_external="$(_xmg_proxy_json_int "$ss_external")" ;; esac
        printf '  "ss2022_enabled": %s,\n' "$ss_enabled"
        printf '  "ss2022_port": %s,\n' "$ss_port"
        printf '  "ss2022_external_port": %s,\n' "$ss_external"
        printf '  "reality_enabled": %s,\n' "$reality_on"
        printf '  "reality_port": %s,\n' "$reality_port"
        printf '  "reality_sni": "%s",\n' "$(xmg_json_escape "$reality_sni")"
        printf '  "external_port": %s,\n' "$ext_json"
        printf '  "vless_external_port": %s,\n' "$vless_ext_json"
        printf '  "reality_external_port": %s,\n' "$reality_ext_json"
        printf '  "public_host": "%s",\n' "$(xmg_json_escape "$(xmg_state_get PROXY_PUBLIC_HOST "")")"
        printf '  "buffer_size": %s,\n' "$json_bufsz"
        printf '  "kernel_channel": "%s"\n' "$(xmg_json_escape "$(xmg_state_get XRAY_CHANNEL)")"
        printf '}\n'
        return 0
    fi

    echo "========== 代理方案状态 =========="
    echo
    echo "[SOCKS5]"
    if [ "$socks_on" = "1" ]; then
        echo "  状态: 启用"
        echo "  监听: $(xmg_state_get PROXY_SOCKS_LISTEN):$socks_port"
        echo "  用户: $(xmg_state_get PROXY_SOCKS_USER)"
        echo "  UDP : $(xmg_state_get PROXY_SOCKS_UDP)"
    else
        echo "  状态: 未启用"
    fi
    echo
    echo "[VLESS + XHTTP + TLS]"
    if [ "$vless_on" = "1" ]; then
        echo "  状态: 启用"
        echo "  监听: $(xmg_state_get PROXY_VLESS_LISTEN):$vless_port"
        local vless_ext=""
        vless_ext="$(xmg_state_get PROXY_VLESS_EXTERNAL_PORT "")"
        if [ -n "$vless_ext" ]; then
            echo "  外部: $vless_ext (NAT 映射)"
        fi
        echo "  域名: $vless_domain"
        echo "  path: $vless_path"
        echo "  mode: $vless_mode"
        echo "  证书: $(xmg_state_get PROXY_VLESS_CERT_SOURCE)"
        echo
        xmg_proxy_vless_link 2>/dev/null || true
    else
        echo "  状态: 未启用"
    fi
    echo
    echo "[Shadowsocks 2022]"
    local ss_on ss_listen ss_port
    ss_on="$(xmg_state_get PROXY_SS2022_ENABLED 0)"
    ss_listen="$(xmg_state_get PROXY_SS2022_LISTEN "0.0.0.0")"
    ss_port="$(xmg_state_get PROXY_SS2022_PORT 8388)"
    if [ "$ss_on" = "1" ]; then
        printf '  状态: 已启用\n  监听: %s:%s\n  加密: %s\n' "$ss_listen" "$ss_port" "$(xmg_state_get PROXY_SS2022_METHOD 2022-blake3-aes-128-gcm)"
        echo '  密钥: ****（通过 xmg proxy link ss2022 查看客户端链接）'
    else
        echo '  状态: 未配置'
    fi
    echo
    echo "[VLESS + RAW + REALITY]"
    local reality_on="0"
    reality_on="$(xmg_state_get PROXY_REALITY_ENABLED 0)"
    if [ "$reality_on" = "1" ]; then
        echo "  状态: 启用（无证书，伪装目标 $(xmg_state_get PROXY_REALITY_DEST "mirrors.ocf.berkeley.edu:443")）"
        echo "  监听: $(xmg_state_get PROXY_REALITY_LISTEN):$(xmg_state_get PROXY_REALITY_PORT 8443)"
        local reality_ext=""
        reality_ext="$(xmg_state_get PROXY_REALITY_EXTERNAL_PORT "")"
        if [ -n "$reality_ext" ]; then
            echo "  外部: $reality_ext (NAT 映射)"
        fi
        echo "  SNI : $(xmg_state_get PROXY_REALITY_SNI "mirrors.ocf.berkeley.edu")"
        echo "  传输: raw (flow: xtls-rprx-vision)"
        echo
        if ! xmg_proxy_reality_link 2>/dev/null; then
            xmg_warn "REALITY 链接不可用：缺少公钥 (pbk)，执行 xmg proxy apply --reality on 自动补全"
        fi
    else
        echo "  状态: 未启用"
    fi
    echo
    echo "[内核]"
    echo "  通道: $(xmg_state_get XRAY_CHANNEL)"
    echo "  版本: $(_xmg_proxy_kernel_version)"
    echo
    echo "[DNS]"
    if [ -z "${XMG_NET_STACK:-}" ] && { [ -z "${XMG_NET_IPV4:-}" ] || [ -z "${XMG_NET_IPV6:-}" ]; }; then
        if declare -F xmg_detect_network >/dev/null 2>&1; then
            xmg_detect_network >/dev/null 2>&1 || true
        fi
    fi
    local _dns_v6_only=0 _dns_v4_only=0
    if [ "${XMG_MOCK_WARP_STACK:-${XMG_NET_STACK:-}}" = "ipv6_only" ] \
        || { [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; }; then
        _dns_v6_only=1
    elif [ "${XMG_MOCK_WARP_STACK:-${XMG_NET_STACK:-}}" = "ipv4_only" ] \
        || { [ "${XMG_NET_IPV4:-}" = "1" ] && [ "${XMG_NET_IPV6:-}" = "0" ]; }; then
        _dns_v4_only=1
    fi
    if [ "$_dns_v6_only" -eq 1 ]; then
        echo "  上游: https+local://[2606:4700:4700::1111]/dns-query, https+local://[2001:4860:4860::8888]/dns-query"
        if [ "$(xmg_state_get WARP_ENABLED 0)" = "1" ] \
            && [ "$(xmg_state_get WARP_STACK dual)" != "ipv6" ] \
            && [ -n "$(xmg_state_get WARP_IPV4 "172.16.0.2")" ]; then
            echo "  策略: UseIP (WARP 接管 IPv4)"
        else
            echo "  策略: UseIPv6"
        fi
    elif [ "$_dns_v4_only" -eq 1 ]; then
        echo "  上游: https+local://1.1.1.1/dns-query, https+local://8.8.8.8/dns-query"
        if [ "$(xmg_state_get WARP_ENABLED 0)" = "1" ] \
            && [ "$(xmg_state_get WARP_STACK dual)" != "ipv4" ] \
            && [ -n "$(xmg_state_get WARP_IPV6 "")" ]; then
            echo "  策略: UseIP (WARP 接管 IPv6)"
        else
            echo "  策略: UseIPv4"
        fi
    else
        echo "  上游: https+local://1.1.1.1/dns-query, https+local://8.8.8.8/dns-query"
        echo "  策略: UseIP"
    fi
    echo
    echo "配置路径: ${XMG_XRAY_CONFIG:-}"
    return 0
}

# ===== export =====
# 输出全部 KEY=VALUE（含密码明文）。仅供重定向到文件使用；
# 调用方绝不可把它直接打到终端或写进日志。
xmg_proxy_export() {
    declare -F xmg_state_init >/dev/null 2>&1 && xmg_state_init
    xmg_state_all
}

# ===== acme.sh 证书申请（低配约束：仅手动触发，绝不在 apply 流程中自动执行）=====
# 文档依据 config/transports/tls.md:
#   "如果已经拥有一个域名, 可以使用工具便捷的获取免费第三方证书,如 acme.sh"
#
# 安装目录自包含：acme.sh 装到 $XMG_HOME/acme.sh，证书产物落到
# $XMG_HOME/etc/xray/certs/，全部在 XMG_HOME 单一目录树内。
xmg_proxy_acme_install() {
    [ -x "$XMG_ACME_DIR/acme.sh" ] && return 0
    (umask 077; mkdir -p "$XMG_ACME_DIR") && chmod 700 "$XMG_ACME_DIR" || return 4
    local tmp="" url="https://raw.githubusercontent.com/acmesh-official/acme.sh/master/acme.sh"
    tmp="$(umask 077; mktemp "$XMG_ACME_DIR/.download.XXXXXX")" || return 4
    local ok=0
    if command -v curl >/dev/null 2>&1; then
        if curl -fsSL --connect-timeout 8 --max-time 25 "$url" -o "$tmp"; then ok=1; fi
    elif command -v wget >/dev/null 2>&1; then
        if wget -q -T 8 -O "$tmp" "$url"; then ok=1; fi
    fi
    if [ "$ok" != 1 ] || [ ! -s "$tmp" ] || ! bash -n "$tmp" || ! chmod 700 "$tmp" || ! mv -f "$tmp" "$XMG_ACME_DIR/acme.sh"; then
        rm -f "$tmp"
        xmg_error "官方下载 acme.sh 失败，请检查网络后重试"
        return 4
    fi
}

# 证书与私钥在各自目录暂存；任一替换失败即恢复之前的文件。
_xmg_proxy_publish_cert_pair() (
    umask 077
    local src_cert="$1" src_key="$2" cert="$3" key="$4" ct="" kt="" backup="" cert_old=0 key_old=0
    [ "$cert" != "$key" ] || return 4
    mkdir -p "$(dirname "$cert")" "$(dirname "$key")" || return 4
    ct="$(mktemp "${cert}.tmp.XXXXXX")" || return 4
    kt="$(mktemp "${key}.tmp.XXXXXX")" || { rm -f "$ct"; return 4; }
    backup="$(mktemp -d)" || { rm -f "$ct" "$kt"; return 4; }
    trap 'rm -f "$ct" "$kt"; rm -rf "$backup"' EXIT
    if [ -e "$cert" ]; then cp -p "$cert" "$backup/cert" || return 4; cert_old=1; fi
    if [ -e "$key" ]; then cp -p "$key" "$backup/key" || return 4; key_old=1; fi
    cat "$src_cert" > "$ct" && cat "$src_key" > "$kt" && chmod 600 "$ct" "$kt" || return 4
    if mv -f "$kt" "$key" && mv -f "$ct" "$cert"; then return 0; fi
    if [ "$key_old" = 1 ]; then cp -p "$backup/key" "$key"; else rm -f "$key"; fi
    if [ "$cert_old" = 1 ]; then cp -p "$backup/cert" "$cert"; else rm -f "$cert"; fi
    return 4
)

_xmg_proxy_http80_busy() {
    local file="" sl="" local_addr="" peer="" state="" rest=""
    for file in "${XMG_PROC_ROOT:-/proc}/net/tcp" "${XMG_PROC_ROOT:-/proc}/net/tcp6"; do
        [ -r "$file" ] || continue
        while read -r sl local_addr peer state rest; do
            if [[ "${local_addr^^}" == *:0050 ]] && [ "${state^^}" = 0A ]; then return 0; fi
        done < "$file"
    done
    return 1
}

_xmg_proxy_cert_ready() {
    xmg_state_stage PROXY_VLESS_CERT_SOURCE user &&
        xmg_state_stage PROXY_VLESS_CERT_FILE "$1" &&
        xmg_state_stage PROXY_VLESS_KEY_FILE "$2" || return 4
    if [ "${XMG_PROXY_TXN:-0}" != 1 ]; then
        xmg_state_commit_draft || return 4
        if { [ "${XMG_TEST_MODE:-0}" != 1 ] || [ "${XMG_ACME_AUTO_APPLY:-0}" = 1 ]; } && [ "$(xmg_state_get PROXY_VLESS_ENABLED 0)" = 1 ]; then
            xmg_proxy_apply || return 4
        fi
    fi
    xmg_info "证书已就绪: $1"
}

xmg_proxy_acme_issue() {
    local domain="${1:-}" tmpdir="" rc=0
    if [[ ! "$domain" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
        xmg_error "域名不能为空且必须是合法 DNS 名称"
        return 2
    fi
    (umask 077; mkdir -p "$XMG_ACME_DIR/config" "$XMG_ACME_DIR/certs") &&
        chmod 700 "$XMG_ACME_DIR" "$XMG_ACME_DIR/config" "$XMG_ACME_DIR/certs" || return 4
    tmpdir="$(umask 077; mktemp -d "$XMG_ACME_DIR/.issue.XXXXXX")" || return 4
    if [ "${XMG_TEST_MODE:-0}" = 1 ] && [ -n "${XMG_ACME_TESTCMD:-}" ]; then
        local -a acme_test=()
        read -r -a acme_test <<< "$XMG_ACME_TESTCMD"
        if "${acme_test[@]}" >/dev/null 2>&1; then
            (umask 077; printf 'stub\n' > "$tmpdir/cert"; printf 'stub\n' > "$tmpdir/key") || rc=4
        else rc=4; fi
    else
        if _xmg_proxy_http80_busy; then
            xmg_error "HTTP-01 签发需要空闲的 TCP 80 端口"
            rm -rf "$tmpdir"
            return 4
        fi
        if ! xmg_proxy_acme_install; then rm -rf "$tmpdir"; return 4; fi
        local -a home_args=(--home "$XMG_ACME_DIR" --config-home "$XMG_ACME_DIR/config" --cert-home "$XMG_ACME_DIR/certs")
        local -a issue_args=(--issue --server letsencrypt --standalone -d "$domain" --keylength ec-256)
        if { [ -z "${XMG_NET_IPV4:-}" ] || [ -z "${XMG_NET_IPV6:-}" ]; } && declare -F xmg_detect_network >/dev/null 2>&1; then
            xmg_detect_network >/dev/null 2>&1 || true
        fi
        if [ "${XMG_NET_IPV4:-}" = 0 ] && [ "${XMG_NET_IPV6:-}" = 1 ]; then issue_args+=(--listen-v6); fi
        (umask 077; "$XMG_ACME_DIR/acme.sh" "${home_args[@]}" "${issue_args[@]}") || rc=$?
        if [ "$rc" = 0 ] || [ "$rc" = 2 ]; then
            rc=0
            (umask 077; "$XMG_ACME_DIR/acme.sh" "${home_args[@]}" --install-cert -d "$domain" --ecc \
                --fullchain-file "$tmpdir/cert" --key-file "$tmpdir/key") || rc=4
        fi
    fi
    if [ "$rc" != 0 ] || [ ! -s "$tmpdir/cert" ] || [ ! -s "$tmpdir/key" ]; then
        rm -rf "$tmpdir"
        xmg_error "证书签发或安装失败，已保留原证书与私钥"
        return 4
    fi
    if ! _xmg_proxy_publish_cert_pair "$tmpdir/cert" "$tmpdir/key" "$XMG_ACME_CERT_FILE" "$XMG_ACME_KEY_FILE"; then
        rm -rf "$tmpdir"
        return 4
    fi
    rm -rf "$tmpdir"
    _xmg_proxy_cert_ready "$XMG_ACME_CERT_FILE" "$XMG_ACME_KEY_FILE"
}

# 用户明确选择自签时生成，包含 SAN；失败不覆盖原证书。
xmg_proxy_self_sign_cert() {
    local domain=""
    domain="${1:-$(xmg_state_get PROXY_VLESS_DOMAIN example.com)}"
    local cert="${2:-$XMG_ACME_CERT_FILE}" key="${3:-$XMG_ACME_KEY_FILE}" tmpdir=""
    [[ "$domain" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || return 2
    command -v openssl >/dev/null 2>&1 || { xmg_error "未安装 openssl"; return 4; }
    tmpdir="$(umask 077; mktemp -d)" || return 4
    if ! (umask 077; openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -keyout "$tmpdir/key" -out "$tmpdir/cert" -subj "/CN=$domain" \
        -addext "subjectAltName=DNS:$domain" -days 3650) >/dev/null 2>&1; then
        rm -rf "$tmpdir"
        xmg_error "生成自签证书失败"
        return 4
    fi
    if ! _xmg_proxy_publish_cert_pair "$tmpdir/cert" "$tmpdir/key" "$cert" "$key"; then rm -rf "$tmpdir"; return 4; fi
    rm -rf "$tmpdir"
    _xmg_proxy_cert_ready "$cert" "$key"
}

# ===== CDN 回源与非标端口提示 =====
_xmg_proxy_cf_port_hint() {
    local port="$1"
    local is_cf_standard=0
    case "$port" in
        443|8443|2053|2083|2087|2096)
            is_cf_standard=1
            ;;
    esac

    echo
    echo "==================== CDN 与证书配置说明 ===================="
    echo "1. 证书与验证："
    echo "   - 走 CDN 代理时：客户端【无需】开启跳过证书验证（Cloudflare 官方证书完全受信任）；"
    echo "     同时请在 Cloudflare 仪表盘 [SSL/TLS] 设为 [Full (完全)] 模式。"
    echo "   - 若直接连接 VPS IP：客户端必须开启【跳过证书验证 (AllowInsecure)】。"
    if [ "$is_cf_standard" -eq 1 ]; then
        echo "2. 回源端口：当前端口 $port 为 Cloudflare 官方支持的标准 HTTPS 端口，小黄云开启直接连通。"
    else
        printf '%s2. 回源端口：%s当前端口 %s 为非标准 CDN 端口（NAT 机映射端口）！\n' "$XMG_C_YELLOW" "$XMG_C_RESET" "$port"
        echo "   由于使用了非标端口，配合 Cloudflare CDN 必须配置端口回源："
        echo "   -> 打开 Cloudflare 域名控制台 -> 规则 (Rules) -> 源服务器规则 (Origin Rules)"
        echo "   -> 新建规则：匹配主机名 (Hostname)，在 [目标端口 (Destination Port)] 勾选重写为: $port"
        echo "   -> 客户端外部即可通过标准 443 端口连接域名！"
    fi
    echo "3. 路径匹配：客户端 path 必须与服务端一致，alpn 建议填 h2,http/1.1。"
    echo "============================================================"
}

# ===== REALITY 目标域名模块（符合 XTLS/REALITY 官方建议，JP/SG/HK/US 四区独立无 CDN 大流量源站） =====

# 将国家/地区码映射为 REALITY 地区键：
# 仅 JP / SG / HK 各自使用独立地区服务器池；US 及其他所有地区（含探测失败）统一使用 US 通用池。
_xmg_proxy_reality_region_key() {
    local cc="${1:-}"
    cc="${cc//[[:space:]]/}"
    cc="${cc^^}"
    case "$cc" in
        JP|SG|HK) printf '%s\n' "$cc" ;;
        *)        printf 'US\n' ;;
    esac
}

# 返回指定地区键对应的无 CDN、大流量特征独立源站候选池（每行一个域名，首项为该区离线兜底默认）：
# 均精选自当地高校 / 科研机构 / 独立裸金属机房的官方开源软件与 Linux ISO 镜像站，
# 具备单连接大文件长连接吞吐特征、不套商业共享 CDN、原生支持 HTTPS。
_xmg_proxy_reality_pool_for_region() {
    local region=""
    region="$(_xmg_proxy_reality_region_key "${1:-}")"
    case "$region" in
        JP)
            printf '%s\n' \
                "ftp.jaist.ac.jp" \
                "ftp.riken.jp" \
                "ftp.tsukuba.wide.ad.jp" \
                "mirrors.xtom.jp" \
                "mirrors.cat.net"
            ;;
        SG)
            printf '%s\n' \
                "mirror.freedif.org" \
                "singapore.mirror.pkgbuild.com" \
                "download.nus.edu.sg" \
                "mirror.sg.gs" \
                "mirror.jingk.ai"
            ;;
        HK)
            printf '%s\n' \
                "mirror.xtom.com.hk" \
                "mirror-hk.koddos.net" \
                "ftp.cuhk.edu.hk" \
                "mirrors.xtom.hk"
            ;;
        *)
            printf '%s\n' \
                "mirrors.ocf.berkeley.edu" \
                "mirrors.xtom.com" \
                "ftp.osuosl.org" \
                "mirrors.mit.edu" \
                "mirrors.rit.edu" \
                "mirror.math.princeton.edu"
            ;;
    esac
}

# 纯 Bash 将秒级浮点时间（如 0.085321）转为毫秒整数（零 fork，不调用 awk/bc）
_xmg_proxy_sec_to_ms() {
    local raw="${1:-}" sec="" frac="" ms=0
    raw="${raw//[[:space:]]/}"
    if [[ "$raw" =~ ^([0-9]+)(\.([0-9]+))?$ ]]; then
        sec="${BASH_REMATCH[1]}"
        frac="${BASH_REMATCH[3]}000"
        frac="${frac:0:3}"
        ms=$(( 10#$sec * 1000 + 10#$frac ))
        [ "$ms" -le 0 ] && ms=1
        printf '%d\n' "$ms"
        return 0
    fi
    return 1
}

# ===== 检测域名是否属于中国大陆常见被墙 / GFW SNI 阻断高风险域名 =====
# REALITY 握手阶段 ClientHello SNI 为明文，若目标域名本身被墙，客户端握手会被直接 RST 断连。
# 返回 0 = 命中常见被墙/高危 SNI（禁止自动优选，手动指定时强告警），1 = 未命中
_xmg_proxy_reality_is_gfw_blocked_domain() {
    local d="${1:-}"
    d="${d%%,*}"
    d="${d%%:*}"
    d="${d//[[:space:]]/}"
    d="${d,,}"
    d="${d%.}"
    [ -n "$d" ] || return 1

    local _blk=""
    for _blk in \
        google.com googleapis.com googlevideo.com gstatic.com youtube.com youtu.be \
        facebook.com fbcdn.net instagram.com threads.net whatsapp.com \
        twitter.com x.com t.co telegram.org t.me \
        wikipedia.org wikimedia.org reddit.com discord.com discordapp.com twitch.tv \
        netflix.com spotify.com soundcloud.com vimeo.com tiktok.com pinterest.com \
        openai.com chatgpt.com claude.ai anthropic.com huggingface.co \
        dropbox.com onedrive.live.com archive.org medium.com quora.com \
        bbc.com bbc.co.uk nytimes.com wsj.com reuters.com bloomberg.com \
        voanews.com rfa.org dw.com nhk.or.jp yahoo.co.jp line.me pixiv.net nicovideo.jp \
        v2ex.com pincong.rocks lihkg.com blogspot.com tumblr.com flickr.com \
        duckduckgo.com proton.me protonmail.com torproject.org signal.org \
        docker.io ghcr.io gcr.io quay.io; do
        if [ "$d" = "$_blk" ] || [[ "$d" == *".${_blk}" ]]; then
            return 0
        fi
    done
    return 1
}

# ===== 检测域名是否属于中国大陆 .cn 域（违反 REALITY 官方「国外网站 / 禁止回国流量」最低标准） =====
# 返回 0 = 命中 .cn / .中国 域名（禁止作为伪装目标），1 = 未命中
_xmg_proxy_reality_is_cn_domain() {
    local d="${1:-}"
    d="${d%%,*}"
    d="${d%%:*}"
    d="${d//[[:space:]]/}"
    d="${d,,}"
    d="${d%.}"
    [ -n "$d" ] || return 1
    case "$d" in
        cn|*.cn|xn--fiqs8s|*.xn--fiqs8s|xn--fiqz9s|*.xn--fiqz9s)
            return 0
            ;;
    esac
    return 1
}

# ===== 检测域名是否套了 Cloudflare / Akamai / Fastly / CloudFront / EdgeOne 等共享 CDN（防偷流量与特征暴露） =====
# 返回 0 = 命中共享 CDN（不符合无 CDN 要求），1 = 未检测到共享 CDN 响应头
_xmg_proxy_reality_is_cdn_headers() {
    local hdrs="${1:-}" _hl="" _hlow=""
    [ -n "$hdrs" ] || return 1
    while IFS= read -r _hl; do
        _hlow="${_hl,,}"
        _hlow="${_hlow%$'\r'}"
        case "$_hlow" in
            cf-ray:*|cf-cache-status:*|cf-edge-cache:*|cf-mitigated:*|x-amz-cf-id:*|x-amz-cf-pop:*|x-fastly-request-id:*|fastly-restarts:*|x-akamai-*|akamai-*|x-cdn:*|x-cdn-forward:*|x-sucuri-id:*|x-sucuri-cache:*|x-iinfo:*|x-vercel-id:*|x-nf-request-id:*|x-azure-ref:*|x-msedge-ref:*|cdn-pullzone:*|cdn-cache-control:*|x-edge-location:*|eo-*|x-edgeone-*|x-cache-lookup:*|x-nws-log-uuid:*|x-oss-*|x-swift-*|ali-swift-*|x-hw:*|fly-request-id:*|x-bunny-*|x-qc-pop:*)
                return 0
                ;;
            x-served-by:*)
                local _xsb="${_hlow#x-served-by:}"
                _xsb="${_xsb#"${_xsb%%[![:space:]]*}"}"
                case "$_xsb" in
                    cache-*) return 0 ;;
                esac
                ;;
            x-cache:*|x-cache-hits:*)
                local _xc="${_hlow#*:}"
                case "$_xc" in
                    *cloudfront*|*fastly*|*akamai*|*cloudflare*|*bunny*|*cdn77*|*edgeone*|*aliyun*|*tencent*)
                        return 0
                        ;;
                esac
                ;;
            via:*)
                local _via="${_hlow#via:}"
                case "$_via" in
                    *cloudfront*|*akamai*|*fastly*|*cloudflare*|*bunnycdn*|*keycdn*|*cdn77*|*imperva*|*incapsula*|*edgeone*|*stackpath*|*edgio*)
                        return 0
                        ;;
                esac
                ;;
            server:*)
                local _sv="${_hlow#server:}"
                _sv="${_sv#"${_sv%%[![:space:]]*}"}"
                case "$_sv" in
                    cloudflare*|cloudfront*|akamaighost*|akamainetstorage*|bunny*|cdn77*|keycdn*|sucuri*|gcore*|imperva*|incapsula*|netlify*|vercel*|ecacc*|ecd*|edgeone*|quic.cloud*|cdnetworks*|wswebcdn*|chinacache*|wangsu*|stackpath*|edgio*|fly/*)
                        return 0
                        ;;
                esac
                ;;
        esac
    done <<< "$hdrs"
    return 1
}

# 检测 IP 所属 ASN / Org 是否为明确商业共享 CDN（不误伤独立云厂商与高校科研网）
# 返回 0 = 命中共享 CDN ASN/Org，1 = 未命中
_xmg_proxy_reality_is_cdn_org() {
    local org="${1:-}"
    [ -n "$org" ] || return 1
    local low="${org,,}"
    if [[ "$low" =~ (^|[^a-z0-9])as(13335|54113|20940|16625|35994|200325|60068|19551|30148|199524|15133|33438|22822)([^0-9]|$) ]]; then
        return 0
    fi
    case "$low" in
        *cloudflare*|*fastly*|*akamai*|*bunny*|*cdn77*|*imperva*|*incapsula*|*sucuri*|*gcore*|*g-core*|*stackpath*|*edgio*|*edgecast*|*highwinds*|*cloudfront*|*edgeone*|*quic.cloud*|*cdnetworks*|*chinacache*|*wangsu*|*cachefly*|*keycdn*)
            return 0
            ;;
    esac
    return 1
}

# 可选 DNS CNAME 共享 CDN 后缀检测（仅非 XMG_TEST_MODE 且本机存在 dig/host/nslookup 时执行）
# 返回 0 = 命中 CDN CNAME，1 = 未命中或跳过
_xmg_proxy_reality_is_cdn_cname() {
    local d="${1:-}"
    d="${d%%,*}"
    d="${d%%:*}"
    d="${d//[[:space:]]/}"
    d="${d,,}"
    d="${d%.}"
    [ -n "$d" ] || return 1
    [ "${XMG_TEST_MODE:-0}" = "1" ] && return 1

    local cname_raw="" _line="" _targets=""
    if command -v dig >/dev/null 2>&1; then
        cname_raw="$(dig +short +time=2 +tries=1 CNAME "$d" 2>/dev/null || true)"
        _targets="$cname_raw"
    elif command -v host >/dev/null 2>&1; then
        cname_raw="$(host -W 2 -t CNAME "$d" 2>/dev/null || true)"
        while IFS= read -r _line; do
            _line="${_line%$'\r'}"
            _line="${_line%"${_line##*[![:space:]]}"}"
            case "${_line,,}" in
                *"is an alias for "*)
                    _targets+="${_line##* }"$'\n'
                    ;;
            esac
        done <<< "$cname_raw"
    elif command -v nslookup >/dev/null 2>&1; then
        if [ "$(type -t nslookup 2>/dev/null)" != "function" ] && command -v timeout >/dev/null 2>&1; then
            cname_raw="$(timeout 2 nslookup -type=CNAME "$d" </dev/null 2>/dev/null || true)"
        else
            cname_raw="$(nslookup -type=CNAME "$d" </dev/null 2>/dev/null || true)"
        fi
        while IFS= read -r _line; do
            _line="${_line%$'\r'}"
            case "${_line,,}" in
                *"canonical name ="*)
                    _targets+="${_line##*=}"$'\n'
                    ;;
            esac
        done <<< "$cname_raw"
    else
        return 1
    fi

    [ -n "$_targets" ] || return 1
    local _t=""
    while IFS= read -r _t; do
        _t="${_t//[[:space:]]/}"
        _t="${_t,,}"
        _t="${_t%.}"
        [ -n "$_t" ] || continue
        case "$_t" in
            *.cloudflare.net|*.cloudflare.com|*.cloudfront.net|*.fastly.net|*.fastlylb.net|*.b-cdn.net|*.cdn77.org|*.gcdn.co|*.kxcdn.com)
                return 0
                ;;
            *.akamaiedge.net|*.akamai.net|*.akamaized.net|*.edgekey.net|*.edgesuite.net|*.srip.net|*.incapdns.net|*.impervadns.net|*.sucuridns.com)
                return 0
                ;;
            *.azureedge.net|*.azurefd.net|*.trafficmanager.net|*.stackpathdns.com|*.edgecastcdn.net|*.quic.cloud|*.netlify.app|*.vercel-dns.com|*.fly.dev)
                return 0
                ;;
            *.cdn.dnsv1.com|*.kunlun*.com|*.alikunlun.com|*.cdngslb.com|*.aliyunddos*.com|*.cdnhwc*.com|*.wswebcdn.com|*.wscdns.com|*.chinacache.net|*.edgeone*)
                return 0
                ;;
        esac
    done <<< "$_targets"
    return 1
}

# ===== REALITY 伪装目标大流量特征评估 =====
# 返回 0 = 命中内置精选池或高校/科研/官方开源镜像大流量特征；1 = 普通自定义域名（提示确认，不阻断合法独立源站）
_xmg_proxy_reality_traffic_profile() {
    local d="${1:-}"
    d="${d%%,*}"
    d="${d%%:*}"
    d="${d//[[:space:]]/}"
    d="${d,,}"
    d="${d%.}"
    [ -n "$d" ] || { printf '未知\n'; return 1; }

    local _reg="" _cand=""
    for _reg in JP SG HK US; do
        while IFS= read -r _cand; do
            [ -n "$_cand" ] || continue
            if [ "$d" = "${_cand,,}" ]; then
                printf '大流量特征显著 (内置精选无 CDN 开源镜像源，具备单连接大文件长连接特征)\n'
                return 0
            fi
        done < <(_xmg_proxy_reality_pool_for_region "$_reg")
    done

    case "$d" in
        *.edu|*.edu.*|*.ac.jp|*.ac.uk|*.ac.kr|*.riken.jp|*.wide.ad.jp|*.cern.ch)
            printf '大流量特征显著 (高校/科研机构源站，符合大流量长连接特征)\n'
            return 0
            ;;
        mirror.*|mirrors.*|ftp.*|archive.*|releases.*|download.*|downloads.*|pkg.*|repo.*|distfiles.*|cdimage.*)
            printf '大流量特征显著 (软件镜像/大文件分发源站，符合大流量长连接特征)\n'
            return 0
            ;;
        *.debian.org|*.ubuntu.com|*.fedoraproject.org|*.archlinux.org|*.pkgbuild.com|*.alpinelinux.org|*.gentoo.org|*.opensuse.org|*.centos.org|*.rockylinux.org|*.almalinux.org|*.gnu.org|*.apache.org|*.python.org|*.nodejs.org|*.rust-lang.org|*.golang.org|*.xtom.com|*.xtom.jp|*.xtom.hk|*.xtom.com.hk|*.xtom.de|*.xtom.nl|*.freedif.org|*.osuosl.org)
            printf '大流量特征显著 (官方发行版或独立镜像站，符合大流量长连接特征)\n'
            return 0
            ;;
    esac

    printf '普通自定义域名 (未命中已知大流量镜像特征；若为合法独立企业站可正常使用，请确认源站具备长连接大带宽特征)\n'
    return 1
}

# 单次查询本机或目标 IP 的国家代码与 ASN/Org（输出: "<CC>|<ORG>"）
_xmg_proxy_ip_meta() {
    local ip="${1:-}"
    if [ -z "$ip" ] && [ -n "${XMG_MOCK_VPS_COUNTRY:-}" ]; then
        local _mcc="${XMG_MOCK_VPS_COUNTRY//[[:space:]]/}"
        _mcc="${_mcc^^}"
        [[ "$_mcc" =~ ^[A-Z]{2}$ ]] && printf '%s|\n' "$_mcc"
        return 0
    fi
    if [ "${XMG_TEST_MODE:-0}" = "1" ] && [ "${XMG_ALLOW_TEST_PROBE:-0}" != "1" ]; then
        return 0
    fi
    command -v curl >/dev/null 2>&1 || return 0

    local -a fam_args=()
    if [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; then
        fam_args=(-6)
    elif [ "${XMG_NET_IPV4:-}" = "1" ] && [ "${XMG_NET_IPV6:-}" = "0" ]; then
        fam_args=(-4)
    fi

    local cc="" org="" _t_out="" _t_line="" _json_raw="" _trimmed=""
    if [ -z "$ip" ]; then
        _t_out="$(curl "${fam_args[@]}" -sSL --connect-timeout 2 --max-time 3 "https://www.cloudflare.com/cdn-cgi/trace" 2>/dev/null || true)"
        while IFS= read -r _t_line; do
            _t_line="${_t_line%$'\r'}"
            case "$_t_line" in
                loc=*) cc="${_t_line#loc=}"; cc="${cc//[[:space:]]/}"; cc="${cc^^}"; break ;;
            esac
        done <<< "$_t_out"
    fi
    if ! [[ "$cc" =~ ^[A-Z]{2}$ ]]; then
        local _ip_path="${ip:+${ip}/}"
        _json_raw="$(curl "${fam_args[@]}" -sSL --connect-timeout 2 --max-time 3 "https://ipinfo.io/${_ip_path}json" 2>/dev/null || true)"
        _json_raw="${_json_raw//$'\r'/}"
        if [[ "$_json_raw" =~ \"country\"[[:space:]]*:[[:space:]]*\"([A-Za-z]{2})\" ]]; then
            cc="${BASH_REMATCH[1]^^}"
        fi
        if [[ "$_json_raw" =~ \"org\"[[:space:]]*:[[:space:]]*\"([^\"]*)\" ]]; then
            org="${BASH_REMATCH[1]}"
            org="${org//$'\n'/ }"
            org="${org//|/ }"
        fi
        if [ -z "$cc" ]; then
            _trimmed="${_json_raw//[[:space:]]/}"
            _trimmed="${_trimmed^^}"
            if [[ "$_trimmed" =~ ^[A-Z]{2}$ ]]; then
                cc="$_trimmed"
            elif [[ "$_json_raw" != HTTP/* ]] && [[ "$_json_raw" != *\"error\"* ]] && [[ "$_json_raw" != *\"bogon\"* ]]; then
                _trimmed="$(curl "${fam_args[@]}" -sSL --connect-timeout 2 --max-time 3 "https://ipinfo.io/${_ip_path}country" 2>/dev/null || true)"
                _trimmed="${_trimmed//[[:space:]]/}"
                _trimmed="${_trimmed^^}"
                [[ "$_trimmed" =~ ^[A-Z]{2}$ ]] && cc="$_trimmed"
            fi
        fi
    fi
    if [[ "$cc" =~ ^[A-Z]{2}$ ]] || [ -n "$org" ]; then
        [[ "$cc" =~ ^[A-Z]{2}$ ]] || cc=""
        printf '%s|%s\n' "$cc" "$org"
    fi
    return 0
}

# 查询本机或目标 IP 的国家代码（2 位大写，如 JP / SG / HK / US）
_xmg_proxy_ip_country() {
    local ip="${1:-}" meta="" cc="" org=""
    meta="$(_xmg_proxy_ip_meta "$ip")"
    if [ -n "$meta" ]; then
        IFS='|' read -r cc org <<< "$meta"
        [[ "$cc" =~ ^[A-Z]{2}$ ]] && printf '%s\n' "$cc"
    fi
    return 0
}

_xmg_proxy_reality_should_sync_dest() {
    local prev_dest="${1:-}" prev_primary="${2:-}"
    case "$prev_dest" in
        ""|auto|mirrors.ocf.berkeley.edu:443|www.microsoft.com:443)
            return 0
            ;;
    esac
    if [ -n "$prev_primary" ] && [ "$prev_dest" = "${prev_primary}:443" ]; then
        return 0
    fi
    return 1
}

# 校验单个候选域名是否满足 XTLS/REALITY 官方标准：
# 1) 非被墙高危域且非 .cn / CN 国内域（国外网站最低标准）
# 2) TLSv1.3 + HTTP/2 (h2)
# 3) HTTP 2xx 非跳转（拒绝 301/302/307/308 跳转站与 4xx/5xx 异常站）
# 4) 无共享 CDN 响应头 / ASN-Org / DNS CNAME
# 5) 若本机有 openssl，额外校验 X25519 密钥交换、ALPN h2、有效短证书链（<= 3 层），并记录 OCSP Stapling 加分项
# 合规时输出 "<appconnect_ms>|<remote_ip>|<has_ocsp>" 并返回 0；否则返回 1
_xmg_proxy_reality_probe_domain() {
    local d="${1:-}"
    [ -n "$d" ] || return 1
    _XMG_LAST_PROBE_IP=""
    _XMG_LAST_PROBE_CC=""
    _XMG_LAST_PROBE_ORG=""

    if _xmg_proxy_reality_is_gfw_blocked_domain "$d"; then
        return 1
    fi
    if _xmg_proxy_reality_is_cn_domain "$d"; then
        return 1
    fi
    if [ "${XMG_TEST_MODE:-0}" = "1" ] && [ "${XMG_ALLOW_TEST_PROBE:-0}" != "1" ]; then
        printf '20||0\n'
        return 0
    fi
    command -v curl >/dev/null 2>&1 || return 1

    local -a fam_args=()
    if [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; then
        fam_args=(-6)
    elif [ "${XMG_NET_IPV4:-}" = "1" ] && [ "${XMG_NET_IPV6:-}" = "0" ]; then
        fam_args=(-4)
    fi

    local resp="" meta="" hdrs="" _ml=""
    resp="$(curl "${fam_args[@]}" --tlsv1.3 --http2 -sI -o /dev/null -D - \
        -w "\n__XMG_META__:%{http_version}|%{http_code}|%{time_appconnect}|%{remote_ip}" \
        --connect-timeout 2 --max-time 3 "https://${d}" 2>/dev/null || true)"
    resp="${resp//$'\r'/}"
    while IFS= read -r _ml; do
        if [[ "$_ml" == __XMG_META__:* ]]; then
            meta="$_ml"
        else
            hdrs+="${_ml}"$'\n'
        fi
    done <<< "$resp"
    [ -n "$meta" ] || return 1
    meta="${meta#__XMG_META__:}"

    local ver="" code="" rtt="" rip=""
    IFS='|' read -r ver code rtt rip <<< "$meta"
    [ "$ver" = "2" ] || [ "$ver" = "2.0" ] || return 1
    # 官方 REALITY 最低标准：非跳转用（拒绝 3xx 重定向与 4xx/5xx 错误）
    [[ "$code" =~ ^2[0-9]{2}$ ]] || return 1
    if _xmg_proxy_reality_is_cdn_headers "$hdrs"; then
        return 1
    fi
    if _xmg_proxy_reality_is_cdn_cname "$d"; then
        return 1
    fi

    local ip_meta="" ip_cc="" ip_org=""
    if [ -n "$rip" ]; then
        ip_meta="$(_xmg_proxy_ip_meta "$rip" 2>/dev/null || true)"
        if [ -n "$ip_meta" ]; then
            IFS='|' read -r ip_cc ip_org <<< "$ip_meta"
        fi
        if [ "$ip_cc" = "CN" ]; then
            return 1
        fi
        if _xmg_proxy_reality_is_cdn_org "$ip_org"; then
            return 1
        fi
        _XMG_LAST_PROBE_IP="$rip"
        _XMG_LAST_PROBE_CC="$ip_cc"
        _XMG_LAST_PROBE_ORG="$ip_org"
    fi

    local ms=""
    ms="$(_xmg_proxy_sec_to_ms "$rtt")" || return 1

    # 若系统存在 openssl，补齐官方要求的 X25519 曲线 + ALPN h2 + OCSP Stapling + 证书有效性 + 短证书链（<= 3 层）实测
    # 直连 curl 已解析的 remote_ip（IPv6 自动加方括号），保证与本机单栈策略 100% 一致
    local has_ocsp=0
    if command -v openssl >/dev/null 2>&1; then
        local ssl_target="${d}:443"
        if [ -n "$rip" ]; then
            if [[ "$rip" == *:* ]]; then
                ssl_target="[${rip}]:443"
            else
                ssl_target="${rip}:443"
            fi
        fi
        local ssl_out="" has_conn=0 has_tls13=0 has_x25519=0 has_alpn_line=0 has_alpn_h2=0 cert_ok=0 chain_len=0 _sl=""
        local -a _ssl_prefix=()
        if [ "$(type -t openssl 2>/dev/null)" != "function" ] && command -v timeout >/dev/null 2>&1; then
            _ssl_prefix=(timeout 3)
        fi
        local _st_flag=""
        for _st_flag in "-status" ""; do
            local -a ssl_cmd=(openssl s_client -tls1_3 -groups X25519 -alpn h2 -verify 3 -verify_return_error -verify_hostname "$d" -showcerts)
            [ -n "$_st_flag" ] && ssl_cmd+=("$_st_flag")
            ssl_cmd+=(-servername "$d" -connect "$ssl_target")
            ssl_out="$("${_ssl_prefix[@]}" "${ssl_cmd[@]}" </dev/null 2>&1 || true)"
            if [[ "$ssl_out" != *"CONNECTED("* ]] && [[ "$ssl_out" == *"unknown option"* || "$ssl_out" == *"Unrecognized"* || "$ssl_out" == *"unrecognized"* || "$ssl_out" == *"Usage:"* ]]; then
                continue
            fi
            break
        done
        ssl_out="${ssl_out//$'\r'/}"
        if [ -n "$ssl_out" ]; then
            while IFS= read -r _sl; do
                _sl="${_sl%"${_sl##*[![:space:]]}"}"
                case "$_sl" in
                    CONNECTED\(*) has_conn=1 ;;
                    *"Protocol"*"TLSv1.3"*|*"New, TLSv1.3,"*) has_tls13=1 ;;
                    *"Temp Key:"*"X25519"*|*"Negotiated TLS1.3 group:"*"X25519"*|*"X25519MLKEM768"*) has_x25519=1 ;;
                    *"ALPN protocol:"*)
                        has_alpn_line=1
                        case "$_sl" in
                            *"ALPN protocol: h2") has_alpn_h2=1 ;;
                        esac
                        ;;
                    *"OCSP Response Status: successful"*) has_ocsp=1 ;;
                    *"Verify return code: 0 (ok)"*) cert_ok=1 ;;
                    *"-----BEGIN CERTIFICATE-----"*)
                        chain_len=$((chain_len + 1))
                        ;;
                esac
            done <<< "$ssl_out"
            # 仅在确实建立 TLS 连接后严格判定（避免老版本 openssl 不认 -groups 参数时误杀全部合法站）
            if [ "$has_conn" = "1" ]; then
                [ "$has_tls13" = "1" ] && [ "$has_x25519" = "1" ] && [ "$cert_ok" = "1" ] || return 1
                if [ "$has_alpn_line" = "1" ] && [ "$has_alpn_h2" != "1" ]; then
                    return 1
                fi
                if [ "$chain_len" -lt 1 ] || [ "$chain_len" -gt 3 ]; then
                    return 1
                fi
            fi
        fi
    fi

    printf '%s|%s|%s\n' "$ms" "$rip" "$has_ocsp"
    return 0
}

_xmg_proxy_reality_warn_if_cdn() {
    local domain="${1:-}"
    [ -n "$domain" ] || return 0
    if [ "${XMG_TEST_MODE:-0}" = "1" ] && [ "${XMG_ALLOW_TEST_PROBE:-0}" != "1" ]; then
        return 0
    fi
    command -v curl >/dev/null 2>&1 || return 0

    local d_one="${domain%%,*}"
    d_one="${d_one%%:*}"
    d_one="${d_one#"${d_one%%[![:space:]]*}"}"
    d_one="${d_one%"${d_one##*[![:space:]]}"}"
    if _xmg_proxy_reality_is_gfw_blocked_domain "$d_one"; then
        xmg_warn "检测到 REALITY 伪装域名 $d_one 属于中国大陆常见被墙/GFW SNI 阻断域名！"
        xmg_warn "风险提示: ClientHello SNI 为明文，使用被墙域名会导致客户端握手直接被重置断连，建议改用 --reality-sni auto"
    fi
    if _xmg_proxy_reality_is_cn_domain "$d_one"; then
        xmg_warn "检测到 REALITY 伪装域名 $d_one 属于中国大陆 .cn 域名，违反 REALITY 官方「国外网站 / 禁止回国流量」最低标准！"
        xmg_warn "风险提示: 禁止使用国内域名作为伪装目标，建议改用 --reality-sni auto"
    fi

    local -a fam_args=()
    if [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; then
        fam_args=(-6)
    elif [ "${XMG_NET_IPV4:-}" = "1" ] && [ "${XMG_NET_IPV6:-}" = "0" ]; then
        fam_args=(-4)
    fi

    local resp="" meta="" remote_ip="" hdrs="" ver="" code="" _rl=""
    resp="$(curl "${fam_args[@]}" --tlsv1.3 --http2 -sI -o /dev/null -D - \
        -w "\n__XMG_META__:%{http_version}|%{http_code}|%{remote_ip}" \
        --connect-timeout 2 --max-time 3 "https://${d_one}" 2>/dev/null || true)"
    resp="${resp//$'\r'/}"
    while IFS= read -r _rl; do
        if [[ "$_rl" == __XMG_META__:* ]]; then
            meta="$_rl"
        else
            hdrs+="${_rl}"$'\n'
        fi
    done <<< "$resp"
    if [ -n "$meta" ]; then
        meta="${meta#__XMG_META__:}"
        IFS='|' read -r ver code remote_ip <<< "$meta"
    else
        xmg_warn "检测到伪装域名 $d_one 无法完成 TLSv1.3 + HTTP/2 握手或连接超时，不符合 REALITY 官方最低标准，建议改用 --reality-sni auto"
        return 0
    fi

    local is_cdn=0
    if _xmg_proxy_reality_is_cdn_headers "$hdrs" || _xmg_proxy_reality_is_cdn_cname "$d_one"; then
        is_cdn=1
    fi

    if [ -n "$remote_ip" ]; then
        local vps_cc="" dst_meta="" dst_cc="" dst_org="" vps_reg="" dst_reg=""
        vps_cc="$(_xmg_proxy_ip_country "")"
        dst_meta="$(_xmg_proxy_ip_meta "$remote_ip" 2>/dev/null || true)"
        if [ -n "$dst_meta" ]; then
            IFS='|' read -r dst_cc dst_org <<< "$dst_meta"
        fi
        [ -n "$dst_cc" ] || dst_cc="$(_xmg_proxy_ip_country "$remote_ip" 2>/dev/null || true)"
        if _xmg_proxy_reality_is_cdn_org "$dst_org"; then
            is_cdn=1
        fi
        if [ "$is_cdn" -eq 1 ]; then
            xmg_warn "检测到 REALITY 伪装域名 $d_one 套用了共享 CDN（响应头/CNAME/ASN: ${dst_org:-共享边缘节点}）！"
            xmg_warn "风险提示: 共享 CDN 域名存在被他人蹭流量或指纹异常风险，建议改用 --reality-sni auto 自动优选无 CDN 独立源站"
        fi
        if [ "$dst_cc" = "CN" ]; then
            xmg_warn "检测到 REALITY 伪装目标 $d_one 解析 IP ($remote_ip) 归属中国大陆 (CN)，违反 REALITY 官方「国外网站 / 禁止回国流量」最低标准，请更换境外源站或 --reality-sni auto"
        elif [ -n "$vps_cc" ] && [ -n "$dst_cc" ]; then
            vps_reg="$(_xmg_proxy_reality_region_key "$vps_cc")"
            dst_reg="$(_xmg_proxy_reality_region_key "$dst_cc")"
            if [ "$dst_cc" != "$vps_cc" ] && [ "$dst_reg" != "$vps_reg" ]; then
                xmg_warn "检测到伪装目标 $d_one ($dst_cc/$dst_reg) 与本机推荐地区池 ($vps_reg, VPS=$vps_cc) 不一致，建议改用 --reality-sni auto 匹配同区无 CDN 大流量源站"
            fi
        fi
    elif [ "$is_cdn" -eq 1 ]; then
        xmg_warn "检测到 REALITY 伪装域名 $d_one 套用了共享 CDN（Cloudflare/Akamai/Fastly/CloudFront/EdgeOne 等）！"
        xmg_warn "风险提示: 共享 CDN 域名存在被他人蹭流量或指纹异常风险，建议改用 --reality-sni auto 自动优选无 CDN 独立源站"
    fi

    if [ -n "$code" ] && [[ "$code" =~ ^3[0-9]{2}$ ]]; then
        xmg_warn "检测到伪装域名 $d_one 返回 HTTP $code 跳转，不符合 REALITY 官方「域名非跳转用」建议，建议更换为直出 200 源站或 --reality-sni auto"
    fi

    if [ -n "$ver" ] && [ "$ver" != "2" ] && [ "$ver" != "2.0" ]; then
        xmg_warn "检测到伪装域名 $d_one 未协商 HTTP/2 (当前: $ver)，不符合 REALITY 官方 TLSv1.3 + H2 建议"
    fi

    local traffic_msg=""
    if ! traffic_msg="$(_xmg_proxy_reality_traffic_profile "$d_one" 2>/dev/null)"; then
        xmg_warn "流量特征提示: $d_one 属于${traffic_msg}；如需内置高流量独立镜像可使用 --reality-sni auto"
    fi
}

# 细分 REALITY 域名探测失败原因：
# 输出: gfw_blocked | cn_domestic | cdn | redirect_or_http | no_tls13_h2 | timeout
_xmg_proxy_reality_probe_reason() {
    local d="${1:-}"
    d="${d%%,*}"
    d="${d%%:*}"
    d="${d//[[:space:]]/}"
    [ -n "$d" ] || { printf 'timeout\n'; return 0; }

    if _xmg_proxy_reality_is_gfw_blocked_domain "$d"; then
        printf 'gfw_blocked\n'
        return 0
    fi
    if _xmg_proxy_reality_is_cn_domain "$d"; then
        printf 'cn_domestic\n'
        return 0
    fi

    if [ "${XMG_TEST_MODE:-0}" = "1" ] && [ "${XMG_ALLOW_TEST_PROBE:-0}" != "1" ]; then
        printf 'timeout\n'
        return 0
    fi

    command -v curl >/dev/null 2>&1 || { printf 'timeout\n'; return 0; }

    local -a fam_args=()
    if [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; then
        fam_args=(-6)
    elif [ "${XMG_NET_IPV4:-}" = "1" ] && [ "${XMG_NET_IPV6:-}" = "0" ]; then
        fam_args=(-4)
    fi

    local resp="" meta="" hdrs="" _ml=""
    resp="$(curl "${fam_args[@]}" --tlsv1.3 --http2 -sI -o /dev/null -D - \
        -w "\n__XMG_META__:%{http_version}|%{http_code}|%{time_appconnect}|%{remote_ip}" \
        --connect-timeout 2 --max-time 3 "https://${d}" 2>/dev/null || true)"
    resp="${resp//$'\r'/}"
    while IFS= read -r _ml; do
        if [[ "$_ml" == __XMG_META__:* ]]; then
            meta="$_ml"
        else
            hdrs+="${_ml}"$'\n'
        fi
    done <<< "$resp"

    if [ -n "$meta" ]; then
        meta="${meta#__XMG_META__:}"
        local ver="" code="" rtt="" rip=""
        IFS='|' read -r ver code rtt rip <<< "$meta"
        if _xmg_proxy_reality_is_cdn_headers "$hdrs" || _xmg_proxy_reality_is_cdn_cname "$d"; then
            printf 'cdn\n'
            return 0
        fi
        if [ -n "$rip" ]; then
            local ip_meta="" ip_cc="" ip_org=""
            ip_meta="$(_xmg_proxy_ip_meta "$rip" 2>/dev/null || true)"
            if [ -n "$ip_meta" ]; then
                IFS='|' read -r ip_cc ip_org <<< "$ip_meta"
            fi
            if [ "$ip_cc" = "CN" ]; then
                printf 'cn_domestic\n'
                return 0
            fi
            if _xmg_proxy_reality_is_cdn_org "$ip_org"; then
                printf 'cdn\n'
                return 0
            fi
        fi
        if [ -n "$code" ] && [ "$code" != "000" ]; then
            if [ "$ver" != "2" ] && [ "$ver" != "2.0" ]; then
                printf 'no_tls13_h2\n'
                return 0
            fi
            if [[ ! "$code" =~ ^2[0-9]{2}$ ]]; then
                printf 'redirect_or_http\n'
                return 0
            fi
            printf 'no_tls13_h2\n'
            return 0
        fi
    fi

    local plain_code=""
    plain_code="$(curl "${fam_args[@]}" -sI -o /dev/null -w "%{http_code}" \
        --connect-timeout 2 --max-time 2 "https://${d}" 2>/dev/null || true)"
    if [ -n "$plain_code" ] && [ "$plain_code" != "000" ]; then
        printf 'no_tls13_h2\n'
        return 0
    fi

    printf 'timeout\n'
    return 0
}

_xmg_proxy_reality_probe_one_line() {
    local d="${1:-}" region_key="${2:-US}"
    [ -n "$d" ] || return 0

    if [ -n "${XMG_MOCK_REALITY_PROBE_POOL:-}" ]; then
        case "${XMG_MOCK_REALITY_PROBE_POOL}" in
            fail|0)
                printf '%s|0|0|%s|timeout\n' "$d" "$region_key"
                return 0
                ;;
            ok|1)
                printf '%s|1|20|%s|ok\n' "$d" "$region_key"
                return 0
                ;;
        esac
        local _ml="" _md="" _mok="" _mms="" _mcc="" _mreason="" _matched=0
        while IFS= read -r _ml; do
            _ml="${_ml%$'\r'}"
            [ -n "$_ml" ] || continue
            IFS='|' read -r _md _mok _mms _mcc _mreason <<< "$_ml"
            if [ "${_md,,}" = "${d,,}" ]; then
                [ -n "$_mok" ] || _mok="0"
                [ -n "$_mms" ] || _mms="0"
                [ -n "$_mcc" ] || _mcc="$region_key"
                if [ -z "$_mreason" ]; then
                    if [ "$_mok" = "1" ]; then _mreason="ok"; else _mreason="timeout"; fi
                fi
                printf '%s|%s|%s|%s|%s\n' "$d" "$_mok" "$_mms" "$_mcc" "$_mreason"
                _matched=1
                break
            fi
        done <<< "$XMG_MOCK_REALITY_PROBE_POOL"
        if [ "$_matched" -eq 0 ]; then
            printf '%s|0|0|%s|timeout\n' "$d" "$region_key"
        fi
        return 0
    fi

    local probe_res="" probe_rc=0
    _XMG_LAST_PROBE_IP=""
    _XMG_LAST_PROBE_CC=""
    _XMG_LAST_PROBE_ORG=""
    if probe_res="$(_xmg_proxy_reality_probe_domain "$d" 2>/dev/null)"; then
        probe_rc=0
    else
        probe_rc=$?
    fi
    if [ "$probe_rc" -eq 0 ] && [ -n "$probe_res" ]; then
        local ms="" rip="" has_ocsp="" cc=""
        IFS='|' read -r ms rip has_ocsp <<< "$probe_res"
        [[ "$ms" =~ ^[0-9]+$ ]] || ms=0
        if [ -n "$rip" ]; then
            if [ "${_XMG_LAST_PROBE_IP:-}" = "$rip" ] && [ -n "${_XMG_LAST_PROBE_CC:-}" ]; then
                cc="$_XMG_LAST_PROBE_CC"
            else
                cc="$(_xmg_proxy_ip_country "$rip" 2>/dev/null || true)"
            fi
        fi
        [ -n "$cc" ] || cc="$region_key"
        printf '%s|1|%s|%s|ok\n' "$d" "$ms" "$cc"
    else
        local reason=""
        reason="$(_xmg_proxy_reality_probe_reason "$d" 2>/dev/null || printf 'timeout\n')"
        [ -n "$reason" ] || reason="timeout"
        printf '%s|0|0|%s|%s\n' "$d" "$region_key" "$reason"
    fi
    return 0
}

# 探测指定地区（或本机推导地区）的 REALITY 候选池：
# 每行输出: domain|ok(1/0)|ms|country|reason
xmg_proxy_reality_probe_pool() {
    local region_override="${1:-}" region_key="" vps_cc=""
    if [ -n "$region_override" ]; then
        region_key="$(_xmg_proxy_reality_region_key "$region_override")"
    else
        vps_cc="$(_xmg_proxy_ip_country "")"
        region_key="$(_xmg_proxy_reality_region_key "$vps_cc")"
    fi

    local -a pool=()
    local _p_line=""
    while IFS= read -r _p_line; do
        [ -n "$_p_line" ] && pool+=("$_p_line")
    done < <(_xmg_proxy_reality_pool_for_region "$region_key")
    [ "${#pool[@]}" -gt 0 ] || return 0

    local d=""
    # 测试模式或桩环境变量启用时顺序探测，避免子 shell 桩隔离与系统 fork 开销
    if [ "${XMG_TEST_MODE:-0}" = "1" ] || [ -n "${XMG_MOCK_REALITY_PROBE_POOL:-}" ]; then
        for d in "${pool[@]}"; do
            _xmg_proxy_reality_probe_one_line "$d" "$region_key"
        done
        return 0
    fi

    # 生产模式：受控并发（最多 4 个后台探针写入独立临时文件后汇总）
    local tmp_dir=""
    tmp_dir="$(mktemp -d 2>/dev/null || true)"
    if [ -z "$tmp_dir" ] || [ ! -d "$tmp_dir" ]; then
        for d in "${pool[@]}"; do
            _xmg_proxy_reality_probe_one_line "$d" "$region_key"
        done
        return 0
    fi

    local -a pids=()
    local idx=0
    for d in "${pool[@]}"; do
        (
            _xmg_proxy_reality_probe_one_line "$d" "$region_key" > "$tmp_dir/$idx.out" 2>/dev/null || true
        ) &
        pids+=("$!")
        idx=$((idx + 1))
        if [ "${#pids[@]}" -ge 4 ]; then
            local _pid=""
            for _pid in "${pids[@]}"; do
                wait "$_pid" 2>/dev/null || true
            done
            pids=()
        fi
    done
    local _pid=""
    for _pid in "${pids[@]}"; do
        wait "$_pid" 2>/dev/null || true
    done

    local i=0 _out_line=""
    for ((i = 0; i < idx; i++)); do
        if [ -r "$tmp_dir/$i.out" ]; then
            IFS= read -r _out_line < "$tmp_dir/$i.out" || true
            [ -n "$_out_line" ] && printf '%s\n' "$_out_line"
        fi
    done
    rm -rf "$tmp_dir" 2>/dev/null || true
    return 0
}

_xmg_proxy_reality_pick_from_pool_probe() {
    local rk="$1" vps_cc="${2:-}"
    vps_cc="${vps_cc//[[:space:]]/}"
    vps_cc="${vps_cc^^}"
    [ -n "$vps_cc" ] || vps_cc="$rk"

    local best_country="" best_country_ms=999999
    local best_region="" best_region_ms=999999
    local best_pool="" best_pool_ms=999999
    local _line="" d="" ok="" ms="" cc="" reason="" d_low="" cc_up="" cc_reg=""
    while IFS= read -r _line; do
        [ -n "$_line" ] || continue
        IFS='|' read -r d ok ms cc reason <<< "$_line"
        [ -n "$d" ] || continue
        d_low="${d,,}"
        d_low="${d_low%.}"
        [ -z "${_excl_map[$d_low]+set}" ] || continue
        [ "$ok" = "1" ] || continue
        cc_up="${cc//[[:space:]]/}"
        cc_up="${cc_up^^}"
        [ "$cc_up" = "CN" ] && continue
        [[ "$ms" =~ ^[0-9]+$ ]] || ms=999998

        if [ -n "$vps_cc" ] && [ "$cc_up" = "$vps_cc" ] && [ "$ms" -lt "$best_country_ms" ]; then
            best_country_ms="$ms"
            best_country="$d"
        fi
        cc_reg="$(_xmg_proxy_reality_region_key "$cc_up")"
        if [ "$cc_reg" = "$rk" ] && [ "$ms" -lt "$best_region_ms" ]; then
            best_region_ms="$ms"
            best_region="$d"
        fi
        if [ "$ms" -lt "$best_pool_ms" ]; then
            best_pool_ms="$ms"
            best_pool="$d"
        fi
    done < <(xmg_proxy_reality_probe_pool "$rk")
    if [ -n "$best_country" ]; then
        printf '%s\n' "$best_country"
        return 0
    elif [ -n "$best_region" ]; then
        printf '%s\n' "$best_region"
        return 0
    elif [ -n "$best_pool" ]; then
        printf '%s\n' "$best_pool"
        return 0
    fi
    return 1
}

# ===== REALITY 伪装目标按地区自动优选（JP/SG/HK 独立池，其他统一 US 通用池；无 CDN / 大流量 / 官方合规） =====
xmg_proxy_reality_auto_target() {
    local region_override="${1:-}" exclude_csv="${2:-}"
    if [ -n "${XMG_MOCK_REALITY_AUTO_TARGET:-}" ]; then
        printf '%s\n' "$XMG_MOCK_REALITY_AUTO_TARGET"
        return 0
    fi

    local vps_cc="" region_key=""
    if [ -n "$region_override" ]; then
        region_key="$(_xmg_proxy_reality_region_key "$region_override")"
        local _rov_trim="${region_override//[[:space:]]/}"
        if [[ "$_rov_trim" =~ ^[A-Za-z]{2}$ ]]; then
            vps_cc="${_rov_trim^^}"
        else
            vps_cc="$region_key"
        fi
    else
        if [ -z "${XMG_NET_IPV4:-}" ] || [ -z "${XMG_NET_IPV6:-}" ]; then
            if declare -F xmg_detect_network >/dev/null 2>&1; then
                xmg_detect_network >/dev/null 2>&1 || true
            fi
        fi
        vps_cc="$(_xmg_proxy_ip_country "")"
        region_key="$(_xmg_proxy_reality_region_key "$vps_cc")"
    fi

    # 解析逗号分隔排除列表（忽略空白、大小写归一）
    local -A _excl_map=()
    if [ -n "$exclude_csv" ]; then
        local -a _excl_items=()
        local _ei=""
        IFS=',' read -r -a _excl_items <<< "$exclude_csv"
        for _ei in "${_excl_items[@]}"; do
            _ei="${_ei%%:*}"
            _ei="${_ei#"${_ei%%[![:space:]]*}"}"
            _ei="${_ei%"${_ei##*[![:space:]]}"}"
            _ei="${_ei,,}"
            _ei="${_ei%.}"
            [ -n "$_ei" ] && _excl_map["$_ei"]=1
        done
    fi

    # 构造后备地区优先级列表：非 US 优先降级 US，再试其余地区池；US 则依次试 JP/SG/HK
    local -a region_order=("$region_key")
    local _r=""
    if [ "$region_key" != "US" ]; then
        region_order+=("US")
    fi
    for _r in JP SG HK; do
        [ "$_r" = "$region_key" ] && continue
        region_order+=("$_r")
    done

    # 计算首个未被排除的静态兜底域名（优先本区，其次后备地区，最终保底 mirrors.ocf.berkeley.edu）
    local fallback_default="" first_raw="" _p_line="" _d_low=""
    for _r in "${region_order[@]}"; do
        while IFS= read -r _p_line; do
            [ -n "$_p_line" ] || continue
            [ -z "$first_raw" ] && first_raw="$_p_line"
            _d_low="${_p_line,,}"
            _d_low="${_d_low%.}"
            if [ -z "${_excl_map[$_d_low]+set}" ]; then
                fallback_default="$_p_line"
                break 2
            fi
        done < <(_xmg_proxy_reality_pool_for_region "$_r")
    done
    [ -n "$fallback_default" ] || fallback_default="${first_raw:-mirrors.ocf.berkeley.edu}"

    # 测试模式下（未注入探针池桩）不发起外网探测，直接返回首个未被排除的候选
    if [ "${XMG_TEST_MODE:-0}" = "1" ] && [ -z "${XMG_MOCK_REALITY_PROBE_POOL:-}" ]; then
        printf '%s\n' "$fallback_default"
        return 0
    fi

    local _picked=""
    for _r in "${region_order[@]}"; do
        if _picked="$(_xmg_proxy_reality_pick_from_pool_probe "$_r" "$vps_cc")" && [ -n "$_picked" ]; then
            printf '%s\n' "$_picked"
            return 0
        fi
    done

    xmg_warn "所有地区 REALITY 候选源探测均不可用，回退至静态兜底域名: $fallback_default"
    printf '%s\n' "$fallback_default"
    return 0
}

# 单域名 REALITY 合规性与连通性验真（只读）
# 返回: 0 合规，1 不合规
xmg_proxy_reality_check_domain() {
    local raw="${1:-}" d=""
    d="${raw#"${raw%%[![:space:]]*}"}"
    d="${d%"${d##*[![:space:]]}"}"
    d="${d%.}"

    if [ -z "$d" ]; then
        printf '域名检测: (空) -> 不合规\n'
        printf '  详情: 未提供待检测域名\n'
        return 1
    fi

    if [[ "$d" == *..* ]] || [[ "$d" != *.* ]] || [[ ! "$d" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
        printf '域名检测: %s -> 不合规 (格式非法)\n' "$d"
        printf '  详情: 请提供不含协议头、端口与路径的有效域名（如 ftp.riken.jp）\n'
        return 1
    fi

    if _xmg_proxy_reality_is_gfw_blocked_domain "$d"; then
        printf '域名检测: %s -> 不合规 (gfw_blocked)\n' "$d"
        printf '  详情: 命中中国大陆常见被墙/GFW SNI 阻断黑名单，ClientHello 明文 SNI 会被 RST 阻断\n'
        return 1
    fi

    if _xmg_proxy_reality_is_cn_domain "$d"; then
        printf '域名检测: %s -> 不合规 (cn_domestic)\n' "$d"
        printf '  详情: .cn 域名违反 REALITY 官方「国外网站 / 禁止回国流量」最低标准，禁止作为伪装目标\n'
        return 1
    fi

    if [ -n "${XMG_MOCK_REALITY_CHECK_FAIL:-}" ] && [ "${XMG_MOCK_REALITY_CHECK_FAIL}" != "0" ]; then
        printf '域名检测: %s -> 不合规 (模拟验真失败: %s)\n' "$d" "$XMG_MOCK_REALITY_CHECK_FAIL"
        printf '  详情: 目标未通过 TLSv1.3 / HTTP/2 / 无共享 CDN 校验\n'
        return 1
    fi

    local traffic_msg=""
    traffic_msg="$(_xmg_proxy_reality_traffic_profile "$d" 2>/dev/null || true)"

    if [ "${XMG_TEST_MODE:-0}" = "1" ] && [ "${XMG_ALLOW_TEST_PROBE:-0}" != "1" ]; then
        printf '域名检测: %s -> 合规 (测试模式跳过外网探测；格式、GFW 与 .cn 校验通过)\n' "$d"
        printf '  流量特征: %s\n' "${traffic_msg:-未知}"
        return 0
    fi

    local probe_out=""
    _XMG_LAST_PROBE_IP=""
    _XMG_LAST_PROBE_CC=""
    _XMG_LAST_PROBE_ORG=""
    if probe_out="$(_xmg_proxy_reality_probe_domain "$d" 2>/dev/null)" && [ -n "$probe_out" ]; then
        local ms="" rip="" has_ocsp="" cc="" vps_cc="" vps_reg="" dst_reg="" reg_match="" ocsp_txt=""
        IFS='|' read -r ms rip has_ocsp <<< "$probe_out"
        [ "$has_ocsp" = "1" ] || has_ocsp="0"
        if [ -n "$rip" ]; then
            if [ "${_XMG_LAST_PROBE_IP:-}" = "$rip" ] && [ -n "${_XMG_LAST_PROBE_CC:-}" ]; then
                cc="$_XMG_LAST_PROBE_CC"
            else
                cc="$(_xmg_proxy_ip_country "$rip" 2>/dev/null || true)"
            fi
        fi
        vps_cc="$(_xmg_proxy_ip_country "" 2>/dev/null || true)"
        if [ -z "$cc" ] || [ -z "$vps_cc" ]; then
            reg_match="未知 (本机:${vps_cc:-unknown} / 目标:${cc:-unknown})"
        else
            vps_reg="$(_xmg_proxy_reality_region_key "$vps_cc")"
            dst_reg="$(_xmg_proxy_reality_region_key "$cc")"
            if [ "$cc" = "$vps_cc" ]; then
                reg_match="同国一致 (VPS=${vps_cc} / 目标=${cc})"
            elif [ "$dst_reg" = "$vps_reg" ]; then
                reg_match="同区匹配 (VPS=${vps_cc}->${vps_reg} / 目标=${cc}->${dst_reg})"
            else
                reg_match="跨区不一致 (VPS=${vps_cc}->${vps_reg} / 目标=${cc}->${dst_reg})"
            fi
        fi
        if [ "$has_ocsp" = "1" ]; then
            ocsp_txt="支持 OCSP Stapling (加分项)"
        else
            ocsp_txt="未检测到 OCSP Stapling (可选, 不影响合规)"
        fi
        printf '域名检测: %s -> 合规 (TLSv1.3 + HTTP/2 + X25519 + HTTP 2xx + 非 CN + 无共享 CDN)\n' "$d"
        printf '  延迟: %sms | 解析IP: %s | 地区: %s | 地区匹配度: %s\n' "${ms:-0}" "${rip:-unknown}" "${cc:-unknown}" "$reg_match"
        printf '  OCSP Stapling: %s\n' "$ocsp_txt"
        printf '  流量特征: %s\n' "${traffic_msg:-未知}"
        return 0
    fi

    local reason=""
    reason="$(_xmg_proxy_reality_probe_reason "$d" 2>/dev/null || printf 'timeout\n')"
    [ -n "$reason" ] || reason="timeout"
    printf '域名检测: %s -> 不合规 (%s)\n' "$d" "$reason"
    case "$reason" in
        gfw_blocked)      printf '  详情: 命中被墙高危/GFW SNI 阻断黑名单\n' ;;
        cn_domestic)      printf '  详情: 域名或解析 IP 归属中国大陆 (CN)，违反 REALITY 官方「国外网站 / 禁止回国流量」最低标准\n' ;;
        cdn)              printf '  详情: 检测到共享 CDN 特征（响应头 / ASN-Org / DNS CNAME），不符合无 CDN 要求\n' ;;
        redirect_or_http) printf '  详情: HTTP 状态码非 2xx（存在跳转或错误响应，不符合 REALITY 官方非跳转建议）\n' ;;
        no_tls13_h2)      printf '  详情: 未满足 TLSv1.3 + HTTP/2 (h2) + X25519 + 有效短证书链(<=3层) 标准\n' ;;
        *)                printf '  详情: 连接超时或 TLS 握手不可达\n' ;;
    esac
    return 1
}

# CLI 子命令: xmg proxy reality-sni <list|next|set|check> [选项]
# 退出码: 0 成功 / 1 check 不合规 / 2 参数或状态保护校验失败（未修改现网）
xmg_proxy_reality_sni_cli() {
    local sub="${1:-list}"
    if [ "$#" -gt 0 ]; then
        shift
    fi

    case "$sub" in
        -h|--help|help)
            cat <<'EOF'
用法:
  xmg proxy reality-sni list [--region JP|SG|HK|US]
  xmg proxy reality-sni next [--region JP|SG|HK|US] [--enable]
  xmg proxy reality-sni set <domain|auto> [--dest <host:port>] [--region JP|SG|HK|US] [--force] [--enable]
  xmg proxy reality-sni check <domain>
EOF
            return 0
            ;;
        list)
            local region_opt=""
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    --region)
                        [ "$#" -ge 2 ] || { xmg_error "--region 缺少参数"; return 2; }
                        region_opt="$2"
                        shift 2
                        ;;
                    --region=*)
                        region_opt="${1#*=}"
                        shift
                        ;;
                    *)
                        xmg_error "未知参数: $1"
                        return 2
                        ;;
                esac
            done
            declare -F xmg_state_load >/dev/null 2>&1 && { xmg_state_load >/dev/null 2>&1 || true; }
            local cur_sni="" cur_primary="" eff_region="" vps_cc=""
            cur_sni="$(xmg_state_get PROXY_REALITY_SNI "")"
            cur_primary="${cur_sni%%,*}"
            cur_primary="${cur_primary#"${cur_primary%%[![:space:]]*}"}"
            cur_primary="${cur_primary%"${cur_primary##*[![:space:]]}"}"
            if [ -n "$region_opt" ]; then
                eff_region="$(_xmg_proxy_reality_region_key "$region_opt")"
            else
                vps_cc="$(_xmg_proxy_ip_country "")"
                eff_region="$(_xmg_proxy_reality_region_key "$vps_cc")"
            fi
            printf 'REALITY 候选源测速池 (地区: %s | 当前 SNI: %s):\n' "$eff_region" "${cur_sni:-未设置}"
            local idx=0 _line="" d="" ok="" ms="" cc="" reason="" mark="" status_txt=""
            while IFS= read -r _line; do
                [ -n "$_line" ] || continue
                idx=$((idx + 1))
                IFS='|' read -r d ok ms cc reason <<< "$_line"
                mark=""
                [ "${d,,}" = "${cur_primary,,}" ] && mark=" [当前]"
                if [ "$ok" = "1" ]; then
                    status_txt="可用 (${ms}ms)"
                else
                    status_txt="不可用 (${reason:-timeout})"
                fi
                printf '  %d) %-28s | %-18s | 地区:%s%s\n' "$idx" "$d" "$status_txt" "${cc:-$eff_region}" "$mark"
            done < <(xmg_proxy_reality_probe_pool "$eff_region")
            return 0
            ;;
        check)
            local target=""
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    -*)
                        xmg_error "未知参数: $1"
                        return 2
                        ;;
                    *)
                        if [ -z "$target" ]; then
                            target="$1"
                        else
                            xmg_error "多余参数: $1"
                            return 2
                        fi
                        shift
                        ;;
                esac
            done
            if [ -z "$target" ]; then
                xmg_error "用法: xmg proxy reality-sni check <domain>"
                return 2
            fi
            local _chk_rc=0
            xmg_proxy_reality_check_domain "$target" || _chk_rc=$?
            return "$_chk_rc"
            ;;
        next)
            local region_opt="" enable_flag=0
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    --region)
                        [ "$#" -ge 2 ] || { xmg_error "--region 缺少参数"; return 2; }
                        region_opt="$2"
                        shift 2
                        ;;
                    --region=*)
                        region_opt="${1#*=}"
                        shift
                        ;;
                    --enable)
                        enable_flag=1
                        shift
                        ;;
                    *)
                        xmg_error "未知参数: $1"
                        return 2
                        ;;
                esac
            done
            declare -F xmg_state_load >/dev/null 2>&1 && { xmg_state_load >/dev/null 2>&1 || true; }
            if [ "$(xmg_state_get PROXY_REALITY_ENABLED 0)" != "1" ] && [ "$enable_flag" -ne 1 ]; then
                xmg_error "REALITY 尚未启用；请先执行 xmg proxy apply --reality on，或附加 --enable 参数"
                return 2
            fi
            local cur_sni="" new_sni="" _apply_rc=0
            cur_sni="$(xmg_state_get PROXY_REALITY_SNI "")"
            new_sni="$(xmg_proxy_reality_auto_target "$region_opt" "$cur_sni")"
            if [ -z "$new_sni" ]; then
                xmg_error "未能选出可用的 REALITY 替代域名"
                return 4
            fi
            xmg_proxy_apply --reality on --reality-sni "$new_sni" || _apply_rc=$?
            [ "$_apply_rc" -eq 0 ] || return "$_apply_rc"
            xmg_proxy_reality_link || true
            return 0
            ;;
        set)
            local target="" dest_opt="" region_opt="" force_flag=0 enable_flag=0
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    --dest)
                        [ "$#" -ge 2 ] || { xmg_error "--dest 缺少参数"; return 2; }
                        dest_opt="$2"
                        shift 2
                        ;;
                    --dest=*)
                        dest_opt="${1#*=}"
                        shift
                        ;;
                    --region)
                        [ "$#" -ge 2 ] || { xmg_error "--region 缺少参数"; return 2; }
                        region_opt="$2"
                        shift 2
                        ;;
                    --region=*)
                        region_opt="${1#*=}"
                        shift
                        ;;
                    --force)
                        force_flag=1
                        shift
                        ;;
                    --enable)
                        enable_flag=1
                        shift
                        ;;
                    -*)
                        xmg_error "未知参数: $1"
                        return 2
                        ;;
                    *)
                        if [ -z "$target" ]; then
                            target="$1"
                        else
                            xmg_error "多余参数: $1"
                            return 2
                        fi
                        shift
                        ;;
                esac
            done
            if [ -z "$target" ]; then
                xmg_error "用法: xmg proxy reality-sni set <domain|auto> [--dest <host:port>] [--force] [--enable]"
                return 2
            fi
            declare -F xmg_state_load >/dev/null 2>&1 && { xmg_state_load >/dev/null 2>&1 || true; }
            if [ "$(xmg_state_get PROXY_REALITY_ENABLED 0)" != "1" ] && [ "$enable_flag" -ne 1 ]; then
                xmg_error "REALITY 尚未启用；请先执行 xmg proxy apply --reality on，或附加 --enable 参数"
                return 2
            fi
            local new_sni=""
            if [ "$target" = "auto" ]; then
                new_sni="$(xmg_proxy_reality_auto_target "$region_opt" "")"
            else
                local -a _sni_parts=()
                local _sp="" _chk_failed=0
                IFS=',' read -r -a _sni_parts <<< "$target"
                [ "${#_sni_parts[@]}" -gt 0 ] || _chk_failed=1
                for _sp in "${_sni_parts[@]}"; do
                    _sp="${_sp#"${_sp%%[![:space:]]*}"}"
                    _sp="${_sp%"${_sp##*[![:space:]]}"}"
                    if ! xmg_proxy_reality_check_domain "$_sp"; then
                        _chk_failed=1
                        break
                    fi
                done
                if [ "$_chk_failed" -eq 1 ]; then
                    if [ "$force_flag" -ne 1 ]; then
                        xmg_error "域名 $target 未通过 REALITY 合规/连通性校验，已拒绝切换（未修改现网配置）；若确认仍要使用请加 --force"
                        return 2
                    fi
                    xmg_warn "风险提示: 已使用 --force 强制覆盖 REALITY 域名为 $target（可能影响客户端连通性）"
                fi
                new_sni="$target"
            fi

            local -a apply_args=(--reality on --reality-sni "$new_sni")
            if [ -n "$dest_opt" ]; then
                apply_args+=(--reality-dest "$dest_opt")
            fi
            local _apply_rc=0
            xmg_proxy_apply "${apply_args[@]}" || _apply_rc=$?
            [ "$_apply_rc" -eq 0 ] || return "$_apply_rc"
            xmg_proxy_reality_link || true
            return 0
            ;;
        *)
            xmg_error "未知的 reality-sni 子命令: $sub（可用: list|next|set|check）"
            return 2
            ;;
    esac
}

# ===== 懒加载辅助（不静态引入 common / system / firewall，兼容孤立单测） =====
_xmg_proxy_load_common_lib() {
    declare -F xmg_ui_prompt_input >/dev/null 2>&1 && return 0
    local _self_dir="${BASH_SOURCE[0]%/*}"
    [ "$_self_dir" != "${BASH_SOURCE[0]}" ] || _self_dir="."
    local _f=""
    for _f in "$_self_dir/common.sh" "${XMG_LIB_DIR:-$XMG_HOME/lib}/common.sh"; do
        if [ -r "$_f" ]; then
            # shellcheck source=/dev/null
            source "$_f" >/dev/null 2>&1 || true
            declare -F xmg_ui_prompt_input >/dev/null 2>&1 && return 0
        fi
    done
    return 1
}

_xmg_proxy_load_system_lib() {
    declare -F xmg_proc_port_listening >/dev/null 2>&1 && return 0
    local _self_dir="${BASH_SOURCE[0]%/*}"
    [ "$_self_dir" != "${BASH_SOURCE[0]}" ] || _self_dir="."
    local _f=""
    for _f in "$_self_dir/system.sh" "${XMG_LIB_DIR:-$XMG_HOME/lib}/system.sh"; do
        if [ -r "$_f" ]; then
            # shellcheck source=/dev/null
            source "$_f" >/dev/null 2>&1 || true
            declare -F xmg_proc_port_listening >/dev/null 2>&1 && return 0
        fi
    done
    return 1
}

_xmg_proxy_load_firewall_lib() {
    declare -F xmg_firewall_missing_proxy_ports >/dev/null 2>&1 && return 0
    local _self_dir="${BASH_SOURCE[0]%/*}"
    [ "$_self_dir" != "${BASH_SOURCE[0]}" ] || _self_dir="."
    local _f=""
    for _f in "$_self_dir/firewall.sh" "${XMG_LIB_DIR:-$XMG_HOME/lib}/firewall.sh"; do
        if [ -r "$_f" ]; then
            # shellcheck source=/dev/null
            source "$_f" >/dev/null 2>&1 || true
            declare -F xmg_firewall_missing_proxy_ports >/dev/null 2>&1 && return 0
        fi
    done
    return 1
}

_xmg_proxy_ensure_state_loaded() {
    declare -F xmg_state_load >/dev/null 2>&1 || return 0
    if [ "${#XMG_STATE_STAGE[@]}" -eq 0 ]; then
        if [ -f "${XMG_STATE_FILE:-}" ] || [ "${#XMG_STATE[@]}" -eq 0 ]; then
            xmg_state_load >/dev/null 2>&1 || true
        fi
    fi
}

_xmg_proxy_pause() {
    if declare -F xmg_ui_has_interactive_tty >/dev/null 2>&1; then
        xmg_ui_has_interactive_tty || return 0
    elif [ ! -t 0 ] || [ ! -t 1 ]; then
        return 0
    fi
    if declare -F xmg_pause >/dev/null 2>&1; then
        xmg_pause
    fi
}

_xmg_proxy_port_listen_label() {
    local port="${1:-}"
    case "$port" in
        ''|*[!0-9]*)
            printf '[未知]'
            return 0
            ;;
    esac
    _xmg_proxy_load_system_lib >/dev/null 2>&1 || true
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

# ===== 紧凑代理状态表（零外网探测、绝不输出私钥/密码/长链接） =====
xmg_proxy_print_compact_table() {
    _xmg_proxy_ensure_state_loaded

    local r_on="" r_listen="" r_port="" r_sni="" r_ext="" r_st=""
    local v_on="" v_listen="" v_port="" v_dom="" v_src="" v_path="" v_ext="" v_st=""
    local s_on="" s_listen="" s_port="" s_user="" s_udp="" s_udp_txt="关" s_st=""
    local ss_on="" ss_listen="" ss_port="" ss_ext="" ss_st=""
    local g_ext="" pub_host=""

    g_ext="$(xmg_state_get PROXY_EXTERNAL_PORT "")"
    pub_host="$(xmg_state_get PROXY_PUBLIC_HOST "")"

    r_on="$(xmg_state_get PROXY_REALITY_ENABLED 0)"
    r_listen="$(xmg_state_get PROXY_REALITY_LISTEN "0.0.0.0")"
    r_port="$(xmg_state_get PROXY_REALITY_PORT "8443")"
    r_sni="$(xmg_state_get PROXY_REALITY_SNI "mirrors.ocf.berkeley.edu")"
    r_sni="${r_sni%%,*}"
    r_ext="$(xmg_state_get PROXY_REALITY_EXTERNAL_PORT "")"
    [ -n "$r_ext" ] || r_ext="$g_ext"

    v_on="$(xmg_state_get PROXY_VLESS_ENABLED 0)"
    v_listen="$(xmg_state_get PROXY_VLESS_LISTEN "0.0.0.0")"
    v_port="$(xmg_state_get PROXY_VLESS_PORT "443")"
    v_dom="$(xmg_state_get PROXY_VLESS_DOMAIN "")"
    v_src="$(xmg_state_get PROXY_VLESS_CERT_SOURCE "user")"
    v_path="$(xmg_state_get PROXY_VLESS_PATH "/")"
    v_ext="$(xmg_state_get PROXY_VLESS_EXTERNAL_PORT "")"
    [ -n "$v_ext" ] || v_ext="$g_ext"

    s_on="$(xmg_state_get PROXY_SOCKS_ENABLED 0)"
    ss_on="$(xmg_state_get PROXY_SS2022_ENABLED 0)"
    s_listen="$(xmg_state_get PROXY_SOCKS_LISTEN "0.0.0.0")"
    s_port="$(xmg_state_get PROXY_SOCKS_PORT "1080")"
    ss_listen="$(xmg_state_get PROXY_SS2022_LISTEN "0.0.0.0")"
    ss_port="$(xmg_state_get PROXY_SS2022_PORT "8388")"
    ss_ext="$(xmg_state_get PROXY_SS2022_EXTERNAL_PORT "")"
    [ -n "$ss_ext" ] || ss_ext="$g_ext"
    s_user="$(xmg_state_get PROXY_SOCKS_USER "")"
    s_udp="$(xmg_state_get PROXY_SOCKS_UDP 0)"
    [ "$s_udp" = "1" ] && s_udp_txt="开"

    printf '%s\n' "---------- 节点代理状态概览 ----------"
    if [ "$r_on" = "1" ]; then
        r_st="$(_xmg_proxy_port_listen_label "$r_port")"
        printf '  %-9s : 已启用 | %s:%s (外:%s) %s | SNI: %s | raw+Vision\n' \
            "REALITY" "$r_listen" "$r_port" "${r_ext:--}" "$r_st" "${r_sni:--}"
    else
        printf '  %-9s : 未启用\n' "REALITY"
    fi

    if [ "$v_on" = "1" ]; then
        v_st="$(_xmg_proxy_port_listen_label "$v_port")"
        printf '  %-9s : 已启用 | %s:%s (外:%s) %s | 域名: %s (%s) | path: %s\n' \
            "VLESS+TLS" "$v_listen" "$v_port" "${v_ext:--}" "$v_st" "${v_dom:--}" "$v_src" "$v_path"
    else
        printf '  %-9s : 未启用\n' "VLESS+TLS"
    fi

    if [ "$s_on" = "1" ]; then
        s_st="$(_xmg_proxy_port_listen_label "$s_port")"
        printf '  %-9s : 已启用 | %s:%s %s | 用户: %s | UDP: %s\n' \
            "SOCKS5" "$s_listen" "$s_port" "$s_st" "${s_user:--}" "$s_udp_txt"
    else
        printf '  %-9s : 未启用\n' "SOCKS5"
    fi

    if [ "$ss_on" = "1" ]; then
        ss_st="$(_xmg_proxy_port_listen_label "$ss_port")"
        printf '  %-9s : 已启用 | %s:%s (外:%s) %s\n' "SS 2022" "$ss_listen" "$ss_port" "${ss_ext:--}" "$ss_st"
    else
        printf '  %-9s : 未启用\n' "SS 2022"
    fi
    printf '  %-9s : %s\n' "公网地址" "${pub_host:-(自动探测)}"
    return 0
}

# ===== 汇总分享链接与客户端参数卡片（SOCKS5 密码严格脱敏为 ****） =====
xmg_proxy_links_summary() {
    local target="${1:-all}"
    case "$target" in
        all|reality|vless|socks|ss2022) ;;
        *)
            xmg_error "用法: xmg_proxy_links_summary [all|reality|vless|socks|ss2022]"
            return 2
            ;;
    esac

    _xmg_proxy_load_common_lib >/dev/null 2>&1 || true
    _xmg_proxy_ensure_state_loaded

    local r_on="" v_on="" s_on="" ss_on="" shown=0 any_err=0
    local -a qr_links=()
    r_on="$(xmg_state_get PROXY_REALITY_ENABLED 0)"
    v_on="$(xmg_state_get PROXY_VLESS_ENABLED 0)"
    s_on="$(xmg_state_get PROXY_SOCKS_ENABLED 0)"
    ss_on="$(xmg_state_get PROXY_SS2022_ENABLED 0)"

    if [ "$target" = "all" ] || [ "$target" = "reality" ]; then
        if [ "$r_on" = "1" ]; then
            local r_out="" _rl=""
            if r_out="$(xmg_proxy_reality_link)"; then
                printf '%s\n' "$r_out"
                shown=$((shown + 1))
                while IFS= read -r _rl; do
                    case "$_rl" in
                        vless://*|ss://*) qr_links+=("$_rl") ;;
                    esac
                done <<< "$r_out"
            else
                any_err=1
            fi
        elif [ "$target" = "reality" ]; then
            xmg_warn "REALITY 当前未启用"
            return 1
        fi
    fi

    if [ "$target" = "all" ] || [ "$target" = "vless" ]; then
        if [ "$v_on" = "1" ]; then
            local v_out="" _vl=""
            if [ "$shown" -gt 0 ]; then
                echo
            fi
            if v_out="$(xmg_proxy_vless_link)"; then
                printf '%s\n' "$v_out"
                shown=$((shown + 1))
                while IFS= read -r _vl; do
                    case "$_vl" in
                        vless://*|ss://*) qr_links+=("$_vl") ;;
                    esac
                done <<< "$v_out"
            else
                any_err=1
            fi
        elif [ "$target" = "vless" ]; then
            xmg_warn "VLESS + XHTTP + TLS 当前未启用"
            return 1
        fi
    fi

    if [ "$target" = "all" ] || [ "$target" = "ss2022" ]; then
        if [ "$ss_on" = "1" ]; then
            [ "$shown" -gt 0 ] && echo
            local ss_out="" _sl=""
            if ss_out="$(xmg_proxy_ss2022_link)"; then
                printf '%s\n' "$ss_out"
                shown=$((shown + 1))
                while IFS= read -r _sl; do
                    case "$_sl" in ss://*) qr_links+=("$_sl") ;; esac
                done <<< "$ss_out"
            else
                any_err=1
            fi
        elif [ "$target" = "ss2022" ]; then
            xmg_warn "SS 2022 当前未启用"
            return 1
        fi
    fi

    if [ "$target" = "all" ] || [ "$target" = "socks" ]; then
        if [ "$s_on" = "1" ]; then
            local s_listen="" s_port="" s_user="" s_pass="" s_udp="" s_udp_txt="关闭" s_host="" s_pass_mask=""
            s_listen="$(xmg_state_get PROXY_SOCKS_LISTEN "0.0.0.0")"
            s_port="$(xmg_state_get PROXY_SOCKS_PORT "1080")"
            s_user="$(xmg_state_get PROXY_SOCKS_USER "")"
            s_pass="$(xmg_state_get PROXY_SOCKS_PASS "")"
            s_udp="$(xmg_state_get PROXY_SOCKS_UDP 0)"
            [ "$s_udp" = "1" ] && s_udp_txt="开启"
            if [ -n "$s_pass" ]; then
                s_pass_mask="**** (已隐藏；如需查看明文请通过高级菜单导出 state.export.env)"
            else
                s_pass_mask="**** (未设置)"
            fi
            s_host="$s_listen"
            if [ "$s_listen" = "0.0.0.0" ] || [ "$s_listen" = "::" ]; then
                s_host="$(_xmg_proxy_server_host 2>/dev/null || printf '%s' "$s_listen")"
            fi
            if [ "$shown" -gt 0 ]; then
                echo
            fi
            printf '%s\n' "==================== SOCKS5 连接摘要 ===================="
            printf '协议类型 : SOCKS5 (用户名/密码认证)\n'
            printf '监听地址 : %s:%s\n' "$s_listen" "$s_port"
            printf '连接地址 : %s:%s\n' "$s_host" "$s_port"
            printf '用户名   : %s\n' "${s_user:-(未设置)}"
            printf '密码     : %s\n' "$s_pass_mask"
            printf 'UDP 转发 : %s\n' "$s_udp_txt"
            printf '%s\n' "==========================================================="
            shown=$((shown + 1))
        elif [ "$target" = "socks" ]; then
            xmg_warn "SOCKS5 当前未启用"
            return 1
        fi
    fi

    if [ "$shown" -eq 0 ]; then
        if [ "$any_err" -ne 0 ]; then
            return 1
        fi
        xmg_warn "当前尚未启用任何代理方案，请先在代理面板中配置启用。"
        return 0
    fi

    if [ "${#qr_links[@]}" -gt 0 ] && command -v qrencode >/dev/null 2>&1; then
        if declare -F xmg_ui_has_interactive_tty >/dev/null 2>&1 && xmg_ui_has_interactive_tty; then
            echo
            if xmg_ui_confirm "检测到 qrencode，是否在终端打印 ANSI 二维码?" N; then
                local _ql=""
                for _ql in "${qr_links[@]}"; do
                    printf '%s\n' "$_ql"
                    qrencode -t ANSIUTF8 "$_ql" 2>/dev/null || qrencode -t ANSI "$_ql" 2>/dev/null || true
                done
            fi
        fi
    fi

    [ "$any_err" -eq 0 ] || return 1
    return 0
}

# ===== 多代理端口冲突检测与空闲端口智能推荐 =====
_xmg_proxy_port_conflict_owner() {
    local port="${1:-}" ignore_proto="${2:-}"
    case "$port" in
        ''|*[!0-9]*) return 1 ;;
    esac

    if [ "$ignore_proto" != "reality" ] && [ "$(xmg_state_get PROXY_REALITY_ENABLED 0)" = "1" ]; then
        if [ "$(xmg_state_get PROXY_REALITY_PORT "")" = "$port" ]; then
            printf 'REALITY'
            return 0
        fi
    fi
    if [ "$ignore_proto" != "vless" ] && [ "$(xmg_state_get PROXY_VLESS_ENABLED 0)" = "1" ]; then
        if [ "$(xmg_state_get PROXY_VLESS_PORT "")" = "$port" ]; then
            printf 'VLESS'
            return 0
        fi
    fi
    if [ "$ignore_proto" != "socks" ] && [ "$(xmg_state_get PROXY_SOCKS_ENABLED 0)" = "1" ]; then
        if [ "$(xmg_state_get PROXY_SOCKS_PORT "")" = "$port" ]; then
            printf 'SOCKS5'
            return 0
        fi
    fi
    if [ "$ignore_proto" != "ss2022" ] && [ "$(xmg_state_get PROXY_SS2022_ENABLED 0)" = "1" ]; then
        if [ "$(xmg_state_get PROXY_SS2022_PORT "")" = "$port" ]; then
            printf 'SS2022'
            return 0
        fi
    fi
    return 1
}

xmg_proxy_suggest_free_port() {
    local pref="${1:-8443}" ignore_proto="${2:-}"
    _xmg_proxy_ensure_state_loaded

    case "$pref" in
        ''|*[!0-9]*) pref=8443 ;;
    esac
    if [ "${#pref}" -gt 5 ] || [ "$((10#$pref))" -lt 1 ] || [ "$((10#$pref))" -gt 65535 ]; then
        pref=8443
    else
        pref="$((10#$pref))"
    fi

    local -a cands=("$pref")
    case "$pref" in
        1080)
            cands+=(10808 10809 2080 8080 8443 9443)
            ;;
        8443)
            cands+=(2053 2083 2087 2096 9443 10443 443)
            ;;
        *)
            cands+=(8443 2053 2083 2087 2096 9443 10443 443)
            ;;
    esac

    local cand=""
    for cand in "${cands[@]}"; do
        if ! _xmg_proxy_port_conflict_owner "$cand" "$ignore_proto" >/dev/null 2>&1; then
            printf '%s\n' "$cand"
            return 0
        fi
    done

    cand=10000
    while [ "$cand" -le 65535 ]; do
        if ! _xmg_proxy_port_conflict_owner "$cand" "$ignore_proto" >/dev/null 2>&1; then
            printf '%s\n' "$cand"
            return 0
        fi
        cand=$((cand + 1))
    done

    printf '%s\n' "$pref"
    return 0
}

_xmg_proxy_read_port() {
    local _rp_var="$1"
    local _rp_prompt="${2:-监听端口}"
    local _rp_def="${3:-8443}"
    local _rp_ignore="${4:-}"
    local _rp_ans="" _rp_owner="" _rp_sug=""

    [[ "$_rp_var" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]] || return 1

    while true; do
        _rp_ans=""
        xmg_ui_prompt_input _rp_ans "$_rp_prompt" "$_rp_def" 0 || return 1
        if ! xmg_state_validate_port "$_rp_ans"; then
            continue
        fi
        while [ "${#_rp_ans}" -gt 1 ] && [ "${_rp_ans:0:1}" = "0" ]; do
            _rp_ans="${_rp_ans:1}"
        done
        _rp_owner="$(_xmg_proxy_port_conflict_owner "$_rp_ans" "$_rp_ignore" 2>/dev/null || true)"
        if [ -n "$_rp_owner" ]; then
            _rp_sug="$(xmg_proxy_suggest_free_port "$_rp_ans" "$_rp_ignore")"
            xmg_warn "端口冲突: 端口 $_rp_ans 已被 $_rp_owner 占用，请换用其他端口（推荐: $_rp_sug）"
            continue
        fi
        printf -v "$_rp_var" '%s' "$_rp_ans"
        return 0
    done
}

# ===== 防火墙多端口缺口联动提示 =====
_xmg_proxy_check_firewall_gap() {
    _xmg_proxy_load_common_lib >/dev/null 2>&1 || true
    _xmg_proxy_load_firewall_lib >/dev/null 2>&1 || true
    declare -F xmg_firewall_missing_proxy_ports >/dev/null 2>&1 || return 0

    local missing="" line="" list_inline=""
    missing="$(xmg_firewall_missing_proxy_ports 2>/dev/null || true)"
    [ -n "$missing" ] || return 0

    while IFS= read -r line; do
        [ -n "$line" ] || continue
        list_inline="${list_inline:+$list_inline, }$line"
    done <<< "$missing"
    [ -n "$list_inline" ] || return 0

    echo
    xmg_warn "检测到防火墙已启用，但以下已启用代理端口尚未放行: $list_inline"
    if xmg_ui_confirm "是否立即一键同步放行上述端口?" Y; then
        if declare -F xmg_firewall_allow_basic >/dev/null 2>&1; then
            xmg_firewall_allow_basic || xmg_warn "自动放行失败，请稍后手动执行: xmg firewall allow"
        else
            xmg_warn "未加载 xmg_firewall_allow_basic，请手动执行: xmg firewall allow"
        fi
    fi
    return 0
}

# ===== 节点代理管理主面板（紧凑状态表 + 6 项核心操作；须位于其他 *_menu 定义之前以便单遍扫描识别） =====
xmg_proxy_menu() {
    _xmg_proxy_load_common_lib >/dev/null 2>&1 || true
    declare -F xmg_state_init >/dev/null 2>&1 && xmg_state_init
    local choice=""
    while true; do
        xmg_ui_banner "节点代理管理" "多协议并行管理 | REALITY / VLESS Encryption + Vision + XHTTP/TLS / SS2022 / SOCKS5"
        xmg_proxy_print_compact_table
        echo
        echo "1. 查看分享链接与客户端参数"
        echo "2. 配置 / 修改 VLESS + REALITY (免证书)"
        echo "3. 更换 REALITY 伪装域名 (自动切换 / 测速挑源 / 手动验真)"
        echo "4. 配置 / 修改 VLESS Encryption + Vision + XHTTP + TLS"
        echo "5. 配置 / 修改 SOCKS5 代理"
        echo "6. 配置 / 修改 Shadowsocks 2022"
        echo "7. 停用与高级管理"
        echo "0. 返回"
        echo
        printf "请选择: "
        read -r choice || return 0

        case "$choice" in
            1)
                xmg_proxy_links_summary all || true
                _xmg_proxy_pause
                ;;
            2)
                if [ "$(xmg_state_get PROXY_REALITY_ENABLED 0)" = "1" ]; then
                    xmg_proxy_edit_reality || true
                else
                    xmg_proxy_reality_wizard || true
                    _xmg_proxy_pause
                fi
                ;;
            3)
                xmg_proxy_reality_domain_menu || true
                ;;
            4)
                if [ "$(xmg_state_get PROXY_VLESS_ENABLED 0)" = "1" ]; then
                    xmg_proxy_edit_vless || true
                else
                    xmg_proxy_vless_wizard || true
                    _xmg_proxy_pause
                fi
                ;;
            5)
                if [ "$(xmg_state_get PROXY_SOCKS_ENABLED 0)" = "1" ]; then
                    xmg_proxy_edit_socks || true
                else
                    xmg_proxy_socks_wizard || true
                    _xmg_proxy_pause
                fi
                ;;
            6)
                xmg_proxy_ss2022_wizard || true
                _xmg_proxy_pause
                ;;
            7)
                xmg_proxy_advanced_menu || true
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                _xmg_proxy_pause
                ;;
        esac
    done
}

# ===== REALITY 域名切换辅助与交互面板 =====
_xmg_proxy_reality_apply_sni() {
    local new_sni="${1:-}"
    [ -n "$new_sni" ] || return 1

    local cur_sni="" cur_dest="" cur_primary="" new_primary=""
    cur_sni="$(xmg_state_get PROXY_REALITY_SNI "")"
    cur_dest="$(xmg_state_get PROXY_REALITY_DEST "")"
    cur_primary="${cur_sni%%,*}"
    cur_primary="${cur_primary#"${cur_primary%%[![:space:]]*}"}"
    cur_primary="${cur_primary%"${cur_primary##*[![:space:]]}"}"

    new_primary="${new_sni%%,*}"
    new_primary="${new_primary#"${new_primary%%[![:space:]]*}"}"
    new_primary="${new_primary%"${new_primary##*[![:space:]]}"}"

    local -a apply_args=(--reality on --reality-sni "$new_sni")
    if _xmg_proxy_reality_should_sync_dest "$cur_dest" "$cur_primary"; then
        apply_args+=(--reality-dest "${new_primary}:443")
    else
        if xmg_ui_confirm "检测到当前回落目标为自定义 dest ($cur_dest)，是否同步更新为 ${new_primary}:443?" Y; then
            apply_args+=(--reality-dest "${new_primary}:443")
        fi
    fi

    if xmg_proxy_apply "${apply_args[@]}"; then
        xmg_info "REALITY 伪装域名已切换为: $new_sni (dest: $(xmg_state_get PROXY_REALITY_DEST ""))"
        xmg_info "请使用以下最新链接更新客户端节点配置:"
        xmg_proxy_reality_link || true
        _xmg_proxy_check_firewall_gap
        _xmg_proxy_pause
        return 0
    fi
    xmg_error "切换 REALITY 伪装域名失败"
    return 1
}

xmg_proxy_reality_domain_menu() {
    _xmg_proxy_load_common_lib >/dev/null 2>&1 || true
    _xmg_proxy_ensure_state_loaded

    if [ "$(xmg_state_get PROXY_REALITY_ENABLED 0)" != "1" ]; then
        xmg_warn "当前 REALITY 尚未启用。"
        if xmg_ui_confirm "是否立即进入配置并启用 REALITY?" Y; then
            local _wiz_rc=0
            xmg_proxy_reality_wizard || _wiz_rc=$?
            _xmg_proxy_pause
            return "$_wiz_rc"
        fi
        return 0
    fi

    local cur_region="" vps_cc=""
    vps_cc="$(_xmg_proxy_ip_country "" 2>/dev/null || true)"
    cur_region="$(_xmg_proxy_reality_region_key "$vps_cc")"

    local choice="" cur_sni="" cur_dest="" cur_primary=""
    while true; do
        cur_sni="$(xmg_state_get PROXY_REALITY_SNI "")"
        cur_dest="$(xmg_state_get PROXY_REALITY_DEST "")"
        cur_primary="${cur_sni%%,*}"
        cur_primary="${cur_primary#"${cur_primary%%[![:space:]]*}"}"
        cur_primary="${cur_primary%"${cur_primary##*[![:space:]]}"}"

        xmg_ui_banner "更换 REALITY 伪装域名" "无 CDN / 大流量独立源站闭环切换"
        printf '当前 SNI   : %s\n' "${cur_sni:-未设置}"
        printf '当前 dest  : %s\n' "${cur_dest:-未设置}"
        printf '测速地区池 : %s (按 g 切换 JP / SG / HK / US)\n' "$cur_region"
        echo
        echo " a) 一键切换至同区下一个可用源 (自动排除当前域名)"
        echo " t) 查看并测速候选池 (按序号选择即换)"
        echo " c) 手动输入自定义域名 (即时合规验真)"
        echo " g) 切换测速地区池 (JP / SG / HK / US)"
        echo " 0) 返回"
        echo
        printf '请选择 [a/t/c/g/0]: '
        read -r choice || return 0

        case "$choice" in
            a|A)
                local new_sni=""
                xmg_info "正在为地区 $cur_region 自动寻找下一个可用候选源 (排除: ${cur_sni:-无})..."
                new_sni="$(xmg_proxy_reality_auto_target "$cur_region" "$cur_sni" 2>/dev/null || true)"
                if [ -z "$new_sni" ]; then
                    xmg_warn "未能找到可用候选域名"
                    continue
                fi
                printf '推荐切换至: %s (dest: %s:443)\n' "$new_sni" "${new_sni%%,*}"
                if xmg_ui_confirm "确认应用新伪装域名 $new_sni?" Y; then
                    _xmg_proxy_reality_apply_sni "$new_sni" || true
                fi
                ;;
            t|T)
                local -a pool_domains=() pool_ok=() pool_reasons=()
                local idx=0 _line="" d="" ok="" ms="" cc="" reason="" mark="" status_txt=""
                printf '\n--- 地区 %s 候选池测速结果 ---\n' "$cur_region"
                while IFS= read -r _line; do
                    [ -n "$_line" ] || continue
                    IFS='|' read -r d ok ms cc reason <<< "$_line"
                    [ -n "$d" ] || continue
                    idx=$((idx + 1))
                    pool_domains+=("$d")
                    pool_ok+=("$ok")
                    pool_reasons+=("${reason:-timeout}")
                    mark=""
                    [ "${d,,}" = "${cur_primary,,}" ] && mark=" [当前]"
                    if [ "$ok" = "1" ]; then
                        status_txt="可用 (${ms}ms)"
                    else
                        status_txt="不可用 (${reason:-timeout})"
                    fi
                    printf '  %d) %-28s | %-18s | 地区:%s%s\n' "$idx" "$d" "$status_txt" "${cc:-$cur_region}" "$mark"
                done < <(xmg_proxy_reality_probe_pool "$cur_region")

                if [ "$idx" -eq 0 ]; then
                    xmg_warn "当前地区候选池为空"
                    continue
                fi

                local pick=""
                if xmg_ui_prompt_input pick "输入要切换的序号 (1-${idx})" "" 0; then
                    if [[ "$pick" =~ ^[0-9]+$ ]] && [ "${#pick}" -le 4 ] && [ "$((10#$pick))" -ge 1 ] && [ "$((10#$pick))" -le "$idx" ]; then
                        local pidx=$((10#$pick - 1))
                        local chosen="${pool_domains[$pidx]}"
                        if [ "${pool_ok[$pidx]}" = "1" ]; then
                            _xmg_proxy_reality_apply_sni "$chosen" || true
                        else
                            if xmg_ui_confirm "候选 $chosen 测速未通过 (${pool_reasons[$pidx]})，确认仍强制切换?" N; then
                                _xmg_proxy_reality_apply_sni "$chosen" || true
                            fi
                        fi
                    else
                        xmg_warn "无效序号: $pick"
                    fi
                fi
                ;;
            c|C)
                local custom_d="" fail_act=""
                while true; do
                    custom_d=""
                    xmg_ui_prompt_input custom_d "请输入自定义伪装域名 (如 ftp.riken.jp)" "" 0 || break
                    [ -n "$custom_d" ] || continue
                    if xmg_proxy_reality_check_domain "$custom_d"; then
                        if xmg_ui_confirm "域名 $custom_d 验真通过，是否立即切换应用?" Y; then
                            _xmg_proxy_reality_apply_sni "$custom_d" || true
                        fi
                        break
                    fi
                    echo
                    echo "该域名未通过 REALITY 合规/连通性校验："
                    echo "  [1] 重新输入域名"
                    echo "  [2] 查看当前地区推荐候选池 ($cur_region)"
                    echo "  [3] 我已知晓风险仍强制使用 ($custom_d)"
                    echo "  [0] 放弃返回"
                    printf "请选择 [1/2/3/0]: "
                    read -r fail_act || return 0
                    case "$fail_act" in
                        1)
                            continue
                            ;;
                        2)
                            local _p_line="" _pd="" _pok="" _pms="" _pcc="" _preason="" _pidx=0
                            echo
                            while IFS= read -r _p_line; do
                                [ -n "$_p_line" ] || continue
                                IFS='|' read -r _pd _pok _pms _pcc _preason <<< "$_p_line"
                                [ -n "$_pd" ] || continue
                                _pidx=$((_pidx + 1))
                                if [ "$_pok" = "1" ]; then
                                    printf '  %d) %-28s | 可用 (%sms) | 地区:%s\n' "$_pidx" "$_pd" "$_pms" "${_pcc:-$cur_region}"
                                else
                                    printf '  %d) %-28s | 不可用 (%s) | 地区:%s\n' "$_pidx" "$_pd" "${_preason:-timeout}" "${_pcc:-$cur_region}"
                                fi
                            done < <(xmg_proxy_reality_probe_pool "$cur_region")
                            continue
                            ;;
                        3)
                            xmg_warn "风险提示: 已强制使用未通过验真的伪装域名 $custom_d（可能影响客户端连通性）"
                            _xmg_proxy_reality_apply_sni "$custom_d" || true
                            break
                            ;;
                        *)
                            break
                            ;;
                    esac
                done
                ;;
            g|G)
                local new_reg=""
                if xmg_ui_prompt_input new_reg "请选择测速地区池 (JP / SG / HK / US)" "$cur_region" 0; then
                    cur_region="$(_xmg_proxy_reality_region_key "$new_reg")"
                    xmg_info "已切换测速地区池为: $cur_region"
                fi
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择: $choice"
                ;;
        esac
    done
}

# ===== 简化版首次配置向导（自动生成 UUID/密钥/默认项，仅确认核心参数） =====
# REALITY 不需要证书，只需伪装的 serverName + 回落目标 dest；密钥在 apply 时自动生成。
xmg_proxy_reality_wizard() {
    _xmg_proxy_load_common_lib >/dev/null 2>&1 || true
    _xmg_proxy_ensure_state_loaded

    xmg_ui_banner "配置 VLESS + RAW + REALITY + Vision (免证书)" "自动生成 UUID 与密钥对，3 步快速上线"
    xmg_info "REALITY 无需域名与证书；支持与 VLESS+TLS / SOCKS5 并行共存。"

    local cur_listen="" raw_port="" def_port="" r_port=""
    local def_sni="" r_sni="" r_dest="" r_uuid="" r_ext="" r_public=""
    local pub_edited=0 ext_edited=0

    cur_listen="$(xmg_state_get PROXY_REALITY_LISTEN "")"
    if [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; then
        if [ -z "$cur_listen" ] || [ "$cur_listen" = "0.0.0.0" ]; then
            cur_listen="::"
        fi
    fi
    [ -n "$cur_listen" ] || cur_listen="0.0.0.0"

    raw_port="$(xmg_state_get PROXY_REALITY_PORT "8443")"
    def_port="$(xmg_proxy_suggest_free_port "$raw_port" reality)"
    _xmg_proxy_read_port r_port "1/3 REALITY 监听端口" "$def_port" reality || return 0

    def_sni="$(xmg_state_get PROXY_REALITY_SNI "")"
    if [ -z "$def_sni" ] || { [ "$(xmg_state_get PROXY_REALITY_ENABLED 0)" != "1" ] && { [ "$def_sni" = "www.microsoft.com" ] || [ "$def_sni" = "mirrors.ocf.berkeley.edu" ]; }; }; then
        xmg_info "正在按本机地区自动测速优选无 CDN / 大流量 REALITY 伪装目标..."
        def_sni="$(xmg_proxy_reality_auto_target 2>/dev/null || printf 'mirrors.ocf.berkeley.edu\n')"
    fi
    xmg_ui_prompt_input r_sni "2/3 伪装域名 serverName (直接回车使用优选域名)" "$def_sni" 0 || return 0
    local r_first="${r_sni%%,*}"
    r_first="${r_first#"${r_first%%[![:space:]]*}"}"
    r_first="${r_first%"${r_first##*[![:space:]]}"}"
    r_dest="${r_first}:443"

    r_uuid="$(xmg_state_get PROXY_REALITY_UUID "")"
    [ -n "$r_uuid" ] || r_uuid="$(xmg_proxy_gen_uuid 2>/dev/null || true)"
    r_ext="$(xmg_state_get PROXY_REALITY_EXTERNAL_PORT "")"
    r_public="$(xmg_state_get PROXY_PUBLIC_HOST "")"

    if [ -z "${XMG_NET_NAT:-}" ] && [ "${XMG_TEST_MODE:-0}" != "1" ] && declare -F xmg_detect_network >/dev/null 2>&1; then
        xmg_detect_network >/dev/null 2>&1 || true
    fi
    if [ "${XMG_NET_NAT:-0}" = "1" ] || [ -n "$r_ext" ]; then
        if xmg_ui_prompt_input r_ext "NAT 外部映射端口 (直连留空, 输入 - 清空)" "$r_ext" 1; then
            ext_edited=1
        else
            return 0
        fi
        xmg_warn "提示: PROXY_PUBLIC_HOST 供 REALITY/直连节点使用；若 VLESS 走了 Cloudflare CDN，切勿把套了小黄云的 CDN 域名填入 PROXY_PUBLIC_HOST，否则会污染并行 REALITY 链接！"
        if xmg_ui_prompt_input r_public "公网直连地址 (IP 或直连域名, 输入 - 清空自动探测)" "$r_public" 1; then
            pub_edited=1
        else
            return 0
        fi
    else
        xmg_info "提示: 自动填充 监听=${cur_listen}, 传输=raw (flow: xtls-rprx-vision) (切勿把 Cloudflare 小黄云域名写入 PROXY_PUBLIC_HOST 以免污染 REALITY 链接)"
    fi

    if ! xmg_ui_confirm "3/3 确认立即应用并启用 REALITY (SNI: $r_sni, 端口: $r_port)?" Y; then
        return 0
    fi

    local -a apply_args=(
        --reality on
        --reality-port "$r_port"
        --reality-listen "$cur_listen"
        --reality-uuid "$r_uuid"
        --reality-sni "$r_sni"
        --reality-dest "$r_dest"
    )
    [ "$ext_edited" -eq 1 ] && apply_args+=(--reality-external-port "$r_ext")
    [ "$pub_edited" -eq 1 ] && apply_args+=(--public-host "$r_public")

    if ! xmg_proxy_apply "${apply_args[@]}"; then
        return 1
    fi

    echo
    xmg_proxy_reality_link 2>/dev/null || true
    _xmg_proxy_check_firewall_gap
    return 0
}

xmg_proxy_vless_wizard() {
    _xmg_proxy_load_common_lib >/dev/null 2>&1 || true
    _xmg_proxy_ensure_state_loaded

    xmg_ui_banner "配置 VLESS + XHTTP + TLS" "自动生成 UUID，3 步快速上线"

    local cur_listen="" raw_port="" def_port="" v_port=""
    local cur_domain="" v_domain="" cert_choice="" v_src="" v_cert="" v_key=""
    local v_uuid="" v_path="" v_mode="" v_ext="" v_ext_edited=0 pending_cert_action=""
    local v_encryption="" v_decryption="" _v_encryption_input="" _v_decryption_input=""
    local def_cf="${XMG_ACME_CERT_FILE:-$XMG_HOME/etc/xray/certs/fullchain.crt}"
    local def_kf="${XMG_ACME_KEY_FILE:-$XMG_HOME/etc/xray/certs/priv.key}"

    cur_listen="$(xmg_state_get PROXY_VLESS_LISTEN "")"
    if [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; then
        if [ -z "$cur_listen" ] || [ "$cur_listen" = "0.0.0.0" ]; then
            cur_listen="::"
        fi
    fi
    [ -n "$cur_listen" ] || cur_listen="0.0.0.0"

    raw_port="$(xmg_state_get PROXY_VLESS_PORT "443")"
    def_port="$(xmg_proxy_suggest_free_port "$raw_port" vless)"
    _xmg_proxy_read_port v_port "1/3 VLESS 监听端口" "$def_port" vless || return 0

    cur_domain="$(xmg_state_get PROXY_VLESS_DOMAIN "")"
    while true; do
        v_domain=""
        xmg_ui_prompt_input v_domain "2/3 绑定域名 (用于 SNI 与 CDN 回源)" "$cur_domain" 0 || return 0
        if [ -z "$v_domain" ]; then
            xmg_warn "域名不能为空"
            continue
        fi
        if [[ ! "$v_domain" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
            xmg_warn "域名格式非法: '$v_domain'"
            continue
        fi
        break
    done
    xmg_info "提示: $v_domain 仅写入 PROXY_VLESS_DOMAIN；若走了 Cloudflare CDN，切勿把套了小黄云的 CDN 域名填入全局 PROXY_PUBLIC_HOST，否则会污染并行 REALITY 节点地址！"

    # 先完成 VLESS Encryption/Decryption 询问，再执行任何证书签发或自签操作。
    # 用户可在此退出去运行 xray vlessenc，不留下证书副作用。
    v_encryption="$(xmg_state_get PROXY_VLESS_ENCRYPTION "")"
    v_decryption="$(xmg_state_get PROXY_VLESS_DECRYPTION "")"
    if [ -z "$v_encryption" ] || [ -z "$v_decryption" ]; then
        xmg_warn "请先在 VPS 执行 xray vlessenc，并分别粘贴客户端 encryption 和服务端 decryption。"
    fi
    xmg_ui_prompt_secret _v_encryption_input "客户端 encryption（xray vlessenc 输出）" "$([ -n "$v_encryption" ] && echo 1 || echo 0)" || return 0
    xmg_ui_prompt_secret _v_decryption_input "服务端 decryption（xray vlessenc 输出）" "$([ -n "$v_decryption" ] && echo 1 || echo 0)" || return 0
    [ -n "$_v_encryption_input" ] && v_encryption="$_v_encryption_input"
    [ -n "$_v_decryption_input" ] && v_decryption="$_v_decryption_input"

    v_cert="$(xmg_state_get PROXY_VLESS_CERT_FILE "")"
    v_key="$(xmg_state_get PROXY_VLESS_KEY_FILE "")"
    [ -n "$v_cert" ] || v_cert="$def_cf"
    [ -n "$v_key" ] || v_key="$def_kf"

    xmg_ui_prompt_input cert_choice "3/3 证书方式 [1=自签/现有证书(配合CF Full默认), 2=ACME正式证书]" "1" 0 || return 0
    if [ "$cert_choice" = "2" ]; then
        v_src="acme"
        v_cert="$XMG_ACME_CERT_FILE"
        v_key="$XMG_ACME_KEY_FILE"
        if [ "${XMG_TEST_MODE:-0}" != "1" ] && { [ ! -f "$v_cert" ] || [ ! -f "$v_key" ]; }; then
            pending_cert_action="acme"
        fi
    else
        v_src="user"
        if [ ! -f "$v_cert" ] || [ ! -f "$v_key" ]; then
            pending_cert_action="self_sign"
        fi
    fi

    v_ext="$(xmg_state_get PROXY_VLESS_EXTERNAL_PORT "")"
    if [ -z "${XMG_NET_NAT:-}" ] && [ "${XMG_TEST_MODE:-0}" != "1" ] && declare -F xmg_detect_network >/dev/null 2>&1; then
        xmg_detect_network >/dev/null 2>&1 || true
    fi
    if [ "${XMG_NET_NAT:-0}" = "1" ] || [ -n "$v_ext" ]; then
        if xmg_ui_prompt_input v_ext "NAT 外部映射端口 (直连留空, 输入 - 清空)" "$v_ext" 1; then
            v_ext_edited=1
        else
            return 0
        fi
    fi

    if [ "$pending_cert_action" = "acme" ]; then
        if XMG_PROXY_TXN=1 xmg_proxy_acme_issue "$v_domain"; then
            [ -n "${XMG_STATE_STAGE[PROXY_VLESS_CERT_FILE]+set}" ] && v_cert="${XMG_STATE_STAGE[PROXY_VLESS_CERT_FILE]}"
            [ -n "${XMG_STATE_STAGE[PROXY_VLESS_KEY_FILE]+set}" ] && v_key="${XMG_STATE_STAGE[PROXY_VLESS_KEY_FILE]}"
            [ -n "${XMG_STATE_STAGE[PROXY_VLESS_CERT_SOURCE]+set}" ] && v_src="${XMG_STATE_STAGE[PROXY_VLESS_CERT_SOURCE]}"
        else
            declare -F xmg_state_stage_clear >/dev/null 2>&1 && xmg_state_stage_clear
            xmg_error "ACME 证书申请失败，未应用 VLESS 配置"
            return 1
        fi
        declare -F xmg_state_stage_clear >/dev/null 2>&1 && xmg_state_stage_clear
    elif [ "$pending_cert_action" = "self_sign" ]; then
        xmg_info "证书不存在，正在自动生成自签名证书 ($v_cert)..."
        if ! XMG_PROXY_TXN=1 xmg_proxy_self_sign_cert "$v_domain" "$v_cert" "$v_key"; then
            declare -F xmg_state_stage_clear >/dev/null 2>&1 && xmg_state_stage_clear
            xmg_error "自签证书生成失败，未应用 VLESS 配置"
            return 1
        fi
        declare -F xmg_state_stage_clear >/dev/null 2>&1 && xmg_state_stage_clear
    fi

    v_uuid="$(xmg_state_get PROXY_VLESS_UUID "")"
    [ -n "$v_uuid" ] || v_uuid="$(xmg_proxy_gen_uuid 2>/dev/null || true)"
    v_path="$(xmg_state_get PROXY_VLESS_PATH "/")"
    v_mode="$(xmg_state_get PROXY_VLESS_MODE "auto")"

    local -a apply_args=(
        --vless on
        --vless-port "$v_port"
        --vless-listen "$cur_listen"
        --vless-domain "$v_domain"
        --vless-uuid "$v_uuid"
        --vless-encryption "$v_encryption"
        --vless-decryption "$v_decryption"
        --vless-path "$v_path"
        --vless-mode "$v_mode"
        --vless-cert-source "$v_src"
        --vless-cert-file "$v_cert"
        --vless-key-file "$v_key"
    )
    [ "$v_ext_edited" -eq 1 ] && apply_args+=(--vless-external-port "$v_ext")

    if ! xmg_proxy_apply "${apply_args[@]}"; then
        return 1
    fi

    _xmg_proxy_cf_port_hint "$v_port"
    xmg_proxy_vless_link 2>/dev/null || true
    _xmg_proxy_check_firewall_gap
    return 0
}

xmg_proxy_ss2022_wizard() {
    _xmg_proxy_load_common_lib >/dev/null 2>&1 || true
    _xmg_proxy_ensure_state_loaded
    xmg_ui_banner "Shadowsocks 2022" "Xray 原生入站：2022-blake3-aes-128-gcm"
    if [ "${XMG_TEST_MODE:-0}" != "1" ] && declare -F xmg_detect_network >/dev/null 2>&1; then
        xmg_detect_network >/dev/null 2>&1 || true
    fi

    local port listen password external password_input=""
    port="$(xmg_state_get PROXY_SS2022_PORT 8388)"
    listen="$(xmg_state_get PROXY_SS2022_LISTEN "0.0.0.0")"
    if [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ] && [ "$listen" = "0.0.0.0" ]; then
        listen="::"
    fi
    password="$(xmg_state_get PROXY_SS2022_PASSWORD "")"
    external="$(xmg_state_get PROXY_SS2022_EXTERNAL_PORT "")"
    port="$(xmg_proxy_suggest_free_port "$port" ss2022)"
    _xmg_proxy_read_port port "SS 2022 监听端口" "$port" ss2022 || return 0
    if [ -z "$password" ]; then
        command -v openssl >/dev/null 2>&1 || { xmg_error "缺少 openssl，请先安装或手动通过 CLI 设置 SS2022 密钥"; return 1; }
        password="$(openssl rand -base64 16 2>/dev/null | tr -d '\r\n')"
    fi
    xmg_ui_prompt_secret password_input "SS2022 16 字节 Base64 密钥（留空保留当前）" 1 || return 0
    [ -n "$password_input" ] && password="$password_input"
    if [ "${XMG_NET_NAT:-0}" = "1" ] || [ -n "$external" ]; then
        xmg_ui_prompt_input external "NAT 外部映射端口（输入 - 清空）" "$external" 1 || return 0
        [ "$external" != "-" ] || external=""
    fi
    local -a args=(--ss2022 on --ss2022-port "$port" --ss2022-listen "$listen" --ss2022-password "$password" --ss2022-external-port "$external")
    xmg_proxy_apply "${args[@]}" || return $?
    xmg_proxy_ss2022_link || true
    _xmg_proxy_check_firewall_gap
}

xmg_proxy_socks_wizard() {
    _xmg_proxy_load_common_lib >/dev/null 2>&1 || true
    _xmg_proxy_ensure_state_loaded

    xmg_ui_banner "配置 SOCKS5 代理" "仅支持用户名密码认证"
    xmg_warn "SOCKS5 协议不对传输加密，公网使用仅提供访问控制，不提供保密性。"
    xmg_ui_confirm "确认继续配置 SOCKS5?" Y || return 0

    local cur_listen="" raw_port="" def_port="" s_port=""
    local cur_user="" s_user="" cur_pass="" s_pass="" has_pass=0 new_pass="" s_udp=""

    cur_listen="$(xmg_state_get PROXY_SOCKS_LISTEN "")"
    if [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; then
        if [ -z "$cur_listen" ] || [ "$cur_listen" = "0.0.0.0" ]; then
            cur_listen="::"
        fi
    fi
    [ -n "$cur_listen" ] || cur_listen="0.0.0.0"

    raw_port="$(xmg_state_get PROXY_SOCKS_PORT "1080")"
    def_port="$(xmg_proxy_suggest_free_port "$raw_port" socks)"
    _xmg_proxy_read_port s_port "1/3 SOCKS5 监听端口" "$def_port" socks || return 0

    cur_user="$(xmg_state_get PROXY_SOCKS_USER "")"
    while true; do
        s_user=""
        xmg_ui_prompt_input s_user "2/3 SOCKS5 用户名" "$cur_user" 0 || return 0
        if [ -z "$s_user" ]; then
            xmg_warn "用户名不能为空"
            continue
        fi
        break
    done

    cur_pass="$(xmg_state_get PROXY_SOCKS_PASS "")"
    [ -n "$cur_pass" ] && has_pass=1
    while true; do
        new_pass=""
        xmg_ui_prompt_secret new_pass "3/3 SOCKS5 密码(至少8位)" "$has_pass" || return 0
        if [ -z "$new_pass" ]; then
            if [ "$has_pass" -eq 1 ]; then
                s_pass="$cur_pass"
                break
            fi
            xmg_warn "首次启用 SOCKS5 时密码不能为空"
            continue
        fi
        if [ "${#new_pass}" -lt 8 ]; then
            xmg_warn "密码长度至少 8 位（当前 ${#new_pass} 位）"
            continue
        fi
        if [ "$new_pass" = "$s_user" ]; then
            xmg_warn "密码不能与用户名相同"
            continue
        fi
        s_pass="$new_pass"
        break
    done

    s_udp="$(xmg_state_get PROXY_SOCKS_UDP 0)"
    if ! xmg_proxy_apply \
        --socks on \
        --socks-port "$s_port" \
        --socks-listen "$cur_listen" \
        --socks-user "$s_user" \
        --socks-pass "$s_pass" \
        --socks-udp "$s_udp"; then
        return 1
    fi

    xmg_proxy_links_summary socks || true
    _xmg_proxy_check_firewall_gap
    return 0
}

# ===== 属性编辑卡片（已启用协议按号单项修改、实时防冲突、s 保存、d 停用、q 放弃） =====
xmg_proxy_edit_reality() {
    _xmg_proxy_load_common_lib >/dev/null 2>&1 || true
    _xmg_proxy_ensure_state_loaded

    local r_port="" r_listen="" r_sni="" r_dest="" r_uuid="" r_ext="" r_pub="" r_sid=""
    local pub_dirty=0 sid_dirty=0 choice=""
    r_port="$(xmg_state_get PROXY_REALITY_PORT "8443")"
    r_listen="$(xmg_state_get PROXY_REALITY_LISTEN "0.0.0.0")"
    r_sni="$(xmg_state_get PROXY_REALITY_SNI "mirrors.ocf.berkeley.edu")"
    r_dest="$(xmg_state_get PROXY_REALITY_DEST "${r_sni%%,*}:443")"
    r_uuid="$(xmg_state_get PROXY_REALITY_UUID "")"
    r_ext="$(xmg_state_get PROXY_REALITY_EXTERNAL_PORT "")"
    r_pub="$(xmg_state_get PROXY_PUBLIC_HOST "")"
    r_sid="$(xmg_state_get PROXY_REALITY_SHORT_ID "")"

    while true; do
        xmg_ui_banner "修改 REALITY (RAW + Vision) 配置" "输入序号修改单项，s 保存应用，d 停用，q 放弃"
        printf ' 1) 监听端口      : %s\n' "$r_port"
        printf ' 2) 监听地址      : %s\n' "$r_listen"
        printf ' 3) 伪装域名(SNI) : %s  [进入换域名面板]\n' "$r_sni"
        printf ' 4) 回落目标(dest): %s\n' "$r_dest"
        printf ' 5) UUID          : %s  (输入 new 自动重生成)\n' "${r_uuid:-(自动生成)}"
        printf ' 6) NAT 外部端口  : %s\n' "${r_ext:-(未设置)}"
        printf ' 7) 公网地址      : %s\n' "${r_pub:-(自动探测)}"
        printf ' 8) shortId       : %s\n' "${r_sid:-(未启用)}"
        echo "[s] 保存并应用变更   [d] 停用此协议   [0/q] 返回不保存"
        echo
        printf '请选择: '
        read -r choice || return 0

        case "$choice" in
            1)
                _xmg_proxy_read_port r_port "REALITY 监听端口" "$r_port" reality || true
                ;;
            2)
                xmg_ui_prompt_input r_listen "监听地址 (IPv4/IPv6)" "$r_listen" 0 || true
                ;;
            3)
                local before_sni="" before_dest="" after_sni="" after_dest=""
                before_sni="$(xmg_state_get PROXY_REALITY_SNI "")"
                before_dest="$(xmg_state_get PROXY_REALITY_DEST "")"
                xmg_proxy_reality_domain_menu || true
                after_sni="$(xmg_state_get PROXY_REALITY_SNI "")"
                after_dest="$(xmg_state_get PROXY_REALITY_DEST "")"
                if [ "$after_sni" != "$before_sni" ] || [ "$after_dest" != "$before_dest" ]; then
                    [ -n "$after_sni" ] && r_sni="$after_sni"
                    [ -n "$after_dest" ] && r_dest="$after_dest"
                fi
                ;;
            4)
                xmg_ui_prompt_input r_dest "回落目标 dest (host:port)" "$r_dest" 0 || true
                ;;
            5)
                local tmp_uuid=""
                if xmg_ui_prompt_input tmp_uuid "UUID (输入 new 自动重生成)" "$r_uuid" 0; then
                    if [ "$tmp_uuid" = "new" ] || [ "$tmp_uuid" = "NEW" ]; then
                        r_uuid="$(xmg_proxy_gen_uuid 2>/dev/null || printf '%s' "$r_uuid")"
                    else
                        r_uuid="$tmp_uuid"
                    fi
                fi
                ;;
            6)
                xmg_ui_prompt_input r_ext "NAT 外部映射端口 (输入 - 清空)" "$r_ext" 1 || true
                ;;
            7)
                xmg_warn "提示: PROXY_PUBLIC_HOST 供 REALITY/直连节点使用；若 VLESS 走了 Cloudflare CDN，切勿填入套了小黄云的 CDN 域名！"
                if xmg_ui_prompt_input r_pub "公网直连地址 (IP或直连域名, 输入 - 清空)" "$r_pub" 1; then
                    pub_dirty=1
                fi
                ;;
            8)
                if xmg_ui_prompt_input r_sid "shortId (2-16位偶数十六进制, 输入 - 清空)" "$r_sid" 1; then
                    sid_dirty=1
                fi
                ;;
            s|S)
                local -a apply_args=(
                    --reality on
                    --reality-port "$r_port"
                    --reality-listen "$r_listen"
                    --reality-sni "$r_sni"
                    --reality-dest "$r_dest"
                    --reality-uuid "$r_uuid"
                    --reality-external-port "$r_ext"
                )
                [ "$pub_dirty" -eq 1 ] && apply_args+=(--public-host "$r_pub")
                [ "$sid_dirty" -eq 1 ] && apply_args+=(--reality-sid "$r_sid")
                if xmg_proxy_apply "${apply_args[@]}"; then
                    xmg_info "REALITY 配置已保存并应用。"
                    xmg_proxy_reality_link 2>/dev/null || true
                    _xmg_proxy_check_firewall_gap
                    _xmg_proxy_pause
                    return 0
                fi
                xmg_warn "配置校验或应用失败，请根据上方报错继续调整或按 q 放弃。"
                _xmg_proxy_pause
                ;;
            d|D)
                if xmg_ui_confirm "确认停用 VLESS + RAW + REALITY + Vision (保留其余并行协议)?" N; then
                    if xmg_proxy_disable reality; then
                        _xmg_proxy_pause
                        return 0
                    fi
                fi
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择: $choice"
                ;;
        esac
    done
}

xmg_proxy_edit_vless() {
    _xmg_proxy_load_common_lib >/dev/null 2>&1 || true
    _xmg_proxy_ensure_state_loaded

    local v_port="" v_listen="" v_domain="" v_path="" v_mode="" v_uuid="" v_src="" v_cert="" v_key="" v_ext=""
    local v_encryption="" v_decryption="" _tmp_venc="" _tmp_vdec="" choice="" pending_cert_action=""
    v_port="$(xmg_state_get PROXY_VLESS_PORT "443")"
    v_listen="$(xmg_state_get PROXY_VLESS_LISTEN "0.0.0.0")"
    v_domain="$(xmg_state_get PROXY_VLESS_DOMAIN "")"
    v_path="$(xmg_state_get PROXY_VLESS_PATH "/")"
    v_mode="$(xmg_state_get PROXY_VLESS_MODE "auto")"
    v_uuid="$(xmg_state_get PROXY_VLESS_UUID "")"
    v_src="$(xmg_state_get PROXY_VLESS_CERT_SOURCE "user")"
    v_cert="$(xmg_state_get PROXY_VLESS_CERT_FILE "")"
    v_key="$(xmg_state_get PROXY_VLESS_KEY_FILE "")"
    v_ext="$(xmg_state_get PROXY_VLESS_EXTERNAL_PORT "")"
    v_encryption="$(xmg_state_get PROXY_VLESS_ENCRYPTION "")"
    v_decryption="$(xmg_state_get PROXY_VLESS_DECRYPTION "")"

    while true; do
        xmg_ui_banner "修改 VLESS + XHTTP + TLS 配置" "输入序号修改单项，s 保存应用，d 停用，q 放弃"
        printf ' 1) 监听端口      : %s\n' "$v_port"
        printf ' 2) 监听地址      : %s\n' "$v_listen"
        printf ' 3) 绑定域名      : %s  (仅用于 VLESS SNI/CDN，不修改 PROXY_PUBLIC_HOST)\n' "${v_domain:-(未设置)}"
        printf ' 4) 传输路径(path): %s\n' "$v_path"
        printf ' 5) 传输模式(mode): %s\n' "$v_mode"
        printf ' 6) UUID          : %s  (输入 new 自动重生成)\n' "${v_uuid:-(自动生成)}"
        printf ' 7) Encryption     : %s (输入 vlessenc 生成的客户端值)\n' "${v_encryption:-(未设置)}"
        printf ' 8) Decryption     : %s (输入 vlessenc 生成的服务端值)\n' "${v_decryption:-(未设置)}"
        printf ' 9) 证书来源      : %s (cert: %s)\n' "$v_src" "${v_cert:-(默认)}"
        printf '10) NAT 外部端口  : %s\n' "${v_ext:-(未设置)}"
        echo "[s] 保存并应用变更   [d] 停用此协议   [0/q] 返回不保存"
        echo
        printf '请选择: '
        read -r choice || return 0

        case "$choice" in
            1)
                _xmg_proxy_read_port v_port "VLESS 监听端口" "$v_port" vless || true
                ;;
            2)
                xmg_ui_prompt_input v_listen "监听地址 (IPv4/IPv6)" "$v_listen" 0 || true
                ;;
            3)
                xmg_ui_prompt_input v_domain "绑定域名 (用于 SNI 与 CDN 回源)" "$v_domain" 0 || true
                ;;
            4)
                xmg_ui_prompt_input v_path "传输路径 path (以 / 开头)" "$v_path" 0 || true
                ;;
            5)
                xmg_ui_prompt_input v_mode "传输模式 (auto/packet-up/stream-up/stream-one)" "$v_mode" 0 || true
                ;;
            6)
                local tmp_vuuid=""
                if xmg_ui_prompt_input tmp_vuuid "UUID (输入 new 自动重生成)" "$v_uuid" 0; then
                    if [ "$tmp_vuuid" = "new" ] || [ "$tmp_vuuid" = "NEW" ]; then
                        v_uuid="$(xmg_proxy_gen_uuid 2>/dev/null || printf '%s' "$v_uuid")"
                    else
                        v_uuid="$tmp_vuuid"
                    fi
                fi
                ;;
            7)
                _tmp_venc=""
                if xmg_ui_prompt_secret _tmp_venc "客户端 encryption（xray vlessenc 输出；留空保持不变）" 1; then
                    [ -n "$_tmp_venc" ] && v_encryption="$_tmp_venc"
                fi
                ;;
            8)
                _tmp_vdec=""
                if xmg_ui_prompt_secret _tmp_vdec "服务端 decryption（xray vlessenc 输出；留空保持不变）" 1; then
                    [ -n "$_tmp_vdec" ] && v_decryption="$_tmp_vdec"
                fi
                ;;
            9)
                local tmp_src=""
                if xmg_ui_prompt_input tmp_src "证书来源 (user/acme)" "$v_src" 0; then
                    if [ "$tmp_src" = "acme" ]; then
                        local want_acme=0
                        if xmg_ui_confirm "保存(s)时是否为 ${v_domain:-example.com} 申请/重签 ACME 证书?" N; then
                            want_acme=1
                        fi
                        v_src="acme"
                        v_cert="$XMG_ACME_CERT_FILE"
                        v_key="$XMG_ACME_KEY_FILE"
                        if [ "$want_acme" -eq 1 ]; then
                            pending_cert_action="acme"
                        else
                            pending_cert_action=""
                        fi
                    elif [ "$tmp_src" = "user" ]; then
                        local def_cf="${XMG_ACME_CERT_FILE:-$XMG_HOME/etc/xray/certs/fullchain.crt}"
                        local def_kf="${XMG_ACME_KEY_FILE:-$XMG_HOME/etc/xray/certs/priv.key}"
                        local new_cert="${v_cert:-$def_cf}" new_key="${v_key:-$def_kf}"
                        if xmg_ui_prompt_input new_cert "证书路径" "$new_cert" 0 && \
                           xmg_ui_prompt_input new_key "私钥路径" "$new_key" 0; then
                            v_src="user"
                            v_cert="$new_cert"
                            v_key="$new_key"
                            pending_cert_action=""
                            if [ ! -f "$v_cert" ] || [ ! -f "$v_key" ]; then
                                if xmg_ui_confirm "证书文件不存在，是否在保存(s)时自动生成自签名证书?" Y; then
                                    pending_cert_action="self_sign"
                                fi
                            fi
                        else
                            xmg_info "已取消修改证书配置。"
                        fi
                    else
                        xmg_warn "仅支持 user 或 acme"
                    fi
                fi
                ;;
            10)
                xmg_ui_prompt_input v_ext "NAT 外部映射端口 (输入 - 清空)" "$v_ext" 1 || true
                ;;
            s|S)
                if [ -n "$pending_cert_action" ]; then
                    if [ -z "$v_domain" ] || [[ ! "$v_domain" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]; then
                        xmg_error "绑定域名无效或为空，无法执行证书操作: '$v_domain'"
                        _xmg_proxy_pause
                        continue
                    fi
                    if [ "$pending_cert_action" = "acme" ]; then
                        if XMG_PROXY_TXN=1 xmg_proxy_acme_issue "$v_domain"; then
                            [ -n "${XMG_STATE_STAGE[PROXY_VLESS_CERT_FILE]+set}" ] && v_cert="${XMG_STATE_STAGE[PROXY_VLESS_CERT_FILE]}"
                            [ -n "${XMG_STATE_STAGE[PROXY_VLESS_KEY_FILE]+set}" ] && v_key="${XMG_STATE_STAGE[PROXY_VLESS_KEY_FILE]}"
                            [ -n "${XMG_STATE_STAGE[PROXY_VLESS_CERT_SOURCE]+set}" ] && v_src="${XMG_STATE_STAGE[PROXY_VLESS_CERT_SOURCE]}"
                        else
                            declare -F xmg_state_stage_clear >/dev/null 2>&1 && xmg_state_stage_clear
                            xmg_error "ACME 证书申请失败，配置未保存"
                            _xmg_proxy_pause
                            continue
                        fi
                        declare -F xmg_state_stage_clear >/dev/null 2>&1 && xmg_state_stage_clear
                    elif [ "$pending_cert_action" = "self_sign" ]; then
                        if ! XMG_PROXY_TXN=1 xmg_proxy_self_sign_cert "$v_domain" "$v_cert" "$v_key"; then
                            declare -F xmg_state_stage_clear >/dev/null 2>&1 && xmg_state_stage_clear
                            xmg_error "自签证书生成失败，配置未保存"
                            _xmg_proxy_pause
                            continue
                        fi
                        declare -F xmg_state_stage_clear >/dev/null 2>&1 && xmg_state_stage_clear
                    fi
                    pending_cert_action=""
                fi
                if xmg_proxy_apply \
                    --vless on \
                    --vless-port "$v_port" \
                    --vless-listen "$v_listen" \
                    --vless-domain "$v_domain" \
                    --vless-path "$v_path" \
                    --vless-mode "$v_mode" \
                    --vless-uuid "$v_uuid" \
                    --vless-encryption "$v_encryption" \
                    --vless-decryption "$v_decryption" \
                    --vless-cert-source "$v_src" \
                    --vless-cert-file "$v_cert" \
                    --vless-key-file "$v_key" \
                    --vless-external-port "$v_ext"; then
                    xmg_info "VLESS + TLS 配置已保存并应用。"
                    _xmg_proxy_cf_port_hint "$v_port"
                    xmg_proxy_vless_link 2>/dev/null || true
                    _xmg_proxy_check_firewall_gap
                    _xmg_proxy_pause
                    return 0
                fi
                xmg_warn "配置校验或应用失败，请根据上方报错继续调整或按 q 放弃。"
                _xmg_proxy_pause
                ;;
            d|D)
                if xmg_ui_confirm "确认停用 VLESS + XHTTP + TLS (保留其余并行协议)?" N; then
                    if xmg_proxy_disable vless; then
                        _xmg_proxy_pause
                        return 0
                    fi
                fi
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择: $choice"
                ;;
        esac
    done
}

xmg_proxy_edit_socks() {
    _xmg_proxy_load_common_lib >/dev/null 2>&1 || true
    _xmg_proxy_ensure_state_loaded

    local s_port="" s_listen="" s_user="" s_pass="" s_udp="" choice=""
    s_port="$(xmg_state_get PROXY_SOCKS_PORT "1080")"
    s_listen="$(xmg_state_get PROXY_SOCKS_LISTEN "0.0.0.0")"
    s_user="$(xmg_state_get PROXY_SOCKS_USER "")"
    s_pass="$(xmg_state_get PROXY_SOCKS_PASS "")"
    s_udp="$(xmg_state_get PROXY_SOCKS_UDP 0)"

    while true; do
        local pass_hint="(未设置)" udp_hint="关闭"
        [ -n "$s_pass" ] && pass_hint="**** (已设置，留空保持不变)"
        [ "$s_udp" = "1" ] && udp_hint="开启"

        xmg_ui_banner "修改 SOCKS5 配置" "输入序号修改单项，s 保存应用，d 停用，q 放弃"
        printf ' 1) 监听端口      : %s\n' "$s_port"
        printf ' 2) 监听地址      : %s\n' "$s_listen"
        printf ' 3) 用户名        : %s\n' "${s_user:-(未设置)}"
        printf ' 4) 密码          : %s\n' "$pass_hint"
        printf ' 5) UDP 转发      : %s (输入 5 切换开关)\n' "$udp_hint"
        echo "[s] 保存并应用变更   [d] 停用此协议   [0/q] 返回不保存"
        echo
        printf '请选择: '
        read -r choice || return 0

        case "$choice" in
            1)
                _xmg_proxy_read_port s_port "SOCKS5 监听端口" "$s_port" socks || true
                ;;
            2)
                xmg_ui_prompt_input s_listen "监听地址 (IPv4/IPv6)" "$s_listen" 0 || true
                ;;
            3)
                local tmp_user=""
                if xmg_ui_prompt_input tmp_user "用户名" "$s_user" 0; then
                    if [ -n "$tmp_user" ]; then
                        s_user="$tmp_user"
                    else
                        xmg_warn "用户名不能为空"
                    fi
                fi
                ;;
            4)
                local has_p=0 new_p=""
                [ -n "$s_pass" ] && has_p=1
                if xmg_ui_prompt_secret new_p "密码(至少8位)" "$has_p"; then
                    if [ -z "$new_p" ]; then
                        if [ "$has_p" -eq 1 ]; then
                            xmg_info "密码留空，保持原密码不变。"
                        else
                            xmg_warn "当前未设置密码，不能为空"
                        fi
                    elif [ "${#new_p}" -lt 8 ]; then
                        xmg_warn "密码长度至少 8 位（当前 ${#new_p} 位），未修改"
                    elif [ "$new_p" = "$s_user" ]; then
                        xmg_warn "密码不能与用户名相同，未修改"
                    else
                        s_pass="$new_p"
                    fi
                fi
                ;;
            5)
                if [ "$s_udp" = "1" ]; then
                    s_udp=0
                else
                    s_udp=1
                fi
                xmg_info "已切换 UDP 转发为: $s_udp (按 s 保存生效)"
                ;;
            s|S)
                if xmg_proxy_apply \
                    --socks on \
                    --socks-port "$s_port" \
                    --socks-listen "$s_listen" \
                    --socks-user "$s_user" \
                    --socks-pass "$s_pass" \
                    --socks-udp "$s_udp"; then
                    xmg_info "SOCKS5 配置已保存并应用。"
                    xmg_proxy_links_summary socks || true
                    _xmg_proxy_check_firewall_gap
                    _xmg_proxy_pause
                    return 0
                fi
                xmg_warn "配置校验或应用失败，请根据上方报错继续调整或按 q 放弃。"
                _xmg_proxy_pause
                ;;
            d|D)
                if xmg_ui_confirm "确认停用 SOCKS5 (保留其余并行协议)?" N; then
                    if xmg_proxy_disable socks; then
                        _xmg_proxy_pause
                        return 0
                    fi
                fi
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择: $choice"
                ;;
        esac
    done
}

# ===== 二级高级管理菜单（收容停用、独立密钥生成、导出状态、全局公网地址、手动证书） =====
xmg_proxy_advanced_menu() {
    _xmg_proxy_load_common_lib >/dev/null 2>&1 || true
    _xmg_proxy_ensure_state_loaded

    local choice=""
    while true; do
        xmg_ui_banner "代理高级管理" "启停协议 / 密钥管理 / 状态导出 / 全局公网地址"
        xmg_proxy_print_compact_table
        echo
        echo "1. 停用 SOCKS5 代理"
        echo "2. 停用 VLESS + XHTTP + TLS"
        echo "3. 停用 VLESS + RAW + REALITY + Vision"
        echo "4. 生成 / 重置 REALITY 密钥对"
        echo "5. 导出当前配置状态到 state.export.env (含明文密码, 权限 600)"
        echo "6. 停用 Shadowsocks 2022"
        echo "7. 修改全局公网直连地址 (PROXY_PUBLIC_HOST)"
        echo "8. 证书管理 (申请 ACME 证书 / 生成自签名证书)"
        echo "0. 返回"
        echo
        printf "请选择: "
        read -r choice || return 0

        case "$choice" in
            1)
                xmg_proxy_disable socks || true
                _xmg_proxy_pause
                ;;
            2)
                xmg_proxy_disable vless || true
                _xmg_proxy_pause
                ;;
            3)
                xmg_proxy_disable reality || true
                _xmg_proxy_pause
                ;;
            4)
                local kg_mode=""
                if xmg_ui_prompt_input kg_mode "密钥操作 [1=仅打印新密钥对(默认), 2=生成并写入配置]" "1" 0; then
                    if [ "$kg_mode" = "2" ]; then
                        local kp="" priv="" pub=""
                        kp="$(xmg_proxy_reality_keygen_raw 2>/dev/null || true)"
                        if [ -z "$kp" ]; then
                            xmg_error "未找到 xray 内核，无法生成密钥（请先执行 xmg core install）"
                        else
                            read -r priv pub <<< "$kp"
                            xmg_warn "写入新密钥对后，所有现有 REALITY 客户端需重新导入链接！"
                            if xmg_ui_confirm "确认将新密钥对写入配置?" N; then
                                xmg_proxy_apply --reality-private-key "$priv" --reality-public-key "$pub" || true
                                if [ "$(xmg_state_get PROXY_REALITY_ENABLED 0)" = "1" ]; then
                                    xmg_proxy_reality_link 2>/dev/null || true
                                fi
                            fi
                        fi
                    else
                        xmg_proxy_reality_keygen || true
                    fi
                fi
                _xmg_proxy_pause
                ;;
            5)
                local dst="$XMG_ETC_DIR/xray/state.export.env" tmp_export=""
                if ! mkdir -p "$(dirname "$dst")" 2>/dev/null; then
                    xmg_error "无法创建导出目录: $(dirname "$dst")"
                elif ! tmp_export="$(umask 077; mktemp "${dst}.tmp.XXXXXX")"; then
                    xmg_error "无法创建私密导出暂存文件: $dst"
                elif xmg_proxy_export > "$tmp_export" 2>/dev/null && chmod 600 "$tmp_export" && mv -f "$tmp_export" "$dst"; then
                    xmg_info "已导出到 $dst（含密码明文，请妥善保管）"
                else
                    rm -f "$tmp_export" 2>/dev/null || true
                    xmg_error "导出失败: $dst"
                fi
                _xmg_proxy_pause
                ;;
            6)
                xmg_proxy_disable ss2022 || true
                _xmg_proxy_pause
                ;;
            7)
                xmg_warn "说明: PROXY_PUBLIC_HOST 供 REALITY 与直连节点使用；若 VLESS 走了 Cloudflare CDN，切勿把套了小黄云的 CDN 域名填入 PROXY_PUBLIC_HOST，否则会污染并行 REALITY 链接！"
                local cur_ph="" new_ph=""
                cur_ph="$(xmg_state_get PROXY_PUBLIC_HOST "")"
                if xmg_ui_prompt_input new_ph "全局公网直连地址 (IP或直连域名, 输入 - 清空)" "$cur_ph" 1; then
                    xmg_proxy_apply --public-host "$new_ph" || true
                fi
                _xmg_proxy_pause
                ;;
            8)
                local cert_act="" def_dom="" dom=""
                def_dom="$(xmg_state_get PROXY_VLESS_DOMAIN "example.com")"
                [ -n "$def_dom" ] || def_dom="example.com"
                if xmg_ui_prompt_input cert_act "证书操作 [1=申请 ACME 正式证书, 2=生成自签名证书 (CDN Full)]" "2" 0; then
                    if xmg_ui_prompt_input dom "请输入域名" "$def_dom" 0 && [ -n "$dom" ]; then
                        if [ "$cert_act" = "1" ]; then
                            if ! xmg_proxy_acme_issue "$dom"; then xmg_error "ACME 正式证书申请失败"; fi
                        else
                            if ! xmg_proxy_self_sign_cert "$dom"; then xmg_error "自签证书生成失败"; fi
                        fi
                    fi
                fi
                _xmg_proxy_pause
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                _xmg_proxy_pause
                ;;
        esac
    done
}
