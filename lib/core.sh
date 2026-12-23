#!/usr/bin/env bash
# shellcheck shell=bash
# coding: utf-8
#
# core.sh - Xray 内核管理
#
# XMG_MENU_LABEL: 核心架构引擎
#
# 说明：
#   - 复用官方 Xray-install 脚本，不自行拼接下载地址
#   - 官方脚本已内置 --beta（预览版，对应 PRE_RELEASE_LATEST）与 --version <tag>
#   - 本模块只负责「版本通道的选择与记录」，安装动作交由官方脚本
#
# 三通道：
#   stable  -> 官方脚本不带版本参数，装最新稳定版（本面板默认）
#   preview -> --beta，装预发布版
#   pinned  -> --version <tag>，锁定到指定 tag

#===== 安全加载 =====
if [ "${XMG_CORE_SH_LOADED:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi
XMG_CORE_SH_LOADED=1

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
    echo "core.sh: requires bash" >&2
    return 1 2>/dev/null || exit 1
fi

# 基本日志函数回退
if ! declare -F xmg_info >/dev/null 2>&1; then
    xmg_info()  { printf '[INFO] %s\n' "$*"; }
    xmg_warn()  { printf '[WARN] %s\n' "$*" >&2; }
    xmg_error() { printf '[ERROR] %s\n' "$*" >&2; }
fi

if ! declare -F xmg_require_root >/dev/null 2>&1; then
    xmg_require_root() {
        if [ "${EUID:-$(id -u 2>/dev/null || echo 1)}" -ne 0 ]; then
            xmg_error "此操作需要 root 权限"
            return 1
        fi
        return 0
    }
fi

_XMG_CORE_LIBDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ! declare -F xmg_detect_mem_profile >/dev/null 2>&1; then
    if [ -f "$_XMG_CORE_LIBDIR/detect.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_CORE_LIBDIR/detect.sh"
    elif [ -f "${XMG_LIB_DIR:-/opt/xmg/lib}/detect.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-/opt/xmg/lib}/detect.sh"
    fi
fi

if ! declare -F xmg_state_init >/dev/null 2>&1; then
    if [ -f "$_XMG_CORE_LIBDIR/state.sh" ]; then
        # shellcheck source=/dev/null
        source "$_XMG_CORE_LIBDIR/state.sh"
    elif [ -f "${XMG_LIB_DIR:-/opt/xmg/lib}/state.sh" ]; then
        # shellcheck source=/dev/null
        source "${XMG_LIB_DIR:-/opt/xmg/lib}/state.sh"
    fi
fi
unset _XMG_CORE_LIBDIR

XMG_XRAY_INSTALL_URL="${XMG_XRAY_INSTALL_URL:-https://github.com/XTLS/Xray-install/raw/main/install-release.sh}"
XMG_XRAY_SERVICE="${XMG_XRAY_SERVICE:-xray}"

# 路径变量默认值
if [ -z "${XMG_HOME:-}" ]; then
    XMG_HOME="/opt/xmg"
fi
if [ -z "${XMG_XRAY_DIR:-}" ]; then
    XMG_XRAY_DIR="$XMG_HOME/xray"
fi
if [ -z "${XMG_XRAY_CONFIG:-}" ]; then
    XMG_XRAY_CONFIG="$XMG_XRAY_DIR/config.json"
fi

# 低配机型默认不让官方脚本装地理数据（省磁盘与安装时间）。
# 注意：这只影响 core 安装流程；WARP 分流需要 geosite 时会由 warp.sh
# 自行按档位下载到 /usr/local/share/xray，两者互不依赖。
# 设为 1 才让官方脚本随内核一起安装 geodata。
XMG_CORE_GEODATA="${XMG_CORE_GEODATA:-0}"

export XMG_XRAY_INSTALL_URL XMG_XRAY_SERVICE XMG_HOME XMG_XRAY_DIR XMG_XRAY_CONFIG

# ===== 通道参数推导 =====
# 输出传给官方脚本的参数（可能是两个词，如 "--version v25.8.3"）。
# 失败：3 = pinned 但缺版本号；2 = 通道非法。
xmg_core_install_args() {
    local channel pinned
    # 菜单/独立调用可能只加载了 core.sh；每次读取磁盘状态，避免沿用旧的
    # 内存通道（例如 state.env 已切回 stable 但内存仍是 preview）。
    if declare -F xmg_state_load >/dev/null 2>&1; then
        if [ -f "${XMG_STATE_FILE:-}" ]; then
            xmg_state_load >/dev/null 2>&1 || true
        elif declare -F xmg_state_defaults >/dev/null 2>&1; then
            while IFS= read -r _core_state_line; do
                XMG_STATE["${_core_state_line%%=*}"]="${_core_state_line#*=}"
            done < <(xmg_state_defaults)
        fi
    fi
    channel="$(xmg_state_get XRAY_CHANNEL stable)"
    pinned="$(xmg_state_get XRAY_PINNED_VERSION '')"

    case "$channel" in
        stable) printf '%s' "" ;;
        preview) printf '%s' "--beta" ;;
        pinned)
            if [[ ! "$pinned" =~ ^v?[0-9]+(\.[0-9]+){2}([.-][A-Za-z0-9._+-]+)?$ ]]; then
                xmg_error "pinned 通道版本号非法，请使用官方 Xray 版本 tag"
                return 3
            fi
            printf '%s' "--version $pinned"
            ;;
        *)
            xmg_error "未知内核通道: '$channel'（取值 stable/preview/pinned）"
            return 2
            ;;
    esac
    return 0
}
# ===== 通道写入 =====
# xmg_core_channel_set <通道> [版本]
xmg_core_channel_set() {
    local channel="${1:-}" version="${2:-}"

    case "$channel" in
        stable|preview) ;;
        pinned)
            if [[ ! "$version" =~ ^v?[0-9]+(\.[0-9]+){2}([.-][A-Za-z0-9._+-]+)?$ ]]; then
                xmg_error "pinned 通道需要指定版本号"
                return 2
            fi
            ;;
        *)
            xmg_error "非法通道: '$channel'（取值 stable/preview/pinned）"
            return 2
            ;;
    esac

    xmg_state_set XRAY_CHANNEL "$channel" || return 4
    if [ "$channel" = "pinned" ]; then
        xmg_state_set XRAY_PINNED_VERSION "$version" || return 4
    else
        # 切回 stable/preview 时清掉遗留的锁定版本，避免下次误用
        xmg_state_set XRAY_PINNED_VERSION "" || return 4
    fi
    return 0
}

