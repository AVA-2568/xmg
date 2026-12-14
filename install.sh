#!/usr/bin/env bash
# shellcheck shell=bash
# coding: utf-8
#
# install.sh - XMG 安装脚本
#
# 说明：
#   - 优先从当前源码目录安装
#   - 如果未检测到完整本地源码，则从 GitHub Raw 安装
#   - 所有 XMG 管理的文件集中安装到 /opt/xmg
#   - /usr/local/bin/xmg 仅作为命令入口软链接
#
# 使用方法：
#   sudo bash install.sh
#
# 可选环境变量：
#   XMG_HOME=/opt/xmg
#   XMG_BASE_URL=https://raw.githubusercontent.com/AVA-2568/xmg/main
#
# 注意事项：
#   - 需要 root 权限
#   - 依赖 curl 进行远程安装
#

# 必须在 set -o pipefail 前检查是否为 Bash
if [ -z "${BASH_VERSION:-}" ]; then
    echo "错误: 需要使用 bash 运行 install.sh" >&2
    if command -v apk >/dev/null 2>&1; then
        echo "Alpine 环境请先安装 bash 与 curl:" >&2
        echo "  apk add --no-cache bash curl" >&2
        echo "  bash install.sh" >&2
    else
        echo "示例: sudo bash install.sh" >&2
    fi
    exit 1
fi

unset BASH_ENV ENV 2>/dev/null || true
set -Eeuo pipefail
IFS=$'\n\t'

# 这里请按你的实际 GitHub 仓库 Raw 地址设置
# 如果你的仓库名实际是大写 XMG，请改为：
#   https://raw.githubusercontent.com/AVA-2568/XMG/main
XMG_BASE_URL="${XMG_BASE_URL:-https://raw.githubusercontent.com/AVA-2568/xmg/main}"

# ============================================================
# XMG 统一安装目录
# ============================================================
# 真实安装目录：/opt/xmg
# 命令入口：/usr/local/bin/xmg -> /opt/xmg/bin/xmg
XMG_HOME="${XMG_HOME:-/opt/xmg}"

XMG_BIN_DIR="${XMG_BIN_DIR:-$XMG_HOME/bin}"
XMG_LIB_DIR="${XMG_LIB_DIR:-$XMG_HOME/lib}"
XMG_ETC_DIR="${XMG_ETC_DIR:-$XMG_HOME/etc}"
XMG_RUN_DIR="${XMG_RUN_DIR:-$XMG_HOME/run}"
XMG_LOG_DIR="${XMG_LOG_DIR:-$XMG_HOME/log}"
XMG_BACKUP_DIR="${XMG_BACKUP_DIR:-$XMG_HOME/backups}"
XMG_XRAY_DIR="${XMG_XRAY_DIR:-$XMG_HOME/xray}"

XMG_BIN="${XMG_BIN:-$XMG_BIN_DIR/xmg}"
XMG_LINK="${XMG_LINK:-/usr/local/bin/xmg}"

XMG_XRAY_CONFIG="${XMG_XRAY_CONFIG:-$XMG_XRAY_DIR/config.json}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

red() {
    printf '\033[31m%s\033[0m\n' "$*" >&2
}

green() {
    printf '\033[32m%s\033[0m\n' "$*"
}

yellow() {
    printf '\033[33m%s\033[0m\n' "$*" >&2
}

die() {
    red "错误: $*"
    exit 1
}

need_root() {
    [ "${EUID:-$(id -u)}" -eq 0 ] || die "请使用 root 执行安装，例如: sudo bash install.sh"
}

cmd_exists() {
    command -v "$1" >/dev/null 2>&1
}

