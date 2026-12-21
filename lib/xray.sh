#!/usr/bin/env bash
# shellcheck shell=bash
# coding: utf-8
#
# xray.sh - Xray 服务生命周期管理
#
# XMG_MENU_LABEL: Xray 服务管理
#
# 说明：
#   - 安装与更新内核：见 lib/core.sh（支持 stable/preview/pinned 通道）
#   - 配置能力已迁移至 state.sh / render.sh / proxy.sh
#   - 本文件只负责 systemd drop-in 与服务生命周期
#   - 所有 XMG 管理的 Xray 配置集中放在 /opt/xmg/xray 下
#

# ===== 安全加载 =====
if [ "${XMG_XRAY_SH_LOADED:-0}" = "1" ]; then
    return 0 2>/dev/null || exit 0
fi
XMG_XRAY_SH_LOADED=1

# ===== 默认配置 =====
XMG_XRAY_SERVICE="${XMG_XRAY_SERVICE:-xray}"
XMG_XRAY_INSTALL_URL="${XMG_XRAY_INSTALL_URL:-https://github.com/XTLS/Xray-install/raw/main/install-release.sh}"

# OpenRC（Alpine）服务脚本路径
XMG_INITD_DIR="${XMG_INITD_DIR:-/etc/init.d}"
XMG_XRAY_OPENRC_SCRIPT="${XMG_XRAY_OPENRC_SCRIPT:-$XMG_INITD_DIR/xray}"

# 依赖 os.sh（发行版 / init 抽象）。独立加载本模块时自动补齐。
if [ "${XMG_OS_SH_LOADED:-0}" != "1" ]; then
    _XMG_XRAY_OSDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    for _xmg_xray_os in "$_XMG_XRAY_OSDIR/os.sh" "${XMG_LIB_DIR:-/opt/xmg/lib}/os.sh"; do
        if [ -r "$_xmg_xray_os" ]; then
            # shellcheck source=/dev/null
            source "$_xmg_xray_os"
            break
        fi
    done
    unset _XMG_XRAY_OSDIR _xmg_xray_os
fi

# 依赖 detect.sh（机型真源：内存/CPU 配额）。独立加载本模块时自动补齐。
if [ "${XMG_DETECT_SH_LOADED:-0}" != "1" ]; then
    _XMG_XRAY_DETDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    for _xmg_xray_det in "$_XMG_XRAY_DETDIR/detect.sh" "${XMG_LIB_DIR:-/opt/xmg/lib}/detect.sh"; do
        if [ -r "$_xmg_xray_det" ]; then
            # shellcheck source=/dev/null
            source "$_xmg_xray_det"
            break
        fi
    done
    unset _XMG_XRAY_DETDIR _xmg_xray_det
fi

# ===== 依赖 common.sh 的路径变量 =====
if [ -z "${XMG_HOME:-}" ]; then
    XMG_HOME="${XMG_HOME:-/opt/xmg}"
fi
if [ -z "${XMG_XRAY_DIR:-}" ]; then
    XMG_XRAY_DIR="${XMG_XRAY_DIR:-$XMG_HOME/xray}"
fi
if [ -z "${XMG_XRAY_CONFIG:-}" ]; then
    XMG_XRAY_CONFIG="${XMG_XRAY_CONFIG:-$XMG_XRAY_DIR/config.json}"
fi
if [ -z "${XMG_LOG_DIR:-}" ]; then
    XMG_LOG_DIR="${XMG_LOG_DIR:-$XMG_HOME/log}"
fi
if [ -z "${XMG_RUN_DIR:-}" ]; then
    XMG_RUN_DIR="${XMG_RUN_DIR:-$XMG_HOME/run}"
fi

# Xray 在 XMG 统一目录下的日志目录
XMG_XRAY_LOG_DIR="${XMG_XRAY_LOG_DIR:-$XMG_LOG_DIR/xray}"

# ===== 基础检测 =====

xmg_xray_binary_exists() {
    xmg_cmd_exists xray || [ -x /usr/local/bin/xray ] || [ -x /usr/bin/xray ]
}

xmg_xray_get_bin() {
    # override / 显式自定义路径优先（缺失时 fail-closed，避免穿透到宿主机 PATH）：
    # doctor、selftest 等只读模块都走这里，确保自定义路径与测试桩不会被宿主二进制覆盖
    if [ -n "${XMG_XRAY_BIN_OVERRIDE:-}" ]; then
        if [ -x "$XMG_XRAY_BIN_OVERRIDE" ]; then
            printf '%s\n' "$XMG_XRAY_BIN_OVERRIDE"
            return 0
        fi
        return 1
    fi
    if [ -n "${XMG_XRAY_BIN:-}" ] && [ "$XMG_XRAY_BIN" != "/usr/local/bin/xray" ]; then
        if [ -x "$XMG_XRAY_BIN" ]; then
            printf '%s\n' "$XMG_XRAY_BIN"
            return 0
        fi
        return 1
    fi
    if xmg_cmd_exists xray; then
        command -v xray
        return 0
    fi
    if [ -x /usr/local/bin/xray ]; then
        printf '%s\n' "/usr/local/bin/xray"
        return 0
    fi
    if [ -x /usr/bin/xray ]; then
        printf '%s\n' "/usr/bin/xray"
        return 0
    fi
    return 1
}

# 当前 init 后端：systemd | openrc | sysvinit | none
xmg_xray_init_backend() {
    xmg_os_detect
    printf '%s\n' "$XMG_INIT_SYSTEM"
}

xmg_xray_print_version() {
    local xray_bin=""
    xray_bin="$(xmg_xray_get_bin)" || return 1
    "$xray_bin" version 2>/dev/null | head -1 || true
}

# ===== Go 运行时机型参数 =====
# 内存与 CPU 一律取 detect.sh 统一真源：容器内 /proc/meminfo 是宿主值，
# 必须以 cgroup 限额收敛，否则 512MB 容器会被判成宿主机大内存档位。
_xmg_xray_mem_total_mb() {
    local mb=0
    if declare -F xmg_detect_mem_total_mb >/dev/null 2>&1; then
        mb="$(xmg_detect_mem_total_mb 2>/dev/null || printf 0)"
    fi
    case "$mb" in ''|*[!0-9]*) mb=0 ;; esac
    printf '%s\n' "$mb"
}

# 并发度：<=512MB 机型收敛为 1（协程栈膨胀风险），其余按有效核数，上限 4
xmg_xray_gomaxprocs() {
    local mb="" cores=1
    mb="$(_xmg_xray_mem_total_mb)"
    if declare -F xmg_detect_cpu_cores >/dev/null 2>&1; then
        cores="$(xmg_detect_cpu_cores 2>/dev/null || printf 1)"
    fi
    case "$cores" in ''|*[!0-9]*) cores=1 ;; esac
    if [ "$cores" -lt 1 ]; then
        cores=1
    fi
    if [ "$mb" -eq 0 ] || [ "$mb" -le 512 ] || [ "$cores" -eq 1 ]; then
        printf '1'
        return 0
    fi
    if [ "$cores" -gt 4 ]; then
        cores=4
    fi
    printf '%s' "$cores"
}

# 有效内存：真正决定 Go 堆上限的不是标称总内存，而是「现在还能用多少」。
# 512MB 机型跑着其他服务、只剩 218MB 可用时，仍按标称值给 64MiB 堆，
# Go 峰值 RSS 能到 90MB，占掉可用内存的四成，离 OOM 只差一次突发。
# 计算下沉在 detect.sh 的 xmg_mem_effective_mb（与 WARP 分流分档共用同一口径）。
_xmg_xray_effective_mem_mb() {
    local mb=""
    if declare -F xmg_mem_effective_mb >/dev/null 2>&1; then
        mb="$(xmg_mem_effective_mb 2>/dev/null || printf 0)"
        case "$mb" in ''|*[!0-9]*) mb=0 ;; esac
        printf '%s' "$mb"
        return 0
    fi
    _xmg_xray_mem_total_mb
}

# 分档边界按「有效内存」校准：
#   <=96MB  32MiB —— 80MB 级机型，Xray RSS 与 geosite 加载峰值一起压进 60MB
#   <=192MB 40MiB
#   <=320MB 48MiB —— 218MB 可用 / 512MB 标称这类机器落这一档
#   <=512MB 64MiB
#   <=1024MB 100MiB，其余 150MiB
xmg_xray_gomemlimit() {
    local mb=""
    mb="$(_xmg_xray_effective_mem_mb)"
    if [ "$mb" -le 0 ]; then
        printf '100MiB'
    elif [ "$mb" -le 96 ]; then
        printf '32MiB'
    elif [ "$mb" -le 192 ]; then
        printf '40MiB'
    elif [ "$mb" -le 320 ]; then
        printf '48MiB'
    elif [ "$mb" -le 512 ]; then
        printf '64MiB'
    elif [ "$mb" -le 1024 ]; then
        printf '100MiB'
    else
        printf '150MiB'
    fi
}

# 服务级 fd 上限：与 tune 模块共用 os.sh 的分档规则
xmg_xray_nofile() {
    local mb=""
    mb="$(_xmg_xray_mem_total_mb)"
    if [ "$mb" -le 0 ]; then
        mb=512
    fi
    if declare -F xmg_nofile_for_mem_mb >/dev/null 2>&1; then
        xmg_nofile_for_mem_mb "$mb"
    else
        printf '1048576'
    fi
}

# 返回空串表示不注入（Go 默认 GOGC=100）：低内存档才需要更激进的回收
xmg_xray_gogc() {
    local mb=""
    mb="$(_xmg_xray_mem_total_mb)"
    if [ "$mb" -gt 0 ] && [ "$mb" -le 192 ]; then
        printf '40'
    elif [ "$mb" -gt 0 ] && [ "$mb" -le 384 ]; then
        printf '60'
    fi
}

# ===== 生成 drop-in 覆盖内容 =====
xmg_xray_geo_dir() {
    printf '%s' "${XMG_XRAY_ASSET_DIR:-${XMG_CORE_GEODATA_DIR:-/usr/local/share/xray}}"
}

xmg_xray_generate_dropin_content() {
    local cfg="${1:-${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}}"
    local xray_bin=""
    if declare -F xmg_xray_get_bin >/dev/null 2>&1; then
        xray_bin="$(xmg_xray_get_bin 2>/dev/null || true)"
    elif command -v xray >/dev/null 2>&1; then
        xray_bin="$(command -v xray)"
    elif [ -x /usr/local/bin/xray ]; then
        xray_bin="/usr/local/bin/xray"
    elif [ -x /usr/bin/xray ]; then
        xray_bin="/usr/bin/xray"
    fi
    [ -n "$xray_bin" ] && [ -x "$xray_bin" ] || xray_bin="/usr/local/bin/xray"

    local memlimit="" gogc="" procs="" asset_dir=""
    memlimit="$(xmg_xray_gomemlimit)"
    gogc="$(xmg_xray_gogc)"
    procs="$(xmg_xray_gomaxprocs)"
    asset_dir="$(xmg_xray_geo_dir)"
    asset_dir="${asset_dir//\\/\\\\}"
    asset_dir="${asset_dir//\"/\\\"}"

    cat <<EOF
# XMG 管理的 drop-in 覆盖文件
# 此文件优先级高于官方的 10-donot_touch_single_conf.conf
# 请勿手动编辑，由 XMG 自动管理
[Service]
User=root
LimitNOFILE=$(xmg_xray_nofile)
Environment="GOMEMLIMIT=$memlimit"
Environment="GODEBUG=madvdontneed=1"
Environment="GOMAXPROCS=$procs"
Environment="XRAY_LOCATION_ASSET=$asset_dir"
EOF
    [ -n "$gogc" ] && printf 'Environment="GOGC=%s"\n' "$gogc"
    cat <<EOF
ExecStart=
ExecStart=$xray_bin run -config $cfg
EOF
}

