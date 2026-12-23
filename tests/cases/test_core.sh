#!/usr/bin/env bash
# 内核管理 — 版本通道与安装参数推导
# shellcheck shell=bash

XMG_TMP="$(mktemp -d)"
trap 'rm -rf "$XMG_TMP"' EXIT
export XMG_ETC_DIR="$XMG_TMP/etc"
# 三个路径变量必须显式齐备，否则会被上一个 source 过 state.sh 的用例污染。
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_LOG_DIR="$XMG_TMP/log"

# 注意实际相对层级：本文件在 tests/cases/，lib 在 xmg/lib，故是 ../lib
source "$TESTS_DIR/../lib/state.sh"
source "$TESTS_DIR/../lib/core.sh"
# core.sh 按需在子 shell 内加载 xray.sh；本用例直接断言 xray 的机型参数函数，
# 故显式声明依赖，避免函数只在命令替换的子 shell 里可见。
source "$TESTS_DIR/../lib/xray.sh"
xmg_state_init

# ------------------------------------------------------------------
# 通道参数推导
# ------------------------------------------------------------------
xmg_state_set XRAY_CHANNEL preview
t_equals "preview 应产出 --beta" "$(xmg_core_install_args)" "--beta"

xmg_state_set XRAY_CHANNEL stable
t_equals "stable 应产出空参数" "$(xmg_core_install_args)" ""

xmg_state_set XRAY_CHANNEL pinned
xmg_state_set XRAY_PINNED_VERSION "v25.8.3"
t_equals "pinned 应产出 --version <tag>" "$(xmg_core_install_args)" "--version v25.8.3"

# pinned 但缺版本号 -> 返回 3（且不吐出半个参数）
xmg_state_set XRAY_PINNED_VERSION ""
_out="$(xmg_core_install_args 2>/dev/null)"; _rc=$?
t_equals "pinned 无版本号应返回 3" "$_rc" "3"
t_equals "pinned 无版本号不应输出参数" "$_out" ""

# 未知通道 -> 返回 2
xmg_state_set XRAY_CHANNEL bogus
xmg_core_install_args >/dev/null 2>&1
t_equals "未知通道应返回 2" "$?" "2"

# ------------------------------------------------------------------
# 通道写入 state
# ------------------------------------------------------------------
xmg_state_set XRAY_CHANNEL stable
xmg_core_channel_set preview 2>/dev/null
t_equals "通道已写为 preview" "$(xmg_state_get XRAY_CHANNEL)" "preview"
t_equals "切到 preview 后清空锁定版本" "$(xmg_state_get XRAY_PINNED_VERSION)" ""

xmg_core_channel_set pinned v25.8.3 2>/dev/null
t_equals "通道已写为 pinned" "$(xmg_state_get XRAY_CHANNEL)" "pinned"
t_equals "锁定版本已记录" "$(xmg_state_get XRAY_PINNED_VERSION)" "v25.8.3"

# pinned 缺版本号应被拒且不写 state
xmg_core_channel_set pinned "" 2>/dev/null
t_equals "pinned 无版本号应返回 2" "$?" "2"
t_equals "pinned 无版本号不污染 state" "$(xmg_state_get XRAY_CHANNEL)" "pinned"

# 非法通道应被拒且不污染 state
xmg_core_channel_set bogus 2>/dev/null
t_equals "非法通道应返回 2" "$?" "2"
t_equals "非法通道不污染 state" "$(xmg_state_get XRAY_CHANNEL)" "pinned"

# ------------------------------------------------------------------
# 未安装内核时 version 应返回非 0（并给出提示）
# ------------------------------------------------------------------
XMG_XRAY_BIN_OVERRIDE=""
XMG_XRAY_BIN="$XMG_TMP/no-such-xray"
xmg_core_version >/dev/null 2>&1
_rc=$?
t_equals "未安装内核时 version 返回非 0" \
    "$([ "$_rc" -ne 0 ] && printf nonzero || printf zero)" "nonzero"