# ===== 安全临时目录与安装辅助 =====
_xmg_core_restore_binary() {
    local backup="${1:-}" target="${2:-}" staged=""
    [ -s "$backup" ] && [ -n "$target" ] || return 1
    mkdir -p -- "$(dirname -- "$target")" || return 1
    staged="$(mktemp "${target}.xmg-restore.XXXXXX")" || return 1
    if ! cp -p -- "$backup" "$staged" || ! chmod 0755 "$staged" || ! mv -f -- "$staged" "$target"; then
        rm -f -- "$staged" 2>/dev/null || true
        return 1
    fi
    return 0
}

# 只在调用者指定的专用父目录下创建随机目录；失败时绝不退回父目录。
xmg_core_make_workdir() {
    local parent="${1:-}" work=""
    [ -n "$parent" ] && [ "$parent" != "/" ] || return 1
    mkdir -p -- "$parent" || return 1
    work="$(mktemp -d "${parent%/}/xmg-core.XXXXXX")" || return 1
    chmod 0700 -- "$work" || { rm -rf -- "$work" 2>/dev/null || true; return 1; }
    printf '%s\n' "$work"
}

# Xray 官方发布资产的 .dgst 文件包含 SHA2-256=...；只接受 64 位摘要。
xmg_core_verify_sha256() {
    local archive="${1:-}" digest_file="${2:-}" asset="${3:-${1##*/}}" expected="" actual="" line="" value="" count=0
    [ -f "$archive" ] && [ -r "$digest_file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        case "$line" in
            SHA2-256=*) value="${line#*=}" ;;
            "SHA2-256($asset)="*) value="${line#*=}" ;;
            SHA2-256*) return 1 ;;
            *) continue ;;
        esac
        value="${value#"${value%%[![:space:]]*}"}"
        value="${value%"${value##*[![:space:]]}"}"
        [[ "$value" =~ ^[0-9A-Fa-f]{64}$ ]] || return 1
        count=$((count + 1)); expected="$value"
    done < "$digest_file"
    [ "$count" -eq 1 ] || return 1
    if command -v sha256sum >/dev/null 2>&1; then
        actual="$(sha256sum -- "$archive" 2>/dev/null)" || return $?
        actual="${actual%% *}"
    elif command -v shasum >/dev/null 2>&1; then
        actual="$(shasum -a 256 -- "$archive" 2>/dev/null)" || return $?
        actual="${actual%% *}"
    else
        xmg_error "系统缺少 SHA-256 校验工具"
        return 1
    fi
    [[ "$actual" =~ ^[0-9A-Fa-f]{64}$ ]] && [[ "${actual,,}" = "${expected,,}" ]]
}

