#!/usr/bin/env bash
# shellcheck shell=bash
# coding: utf-8
#
# maint.sh - XMG 系统维护模块
#
# 说明：
#   - 一键系统更新、深度磁盘清理（journal 限容 + apt/dnf 缓存 + 残留配置 + 旧日志）、流量统计 (vnstat)
#   - 进程与资源异常排查 (TOP 5 / 僵尸进程)、一键释放内存缓存 (drop_caches)
#   - 兼容 apt 系 (Debian/Ubuntu)、dnf/yum (RHEL/CentOS/Rocky/AlmaLinux)、pacman (Arch)、apk (Alpine)
#

# maint.sh 是 Bash 库文件，明确拒绝非 Bash 宿主
if [ -z "${BASH_VERSION:-}" ]; then
    echo "maint.sh: requires bash" >&2
    return 1 2>/dev/null || exit 1
fi

# ===== 安全加载 =====
if [ "${XMG_MAINT_SH_LOADED:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi
XMG_MAINT_SH_LOADED=1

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

# XMG_MENU_LABEL: 系统维护

# ===== 默认配置 =====
XMG_MAINT_JOURNAL_MAX="${XMG_MAINT_JOURNAL_MAX:-50M}"
XMG_MAINT_JOURNALD_CONF="${XMG_MAINT_JOURNALD_CONF:-/etc/systemd/journald.conf.d/00-xmg.conf}"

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
if ! declare -F xmg_die >/dev/null 2>&1; then
    xmg_die()   { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
fi
if ! declare -F xmg_cmd_exists >/dev/null 2>&1; then
    xmg_cmd_exists() { command -v "$1" >/dev/null 2>&1; }
fi
if ! declare -F xmg_require_root >/dev/null 2>&1; then
    xmg_require_root() {
        if [ "$(id -u)" -ne 0 ]; then
            xmg_die "请使用 root 用户运行，或使用 sudo 执行"
        fi
    }
fi
if ! declare -F xmg_confirm >/dev/null 2>&1; then
    xmg_confirm() {
        local prompt="${1:-确认继续?}"
        local answer=""
        printf '%s [y/N]: ' "$prompt"
        read -r answer || return 1
        case "$answer" in
            y|Y|yes|YES|Yes) return 0 ;;
            *) return 1 ;;
        esac
    }
fi
if ! declare -F xmg_pause >/dev/null 2>&1; then
    xmg_pause() {
        printf '\n按 Enter 返回...'
        read -r _ || true
    }
fi

# ===== 一键系统更新 =====