# ===== OpenRC (Alpine) 服务脚本 =====
# 与 systemd drop-in 等价：同样的 GOMEMLIMIT/GODEBUG/GOMAXPROCS 内存抑制，
# 同样的 nofile 上限，同样的崩溃自动拉起。
xmg_xray_generate_openrc_content() {
    local cfg="${1:-${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}}"
    local xray_bin="${2:-}"

    [ -n "$xray_bin" ] || xray_bin="$(xmg_xray_get_bin 2>/dev/null || true)"
    [ -n "$xray_bin" ] || xray_bin="/usr/local/bin/xray"

    # 新版 OpenRC 才有 supervise-daemon；缺失时退回 start-stop-daemon 后台模式
    local supervisor_block=""
    if [ -x /sbin/supervise-daemon ] || command -v supervise-daemon >/dev/null 2>&1; then
        supervisor_block='supervisor=supervise-daemon
respawn_delay=5
respawn_max=0'
    else
        supervisor_block='command_background=true'
    fi

    cat <<'OPENRC_EOF'
#!/sbin/openrc-run
# XMG 管理的 Xray OpenRC 服务脚本
# 由 xmg 自动生成，请勿手工编辑；重新执行 xmg xray 相关操作会覆盖本文件
description="Xray Service"
OPENRC_EOF

    # Go 运行时内存抑制：与 systemd 环境下的 drop-in 保持同一套取值
    local memlimit="" gogc="" procs="" asset_dir=""
    memlimit="$(xmg_xray_gomemlimit)"
    gogc="$(xmg_xray_gogc)"
    procs="$(xmg_xray_gomaxprocs)"
    asset_dir="$(xmg_xray_geo_dir)"
    asset_dir="${asset_dir//\\/\\\\}"
    asset_dir="${asset_dir//\"/\\\"}"
    printf 'export GOMEMLIMIT=%s\n' "$memlimit"
    printf 'export GODEBUG=madvdontneed=1\n'
    printf 'export GOMAXPROCS=%s\n' "$procs"
    printf 'export XRAY_LOCATION_ASSET="%s"\n' "$asset_dir"
    [ -n "$gogc" ] && printf 'export GOGC=%s\n' "$gogc"
    printf '\n'

    printf 'command="%s"\n' "$xray_bin"
    printf 'command_args="run -config %s"\n' "$cfg"
    printf '%s\n' 'command_user="root"'
    printf '%s\n' 'pidfile="/run/xray.pid"'
    printf 'rc_ulimit="-n %s"\n' "$(xmg_xray_nofile)"
    printf '%s\n\n' "$supervisor_block"

    # 依赖写软依赖 use net：LXC/容器里 networking 服务常常没运行，
    # 硬依赖会让 OpenRC 直接拒绝启动（宿主机已配好网卡，进程本身不需要该服务）
    cat <<'OPENRC_EOF'
depend() {
    use net
    after net firewall
}
OPENRC_EOF

    # 日志目录权限（Xray 自身写 /opt/xmg/log/xray，目录必须存在且可写）
    local log_dir="${XMG_XRAY_LOG_DIR:-/opt/xmg/log/xray}"
    printf '\nstart_pre() {
    mkdir -p "%s" 2>/dev/null || return 1
    chmod 0750 "%s" 2>/dev/null || return 1
}
' \
        "$log_dir" "$log_dir"
}

# 安装（或覆盖）OpenRC 服务脚本并设为开机自启
xmg_xray_install_openrc_service() {
    local cfg="${1:-${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}}"
    local xray_bin=""
    xray_bin="$(xmg_xray_get_bin 2>/dev/null || true)"

    if [ -z "$xray_bin" ] && [ ! -x /usr/local/bin/xray ]; then
        xmg_warn "未找到 Xray 可执行程序，跳过 OpenRC 服务安装"
        return 1
    fi

    mkdir -p "$XMG_INITD_DIR" || return 1

    # 非 XMG 生成的同名脚本先备份，避免覆盖发行版/用户自己的服务定义
    if [ -f "$XMG_XRAY_OPENRC_SCRIPT" ] && \
       ! grep -q "XMG 管理的 Xray OpenRC 服务脚本" "$XMG_XRAY_OPENRC_SCRIPT" 2>/dev/null; then
        local bak=""
        bak="${XMG_XRAY_OPENRC_SCRIPT}.xmg-backup.$(date +%Y%m%d_%H%M%S)"
        cp -a "$XMG_XRAY_OPENRC_SCRIPT" "$bak" 2>/dev/null && \
            xmg_info "已备份现有 OpenRC 脚本: $bak" || true
    fi

    local staged_script=""
    staged_script="$(mktemp "${XMG_XRAY_OPENRC_SCRIPT}.xmg-new.XXXXXX")" || return 1
    if ! xmg_xray_generate_openrc_content "$cfg" "$xray_bin" > "$staged_script" || ! chmod 0755 "$staged_script" || ! mv -f -- "$staged_script" "$XMG_XRAY_OPENRC_SCRIPT"; then
        rm -f -- "$staged_script" 2>/dev/null || true
        return 1
    fi
    _XMG_XRAY_UNIT_CHANGED=1

    xmg_info "已生成 OpenRC 服务脚本: $XMG_XRAY_OPENRC_SCRIPT"
    xmg_svc_enable "$XMG_XRAY_SERVICE" >/dev/null 2>&1 \
        && xmg_info "Xray 已加入 default 运行级（开机自启）" \
        || xmg_warn "rc-update add $XMG_XRAY_SERVICE 失败，请手动检查"
    return 0
}

# 移除 XMG 管理的 OpenRC 服务脚本
xmg_xray_remove_openrc_service() {
    if [ -f "$XMG_XRAY_OPENRC_SCRIPT" ]; then
        xmg_svc_disable "$XMG_XRAY_SERVICE" >/dev/null 2>&1 || true
        xmg_svc_stop "$XMG_XRAY_SERVICE" >/dev/null 2>&1 || true
        rm -f "$XMG_XRAY_OPENRC_SCRIPT" 2>/dev/null || true
        xmg_info "已移除 OpenRC 服务脚本: $XMG_XRAY_OPENRC_SCRIPT"
    fi
}

# ===== 服务注册统一入口 =====
# systemd -> drop-in 覆盖；OpenRC -> /etc/init.d/xray
xmg_xray_patch_systemd_unit() {
    if ! xmg_init_use_systemd_units; then
        if xmg_init_is_openrc; then
            xmg_xray_install_openrc_service "${1:-}"
            return $?
        fi
        if xmg_init_is_sysvinit; then
            xmg_warn "检测到 SysV init 环境，XMG 仅自动生成 systemd 与 OpenRC 服务"
            xmg_warn "请手动将启动命令写入 /etc/init.d: $(xmg_xray_get_bin 2>/dev/null || echo xray) run -config ${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}"
            return 1
        fi
        xmg_warn "未检测到可用的服务管理器，已跳过开机自启配置"
        return 1
    fi

    _xmg_xray_patch_systemd_unit_impl "${1:-}"
}

# ===== 自动修改 systemd unit 的 ExecStart =====
# 确保 Xray 服务启动时读取的是 XMG 统一配置路径，并注入 Go 内存压制与并发限制
_xmg_xray_patch_systemd_unit_impl() {
    local req_cfg="${1:-}"
    local xray_unit=""
    local unit_found=0
    local sys_dir="${XMG_SYSTEMD_DIR:-/etc/systemd/system}"

    # 查找 Xray 的 systemd unit 文件（显式覆盖 XMG_SYSTEMD_DIR 时只检查目标目录，避免泄漏宿主机 unit）
    local path=""
    local -a unit_candidates=()
    if [ -n "${XMG_SYSTEMD_DIR:-}" ]; then
        unit_candidates=("${sys_dir}/xray.service")
    else
        unit_candidates=("/etc/systemd/system/xray.service" "/lib/systemd/system/xray.service" "/usr/lib/systemd/system/xray.service")
    fi
    for path in "${unit_candidates[@]}"; do
        if [ -f "$path" ]; then
            xray_unit="$path"
            unit_found=1
            break
        fi
    done

    # 关键自愈：未找到 unit 时，若系统中存在 xray 二进制，直接自动生成自包含服务单元
    if [ "$unit_found" -ne 1 ]; then
        local xray_bin=""
        if declare -F xmg_xray_get_bin >/dev/null 2>&1; then
            xray_bin="$(xmg_xray_get_bin 2>/dev/null || true)"
        elif command -v xray >/dev/null 2>&1; then
            xray_bin="$(command -v xray)"
        elif [ -x /usr/local/bin/xray ]; then
            xray_bin="/usr/local/bin/xray"
        elif [ -x /usr/bin/xray ]; then
            xray_bin="/usr/bin/xray"
        fi

        if [ -n "$xray_bin" ] && [ -x "$xray_bin" ]; then
            xmg_info "未检测到现有 xray.service，正在自动生成自包含 systemd unit..."
            mkdir -p "${sys_dir}"
            cat > "${sys_dir}/xray.service" << EOF_UNIT
[Unit]
Description=Xray Service
Documentation=https://github.com/xtls
After=network.target nss-lookup.target

[Service]
User=root
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE
NoNewPrivileges=true
Environment="GOMEMLIMIT=$(xmg_xray_gomemlimit)"
Environment="GOGC=$(xmg_xray_gogc)"
Environment="GODEBUG=madvdontneed=1"
Environment="GOMAXPROCS=$(xmg_xray_gomaxprocs)"
ExecStart=$xray_bin run -config ${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}
Restart=on-failure
RestartPreventExitStatus=23
LimitNPROC=10000
LimitNOFILE=$(xmg_xray_nofile)

[Install]
WantedBy=multi-user.target
EOF_UNIT
            chmod 644 "${sys_dir}/xray.service"
            systemctl daemon-reload >/dev/null 2>&1 || true
            systemctl enable xray >/dev/null 2>&1 || true
            xray_unit="${sys_dir}/xray.service"
            unit_found=1
            xmg_info "已成功自愈生成 Xray systemd unit: $xray_unit"
        else
            xmg_warn "未找到 Xray 可执行程序与 systemd unit，跳过自动配置"
            return 1
        fi
    fi

    xmg_info "检测到 Xray systemd unit: $xray_unit"

    local dropin_dir="${sys_dir}/xray.service.d"
    local dropin_file="${dropin_dir}/20-xmg.conf"

    mkdir -p "$dropin_dir"

    local target_cfg="${req_cfg:-${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}}"
    local expected=""
    expected="$(xmg_xray_generate_dropin_content "$target_cfg")"
    # 与当前机型期望内容比对：机型（内存/CPU 配额）变化后自动刷新，不再「存在即跳过」
    if [ -f "$dropin_file" ] && [ "$(cat "$dropin_file" 2>/dev/null || true)" = "$expected" ]; then
        xmg_info "drop-in 覆盖已与当前机型参数一致 (GOMEMLIMIT=$(xmg_xray_gomemlimit) / GOMAXPROCS=$(xmg_xray_gomaxprocs))，无需修改"
        return 0
    fi

    # 备份现有 drop-in（如果存在）
    if [ -f "$dropin_file" ]; then
        local backup_dropin=""
        backup_dropin="${dropin_file}.xmg-backup.$(date +%Y%m%d_%H%M%S)"
        cp "$dropin_file" "$backup_dropin" 2>/dev/null && \
            xmg_info "已备份现有 drop-in 到: $backup_dropin" || true
    fi

    xmg_xray_generate_dropin_content "$target_cfg" > "$dropin_file"

    if grep -q "$target_cfg" "$dropin_file" 2>/dev/null && grep -q "GOMEMLIMIT=" "$dropin_file" 2>/dev/null; then
        xmg_info "drop-in 覆盖已按当前机型刷新 (GOMEMLIMIT=$(xmg_xray_gomemlimit) / GOMAXPROCS=$(xmg_xray_gomaxprocs))"
    else
        xmg_warn "drop-in 覆盖文件写入失败"
        return 1
    fi

    systemctl daemon-reload >/dev/null 2>&1 || true
    _XMG_XRAY_UNIT_CHANGED=1
    return 0
}