ensure_dependencies() {
    local missing=()
    local dep=""
    for dep in bash curl jq openssl ca-certificates; do
        if [ "$dep" = "ca-certificates" ]; then
            [ -d /etc/ssl/certs ] || missing+=("$dep")
        elif ! cmd_exists "$dep"; then
            missing+=("$dep")
        fi
    done

    if [ "${#missing[@]}" -eq 0 ]; then
        green "✓ 系统运行环境已就绪 (bash, curl, jq, openssl, ca-certificates)"
        return 0
    fi

    local missing_text=""
    printf -v missing_text '%s ' "${missing[@]}"
    missing_text="${missing_text% }"
    yellow "检测到未安装的基础依赖: $missing_text，正在配置系统运行环境..."
    if cmd_exists apt-get; then
        export DEBIAN_FRONTEND=noninteractive
        export NEEDRESTART_MODE=a
        export UCF_FORCE_CONFFOLD=1
        (apt-get -o DPkg::Lock::Timeout=60 update -y -q && apt-get -o DPkg::Lock::Timeout=60 -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" install -y -q "${missing[@]}") >/dev/null 2>&1 || true
    elif cmd_exists apk; then
        # Alpine：ca-certificates 由 ca-certificates-bundle 提供，jq 非必需
        (apk update -q && apk add --no-cache "${missing[@]}") >/dev/null 2>&1 || \
            apk add --no-cache "${missing[@]}" >/dev/null 2>&1 || true
    elif cmd_exists dnf; then
        dnf install -y -q "${missing[@]}" >/dev/null 2>&1 || true
    elif cmd_exists yum; then
        yum install -y -q "${missing[@]}" >/dev/null 2>&1 || true
    elif cmd_exists pacman; then
        pacman -Sy --noconfirm "${missing[@]}" >/dev/null 2>&1 || true
    elif cmd_exists zypper; then
        zypper --non-interactive install "${missing[@]}" >/dev/null 2>&1 || true
    fi

    local still_missing=()
    for dep in "${missing[@]}"; do
        if [ "$dep" = "ca-certificates" ]; then
            [ -d /etc/ssl/certs ] || still_missing+=("$dep")
        elif ! cmd_exists "$dep"; then
            still_missing+=("$dep")
        fi
    done

    if [ "${#still_missing[@]}" -eq 0 ]; then
        green "✓ 系统运行环境配置完成 (已安装: ${missing[*]})"
    else
        yellow "提示: 部分依赖未能自动安装: ${still_missing[*]}"
        if ! cmd_exists jq; then
            yellow "      XMG 纯 Bash 内建引擎已生效，无需 jq 亦可稳定生成配置"
        fi
    fi
    return 0
}

ensure_jq() {
    ensure_dependencies
}

manifest_local_path() {
    printf '%s\n' "$SCRIPT_DIR/xmg.files"
}

install_dirs() {
    mkdir -p -- \
        "$XMG_BIN_DIR" "$XMG_LIB_DIR" "$XMG_ETC_DIR" "$XMG_ETC_DIR/xray" \
        "$XMG_RUN_DIR" "$XMG_LOG_DIR" "$XMG_BACKUP_DIR" "$XMG_XRAY_DIR" \
        "$XMG_HOME/templates" "$(dirname "$XMG_LINK")" || return 1
    chmod 755 -- "$XMG_HOME" "$XMG_BIN_DIR" "$XMG_LIB_DIR" "$XMG_RUN_DIR" "$XMG_LOG_DIR" || return 1
    chmod 700 -- "$XMG_ETC_DIR" "$XMG_ETC_DIR/xray" "$XMG_BACKUP_DIR" "$XMG_XRAY_DIR" || return 1
}

manifest_entry_validate() {
    local entry="${1:-}"
    [[ "$entry" != *..* ]] || return 1
    case "$entry" in
        xmg|xmg.files) return 0 ;;
        lib/*.sh) [[ "${entry#lib/}" != */* ]] ;;
        templates/*.json) [[ "${entry#templates/}" != */* ]] ;;
        *) return 1 ;;
    esac
}

manifest_entry_mode() {
    local entry="$1"

    manifest_entry_validate "$entry" || die "不支持的清单条目: $entry"

    case "$entry" in
        xmg)
            printf '0755'
            ;;
        lib/*.sh|xmg.files|templates/*.json)
            printf '0644'
            ;;
        *)
            die "不支持的清单条目: $entry"
            ;;
    esac
}

manifest_entry_dest() {
    local entry="$1"
    local base=""

    manifest_entry_validate "$entry" || die "不支持的清单条目: $entry"

    case "$entry" in
        xmg)
            printf '%s\n' "$XMG_BIN"
            ;;
        lib/*.sh)
            base="${entry##*/}"
            printf '%s/%s\n' "$XMG_LIB_DIR" "$base"
            ;;
        xmg.files)
            printf '%s/xmg.files\n' "$XMG_HOME"
            ;;
        templates/*.json)
            base="${entry##*/}"
            printf '%s/xray/%s\n' "$XMG_ETC_DIR" "$base"
            ;;
        *)
            die "不支持的清单条目: $entry"
            ;;
    esac
}

