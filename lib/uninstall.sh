#!/usr/bin/env bash
# shellcheck shell=bash
# coding: utf-8
#
# uninstall.sh - XMG 卸载模块
#
# XMG_MENU_LABEL: 系统卸载清理
#
# 说明：
#   - 严格限定清理范围为 XMG 自治资源
#   - 绝不触碰操作系统包管理器的原生 unit (/lib/systemd/system/xray.service 等)
#   - 绝不触碰系统已安装的 Xray 官方二进制
#   - 具备严格的危险路径阻断机制
#

# ===== 安全加载 =====
if [ "${XMG_UNINSTALL_SH_LOADED:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi
XMG_UNINSTALL_SH_LOADED=1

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
XMG_UNINSTALL_KEEP_BACKUPS="${XMG_UNINSTALL_KEEP_BACKUPS:-0}"

# ===== 依赖 common.sh 的路径变量 =====
XMG_HOME="${XMG_HOME:-/opt/xmg}"
XMG_BACKUP_DIR="${XMG_BACKUP_DIR:-$XMG_HOME/backups}"
XMG_BIN="${XMG_BIN:-$XMG_HOME/bin/xmg}"
XMG_LINK="${XMG_LINK:-/usr/local/bin/xmg}"
XMG_XRAY_SERVICE="${XMG_XRAY_SERVICE:-xray}"

# ===== 危险路径检测与拦截 =====
# 仅做字符串比较挡不住 /opt/..、/tmp/../ 这类写法：
# 尾斜杠能去掉，但 ".." 原样留在路径里，rm -rf 会按内核语义作用到上级目录。
# 所以必须先规范化，再比对；解析不出真实目录时宁可拒绝。
_xmg_uninstall_is_forbidden_dir() {
    local d="${1:-}"
    case "$d" in
        /|/bin|/boot|/dev|/etc|/home|/lib|/lib32|/lib64|/libx32|/media|/mnt|/opt|/proc|/root|/run|/sbin|/srv|/sys|/tmp|/usr|/var)
            return 0
            ;;
        /usr/bin|/usr/sbin|/usr/lib|/usr/lib32|/usr/lib64|/usr/libx32|/usr/libexec|/usr/local|/usr/local/bin|/usr/local/sbin|/usr/local/lib|/usr/share|/usr/include|/usr/src|/var/lib|/var/log|/var/run|/var/cache|/var/spool|/var/tmp|/etc/*)
            return 0
            ;;
    esac
    return 1
}

xmg_uninstall_check_safe_home() {
    local target="${1-${XMG_HOME:-}}" raw_norm="" norm="" real=""
    case "$target" in /*) ;; *) xmg_error "卸载安全拦截: XMG_HOME 必须是绝对路径"; return 1 ;; esac
    [ -n "$target" ] || { xmg_error "卸载安全拦截: XMG_HOME 为空"; return 1; }
    raw_norm="$target"
    while [ "${raw_norm: -1}" = "/" ] && [ "$raw_norm" != "/" ]; do raw_norm="${raw_norm%/}"; done
    [ "$raw_norm" != "/" ] || { xmg_error "卸载安全拦截: 禁止对根目录执行卸载"; return 1; }
    [ "${#raw_norm}" -gt 3 ] || { xmg_error "卸载安全拦截: 路径过短: $target"; return 1; }
    _xmg_uninstall_is_forbidden_dir "$raw_norm" && { xmg_error "卸载安全拦截: 禁止系统目录: $raw_norm"; return 1; }
    [ ! -L "$raw_norm" ] || { xmg_error "卸载安全拦截: 安装根目录不能是符号链接"; return 1; }
    real="$(readlink -f -- "$raw_norm" 2>/dev/null)" || { xmg_error "卸载安全拦截: 无法规范化路径: $target"; return 1; }
    [ -n "$real" ] && [ -d "$real" ] || { xmg_error "卸载安全拦截: 安装根目录不存在: $target"; return 1; }
    norm="$real"
    while [ "${norm: -1}" = "/" ] && [ "$norm" != "/" ]; do norm="${norm%/}"; done
    _xmg_uninstall_is_forbidden_dir "$norm" && { xmg_error "卸载安全拦截: 禁止系统目录: $norm"; return 1; }
    return 0
}

# 安装标记必须同时证明这是 XMG 目录，而不是仅凭可配置路径删除任意目录。
xmg_uninstall_has_install_marker() {
    local home="${1:-${XMG_HOME:-}}"
    [ -n "$home" ] && [ -d "$home" ] && [ -f "$home/xmg.files" ] && [ -f "$home/lib/common.sh" ] || return 1
    grep -Fxq xmg "$home/xmg.files" && grep -Fxq lib/common.sh "$home/xmg.files" && grep -Fxq xmg.files "$home/xmg.files"
}

# KEEP_BACKUPS 只能保留 XMG_HOME/backups，拒绝外部目录、软链接和路径穿越。
_xmg_uninstall_validate_backup_dir() {
    local home="${XMG_HOME:-}" backup="${XMG_BACKUP_DIR:-}" home_real="" backup_real=""
    [ -n "$home" ] && [ -n "$backup" ] || return 1
    [ -d "$home" ] && [ ! -L "$home" ] || return 1
    [ -d "$backup" ] && [ ! -L "$backup" ] || return 1
    home_real="$(readlink -f -- "$home" 2>/dev/null)" || return 1
    backup_real="$(readlink -f -- "$backup" 2>/dev/null)" || return 1
    [ -n "$home_real" ] && [ -n "$backup_real" ] || return 1
    [ "$backup_real" = "${home_real%/}/backups" ] || return 1
    return 0
}
_xmg_uninstall_validate_command_link() {
    local link="${XMG_LINK:-/usr/local/bin/xmg}" target="" expected=""
    [ -e "$link" ] || [ -L "$link" ] || return 0
    [ -L "$link" ] || { xmg_error "拒绝卸载不属于 XMG 的普通命令文件: $link"; return 1; }
    target="$(readlink -f -- "$link" 2>/dev/null)" || return 1
    expected="$(readlink -f -- "${XMG_BIN:-$XMG_HOME/bin/xmg}" 2>/dev/null)" || return 1
    [ -n "$target" ] && [ "$target" = "$expected" ] || { xmg_error "命令入口不属于当前安装，拒绝删除: $link"; return 1; }
}
# ===== 进程与服务清理 =====
xmg_uninstall_kill_residues() {
    xmg_info "正在清理残留后台进程..."
    if command -v pkill &>/dev/null; then
        pkill -x "wireproxy" 2>/dev/null || true
    fi
}

xmg_uninstall_stop_services() {
    xmg_info "停止 XMG 托管的服务..."

    if xmg_svc_supported; then
        if xmg_svc_is_active xmg-warp; then
            xmg_svc_stop xmg-warp >/dev/null 2>&1 || true
        fi
        xmg_svc_disable xmg-warp >/dev/null 2>&1 || true

        if xmg_svc_is_active "$XMG_XRAY_SERVICE"; then
            xmg_info "正在停止 Xray 服务..."
            xmg_svc_stop "$XMG_XRAY_SERVICE" 2>/dev/null || true
        fi

        if xmg_svc_is_active xmg-firewall; then
            xmg_svc_stop xmg-firewall >/dev/null 2>&1 || true
            xmg_svc_disable xmg-firewall >/dev/null 2>&1 || true
        fi
    fi

    xmg_uninstall_kill_residues
    xmg_info "服务已停止"
}

# ===== 文件与目录清理 =====
xmg_uninstall_remove_command_link() {
    local link="${XMG_LINK:-/usr/local/bin/xmg}"
    _xmg_uninstall_validate_command_link || return 1
    if [ -e "$link" ] || [ -L "$link" ]; then
        if rm -f -- "$link"; then xmg_info "已删除命令入口: $link"; else local rc=$?; xmg_error "删除命令入口失败: $link"; return "$rc"; fi
    else
        xmg_info "命令入口不存在，跳过: $link"
    fi
    return 0
}

xmg_uninstall_remove_xmg_home() {
    xmg_uninstall_check_safe_home "${XMG_HOME:-}" || return 1
    if [ -d "$XMG_HOME" ]; then
        xmg_uninstall_has_install_marker "$XMG_HOME" || { xmg_error "拒绝删除缺少有效安装标记的目录: $XMG_HOME"; return 1; }
        xmg_info "正在删除 XMG 统一目录: $XMG_HOME"
        if rm -rf -- "$XMG_HOME"; then xmg_info "已删除: $XMG_HOME"; return 0; else local rc=$?; xmg_error "删除 $XMG_HOME 失败"; return "$rc"; fi
    fi
    xmg_info "$XMG_HOME 不存在，跳过"
    return 0
}

xmg_uninstall_cleanup_systemd_artifacts() {
    local sys_dir="${XMG_SYSTEMD_DIR:-/etc/systemd/system}"
    local dropin_dir="${sys_dir}/xray.service.d"

    # 1. 仅清理 XMG 自身的 drop-in 覆盖文件
    local f=""
    for f in "${dropin_dir}/xmg.conf" "${dropin_dir}/20-xmg.conf"; do
        if [ -f "$f" ]; then
            rm -f "$f" 2>/dev/null || { xmg_error "删除 systemd drop-in 失败: $f"; return 1; }
            xmg_info "已清理 drop-in 覆盖: $f"
        fi
    done

    if [ -d "$dropin_dir" ]; then
        rmdir "$dropin_dir" 2>/dev/null || true
    fi

    # 2. 清理 xmg-warp / xmg-firewall 服务单元及其自启链接
    local svc_name="" svc_path="" svc_wants=""
    for svc_name in xmg-warp xmg-firewall; do
        svc_path="${sys_dir}/${svc_name}.service"
        svc_wants="${sys_dir}/multi-user.target.wants/${svc_name}.service"
        if [ -L "$svc_wants" ] || [ -e "$svc_wants" ]; then
            rm -f "$svc_wants" 2>/dev/null || { xmg_error "删除 ${svc_name} 自启软链接失败: $svc_wants"; return 1; }
            xmg_info "已清理 ${svc_name} 自启软链接"
        fi
        if [ -f "$svc_path" ] || [ -L "$svc_path" ]; then
            rm -f "$svc_path" 2>/dev/null || { xmg_error "删除 ${svc_name} 服务单元失败: $svc_path"; return 1; }
            xmg_info "已清理 ${svc_name} 服务单元"
        fi
    done

    # 3. 触发 systemd 重新加载配置
    if command -v systemctl &>/dev/null; then
        systemctl daemon-reload >/dev/null 2>&1 || true
    fi
}

# OpenRC（Alpine）服务脚本清理：仅删除 XMG 生成的那几个
# 清理 XMG 落在系统目录里的调优产物
# 这些文件不在 /opt/xmg 下，如果不主动清理，卸载后会留下：
#   - 残留的内核参数与 limits（静默改变系统行为）
#   - unbound 接管 127.0.0.1 但解析器已被删（DNS 直接不可用）
xmg_uninstall_cleanup_tune_artifacts() {
    local f=""
    local files=(
        "${XMG_TUNE_SYSCTL_NET_CONF:-/etc/sysctl.d/99-xmg-tune.conf}"
        "${XMG_TUNE_SYSCTL_BBR_CONF:-/etc/sysctl.d/99-xmg-bbr.conf}"
        "${XMG_TUNE_SYSCTL_SWAP_CONF:-/etc/sysctl.d/99-xmg-swap.conf}"
        "${XMG_TUNE_LIMITS_CONF:-/etc/security/limits.d/99-xmg-nofile.conf}"
        "${XMG_TUNE_SYSTEMD_LIMITS_CONF:-/etc/systemd/system.conf.d/99-xmg-limits.conf}"
        "${XMG_TUNE_MODULES_LOAD_CONF:-/etc/modules-load.d/xmg-bbr.conf}"
        "${XMG_TUNE_RESOLVED_CONF:-/etc/systemd/resolved.conf.d/xmg-dns.conf}"
        "${XMG_MAINT_JOURNALD_CONF:-/etc/systemd/journald.conf.d/00-xmg.conf}"
    )

    for f in "${files[@]}"; do
        if [ -f "$f" ]; then
            rm -f "$f" 2>/dev/null || { xmg_error "删除调优文件失败: $f"; return 1; }
            xmg_info "已清理调优文件: $f"
            rmdir "$(dirname "$f")" 2>/dev/null || true
        fi
    done

    # /etc/modules 里我们追加的 tcp_bbr（OpenRC 路径）
    local modules_file="${XMG_MODULES_FILE:-/etc/modules}"
    if [ -r "$modules_file" ] && grep -qx 'tcp_bbr' "$modules_file" 2>/dev/null; then
        local tmp_mod=""
        tmp_mod="$(mktemp)" || tmp_mod=""
        if [ -n "$tmp_mod" ]; then
            grep -vx 'tcp_bbr' "$modules_file" > "$tmp_mod" 2>/dev/null && cat "$tmp_mod" > "$modules_file"
            rm -f "$tmp_mod" 2>/dev/null || true
            xmg_info "已从 $modules_file 移除 tcp_bbr"
        fi
    fi

    # /etc/sysctl.conf 里的 XMG 标记块（OpenRC 持久化用）
    local main_conf="${XMG_TUNE_SYSCTL_MAIN_CONF:-/etc/sysctl.conf}"
    if [ -r "$main_conf" ] && grep -q '# >>> xmg:' "$main_conf" 2>/dev/null; then
        local tmp_main=""
        tmp_main="$(mktemp)" || tmp_main=""
        if [ -n "$tmp_main" ]; then
            awk '
                /^# >>> xmg:/ { skip = 1; next }
                /^# <<< xmg:/ { skip = 0; next }
                !skip { print }
            ' "$main_conf" > "$tmp_main" 2>/dev/null && cat "$tmp_main" > "$main_conf"
            rm -f "$tmp_main" 2>/dev/null || true
            xmg_info "已从 $main_conf 移除 XMG 标记块"
        fi
    fi

    # unbound：仅移除 XMG 生成的配置；若解析已指向 127.0.0.1，必须换回公共 DNS，
    # 否则卸载后系统没有任何可用解析器
    local unbound_conf="${XMG_TUNE_UNBOUND_CONF:-/etc/unbound/unbound.conf}"
    local resolv_file="${XMG_RESOLV_CONF_FILE:-/etc/resolv.conf}"
    if [ -f "$unbound_conf" ] && grep -q "由 xmg tune 生成" "$unbound_conf" 2>/dev/null; then
        rm -f "$unbound_conf" 2>/dev/null || true
        xmg_info "已移除 XMG 生成的 unbound 配置"
        if [ -f "$resolv_file" ] && grep -q '^nameserver 127.0.0.1' "$resolv_file" 2>/dev/null; then
            if declare -F xmg_detect_network >/dev/null 2>&1 && { [ -z "${XMG_NET_IPV4:-}" ] || [ -z "${XMG_NET_IPV6:-}" ]; }; then
                xmg_detect_network >/dev/null 2>&1 || true
            fi
            if [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; then
                cat > "$resolv_file" <<EOF
# XMG 卸载后恢复默认 DNS（unbound 已移除，纯 IPv6 环境）
nameserver 2606:4700:4700::1111
nameserver 2001:4860:4860::8888
options timeout:2 attempts:2
EOF
                chmod 644 "$resolv_file" 2>/dev/null || true
                xmg_warn "unbound 已移除，$resolv_file 已恢复为 2606:4700:4700::1111 / 2001:4860:4860::8888，请按需调整"
            else
                cat > "$resolv_file" <<EOF
# XMG 卸载后恢复默认 DNS（unbound 已移除）
nameserver 1.1.1.1
nameserver 8.8.8.8
options timeout:2 attempts:2
EOF
                chmod 644 "$resolv_file" 2>/dev/null || true
                xmg_warn "unbound 已移除，$resolv_file 已恢复为 1.1.1.1 / 8.8.8.8，请按需调整"
            fi
        fi
    fi

    # swap 属于用户数据，不自动删除，只提示
    if [ -f "${XMG_TUNE_SWAPFILE:-/swapfile}" ]; then
        xmg_warn "检测到 swap 文件 ${XMG_TUNE_SWAPFILE:-/swapfile}，已保留未删除（如需回收请手动 swapoff + 删除并清理 /etc/fstab）"
    fi
    return 0
}

# 清理 XMG iptables 残留链
# 卸载后若仍把带 DROP 的 XMG-IN 链挂在 INPUT 上，会留下看不见的防火墙规则，
# 所以这里不依赖 xmg-firewall 服务是否在运行，直接摘链并销毁。
xmg_uninstall_cleanup_iptables() {
    local fam="" bin=""
    local cleaned=0

    for fam in 4 6; do
        if [ "$fam" = "6" ]; then
            bin="ip6tables"
        else
            bin="iptables"
        fi
        command -v "$bin" >/dev/null 2>&1 || continue

        # 链存在才清理，避免无谓的报错与误导性提示
        if "$bin" -S XMG-IN >/dev/null 2>&1; then
            cleaned=1
        fi

        "$bin" -D INPUT -j XMG-IN 2>/dev/null || true
        "$bin" -F XMG-IN 2>/dev/null || true
        "$bin" -X XMG-IN 2>/dev/null || true
    done

    [ "$cleaned" -eq 1 ] && xmg_info "已清理 iptables 残留链 XMG-IN"
    return 0
}

xmg_uninstall_cleanup_openrc_artifacts() {
    local initd="${XMG_INITD_DIR:-/etc/init.d}"
    local f=""

    for f in "$initd/xmg-firewall" "$initd/xmg-warp"; do
        if [ -e "$f" ] || [ -L "$f" ]; then
            rm -f "$f" 2>/dev/null || { xmg_error "删除 OpenRC 服务脚本失败: $f"; return 1; }
            xmg_info "已清理 OpenRC 服务脚本: $f"
        fi
    done

    # xray 的 init 脚本仅在确认为 XMG 生成时才删除（含 XMG 标记）
    if [ -f "$initd/xray" ] && grep -q "XMG 管理的 Xray OpenRC 服务脚本" "$initd/xray" 2>/dev/null; then
        xmg_svc_disable xray >/dev/null 2>&1 || true
        rm -f "$initd/xray" 2>/dev/null || { xmg_error "删除 Xray OpenRC 服务脚本失败: $initd/xray"; return 1; }
        xmg_info "已清理 OpenRC 服务脚本: $initd/xray"
    fi

    rm -f /run/xray.pid 2>/dev/null || { xmg_error "删除 Xray pid 文件失败: /run/xray.pid"; return 1; }
}

# ===== CLI 入口与卸载主流程 =====
xmg_uninstall_cli() {
    local auto_yes=0 home_real="" backup_real=""
    local arg="" ans=""

    for arg in "$@"; do
        case "$arg" in
            --yes|-y)
                auto_yes=1
                ;;
        esac
    done

    xmg_require_root || return $?

    # 危险路径预检阻断
    if ! xmg_uninstall_check_safe_home "${XMG_HOME:-}"; then
        return 1
    fi
    home_real="$(readlink -f -- "${XMG_HOME:-}" 2>/dev/null)" || return 1
    [ -n "$home_real" ] || return 1

    if ! xmg_uninstall_has_install_marker "$home_real"; then
        xmg_error "卸载安全拦截: 缺少有效 XMG 安装标记，拒绝卸载"
        return 1
    fi
    case "${XMG_UNINSTALL_KEEP_BACKUPS:-0}" in
        0) ;;
        1) _xmg_uninstall_validate_backup_dir || { xmg_error "KEEP_BACKUPS 仅允许保留安装根目录内的真实 backups 目录"; return 1; } ;;
        *) xmg_error "卸载安全拦截: KEEP_BACKUPS 只接受 0 或 1"; return 1 ;;
    esac
    _xmg_uninstall_validate_command_link || return 1

    if [ "$auto_yes" -ne 1 ]; then
        if declare -F xmg_confirm >/dev/null 2>&1; then
            if ! xmg_confirm "确认卸载 XMG？此操作不可撤销"; then
                xmg_info "已取消卸载"
                return 0
            fi
        else
            printf "确认卸载 XMG？(y/N): "
            read -r ans || return 0
            case "$ans" in
                [yY]|[yY][eE][sS]) ;;
                *) xmg_info "已取消卸载"; return 0 ;;
            esac
        fi
    fi

    # 1. 停止服务并清理残留
    xmg_uninstall_stop_services

    # 2. 清理命令入口软链接
    xmg_uninstall_remove_command_link || return $?

    # 3. 清理 XMG 自治主目录
    if [ "$XMG_UNINSTALL_KEEP_BACKUPS" = "1" ]; then
        xmg_info "保留备份目录: $XMG_BACKUP_DIR"
        local _item="" _backup_entry=""
        backup_real="$(readlink -f -- "$XMG_BACKUP_DIR" 2>/dev/null)" || return 1
        _backup_entry="$backup_real"
        for _item in "$home_real"/* "$home_real"/.[!.]* "$home_real"/..?*; do
            [ -e "$_item" ] || [ -L "$_item" ] || continue
            [ "$_item" = "$_backup_entry" ] && continue
            rm -rf -- "$_item" || {
                xmg_error "保留备份时清理失败: $_item"
                return 1
            }
        done
    else
        xmg_uninstall_remove_xmg_home || return $?
    fi

    # 4. 清理 drop-in 与 warp 专属服务单元
    xmg_uninstall_cleanup_systemd_artifacts

    # 5. 清理 OpenRC（Alpine）侧由 XMG 生成的服务脚本与 iptables 残留链
    xmg_uninstall_cleanup_openrc_artifacts
    xmg_uninstall_cleanup_iptables

    # 6. 清理落在系统目录的调优产物（sysctl / limits / resolved / journald / unbound）
    xmg_uninstall_cleanup_tune_artifacts

    xmg_info "XMG 卸载完成"
    return 0
}

xmg_uninstall_run() {
    xmg_uninstall_cli "$@"
}

# ===== 卸载菜单 =====
xmg_uninstall_menu() {
    local choice=""

    while true; do
        clear
        echo "========== XMG 卸载管理 =========="
        echo "1. 执行标准卸载"
        echo "2. 执行卸载（保留备份）"
        echo "0. 返回"
        echo
        echo "当前目录:"
        echo "  XMG_HOME: $XMG_HOME"
        echo "  命令入口: $XMG_LINK"
        echo
        echo "安全说明:"
        echo "  - 仅清理 XMG 自治目录与自身生成的 drop-in / warp unit"
        echo "  - 绝对不删除操作系统原生 unit 与系统已安装的 Xray 二进制"
        echo
        printf "请选择: "

        read -r choice || return 0

        case "$choice" in
            1)
                XMG_UNINSTALL_KEEP_BACKUPS=0
                xmg_uninstall_run
                xmg_pause
                ;;
            2)
                XMG_UNINSTALL_KEEP_BACKUPS=1
                xmg_uninstall_run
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

# ===== 直接执行支持 =====
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    xmg_uninstall_menu
fi