# ===== 移除 XMG 覆盖（恢复官方行为）=====
xmg_xray_restore_systemd_unit() {
    if ! xmg_init_use_systemd_units; then
        if [ -f "$XMG_XRAY_OPENRC_SCRIPT" ]; then
            xmg_xray_remove_openrc_service
            return 0
        fi
        xmg_warn "未找到 XMG 管理的服务脚本: $XMG_XRAY_OPENRC_SCRIPT"
        return 1
    fi

    local sys_dir="${XMG_SYSTEMD_DIR:-/etc/systemd/system}"
    local dropin_dir="${sys_dir}/xray.service.d"
    local dropin_file="${dropin_dir}/20-xmg.conf"

    if [ ! -f "$dropin_file" ]; then
        xmg_warn "未找到 XMG drop-in 覆盖: $dropin_file"
        return 1
    fi

    rm -f "$dropin_file" && xmg_info "已移除 XMG drop-in 覆盖: $dropin_file"
    rmdir "$dropin_dir" 2>/dev/null || true

    systemctl daemon-reload >/dev/null 2>&1 || true
    xmg_info "Xray 已恢复官方 systemd unit 配置（重启服务后生效）"
}

# ===== 运行时参数全量重同步（三系统 init 服务 + 自适应 bufferSize）=====
xmg_xray_sync_runtime() {
    local unit_only=0
    [ "${1:-}" = "--unit-only" ] && unit_only=1
    [ "${_XMG_IN_SYNC_RUNTIME:-0}" = 1 ] && return 0
    local _XMG_IN_SYNC_RUNTIME=1

    if declare -F xmg_os_detect >/dev/null 2>&1; then
        if [ -n "${MOCK_OS_ID:-}" ] || [ -n "${MOCK_INIT:-}" ]; then xmg_os_detect force >/dev/null 2>&1 || true
        else xmg_os_detect >/dev/null 2>&1 || true; fi
    fi

    local cfg="${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}" rc=0 _lib_dir="" _sf="" _pf=""
    local _XMG_XRAY_UNIT_CHANGED=0 _did_apply=0
    xmg_xray_patch_systemd_unit "$cfg" || rc=$?
    [ "$unit_only" -eq 0 ] || return "$rc"

    if ! declare -F xmg_state_get >/dev/null 2>&1; then
        _lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
        for _sf in "$_lib_dir/state.sh" "${XMG_LIB_DIR:-${XMG_HOME:-/opt/xmg}/lib}/state.sh"; do
            if [ -r "$_sf" ]; then source "$_sf" >/dev/null 2>&1 || true; break; fi
        done
    fi
    if ! declare -F xmg_state_get >/dev/null 2>&1; then return "$rc"; fi
    declare -F xmg_state_load >/dev/null 2>&1 && xmg_state_load >/dev/null 2>&1 || true

    local buffer_auto=0 has_inbound=0 has_ss2022=0 legacy_vless=0 vless_enc="" vless_dec=""
    [ "$(xmg_state_get XMG_BUFFER_AUTO 0)" = 1 ] && buffer_auto=1
    if [ "$(xmg_state_get PROXY_VLESS_ENABLED 0)" = 1 ]; then
        has_inbound=1
        vless_enc="$(xmg_state_get PROXY_VLESS_ENCRYPTION "")"
        vless_dec="$(xmg_state_get PROXY_VLESS_DECRYPTION "")"
        if [ -z "$vless_enc" ] || [ "$vless_enc" = none ] || [ -z "$vless_dec" ] || [ "$vless_dec" = none ] || [ "$vless_enc" = "$vless_dec" ]; then legacy_vless=1; fi
    fi
    if [ "$(xmg_state_get PROXY_SOCKS_ENABLED 0)" = 1 ] || [ "$(xmg_state_get PROXY_REALITY_ENABLED 0)" = 1 ]; then has_inbound=1; fi
    if [ "$(xmg_state_get PROXY_SS2022_ENABLED 0)" = 1 ]; then has_inbound=1; has_ss2022=1; fi

    # SS2022 synchronization is independent of adaptive buffer mode. A valid
    # VLESS key pair may coexist; legacy VLESS still requires user reconfigure.
    if [ "$has_inbound" = 1 ] && [ "$legacy_vless" = 0 ] && { [ "$buffer_auto" = 1 ] || [ "$has_ss2022" = 1 ]; }; then
        if ! declare -F xmg_proxy_apply >/dev/null 2>&1; then
            _lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
            for _pf in "$_lib_dir/proxy.sh" "${XMG_LIB_DIR:-${XMG_HOME:-/opt/xmg}/lib}/proxy.sh"; do
                if [ -r "$_pf" ]; then source "$_pf" >/dev/null 2>&1 || true; break; fi
            done
        fi
        if declare -F xmg_proxy_apply >/dev/null 2>&1; then
            _did_apply=1
            if [ "$buffer_auto" = 1 ]; then xmg_proxy_apply --buffer-size auto || rc=$?
            else xmg_proxy_apply || rc=$?; fi
        fi
    elif [ "$legacy_vless" = 1 ] && [ "$has_ss2022" = 1 ]; then
        xmg_warn "检测到缺少有效密钥的旧 VLESS 节点；请重新配置后再同步 SS2022。"
    elif [ "$has_inbound" = 0 ] && [ "$buffer_auto" = 1 ] && [ -f "${XMG_STATE_FILE:-}" ] \
        && declare -F xmg_state_adaptive_buffer_size >/dev/null 2>&1; then
        local _target_buf="" _cur_buf=""
        _target_buf="$(xmg_state_adaptive_buffer_size 2>/dev/null || true)"
        _cur_buf="$(xmg_state_get XMG_BUFFER_SIZE "")"
        if [ -n "$_target_buf" ] && [ "$_target_buf" != "$_cur_buf" ]; then xmg_state_set XMG_BUFFER_SIZE "$_target_buf" >/dev/null 2>&1 || true; fi
    fi
    if [ "$_did_apply" -eq 0 ] && [ "${_XMG_XRAY_UNIT_CHANGED:-0}" -eq 1 ] \
        && [ "${XMG_TEST_MODE:-0}" != "1" ] && [ "${XMG_PROXY_NO_RELOAD:-0}" != "1" ] \
        && xmg_svc_supported && xmg_svc_is_active "${XMG_XRAY_SERVICE:-xray}" >/dev/null 2>&1; then
        xmg_xray_restart_hard || rc=$?
    fi
    return "$rc"
}
# ===== 安装 / 更新 =====
# 内核安装/更新委托给 core.sh（按 state 记录的通道装 stable/preview/pinned），
# 本函数只负责 drop-in 覆盖与开机自启等 systemd 侧收尾。
xmg_xray_install_update() {
    xmg_require_root || return $?
    xmg_mkdirs
    mkdir -p "$XMG_XRAY_LOG_DIR"

    if ! xmg_core_install; then
        xmg_error "Xray 内核安装失败"
        return 1
    fi

    xmg_xray_patch_systemd_unit

    if xmg_svc_supported; then
        xmg_svc_reload_manager
        xmg_svc_enable "$XMG_XRAY_SERVICE" >/dev/null 2>&1 && \
            xmg_info "Xray 已设置为开机自启" || xmg_warn "设置开机自启失败"
    fi
    return 0
}

# 只下载并执行官方卸载脚本；下载失败、语法异常或执行失败都明确返回错误。
_xmg_xray_run_official_remove() {
    local script_tmp="" rc=0
    command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 || {
        xmg_error "卸载 Xray 需要 curl 或 wget，官方源未执行"
        return 4
    }
    script_tmp="$(mktemp "${TMPDIR:-/tmp}/xmg-xray-remove.XXXXXX")" || {
        xmg_error "无法创建 Xray 官方卸载脚本暂存文件"
        return 4
    }
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 8 --max-time 20 "$XMG_XRAY_INSTALL_URL" -o "$script_tmp" 2>/dev/null || rc=$?
    else
        wget -q -T 8 --tries=1 -O "$script_tmp" "$XMG_XRAY_INSTALL_URL" 2>/dev/null || rc=$?
    fi
    if [ "$rc" -ne 0 ] || [ ! -s "$script_tmp" ]; then
        rm -f -- "$script_tmp"
        xmg_error "下载 Xray 官方卸载脚本失败；未尝试镜像或备用源"
        return 4
    fi
    if ! bash -n "$script_tmp" >/dev/null 2>&1; then
        rm -f -- "$script_tmp"
        xmg_error "Xray 官方卸载脚本语法校验失败，拒绝执行"
        return 4
    fi
    if bash "$script_tmp" remove >/dev/null 2>&1; then
        rc=0
    else
        rc=$?
    fi
    rm -f -- "$script_tmp"
    if [ "$rc" -ne 0 ]; then
        xmg_error "Xray 官方卸载脚本执行失败 (rc=$rc)"
        return "$rc"
    fi
    return 0
}
# ===== 卸载 =====

xmg_xray_uninstall() {
    xmg_require_root || return $?

    if ! xmg_xray_binary_exists; then
        xmg_warn "未检测到 Xray 命令，可能尚未安装"
    fi

    xmg_warn "即将卸载 Xray"
    xmg_warn "XMG 管理的 Xray 配置目录: $XMG_XRAY_DIR"

    if ! xmg_confirm "确认卸载 Xray?"; then
        xmg_info "已取消"
        return 0
    fi

    # 停止并禁用服务
    if xmg_svc_supported; then
        xmg_svc_stop "$XMG_XRAY_SERVICE" >/dev/null 2>&1 || true
        xmg_svc_disable "$XMG_XRAY_SERVICE" >/dev/null 2>&1 || true
    fi

    # 官方源失败即中止，不执行任何镜像或备用源回退。
    xmg_info "正在清理 Xray 系统文件与内核..."
    _xmg_xray_run_official_remove || return $?
    # 官方卸载脚本已成功执行；以下仅清理 XMG 管理的本地残留。
    rm -f /usr/local/bin/xray /usr/bin/xray /opt/xmg/bin/xray 2>/dev/null || true
    rm -rf /usr/local/share/xray /usr/share/xray /etc/xray /usr/local/etc/xray 2>/dev/null || true

    # 删除 XMG 管理的 Xray 配置目录
    if [ -d "$XMG_XRAY_DIR" ]; then
        rm -rf "$XMG_XRAY_DIR" 2>/dev/null || true
        xmg_info "已删除配置目录: $XMG_XRAY_DIR"
    fi

    # 删除 XMG 管理的 Xray 日志目录
    if [ -d "$XMG_XRAY_LOG_DIR" ]; then
        rm -rf "$XMG_XRAY_LOG_DIR" 2>/dev/null || true
        xmg_info "已删除日志目录: $XMG_XRAY_LOG_DIR"
    fi

    # 清理 systemd unit 残留
    # 用 use_systemd_units 而非 is_systemd：容器/chroot 里 systemd 未运行，
    # 但 unit 文件仍然存在，必须一并清掉
    if xmg_init_use_systemd_units; then
        local path=""
        for path in "/etc/systemd/system/xray.service" "/etc/systemd/system/xray@.service" "/lib/systemd/system/xray.service" "/usr/lib/systemd/system/xray.service"; do
            rm -f "$path" 2>/dev/null || true
        done
        rm -rf /etc/systemd/system/xray.service.d 2>/dev/null || true
        systemctl daemon-reload >/dev/null 2>&1 || true
    else
        # OpenRC 残留清理
        xmg_xray_remove_openrc_service >/dev/null 2>&1 || true
        rm -f /run/xray.pid 2>/dev/null || true
    fi

    xmg_info "Xray 卸载流程完成 (已彻底清理二进制、服务与配置)"
}