manifest_entry_local_src() {
    local entry="$1"

    manifest_entry_validate "$entry" || die "不支持的清单条目: $entry"
    printf '%s/%s\n' "$SCRIPT_DIR" "$entry"
}

# Parse and validate the complete manifest in the current shell. This avoids
# process substitution, whose producer failure is otherwise lost by callers.
_xmg_install_manifest_load() {
    local manifest="${1:-}" line="" entry=""
    local -A seen=()
    XMG_INSTALL_MANIFEST_ENTRIES=()
    [ -r "$manifest" ] || { red "模块清单不存在或不可读: $manifest"; return 1; }

    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [ -z "$line" ] && continue
        case "$line" in \#*) continue ;; esac
        if ! manifest_entry_validate "$line"; then red "不安全的清单条目: $line"; return 1; fi
        if [ -n "${seen[$line]+x}" ]; then red "清单条目重复: $line"; return 1; fi
        seen[$line]=1
        XMG_INSTALL_MANIFEST_ENTRIES+=("$line")
    done < "$manifest"

    [ "${#XMG_INSTALL_MANIFEST_ENTRIES[@]}" -gt 0 ] || { red "模块清单为空"; return 1; }
    local has_xmg=0 has_common=0 has_manifest=0
    for entry in "${XMG_INSTALL_MANIFEST_ENTRIES[@]}"; do
        case "$entry" in
            xmg) has_xmg=1 ;;
            lib/common.sh) has_common=1 ;;
            xmg.files) has_manifest=1 ;;
        esac
    done
    [ "$has_xmg" -eq 1 ] && [ "$has_common" -eq 1 ] && [ "$has_manifest" -eq 1 ] || {
        red "清单必须包含 xmg、lib/common.sh 与 xmg.files"
        return 1
    }
    return 0
}

