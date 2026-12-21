#!/usr/bin/env bash
# shellcheck shell=bash
# coding: utf-8
#
# update.sh - XMG 更新模块
#
# XMG_MENU_LABEL: 版本在线升级
#
# 说明：
#   - 从 GitHub 拉取最新版本并更新本地安装
#   - 版本对比：本地主程序 vs GitHub Raw 主程序中的 XMG_VERSION
#   - 原子替换与完整回滚保护 (lib, bin, templates, xmg.files)
#   - 绝不依赖 17 模块硬编码 fallback
#   - 所有 XMG 管理文件集中放在 /opt/xmg
#

# ===== 安全加载 =====
if [ "${XMG_UPDATE_SH_LOADED:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi
XMG_UPDATE_SH_LOADED=1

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

# ===== 默认配置 =====
XMG_UPDATE_BRANCH="${XMG_UPDATE_BRANCH:-main}"
XMG_UPDATE_REPO="${XMG_UPDATE_REPO:-AVA-2568/xmg}"
XMG_UPDATE_FORCE="${XMG_UPDATE_FORCE:-0}"
XMG_UPDATE_SKIP_VERIFY="${XMG_UPDATE_SKIP_VERIFY:-0}"

# ===== 依赖 common.sh 的路径变量 =====
XMG_HOME="${XMG_HOME:-/opt/xmg}"
XMG_LIB_DIR="${XMG_LIB_DIR:-$XMG_HOME/lib}"
XMG_ETC_DIR="${XMG_ETC_DIR:-$XMG_HOME/etc}"
XMG_LOG_DIR="${XMG_LOG_DIR:-$XMG_HOME/log}"
XMG_BACKUP_DIR="${XMG_BACKUP_DIR:-$XMG_HOME/backups}"
XMG_BIN="${XMG_BIN:-$XMG_HOME/bin/xmg}"
XMG_LINK="${XMG_LINK:-/usr/local/bin/xmg}"
XMG_XRAY_CONFIG="${XMG_XRAY_CONFIG:-$XMG_HOME/xray/config.json}"

# ===== 版本检测 =====

# 从文件内容提取 XMG_VERSION（主程序中的定义形如 XMG_VERSION="${XMG_VERSION:-x.y.z}"）
xmg_update_extract_version() {
    local file="$1"
    local v=""

    [ -r "$file" ] || return 1

    v="$(sed -n 's/.*XMG_VERSION:-\([0-9][0-9.]*\).*/\1/p' "$file" | head -1)"
    [ -n "$v" ] || return 1

    printf '%s\n' "$v"
}

xmg_update_current_version() {
    local v=""

    if [ -x "$XMG_BIN" ]; then
        v="$("$XMG_BIN" version 2>/dev/null | awk '{print $2}')"
        [ -n "$v" ] && { printf '%s\n' "$v"; return 0; }
    fi

    xmg_update_extract_version "$XMG_BIN" || printf 'unknown\n'
}

xmg_update_latest_version() {
    local url="https://raw.githubusercontent.com/$XMG_UPDATE_REPO/$XMG_UPDATE_BRANCH/xmg"
    local tmp=""

    tmp="$(mktemp)" || { printf 'unknown\n'; return 0; }

    if xmg_cmd_exists curl; then
        curl -fsSL --connect-timeout 5 --max-time 15 "$url" -o "$tmp" 2>/dev/null || { rm -f "$tmp"; printf 'unknown\n'; return 0; }
    elif xmg_cmd_exists wget; then
        wget -q -T 15 --tries=1 -O "$tmp" "$url" 2>/dev/null || { rm -f "$tmp"; printf 'unknown\n'; return 0; }
    else
        rm -f "$tmp"
        printf 'unknown\n'
        return 0
    fi

    xmg_update_extract_version "$tmp" || printf 'unknown\n'
    rm -f "$tmp"
}

# 返回值约定：0 = 有可用更新；1 = 无更新或无法确定
xmg_update_check_updates() {
    local current_version=""
    local latest_version=""

    current_version="$(xmg_update_current_version)"
    latest_version="$(xmg_update_latest_version)"

    echo "当前版本: $current_version"
    echo "最新版本: $latest_version ($XMG_UPDATE_REPO@$XMG_UPDATE_BRANCH)"

    if [ "$current_version" != "unknown" ] \
        && [ "$latest_version" != "unknown" ] \
        && [ "$current_version" != "$latest_version" ]; then
        return 0
    fi

    return 1
}

# ===== 清单刷新 =====
# Validate the complete upstream inventory before touching the installed tree.
_xmg_update_manifest_load() {
    local manifest="${1:-}" line="" entry=""
    local -A seen=()
    XMG_UPDATE_MANIFEST_ENTRIES=()
    [ -r "$manifest" ] || { xmg_error "更新清单不存在或不可读: $manifest"; return 1; }
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [ -z "$line" ] && continue
        case "$line" in \#*) continue ;; esac
        case "$line" in
            xmg|xmg.files) ;;
            lib/*.sh) [[ "${line#lib/}" != */* ]] || { xmg_error "更新清单路径层级非法: $line"; return 1; } ;;
            templates/*.json) [[ "${line#templates/}" != */* ]] || { xmg_error "更新清单路径层级非法: $line"; return 1; } ;;
            *) xmg_error "更新清单包含非法路径: $line"; return 1 ;;
        esac
        [[ "$line" != *..* ]] || { xmg_error "更新清单包含路径穿越: $line"; return 1; }
        [ -z "${seen[$line]+x}" ] || { xmg_error "更新清单条目重复: $line"; return 1; }
        seen[$line]=1
        XMG_UPDATE_MANIFEST_ENTRIES+=("$line")
    done < "$manifest"
    local has_xmg=0 has_common=0 has_manifest=0
    for entry in "${XMG_UPDATE_MANIFEST_ENTRIES[@]}"; do
        case "$entry" in xmg) has_xmg=1 ;; lib/common.sh) has_common=1 ;; xmg.files) has_manifest=1 ;; esac
    done
    [ "${#XMG_UPDATE_MANIFEST_ENTRIES[@]}" -gt 0 ] && [ "$has_xmg" -eq 1 ] && [ "$has_common" -eq 1 ] && [ "$has_manifest" -eq 1 ] || {
        xmg_error "更新清单必须含 xmg、lib/common.sh 与 xmg.files"; return 1;
    }
    return 0
}