xmg_maint_update() {
    xmg_require_root

    xmg_warn "即将执行系统更新（可能耗时较长，内核更新后建议重启）"

    # 小内存且无 Swap 预警：apt/dnf 更新元数据与解压包时容易触发 OOM
    if [ -r /proc/meminfo ]; then
        local _m_kb=0 _s_kb=0 _k="" _v="" _rest=""
        while read -r _k _v _rest; do
            case "$_k" in
                MemTotal:)  _m_kb="$_v" ;;
                SwapTotal:) _s_kb="$_v" ;;
            esac
        done < /proc/meminfo 2>/dev/null
        if declare -F xmg_detect_mem_total_kb >/dev/null 2>&1; then
            local _det_kb
            _det_kb="$(xmg_detect_mem_total_kb 2>/dev/null || echo 0)"
            if [[ "$_det_kb" =~ ^[0-9]+$ ]] && [ "$_det_kb" -gt 0 ]; then
                _m_kb="$_det_kb"
            fi
        fi
        if [[ "$_m_kb" =~ ^[0-9]+$ ]] && [ "$_m_kb" -gt 0 ] && [ "$_m_kb" -le 524288 ] && [ "${_s_kb:-0}" -eq 0 ]; then
            xmg_warn "当前物理内存 <=512MB 且未启用 Swap，系统更新存在 OOM 风险（建议先在「系统与网络调优」开启 Swap）"
        fi
    fi

    # 磁盘可用空间预警：防止小盘 VPS 更新半途写满 / 或 /boot 导致 dpkg/initramfs 损坏
    local _df_fs="" _df_tot="" _df_used="" _df_avail="" _df_rest="" _root_avail_kb=0
    while read -r _df_fs _df_tot _df_used _df_avail _df_rest; do
        [ "$_df_fs" = "Filesystem" ] && continue
        [[ "$_df_avail" =~ ^[0-9]+$ ]] && _root_avail_kb="$_df_avail"
    done < <(LC_ALL=C df -Pk / 2>/dev/null)
    if [ "$_root_avail_kb" -gt 0 ] && [ "$_root_avail_kb" -lt 307200 ]; then
        xmg_warn "根分区 / 可用空间仅 $((_root_avail_kb / 1024))MB (<300MB)，系统更新存在写满风险（建议先执行「深度磁盘清理」）"
    fi
    if [ -d /boot ]; then
        local _root_dev_id="" _boot_dev_id="" _boot_avail_kb=0
        _root_dev_id="$(LC_ALL=C df -Pk / 2>/dev/null)"
        _boot_dev_id="$(LC_ALL=C df -Pk /boot 2>/dev/null)"
        if [ -n "$_boot_dev_id" ] && [ "$_boot_dev_id" != "$_root_dev_id" ]; then
            while read -r _df_fs _df_tot _df_used _df_avail _df_rest; do
                [ "$_df_fs" = "Filesystem" ] && continue
                [[ "$_df_avail" =~ ^[0-9]+$ ]] && _boot_avail_kb="$_df_avail"
            done <<< "$_boot_dev_id"
            if [ "$_boot_avail_kb" -gt 0 ] && [ "$_boot_avail_kb" -lt 102400 ]; then
                xmg_warn "独立 /boot 分区可用空间仅 $((_boot_avail_kb / 1024))MB (<100MB)，内核更新可能失败"
            fi
        fi
    fi

    if ! xmg_confirm "确认执行系统更新?"; then
        xmg_info "已取消"
        return 0
    fi

    if xmg_cmd_exists apt-get; then
        export DEBIAN_FRONTEND=noninteractive
        export NEEDRESTART_MODE=a
        export UCF_FORCE_CONFFOLD=1

        local -a _apt_net_opts=()
        if [ -z "${XMG_NET_IPV4:-}" ] || [ -z "${XMG_NET_IPV6:-}" ]; then
            if declare -F xmg_detect_network >/dev/null 2>&1; then
                xmg_detect_network >/dev/null 2>&1 || true
            fi
        fi
        if [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; then
            _apt_net_opts=(-o Acquire::ForceIPv6=true)
            xmg_info "纯 IPv6 环境：已启用 Acquire::ForceIPv6=true 加速 apt 源连接"
        elif [ "${XMG_NET_IPV4:-}" = "1" ] && [ "${XMG_NET_IPV6:-}" = "0" ]; then
            _apt_net_opts=(-o Acquire::ForceIPv4=true)
            xmg_info "纯 IPv4 环境：已启用 Acquire::ForceIPv4=true 加速 apt 源连接"
        fi

        if declare -F xmg_apt_wait_lock >/dev/null 2>&1; then
            xmg_apt_wait_lock 30 || true
        fi
        xmg_info "apt-get update..."
        if ! apt-get "${_apt_net_opts[@]}" -o DPkg::Lock::Timeout=60 update; then
            xmg_error "apt-get update 失败，已停止后续 upgrade，避免使用不完整的软件包索引"
            return 1
        fi

        # 预设 grub debconf，避免云 VPS 镜像无终端下 grub-pc postinst 报错卡死
        if declare -F _xmg_apt_preset_grub_debconf >/dev/null 2>&1; then
            _xmg_apt_preset_grub_debconf
        fi

        if declare -F xmg_apt_wait_lock >/dev/null 2>&1; then
            xmg_apt_wait_lock 30 || true
        fi
        xmg_info "apt-get upgrade..."
        if ! apt-get "${_apt_net_opts[@]}" -o DPkg::Lock::Timeout=60 upgrade -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold"; then
            local _dpkg_needs_repair=0 _audit_out="" _audit_rc=0 _lock_pids=""
            if xmg_cmd_exists dpkg; then
                _audit_out="$(dpkg --audit 2>&1)" || _audit_rc=$?
                if [ "$_audit_rc" -ne 0 ] || [ -n "$_audit_out" ]; then
                    _dpkg_needs_repair=1
                fi
            fi
            if [ "$_dpkg_needs_repair" -eq 0 ] && [ -d /var/lib/dpkg/updates ]; then
                local _upd_f=""
                for _upd_f in /var/lib/dpkg/updates/[0-9]*; do
                    if [ -f "$_upd_f" ]; then
                        _dpkg_needs_repair=1
                        break
                    fi
                done
            fi
            if declare -F xmg_apt_find_lock_pids >/dev/null 2>&1; then
                _lock_pids="$(xmg_apt_find_lock_pids)"
            fi

            if [ -n "$_lock_pids" ]; then
                xmg_error "apt-get upgrade 因锁占用失败（当前持锁 PID: $_lock_pids），请等待后台更新完成，或确认僵死后在「系统维护 → 6」手动解除"
                return 1
            elif [ "$_dpkg_needs_repair" -eq 1 ]; then
                xmg_warn "检测到 dpkg 数据库存在中断或未完成配置的软件包，正在尝试修复并重试 upgrade..."
                if declare -F xmg_apt_unlock_and_repair >/dev/null 2>&1; then
                    xmg_apt_unlock_and_repair || { xmg_error "dpkg 修复失败，无法继续升级"; return 1; }
                fi
                apt-get "${_apt_net_opts[@]}" -o DPkg::Lock::Timeout=60 upgrade -y -o Dpkg::Options::="--force-confdef" -o Dpkg::Options::="--force-confold" || { xmg_error "apt-get upgrade 失败"; return 1; }
            else
                xmg_error "apt-get upgrade 失败（dpkg 数据库状态正常且无锁冲突，请检查上方网络/软件源/磁盘空间报错）"
                return 1
            fi
        fi

        xmg_info "apt-get autoremove..."
        apt-get "${_apt_net_opts[@]}" -o DPkg::Lock::Timeout=60 autoremove --purge -y || xmg_warn "apt-get autoremove 存在警告（不影响主更新）"
        apt-get -o DPkg::Lock::Timeout=60 autoclean -y >/dev/null 2>&1 || true

        if [ -f /var/run/reboot-required ]; then
            local _rb_pkgs=""
            if [ -r /var/run/reboot-required.pkgs ]; then
                local _pkg_line=""
                while read -r _pkg_line; do
                    [ -n "$_pkg_line" ] && _rb_pkgs="${_rb_pkgs:+$_rb_pkgs, }$_pkg_line"
                done < /var/run/reboot-required.pkgs
            fi
            if [ -n "$_rb_pkgs" ]; then
                xmg_warn "系统提示需要重启才能完成更新 (reboot-required，涉及: $_rb_pkgs)"
            else
                xmg_warn "系统提示需要重启才能完成更新 (reboot-required)"
            fi
        fi
    elif xmg_cmd_exists dnf; then
        xmg_info "dnf upgrade..."
        dnf upgrade -y || { xmg_error "dnf upgrade 失败"; return 1; }
        xmg_warn "如更新了内核，请重启: reboot"
    elif xmg_cmd_exists yum; then
        xmg_info "yum update..."
        yum update -y || { xmg_error "yum update 失败"; return 1; }
        xmg_warn "如更新了内核，请重启: reboot"
    elif xmg_cmd_exists pacman; then
        xmg_info "pacman -Syu..."
        pacman -Syu --noconfirm || { xmg_error "pacman 升级失败"; return 1; }
    elif xmg_cmd_exists apk; then
        xmg_info "apk update && apk upgrade..."
        (apk update && apk upgrade) || { xmg_error "apk upgrade 失败"; return 1; }
    else
        xmg_error "未检测到受支持的包管理器 (apt-get / dnf / yum / pacman / apk)"
        return 1
    fi

    # 更新后检查关键服务存活状态（needrestart 重启 libc/openssl 时偶发异常，支持自动抢救）
    if declare -F xmg_svc_supported >/dev/null 2>&1 && xmg_svc_supported; then
        local _svc_x="${XMG_XRAY_SERVICE:-xray}"
        if [ -s "${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}" ]; then
            if xmg_svc_is_active "$_svc_x" >/dev/null 2>&1; then
                xmg_info "服务状态确认: $_svc_x 运行正常 (active)"
            else
                xmg_warn "更新后检测到 $_svc_x 未处于运行态，尝试自动拉起..."
                if declare -F xmg_svc_restart_verified >/dev/null 2>&1 && xmg_svc_restart_verified "$_svc_x" >/dev/null 2>&1; then
                    xmg_info "服务已自动恢复: $_svc_x 运行正常 (active)"
                elif xmg_svc_start "$_svc_x" >/dev/null 2>&1 && xmg_svc_is_active "$_svc_x" >/dev/null 2>&1; then
                    xmg_info "服务已自动恢复: $_svc_x 运行正常 (active)"
                else
                    xmg_warn "$_svc_x 自动拉起失败，请执行 xmg xray restart 排查"
                fi
            fi
        fi
        local _ssh_s="" _ssh_ok=0
        for _ssh_s in ssh sshd; do
            if xmg_svc_is_active "$_ssh_s" >/dev/null 2>&1; then
                xmg_info "服务状态确认: $_ssh_s 运行正常 (active)"
                _ssh_ok=1
                break
            fi
        done
        if [ "$_ssh_ok" -eq 0 ]; then
            xmg_warn "更新后未检测到活跃的 ssh/sshd 服务，尝试自动拉起以防失联..."
            for _ssh_s in ssh sshd; do
                if xmg_svc_start "$_ssh_s" >/dev/null 2>&1 && xmg_svc_is_active "$_ssh_s" >/dev/null 2>&1; then
                    xmg_info "SSH 服务已自动恢复: $_ssh_s 运行正常 (active)"
                    _ssh_ok=1
                    break
                fi
            done
            if [ "$_ssh_ok" -eq 0 ]; then
                xmg_error "警告：ssh/sshd 服务当前未运行且自动拉起失败！请切勿断开当前 SSH 会话，立即手动排查 (systemctl status ssh || systemctl status sshd)"
            fi
        fi
    fi

    xmg_info "系统更新完成"
    return 0
}