# ------------------------------------------------------------------
# Drop-in Go 运行时参数：按机型（有效内存 + 有效核数）动态生成
# 有效内存 = min(总内存, 可用内存 × 1.25)，所以必须同时注入 meminfo，
# 否则会按「可用内存探测失败 → 退回总内存」的保守分支算成 48MiB。
# ------------------------------------------------------------------
printf 'MemTotal: 220160 kB\nMemAvailable: 153600 kB\n' > "$XMG_TMP/mi_dropin"
_dropin="$(MOCK_MEM_TOTAL_KB=220160 MOCK_CPU_CORES=1 XMG_MEMINFO_FILE="$XMG_TMP/mi_dropin" XMG_CGROUP_ROOT="$XMG_TMP/no_cg" XMG_PROC_CGROUP_FILE="$XMG_TMP/no_proc_cg" XMG_CGROUP_MEMORY_MAX="$XMG_TMP/no_cg_max" XMG_CGROUP_MEMORY_LIMIT="$XMG_TMP/no_cg_limit" xmg_xray_generate_dropin_content "/custom/xray/config.json" 2>/dev/null || true)"
t_contains "215MB 机型 drop-in 注入 GOMEMLIMIT=40MiB" "$_dropin" 'Environment="GOMEMLIMIT=40MiB"'
t_contains "215MB 机型 drop-in 注入 GOGC=60" "$_dropin" 'Environment="GOGC=60"'
t_contains "drop-in 注入 GODEBUG=madvdontneed=1" "$_dropin" 'Environment="GODEBUG=madvdontneed=1"'
t_contains "215MB 机型 drop-in 注入 GOMAXPROCS=1" "$_dropin" 'Environment="GOMAXPROCS=1"'
t_contains "drop-in 指向指定配置文件" "$_dropin" "ExecStart=/usr/local/bin/xray run -config /custom/xray/config.json"

t_equals "215MB/8核机型并发度收敛为 1" "$(MOCK_MEM_TOTAL_KB=220160 MOCK_CPU_CORES=8 xmg_xray_gomaxprocs)" "1"
t_equals "4GB/4核机型并发度为 4" "$(MOCK_MEM_TOTAL_KB=4194304 MOCK_CPU_CORES=4 xmg_xray_gomaxprocs)" "4"
t_equals "4GB/16核机型并发度上限 4" "$(MOCK_MEM_TOTAL_KB=4194304 MOCK_CPU_CORES=16 xmg_xray_gomaxprocs)" "4"

# ------------------------------------------------------------------
# 215MB 极低内存机器 (extreme_low) 内存体检放行策略
# ------------------------------------------------------------------
printf 'MemTotal: 220160 kB\nMemAvailable: 81920 kB\n' > "$XMG_TMP/mi_215m"
_out="$(MOCK_MEM_TOTAL_KB=220160 MOCK_CPU_CORES=1 XMG_MEMINFO_FILE="$XMG_TMP/mi_215m" XMG_CGROUP_ROOT="$XMG_TMP/no_cg" XMG_PROC_CGROUP_FILE="$XMG_TMP/no_proc_cg" XMG_CGROUP_MEMORY_MAX="$XMG_TMP/no_cg_max" XMG_CGROUP_MEMORY_LIMIT="$XMG_TMP/no_cg_limit" xmg_core_memcheck 2>&1)"
_rc=$?
t_equals "215MB 机器内存体检应放行 (返回 0)" "$_rc" "0"
t_contains "215MB 机器提示极低内存模式" "$_out" "极低内存模式"
t_contains "215MB 机器提示按可用内存计算的 40MiB 内存抑制" "$_out" "40MiB"
t_not_contains "215MB 机器不强推 swap" "$_out" "建议先配置 swap"

# 对比：大内存机器但可用内存不足时仍应告警返回 1 并建议 swap
printf 'MemTotal: 1048576 kB\nMemAvailable: 81920 kB\n' > "$XMG_TMP/mi_high_low_avail"
_out="$(MOCK_MEM_TOTAL_KB=1048576 MOCK_CPU_CORES=2 XMG_MEMINFO_FILE="$XMG_TMP/mi_high_low_avail" XMG_CGROUP_ROOT="$XMG_TMP/no_cg" XMG_PROC_CGROUP_FILE="$XMG_TMP/no_proc_cg" XMG_CGROUP_MEMORY_MAX="$XMG_TMP/no_cg_max" XMG_CGROUP_MEMORY_LIMIT="$XMG_TMP/no_cg_limit" xmg_core_memcheck 2>&1)"
_rc=$?
t_equals "大内存机器可用内存不足时仍返回 1" "$_rc" "1"
t_contains "大内存机器提示建议配置 swap" "$_out" "建议先配置 swap"

# ------------------------------------------------------------------
# 极低内存与 tmpfs 容量不足时解压临时目录推导为物理目录
# ------------------------------------------------------------------
export XMG_HOME="$XMG_TMP/home"
_td="$(MOCK_MEM_TOTAL_KB=220160 xmg_core_resolve_tmpdir 2>/dev/null || true)"
t_equals "215MB 极小内存应推导物理临时目录" "$_td" "$XMG_HOME/tmp"