# Snapshot and restore the optional official geodata alongside the Xray binary.
_xmg_core_snapshot_geodata() {
    local backup_dir="${1:-}" data_dir="${2:-${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}}" file=""
    [ -n "$backup_dir" ] || return 1
    [ ! -L "$data_dir" ] || return 1
    [ ! -e "$data_dir" ] || [ -d "$data_dir" ] || return 1
    mkdir -p -- "$backup_dir/geodata" || return 1
    if [ -d "$data_dir" ]; then printf '1\n' > "$backup_dir/geodata/dir-present"; else printf '0\n' > "$backup_dir/geodata/dir-present"; fi
    for file in geoip.dat geosite.dat; do
        if [ -e "$data_dir/$file" ] || [ -L "$data_dir/$file" ]; then
            [ -f "$data_dir/$file" ] && [ ! -L "$data_dir/$file" ] || return 1
            cp -p -- "$data_dir/$file" "$backup_dir/geodata/$file" || return 1
            printf '1\n' > "$backup_dir/geodata/$file.present" || return 1
        else
            printf '0\n' > "$backup_dir/geodata/$file.present" || return 1
        fi
    done
}

_xmg_core_restore_geodata() {
    local backup_dir="${1:-}" data_dir="${2:-${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}}" file="" present="" staged="" rc=0
    [ -r "$backup_dir/geodata/dir-present" ] || return 1
    if [ "$(cat "$backup_dir/geodata/dir-present")" = 1 ]; then
        [ ! -L "$data_dir" ] || return 1
        mkdir -p -- "$data_dir" || return 1
    fi
    for file in geoip.dat geosite.dat; do
        [ -r "$backup_dir/geodata/$file.present" ] || { rc=1; continue; }
        present="$(cat "$backup_dir/geodata/$file.present")"
        case "$present" in
            1)
                [ -f "$backup_dir/geodata/$file" ] || { rc=1; continue; }
                [ ! -L "$data_dir" ] || { rc=1; continue; }
                mkdir -p -- "$data_dir" || { rc=1; continue; }
                staged="$(mktemp "$data_dir/.${file}.xmg-restore.XXXXXX")" || { rc=1; continue; }
                if ! cp -p -- "$backup_dir/geodata/$file" "$staged" || ! mv -f -- "$staged" "$data_dir/$file"; then
                    rm -f -- "$staged" 2>/dev/null || true
                    rc=1
                fi
                ;;
            0) rm -f -- "$data_dir/$file" || rc=1 ;;
            *) rc=1 ;;
        esac
    done
    return "$rc"
}

_xmg_core_rollback_install() {
    local backup_dir="${1:-}" target="${2:-}" had_binary="${3:-0}" data_dir="${4:-${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}}" rc=0
    if [ "$had_binary" = 1 ]; then
        _xmg_core_restore_binary "$backup_dir/xray.previous" "$target" || rc=1
    else
        rm -f -- "$target" || rc=1
    fi
    if [ -d "$backup_dir/geodata" ]; then _xmg_core_restore_geodata "$backup_dir" "$data_dir" || rc=1; fi
    return "$rc"
}