# ===== 一键深度磁盘清理 =====

# journal 持久化限容，避免小盘被日志吃满
xmg_maint_journal_limit() {
    # OpenRC / Alpine 使用 busybox syslogd，不存在 journald 与限容机制
    if ! xmg_cmd_exists journalctl; then
        return 0
    fi

    mkdir -p "$(dirname "$XMG_MAINT_JOURNALD_CONF")"
    cat > "$XMG_MAINT_JOURNALD_CONF" <<EOF
# XMG: journald 限容（由 xmg maint 生成）
[Journal]
SystemMaxUse=$XMG_MAINT_JOURNAL_MAX
EOF

    xmg_svc_restart systemd-journald >/dev/null 2>&1 || true
    xmg_info "journald 已限容 $XMG_MAINT_JOURNAL_MAX: $XMG_MAINT_JOURNALD_CONF"
}

# 根分区占用行：BusyBox df 遇到长设备名会折行，-P 强制一条记录一行后取末行
_xmg_maint_disk_line() {
    local _fs="" _r_sz="" _r_u="" _r_a="" _r_p="" _r_m="" _sz="" _used="" _usep=""
    while read -r _fs _r_sz _r_u _r_a _r_p _r_m; do
        [ "$_fs" = "Filesystem" ] && continue
        if [ -n "$_r_sz" ] && [ -n "$_r_u" ] && [ -n "$_r_p" ]; then
            _sz="$_r_sz"; _used="$_r_u"; _usep="$_r_p"
        fi
    done < <(LC_ALL=C df -Ph / 2>/dev/null)
    if [ -z "$_sz" ]; then
        while read -r _fs _r_sz _r_u _r_a _r_p _r_m; do
            [ "$_fs" = "Filesystem" ] && continue
            if [ -n "$_r_sz" ] && [ -n "$_r_u" ] && [ -n "$_r_p" ]; then
                _sz="$_r_sz"; _used="$_r_u"; _usep="$_r_p"
            fi
        done < <(LC_ALL=C df -P / 2>/dev/null)
    fi
    if [ -n "$_used" ] && [ -n "$_sz" ] && [ -n "$_usep" ]; then
        printf '%s/%s (%s)' "$_used" "$_sz" "$_usep"
    else
        printf '未知'
    fi
}