_td="$(MOCK_TMP_FS=tmpfs MOCK_TMP_AVAIL_KB=51200 MOCK_MEM_TOTAL_KB=1048576 xmg_core_resolve_tmpdir 2>/dev/null || true)"
t_equals "tmpfs 空间紧张时应推导物理临时目录" "$_td" "$XMG_HOME/tmp"

_td="$(MOCK_TMP_FS=tmpfs MOCK_TMP_AVAIL_KB=524288 MOCK_MEM_TOTAL_KB=2097152 xmg_core_resolve_tmpdir 2>/dev/null || true)"
t_equals "正常大内存且 tmpfs 充裕应使用默认 /tmp" "$_td" "/tmp"

# ------------------------------------------------------------------
# drop-in 文件写入、机型变更刷新与移除端到端验证
# ------------------------------------------------------------------
export XMG_SYSTEMD_DIR="$XMG_TMP/systemd"
mkdir -p "$XMG_SYSTEMD_DIR"
touch "$XMG_SYSTEMD_DIR/xray.service"
export XMG_XRAY_CONFIG="$XMG_TMP/home/xray/config.json"
export MOCK_MEM_TOTAL_KB=220160 MOCK_CPU_CORES=1
export XMG_MEMINFO_FILE="$XMG_TMP/mi_dropin"
export XMG_CGROUP_ROOT="$XMG_TMP/no_cg"
export XMG_PROC_CGROUP_FILE="$XMG_TMP/no_proc_cg"
export XMG_CGROUP_MEMORY_MAX="$XMG_TMP/no_cg_max"
export XMG_CGROUP_MEMORY_LIMIT="$XMG_TMP/no_cg_limit"

xmg_core_patch_systemd_unit >/dev/null 2>&1
_conf_file="$XMG_SYSTEMD_DIR/xray.service.d/20-xmg.conf"
t_assert "drop-in 覆盖文件已创建" "[ -f '$_conf_file' ]"
_conf_content="$(cat "$_conf_file" 2>/dev/null || true)"
t_contains "落地文件含 215MB 机型 GOMEMLIMIT=40MiB" "$_conf_content" 'Environment="GOMEMLIMIT=40MiB"'
t_contains "落地文件含 GODEBUG=madvdontneed=1" "$_conf_content" 'Environment="GODEBUG=madvdontneed=1"'
t_contains "落地文件含 GOMAXPROCS=1" "$_conf_content" 'Environment="GOMAXPROCS=1"'
t_contains "落地文件含 ExecStart" "$_conf_content" "ExecStart=/usr/local/bin/xray run -config $XMG_XRAY_CONFIG"

# 机型变更后重跑 patch 必须刷新参数，而不是「存在即跳过」
MOCK_MEM_TOTAL_KB=65536 MOCK_CPU_CORES=8 xmg_core_patch_systemd_unit >/dev/null 2>&1
_conf_content="$(cat "$_conf_file" 2>/dev/null || true)"
t_contains "降配到 64MB 后 drop-in 自动刷新 GOMEMLIMIT" "$_conf_content" 'Environment="GOMEMLIMIT=32MiB"'
t_contains "64MB 机型并发度收敛为 1" "$_conf_content" 'Environment="GOMAXPROCS=1"'

# 移除覆盖
xmg_xray_restore_systemd_unit >/dev/null 2>&1
t_assert "drop-in 覆盖文件已移除" "[ ! -f '$_conf_file' ]"

# 注意：不 unset XMG_TMP —— 文件头的 EXIT trap 会在退出时引用它，
# 在 run.sh 的 set -u 下 unset 会让 trap 报 unbound variable。
unset _rc _out _dropin _td _conf_file _conf_content XMG_SYSTEMD_DIR MOCK_MEM_TOTAL_KB MOCK_CPU_CORES
unset XMG_CGROUP_ROOT XMG_PROC_CGROUP_FILE XMG_CGROUP_MEMORY_MAX XMG_CGROUP_MEMORY_LIMIT
# 复位到默认路径：本文件后面会把它指向临时 meminfo，不能泄漏给同 shell 的后续用例
export XMG_MEMINFO_FILE="/proc/meminfo"

# --- 审查回归：安全临时目录、官方源唯一性与 SHA256 摘要 ---
_core_tmp_base="$XMG_TMP/core-work"
mkdir -p "$_core_tmp_base"
_core_private_dir="$(xmg_core_make_workdir "$_core_tmp_base" 2>/dev/null)"
_core_tmp_rc=$?
t_equals "核心暂存目录创建成功" "$_core_tmp_rc" "0"
t_assert "核心暂存目录位于专用父目录下" "[[ '$_core_private_dir' == '$_core_tmp_base'/xmg-core.* ]]"
_core_perm_probe="$_core_tmp_base/permission-probe"
mkdir -p "$_core_perm_probe"
chmod 700 "$_core_perm_probe"
if [ "$(stat -c '%a' "$_core_perm_probe" 2>/dev/null)" = 700 ]; then
    t_equals "核心暂存目录权限为 700" "$(stat -c '%a' "$_core_private_dir" 2>/dev/null)" "700"