# ===== 安装 =====
xmg_core_install() {
    local args="" prior_bin="" target="${XMG_CORE_BIN_TARGET:-}" backup_dir="" backup_bin="" cfg_path="${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}"
    local vless_on="0" install_rc=0 restart_rc=0 rollback_rc=0 enc="" dec="" channel="" had_binary=0
    local XMG_CORE_BIN_TARGET="${XMG_CORE_BIN_TARGET:-}" XMG_CORE_GEODATA_DIR="${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}"
    xmg_require_root || return $?
    xmg_core_memcheck || true
    if declare -F xmg_state_load >/dev/null 2>&1; then xmg_state_load >/dev/null 2>&1 || true; fi
    if declare -F xmg_state_get >/dev/null 2>&1 && [ "$(xmg_state_get PROXY_VLESS_ENABLED 0)" = "1" ]; then
        enc="$(xmg_state_get PROXY_VLESS_ENCRYPTION '')"; dec="$(xmg_state_get PROXY_VLESS_DECRYPTION '')"
        if [ -z "$enc" ] || [ "$enc" = none ] || [ -z "$dec" ] || [ "$dec" = none ] || [ "$enc" = "$dec" ]; then vless_on=1; fi
    fi
    if [ -z "$target" ]; then
        if declare -F xmg_xray_binary >/dev/null 2>&1; then prior_bin="$(xmg_xray_binary 2>/dev/null || true)"
        elif declare -F xmg_xray_get_bin >/dev/null 2>&1; then prior_bin="$(xmg_xray_get_bin 2>/dev/null || true)"; fi
        if [ -n "$prior_bin" ]; then target="$prior_bin"; else target="/usr/local/bin/xray"; fi
    fi
    XMG_CORE_BIN_TARGET="$target"
    local tmp_base=""
    tmp_base="$(xmg_core_resolve_tmpdir)" || return 4
    backup_dir="$(xmg_core_make_workdir "$tmp_base")" || { xmg_error "无法创建内核回滚暂存目录"; return 4; }
    if [ -f "$target" ]; then
        had_binary=1; backup_bin="$backup_dir/xray.previous"
        if ! cp -p -- "$target" "$backup_bin"; then rm -rf -- "$backup_dir"; xmg_error "无法备份现有 Xray 内核，取消安装"; return 4; fi
    fi
    if [ "${XMG_CORE_GEODATA:-0}" = 1 ]; then
        _xmg_core_snapshot_geodata "$backup_dir" || { rm -rf -- "$backup_dir"; xmg_error "无法快照 Xray geodata，取消安装"; return 4; }
    fi
    args="$(xmg_core_install_args)" || { rm -rf -- "$backup_dir"; return 4; }
    channel="$(xmg_state_get XRAY_CHANNEL stable)" || { rm -rf -- "$backup_dir"; return 4; }
    xmg_core_install_native "$channel" || install_rc=$?
    if [ "$install_rc" -ne 0 ]; then
        rollback_rc=0
        _xmg_core_rollback_install "$backup_dir" "$target" "$had_binary" "$XMG_CORE_GEODATA_DIR" || rollback_rc=$?
        if [ "$rollback_rc" -eq 0 ]; then rm -rf -- "$backup_dir"; else xmg_error "安装失败且回滚不完整；保留备份: $backup_dir"; fi
        xmg_error "Xray 官方内核安装失败"; return 4
    fi
    if xmg_core_patch_systemd_unit "$cfg_path"; then :; else
        rollback_rc=0; _xmg_core_rollback_install "$backup_dir" "$target" "$had_binary" "$XMG_CORE_GEODATA_DIR" || rollback_rc=$?
        if [ "$rollback_rc" -eq 0 ]; then rm -rf -- "$backup_dir"; else xmg_error "服务注册失败且回滚不完整；保留备份: $backup_dir"; fi
        xmg_error "Xray 服务注册失败，已恢复安装前文件状态"; return 4
    fi
    if xmg_svc_reload_manager; then :; else
        rollback_rc=0; _xmg_core_rollback_install "$backup_dir" "$target" "$had_binary" "$XMG_CORE_GEODATA_DIR" || rollback_rc=$?
        if [ "$rollback_rc" -eq 0 ]; then rm -rf -- "$backup_dir"; else xmg_error "管理器重载失败且回滚不完整；保留备份: $backup_dir"; fi
        xmg_error "Xray 服务管理器重载失败"; return 4
    fi
    if [ -s "$cfg_path" ] && xmg_svc_supported; then
        if [ "$vless_on" = 1 ]; then
            xmg_warn "检测到缺少有效密钥的旧 VLESS 节点；请重新配置，不自动迁移或回退。重新配置后再执行 xmg xray restart。"
        else
            if declare -F xmg_xray_restart_hard >/dev/null 2>&1; then xmg_xray_restart_hard || restart_rc=$?
            else xmg_svc_restart_verified "${XMG_XRAY_SERVICE:-xray}" 8 || restart_rc=$?; fi
            if [ "$restart_rc" -ne 0 ]; then
                xmg_error "新内核重启验证失败，正在回滚内核与 geodata"
                rollback_rc=0
                _xmg_core_rollback_install "$backup_dir" "$target" "$had_binary" "$XMG_CORE_GEODATA_DIR" || rollback_rc=$?
                if [ "$rollback_rc" -eq 0 ] && [ "$had_binary" = 1 ]; then
                    if declare -F xmg_xray_restart_hard >/dev/null 2>&1; then xmg_xray_restart_hard >/dev/null 2>&1 || rollback_rc=$?
                    else xmg_svc_restart_verified "${XMG_XRAY_SERVICE:-xray}" 8 >/dev/null 2>&1 || rollback_rc=$?; fi
                fi
                if [ "$rollback_rc" -eq 0 ]; then rm -rf -- "$backup_dir"; else xmg_error "回滚未完全恢复；保留备份: $backup_dir"; fi
                return 4
            fi
            xmg_info "Xray 已重启并确认加载新内核"
        fi
    fi
    rm -rf -- "$backup_dir"
    xmg_info "内核安装完成"
    xmg_core_version || true
    return 0
}
# ===== 内置原生安装（非 systemd / Alpine 专用） =====
xmg_core_arch_slug() {
    case "$(uname -m 2>/dev/null || echo unknown)" in
        x86_64|amd64) printf '64' ;;
        aarch64|arm64) printf 'arm64-v8a' ;;
        armv7l|armv7) printf 'arm32-v7a' ;;
        armv6l) printf 'arm32-v6' ;;
        i386|i486|i586|i686) printf '32' ;;
        s390x) printf 's390x' ;;
        armv5l|armv5tel) printf 'arm32-v5' ;;
        mips|mips32) printf 'mips32' ;;
        mipsel|mipsle) printf 'mips32le' ;;
        mips64) printf 'mips64' ;;
        mips64el|mips64le) printf 'mips64le' ;;
        loongarch64) printf 'loong64' ;;
        ppc64) printf 'ppc64' ;;
        ppc64le) printf 'ppc64le' ;;
        riscv64) printf 'riscv64' ;;
        *) return 1 ;;
    esac
}

