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
xmg_update_refresh_manifest() {
    local target_root="${1:-$XMG_HOME}"
    local manifest="${target_root}/xmg.files"
    local tmp_manifest="${manifest}.tmp.$$"
    local f=""

    {
        printf 'xmg\n'
        if [ -d "$target_root/lib" ]; then
            for f in "$target_root/lib"/*.sh; do
                [ -f "$f" ] || continue
                printf 'lib/%s\n' "${f##*/}"
            done
        fi
        if [ -d "$target_root/templates" ]; then
            for f in "$target_root/templates"/*; do
                [ -f "$f" ] || continue
                printf 'templates/%s\n' "${f##*/}"
            done
        fi
        printf 'xmg.files\n'
    } > "$tmp_manifest" 2>/dev/null || { rm -f "$tmp_manifest" 2>/dev/null || true; return 1; }

    mv "$tmp_manifest" "$manifest" 2>/dev/null || cp "$tmp_manifest" "$manifest"
    rm -f "$tmp_manifest" 2>/dev/null || true
    chmod 0644 "$manifest" 2>/dev/null || true
}

# ===== 原子替换与完整回滚 =====
xmg_update_apply_atomic() {
    local src_dir="$1"
    local src_bin=""
    local src_lib=""
    local src_tpl=""
    local src_manifest=""

    # 1. 查找源文件结构
    if [ -f "$src_dir/xmg" ]; then
        src_bin="$src_dir/xmg"
    elif [ -f "$src_dir/bin/xmg" ]; then
        src_bin="$src_dir/bin/xmg"
    fi

    if [ -d "$src_dir/lib" ]; then
        src_lib="$src_dir/lib"
    fi

    if [ -d "$src_dir/templates" ]; then
        src_tpl="$src_dir/templates"
    fi

    if [ -f "$src_dir/xmg.files" ]; then
        src_manifest="$src_dir/xmg.files"
    fi

    if [ -z "$src_bin" ] || [ -z "$src_lib" ]; then
        xmg_error "更新源不完整: 缺少 xmg 主程序或 lib 模块目录"
        return 1
    fi

    # 2. 语法自检验证，严防损坏包破坏运行时
    if ! bash -n "$src_bin" >/dev/null 2>&1; then
        xmg_error "主程序语法校验失败: $src_bin"
        return 1
    fi

    local f=""
    for f in "$src_lib"/*.sh; do
        [ -f "$f" ] || continue
        if ! bash -n "$f" >/dev/null 2>&1; then
            xmg_error "模块语法校验失败: $f"
            return 1
        fi
    done

    # 3. 准备 staging 暂存目录
    local staging_dir="${XMG_HOME}/.staging_update_$$"
    rm -rf "$staging_dir" 2>/dev/null || true
    mkdir -p "$staging_dir/bin" "$staging_dir/lib"

    cp "$src_bin" "$staging_dir/bin/xmg" || { rm -rf "$staging_dir"; return 1; }
    chmod 0755 "$staging_dir/bin/xmg" 2>/dev/null || true

    for f in "$src_lib"/*.sh; do
        [ -f "$f" ] || continue
        cp "$f" "$staging_dir/lib/" || { rm -rf "$staging_dir"; return 1; }
        chmod 0644 "$staging_dir/lib/${f##*/}" 2>/dev/null || true
    done

    if [ -n "$src_tpl" ] && [ -d "$src_tpl" ]; then
        mkdir -p "$staging_dir/templates"
        cp -r "$src_tpl"/* "$staging_dir/templates/" 2>/dev/null || true
    elif [ -d "$XMG_HOME/templates" ]; then
        mkdir -p "$staging_dir/templates"
        cp -r "$XMG_HOME/templates"/* "$staging_dir/templates/" 2>/dev/null || true
    fi

    if [ -n "$src_manifest" ] && [ -f "$src_manifest" ]; then
        cp "$src_manifest" "$staging_dir/xmg.files" 2>/dev/null || true
    else
        xmg_update_refresh_manifest "$staging_dir"
    fi

    # 4. 校验 staging 完整性
    if [ ! -x "$staging_dir/bin/xmg" ] || [ ! -f "$staging_dir/lib/common.sh" ]; then
        xmg_error "staging 完整性校验失败"
        rm -rf "$staging_dir" 2>/dev/null || true
        return 1
    fi

    # 5. 备份当前完整运行时 (lib, bin, templates, xmg.files)
    local backup_dir="${XMG_BACKUP_DIR}/update_$(date +%Y%m%d_%H%M%S)"
    mkdir -p "$backup_dir" 2>/dev/null || true

    [ -d "$XMG_HOME/lib" ] && cp -r "$XMG_HOME/lib" "$backup_dir/lib" 2>/dev/null || true
    [ -d "$XMG_HOME/bin" ] && cp -r "$XMG_HOME/bin" "$backup_dir/bin" 2>/dev/null || true
    [ -d "$XMG_HOME/templates" ] && cp -r "$XMG_HOME/templates" "$backup_dir/templates" 2>/dev/null || true
    [ -f "$XMG_HOME/xmg.files" ] && cp "$XMG_HOME/xmg.files" "$backup_dir/xmg.files" 2>/dev/null || true

    # 6. 逐组件原子切换
    #    不用「全部移走 → 全部移入」：那是 8 个中断窗口，任一次被打断都会留下
    #    「lib 已移走、新的还没来」的不可用安装。改成每个组件「移旧 → 移新 →
    #    失败立即就地还原」，窗口缩到单组件、且失败可自愈。
    local switch_ok=1
    local comp="" old="" new="" comp_failed=""

    for comp in lib bin templates xmg.files; do
        old="$XMG_HOME/.${comp}.old.$$"
        new="$staging_dir/$comp"

        # 上游没提供该组件时跳过，绝不动线上现有内容
        if [ ! -e "$new" ]; then
            continue
        fi

        # 空 templates 会覆盖掉线上可用的模板，宁可保留旧版
        if [ "$comp" = "templates" ] && [ -d "$new" ] && [ -z "$(ls -A "$new" 2>/dev/null)" ]; then
            xmg_warn "上游包 templates 为空，保留现有模板不替换"
            continue
        fi

        if [ -e "$XMG_HOME/$comp" ] && ! mv "$XMG_HOME/$comp" "$old" 2>/dev/null; then
            switch_ok=0
            comp_failed="$comp"
            break
        fi

        if ! mv "$new" "$XMG_HOME/$comp" 2>/dev/null; then
            [ -e "$old" ] && mv "$old" "$XMG_HOME/$comp" 2>/dev/null
            switch_ok=0
            comp_failed="$comp"
            break
        fi

        rm -rf "$old" 2>/dev/null || true
    done

    if [ "$switch_ok" -ne 1 ]; then
        xmg_error "组件 $comp_failed 替换失败"
        # 已切换过的组件按备份全量还原，避免留下「一半新一半旧」
        if [ -d "$backup_dir" ]; then
            xmg_warn "正在从 $backup_dir 全量还原..."
            for comp in lib bin templates xmg.files; do
                if [ -e "$backup_dir/$comp" ]; then
                    rm -rf "$XMG_HOME/$comp" 2>/dev/null || true
                    cp -a "$backup_dir/$comp" "$XMG_HOME/$comp" 2>/dev/null || true
                fi
            done
            xmg_info "已还原到升级前状态"
        else
            xmg_error "未找到可用备份，请手工检查 $XMG_HOME"
        fi
        rm -rf "$staging_dir" 2>/dev/null || true
        return 1
    fi

    rm -rf "$staging_dir" 2>/dev/null || true

    # 同步配置模板到 etc/xray
    if [ -d "$XMG_HOME/templates" ]; then
        mkdir -p "$XMG_ETC_DIR/xray"
        cp -r "$XMG_HOME/templates"/* "$XMG_ETC_DIR/xray/" 2>/dev/null || true
    fi

    # 重建软链接
    mkdir -p "$(dirname "$XMG_LINK")" 2>/dev/null || true
    ln -sf "$XMG_BIN" "$XMG_LINK" 2>/dev/null || true

    # 刷新 xmg.files 清单
    xmg_update_refresh_manifest "$XMG_HOME"

    # 7. 自动清理过期的 update_* 备份目录（默认保留最近 XMG_BACKUP_KEEP=5 份，防小盘机撑爆）
    local keep="${XMG_BACKUP_KEEP:-5}"
    case "$keep" in ''|*[!0-9]*) keep=5 ;; esac
    if [ "$keep" -gt 0 ] && [ -d "$XMG_BACKUP_DIR" ]; then
        local -a all_baks=()
        local _b=""
        for _b in "$XMG_BACKUP_DIR"/update_*; do
            [ -d "$_b" ] && all_baks+=("$_b")
        done
        local total_baks="${#all_baks[@]}"
        if [ "$total_baks" -gt "$keep" ]; then
            local del_cnt=$((total_baks - keep))
            local idx=0
            while [ "$idx" -lt "$del_cnt" ]; do
                rm -rf "${all_baks[$idx]}" 2>/dev/null || true
                idx=$((idx + 1))
            done
        fi
    fi

    xmg_info "原子更新与清单同步成功！"
    return 0
}

# ===== 拉取更新 =====
xmg_update_pull() {
    local branch="${1:-$XMG_UPDATE_BRANCH}"

    xmg_update_pull_impl "$branch" || {
        xmg_error "更新失败"
        return 1
    }
}

xmg_update_pull_impl() {
    (
        local branch="${1:-$XMG_UPDATE_BRANCH}"
        local tmp_dir=""
        local repo_url="https://github.com/$XMG_UPDATE_REPO.git"
        local archive_url=""
        local extracted_dir=""

        case "$branch" in
            ''|*[!A-Za-z0-9._/-]*)
                xmg_die "分支名包含非法字符: $branch"
                ;;
        esac

        xmg_info "从 GitHub 拉取更新 (分支: $branch)"
        xmg_info "仓库: $repo_url"

        tmp_dir="$(mktemp -d)" || xmg_die "创建临时目录失败"
        trap 'rm -rf "$tmp_dir"' EXIT

        # 优先仅在本机已装有 git 时尝试浅克隆；绝不在更新路径强装重量级 git 包（保护 215MB 低配机型）
        local cloned=0
        if command -v git >/dev/null 2>&1; then
            if git clone --depth 1 -b "$branch" "$repo_url" "$tmp_dir" 2>/dev/null; then
                cloned=1
            else
                xmg_warn "git clone 失败，切换为 curl/wget 下载轻量源码包"
            fi
        fi

        if [ "$cloned" -ne 1 ]; then
            archive_url="https://github.com/$XMG_UPDATE_REPO/archive/refs/heads/$branch.tar.gz"

            rm -rf "$tmp_dir"
            tmp_dir="$(mktemp -d)" || xmg_die "创建临时目录失败"

            local download_ok=0
            local urls=(
                "$archive_url"
                "https://ghfast.top/$archive_url"
                "https://mirror.ghproxy.com/$archive_url"
            )

            local u=""
            for u in "${urls[@]}"; do
                xmg_info "尝试下载源: $u"
                if command -v curl &>/dev/null; then
                    if curl -fsSL --connect-timeout 8 --max-time 60 "$u" -o "$tmp_dir/repo.tar.gz" 2>/dev/null; then
                        download_ok=1
                        break
                    fi
                elif command -v wget &>/dev/null; then
                    if wget -q -T 15 --tries=1 -O "$tmp_dir/repo.tar.gz" "$u" 2>/dev/null; then
                        download_ok=1
                        break
                    fi
                fi
            done

            if [ "$download_ok" -eq 0 ]; then
                xmg_error "下载失败: 无法连接 GitHub"
                return 1
            fi

            tar -xzf "$tmp_dir/repo.tar.gz" -C "$tmp_dir" || xmg_die "解压失败"
            extracted_dir="$(find "$tmp_dir" -maxdepth 1 -mindepth 1 -type d ! -name '*.tar.gz' | head -1)"
            if [ -n "$extracted_dir" ] && [ "$extracted_dir" != "$tmp_dir" ]; then
                mv "$extracted_dir"/* "$tmp_dir/" 2>/dev/null || true
                rmdir "$extracted_dir" 2>/dev/null || true
            fi
        fi

        # 执行原子替换与完整回滚保护
        xmg_update_apply_atomic "$tmp_dir" || return 1
    ) || return 1

    return 0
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
    local branch="${1:-$XMG_UPDATE_BRANCH}"
    local force="${2:-$XMG_UPDATE_FORCE}"
    local skip_verify="${3:-$XMG_UPDATE_SKIP_VERIFY}"

    xmg_require_root

    xmg_info "开始更新 XMG"
    xmg_info "分支: $branch"
    xmg_info "目标目录: $XMG_HOME"

    if [ "$force" != "1" ]; then
        if xmg_update_check_updates; then
            if ! xmg_confirm "发现新版本，是否更新?"; then
                xmg_info "已取消"
                return 0
            fi
        else
            xmg_info "当前已是最新版本（或无法确定远端版本）"
            if ! xmg_confirm "是否强制重新安装?"; then
                xmg_info "已取消"
                return 0
            fi
        fi
    fi

    if ! xmg_update_pull "$branch"; then
        return 1
    fi

    if [ "$skip_verify" != "1" ]; then
        xmg_update_verify
    fi

    # 代码更新可能改变配置渲染与状态语义（分流规则、协议族覆盖、GOMEMLIMIT 分档）。
    # 只重启不重渲染，新逻辑会停在磁盘上、现网仍跑旧配置 —— 等于白更新。
    # 用新进程执行：当前 shell 里 source 的还是旧函数，不能就地渲染。
    local _state_f="${XMG_STATE_FILE:-${XMG_ETC_DIR:-$XMG_HOME/etc}/xray/state.env}"
    local _warp_env="${XMG_WARP_ENV_FILE:-$XMG_HOME/warp/warp.env}"
    local _warp_on="" _warp_mode="" _warp_geo="" _has_managed_inbound=0 _k="" _v=""
    if [ -f "$_state_f" ]; then
        while IFS='=' read -r _k _v || [ -n "$_k" ]; do
            _v="${_v%$'\r'}"
            _v="${_v//\"/}"
            _v="${_v//[[:space:]]/}"
            case "$_k" in
                WARP_ENABLED)  _warp_on="$_v" ;;
                WARP_MODE)     _warp_mode="$_v" ;;
                WARP_GEO_MODE) _warp_geo="$_v" ;;
                PROXY_SOCKS_ENABLED|PROXY_VLESS_ENABLED|PROXY_REALITY_ENABLED)
                    [ "$_v" = "1" ] && _has_managed_inbound=1
                    ;;
            esac
        done < "$_state_f"
    fi
    if [ -f "$_warp_env" ]; then
        while IFS='=' read -r _k _v || [ -n "$_k" ]; do
            _v="${_v%$'\r'}"
            _v="${_v//\"/}"
            _v="${_v//[[:space:]]/}"
            case "$_k" in
                WARP_ENABLED)  [ -n "$_warp_on" ]   || _warp_on="$_v" ;;
                WARP_MODE)     [ -n "$_warp_mode" ] || _warp_mode="$_v" ;;
                WARP_GEO_MODE) [ -n "$_warp_geo" ]  || _warp_geo="$_v" ;;
            esac
        done < "$_warp_env"
    fi
    case "$_warp_mode" in
        global|routing) ;;
        *) _warp_mode="global" ;;
    esac

    # 严格遵循 Update -> Sync/Render (NO_RELOAD) -> Single Restart 管线顺序：
    # 1. 若启用了 WARP，先在 XMG_PROXY_NO_RELOAD=1 下同步 WARP 状态与配置（不重启）
    if [ "$_warp_on" = "1" ] && [ -x "${XMG_BIN:-}" ]; then
        xmg_info "检测到 WARP 已启用 (模式: $_warp_mode)，正在同步最新 WARP 状态与分流规则..."
        local _warp_args=(warp enable "$_warp_mode")
        if [ "$_warp_mode" = "routing" ] && [ -n "$_warp_geo" ]; then
            _warp_args+=(--geo "$_warp_geo")
        fi
        if XMG_PROXY_NO_RELOAD=1 "$XMG_BIN" "${_warp_args[@]}"; then
            xmg_info "WARP 状态与分流规则已同步"
        else
            xmg_warn "自动同步 WARP 失败，请手动执行: xmg warp enable $_warp_mode"
        fi
    fi

    # 2. 仅当托管状态文件至少启用 1 个入站时，才按新版本全量重渲染 Proxy + WARP 配置；
    #    若 3 个入站开关全为 0（如仅启用 WARP 或手工维护 config.json），严禁执行 proxy apply 将现网入站清空！
    if [ -x "${XMG_BIN:-}" ] && [ -f "$_state_f" ]; then
        if [ "$_has_managed_inbound" = "1" ]; then
            xmg_info "检测到已有托管入站状态，用新版本全量重渲染配置..."
            if XMG_PROXY_NO_RELOAD=1 "$XMG_BIN" proxy apply; then
                xmg_info "Proxy 配置已按新版本全量重渲染"
            else
                xmg_warn "自动重渲染配置失败，请手动执行: xmg proxy apply"
            fi
        else
            xmg_info "state.env 中未启用托管入站，保留现有 Xray 配置文件不做覆写"
        fi
    fi

    # 3. 统一执行单次硬重启核心，使新渲染的配置与服务参数 100% 生效
    if [ -s "${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}" ] || [ -f "$_state_f" ] || [ "$_warp_on" = "1" ]; then
        if [ -x "${XMG_BIN:-}" ]; then
            xmg_info "正在重启 Xray 核心以加载最新配置与参数..."
            if "$XMG_BIN" xray restart; then
                xmg_info "Xray 核心已重启并确认 active"
            else
                xmg_warn "Xray 自动重启失败，请执行 xmg xray restart 检查服务状态"
            fi
        elif xmg_svc_supported; then
            if xmg_svc_restart_verified "${XMG_XRAY_SERVICE:-xray}" 8; then
                xmg_info "Xray 核心已重启并确认 active"
            else
                xmg_warn "Xray 自动重启失败，请执行 xmg xray restart 检查服务状态"
            fi
        fi
    fi

    hash -r 2>/dev/null || true
    xmg_info "更新完成！"
    xmg_info "路径摘要:"
    xmg_info "  XMG_HOME:       $XMG_HOME"
    xmg_info "  命令入口:       $XMG_LINK"
    xmg_info "  主程序:         $XMG_BIN"
    xmg_info "  模块目录:       $XMG_LIB_DIR"
    xmg_info "  配置目录:       $XMG_ETC_DIR"
    xmg_info "  日志目录:       $XMG_LOG_DIR"
    xmg_info "  Xray配置:       $XMG_XRAY_CONFIG"

    if [ -t 0 ] && [ -t 1 ]; then
        echo
        if xmg_confirm "是否立即原地重新载入最新版 XMG 菜单 (免断开重连)?"; then
            exec "$XMG_BIN" menu
        fi
    fi

    return 0
}

# ===== 回滚更新 =====
xmg_update_rollback() {
    local backup_dir="${1:-}"
    local backups=()
    local dir=""
    local i=0
    local choice=""

    if [ -z "$backup_dir" ]; then
        if [ -d "$XMG_BACKUP_DIR" ]; then
            for dir in "$XMG_BACKUP_DIR"/update_*; do
                [ -d "$dir" ] || continue
                backups+=("$dir")
            done
        fi

        if [ ${#backups[@]} -eq 0 ]; then
            xmg_warn "没有可用的备份"
            return 1
        fi

        echo "可用的备份:"
        for i in "${!backups[@]}"; do
            echo "$((i + 1)). ${backups[$i]}"
        done

        printf "请选择要回滚的备份: "
        read -r choice || return 1

        if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#backups[@]}" ]; then
            xmg_warn "无效选择"
            return 1
        fi

        backup_dir="${backups[$((choice - 1))]}"
    fi

    if [ ! -d "$backup_dir" ]; then
        xmg_warn "备份目录不存在: $backup_dir"
        return 1
    fi

    xmg_info "从备份回滚: $backup_dir"

    # 1. 回滚主程序与 bin 目录
    mkdir -p "$XMG_HOME/bin"
    if [ -d "$backup_dir/bin" ]; then
        cp -r "$backup_dir/bin"/* "$XMG_HOME/bin/" 2>/dev/null || true
    elif [ -f "$backup_dir/xmg" ]; then
        cp "$backup_dir/xmg" "$XMG_HOME/bin/xmg"
    fi
    [ -f "$XMG_BIN" ] && chmod 0755 "$XMG_BIN" 2>/dev/null || true

    # 2. 回滚 lib 模块目录
    if [ -d "$backup_dir/lib" ]; then
        mkdir -p "$XMG_HOME/lib"
        cp -r "$backup_dir/lib"/* "$XMG_HOME/lib/" 2>/dev/null || true
        chmod 0644 "$XMG_HOME/lib"/*.sh 2>/dev/null || true
    fi

    # 3. 回滚 templates 目录并同步至 etc/xray
    if [ -d "$backup_dir/templates" ]; then
        mkdir -p "$XMG_HOME/templates" "$XMG_ETC_DIR/xray"
        cp -r "$backup_dir/templates"/* "$XMG_HOME/templates/" 2>/dev/null || true
        cp -r "$backup_dir/templates"/* "$XMG_ETC_DIR/xray/" 2>/dev/null || true
    fi

    # 4. 回滚 xmg.files 清单
    if [ -f "$backup_dir/xmg.files" ]; then
        cp "$backup_dir/xmg.files" "$XMG_HOME/xmg.files" 2>/dev/null || true
        chmod 0644 "$XMG_HOME/xmg.files" 2>/dev/null || true
    fi

    # 5. 重建命令入口软链接
    mkdir -p "$(dirname "$XMG_LINK")" 2>/dev/null || true
    ln -sf "$XMG_BIN" "$XMG_LINK" 2>/dev/null || true

    # 6. 用回滚后的版本重渲染配置并重启核心（测试模式或无状态文件时跳过）
    local _rb_state="${XMG_STATE_FILE:-${XMG_ETC_DIR:-$XMG_HOME/etc}/xray/state.env}"
    if [ "${XMG_TEST_MODE:-0}" != "1" ] && [ -x "${XMG_BIN:-}" ] && [ -f "$_rb_state" ]; then
        XMG_PROXY_NO_RELOAD=1 "$XMG_BIN" proxy apply >/dev/null 2>&1 || true
        "$XMG_BIN" xray restart >/dev/null 2>&1 || true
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
    local choice=""
    local branch=""

    while true; do
        _xmg_update_banner "XMG 高级更新与安装验证" "分支: $XMG_UPDATE_BRANCH | 仓库: $XMG_UPDATE_REPO"
        echo "1. 强制更新 (跳过版本检查)"
        echo "2. 指定分支更新 (当前: $XMG_UPDATE_BRANCH)"
        echo "3. 验证当前安装完整性"
        echo "0. 返回"
        echo
        printf "请选择: "

        read -r choice || return 0

        case "$choice" in
            1)
                xmg_update_run "$XMG_UPDATE_BRANCH" 1 || true
                _xmg_update_pause
                ;;
            2)
                printf '请输入分支名 (当前: %s): ' "$XMG_UPDATE_BRANCH"
                read -r branch || continue
                [ -z "$branch" ] && continue
                xmg_update_run "$branch" || true
                _xmg_update_pause
                ;;
            3)
                xmg_update_verify || true
                _xmg_update_pause
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                _xmg_update_pause
                ;;
        esac
    done
}

xmg_update_menu() {
    local choice=""
    local cur_ver=""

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

        read -r choice || return 0

        case "$choice" in
            1)
                xmg_update_check_updates || true
                _xmg_update_pause
                ;;
            2)
                xmg_update_run || true
                _xmg_update_pause
                ;;
            3)
                xmg_update_rollback || true
                _xmg_update_pause
                ;;
            4)
                _xmg_update_advanced_menu
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                _xmg_update_pause
                ;;
        esac
    done
}

# ===== 直接执行支持 =====
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    xmg_update_menu
fi