_xmg_install_manifest_sources_validate() {
    local manifest="${1:-}" root="${2:-}" entry="" src=""
    [ -d "$root" ] || return 1
    _xmg_install_manifest_load "$manifest" || return 1
    for entry in "${XMG_INSTALL_MANIFEST_ENTRIES[@]}"; do
        src="$root/$entry"
        [ -f "$src" ] || { red "安装清单引用的文件不存在: $entry"; return 1; }
        case "$entry" in
            xmg|lib/*.sh)
                if ! bash -n "$src" >/dev/null 2>&1; then
                    red "Bash 语法校验失败，拒绝安装: $entry"
                    return 1
                fi
                ;;
        esac
    done
    return 0
}
download_to_temp() {
    local url="${1:-}" tmp=""
    cmd_exists curl || { red "curl 不存在，请先安装 curl"; return 1; }
    [ -n "$url" ] || { red "下载 URL 为空"; return 1; }
    tmp="$(mktemp)" || { red "创建临时文件失败"; return 1; }
    if ! curl -fsSL --connect-timeout 8 --max-time 20 "$url" -o "$tmp" 2>/dev/null || [ ! -s "$tmp" ]; then
        rm -f -- "$tmp"
        red "官方源下载失败: $url (未尝试第三方镜像或备用源)"
        return 1
    fi
    printf '%s\n' "$tmp"
}
install_one_file() {
    local src="${1:-}" dst="${2:-}" mode="${3:-}" staged=""
    [ -f "$src" ] && [ -n "$dst" ] && [ -n "$mode" ] || return 1
    mkdir -p -- "$(dirname "$dst")" || return 1
    staged="$(mktemp "${dst}.xmg-install.XXXXXX")" || { red "无法创建安装暂存文件: $dst"; return 1; }
    if ! cp -f -- "$src" "$staged"; then
        rm -f -- "$staged"
        red "暂存安装文件失败: $dst"
        return 1
    fi
    if ! chmod "$mode" "$staged"; then
        rm -f -- "$staged"
        red "设置暂存文件权限失败: $dst"
        return 1
    fi
    chown root:root "$staged" 2>/dev/null || true
    if ! mv -f -- "$staged" "$dst"; then
        rm -f -- "$staged"
        red "原子替换安装文件失败: $dst"
        return 1
    fi
    return 0
}
install_command_link() {
    local staged=""
    [ -x "$XMG_BIN" ] || { red "主程序不可执行: $XMG_BIN"; return 1; }
    mkdir -p -- "$(dirname "$XMG_LINK")" || return 1
    staged="$(mktemp -d "$(dirname "$XMG_LINK")/.xmg-link.XXXXXX")" || return 1
    if ! ln -s -- "$XMG_BIN" "$staged/xmg" || ! mv -f -- "$staged/xmg" "$XMG_LINK"; then
        rm -rf -- "$staged"
        red "原子替换命令入口失败: $XMG_LINK"
        return 1
    fi
    rmdir -- "$staged"
}

# 备份本次全部目标；任何文件或入口提交失败都恢复旧集合。
_xmg_install_commit_sources() {
    local root="${1:-}" entry="" src="" dst="" mode="" target="" i=0 rc=0 staged="" txn=""
    local -a targets=() sources=() modes=() snapshots=() existed=()
    _xmg_install_manifest_sources_validate "$root/xmg.files" "$root" || return 1
    for entry in "${XMG_INSTALL_MANIFEST_ENTRIES[@]}"; do
        src="$root/$entry"; dst="$(manifest_entry_dest "$entry")"; mode="$(manifest_entry_mode "$entry")"
        targets+=("$dst"); sources+=("$src"); modes+=("$mode")
        if [[ "$entry" == templates/*.json ]]; then
            targets+=("$XMG_HOME/templates/${entry##*/}"); sources+=("$src"); modes+=("$mode")
        fi
    done
    install_dirs || return 1
    txn="$(mktemp -d "${TMPDIR:-/tmp}/xmg-install-rollback.XXXXXX")" || return 1
    for i in "${!targets[@]}"; do
        target="${targets[$i]}"; snapshots[$i]="$txn/$i"
        if [ -e "$target" ] || [ -L "$target" ]; then
            [ -f "$target" ] || [ -L "$target" ] || { red "安装目标不是普通文件: $target"; rm -rf -- "$txn"; return 1; }
            cp -a -- "$target" "${snapshots[$i]}" || { rm -rf -- "$txn"; return 1; }
            existed[$i]=1
        else
            existed[$i]=0
        fi
    done
    for i in "${!targets[@]}"; do
        install_one_file "${sources[$i]}" "${targets[$i]}" "${modes[$i]}" || { rc=1; break; }
    done
    if [ "$rc" -eq 0 ]; then install_command_link || rc=$?; fi
    if [ "$rc" -ne 0 ]; then
        local restore_rc=0
        for i in "${!targets[@]}"; do
            target="${targets[$i]}"
            if [ "${existed[$i]}" = 1 ]; then
                staged="$(mktemp -d "$(dirname "$target")/.xmg-restore.XXXXXX")" || { restore_rc=1; continue; }
                if ! cp -a -- "${snapshots[$i]}" "$staged/file" || ! mv -f -- "$staged/file" "$target"; then restore_rc=1; fi
                rm -rf -- "$staged"
            else
                rm -f -- "$target" || restore_rc=1
            fi
        done
        if [ "$restore_rc" -eq 0 ]; then rm -rf -- "$txn"; else red "安装回滚不完整；保留快照: $txn"; fi
        return 1
    fi
    rm -rf -- "$txn"
    return 0
}