# 所有 Xray 资产只从官方 URL 下载；官方源失败即失败，不尝试镜像或备用源。
_xmg_core_download() {
    local url="${1:-}" out="${2:-}"
    [ -n "$url" ] && [ -n "$out" ] || return 1
    case "$url" in
        https://github.com/XTLS/Xray-core/releases/*|https://api.github.com/repos/XTLS/Xray-core/releases*) ;;
        *) xmg_error "拒绝非官方 Xray 资产 URL: $url"; return 2 ;;
    esac
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 8 --max-time 180 "$url" -o "$out" 2>/dev/null || return 1
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 30 --tries=1 -O "$out" "$url" 2>/dev/null || return 1
    else
        xmg_error "需要 curl 或 wget 才能下载 Xray 官方资产"
        return 1
    fi
    [ -s "$out" ]
}

xmg_core_resolve_tag() {
    local channel="${1:-stable}"
    if [ "$channel" = "pinned" ]; then
        local pinned=""
        pinned="$(xmg_state_get XRAY_PINNED_VERSION 2>/dev/null || true)"
        [[ "$pinned" =~ ^v?[0-9]+(\.[0-9]+){2}([.-][A-Za-z0-9._+-]+)?$ ]] || { xmg_error "pinned 版本号非法或缺失"; return 3; }
        printf '%s' "$pinned"
        return 0
    fi

    local api=""
    case "$channel" in
        stable) api="https://api.github.com/repos/XTLS/Xray-core/releases/latest" ;;
        preview) api="https://api.github.com/repos/XTLS/Xray-core/releases?per_page=5" ;;
        *) xmg_error "未知内核通道: '$channel'"; return 2 ;;
    esac
    local tmp="" tag=""
    tmp="$(mktemp)" || return 1
    if _xmg_core_download "$api" "$tmp"; then
        tag="$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$tmp" | head -n 1)"
    fi
    rm -f -- "$tmp" 2>/dev/null || true
    if [[ "$tag" =~ ^v?[0-9]+(\.[0-9]+){2}([.-][A-Za-z0-9._+-]+)?$ ]]; then
        printf '%s' "$tag"
        return 0
    fi

    xmg_error "无法解析 Xray 最新版本号（GitHub 官方源不可达）"
    xmg_warn "可改用固定版本: xmg core menu 选择「安装指定版本」"
    return 1
}

_xmg_core_unzip() {
    local zip="${1:-}" dest="${2:-}" expect="${3:-}"
    [ -n "$zip" ] && [ -n "$dest" ] || return 1
    case "$zip" in -*) zip="./$zip" ;; esac
    case "$dest" in -*) dest="./$dest" ;; esac
    [ -f "$zip" ] || return 1
    mkdir -p -- "$dest" || return 1
    # 选项 (-o/-q/-d) 必须置于归档路径之前且不能位于 -- 之后：
    # Alpine/musl 版 BusyBox unzip 在遇到 -- 或首个非选项参数后即停止解析，
    # 会把后续 -d <dir> 当作待解压成员过滤词而静默跳过全部文件并返回 0；
    # glibc 版 BusyBox unzip 在 -- 之后也不会消费位置参数。
    # Info-ZIP 同样拒绝以 - 开头的 -d 参数，因此 zip/dest 均需 ./ 前缀。
    if command -v unzip >/dev/null 2>&1; then
        if unzip -o -q -d "$dest" "$zip" && { [ -z "$expect" ] || [ -f "$dest/$expect" ]; }; then
            return 0
        fi
    fi
    if command -v busybox >/dev/null 2>&1; then
        if busybox unzip -o -q -d "$dest" "$zip" >/dev/null 2>&1 && { [ -z "$expect" ] || [ -f "$dest/$expect" ]; }; then
            return 0
        fi
    fi
    if declare -F xmg_pkg_mgr >/dev/null 2>&1 && [ "$(xmg_pkg_mgr)" = "apk" ] \
        && declare -F xmg_pkg_install >/dev/null 2>&1; then
        xmg_info "安装 unzip 以解压内核压缩包..."
        if xmg_pkg_install unzip >/dev/null 2>&1; then
            hash -d unzip 2>/dev/null || true
            if command -v unzip >/dev/null 2>&1 \
                && unzip -o -q -d "$dest" "$zip" \
                && { [ -z "$expect" ] || [ -f "$dest/$expect" ]; }; then
                return 0
            fi
        fi
    fi
    return 1
}