# 只删除普通临时文件，先 prune systemd-private-* 目录。
# 不使用 find -delete：GNU find 会隐式启用 -depth，使 -prune 失效，
# BusyBox find 也更稳定地支持 -exec rm。
_xmg_maint_clean_tmpfiles() {
    local root="${1:-}"
    [ -d "$root" ] || return 0
    find "$root" -mindepth 1 \
        \( -type d \( -name 'systemd-private-*' -o -name 'ssh-*' -o -name 'tmux-*' -o -name 'screen-*' \) -prune \) -o \
        \( -type f -mtime +7 -exec rm -f -- {} + \)
}

xmg_maint_clean() {
    xmg_require_root

    local before=""
    local after=""

    before="$(_xmg_maint_disk_line)"

    echo "清理前磁盘 /: $before"
    echo

    if xmg_confirm "确认执行深度磁盘清理? (journal 限容 + 包缓存 + 残留配置 + 旧日志)"; then
        # 1. journal 限容与压缩（仅 systemd 有 journald）
        if xmg_cmd_exists journalctl; then
            xmg_info "journal 压缩到 $XMG_MAINT_JOURNAL_MAX..."
            journalctl --vacuum-size="$XMG_MAINT_JOURNAL_MAX" 2>/dev/null | tail -1 || true
            xmg_maint_journal_limit
        else
            xmg_info "当前 init 为 ${XMG_INIT_SYSTEM:-unknown}，无 journald，跳过日志限容（syslog 建议配合 logrotate）"
        fi

        # 2. 包管理器缓存与旧包清理
        if xmg_cmd_exists apt-get; then
            export DEBIAN_FRONTEND=noninteractive

            if declare -F xmg_apt_wait_lock >/dev/null 2>&1; then
                xmg_apt_wait_lock 30 || true
            fi

            xmg_info "清理 apt 缓存..."
            apt-get -o DPkg::Lock::Timeout=60 clean || true
            apt-get -o DPkg::Lock::Timeout=60 autoclean -y >/dev/null 2>&1 || true

            xmg_info "清理孤立包 (autoremove)..."
            apt-get -o DPkg::Lock::Timeout=60 autoremove --purge -y || xmg_warn "autoremove 失败"

            # 清理已卸载包的残余配置文件 (状态为 rc 的包)
            if xmg_cmd_exists dpkg; then
                local rc_pkgs=""
                rc_pkgs="$(dpkg -l 2>/dev/null | awk '/^rc/ {print $2}' || true)"
                if [ -n "$rc_pkgs" ]; then
                    xmg_info "清理残留配置包 (rc 状态)..."
                    # shellcheck disable=SC2086
                    dpkg --purge $rc_pkgs 2>/dev/null || true
                fi
            fi
        elif xmg_cmd_exists dnf; then
            xmg_info "清理 dnf 缓存..."
            dnf clean all || true
            dnf autoremove -y >/dev/null 2>&1 || true
        elif xmg_cmd_exists yum; then
            xmg_info "清理 yum 缓存..."
            yum clean all || true
            yum autoremove -y >/dev/null 2>&1 || true
        elif xmg_cmd_exists pacman; then
            xmg_info "清理 pacman 缓存..."
            pacman -Scc --noconfirm 2>/dev/null || true
        elif xmg_cmd_exists apk; then
            xmg_info "清理 apk 缓存..."
            # apk cache clean 只在配置了 cache 目录时才有动作，直接删缓存目录更可靠
            xmg_pkg_clean >/dev/null 2>&1 || rm -rf /var/cache/apk/* 2>/dev/null || true
        fi

        # 3. /var/log 历史压缩日志清理 (*.gz, *.1, *.old)
        xmg_info "清理 /var/log 历史轮转归档文件..."
        find /var/log -type f \( -name "*.gz" -o -name "*.[0-9]" -o -name "*.old" \) -exec rm -f -- {} + 2>/dev/null || true

        # 4. /tmp 和 /var/tmp 临时文件清理 (仅删 7 天前修改的普通文件，跳过 systemd 私有目录与活跃套接字)
        xmg_info "清理过期临时文件 (/tmp, /var/tmp)..."
        _xmg_maint_clean_tmpfiles /tmp || xmg_warn "清理 /tmp 过期文件时出现错误"
        _xmg_maint_clean_tmpfiles /var/tmp || xmg_warn "清理 /var/tmp 过期文件时出现错误"

        after="$(_xmg_maint_disk_line)"
        echo
        echo "清理后磁盘 /: $after"
        xmg_info "深度磁盘清理完成"
    else
        xmg_info "已取消"
    fi
}

# ===== 流量统计 (vnstat) =====

xmg_maint_vnstat() {
    xmg_require_root

    if ! xmg_cmd_exists vnstat; then
        xmg_info "尝试安装 vnstat 流量统计工具: $(xmg_pkg_hint vnstat)"
        if [ "$(xmg_pkg_mgr)" = "dnf" ] || [ "$(xmg_pkg_mgr)" = "yum" ]; then
            xmg_pkg_install epel-release >/dev/null 2>&1 || true
        fi
        if ! xmg_pkg_install vnstat; then
            xmg_error "vnstat 安装失败，可先更新软件源后重试"
            return 1
        fi
        xmg_info "vnstat 安装成功，守护进程已初始化"
    fi

    if xmg_svc_supported; then
        xmg_svc_enable vnstat >/dev/null 2>&1 || true
        xmg_svc_restart vnstat >/dev/null 2>&1 || true
        if ! xmg_svc_is_active vnstat; then
            xmg_warn "vnstat 服务未运行，尝试启动..."
            xmg_svc_start vnstat >/dev/null 2>&1 || true
        fi
    fi

    echo
    echo "== 本月流量统计 =="
    local v_out=""
    v_out="$(vnstat -m 2>&1 || vnstat 2>&1 || true)"
    local _v_low="${v_out,,}"
    if [[ "$_v_low" == *"not enough"* || "$_v_low" == *"no interface"* || "$_v_low" == *created* ]]; then
        echo "$v_out"
        echo
        xmg_info "vnstat 刚刚部署或采样库初始化中，系统将在后台持续采样（通常 5~10 分钟后生成首批统计）"
    else
        echo "$v_out"
        xmg_info "vnstat 运行正常（数据从守护进程启动时刻开始累计）"
    fi
}

# ===== 进程与资源异常排查 =====

xmg_maint_process_inspect() {
    echo "==================== 进程与系统资源排查 ===================="
    echo
    echo "== 系统负载 (Load Average) =="
    uptime 2>/dev/null || true
    echo

    echo "== 内存状态 (Free) =="
    xmg_mem_free_show 2>/dev/null || true
    echo

    echo "== CPU 占用最高 TOP 5 进程 =="
    if ps -eo pid,ppid,user,%cpu,%mem,comm --sort=-%cpu >/dev/null 2>&1; then
        ps -eo pid,ppid,user,%cpu,%mem,comm --sort=-%cpu 2>/dev/null | head -n 6 || true
    else
        # BusyBox ps（Alpine）不支持 --sort，改用 top 快照
        top -b -n 1 2>/dev/null | sed -n '1,10p' || true
    fi
    echo

    echo "== 内存占用最高 TOP 5 进程 =="
    if ps -eo pid,ppid,user,%mem,%cpu,comm --sort=-%mem >/dev/null 2>&1; then
        ps -eo pid,ppid,user,%mem,%cpu,comm --sort=-%mem 2>/dev/null | head -n 6 || true
    else
        top -b -n 1 2>/dev/null | sed -n '1,10p' || true
    fi
    echo

    echo "== 僵尸进程 (Zombie) 排查 =="
    local zombies=""
    zombies="$(ps -eo stat,pid,ppid,comm 2>/dev/null | grep -E '^[Zz]' || true)"
    if [ -z "$zombies" ]; then
        # BusyBox ps 不支持 -e，默认即全量
        zombies="$(ps -o stat,pid,ppid,comm 2>/dev/null | grep -E '^[Zz]' || true)"
    fi
    if [ -n "$zombies" ]; then
        xmg_warn "检测到系统存在僵尸进程:"
        echo "$zombies"
    else
        xmg_info "系统无残留僵尸进程 (0 zombies)"
    fi
    echo
}

# ===== 一键释放内存缓存 =====

# 受限容器中 /proc/sys/vm/drop_caches 常见为只读；把写入封装成可控返回码，
# 不让 set -e 的调用方因重定向失败直接退出。
xmg_maint_write_drop_caches() {
    local target="${1:-/proc/sys/vm/drop_caches}"
    if [ ! -e "$target" ] || [ ! -w "$target" ]; then
        xmg_warn "$target 不可写（容器环境常见），已跳过"
        return 1
    fi
    if ! printf '3\n' > "$target" 2>/dev/null; then
        xmg_warn "写入 $target 失败（当前内核或容器不允许 drop_caches）"
        return 1
    fi
    return 0
}

xmg_maint_drop_caches() {
    xmg_require_root

    echo "== 清理前内存状态 =="
    xmg_mem_free_show 2>/dev/null || true
    echo

    if xmg_confirm "确认同步磁盘并释放系统缓存? (sync && drop_caches)"; then
        xmg_info "正在同步文件系统缓存并触发回收 (drop_caches)..."
        sync
        if xmg_maint_write_drop_caches /proc/sys/vm/drop_caches; then
            xmg_info "缓存已释放"
        fi
        echo
        echo "== 清理后内存状态 =="
        xmg_mem_free_show 2>/dev/null || true
    else
        xmg_info "已取消"
    fi
}

# ===== 磁盘占用概览 =====

xmg_maint_disk_overview() {
    echo "== 磁盘分区 =="
    df -h 2>/dev/null || true
    echo

    echo "== journal 占用 =="
    journalctl --disk-usage 2>/dev/null || echo "journalctl 不可用"
    echo

    echo "== apt/包缓存目录占用 =="
    if [ -d /var/cache/apt ]; then
        du -sh /var/cache/apt 2>/dev/null || true
    elif [ -d /var/cache/dnf ]; then
        du -sh /var/cache/dnf 2>/dev/null || true
    elif [ -d /var/cache/yum ]; then
        du -sh /var/cache/yum 2>/dev/null || true
    elif [ -d /var/cache/apk ]; then
        du -sh /var/cache/apk 2>/dev/null || true
    else
        echo "无包管理器缓存目录"
    fi
    echo

    echo "== /opt/xmg 占用 =="
    local _xmg_home="${XMG_HOME:-/opt/xmg}"
    if [ -d "$_xmg_home" ]; then
        du -sh "$_xmg_home" 2>/dev/null || true
    else
        echo "$_xmg_home 不存在"
    fi
}

# ===== 菜单 =====

_xmg_maint_banner() {
    local title="${1:-系统维护}"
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

_xmg_maint_pause() {
    if declare -F xmg_ui_has_interactive_tty >/dev/null 2>&1; then
        xmg_ui_has_interactive_tty || return 0
    elif [ ! -t 0 ] || [ ! -t 1 ]; then
        return 0
    fi
    if declare -F xmg_pause >/dev/null 2>&1; then
        xmg_pause
    fi
}

_xmg_maint_emergency_menu() {
    local choice=""

    while true; do
        _xmg_maint_banner "系统急救与低频工具" "释放内存缓存 / 强解 apt/dpkg 死锁"
        echo "1. 一键释放内存缓存 (drop_caches)"
        echo "2. 强解 apt/dpkg 锁并修复状态 (Debian 系；Alpine 自动跳过)"
        echo "0. 返回"
        echo
        printf "请选择: "

        read -r choice || return 0

        case "$choice" in
            1)
                xmg_maint_drop_caches || true
                _xmg_maint_pause
                ;;
            2)
                if declare -F xmg_apt_unlock_and_repair >/dev/null 2>&1; then
                    xmg_warn "此操作会终止当前持有 apt/dpkg 锁的进程并修复包数据库（仅在确认后台更新已僵死时使用）"
                    if xmg_confirm "确认强制解除 apt/dpkg 锁并修复状态?"; then
                        xmg_apt_unlock_and_repair || true
                    else
                        xmg_info "已取消"
                    fi
                else
                    xmg_warn "当前函数不可用"
                fi
                _xmg_maint_pause
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                _xmg_maint_pause
                ;;
        esac
    done
}

xmg_maint_menu() {
    local choice=""

    while true; do
        _xmg_maint_banner "系统维护" "日常更新 / 深度清理(journal限容:$XMG_MAINT_JOURNAL_MAX) / 流量与进程排查"
        echo "1. 一键系统更新"
        echo "2. 深度磁盘清理 (journal 限容 + 包缓存 + 残留配置 + 旧日志)"
        echo "3. 流量统计 (vnstat)"
        echo "4. 磁盘占用概览"
        echo "5. 进程与资源排查 (TOP 5 负载 / 僵尸进程)"
        echo "6. 急救与低频工具 (释放内存缓存 drop_caches / 强解 apt 锁)"
        echo "0. 返回"
        echo
        echo "说明: 系统更新后如提示 reboot-required 建议尽快重启"
        echo
        printf "请选择: "

        read -r choice || return 0

        case "$choice" in
            1)
                xmg_maint_update || true
                _xmg_maint_pause
                ;;
            2)
                xmg_maint_clean || true
                _xmg_maint_pause
                ;;
            3)
                xmg_maint_vnstat || true
                _xmg_maint_pause
                ;;
            4)
                xmg_maint_disk_overview || true
                _xmg_maint_pause
                ;;
            5)
                xmg_maint_process_inspect || true
                _xmg_maint_pause
                ;;
            6)
                _xmg_maint_emergency_menu
                ;;
            0|q|Q)
                return 0
                ;;
            *)
                xmg_warn "无效选择"
                _xmg_maint_pause
                ;;
        esac
    done
}

# ===== 直接执行支持 =====
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    xmg_maint_menu
fi