else
    t_assert "不支持 POSIX 权限的文件系统仍使用独占暂存目录" test -d "$_core_private_dir"
fi
unset _core_perm_probe

_core_parent_survives="$(_core_core_mktemp_fail() { mktemp() { return 1; }; xmg_core_make_workdir "$1" 2>/dev/null; }; _core_core_mktemp_fail "$_core_tmp_base")"
_core_fail_rc=$?
t_assert "mktemp 失败不得回退或输出父目录" "[ $_core_fail_rc -ne 0 ] && [ -z '$_core_parent_survives' ] && [ -d '$_core_tmp_base' ]"

printf 'official archive fixture\n' > "$_core_tmp_base/archive.zip"
_core_hash="$(sha256sum "$_core_tmp_base/archive.zip" | awk '{print $1}')"
printf 'SHA2-256= %s\nSHA2-512= %064d\n' "$_core_hash" 0 > "$_core_tmp_base/archive.zip.dgst"
xmg_core_verify_sha256 "$_core_tmp_base/archive.zip" "$_core_tmp_base/archive.zip.dgst" >/dev/null 2>&1
_core_digest_rc=$?
t_equals "官方 SHA2-256 摘要正确时通过" "$_core_digest_rc" "0"
printf 'SHA2-256= %064d\n' 0 > "$_core_tmp_base/archive.zip.dgst"
xmg_core_verify_sha256 "$_core_tmp_base/archive.zip" "$_core_tmp_base/archive.zip.dgst" >/dev/null 2>&1
_core_digest_rc=$?
t_assert "摘要不匹配时拒绝安装" "[ $_core_digest_rc -ne 0 ]"

_core_url_log="$_core_tmp_base/download-urls"
: > "$_core_url_log"
curl() {
    local arg=""
    for arg in "$@"; do case "$arg" in https://*) printf '%s\n' "$arg" >> "$_core_url_log" ;; esac; done
    return 22
}
_xmg_core_download 'https://github.com/XTLS/Xray-core/releases/download/v1.2.3/Xray-linux-64.zip' "$_core_tmp_base/download.zip" >/dev/null 2>&1
_core_download_rc=$?
unset -f curl
t_assert "核心官方源下载失败返回非零" test "$_core_download_rc" -ne 0
t_equals "官方下载失败时不尝试其他镜像" "$(cat "$_core_url_log")" "https://github.com/XTLS/Xray-core/releases/download/v1.2.3/Xray-linux-64.zip"
_core_source="$(cat "$TESTS_DIR/../lib/core.sh")"
t_not_contains "core.sh 不包含第三方镜像域名" "$_core_source" "ghfast.top"
t_not_contains "core.sh 不包含备用镜像域名" "$_core_source" "ghproxy"
rm -rf -- "$_core_private_dir" "$_core_tmp_base"
unset _core_tmp_base _core_private_dir _core_tmp_rc _core_parent_survives _core_fail_rc _core_hash _core_digest_rc _core_url_log _core_download_rc _core_source