xmg_core_install_native() {
    local channel="${1:-stable}" slug="" tag="" workdir="" run_tmp="" zip="" dgst="" url="" unpack="" target="${XMG_CORE_BIN_TARGET:-/usr/local/bin/xray}"
    slug="$(xmg_core_arch_slug)" || { xmg_error "当前架构不受支持: $(uname -m 2>/dev/null || echo unknown)"; return 1; }
    tag="$(xmg_core_resolve_tag "$channel")" || return $?
    xmg_info "目标版本: $tag ($channel) / 架构: linux-$slug"

    workdir="$(xmg_core_resolve_tmpdir)" || return 1
    run_tmp="$(xmg_core_make_workdir "$workdir")" || {
        xmg_error "无法创建 Xray 专用临时目录: $workdir"
        return 1
    }
    zip="$run_tmp/xray.zip"
    dgst="$run_tmp/xray.zip.dgst"
    url="https://github.com/XTLS/Xray-core/releases/download/${tag}/Xray-linux-${slug}.zip"
    xmg_info "下载内核: $url"
    if ! _xmg_core_download "$url" "$zip" || ! _xmg_core_download "${url}.dgst" "$dgst"; then
        rm -rf -- "$run_tmp"
        xmg_error "Xray 官方内核或摘要下载失败（未尝试镜像或备用源）"
        return 1
    fi
    if ! xmg_core_verify_sha256 "$zip" "$dgst" "Xray-linux-${slug}.zip"; then
        rm -rf -- "$run_tmp"
        xmg_error "Xray 内核 SHA2-256 摘要校验失败，拒绝安装"
        return 1
    fi

    unpack="$run_tmp/unpack"
    mkdir -p -- "$unpack" || { rm -rf -- "$run_tmp"; return 1; }
    if ! _xmg_core_unzip "$zip" "$unpack" "xray" || [ ! -f "$unpack/xray" ]; then
        rm -rf -- "$run_tmp"
        xmg_error "内核压缩包解压失败或内容异常"
        return 1
    fi

    if [ -L "$unpack/xray" ] || ! chmod 0755 "$unpack/xray" || ! "$unpack/xray" version >/dev/null 2>&1; then
        rm -rf -- "$run_tmp"
        xmg_error "候选内核不可执行，拒绝覆盖现有内核"
        return 1
    fi
    mkdir -p -- "$(dirname -- "$target")" || { rm -rf -- "$run_tmp"; return 1; }
    local staged_target=""
    staged_target="$(mktemp "${target}.xmg-new.XXXXXX")" || { rm -rf -- "$run_tmp"; return 1; }
    if ! cp -f -- "$unpack/xray" "$staged_target" || ! chmod 0755 -- "$staged_target" || ! mv -f -- "$staged_target" "$target"; then
        rm -f -- "$staged_target" 2>/dev/null || true
        rm -rf -- "$run_tmp"
        xmg_error "替换 $target 失败"
        return 1
    fi

    if [ "${XMG_CORE_GEODATA:-0}" = 1 ]; then
        local dat_dir="${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}" f="" staged_data=""
        [ ! -L "$dat_dir" ] || { rm -rf -- "$run_tmp"; return 1; }
        mkdir -p -- "$dat_dir" || { rm -rf -- "$run_tmp"; return 1; }
        for f in geoip.dat geosite.dat; do
            [ -f "$unpack/$f" ] || { rm -rf -- "$run_tmp"; xmg_error "官方资产缺少 geodata: $f"; return 1; }
            staged_data="$(mktemp "$dat_dir/.${f}.xmg.XXXXXX")" || { rm -rf -- "$run_tmp"; return 1; }
            if ! cp -p -- "$unpack/$f" "$staged_data" || ! mv -f -- "$staged_data" "$dat_dir/$f"; then
                rm -f -- "$staged_data" 2>/dev/null || true
                rm -rf -- "$run_tmp"
                xmg_error "安装 geodata 失败: $f"
                return 1
            fi
        done
        xmg_info "地理数据已安装到 $dat_dir"
    fi
    rm -rf -- "$run_tmp"
    [ -x "$target" ] || { xmg_error "安装后未找到可执行文件: $target"; return 1; }
    xmg_info "内核已安装: $target ($("$target" version 2>/dev/null | head -n 1 || echo "$tag"))"
    return 0
}