_xmg_update_validate_source() {
    local root="${1:-}" manifest="${2:-}" entry="" src=""
    _xmg_update_manifest_load "$manifest" || return 1
    for entry in "${XMG_UPDATE_MANIFEST_ENTRIES[@]}"; do
        src="$root/$entry"
        if [ "$entry" = "xmg" ] && [ ! -f "$src" ] && [ -f "$root/bin/xmg" ]; then src="$root/bin/xmg"; fi
        [ -f "$src" ] || { xmg_error "更新清单引用的文件缺失: $entry"; return 1; }
        case "$entry" in xmg|lib/*.sh) bash -n "$src" >/dev/null 2>&1 || { xmg_error "更新文件语法校验失败: $entry"; return 1; } ;; esac
    done
    return 0
}

_xmg_update_restore_components() {
    local backup_dir="${1:-}" root="${2:-$XMG_HOME}" comp="" saved="" target="" work="" staged="" displaced=""
    [ -d "$backup_dir" ] && [ -d "$root" ] || return 1
    for comp in lib bin templates xmg.files; do
        saved="$backup_dir/$comp"; target="$root/$comp"
        if [ -e "$saved" ] || [ -L "$saved" ]; then
            work="$(mktemp -d "$root/.rollback.XXXXXX")" || return 1
            staged="$work/$comp"
            if ! cp -a -- "$saved" "$staged"; then rm -rf -- "$work"; return 1; fi
            displaced="$root/.${comp}.rollback-old.$$.$RANDOM"
            if [ -e "$target" ] || [ -L "$target" ]; then
                if ! mv -- "$target" "$displaced"; then rm -rf -- "$work"; return 1; fi
            fi
            if ! mv -- "$staged" "$target"; then
                if [ -e "$displaced" ] || [ -L "$displaced" ]; then mv -- "$displaced" "$target" 2>/dev/null || true; fi
                rm -rf -- "$work"; return 1
            fi
            rm -rf -- "$displaced" "$work"
        elif [ -e "$target" ] || [ -L "$target" ]; then
            rm -rf -- "$target" || return 1
        fi
    done
    return 0
}

_xmg_update_transaction_target_allowed() {
    local target="${1:-}" name=""
    case "$target" in
        "$XMG_HOME/lib"|"$XMG_HOME/bin"|"$XMG_HOME/templates"|"$XMG_HOME/xmg.files"|"$XMG_LINK") return 0 ;;
        "$XMG_ETC_DIR/xray/"*.json)
            name="${target#"$XMG_ETC_DIR/xray/"}"
            [[ "$name" == *.json && "$name" != *..* && "$name" != */* ]] ;;
        *) return 1 ;;
    esac
}

_xmg_update_snapshot_transaction() {
    local backup_dir="${1:-}" target="" index=0 existed=0 txn_dir="${1:-}/.transaction"
    shift
    local -a targets=("$@")
    local -A seen=()
    mkdir -p -- "$txn_dir/snapshots" || return 1
    : > "$txn_dir/targets.nul" || return 1
    for target in "${targets[@]}"; do
        _xmg_update_transaction_target_allowed "$target" || return 1
        [ -z "${seen[$target]+x}" ] || return 1
        seen[$target]=1
        if [ -e "$target" ] || [ -L "$target" ]; then
            existed=1
            cp -a -- "$target" "$txn_dir/snapshots/$index" || return 1
        else
            existed=0
        fi
        printf '%s\0%s\0%s\0' "$target" "$txn_dir/snapshots/$index" "$existed" >> "$txn_dir/targets.nul" || return 1
        index=$((index + 1))
    done
    [ "$index" -gt 0 ] || return 1
    printf '%s\n' "$index" > "$txn_dir/target-count" || return 1
    return 0
}