# 同一摘要重复/冲突、哈希工具失败、非法版本必须 fail closed。
_core_reg_dir="$XMG_TMP/core-regression"
mkdir -p "$_core_reg_dir"
printf 'archive bytes\n' > "$_core_reg_dir/xray.zip"
_core_reg_hash="$(sha256sum "$_core_reg_dir/xray.zip")"
_core_reg_hash="${_core_reg_hash%% *}"
printf 'SHA2-256(Xray-linux-64.zip)= %s\n' "$_core_reg_hash" > "$_core_reg_dir/xray.zip.dgst"
_core_reg_rc=0
xmg_core_verify_sha256 "$_core_reg_dir/xray.zip" "$_core_reg_dir/xray.zip.dgst" 'Xray-linux-64.zip' || _core_reg_rc=$?
t_equals "接受官方 OpenSSL 带资产名的 SHA2-256 格式" "$_core_reg_rc" "0"
printf 'SHA2-256= %s\nSHA2-256= %064d\n' "$_core_reg_hash" 0 > "$_core_reg_dir/xray.zip.dgst"
_core_reg_rc=0
xmg_core_verify_sha256 "$_core_reg_dir/xray.zip" "$_core_reg_dir/xray.zip.dgst" >/dev/null 2>&1 || _core_reg_rc=$?
t_assert "拒绝存在多个 SHA256 声明的歧义摘要" "[ $_core_reg_rc -ne 0 ]"
printf 'SHA2-256= %s\n' "$_core_reg_hash" > "$_core_reg_dir/xray.zip.dgst"
_core_reg_rc=0
( sha256sum() { printf '%s  %s\n' "$_core_reg_hash" "$1"; return 71; }; xmg_core_verify_sha256 "$_core_reg_dir/xray.zip" "$_core_reg_dir/xray.zip.dgst" ) >/dev/null 2>&1 || _core_reg_rc=$?
t_assert "哈希工具输出正确摘要但执行失败时仍拒绝" "[ $_core_reg_rc -ne 0 ]"
xmg_state_set XRAY_CHANNEL stable
_core_reg_rc=0
xmg_core_channel_set pinned 'v1.2.3/../../bad' >/dev/null 2>&1 || _core_reg_rc=$?
t_assert "非法 pinned tag 在写入状态前拒绝" "[ $_core_reg_rc -ne 0 ] && [ \"$(xmg_state_get XRAY_CHANNEL)\" = stable ]"
_core_reg_rc=0
( xmg_state_get() { printf '%s' 'v1.2.3/../../bad'; }; xmg_core_resolve_tag pinned ) >/dev/null 2>&1 || _core_reg_rc=$?
t_assert "native 路径同样拒绝非法 pinned tag" "[ $_core_reg_rc -ne 0 ]"
_core_reg_rc=0
( _xmg_core_download 'https://third-party.invalid/xray.zip' "$_core_reg_dir/untrusted.zip" ) >/dev/null 2>&1 || _core_reg_rc=$?
t_assert "内核下载函数拒绝非官方 URL" "[ $_core_reg_rc -ne 0 ]"
# 最小文件桩：完整走已校验资产安装与失败回滚，不写 /usr/local。
_core_native_out="$(
    export XMG_CORE_BIN_TARGET="$_core_reg_dir/live/xray" XMG_CORE_GEODATA=0
    mkdir -p "$(dirname "$XMG_CORE_BIN_TARGET")"
    printf '#!/bin/sh\necho old-kernel\n' > "$XMG_CORE_BIN_TARGET"
    chmod 0755 "$XMG_CORE_BIN_TARGET"
    xmg_core_arch_slug() { printf 64; }
    xmg_core_resolve_tag() { printf v1.2.3; }
    xmg_core_resolve_tmpdir() { printf '%s\n' "$_core_reg_dir"; }
    _xmg_core_download() { printf fixture > "$2"; }
    xmg_core_verify_sha256() { return 0; }
    _xmg_core_unzip() { printf '#!/bin/sh\necho new-kernel\n' > "$2/xray"; }
    xmg_core_install_native pinned >/dev/null 2>&1
    printf 'FIRST=%s\n' "$?"
    "$XMG_CORE_BIN_TARGET" version
    _xmg_core_unzip() { printf '#!/bin/sh\nexit 73\n' > "$2/xray"; }
    _native_fail=0
    xmg_core_install_native pinned >/dev/null 2>&1 || _native_fail=$?
    printf 'BAD=%s\n' "$_native_fail"
    "$XMG_CORE_BIN_TARGET" version
)"
t_contains "已校验 native 资产可替换临时目标" "$_core_native_out" 'FIRST=0'
t_contains "native 安装实际运行候选内核" "$_core_native_out" 'new-kernel'
t_not_contains "不能运行的候选不得报告安装成功" "$_core_native_out" 'BAD=0'
t_equals "坏内核不会覆盖已安装内核" "$(printf '%s\n' "$_core_native_out" | tail -n 1)" 'new-kernel'
# 外层安装事务失败时，二进制与 geodata 必须一并恢复；完全使用临时路径。
_core_geo_out="$(
    _groot="$_core_reg_dir/geodata-rollback"
    mkdir -p "$_groot/tmp" "$_groot/live" "$_groot/share/xray"
    export XMG_CORE_BIN_TARGET="$_groot/live/xray" XMG_CORE_GEODATA_DIR="$_groot/share/xray" XMG_CORE_GEODATA=1 XMG_XRAY_CONFIG="$_groot/no-config.json"
    printf 'old-kernel\n' > "$XMG_CORE_BIN_TARGET"
    printf 'old-geoip\n' > "$XMG_CORE_GEODATA_DIR/geoip.dat"
    xmg_require_root() { return 0; }
    xmg_core_memcheck() { return 0; }
    xmg_core_resolve_tmpdir() { printf '%s\n' "$_groot/tmp"; }
    xmg_state_load() { return 0; }
    xmg_state_get() { case "${1:-}" in XRAY_CHANNEL) printf stable ;; PROXY_VLESS_ENABLED) printf 0 ;; *) printf '%s' "${2:-}" ;; esac; }
    xmg_core_install_native() {
        printf 'new-kernel\n' > "$XMG_CORE_BIN_TARGET"
        printf 'new-geoip\n' > "$XMG_CORE_GEODATA_DIR/geoip.dat"
        printf 'new-geosite\n' > "$XMG_CORE_GEODATA_DIR/geosite.dat"
        return 73
    }
    xmg_core_patch_systemd_unit() { return 0; }
    xmg_svc_reload_manager() { return 0; }
    xmg_svc_supported() { return 1; }
    _install_rc=0
    xmg_core_install >/dev/null 2>&1 || _install_rc=$?
    printf 'RC=%s\nBIN=%s\nGEOIP=%s\n' "$_install_rc" "$(cat "$XMG_CORE_BIN_TARGET")" "$(cat "$XMG_CORE_GEODATA_DIR/geoip.dat")"
    if [ -e "$XMG_CORE_GEODATA_DIR/geosite.dat" ]; then printf 'GEOSITE=PRESENT\n'; else printf 'GEOSITE=ABSENT\n'; fi
)"
t_contains "native 安装失败返回错误" "$_core_geo_out" 'RC=4'
t_contains "native 安装失败回滚旧二进制" "$_core_geo_out" 'BIN=old-kernel'
t_contains "native 安装失败回滚旧 geoip" "$_core_geo_out" 'GEOIP=old-geoip'
t_contains "回滚移除首次新增 geosite 文件" "$_core_geo_out" 'GEOSITE=ABSENT'
unset _core_geo_out