# ===== systemd/OpenRC 服务注册桥接 =====
_xmg_core_ensure_xray_module() {
    if ! declare -F xmg_xray_patch_systemd_unit >/dev/null 2>&1; then
        local xray_file=""
        xray_file="${XMG_LIB_DIR:-$(dirname "${BASH_SOURCE[0]}")}/xray.sh"
        if [ -r "$xray_file" ]; then
            # shellcheck source=/dev/null
            source "$xray_file"
        fi
    fi
}

xmg_core_patch_systemd_unit() {
    _xmg_core_ensure_xray_module
    xmg_xray_patch_systemd_unit "$@"
}

# ===== 临时解压目录解析 =====
xmg_core_resolve_tmpdir() {
    local use_physical=0 mem_prof="" tmp_fs="${MOCK_TMP_FS:-}" tmp_avail_kb="${MOCK_TMP_AVAIL_KB:-}"
    if declare -F xmg_detect_mem_profile >/dev/null 2>&1; then
        mem_prof="$(xmg_detect_mem_profile 2>/dev/null || true)"
    fi
    if [ "$mem_prof" = "extreme_low" ]; then
        use_physical=1
    else
        if [ -z "$tmp_avail_kb" ] && command -v df >/dev/null 2>&1; then
            tmp_avail_kb="$(LC_ALL=C df -Pk /tmp 2>/dev/null | awk 'NR > 1 { value=$4 } END { print value }')" || tmp_avail_kb=""
        fi
        if [[ "$tmp_avail_kb" =~ ^[0-9]+$ ]] && [ "$tmp_avail_kb" -lt 102400 ]; then
            use_physical=1
        fi
    fi
    if [ "$use_physical" -eq 1 ]; then
        printf '%s\n' "${XMG_TMP_DIR:-${XMG_HOME:-/opt/xmg}/tmp}"
    else
        printf '%s\n' "/tmp"
    fi
}

# ===== 版本查询 =====
xmg_core_version() {
    local bin=""
    bin="$(xmg_xray_binary)" || {
        xmg_warn "未检测到 xray 内核，请先安装"
        return 1
    }
    local out=""
    out="$("$bin" version 2>/dev/null || true)"
    if [ -n "$out" ]; then
        printf '%s\n' "$out" | head -n 1
        return 0
    fi
    return 1
}

xmg_core_status() {
    declare -F xmg_state_init >/dev/null 2>&1 && xmg_state_init
    local channel
    channel="$(xmg_state_get XRAY_CHANNEL)"
    printf '内核通道: %s\n' "$channel"
    if [ "$channel" = "pinned" ]; then
        printf '锁定版本: %s\n' "$(xmg_state_get XRAY_PINNED_VERSION)"
    fi
    local v=""
    v="$(xmg_core_version 2>/dev/null || true)"
    if [ -n "$v" ]; then
        printf '当前版本: %s\n' "$v"
    else
        printf '当前版本: (未安装)\n'
    fi
}

# ===== 内存体检 =====
# 低配机型（0.5C/215MB）下载与解压内核时内存峰值可能超限，
# 安装前体检并在不足时告警（不阻断，见 spec §7.4）。
# 可用内存 / 有效内存的计算已下沉到 detect.sh（GOMEMLIMIT 与分流分档共用同一真源）。
XMG_MEM_CHECK_MB="${XMG_MEM_CHECK_MB:-256}"