# ===== 配置管理 =====

xmg_xray_validate_config() {
    local xray_bin="" asset_dir=""

    xray_bin="$(xmg_xray_get_bin)" || {
        xmg_error "xray 命令不存在，无法校验配置"
        return 1
    }
    asset_dir="$(xmg_xray_geo_dir)"

    if [ -f "$XMG_XRAY_CONFIG" ]; then
        XRAY_LOCATION_ASSET="$asset_dir" "$xray_bin" run -test -c "$XMG_XRAY_CONFIG" || return 1
    else
        xmg_error "未找到 Xray 配置: $XMG_XRAY_CONFIG"
        return 1
    fi
}

xmg_xray_show_config() {
    if [ -f "$XMG_XRAY_CONFIG" ]; then
        echo "Xray 配置路径: $XMG_XRAY_CONFIG"
        echo
        cat "$XMG_XRAY_CONFIG"
    else
        xmg_warn "未找到 Xray 配置: $XMG_XRAY_CONFIG"
    fi
}

# ===== 服务生命周期 =====

xmg_xray_start() {
    xmg_require_root || return $?
    local rc=0
    xmg_systemctl start "$XMG_XRAY_SERVICE" || rc=$?
    if [ "$rc" -ne 0 ]; then
        xmg_error "Xray 启动失败 (rc=$rc)"
        return "$rc"
    fi
    xmg_info "Xray 已启动"
    return 0
}

xmg_xray_stop() {
    xmg_require_root || return $?
    local rc=0
    xmg_systemctl stop "$XMG_XRAY_SERVICE" || rc=$?
    if [ "$rc" -ne 0 ]; then
        xmg_error "Xray 停止失败 (rc=$rc)"
        return "$rc"
    fi
    xmg_info "Xray 已停止"
    return 0
}

xmg_xray_restart() {
    xmg_require_root || return $?
    local rc=0
    if xmg_xray_restart_hard; then
        xmg_info "Xray 已重启（stop → start 已验证 active）"
        return 0
    else
        rc=$?
        xmg_error "Xray 重启失败，请检查: $( [ "${XMG_INIT_SYSTEM:-}" = "openrc" ] && echo "rc-service $XMG_XRAY_SERVICE status" || echo "systemctl status $XMG_XRAY_SERVICE" )"
        return "$rc"
    fi
}

# 硬重启：停 → 等进程退出 → 启 → 等 active
# 配置变更、WARP 出站切换、内核二进制更新后都必须走这里，
# 直接 restart 在进程未完全退出时会让新进程 bind 失败
xmg_xray_restart_hard() {
    local svc="${XMG_XRAY_SERVICE:-xray}"
    local timeout="${1:-8}"
    local rc=0

    if ! xmg_svc_supported; then
        xmg_warn "未检测到可用的服务管理器（init=$XMG_INIT_SYSTEM），无法重启 $svc"
        return 1
    fi
    if declare -F xmg_core_patch_systemd_unit >/dev/null 2>&1; then
        xmg_core_patch_systemd_unit "${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}" >/dev/null 2>&1 || true
    elif declare -F xmg_xray_patch_systemd_unit >/dev/null 2>&1; then
        xmg_xray_patch_systemd_unit "${XMG_XRAY_CONFIG:-/opt/xmg/xray/config.json}" >/dev/null 2>&1 || true
    fi
    xmg_svc_reload_manager || return $?
    xmg_svc_restart_verified "$svc" "$timeout" || rc=$?
    if [ "$rc" -eq 1 ] && [ "${XMG_TEST_MODE:-0}" != "1" ]; then
        xmg_warn "$svc 首次重启未稳定进入 active，等待端口释放后自动重试 1 次..."
        sleep 1
        rc=0
        xmg_svc_restart_verified "$svc" "$timeout" || rc=$?
    fi
    if [ "$rc" -eq 1 ]; then
        xmg_error "$svc 启动后未进入 active，最近日志:"
        xmg_svc_logs "$svc" 15 2>/dev/null | sed "s/^/  /" >&2 || true
        return 1
    fi
    return "$rc"
}

xmg_xray_reload() {
    xmg_require_root || return $?
    xmg_info "Xray 不支持平滑重载配置，正在重启服务以生效新配置..."
    xmg_xray_restart
}

xmg_xray_status() {
    if ! xmg_svc_supported; then
        xmg_warn "未检测到可用的服务管理器（systemd / OpenRC），无法查看 Xray 状态"
        return 1
    fi
    xmg_svc_status "$XMG_XRAY_SERVICE" || true
}

# ===== 诊断 =====

xmg_xray_diag() {
    echo "========== Xray 安装诊断 =========="

    echo
    echo "[系统信息]"
    if [ -f /etc/os-release ]; then
        cat /etc/os-release
    else
        uname -a
    fi
    echo "xmg 视角: $(xmg_os_summary 2>/dev/null || echo unknown)"

    echo
    echo "[当前用户]"
    echo "uid=$(id -u), user=$(id -un 2>/dev/null || echo unknown)"

    echo
    echo "[XMG 统一目录]"
    echo "XMG_HOME=$XMG_HOME"
    echo "XMG_XRAY_DIR=$XMG_XRAY_DIR"
    echo "XMG_XRAY_CONFIG=$XMG_XRAY_CONFIG"
    echo "XMG_XRAY_LOG_DIR=$XMG_XRAY_LOG_DIR"

    echo
    echo "[命令检测]"
    local cmd=""
    for cmd in xray curl wget systemctl rc-service rc-update unzip; do
        if xmg_cmd_exists "$cmd"; then
            echo "$cmd: $(command -v "$cmd")"
        else
            echo "$cmd: 未检测到"
        fi
    done

    echo
    echo "[Xray 版本]"
    if xmg_xray_binary_exists; then
        xmg_xray_print_version || echo "无法获取 xray version"
    else
        echo "xray 未安装"
    fi

    echo
    echo "[XMG 管理的 Xray 配置]"
    if [ -f "$XMG_XRAY_CONFIG" ]; then
        echo "存在: $XMG_XRAY_CONFIG"
        wc -l "$XMG_XRAY_CONFIG" 2>/dev/null || true
    else
        echo "不存在: $XMG_XRAY_CONFIG"
    fi

    echo
    echo "[系统 Xray 配置]"
    if [ -f /usr/local/etc/xray/config.json ]; then
        echo "存在: /usr/local/etc/xray/config.json"
        wc -l /usr/local/etc/xray/config.json 2>/dev/null || true
    else
        echo "不存在: /usr/local/etc/xray/config.json"
    fi

    echo
    echo "[XMG 统一日志目录]"
    if [ -d "$XMG_XRAY_LOG_DIR" ]; then
        ls -la "$XMG_XRAY_LOG_DIR"
    else
        echo "不存在: $XMG_XRAY_LOG_DIR"
    fi

    echo
    echo "[服务注册检测]"
    if xmg_init_use_systemd_units; then
        local unit_found=0 path=""
        for path in "/etc/systemd/system/xray.service" "/lib/systemd/system/xray.service" "/usr/lib/systemd/system/xray.service"; do
            if [ -f "$path" ]; then
                echo "存在: $path"
                echo "  ExecStart: $(grep 'ExecStart=' "$path" | head -1)"
                unit_found=1
            fi
        done
        [ "$unit_found" -eq 0 ] && echo "未找到 systemd unit"
        if [ -f "${XMG_SYSTEMD_DIR:-/etc/systemd/system}/xray.service.d/20-xmg.conf" ]; then
            echo "存在 XMG drop-in: ${XMG_SYSTEMD_DIR:-/etc/systemd/system}/xray.service.d/20-xmg.conf"
        fi
    elif xmg_init_is_openrc; then
        if [ -f "$XMG_XRAY_OPENRC_SCRIPT" ]; then
            echo "存在: $XMG_XRAY_OPENRC_SCRIPT"
            grep -E '^(command|command_args|supervisor|rc_ulimit)=' "$XMG_XRAY_OPENRC_SCRIPT" | sed 's/^/  /'
        else
            echo "未找到 OpenRC 服务脚本: $XMG_XRAY_OPENRC_SCRIPT"
        fi
        echo "运行级: $(rc-update show 2>/dev/null | grep -w "$XMG_XRAY_SERVICE" | head -1 || echo 未注册)"
    else
        echo "init 后端: $(xmg_xray_init_backend)"
    fi

    echo
    echo "[服务状态]"
    if xmg_svc_supported; then
        xmg_svc_status "$XMG_XRAY_SERVICE" || true
    else
        echo "无可用的服务管理器"
    fi

    echo
    echo "[GEO 分流与资产]"
    local _gd="" _gs="" _gi=""
    _gd="$(xmg_xray_geo_dir)"
    _gs="${XMG_XRAY_GEOSITE_FILE:-$_gd/geosite.dat}"
    _gi="${XMG_XRAY_GEOIP_FILE:-$_gd/geoip.dat}"
    echo "XRAY_LOCATION_ASSET=$_gd"
    echo "XRAY_GEO_ENABLED=$(xmg_state_get XRAY_GEO_ENABLED 1 2>/dev/null || echo 1)"
    echo "geosite.dat: $(if _xmg_xray_geo_has_geosite; then printf '就绪 (%s bytes)' "$(_xmg_xray_geo_size "$_gs")"; else echo '缺失或过小'; fi) ($_gs)"
    echo "geoip.dat  : $(if _xmg_xray_geo_has_geoip; then printf '就绪 (%s bytes)' "$(_xmg_xray_geo_size "$_gi")"; else echo '缺失或过小'; fi) ($_gi)"

    echo
    echo "[最近日志]"
    xmg_svc_logs "$XMG_XRAY_SERVICE" 50 || true
}

# ===== Xray 服务端 GEO 分流管理（独立于 WARP） =====
XMG_XRAY_GEO_BASE_URL="${XMG_XRAY_GEO_BASE_URL:-https://github.com/XTLS/Xray-rules-dat/releases/latest/download}"

_xmg_xray_geo_size() {
    local f="${1:-}" sz=0
    [ -f "$f" ] || { printf '0'; return 0; }
    sz="$(wc -c < "$f" 2>/dev/null || printf '0')"
    sz="${sz//[[:space:]]/}"
    [[ "$sz" =~ ^[0-9]+$ ]] || sz=0
    printf '%s' "$sz"
}

_xmg_xray_geo_has_geosite() {
    local f="${XMG_XRAY_GEOSITE_FILE:-$(xmg_xray_geo_dir)/geosite.dat}"
    local min_b="${XMG_XRAY_GEOSITE_MIN_BYTES:-65536}"
    [ -r "$f" ] && [ "$(_xmg_xray_geo_size "$f")" -ge "$min_b" ]
}