_core_args_gate_rc=0
_core_args_gate_out="$(
    _groot="$_core_reg_dir/args-gate"
    mkdir -p "$_groot/tmp" "$_groot/live"
    export XMG_CORE_BIN_TARGET="$_groot/live/xray" XMG_CORE_GEODATA=0 XMG_XRAY_CONFIG="$_groot/no-config.json"
    xmg_require_root() { return 0; }
    xmg_core_memcheck() { return 0; }
    xmg_core_resolve_tmpdir() { printf '%s\n' "$_groot/tmp"; }
    xmg_state_load() { return 0; }
    xmg_state_get() { case "${1:-}" in XRAY_CHANNEL) printf pinned ;; XRAY_PINNED_VERSION) printf '' ;; *) printf '%s' "${2:-}" ;; esac; }
    xmg_core_install_native() { printf 'NATIVE_CALLED\n'; return 0; }
    xmg_core_install
)" || _core_args_gate_rc=$?
t_equals "pinned 缺版本号时 xmg_core_install 拦截返回 4" "$_core_args_gate_rc" "4"
t_not_contains "pinned 缺版本号时不调用 xmg_core_install_native" "$_core_args_gate_out" "NATIVE_CALLED"
unset _core_args_gate_rc _core_args_gate_out
unset _core_reg_dir _core_reg_hash _core_reg_rc _core_native_out

# ------------------------------------------------------------------
# _xmg_core_unzip：兼容 Alpine/musl BusyBox unzip 参数解析顺序
# ------------------------------------------------------------------
_uz_dir="$XMG_TMP/unzip-test"
mkdir -p "$_uz_dir/bin" "$_uz_dir/src"
printf 'zip-placeholder\n' > "$_uz_dir/src/xray.zip"

_uz_rc=0
_xmg_core_unzip "" "$_uz_dir/empty-zip" >/dev/null 2>&1 || _uz_rc=$?
t_assert "_xmg_core_unzip 拒绝空压缩包路径" "[ $_uz_rc -ne 0 ]"
_uz_rc=0
_xmg_core_unzip "$_uz_dir/src/xray.zip" "" >/dev/null 2>&1 || _uz_rc=$?
t_assert "_xmg_core_unzip 拒绝空目标目录" "[ $_uz_rc -ne 0 ]"

# 缺失压缩包必须直接返回非零，不得触发 apk 安装 unzip
_uz_missing_out="$(
    xmg_pkg_mgr() { printf 'apk'; }
    xmg_pkg_install() { printf 'APK_CALLED\n'; return 0; }
    _xmg_core_unzip "$_uz_dir/src/does-not-exist.zip" "$_uz_dir/out-missing" >/dev/null 2>&1
    printf 'RC=%s\n' "$?"
)"
t_not_contains "缺失压缩包不得返回 0" "$_uz_missing_out" "RC=0"
t_not_contains "缺失压缩包不得触发 apk add unzip" "$_uz_missing_out" "APK_CALLED"