# 内存体检报告：总内存 / 可用内存 / 有效内存 三个口径分开写。
# 原来只写「low，可用: 218MB」会让用户以为判定错了（218MB 怎么不是极低档），
# 实际 profile 看的是标称总内存，GOMEMLIMIT 看的是有效内存，三者不是一回事。
_xmg_core_memcheck_report() {
    local label="${1:-低配}" avail_mb="${2:-0}"
    local total_mb="" eff_mb="" limit="" procs=""
    if declare -F xmg_detect_mem_total_mb >/dev/null 2>&1; then
        total_mb="$(xmg_detect_mem_total_mb 2>/dev/null || printf 0)"
    fi
    [[ "$total_mb" =~ ^[0-9]+$ ]] || total_mb=0
    if declare -F _xmg_xray_effective_mem_mb >/dev/null 2>&1; then
        eff_mb="$(_xmg_xray_effective_mem_mb 2>/dev/null || printf 0)"
    fi
    [[ "$eff_mb" =~ ^[0-9]+$ ]] || eff_mb="$total_mb"
    limit="$(xmg_xray_gomemlimit 2>/dev/null || printf '32MiB')"
    if declare -F xmg_xray_gomaxprocs >/dev/null 2>&1; then
        procs="$(xmg_xray_gomaxprocs 2>/dev/null || true)"
    fi
    xmg_info "检测到${label}内存模式 (总内存 ${total_mb}MB / 可用 ${avail_mb}MB)"
    xmg_info "已自动应用内存抑制 (GOMEMLIMIT=${limit}，按有效内存 ${eff_mb}MB 档) 与并发限制 (GOMAXPROCS=${procs:-按机型自适应})，允许继续安装"
}

# 内存体检：低于阈值时告警并返回 1；无法读取时告警并返回 0（不阻断）；
# 对 <= 256MB (extreme_low) 机器放行并提示按机型计算的 Go 内存抑制。
xmg_core_memcheck() {
    local threshold="${1:-$XMG_MEM_CHECK_MB}"
    local mb=""
    # memcheck 可能被独立调用（未经过 drop-in 生成），此时 xray.sh 尚未加载，
    # 否则 GOMEMLIMIT/GOMAXPROCS 提示会退回硬编码兜底值。
    _xmg_core_ensure_xray_module

    if ! mb="$(xmg_mem_available_mb)"; then
        xmg_warn "无法读取内存信息，跳过内存体检"
        return 0
    fi

    local profile=""
    if declare -F xmg_detect_mem_profile >/dev/null 2>&1; then
        profile="$(xmg_detect_mem_profile 2>/dev/null || true)"
    fi

    # 极低内存机器（<= 256MB，如 215MB）：
    # 当 profile 为 extreme_low 且未显式指定高于 256MB 的检查阈值时：
    # 不再报致命警告或强推 swap（容器环境往往无法创建 swap），
    # 而是展示极低内存模式，提示已自动应用按机型计算的抑制参数，允许继续安装。
    if [ "$profile" = "extreme_low" ] && [ "$threshold" -le 256 ]; then
        _xmg_core_memcheck_report "极低" "$mb"
        return 0
    fi

    # 小内存机器（low 档 <= 512MB，如 331MB）：可用内存已达 128MB 以上且未显式指定超大阈值时放行
    if [ "$profile" = "low" ] && [ "$threshold" -le 256 ] && [ "$mb" -ge 128 ]; then
        _xmg_core_memcheck_report "低配" "$mb"
        return 0
    fi

    if [ "$mb" -lt "$threshold" ]; then
        xmg_warn "可用内存仅 ${mb}MB，低于建议阈值 ${threshold}MB"
        xmg_warn "下载与解压 Xray 内核时内存峰值可能超出，建议先配置 swap"
        xmg_warn "可执行: xmg tune   (创建 swap 后再重试)"
        return 1
    fi

    xmg_info "内存体检通过: ${mb}MB"
    return 0
}

# ===== 菜单 =====
xmg_core_menu() {
    declare -F xmg_state_init >/dev/null 2>&1 && xmg_state_init
    local choice="" ver=""
    while true; do
        clear
        echo "========== Xray 内核管理 =========="
        xmg_core_status
        echo
        echo "1. 安装/更新到预览版"
        echo "2. 安装/更新到稳定版"
        echo "3. 安装指定版本"
        echo "4. 查看当前版本"
        echo "5. 查看内核状态"
        echo "0. 返回"
        echo
        printf "请选择: "
        read -r choice || return 0

        case "$choice" in
            1)
                { xmg_core_channel_set preview && xmg_core_install; } || true
                xmg_pause
                ;;
            2)
                { xmg_core_channel_set stable && xmg_core_install; } || true
                xmg_pause
                ;;
            3)
                printf "请输入版本号 (如 v25.8.3): " >&2
                read -r ver || return 0
                { xmg_core_channel_set pinned "$ver" && xmg_core_install; } || true
                xmg_pause
                ;;
            4)
                xmg_core_version || true
                xmg_pause
                ;;
            5)
                xmg_core_status || true
                xmg_pause
                ;;
            0)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                xmg_pause
                ;;
        esac
    done
}