_xmg_update_restore_transaction() {
    local backup_dir="${1:-}" txn_dir="${1:-}/.transaction" target="" snapshot="" existed="" work="" displaced="" rc=0 index=0
    local -a targets=() snapshots=() states=()
    local -A seen=()
    local expected_count="" mandatory=""
    local -a required=("$XMG_HOME/lib" "$XMG_HOME/bin" "$XMG_HOME/templates" "$XMG_HOME/xmg.files" "$XMG_LINK")
    [ -r "$txn_dir/targets.nul" ] && [ -r "$txn_dir/target-count" ] || return 2
    IFS= read -r expected_count < "$txn_dir/target-count" || return 1
    [[ "$expected_count" =~ ^[1-9][0-9]*$ ]] || return 1
    while :; do
        target=""
        if ! IFS= read -r -d '' target; then [ -z "$target" ] || return 1; break; fi
        IFS= read -r -d '' snapshot || return 1
        IFS= read -r -d '' existed || return 1
        _xmg_update_transaction_target_allowed "$target" || return 1
        [ -z "${seen[$target]+x}" ] || return 1
        seen[$target]=1
        [ "$snapshot" = "$txn_dir/snapshots/$index" ] || return 1
        case "$existed" in
            0) ;;
            1) [ -e "$snapshot" ] || [ -L "$snapshot" ] || return 1 ;;
            *) return 1 ;;
        esac
        targets+=("$target"); snapshots+=("$snapshot"); states+=("$existed")
        index=$((index + 1))
    done < "$txn_dir/targets.nul"
    [ "$index" -eq "$expected_count" ] || return 1
    for mandatory in "${required[@]}"; do [ -n "${seen[$mandatory]+x}" ] || return 1; done

    for ((index = 0; index < ${#targets[@]}; index++)); do
        target="${targets[$index]}"; snapshot="${snapshots[$index]}"; existed="${states[$index]}"
        if [ "$existed" = 1 ]; then
            work="$(mktemp -d "$(dirname -- "$target")/.xmg-restore.XXXXXX")" || { rc=1; continue; }
            if ! cp -a -- "$snapshot" "$work/item"; then rm -rf -- "$work"; rc=1; continue; fi
            if [ -e "$target" ] || [ -L "$target" ]; then
                displaced="$work/displaced"
                if ! mv -- "$target" "$displaced"; then rm -rf -- "$work"; rc=1; continue; fi
            else
                displaced=""
            fi
            if ! mv -- "$work/item" "$target"; then
                [ -z "$displaced" ] || mv -- "$displaced" "$target" 2>/dev/null || true
                rm -rf -- "$work"; rc=1; continue
            fi
            rm -rf -- "$work"
        else
            rm -rf -- "$target" || rc=1
        fi
    done
    return "$rc"
}
# ===== 原子替换与完整回滚 =====
xmg_update_apply_atomic() {
    local src_dir="${1:-}" src_bin="" src_manifest="" staging_dir="" backup_dir="" txn_rc=0
    local f="" entry="" comp="" new="" old="" link_stage="" tpl="" i=0 keep="${XMG_BACKUP_KEEP:-5}"
    local -a txn_targets=("$XMG_HOME/lib" "$XMG_HOME/bin" "$XMG_HOME/templates" "$XMG_HOME/xmg.files")
    [ -d "$src_dir" ] || { xmg_error "更新源目录不存在: $src_dir"; return 1; }
    src_bin="$src_dir/xmg"; [ -f "$src_bin" ] || src_bin="$src_dir/bin/xmg"
    src_manifest="$src_dir/xmg.files"
    [ -f "$src_bin" ] && [ -d "$src_dir/lib" ] && [ -f "$src_manifest" ] || { xmg_error "更新源不完整: 缺少 xmg、lib 或 xmg.files"; return 1; }
    _xmg_update_validate_source "$src_dir" "$src_manifest" || return 1
    mkdir -p -- "$XMG_HOME" "$XMG_BACKUP_DIR" "$XMG_ETC_DIR/xray" "$(dirname -- "$XMG_LINK")" || return 1
    staging_dir="$(mktemp -d "$XMG_HOME/.staging_update.XXXXXX")" || { xmg_error "无法创建更新暂存目录"; return 1; }
    mkdir -p -- "$staging_dir/bin" "$staging_dir/lib" || { rm -rf -- "$staging_dir"; return 1; }
    if ! cp -f -- "$src_bin" "$staging_dir/bin/xmg" || ! chmod 0755 "$staging_dir/bin/xmg"; then rm -rf -- "$staging_dir"; return 1; fi
    for entry in "${XMG_UPDATE_MANIFEST_ENTRIES[@]}"; do
        case "$entry" in
            xmg|xmg.files) ;;
            lib/*.sh)
                f="$src_dir/$entry"
                cp -f -- "$f" "$staging_dir/lib/${entry##*/}" && chmod 0644 "$staging_dir/lib/${entry##*/}" || { rm -rf -- "$staging_dir"; return 1; }
                ;;
            templates/*.json)
                mkdir -p -- "$staging_dir/templates" || { rm -rf -- "$staging_dir"; return 1; }
                f="$src_dir/$entry"
                cp -f -- "$f" "$staging_dir/templates/${entry##*/}" || { rm -rf -- "$staging_dir"; return 1; }
                txn_targets+=("$XMG_ETC_DIR/xray/${entry##*/}")
                ;;
        esac
    done
    cp -f -- "$src_manifest" "$staging_dir/xmg.files" || { rm -rf -- "$staging_dir"; return 1; }
    for f in "$staging_dir/bin/xmg" "$staging_dir/lib/"*.sh; do
        [ -f "$f" ] || continue
        bash -n "$f" >/dev/null 2>&1 || { xmg_error "暂存文件语法校验失败: $f"; rm -rf -- "$staging_dir"; return 1; }
    done
    [ -x "$staging_dir/bin/xmg" ] && [ -f "$staging_dir/lib/common.sh" ] || { xmg_error "暂存包缺少关键运行文件"; rm -rf -- "$staging_dir"; return 1; }
    backup_dir="$(mktemp -d "$XMG_BACKUP_DIR/update_$(date +%Y%m%d_%H%M%S)_XXXXXX")" || { rm -rf -- "$staging_dir"; xmg_error "无法创建回滚备份"; return 1; }
    for comp in lib bin templates xmg.files; do
        if [ -e "$XMG_HOME/$comp" ] || [ -L "$XMG_HOME/$comp" ]; then
            cp -a -- "$XMG_HOME/$comp" "$backup_dir/$comp" || { xmg_error "更新前备份失败: $comp"; rm -rf -- "$staging_dir" "$backup_dir"; return 1; }
        fi
    done
    txn_targets+=("$XMG_LINK")
    if ! _xmg_update_snapshot_transaction "$backup_dir" "${txn_targets[@]}"; then
        xmg_error "更新事务快照失败，未修改已安装文件"
        rm -rf -- "$staging_dir" "$backup_dir"
        return 1
    fi
    for comp in lib bin templates xmg.files; do
        new="$staging_dir/$comp"; [ -e "$new" ] || continue
        old="$staging_dir/.old-$comp"
        if [ -e "$XMG_HOME/$comp" ] || [ -L "$XMG_HOME/$comp" ]; then mv -- "$XMG_HOME/$comp" "$old" || { txn_rc=1; break; }; fi
        if ! mv -- "$new" "$XMG_HOME/$comp"; then txn_rc=1; break; fi
    done
    if [ "$txn_rc" -eq 0 ]; then
        for entry in "${XMG_UPDATE_MANIFEST_ENTRIES[@]}"; do
            case "$entry" in
                templates/*.json)
                    tpl="$XMG_HOME/$entry"
                    cp -f -- "$tpl" "$XMG_ETC_DIR/xray/${entry##*/}" || { txn_rc=1; break; }
                    ;;
            esac
        done
    fi
    if [ "$txn_rc" -eq 0 ]; then
        link_stage="$(mktemp -d "$(dirname -- "$XMG_LINK")/.xmg-link.XXXXXX")" || txn_rc=1
        if [ "$txn_rc" -eq 0 ]; then
            if ! ln -s -- "$XMG_BIN" "$link_stage/xmg" || ! mv -f -- "$link_stage/xmg" "$XMG_LINK"; then txn_rc=1; fi
            rm -rf -- "$link_stage"
        fi
    fi
    if [ "$txn_rc" -ne 0 ]; then
        xmg_error "更新组件、运行模板或命令入口切换失败，正在完整回滚"
        _xmg_update_restore_transaction "$backup_dir" || xmg_error "自动回滚失败；请保留并检查备份: $backup_dir"
        rm -rf -- "$staging_dir"
        return 1
    fi
    rm -rf -- "$staging_dir"
    hash -r 2>/dev/null || true
    case "$keep" in ''|*[!0-9]*) keep=5 ;; esac
    if [ "$keep" -gt 0 ]; then
        local -a backups=()
        for f in "$XMG_BACKUP_DIR"/update_*; do [ -d "$f" ] && backups+=("$f"); done
        if [ "${#backups[@]}" -gt "$keep" ]; then
            mapfile -t backups < <(printf '%s\n' "${backups[@]}" | LC_ALL=C sort -r)
            for ((i = keep; i < ${#backups[@]}; i++)); do rm -rf -- "${backups[i]}"; done
        fi
    fi
    xmg_info "更新文件已原子切换并保留回滚备份: $backup_dir"
    return 0
}
# ===== 拉取更新 =====
xmg_update_pull() {
    local branch="${1:-$XMG_UPDATE_BRANCH}" rc=0
    xmg_update_pull_impl "$branch" || rc=$?
    if [ "$rc" -ne 0 ]; then xmg_error "更新失败 (rc=$rc)"; return "$rc"; fi
    return 0
}

xmg_update_pull_impl() {
    (
        local branch="${1:-$XMG_UPDATE_BRANCH}" tmp_dir="" archive_url="" listing="" extracted_dir="" entry=""
        case "$branch" in ''|*[!A-Za-z0-9._/-]*) xmg_error "分支名包含非法字符: $branch"; exit 2 ;; esac
        [[ "$branch" != *..* ]] || { xmg_error "分支名包含非法路径片段"; exit 2; }

        archive_url="https://github.com/$XMG_UPDATE_REPO/archive/refs/heads/$branch.tar.gz"
        tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/xmg-update.XXXXXX")" || { xmg_error "创建安全更新暂存目录失败"; exit 1; }
        # 在子 shell 内使用 EXIT trap：避免 RETURN trap 泄漏到调用方导致 tmp_dir unbound variable
        trap 'rm -rf -- "$tmp_dir"' EXIT
        xmg_info "从 GitHub 官方源拉取更新 (分支: $branch)"
        xmg_info "下载地址: $archive_url"

        if command -v curl >/dev/null 2>&1; then
            curl -fsSL --connect-timeout 8 --max-time 60 "$archive_url" -o "$tmp_dir/repo.tar.gz" 2>/dev/null || {
                xmg_error "GitHub 官方更新源下载失败；未尝试镜像或备用源"; exit 1;
            }
        elif command -v wget >/dev/null 2>&1; then
            wget -q -T 15 --tries=1 -O "$tmp_dir/repo.tar.gz" "$archive_url" 2>/dev/null || {
                xmg_error "GitHub 官方更新源下载失败；未尝试镜像或备用源"; exit 1;
            }
        else
            xmg_error "更新需要 curl 或 wget"; exit 1
        fi
        [ -s "$tmp_dir/repo.tar.gz" ] || { xmg_error "GitHub 官方更新包为空"; exit 1; }

        listing="$(tar -tzf "$tmp_dir/repo.tar.gz" 2>/dev/null)" || { xmg_error "GitHub 更新包不是有效 tar.gz"; exit 1; }
        while IFS= read -r entry; do
            case "/$entry/" in */../*|//* ) xmg_error "更新包包含越界路径: $entry"; exit 1 ;; esac
        done <<< "$listing"
        mkdir -m 0700 "$tmp_dir/unpack" || exit 1
        tar -xzf "$tmp_dir/repo.tar.gz" -C "$tmp_dir/unpack" || { xmg_error "更新包解压失败"; exit 1; }
        extracted_dir="$(find "$tmp_dir/unpack" -mindepth 1 -maxdepth 1 -type d -print -quit 2>/dev/null)"
        [ -n "$extracted_dir" ] || { xmg_error "GitHub 更新包目录结构异常"; exit 1; }
        xmg_update_apply_atomic "$extracted_dir" || exit $?
        exit 0
    )
}
# ===== 验证更新 =====
xmg_update_verify() {
    xmg_info "验证更新..."

    local errors=0

    # 检查主程序
    if [ ! -f "$XMG_BIN" ]; then
        xmg_warn "主程序不存在: $XMG_BIN"
        errors=$((errors + 1))
    elif [ ! -x "$XMG_BIN" ]; then
        xmg_warn "主程序不可执行: $XMG_BIN"
        errors=$((errors + 1))
    else
        xmg_info "主程序: OK ($XMG_BIN)"
    fi

    # 检查命令入口
    if [ ! -L "$XMG_LINK" ]; then
        xmg_warn "命令入口不是软链接: $XMG_LINK"
        errors=$((errors + 1))
    elif [ "$(readlink "$XMG_LINK")" != "$XMG_BIN" ]; then
        xmg_warn "命令入口指向错误: $XMG_LINK -> $(readlink "$XMG_LINK")"
        errors=$((errors + 1))
    else
        xmg_info "命令入口: OK ($XMG_LINK -> $XMG_BIN)"
    fi

    # 严格根据 xmg.files 清单校验，绝不使用 17 模块硬编码 fallback
    local core_modules=()
    local manifest="${XMG_HOME}/xmg.files"
    local line=""

    if [ ! -f "$manifest" ] || [ ! -r "$manifest" ]; then
        xmg_warn "清单文件不存在或不可读: $manifest"
        return 1
    fi

    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            ''|'#'*) continue ;;
            lib/*.sh) core_modules+=("${line#lib/}") ;;
        esac
    done < "$manifest"

    if [ "${#core_modules[@]}" -eq 0 ]; then
        xmg_warn "清单中未定义任何 lib/*.sh 模块"
        return 1
    fi

    local module=""
    for module in "${core_modules[@]}"; do
        if [ ! -f "$XMG_LIB_DIR/$module" ]; then
            xmg_warn "模块缺失: $XMG_LIB_DIR/$module"
            errors=$((errors + 1))
        else
            xmg_info "模块: OK ($XMG_LIB_DIR/$module)"
        fi
    done

    # 检查统一目录结构
    local required_dirs=("${XMG_BIN_DIR:-$XMG_HOME/bin}" "${XMG_LIB_DIR:-$XMG_HOME/lib}" "${XMG_ETC_DIR:-$XMG_HOME/etc}" "${XMG_RUN_DIR:-$XMG_HOME/run}" "${XMG_LOG_DIR:-$XMG_HOME/log}" "${XMG_BACKUP_DIR:-$XMG_HOME/backups}" "${XMG_XRAY_DIR:-$XMG_HOME/xray}")
    local dir=""
    for dir in "${required_dirs[@]}"; do
        if [ ! -d "$dir" ]; then
            xmg_warn "目录缺失: $dir"
            errors=$((errors + 1))
        fi
    done

    if [ "$errors" -eq 0 ]; then
        xmg_info "验证通过"
        return 0
    else
        xmg_warn "验证发现 $errors 个问题"
        return 1
    fi
}

# ===== 执行更新 =====
xmg_update_run() {
    local branch="${1:-$XMG_UPDATE_BRANCH}" force="${2:-$XMG_UPDATE_FORCE}" skip_verify="${3:-$XMG_UPDATE_SKIP_VERIFY}"
    local state_file="${XMG_STATE_FILE:-${XMG_ETC_DIR:-$XMG_HOME/etc}/xray/state.env}" warp_env="${XMG_WARP_ENV_FILE:-$XMG_HOME/warp/warp.env}"
    local warp_on="" legacy_warp_mode="" _has_managed_inbound=0 vless_on=0 vless_enc="" vless_dec="" vless_legacy_block=0 key="" value="" line="" post_rc=0 render_ok=1 restart_rc=0
    xmg_require_root || return $?

    xmg_info "开始更新 XMG"
    xmg_info "分支: $branch"
    xmg_info "目标目录: $XMG_HOME"
    if [ "$force" != "1" ]; then
        if xmg_update_check_updates; then
            if ! xmg_confirm "发现新版本，是否更新?"; then xmg_info "已取消"; return 0; fi
        else
            xmg_info "当前已是最新版本（或无法确定远端版本）"
            if ! xmg_confirm "是否强制重新安装?"; then xmg_info "已取消"; return 0; fi
        fi
    fi

    xmg_update_pull "$branch" || return $?
    if [ "$skip_verify" != "1" ]; then xmg_update_verify || return $?; fi

    if [ -f "$state_file" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%$'\r'}"
            case "$line" in
                ''|'#'*) continue ;;
                *=*) ;;
                *) continue ;;
            esac
            key="${line%%=*}"
            value="${line#*=}"
            value="${value//\"/}"; value="${value//[[:space:]]/}"
            case "$key" in
                WARP_ENABLED) warp_on="$value" ;;
                WARP_MODE) legacy_warp_mode="$value" ;;
                PROXY_VLESS_ENABLED) [ "$value" = "1" ] && { vless_on=1; _has_managed_inbound=1; } ;;
                PROXY_VLESS_ENCRYPTION) vless_enc="$value" ;;
                PROXY_VLESS_DECRYPTION) vless_dec="$value" ;;
                PROXY_SOCKS_ENABLED|PROXY_REALITY_ENABLED|PROXY_SS2022_ENABLED) [ "$value" = "1" ] && _has_managed_inbound=1 ;;
            esac
        done < "$state_file"
    fi
    if [ -f "$warp_env" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%$'\r'}"
            case "$line" in
                ''|'#'*) continue ;;
                *=*) ;;
                *) continue ;;
            esac
            key="${line%%=*}"
            value="${line#*=}"
            value="${value//\"/}"; value="${value//[[:space:]]/}"
            case "$key" in
                # warp.env 与 warp.sh/menu.sh/monitor.sh 保持同一权威优先级（warp.env 覆盖 state.env）
                WARP_ENABLED) [ -n "$value" ] && warp_on="$value" ;;
                WARP_MODE) [ -n "$legacy_warp_mode" ] || legacy_warp_mode="$value" ;;
            esac
        done < "$warp_env"
    fi
    if [ "$legacy_warp_mode" = "routing" ]; then
        xmg_info "提示：旧版 WARP 域名分流已升级为纯全局接管；Xray 回国/去广告/内网拦截已独立至 Xray 管理 (xmg xray geo status)"
    fi

    if [ "$vless_on" = "1" ]; then
        if [ -z "$vless_enc" ] || [ "$vless_enc" = "none" ] || [ -z "$vless_dec" ] || [ "$vless_dec" = "none" ] || [ "$vless_enc" = "$vless_dec" ]; then
            vless_legacy_block=1
        fi
    fi

    if [ "$vless_legacy_block" = "1" ]; then
        xmg_warn "检测到缺少有效密钥的旧 VLESS+TLS 节点；升级不会自动迁移、重渲染或重启。请先重新配置节点，再手动执行 xmg xray restart。"
    else
        if [ "$warp_on" = "1" ] && [ -x "$XMG_BIN" ]; then
            if XMG_PROXY_NO_RELOAD=1 "$XMG_BIN" warp enable global; then
                xmg_info "WARP 全局出站状态已同步"
            else
                xmg_warn "自动同步 WARP 失败，请手动执行: xmg warp enable"
                post_rc=1
            fi
        fi
        if [ -x "$XMG_BIN" ] && [ -f "$state_file" ]; then
            if [ "$_has_managed_inbound" = "1" ]; then
                xmg_info "检测到托管 SOCKS/VLESS/REALITY/SS2022 入站，使用更新版同步配置..."
                if XMG_PROXY_NO_RELOAD=1 "$XMG_BIN" proxy apply; then
                    xmg_info "托管代理配置同步完成"
                else
                    xmg_error "托管代理配置同步失败；跳过 Xray 重启以保护现网配置"
                    post_rc=1; render_ok=0
                fi
            else
                xmg_info "未启用托管入站，保留现有 Xray 配置文件"
            fi
        fi
        if [ "$render_ok" = "1" ] && { [ -s "${XMG_XRAY_CONFIG:-$XMG_HOME/xray/config.json}" ] || [ -f "$state_file" ] || [ "$warp_on" = "1" ]; }; then
            if [ -x "$XMG_BIN" ]; then
                "$XMG_BIN" xray restart || restart_rc=$?
            elif xmg_svc_supported; then
                xmg_svc_restart_verified "${XMG_XRAY_SERVICE:-xray}" 8 || restart_rc=$?
            fi
            if [ "$restart_rc" -ne 0 ]; then
                xmg_error "Xray 自动重启失败，请执行 xmg xray restart 检查服务状态"
                post_rc="$restart_rc"
            else
                xmg_info "Xray 已重启并确认 active"
            fi
        fi
    fi

    hash -r 2>/dev/null || true
    xmg_info "更新文件已安装"
    xmg_info "路径摘要: XMG_HOME=$XMG_HOME | 主程序=$XMG_BIN | 模块=$XMG_LIB_DIR"
    if [ -t 0 ] && [ -t 1 ] && xmg_confirm "是否立即原地重新载入最新版 XMG 菜单 (免断开重连)?"; then
        exec "$XMG_BIN" menu
    fi
    return "$post_rc"
}
# ===== 回滚更新 =====
_xmg_update_validate_backup_dir() {
    local candidate="${1:-}" backup_root="" candidate_real=""
    [ -d "$XMG_BACKUP_DIR" ] && [ -d "$candidate" ] && [ ! -L "$candidate" ] || return 1
    backup_root="$(cd -- "$XMG_BACKUP_DIR" 2>/dev/null && pwd -P)" || return 1
    candidate_real="$(cd -- "$candidate" 2>/dev/null && pwd -P)" || return 1
    [ "$(dirname -- "$candidate_real")" = "$backup_root" ] || return 1
    case "$(basename -- "$candidate_real")" in update_*) ;; *) return 1 ;; esac
    [ -d "$candidate_real/lib" ] && [ -d "$candidate_real/bin" ] && [ -f "$candidate_real/xmg.files" ] || return 1
    [ -f "$candidate_real/bin/xmg" ] && [ -f "$candidate_real/lib/common.sh" ] || return 1
    if [ -e "$candidate_real/.transaction" ] || [ -L "$candidate_real/.transaction" ]; then
        [ -d "$candidate_real/.transaction" ] && [ -r "$candidate_real/.transaction/targets.nul" ] || return 1
    fi
    return 0
}

xmg_update_rollback() {
    local backup_dir="${1:-}" backups=() dir="" i=0 choice="" rc=0 state_file="${XMG_STATE_FILE:-${XMG_ETC_DIR:-$XMG_HOME/etc}/xray/state.env}" vless_on=0 vless_enc="" vless_dec="" vless_legacy_block=0 key="" value="" line="" link_tmp=""
    xmg_require_root || return $?

    if [ -z "$backup_dir" ]; then
        if [ -d "$XMG_BACKUP_DIR" ]; then
            for dir in "$XMG_BACKUP_DIR"/update_*; do
                [ -d "$dir" ] && [ ! -L "$dir" ] && backups+=("$dir")
            done
        fi
        [ "${#backups[@]}" -gt 0 ] || { xmg_warn "没有可用的更新备份"; return 1; }
        printf '可用的备份:\n'
        for i in "${!backups[@]}"; do printf '%s. %s\n' "$((i + 1))" "${backups[$i]}"; done
        printf "请选择要回滚的备份: "
        read -r choice || return 1
        [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#backups[@]}" ] || { xmg_warn "无效选择"; return 1; }
        backup_dir="${backups[$((choice - 1))]}"
    fi

    _xmg_update_validate_backup_dir "$backup_dir" || { xmg_error "拒绝不安全或无效的更新备份路径: $backup_dir"; return 1; }
    xmg_info "从备份回滚: $backup_dir"
    local has_transaction=0
    if [ -r "$backup_dir/.transaction/targets.nul" ]; then
        _xmg_update_restore_transaction "$backup_dir" || { xmg_error "完整事务回滚失败；备份已保留: $backup_dir"; return 1; }
        has_transaction=1
    else
        _xmg_update_restore_components "$backup_dir" "$XMG_HOME" || { xmg_error "回滚文件恢复失败；备份已保留: $backup_dir"; return 1; }
    fi
    if [ "$has_transaction" -eq 0 ]; then
        mkdir -p -- "$(dirname "$XMG_LINK")" || return 1
        local link_stage=""
        link_stage="$(mktemp -d "$(dirname -- "$XMG_LINK")/.xmg-link-rollback.XXXXXX")" || return 1
        if ! ln -s -- "$XMG_BIN" "$link_stage/xmg" || ! mv -f -- "$link_stage/xmg" "$XMG_LINK"; then
            rm -rf -- "$link_stage"; xmg_error "回滚后命令入口恢复失败"; return 1
        fi
        rmdir -- "$link_stage" || return 1
    fi
    chmod 0755 "$XMG_BIN" 2>/dev/null || return 1
    hash -r 2>/dev/null || true

    if [ -f "$state_file" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            line="${line%$'\r'}"
            case "$line" in
                ''|'#'*) continue ;;
                *=*) ;;
                *) continue ;;
            esac
            key="${line%%=*}"
            value="${line#*=}"
            value="${value//\"/}"; value="${value//[[:space:]]/}"
            case "$key" in
                PROXY_VLESS_ENABLED) [ "$value" = "1" ] && vless_on=1 ;;
                PROXY_VLESS_ENCRYPTION) vless_enc="$value" ;;
                PROXY_VLESS_DECRYPTION) vless_dec="$value" ;;
            esac
        done < "$state_file"
    fi
    if [ "$vless_on" = "1" ]; then
        if [ -z "$vless_enc" ] || [ "$vless_enc" = "none" ] || [ -z "$vless_dec" ] || [ "$vless_dec" = "none" ] || [ "$vless_enc" = "$vless_dec" ]; then
            vless_legacy_block=1
        fi
    fi
    if [ "$vless_legacy_block" = "1" ]; then
        xmg_warn "检测到缺少有效密钥的旧 VLESS+TLS 节点；回滚不自动迁移配置或重启服务。请重新配置节点后手动执行 xmg xray restart。"
    elif [ "${XMG_TEST_MODE:-0}" != "1" ] && [ -x "$XMG_BIN" ] && { [ -s "${XMG_XRAY_CONFIG:-$XMG_HOME/xray/config.json}" ] || [ -f "$state_file" ]; }; then
        "$XMG_BIN" xray restart || { rc=$?; xmg_error "回滚文件已恢复，但 Xray 重启失败"; return "$rc"; }
    fi

    xmg_info "回滚完成"
    return 0
}
# ===== 更新菜单 =====
_xmg_update_banner() {
    local title="${1:-XMG 更新管理}"
    local sub="${2:-}"
    if declare -F xmg_ui_banner >/dev/null 2>&1; then
        xmg_ui_banner "$title" "$sub"
        return 0
    fi
    if [ "${XMG_NO_CLEAR:-0}" != "1" ] && [ -t 1 ]; then
        clear 2>/dev/null || true
    fi
    echo "========== $title =========="
    [ -n "$sub" ] && echo "$sub"
    echo
}

_xmg_update_pause() {
    if declare -F xmg_ui_has_interactive_tty >/dev/null 2>&1; then
        xmg_ui_has_interactive_tty || return 0
    elif [ ! -t 0 ] || [ ! -t 1 ]; then
        return 0
    fi
    if declare -F xmg_pause >/dev/null 2>&1; then
        xmg_pause
    fi
}

_xmg_update_advanced_menu() {
    local choice="" branch="" result=0 action_rc=0
    while true; do
        _xmg_update_banner "XMG 高级更新与安装验证" "分支: $XMG_UPDATE_BRANCH | 仓库: $XMG_UPDATE_REPO"
        echo "1. 强制更新 (跳过版本检查)"
        echo "2. 指定分支更新 (当前: $XMG_UPDATE_BRANCH)"
        echo "3. 验证当前安装完整性"
        echo "0. 返回"
        echo
        printf "请选择: "
        read -r choice || return "$result"
        case "$choice" in
            1)
                action_rc=0; xmg_update_run "$XMG_UPDATE_BRANCH" 1 || action_rc=$?
                if [ "$action_rc" -ne 0 ]; then result="$action_rc"; xmg_error "强制更新失败 (rc=$action_rc)"; fi
                _xmg_update_pause
                ;;
            2)
                printf '请输入分支名 (当前: %s): ' "$XMG_UPDATE_BRANCH"
                read -r branch || continue
                [ -z "$branch" ] && continue
                action_rc=0; xmg_update_run "$branch" || action_rc=$?
                if [ "$action_rc" -ne 0 ]; then result="$action_rc"; xmg_error "指定分支更新失败 (rc=$action_rc)"; fi
                _xmg_update_pause
                ;;
            3)
                action_rc=0; xmg_update_verify || action_rc=$?
                if [ "$action_rc" -ne 0 ]; then result="$action_rc"; xmg_error "安装验证失败 (rc=$action_rc)"; fi
                _xmg_update_pause
                ;;
            0|q|Q) return "$result" ;;
            *) xmg_warn "无效选择"; _xmg_update_pause ;;
        esac
    done
}

xmg_update_menu() {
    local choice="" cur_ver="" result=0 action_rc=0
    while true; do
        cur_ver="$(xmg_update_current_version 2>/dev/null || printf 'unknown')"
        _xmg_update_banner "XMG 更新管理" "当前版本: $cur_ver | 仓库: $XMG_UPDATE_REPO ($XMG_UPDATE_BRANCH)"
        echo "1. 检查可用更新"
        echo "2. 执行在线升级"
        echo "3. 回滚到上一备份版本"
        echo "4. 高级更新与安装验证 (强制更新 / 指定分支 / 验证安装)"
        echo "0. 返回"
        echo
        echo "安装目录: $XMG_HOME"
        echo
        printf "请选择: "
        read -r choice || return "$result"
        case "$choice" in
            1)
                action_rc=0; xmg_update_check_updates || action_rc=$?
                if [ "$action_rc" -gt 1 ]; then result="$action_rc"; xmg_error "检查更新失败 (rc=$action_rc)"; fi
                _xmg_update_pause
                ;;
            2)
                action_rc=0; xmg_update_run || action_rc=$?
                if [ "$action_rc" -ne 0 ]; then result="$action_rc"; xmg_error "在线更新失败 (rc=$action_rc)"; fi
                _xmg_update_pause
                ;;
            3)
                action_rc=0; xmg_update_rollback || action_rc=$?
                if [ "$action_rc" -ne 0 ]; then result="$action_rc"; xmg_error "回滚失败 (rc=$action_rc)"; fi
                _xmg_update_pause
                ;;
            4)
                action_rc=0; _xmg_update_advanced_menu || action_rc=$?
                [ "$action_rc" -eq 0 ] || result="$action_rc"
                ;;
            0|q|Q) return "$result" ;;
            *) xmg_warn "无效选择"; _xmg_update_pause ;;
        esac
    done
}
# ===== 直接执行支持 =====
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    xmg_update_menu
fi