# 模拟 Alpine/musl BusyBox unzip：遇到 -- 或首个非选项即停止 getopt，
# 其后的 -d <dir> 会被当作待解压成员过滤词而静默跳过全部文件并返回 0。
_uz_log="$_uz_dir/unzip.args"
_uz_mock_out="$(
    : > "$_uz_log"
    unzip() {
        local base_dir="" src_fn="" extra=0
        printf 'UNZIP:%s\n' "$*" >> "$_uz_log"
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -o|-q) shift ;;
                -d) base_dir="${2:-}"; shift 2 ;;
                --) shift; break ;;
                -*) return 2 ;;
                *) break ;;
            esac
        done
        if [ "$#" -ge 1 ]; then
            src_fn="$1"; shift
            extra="$#"
        fi
        [ -n "$src_fn" ] || return 1
        # 模仿 musl BusyBox：若仍有位置参数（如误置的 -d <dir>），过滤无匹配并静默返回 0
        if [ "$extra" -gt 0 ]; then
            return 0
        fi
        [ -n "$base_dir" ] || base_dir="."
        printf 'extracted:%s\n' "$src_fn" > "$base_dir/xray"
    }
    _xmg_core_unzip "$_uz_dir/src/xray.zip" "$_uz_dir/out-main" "xray"
    printf 'RC=%s\n' "$?"
    [ -f "$_uz_dir/out-main/xray" ] && printf 'FILE=%s\n' "$(cat "$_uz_dir/out-main/xray")"
    mkdir -p "$_uz_dir/dash-cwd"
    printf 'zip-placeholder\n' > "$_uz_dir/dash-cwd/-dash.zip"
    (
        cd "$_uz_dir/dash-cwd" || exit 1
        _xmg_core_unzip "-dash.zip" "-out-dash" "xray"
        printf 'DASH_RC=%s\n' "$?"
        [ -f "./-out-dash/xray" ] && printf 'DASH_FILE=%s\n' "$(cat "./-out-dash/xray")"
    )
)"
t_contains "musl BusyBox 风格 unzip 正常返回 0" "$_uz_mock_out" "RC=0"
t_contains "musl BusyBox 风格 unzip 实际解压出 xray" "$_uz_mock_out" "FILE=extracted:$_uz_dir/src/xray.zip"
t_contains "连字符开头压缩包被加 ./ 前缀且成功解压" "$_uz_mock_out" "DASH_FILE=extracted:./-dash.zip"
t_not_contains "_xmg_core_unzip 参数中不包含 -- 截断符" "$(cat "$_uz_log")" " -- "

# 验证静默返回 0 但未产出目标文件时，仍会回退到 busybox / apk 安装 unzip
_uz_silent_out="$(
    _uz_silent_apk=0
    unzip() {
        if [ "$_uz_silent_apk" -eq 1 ]; then
            local base_dir=""
            while [ "$#" -gt 0 ]; do
                case "$1" in
                    -o|-q) shift ;;
                    -d) base_dir="${2:-}"; shift 2 ;;
                    *) shift ;;
                esac
            done
            printf 'real-unzip-ok\n' > "$base_dir/xray"
        fi
        return 0
    }
    busybox() { return 0; }
    xmg_pkg_mgr() { printf 'apk'; }
    xmg_pkg_install() { [ "${1:-}" = "unzip" ] || return 1; _uz_silent_apk=1; return 0; }
    _xmg_core_unzip "$_uz_dir/src/xray.zip" "$_uz_dir/out-silent" "xray" >/dev/null 2>&1
    printf 'SILENT_RC=%s\n' "$?"
    [ -f "$_uz_dir/out-silent/xray" ] && printf 'SILENT_FILE=%s\n' "$(cat "$_uz_dir/out-silent/xray")"
)"
t_contains "unzip 与 busybox 静默返回 0 未解压时回退 apk 并成功" "$_uz_silent_out" "SILENT_FILE=real-unzip-ok"