install_local() {
    local manifest=""
    ensure_jq || return 1
    manifest="$(manifest_local_path)"
    [ -f "$SCRIPT_DIR/xmg" ] && [ -d "$SCRIPT_DIR/lib" ] && [ -f "$manifest" ] || return 1
    _xmg_install_manifest_sources_validate "$manifest" "$SCRIPT_DIR" || return 1
    _xmg_install_commit_sources "$SCRIPT_DIR"
}
install_remote() {
    local manifest_tmp="" stage_dir="" entry="" src_tmp="" staged_src="" url="" rc=0
    ensure_jq || return 1
    manifest_tmp="$(download_to_temp "$XMG_BASE_URL/xmg.files")" || return 1
    stage_dir="$(mktemp -d "${TMPDIR:-/tmp}/xmg-install.XXXXXX")" || { rm -f -- "$manifest_tmp"; return 1; }
    if ! mkdir -p -- "$stage_dir/lib" "$stage_dir/templates" || ! cp -f -- "$manifest_tmp" "$stage_dir/xmg.files"; then
        rm -rf -- "$stage_dir"; rm -f -- "$manifest_tmp"; return 1
    fi
    if ! _xmg_install_manifest_load "$manifest_tmp"; then rm -rf -- "$stage_dir"; rm -f -- "$manifest_tmp"; return 1; fi
    for entry in "${XMG_INSTALL_MANIFEST_ENTRIES[@]}"; do
        [ "$entry" = xmg.files ] && continue
        url="$XMG_BASE_URL/$entry"
        src_tmp="$(download_to_temp "$url")" || { rm -rf -- "$stage_dir"; rm -f -- "$manifest_tmp"; return 1; }
        staged_src="$stage_dir/$entry"
        if ! mkdir -p -- "$(dirname -- "$staged_src")" || ! cp -f -- "$src_tmp" "$staged_src"; then
            rm -rf -- "$stage_dir"; rm -f -- "$manifest_tmp" "$src_tmp"; return 1
        fi
        rm -f -- "$src_tmp"
    done
    _xmg_install_commit_sources "$stage_dir" || rc=$?
    rm -rf -- "$stage_dir"; rm -f -- "$manifest_tmp"
    return "$rc"
}
verify_install() {
    local manifest=""
    local manifest_tmp=""
    local entry=""
    local dst=""
    local missing=0
    local used_local=0
    local link_target=""

    if [ -f "$(manifest_local_path)" ] && [ -f "$SCRIPT_DIR/xmg" ] && [ -d "$SCRIPT_DIR/lib" ]; then
        manifest="$(manifest_local_path)"
        used_local=1
    else
        manifest_tmp="$(download_to_temp "$XMG_BASE_URL/xmg.files")"
        manifest="$manifest_tmp"
        used_local=0
    fi

    if ! _xmg_install_manifest_load "$manifest"; then
        [ "$used_local" -eq 0 ] && rm -f -- "$manifest_tmp"
        red "安装清单校验失败"
        return 1
    fi
    for entry in "${XMG_INSTALL_MANIFEST_ENTRIES[@]}"; do
        dst="$(manifest_entry_dest "$entry")"
        if [ ! -r "$dst" ]; then
            red "[MISS] $dst"
            missing=$((missing + 1))
        else
            green "[OK]   $dst"
        fi
    done

    if [ "$used_local" -eq 0 ]; then
        rm -f -- "$manifest_tmp"
    fi

    if [ ! -L "$XMG_LINK" ]; then
        red "[MISS] $XMG_LINK 不是软链接"
        missing=$((missing + 1))
    else
        link_target="$(readlink "$XMG_LINK")"
        if [ "$link_target" != "$XMG_BIN" ]; then
            red "[MISS] $XMG_LINK 指向错误: $link_target"
            missing=$((missing + 1))
        else
            green "[OK]   $XMG_LINK -> $XMG_BIN"
        fi
    fi

    if [ "$missing" -ne 0 ]; then
        die "安装校验失败，缺失或异常 $missing 项"
    fi
}