_xmg_xray_geo_has_geoip() {
    local f="${XMG_XRAY_GEOIP_FILE:-$(xmg_xray_geo_dir)/geoip.dat}"
    local min_b="${XMG_XRAY_GEOIP_MIN_BYTES:-32768}"
    [ -r "$f" ] && [ "$(_xmg_xray_geo_size "$f")" -ge "$min_b" ]
}

_xmg_xray_geo_sha256() {
    local f="${1:-}" out=""
    [ -f "$f" ] || return 1
    if command -v sha256sum >/dev/null 2>&1; then
        out="$(sha256sum -- "$f" 2>/dev/null || true)"
    elif command -v shasum >/dev/null 2>&1; then
        out="$(shasum -a 256 -- "$f" 2>/dev/null || true)"
    else
        return 1
    fi
    out="${out%% *}"
    [[ "$out" =~ ^[0-9A-Fa-f]{64}$ ]] || return 1
    printf '%s' "${out,,}"
}

_xmg_xray_geo_fetch() {
    local url="${1:-}" out="${2:-}"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 10 --max-time 60 -o "$out" "$url" 2>/dev/null
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 15 --tries=2 -O "$out" "$url" 2>/dev/null
    else
        return 1
    fi
}

_xmg_xray_geo_download_one() {
    local name="${1:-}" stage_dir="${2:-}" min_b="${3:-32768}" remote_name="${4:-}"
    if [ -z "$remote_name" ]; then
        case "$name" in
            geoip.dat) remote_name="geoip-lite.dat" ;;
            *)         remote_name="$name" ;;
        esac
    fi
    local gz_url="${XMG_XRAY_GEO_BASE_URL}/${remote_name}.gz"
    local sum_url="${XMG_XRAY_GEO_BASE_URL}/${remote_name}.gz.sha256sum"
    local gz_f="$stage_dir/${remote_name}.gz"
    local sum_f="$stage_dir/${remote_name}.gz.sha256sum"
    local out_f="$stage_dir/${name}"

    if ! _xmg_xray_geo_fetch "$gz_url" "$gz_f"; then
        xmg_error "下载 ${remote_name}.gz 失败: $gz_url"
        return 1
    fi
    if ! _xmg_xray_geo_fetch "$sum_url" "$sum_f"; then
        xmg_error "下载 ${remote_name}.gz.sha256sum 失败: $sum_url"
        return 1
    fi
    local expect="" actual=""
    read -r expect _ < "$sum_f" 2>/dev/null || true
    expect="${expect%$'\r'}"
    expect="${expect,,}"
    if ! [[ "$expect" =~ ^[0-9a-f]{64}$ ]]; then
        xmg_error "${remote_name}.gz.sha256sum 格式非法"
        return 1
    fi
    actual="$(_xmg_xray_geo_sha256 "$gz_f" 2>/dev/null || true)"
    if [ -z "$actual" ] || [ "$actual" != "$expect" ]; then
        xmg_error "${remote_name}.gz SHA-256 校验失败 (expect=$expect actual=${actual:-none})"
        return 1
    fi
    if command -v gzip >/dev/null 2>&1; then
        if ! gzip -dc "$gz_f" > "$out_f" 2>/dev/null; then
            xmg_error "解压 ${remote_name}.gz 失败"
            return 1
        fi
    else
        xmg_error "系统缺少 gzip，无法解压 ${remote_name}.gz"
        return 1
    fi
    local sz=0
    sz="$(_xmg_xray_geo_size "$out_f")"
    if [ "$sz" -lt "$min_b" ]; then
        xmg_error "${name} 解压后体积异常 ($sz < $min_b bytes)"
        return 1
    fi
    return 0
}

xmg_xray_geo_update() {
    local defer_reload=0
    if [ "${1:-}" = "--no-reload" ] || [ "${_XMG_GEO_DEFER_RELOAD:-0}" = "1" ]; then
        defer_reload=1
    fi
    local asset_dir="" stage_dir="" bak_dir="" need_site=1 need_ip=1
    asset_dir="$(xmg_xray_geo_dir)"
    stage_dir="$(mktemp -d "${TMPDIR:-/tmp}/xmg-geo-dl.XXXXXX")" || {
        xmg_error "无法创建 GEO 下载临时目录"
        return 1
    }
    bak_dir="$(mktemp -d "${TMPDIR:-/tmp}/xmg-geo-bak.XXXXXX")" || {
        rm -rf -- "$stage_dir"
        xmg_error "无法创建 GEO 备份临时目录"
        return 1
    }

    local min_site="${XMG_XRAY_GEOSITE_MIN_BYTES:-65536}"
    local min_ip="${XMG_XRAY_GEOIP_MIN_BYTES:-32768}"
    local rc=0

    xmg_info "正在从官方源下载并校验 GEO 数据 (geosite.dat + geoip-lite.dat)..."
    if [ "$need_site" -eq 1 ]; then
        _xmg_xray_geo_download_one "geosite.dat" "$stage_dir" "$min_site" "geosite.dat" || rc=1
    fi
    if [ "$rc" -eq 0 ] && [ "$need_ip" -eq 1 ]; then
        _xmg_xray_geo_download_one "geoip.dat" "$stage_dir" "$min_ip" "geoip-lite.dat" || rc=1
    fi
    if [ "$rc" -ne 0 ]; then
        rm -rf -- "$stage_dir" "$bak_dir"
        return 1
    fi

    mkdir -p "$asset_dir" || {
        rm -rf -- "$stage_dir" "$bak_dir"
        xmg_error "无法创建资产目录: $asset_dir"
        return 1
    }

    local site_dst="${XMG_XRAY_GEOSITE_FILE:-$asset_dir/geosite.dat}"
    local ip_dst="${XMG_XRAY_GEOIP_FILE:-$asset_dir/geoip.dat}"
    local had_site=0 had_ip=0
    if [ -f "$site_dst" ]; then cp -p -- "$site_dst" "$bak_dir/geosite.dat" && had_site=1; fi
    if [ -f "$ip_dst" ]; then cp -p -- "$ip_dst" "$bak_dir/geoip.dat" && had_ip=1; fi

    local site_tmp="" ip_tmp=""
    site_tmp="$(mktemp "${site_dst}.tmp.XXXXXX")" && cp -f -- "$stage_dir/geosite.dat" "$site_tmp" && chmod 644 "$site_tmp" && mv -f -- "$site_tmp" "$site_dst" || rc=1
    if [ "$rc" -eq 0 ]; then
        ip_tmp="$(mktemp "${ip_dst}.tmp.XXXXXX")" && cp -f -- "$stage_dir/geoip.dat" "$ip_tmp" && chmod 644 "$ip_tmp" && mv -f -- "$ip_tmp" "$ip_dst" || rc=1
    fi

    if [ "$rc" -ne 0 ]; then
        [ -n "$site_tmp" ] && rm -f -- "$site_tmp" 2>/dev/null || true
        [ -n "$ip_tmp" ] && rm -f -- "$ip_tmp" 2>/dev/null || true
        [ "$had_site" -eq 1 ] && cp -p -- "$bak_dir/geosite.dat" "$site_dst" 2>/dev/null || true
        [ "$had_ip" -eq 1 ] && cp -p -- "$bak_dir/geoip.dat" "$ip_dst" 2>/dev/null || true
        rm -rf -- "$stage_dir" "$bak_dir"
        xmg_error "原子替换 GEO 数据失败，已回滚旧文件"
        return 1
    fi

    # 若存在活跃配置且安装了 xray，则在新 XRAY_LOCATION_ASSET 下执行校验，失败立即回滚
    local xray_bin=""
    xray_bin="$(xmg_xray_get_bin 2>/dev/null || true)"
    if [ -f "$XMG_XRAY_CONFIG" ] && [ -n "$xray_bin" ] && [ -x "$xray_bin" ] && { [ "${XMG_TEST_MODE:-0}" != "1" ] || [ "${XMG_XRAY_GEO_VALIDATE:-0}" = "1" ]; }; then
        if ! XRAY_LOCATION_ASSET="$asset_dir" "$xray_bin" run -test -format json -c "$XMG_XRAY_CONFIG" >/dev/null 2>&1; then
            xmg_error "新 GEO 数据未能通过 Xray 配置校验，正在回滚旧文件..."
            if [ "$had_site" -eq 1 ]; then cp -p -- "$bak_dir/geosite.dat" "$site_dst" 2>/dev/null || true; else rm -f -- "$site_dst" 2>/dev/null || true; fi
            if [ "$had_ip" -eq 1 ]; then cp -p -- "$bak_dir/geoip.dat" "$ip_dst" 2>/dev/null || true; else rm -f -- "$ip_dst" 2>/dev/null || true; fi
            rm -rf -- "$stage_dir" "$bak_dir"
            return 1
        fi
    fi

    rm -rf -- "$stage_dir" "$bak_dir"
    xmg_info "GEO 数据已更新: geosite.dat ($(_xmg_xray_geo_size "$site_dst") B), geoip.dat ($(_xmg_xray_geo_size "$ip_dst") B)"

    if [ "$defer_reload" -eq 0 ] && [ "${XMG_TEST_MODE:-0}" != "1" ] && [ "${XMG_PROXY_NO_RELOAD:-0}" != "1" ] \
        && [ "$(xmg_state_get XRAY_GEO_ENABLED 1 2>/dev/null || echo 1)" = "1" ] \
        && xmg_svc_supported && xmg_svc_is_active "$XMG_XRAY_SERVICE" >/dev/null 2>&1; then
        xmg_xray_restart_hard || xmg_warn "GEO 数据已更新，但 Xray 重启失败，请手动执行 xmg xray restart"
    fi
    return 0
}

# 读取磁盘 state.env 到内存，但保留调用方已暂存的 XMG_STATE_STAGE 草稿
_xmg_xray_load_state_keep_stage() {
    declare -F xmg_state_load >/dev/null 2>&1 || return 0
    local -A _pending=()
    local _k=""
    if declare -p XMG_STATE_STAGE >/dev/null 2>&1; then
        for _k in "${!XMG_STATE_STAGE[@]}"; do
            _pending["$_k"]="${XMG_STATE_STAGE[$_k]}"
        done
    fi
    if [ -n "${XMG_STATE_FILE:-}" ] && [ -f "$XMG_STATE_FILE" ]; then
        xmg_state_load >/dev/null 2>&1 || true
    fi
    for _k in "${!_pending[@]}"; do
        XMG_STATE["$_k"]="${_pending[$_k]}"
    done
    return 0
}

_xmg_xray_geo_has_managed_inbound() {
    [ "$(xmg_state_get PROXY_SOCKS_ENABLED 0 2>/dev/null || echo 0)" = "1" ] && return 0
    [ "$(xmg_state_get PROXY_VLESS_ENABLED 0 2>/dev/null || echo 0)" = "1" ] && return 0
    [ "$(xmg_state_get PROXY_REALITY_ENABLED 0 2>/dev/null || echo 0)" = "1" ] && return 0
    [ "$(xmg_state_get PROXY_SS2022_ENABLED 0 2>/dev/null || echo 0)" = "1" ] && return 0
    return 1
}

_xmg_xray_geo_norm_flag() {
    case "${1:-}" in
        1|on|true|yes|y|ON|TRUE|YES) printf '1' ;;
        0|off|false|no|n|OFF|FALSE|NO) printf '0' ;;
        *) return 1 ;;
    esac
}