# 验证无 unzip 命令时 busybox 回退以及 apk 安装后的重试同样使用正确参数顺序
_uz_fallback_out="$(
    : > "$_uz_log"
    _uz_apk_done=0
    unzip() { return 127; }
    busybox() {
        [ "${1:-}" = "unzip" ] || return 1
        shift
        printf 'BB:%s\n' "$*" >> "$_uz_log"
        local base_dir="" src_fn="" extra=0
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -o|-q) shift ;;
                -d) base_dir="${2:-}"; shift 2 ;;
                --) shift; break ;;
                -*) return 2 ;;
                *) break ;;
            esac
        done
        [ "$#" -ge 1 ] && { src_fn="$1"; shift; extra="$#"; }
        [ -n "$src_fn" ] && [ "$extra" -eq 0 ] && [ -n "$base_dir" ] || return 0
        printf 'bb-ok\n' > "$base_dir/xray"
    }
    _xmg_core_unzip "$_uz_dir/src/xray.zip" "$_uz_dir/out-bb"
    printf 'BB_RC=%s\n' "$?"
    [ -f "$_uz_dir/out-bb/xray" ] && printf 'BB_FILE=%s\n' "$(cat "$_uz_dir/out-bb/xray")"

    busybox() { return 1; }
    xmg_pkg_mgr() { printf 'apk'; }
    xmg_pkg_install() {
        [ "${1:-}" = "unzip" ] || return 1
        _uz_apk_done=1
        return 0
    }
    unzip() {
        [ "$_uz_apk_done" -eq 1 ] || return 127
        printf 'APK:%s\n' "$*" >> "$_uz_log"
        local base_dir="" src_fn="" extra=0
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -o|-q) shift ;;
                -d) base_dir="${2:-}"; shift 2 ;;
                --) shift; break ;;
                -*) return 2 ;;
                *) break ;;
            esac
        done
        [ "$#" -ge 1 ] && { src_fn="$1"; shift; extra="$#"; }
        [ -n "$src_fn" ] && [ "$extra" -eq 0 ] && [ -n "$base_dir" ] || return 0
        printf 'apk-ok\n' > "$base_dir/xray"
    }
    _xmg_core_unzip "$_uz_dir/src/xray.zip" "$_uz_dir/out-apk" >/dev/null 2>&1
    printf 'APK_RC=%s\n' "$?"
    [ -f "$_uz_dir/out-apk/xray" ] && printf 'APK_FILE=%s\n' "$(cat "$_uz_dir/out-apk/xray")"
)"
t_contains "busybox unzip 回退实际解压出 xray" "$_uz_fallback_out" "BB_FILE=bb-ok"
t_contains "apk 安装 unzip 后重试实际解压出 xray" "$_uz_fallback_out" "APK_FILE=apk-ok"
t_not_contains "busybox/apk 回退参数均不包含 -- 截断符" "$(cat "$_uz_log")" " -- "

# 端到端真实 unzip 测试（含带空格路径、连字符开头路径与 expect 成员校验）
_uz_py="$(command -v python3 2>/dev/null || command -v python 2>/dev/null || true)"
if command -v unzip >/dev/null 2>&1 && [ -n "$_uz_py" ]; then
    _uz_real_zip="$_uz_dir/real archive.zip"
    _uz_real_dest="$_uz_dir/real dest"
    printf 'real-xray-payload\n' > "$_uz_dir/src/xray"
    if "$_uz_py" -c 'import sys, zipfile; z=zipfile.ZipFile(sys.argv[1],"w"); z.write(sys.argv[2],"xray"); z.close()' "$_uz_real_zip" "$_uz_dir/src/xray" 2>/dev/null; then
        _uz_rc=0
        _xmg_core_unzip "$_uz_real_zip" "$_uz_real_dest" "xray" >/dev/null 2>&1 || _uz_rc=$?
        t_equals "真实 unzip 解压含空格路径返回 0" "$_uz_rc" "0"
        t_equals "真实 unzip 正确解压出 xray 内容" "$(cat "$_uz_real_dest/xray" 2>/dev/null || true)" "real-xray-payload"

        _uz_dash_cwd="$_uz_dir/real-dash-cwd"
        mkdir -p "$_uz_dash_cwd"
        cp "$_uz_real_zip" "$_uz_dash_cwd/-real archive.zip"
        _uz_rc=0
        ( cd "$_uz_dash_cwd" && _xmg_core_unzip "-real archive.zip" "-real dest" "xray" >/dev/null 2>&1 ) || _uz_rc=$?
        t_equals "真实 unzip 解压连字符开头压缩包与目标目录返回 0" "$_uz_rc" "0"
        t_equals "真实 unzip 连字符开头目标目录产出 xray" "$(cat "$_uz_dash_cwd/-real dest/xray" 2>/dev/null || true)" "real-xray-payload"

        _uz_rc=0
        _xmg_core_unzip "$_uz_real_zip" "$_uz_dir/expect-miss" "nonexistent-member" >/dev/null 2>&1 || _uz_rc=$?
        t_assert "真实 unzip 缺少预期成员时返回非零" "[ $_uz_rc -ne 0 ]"
        unset _uz_dash_cwd
    fi
    unset _uz_real_zip _uz_real_dest
fi
unset _uz_py _uz_dir _uz_rc _uz_log _uz_mock_out _uz_missing_out _uz_silent_out _uz_fallback_out