auto_refresh_on_upgrade() {
    local state_f="$XMG_ETC_DIR/xray/state.env"
    local warp_env="$XMG_HOME/warp/warp.env"
    [ "${XMG_TEST_MODE:-0}" = "1" ] && return 0
    [ -x "$XMG_BIN" ] || return 0
    [ -f "$state_f" ] || [ -f "$warp_env" ] || return 0

    local w_on="" w_mode="" w_geo="" vless_on=0 vless_enc="" vless_dec="" vless_legacy_block=0 has_managed_inbound=0 _line="" _k="" _v=""
    if [ -f "$state_f" ]; then
        while IFS= read -r _line || [ -n "$_line" ]; do
            _line="${_line%$'\r'}"
            case "$_line" in
                ''|'#'*) continue ;;
                *=*) ;;
                *) continue ;;
            esac
            _k="${_line%%=*}"
            _v="${_line#*=}"
            _v="${_v//\"/}"
            _v="${_v//[[:space:]]/}"
            case "$_k" in
                WARP_ENABLED)  w_on="$_v" ;;
                WARP_MODE)     w_mode="$_v" ;;
                WARP_GEO_MODE) w_geo="$_v" ;;
                PROXY_VLESS_ENABLED)
                    [ "$_v" = "1" ] && { has_managed_inbound=1; vless_on=1; }
                    ;;
                PROXY_VLESS_ENCRYPTION) vless_enc="$_v" ;;
                PROXY_VLESS_DECRYPTION) vless_dec="$_v" ;;
                PROXY_SOCKS_ENABLED|PROXY_REALITY_ENABLED|PROXY_SS2022_ENABLED)
                    [ "$_v" = "1" ] && has_managed_inbound=1
                    ;;
            esac
        done < "$state_f"
    fi
    if [ -f "$warp_env" ]; then
        while IFS= read -r _line || [ -n "$_line" ]; do
            _line="${_line%$'\r'}"
            case "$_line" in
                ''|'#'*) continue ;;
                *=*) ;;
                *) continue ;;
            esac
            _k="${_line%%=*}"
            _v="${_line#*=}"
            _v="${_v//\"/}"
            _v="${_v//[[:space:]]/}"
            case "$_k" in
                WARP_ENABLED)  [ -n "$w_on" ]   || w_on="$_v" ;;
                WARP_MODE)     [ -n "$w_mode" ] || w_mode="$_v" ;;
                WARP_GEO_MODE) [ -n "$w_geo" ]  || w_geo="$_v" ;;
            esac
        done < "$warp_env"
    fi
    case "$w_mode" in
        global|routing) ;;
        *) w_mode="global" ;;
    esac

    if [ "$vless_on" = "1" ]; then
        if [ -z "$vless_enc" ] || [ "$vless_enc" = "none" ] || [ -z "$vless_dec" ] || [ "$vless_dec" = "none" ] || [ "$vless_enc" = "$vless_dec" ]; then
            vless_legacy_block=1
        fi
    fi

    if [ "$vless_legacy_block" = "1" ]; then
        yellow "检测到缺少有效密钥的旧 VLESS+TLS 节点；升级不会自动迁移、重渲染或重启。请先重新配置节点，再手动执行 xmg xray restart。"
        return 0
    fi

    echo
    green "检测到已有配置，正在按新版本同步状态、全量重渲染并单次重启 Xray 核心..."
    # 管线顺序：1. 同步 WARP 状态(不重启) -> 2. 全量重渲染 Proxy+WARP 配置(不重启) -> 3. 单次硬重启核心
    if [ "$w_on" = "1" ]; then
        if [ "$w_mode" = "routing" ] && [ -n "$w_geo" ]; then
            XMG_PROXY_NO_RELOAD=1 "$XMG_BIN" warp enable routing --geo "$w_geo" || yellow "WARP 状态同步失败，请手动执行: xmg warp enable routing"
        else
            XMG_PROXY_NO_RELOAD=1 "$XMG_BIN" warp enable "$w_mode" || yellow "WARP 状态同步失败，请手动执行: xmg warp enable $w_mode"
        fi
    fi
    if [ -f "$state_f" ] && [ "$has_managed_inbound" = "1" ]; then
        XMG_PROXY_NO_RELOAD=1 "$XMG_BIN" proxy apply || yellow "Proxy 配置重渲染失败，请手动执行: xmg proxy apply"
    fi
    "$XMG_BIN" xray restart || yellow "Xray 自动重启失败，请手动执行: xmg xray restart"
}

print_summary() {
    hash -r 2>/dev/null || true
    echo
    green "安装/更新完成"
    echo "命令入口: $XMG_LINK"
    echo "真实主程序: $XMG_BIN"
    echo "模块目录: $XMG_LIB_DIR"
    echo "配置目录: $XMG_ETC_DIR"
    echo "运行目录: $XMG_RUN_DIR"
    echo "日志目录: $XMG_LOG_DIR"
    echo "备份目录: $XMG_BACKUP_DIR"
    echo "Xray 配置目录: $XMG_XRAY_DIR"
    echo
    echo "执行命令 (当前终端已刷新，无需断开重连):"
    echo "  xmg"
    echo
    echo "源码目录测试:"
    echo "  XMG_LIB_DIR=./lib ./xmg"
}

main() {
    need_root

    echo "============================================================"
    echo "                 XMG 环境检查与系统安装"
    echo "============================================================"
    ensure_dependencies
    echo

    if [ -f "$SCRIPT_DIR/xmg" ] || [ -d "$SCRIPT_DIR/lib" ] || [ -f "$(manifest_local_path)" ]; then
        install_local || return $?
        green "已从本地源码安装 XMG"
    else
        yellow "未检测到本地源码，尝试从 GitHub Raw 安装"
        install_remote || return $?
        green "已从 GitHub Raw 安装 XMG"
    fi

    echo
    echo "安装文件校验："
    verify_install
    auto_refresh_on_upgrade

    print_summary
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    main "$@"
fi