_xmg_xray_geo_mem_hint() {
    local mb=0
    mb="$(_xmg_xray_effective_mem_mb 2>/dev/null || printf '0')"
    [[ "$mb" =~ ^[0-9]+$ ]] || mb=0
    if [ "$mb" -gt 0 ] && [ "$mb" -le 96 ]; then
        xmg_warn "低内存提醒：当前有效内存约 ${mb}MB (GOMEMLIMIT=$(xmg_xray_gomemlimit))，同时加载 geosite.dat 与 geoip.dat 可能导致 OOM；建议先开启 Swap 或关闭 BLOCK_ADS"
    elif [ "$mb" -gt 0 ] && [ "$mb" -le 320 ]; then
        xmg_info "内存提醒：当前有效内存约 ${mb}MB (GOMEMLIMIT=$(xmg_xray_gomemlimit))，启用 GEO 会小幅增加内存占用"
    fi
}

_xmg_xray_geo_apply_state() {
    local geo_on="" block_cn="" block_ads="" block_priv="" warp_split=""
    geo_on="$(xmg_state_get XRAY_GEO_ENABLED 1 2>/dev/null || echo 1)"
    block_cn="$(xmg_state_get XRAY_GEO_BLOCK_CN 1 2>/dev/null || echo 1)"
    block_ads="$(xmg_state_get XRAY_GEO_BLOCK_ADS 1 2>/dev/null || echo 1)"
    block_priv="$(xmg_state_get XRAY_GEO_BLOCK_PRIVATE 1 2>/dev/null || echo 1)"
    warp_split="$(xmg_state_get XRAY_GEO_WARP_SPLIT 0 2>/dev/null || echo 0)"

    # 确保 unit drop-in / OpenRC 注入 XRAY_LOCATION_ASSET
    if [ "${XMG_TEST_MODE:-0}" != "1" ]; then
        xmg_xray_patch_systemd_unit "$XMG_XRAY_CONFIG" >/dev/null 2>&1 || true
    fi

    if _xmg_xray_geo_has_managed_inbound; then
        local _lib_dir="" _rf=""
        _lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
        if ! declare -F xmg_render_config >/dev/null 2>&1; then
            for _rf in "$_lib_dir/render.sh" "${XMG_LIB_DIR:-${XMG_HOME:-/opt/xmg}/lib}/render.sh"; do
                if [ -r "$_rf" ]; then
                    # shellcheck source=/dev/null
                    source "$_rf" >/dev/null 2>&1 || true
                    break
                fi
            done
        fi
        if declare -F xmg_render_config >/dev/null 2>&1 && declare -F xmg_state_commit >/dev/null 2>&1; then
            local _socks_on="" _vless_on="" _tmpdir="" _tmpcfg="" _rc=0
            _socks_on="$(xmg_state_get PROXY_SOCKS_ENABLED 0 2>/dev/null || echo 0)"
            _vless_on="$(xmg_state_get PROXY_VLESS_ENABLED 0 2>/dev/null || echo 0)"
            _tmpdir="$(mktemp -d)" || return 1
            _tmpcfg="$_tmpdir/config.json"
            if ! xmg_render_config "$_socks_on" "$_vless_on" > "$_tmpcfg"; then
                rm -rf -- "$_tmpdir"
                xmg_state_stage_clear
                xmg_error "渲染含 GEO 规则的 Xray 配置失败"
                return 4
            fi
            xmg_state_commit "$_tmpcfg" || _rc=$?
            rm -rf -- "$_tmpdir"
            if [ "$_rc" -ne 0 ]; then
                xmg_state_stage_clear
                return "$_rc"
            fi
            return 0
        fi
        xmg_state_commit_draft || return 1
        return 0
    fi

    # 无托管入站但存在外部 config.json：若安装了 jq，则原子更新 GEO blocked 规则，
    # 并在存在 warp-out 出站时同步 outbounds 顺序与托管 4 标签 warp-out 分流规则
    if [ -f "$XMG_XRAY_CONFIG" ] && command -v jq >/dev/null 2>&1; then
        local _lib_dir="" _rf=""
        _lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
        if ! declare -F _xmg_render_warp_split_domains_json >/dev/null 2>&1; then
            for _rf in "$_lib_dir/render.sh" "${XMG_LIB_DIR:-${XMG_HOME:-/opt/xmg}/lib}/render.sh"; do
                if [ -r "$_rf" ]; then
                    # shellcheck source=/dev/null
                    source "$_rf" >/dev/null 2>&1 || true
                    break
                fi
            done
        fi
        local _cfg_target="$XMG_XRAY_CONFIG"
        if [ -L "$_cfg_target" ] && command -v readlink >/dev/null 2>&1; then
            local _cfg_real=""
            _cfg_real="$(readlink -f "$_cfg_target" 2>/dev/null || true)"
            [ -n "$_cfg_real" ] && _cfg_target="$_cfg_real"
        fi
        local tmp_cfg="" asset_dir="" xray_bin="" ssh_port="22"
        tmp_cfg="$(umask 077; mktemp "${_cfg_target}.geo.XXXXXX.json")" || { xmg_state_stage_clear; return 1; }
        asset_dir="$(xmg_xray_geo_dir)"
        if declare -F _xmg_render_self_ssh_port >/dev/null 2>&1; then
            ssh_port="$(_xmg_render_self_ssh_port 2>/dev/null || echo 22)"
        fi
        local dom_arr="[]" ip_arr="[]" ws_doms="[]" ws_on=false
        if declare -F _xmg_render_warp_split_domains_json >/dev/null 2>&1; then
            ws_doms="$(_xmg_render_warp_split_domains_json)"
        else
            ws_doms='["geosite:openai", "geosite:anthropic", "geosite:google-gemini", "geosite:netflix"]'
        fi
        if [ "$geo_on" = "1" ]; then
            local -a ds=() is=()
            if _xmg_xray_geo_has_geosite; then
                [ "$block_ads" = "1" ] && ds+=('"geosite:category-ads-all"')
                [ "$block_cn" = "1" ] && ds+=('"geosite:cn"')
                [ "$warp_split" = "1" ] && ws_on=true
            fi
            if _xmg_xray_geo_has_geoip; then
                [ "$block_priv" = "1" ] && is+=('"geoip:private"')
                [ "$block_cn" = "1" ] && is+=('"geoip:cn"')
            fi
            if [ "${#ds[@]}" -gt 0 ]; then
                local _old_ifs="$IFS"
                IFS=,
                dom_arr="[${ds[*]}]"
                IFS="$_old_ifs"
            fi
            if [ "${#is[@]}" -gt 0 ]; then
                local _old_ifs="$IFS"
                IFS=,
                ip_arr="[${is[*]}]"
                IFS="$_old_ifs"
            fi
        fi
        if [ "${XMG_TEST_MODE:-0}" != "1" ] && [ -z "${XMG_MOCK_WARP_STACK:-}" ] && [ -z "${XMG_NET_STACK:-}" ] \
            && { [ -z "${XMG_NET_IPV4:-}" ] || [ -z "${XMG_NET_IPV6:-}" ]; }; then
            declare -F xmg_detect_network >/dev/null 2>&1 && xmg_detect_network >/dev/null 2>&1 || true
        fi
        local _host_v6_only=false
        if [ "${XMG_MOCK_WARP_STACK:-${XMG_NET_STACK:-}}" = "ipv6_only" ] \
            || { [ -z "${XMG_MOCK_WARP_STACK:-${XMG_NET_STACK:-}}" ] && [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; }; then
            _host_v6_only=true
        fi
        local jq_prog='
["geosite:category-ads-all", "geosite:cn"] as $m_geo_dom |
["geoip:private", "geoip:cn"] as $m_geo_ip |
def is_managed_geo:
  ((.outboundTag // "") == "blocked") and (
    (
      ((keys | sort) == ["domain","outboundTag","type"] or (keys | sort) == ["domain","outboundTag"])
      and ((.type // "field") == "field")
      and ((.domain // []) | type) == "array"
      and ((.domain // []) | length) > 0
      and all((.domain // [])[]; . as $x | ($m_geo_dom | index($x)) != null)
    )
    or (
      ((keys | sort) == ["ip","outboundTag","type"] or (keys | sort) == ["ip","outboundTag"])
      and ((.type // "field") == "field")
      and ((.ip // []) | type) == "array"
      and ((.ip // []) | length) > 0
      and all((.ip // [])[]; . as $x | ($m_geo_ip | index($x)) != null)
    )
  );
def is_managed_ws:
  ((keys | sort) == ["domain","outboundTag","type"] or (keys | sort) == ["domain","outboundTag"])
  and ((.type // "field") == "field")
  and ((.outboundTag // "") == "warp-out")
  and ((.domain // []) | type) == "array"
  and (((.domain // []) | sort) == ($ws_doms | sort));
def is_self_ssh:
  (.outboundTag // "") == "direct" and (.network // "") == "tcp" and ((.port // "") | tostring) == $ssh_port and (((.ip // []) | length) > 0 or ((.domain // []) | length) > 0);

([(.outbounds // [])[] | select((.tag // "") == "warp-out")] | length > 0) as $has_warp |
([(.outbounds // [])[] | select((.tag // "") == "warp-out") | (.settings.address // [])[] | select(tostring | test("^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+"))] | length > 0) as $warp_has_v4 |
([ ((.routing // {}).rules // [])[] | select(is_managed_ws) ] | length > 0) as $had_managed_ws |
(
  if $has_warp and $ws_on then
    [(.outbounds // [])[] | select((.tag // "") == "direct")] as $dir_obs |
    (if ($dir_obs | length) == 0 then
       [{"protocol":"freedom","tag":"direct","settings":{"finalRules":[{"action":"allow","network":"tcp","port":$ssh_port},{"action":"allow"}]}}]
     else $dir_obs end) as $eff_dir |
    .outbounds = (
      $eff_dir +
      [(.outbounds // [])[] | select((.tag // "") == "warp-out")] +
      [(.outbounds // [])[] | select((.tag // "") != "direct" and (.tag // "") != "warp-out")]
    )
  elif $has_warp and $had_managed_ws then
    .outbounds = (
      [(.outbounds // [])[] | select((.tag // "") == "warp-out")] +
      [(.outbounds // [])[] | select((.tag // "") == "direct")] +
      [(.outbounds // [])[] | select((.tag // "") != "direct" and (.tag // "") != "warp-out")]
    )
  else . end
) |
# 纯 IPv6 宿主机双向切换 --warp-split 时同步 direct.domainStrategy 与 dns.queryStrategy
(
  if $host_v6_only and $has_warp and $ws_on then
    (if $warp_has_v4 and (((.dns // {}).queryStrategy // "") == "UseIPv6") then .dns.queryStrategy = "UseIP" else . end) |
    .outbounds = [(.outbounds // [])[] |
      if ((.tag // "") == "direct") and ((((.streamSettings // {}).sockopt // {}).domainStrategy // "") == "UseIP" or (((.streamSettings // {}).sockopt // {}).domainStrategy // "") == "UseIPv4v6") then
        .streamSettings.sockopt.domainStrategy = "UseIPv6"
      else . end
    ]
  elif $host_v6_only and $has_warp and $had_managed_ws and $warp_has_v4 then
    (if ((.dns // {}).queryStrategy // "") == "UseIPv6" then .dns.queryStrategy = "UseIP" else . end) |
    .outbounds = [(.outbounds // [])[] |
      if ((.tag // "") == "direct") and ((((.streamSettings // {}).sockopt // {}).domainStrategy // "") == "UseIPv6") then
        .streamSettings.sockopt.domainStrategy = "UseIP"
      else . end
    ]
  else . end
) |
((.routing // {}).rules // []) as $orig_rules |
[ $orig_rules[] | select(is_self_ssh) ] as $self_ssh |
[ $orig_rules[] | select(is_self_ssh | not) ] as $non_ssh |
(reduce $non_ssh[] as $r (
  {items: [], geo_idx: null, ws_idx: null};
  if ($r | is_managed_geo) then
    if .geo_idx == null then .geo_idx = (.items | length) else . end
  elif ($r | is_managed_ws) then
    if .ws_idx == null then .ws_idx = (.items | length) else . end
  else
    .items += [$r]
  end
)) as $st |
(
  (if ($dom | length) > 0 then [{"type":"field","domain":$dom,"outboundTag":"blocked"}] else [] end) +
  (if ($ip | length) > 0 then [{"type":"field","ip":$ip,"outboundTag":"blocked"}] else [] end)
) as $geo_rules |
(if $has_warp and $ws_on then [{"type":"field","domain":$ws_doms,"outboundTag":"warp-out"}] else [] end) as $ws_rules |
(if $st.geo_idx != null then $st.geo_idx else 0 end) as $geo_pos |
($st.items[0:$geo_pos] + $geo_rules + $st.items[$geo_pos:]) as $with_geo |
($geo_pos + ($geo_rules | length)) as $geo_end |
(
  if ($ws_rules | length) == 0 then
    $with_geo
  elif $st.ws_idx != null then
    (if $st.geo_idx == null or $st.ws_idx >= $st.geo_idx then ($st.ws_idx + ($geo_rules | length)) else $st.ws_idx end) as $adj_ws |
    (if $adj_ws >= $geo_end then $adj_ws else $geo_end end) as $ws_pos |
    $with_geo[0:$ws_pos] + $ws_rules + $with_geo[$ws_pos:]
  else
    $with_geo + $ws_rules
  end
) as $body_rules |
($self_ssh + $body_rules) as $all |
if ($all | length) > 0 then
  .routing = {
    "domainStrategy": (if ($ip | length) > 0 then "IPIfNonMatch" else ((.routing // {}).domainStrategy // "AsIs") end),
    "rules": $all
  }
else
  del(.routing)
end'
        if jq --argjson dom "$dom_arr" --argjson ip "$ip_arr" --argjson ws_doms "$ws_doms" --argjson ws_on "$ws_on" --argjson host_v6_only "$_host_v6_only" --arg ssh_port "$ssh_port" "$jq_prog" < "$_cfg_target" > "$tmp_cfg" 2>/dev/null; then
            xray_bin="$(xmg_xray_get_bin 2>/dev/null || true)"
            if [ -n "$xray_bin" ] && [ -x "$xray_bin" ] && [ "${XMG_TEST_MODE:-0}" != "1" ]; then
                if ! XRAY_LOCATION_ASSET="$asset_dir" "$xray_bin" run -test -format json -c "$tmp_cfg" >/dev/null 2>&1; then
                    rm -f -- "$tmp_cfg"
                    xmg_state_stage_clear
                    xmg_error "外部配置 GEO 补丁未通过 Xray 校验，已取消写入"
                    return 1
                fi
            fi
            local _bak_cfg=""
            _bak_cfg="$(umask 077; mktemp "${_cfg_target}.geo.bak.XXXXXX")" || { rm -f -- "$tmp_cfg"; xmg_state_stage_clear; return 1; }
            if ! cp -p -- "$_cfg_target" "$_bak_cfg" 2>/dev/null; then
                if ! { cp -- "$_cfg_target" "$_bak_cfg" 2>/dev/null && { chmod --reference="$_cfg_target" "$_bak_cfg" 2>/dev/null || true; }; }; then
                    rm -f -- "$tmp_cfg" "$_bak_cfg"
                    xmg_state_stage_clear
                    xmg_error "备份原 Xray 配置失败，已取消写入"
                    return 1
                fi
            fi
            chmod --reference="$_cfg_target" "$tmp_cfg" 2>/dev/null || chmod 640 "$tmp_cfg" 2>/dev/null || true
            mv -f -- "$tmp_cfg" "$_cfg_target" || { rm -f -- "$tmp_cfg" "$_bak_cfg"; xmg_state_stage_clear; return 1; }
            if ! xmg_state_commit_draft; then
                if mv -f -- "$_bak_cfg" "$_cfg_target" 2>/dev/null; then
                    xmg_error "提交 GEO 状态失败，已回滚 Xray 配置: $_cfg_target"
                else
                    rm -f -- "$_bak_cfg" 2>/dev/null || true
                    xmg_error "提交 GEO 状态失败且回滚配置失败，请检查: $_cfg_target"
                fi
                xmg_state_stage_clear
                return 1
            fi
            rm -f -- "$_bak_cfg" 2>/dev/null || true
            if [ "${XMG_TEST_MODE:-0}" != "1" ] && [ "${XMG_PROXY_NO_RELOAD:-0}" != "1" ] && xmg_svc_supported; then
                xmg_xray_restart_hard || xmg_warn "GEO 规则已写入，但 Xray 重启失败，请手动执行 xmg xray restart"
            fi
            return 0
        fi
        rm -f -- "$tmp_cfg" 2>/dev/null || true
        xmg_state_stage_clear
        xmg_error "更新外部 Xray 配置 GEO 规则失败"
        return 1
    fi

    # 尚无任何入站配置：仅持久化到 state.env，后续创建节点时自动生效
    xmg_state_commit_draft || return 1
    xmg_info "GEO 策略已保存至 state.env，将在配置代理节点时自动生效"
    return 0
}

xmg_xray_geo_cmd() {
    _xmg_xray_load_state_keep_stage
    local sub="${1:-status}"
    [ "$#" -gt 0 ] && shift || true

    local asset_dir="" site_f="" ip_f=""
    asset_dir="$(xmg_xray_geo_dir)"
    site_f="${XMG_XRAY_GEOSITE_FILE:-$asset_dir/geosite.dat}"
    ip_f="${XMG_XRAY_GEOIP_FILE:-$asset_dir/geoip.dat}"

    case "$sub" in
        status)
            local g_on="" g_cn="" g_ads="" g_priv="" g_ws="" w_on="" mb=0 _ws_txt="" _ws_tags_txt=""
            g_on="$(xmg_state_get XRAY_GEO_ENABLED 1 2>/dev/null || echo 1)"
            g_cn="$(xmg_state_get XRAY_GEO_BLOCK_CN 1 2>/dev/null || echo 1)"
            g_ads="$(xmg_state_get XRAY_GEO_BLOCK_ADS 1 2>/dev/null || echo 1)"
            g_priv="$(xmg_state_get XRAY_GEO_BLOCK_PRIVATE 1 2>/dev/null || echo 1)"
            g_ws="$(xmg_state_get XRAY_GEO_WARP_SPLIT 0 2>/dev/null || echo 0)"
            w_on="$(xmg_state_get WARP_ENABLED 0 2>/dev/null || echo 0)"
            # 与 warp.sh/menu.sh/monitor.sh 对齐：warp.env 覆盖 state.env
            local _w_env="${XMG_WARP_ENV_FILE:-${XMG_WARP_DIR:-${XMG_HOME:-/opt/xmg}/warp}/warp.env}" _wk="" _wv=""
            if [ -r "$_w_env" ]; then
                while IFS='=' read -r _wk _wv || [ -n "$_wk" ]; do
                    case "$_wk" in ''|'#'*) continue ;; esac
                    _wv="${_wv%$'\r'}"; _wv="${_wv#\"}"; _wv="${_wv%\"}"; _wv="${_wv//[[:space:]]/}"
                    [ "$_wk" = "WARP_ENABLED" ] && [ -n "$_wv" ] && w_on="$_wv"
                done < "$_w_env"
            elif [ -f "${XMG_WARP_XRAY_OUTBOUND:-${XMG_WARP_DIR:-${XMG_HOME:-/opt/xmg}/warp}/xray_warp.json}" ]; then
                w_on="1"
            fi
            mb="$(_xmg_xray_effective_mem_mb 2>/dev/null || printf '0')"
            if declare -F _xmg_render_warp_split_tags >/dev/null 2>&1; then
                _ws_tags_txt="$(_xmg_render_warp_split_tags)"
                _ws_tags_txt="${_ws_tags_txt// //}"
            else
                _ws_tags_txt="openai/anthropic/google-gemini/netflix"
            fi
            _ws_txt="关 (WARP 全局出口)"
            if [ "$g_ws" = "1" ]; then
                if [ "${XMG_XRAY_GEO_DISABLE:-0}" = "1" ]; then
                    _ws_txt="开 (XMG_XRAY_GEO_DISABLE=1，当前已回退全局)"
                elif [ "$g_on" != "1" ]; then
                    _ws_txt="开 (GEO 已关闭，当前已回退全局)"
                elif ! _xmg_xray_geo_has_geosite; then
                    _ws_txt="开 (缺失 geosite.dat，当前已回退全局)"
                elif [ "$w_on" != "1" ]; then
                    _ws_txt="开 (WARP 未启用，暂未生效；预设: ${_ws_tags_txt})"
                else
                    _ws_txt="开 (AI/流媒体走 WARP，其余直连；预设: ${_ws_tags_txt})"
                fi
            fi
            echo "========== Xray 服务端 GEO 分流状态 =========="
            printf "总开关 (XRAY_GEO_ENABLED)     : %s\n" "$([ "${XMG_XRAY_GEO_DISABLE:-0}" = "1" ] && echo '已禁用 (XMG_XRAY_GEO_DISABLE=1)' || { [ "$g_on" = "1" ] && echo '已启用' || echo '已关闭'; })"
            printf "拦截回国流量 (BLOCK_CN)       : %s (geosite:cn + geoip:cn)\n" "$([ "$g_cn" = "1" ] && echo '开' || echo '关')"
            printf "拦截广告追踪 (BLOCK_ADS)      : %s (geosite:category-ads-all)\n" "$([ "$g_ads" = "1" ] && echo '开' || echo '关')"
            printf "隔离私有内网 (BLOCK_PRIVATE)  : %s (geoip:private, 保留本机自连 SSH 直连)\n" "$([ "$g_priv" = "1" ] && echo '开' || echo '关')"
            printf "WARP 分流 (WARP_SPLIT)        : %s\n" "$_ws_txt"
            printf "资产目录 (XRAY_LOCATION_ASSET): %s\n" "$asset_dir"
            printf "geosite.dat                   : %s (%s bytes)\n" "$(_xmg_xray_geo_has_geosite && echo '就绪' || echo '缺失或无效')" "$(_xmg_xray_geo_size "$site_f")"
            printf "geoip.dat                     : %s (%s bytes)\n" "$(_xmg_xray_geo_has_geoip && echo '就绪' || echo '缺失或无效')" "$(_xmg_xray_geo_size "$ip_f")"
            printf "有效内存 / GOMEMLIMIT         : %sMB / %s\n" "${mb:-0}" "$(xmg_xray_gomemlimit)"
            _xmg_xray_geo_mem_hint
            echo "=============================================="
            ;;
        on|config)
            local set_cn="" set_ads="" set_priv="" set_ws="" flag_val=""
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    --cn)
                        [ "$#" -ge 2 ] || { xmg_error "--cn 需要参数: on|off"; return 2; }
                        flag_val="$(_xmg_xray_geo_norm_flag "$2")" || { xmg_error "非法 --cn 参数: $2"; return 2; }
                        set_cn="$flag_val"; shift 2
                        ;;
                    --ads)
                        [ "$#" -ge 2 ] || { xmg_error "--ads 需要参数: on|off"; return 2; }
                        flag_val="$(_xmg_xray_geo_norm_flag "$2")" || { xmg_error "非法 --ads 参数: $2"; return 2; }
                        set_ads="$flag_val"; shift 2
                        ;;
                    --private)
                        [ "$#" -ge 2 ] || { xmg_error "--private 需要参数: on|off"; return 2; }
                        flag_val="$(_xmg_xray_geo_norm_flag "$2")" || { xmg_error "非法 --private 参数: $2"; return 2; }
                        set_priv="$flag_val"; shift 2
                        ;;
                    --warp-split)
                        [ "$#" -ge 2 ] || { xmg_error "--warp-split 需要参数: on|off"; return 2; }
                        flag_val="$(_xmg_xray_geo_norm_flag "$2")" || { xmg_error "非法 --warp-split 参数: $2"; return 2; }
                        set_ws="$flag_val"; shift 2
                        ;;
                    *) xmg_error "未知参数: $1（支持 --cn|--ads|--private|--warp-split on|off）"; return 2 ;;
                esac
            done

            local cur_on="" eff_cn="" eff_ads="" eff_priv="" eff_ws=""
            cur_on="$(xmg_state_get XRAY_GEO_ENABLED 1 2>/dev/null || echo 1)"
            [ "$sub" = "on" ] && cur_on="1"
            eff_cn="${set_cn:-$(xmg_state_get XRAY_GEO_BLOCK_CN 1 2>/dev/null || echo 1)}"
            eff_ads="${set_ads:-$(xmg_state_get XRAY_GEO_BLOCK_ADS 1 2>/dev/null || echo 1)}"
            eff_priv="${set_priv:-$(xmg_state_get XRAY_GEO_BLOCK_PRIVATE 1 2>/dev/null || echo 1)}"
            eff_ws="${set_ws:-$(xmg_state_get XRAY_GEO_WARP_SPLIT 0 2>/dev/null || echo 0)}"

            if [ "$set_ws" = "1" ] && [ "$cur_on" != "1" ]; then
                xmg_error "启用 WARP 部分分流前请先开启 GEO 总开关（xmg xray geo on）"
                return 1
            fi

            if [ "$cur_on" = "1" ]; then
                _xmg_xray_geo_mem_hint
                local need_dl=0
                if { [ "$eff_cn" = "1" ] || [ "$eff_ads" = "1" ] || [ "$eff_ws" = "1" ]; } && ! _xmg_xray_geo_has_geosite; then
                    need_dl=1
                fi
                if { [ "$eff_cn" = "1" ] || [ "$eff_priv" = "1" ]; } && ! _xmg_xray_geo_has_geoip; then
                    need_dl=1
                fi
                if [ "$need_dl" -eq 1 ]; then
                    xmg_xray_geo_update --no-reload || {
                        xmg_error "GEO 数据未就绪，已中止启用（未修改 state.env）"
                        return 1
                    }
                fi
            fi

            if [ "$set_ws" = "1" ]; then
                if [ "${XMG_TEST_MODE:-0}" != "1" ] && [ -z "${XMG_MOCK_WARP_STACK:-}" ] && [ -z "${XMG_NET_STACK:-}" ] \
                    && { [ -z "${XMG_NET_IPV4:-}" ] || [ -z "${XMG_NET_IPV6:-}" ]; }; then
                    declare -F xmg_detect_network >/dev/null 2>&1 && xmg_detect_network >/dev/null 2>&1 || true
                fi
                if [ "${XMG_MOCK_WARP_STACK:-${XMG_NET_STACK:-}}" = "ipv6_only" ] \
                    || { [ -z "${XMG_MOCK_WARP_STACK:-${XMG_NET_STACK:-}}" ] && [ "${XMG_NET_IPV4:-}" = "0" ] && [ "${XMG_NET_IPV6:-}" = "1" ]; }; then
                    xmg_warn "纯 IPv6 宿主机提醒：开启部分分流后，未命中预设标签的 IPv4-only 站点将走 direct 直连，可能无法访问"
                fi
            fi

            xmg_state_stage XRAY_GEO_ENABLED "$cur_on"
            xmg_state_stage XRAY_GEO_BLOCK_CN "$eff_cn"
            xmg_state_stage XRAY_GEO_BLOCK_ADS "$eff_ads"
            xmg_state_stage XRAY_GEO_BLOCK_PRIVATE "$eff_priv"
            xmg_state_stage XRAY_GEO_WARP_SPLIT "$eff_ws"
            _xmg_xray_geo_apply_state || return $?
            xmg_info "Xray GEO 配置已更新 (ENABLED=$cur_on CN=$eff_cn ADS=$eff_ads PRIVATE=$eff_priv WARP_SPLIT=$eff_ws)"
            ;;
        off)
            xmg_state_stage XRAY_GEO_ENABLED 0
            _xmg_xray_geo_apply_state || return $?
            xmg_info "Xray 服务端 GEO 分流已关闭（不影响 WARP 开关）"
            ;;
        update)
            xmg_xray_geo_update || return $?
            ;;
        clean)
            if [ "$(xmg_state_get XRAY_GEO_ENABLED 1 2>/dev/null || echo 1)" = "1" ]; then
                xmg_info "检测到 GEO 分流当前已启用，先安全关闭并重应用配置以防止引用缺失 .dat..."
                xmg_state_stage XRAY_GEO_ENABLED 0
                _xmg_xray_geo_apply_state || return $?
            fi
            rm -f -- "$site_f" "$ip_f" 2>/dev/null || true
            xmg_info "已清理 GEO 数据文件: $site_f, $ip_f"
            ;;
        menu)
            xmg_xray_geo_menu
            ;;
        *)
            xmg_error "未知的 xray geo 子命令: $sub（可选 status|on|off|config|update|clean|menu）"
            return 2
            ;;
    esac
}

xmg_xray_geo_menu() {
    _xmg_xray_load_state_keep_stage
    local choice=""
    while true; do
        [ "${XMG_NO_CLEAR:-0}" = "1" ] || clear 2>/dev/null || true
        echo "========== Xray 服务端 GEO 分流管理 =========="
        echo "说明: 独立于 WARP，专职回国流量拦截 / 去广告 / 内网防探测"
        echo "      (经代理 SSH 访问代理机自身已默认保留直连保护)"
        echo
        xmg_xray_geo_cmd status
        echo
        echo "1. 开启 GEO 分流 (自动下载校验 geosite.dat + geoip.dat)"
        echo "2. 关闭 GEO 分流 (零 .dat 内存开销)"
        echo "3. 切换：拦截回国流量 (BLOCK_CN)"
        echo "4. 切换：拦截广告追踪 (BLOCK_ADS)"
        echo "5. 切换：隔离私有内网 (BLOCK_PRIVATE)"
        echo "6. 切换：部分分流走 WARP (仅 WARP 启用时生效)"
        echo "7. 强制更新 geosite.dat + geoip.dat"
        echo "8. 清理 .dat 缓存 (先安全关闭 GEO)"
        echo "0. 返回"
        echo
        printf "请选择: "
        read -r choice || return 0
        case "$choice" in
            1)
                local _mb=0
                _mb="$(_xmg_xray_effective_mem_mb 2>/dev/null || printf '0')"
                if [ "${_mb:-0}" -gt 0 ] && [ "${_mb:-0}" -le 96 ]; then
                    if ! xmg_confirm "当前有效内存仅 ${_mb}MB，确认仍要开启 GEO 分流?"; then
                        xmg_pause
                        continue
                    fi
                fi
                xmg_xray_geo_cmd on || true
                xmg_pause
                ;;
            2) xmg_xray_geo_cmd off || true; xmg_pause ;;
            3)
                local _v="$(xmg_state_get XRAY_GEO_BLOCK_CN 1 2>/dev/null || echo 1)"
                xmg_xray_geo_cmd config --cn "$([ "$_v" = "1" ] && echo off || echo on)" || true
                xmg_pause
                ;;
            4)
                local _v="$(xmg_state_get XRAY_GEO_BLOCK_ADS 1 2>/dev/null || echo 1)"
                xmg_xray_geo_cmd config --ads "$([ "$_v" = "1" ] && echo off || echo on)" || true
                xmg_pause
                ;;
            5)
                local _v="$(xmg_state_get XRAY_GEO_BLOCK_PRIVATE 1 2>/dev/null || echo 1)"
                xmg_xray_geo_cmd config --private "$([ "$_v" = "1" ] && echo off || echo on)" || true
                xmg_pause
                ;;
            6)
                local _v="$(xmg_state_get XRAY_GEO_WARP_SPLIT 0 2>/dev/null || echo 0)"
                xmg_xray_geo_cmd config --warp-split "$([ "$_v" = "1" ] && echo off || echo on)" || true
                xmg_pause
                ;;
            7) xmg_xray_geo_cmd update || true; xmg_pause ;;
            8) xmg_xray_geo_cmd clean || true; xmg_pause ;;
            0|q|Q) return 0 ;;
            *) xmg_warn "无效选择"; xmg_pause ;;
        esac
    done
}

# ===== 菜单 =====

xmg_xray_menu() {
    local choice=""

    while true; do
        clear
        echo "========== Xray 管理 =========="
        echo "1. 安装/更新 Xray"
        echo "2. 卸载 Xray"
        echo "3. 启动 Xray"
        echo "4. 停止 Xray"
        echo "5. 重启 Xray"
        echo "6. 重载 Xray"
        echo "7. 查看 Xray 状态"
        echo "8. 校验 Xray 配置"
        echo "9. 查看 Xray 配置"
        echo "10. 安装诊断"
        echo "11. 移除 XMG 覆盖（恢复官方配置）"
        echo "12. GEO 分流与拦截管理（回国/广告/内网，独立于 WARP）"
        echo "0. 返回"
        echo
        echo "说明:"
        echo "  - XMG 管理 Xray 的安装与服务生命周期"
        echo "  - 代理方案配置由 proxy.sh 生成（state.sh + render.sh）"
        echo "  - 配置路径: $XMG_XRAY_CONFIG"
        echo "  - 日志目录: $XMG_XRAY_LOG_DIR"
        echo
        printf "请选择: "

        read -r choice || return 0

        case "$choice" in
            1)
                xmg_xray_install_update || true
                xmg_pause
                ;;
            2)
                xmg_xray_uninstall || true
                xmg_pause
                ;;
            3)
                xmg_xray_start || true
                xmg_pause
                ;;
            4)
                xmg_xray_stop || true
                xmg_pause
                ;;
            5)
                xmg_xray_restart || true
                xmg_pause
                ;;
            6)
                xmg_xray_reload || true
                xmg_pause
                ;;
            7)
                xmg_xray_status || true
                xmg_pause
                ;;
            8)
                xmg_xray_validate_config || true
                xmg_pause
                ;;
            9)
                xmg_xray_show_config || true
                xmg_pause
                ;;
            10)
                xmg_xray_diag || true
                xmg_pause
                ;;
            11)
                xmg_xray_restore_systemd_unit || true
                xmg_pause
                ;;
            12)
                xmg_xray_geo_menu || true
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

# ===== 依赖：内核安装能力委托给 core.sh =====
# core.sh 的 xmg_core_install 会读取 state.sh 记录的通道/锁定版本，故一并按需加载。
# 用模块自身所在目录解析同级模块，避免依赖可能被外部改写的 XMG_LIB_DIR。
_XMG_XRAY_LIBDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ! declare -F xmg_state_get >/dev/null 2>&1; then
    # shellcheck source=/dev/null
    source "$_XMG_XRAY_LIBDIR/state.sh"
fi
if ! declare -F xmg_core_install >/dev/null 2>&1; then
    # shellcheck source=/dev/null
    source "$_XMG_XRAY_LIBDIR/core.sh"
fi
unset _XMG_XRAY_LIBDIR

# ===== 直接执行支持 =====
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    xmg_xray_menu
fi
