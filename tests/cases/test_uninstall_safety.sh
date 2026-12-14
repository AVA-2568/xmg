#!/usr/bin/env bash
# shellcheck shell=bash
# 卸载安全保护与危险路径拦截测试

_TUS_SAVED_HOME="${XMG_HOME-}"
_TUS_SAVED_BIN="${XMG_BIN-}"
_TUS_SAVED_LINK="${XMG_LINK-}"
_TUS_SAVED_LIB="${XMG_LIB_DIR-}"
_TUS_SAVED_SYS_DIR="${XMG_SYSTEMD_DIR-}"

_TUS_TMP="$(mktemp -d)"
_TUS_ROOT="$_TUS_TMP/root"
mkdir -p "$_TUS_ROOT"

# 注意相对路径：tests/cases/ -> lib
SRC="$TESTS_DIR/../lib"

# 1. 模块自声明标签检查
_un_content="$(cat "$SRC/uninstall.sh")"
t_contains "uninstall.sh 包含标准自声明标签" "$_un_content" "# XMG_MENU_LABEL: 系统卸载清理"
t_not_contains "uninstall.sh 坚决禁止 rm -f 系统原生 xray.service" "$_un_content" 'rm -f "$xray_unit"'

# 加载 common.sh 与 uninstall.sh
# shellcheck source=/dev/null
source "$SRC/common.sh"
# shellcheck source=/dev/null
source "$SRC/uninstall.sh"

# 此用例只验证文件归属与预检，禁止接触宿主服务、进程与系统配置。
xmg_uninstall_stop_services() { return 0; }
xmg_uninstall_cleanup_openrc_artifacts() { return 0; }
xmg_uninstall_cleanup_iptables() { return 0; }
xmg_uninstall_cleanup_tune_artifacts() { return 0; }
systemctl() { return 0; }
xmg_require_root() { return 0; }

# 2. 危险路径拦截验证
# 验证空路径、根路径、过短路径(<=3)以及系统关键目录必须被拦截报错，绝不执行删除
for bad_path in "" "/" "//" "///" "/a" "/usr" "/etc" "/root" "/home" "/var" "/bin" "/boot" "/lib"; do
    _bad_rc=0
    xmg_uninstall_check_safe_home "$bad_path" >/dev/null 2>&1 || _bad_rc=$?
    t_assert "危险路径 '$bad_path' 应被安全拦截 (返回非0)" "[ $_bad_rc -ne 0 ]"
done

# 3. 卸载安全保护端到端测试：系统原生 unit 绝对不可被删除，仅清理自治资源
MOCK_LIB_SYS="$_TUS_ROOT/lib/systemd/system"
MOCK_USR_LIB_SYS="$_TUS_ROOT/usr/lib/systemd/system"
MOCK_ETC_SYS="$_TUS_ROOT/etc/systemd/system"

mkdir -p "$MOCK_LIB_SYS" "$MOCK_USR_LIB_SYS" "$MOCK_ETC_SYS/xray.service.d" "$MOCK_ETC_SYS/multi-user.target.wants"

# 创建原生 unit 文件（模拟 apt/dnf 系统原生包）
printf '[Unit]\nDescription=Native OS Xray Service in /lib\n' > "$MOCK_LIB_SYS/xray.service"
printf '[Unit]\nDescription=Native OS Xray Service in /usr/lib\n' > "$MOCK_USR_LIB_SYS/xray.service"

# 创建 XMG drop-in 与 warp service 及其自启链接
printf '[Service]\n# XMG dropin\n' > "$MOCK_ETC_SYS/xray.service.d/xmg.conf"
printf '[Unit]\nDescription=XMG Warp Service\n' > "$MOCK_ETC_SYS/xmg-warp.service"
ln -sf "$MOCK_ETC_SYS/xmg-warp.service" "$MOCK_ETC_SYS/multi-user.target.wants/xmg-warp.service"

# 创建 XMG 自治目录与软链接
MOCK_XMG_HOME="$_TUS_ROOT/opt/xmg"
mkdir -p "$MOCK_XMG_HOME/bin" "$MOCK_XMG_HOME/lib"
touch "$MOCK_XMG_HOME/bin/xmg" "$MOCK_XMG_HOME/lib/uninstall.sh" "$MOCK_XMG_HOME/lib/common.sh"
printf 'xmg\nlib/common.sh\nxmg.files\n' > "$MOCK_XMG_HOME/xmg.files"
MOCK_LINK="$_TUS_ROOT/usr/local/bin/xmg"
mkdir -p "$(dirname "$MOCK_LINK")"
ln -sf "$MOCK_XMG_HOME/bin/xmg" "$MOCK_LINK"

# 配置环境变量指向模拟目录
export XMG_HOME="$MOCK_XMG_HOME"
export XMG_BIN="$MOCK_XMG_HOME/bin/xmg"
export XMG_LINK="$MOCK_LINK"
export XMG_SYSTEMD_DIR="$MOCK_ETC_SYS"

# 执行卸载（使用 --yes 非交互参数）
xmg_uninstall_cli --yes >/dev/null 2>&1

# 断言：原生系统 unit 绝不能被删除
t_assert "系统 /lib/systemd/system/xray.service 原生 unit 保持完整未被删除" "[ -f '$MOCK_LIB_SYS/xray.service' ]"
t_assert "系统 /usr/lib/systemd/system/xray.service 原生 unit 保持完整未被删除" "[ -f '$MOCK_USR_LIB_SYS/xray.service' ]"

# 断言：XMG 自治资源被干净清理
t_assert "XMG 自治主目录已删除" "[ ! -d '$MOCK_XMG_HOME' ]"
t_assert "XMG 命令软链接已删除" "[ ! -e '$MOCK_LINK' ]"
t_assert "XMG drop-in 覆盖已清理" "[ ! -f '$MOCK_ETC_SYS/xray.service.d/xmg.conf' ]"
t_assert "xmg-warp.service 自身服务文件已清理" "[ ! -f '$MOCK_ETC_SYS/xmg-warp.service' ]"
t_assert "xmg-warp.service 自启软链接已清理" "[ ! -e '$MOCK_ETC_SYS/multi-user.target.wants/xmg-warp.service' ]"

# 4. 验证交互模式取消不删除任何文件
mkdir -p "$MOCK_XMG_HOME/bin"
touch "$MOCK_XMG_HOME/bin/xmg"
printf 'n\n' | xmg_uninstall_cli >/dev/null 2>&1 || true
t_assert "交互取消时不删除 XMG 目录" "[ -d '$MOCK_XMG_HOME' ]"

# root 检查与安装标记必须在任何清理动作之前执行。
_ROOT_GUARD_HOME="$_TUS_ROOT/opt/root-guard"
mkdir -p "$_ROOT_GUARD_HOME/bin" "$_ROOT_GUARD_HOME/lib" "$_ROOT_GUARD_HOME/backups"
printf '#!/usr/bin/env bash\n' > "$_ROOT_GUARD_HOME/bin/xmg"
printf 'xmg\nlib/common.sh\nxmg.files\n' > "$_ROOT_GUARD_HOME/xmg.files"
touch "$_ROOT_GUARD_HOME/lib/common.sh"
export XMG_HOME="$_ROOT_GUARD_HOME" XMG_BIN="$_ROOT_GUARD_HOME/bin/xmg" XMG_BACKUP_DIR="$_ROOT_GUARD_HOME/backups"
xmg_require_root() { return 77; }
_root_rc=0
xmg_uninstall_cli --yes >/dev/null 2>&1 || _root_rc=$?
t_equals "非 root 卸载明确失败" "$_root_rc" "77"
t_assert "非 root 卸载不删除安装目录" "[ -f '$_ROOT_GUARD_HOME/xmg.files' ]"
xmg_require_root() { return 0; }

_BAD_MARKER_HOME="$_TUS_ROOT/opt/no-marker"
mkdir -p "$_BAD_MARKER_HOME/bin" "$_BAD_MARKER_HOME/lib" "$_BAD_MARKER_HOME/backups"
touch "$_BAD_MARKER_HOME/bin/xmg" "$_BAD_MARKER_HOME/lib/uninstall.sh"
export XMG_HOME="$_BAD_MARKER_HOME" XMG_BIN="$_BAD_MARKER_HOME/bin/xmg" XMG_BACKUP_DIR="$_BAD_MARKER_HOME/backups" XMG_UNINSTALL_KEEP_BACKUPS=1
_bad_marker_rc=0
xmg_uninstall_cli --yes >/dev/null 2>&1 || _bad_marker_rc=$?
t_assert "缺少有效安装标记时拒绝保留备份式卸载" "[ $_bad_marker_rc -ne 0 ] && [ -f '$_BAD_MARKER_HOME/bin/xmg' ]"

# 预检失败必须发生在停服、删除命令入口和任何系统清理之前。
_UNSAFE_HOME="$_TUS_ROOT/opt/unsafe-backup"
_UNSAFE_OUTSIDE="$_TUS_ROOT/external-backup"
_UNSAFE_TRACE="$_TUS_ROOT/unsafe-trace"
mkdir -p "$_UNSAFE_HOME/bin" "$_UNSAFE_HOME/lib" "$_UNSAFE_OUTSIDE"
printf '#!/usr/bin/env bash\n' > "$_UNSAFE_HOME/bin/xmg"
printf 'xmg\nlib/common.sh\nxmg.files\n' > "$_UNSAFE_HOME/xmg.files"
touch "$_UNSAFE_HOME/lib/common.sh"
ln -s "$_UNSAFE_HOME/bin/xmg" "$_UNSAFE_HOME/command"
: > "$_UNSAFE_TRACE"
_unsafe_rc=0
(
    XMG_HOME="$_UNSAFE_HOME" XMG_BIN="$_UNSAFE_HOME/bin/xmg" XMG_LINK="$_UNSAFE_HOME/command"
    XMG_BACKUP_DIR="$_UNSAFE_OUTSIDE" XMG_UNINSTALL_KEEP_BACKUPS=1
    xmg_uninstall_stop_services() { printf stop >> "$_UNSAFE_TRACE"; }
    xmg_uninstall_cli --yes >/dev/null 2>&1
) || _unsafe_rc=$?
t_assert "外部 KEEP_BACKUPS 路径在任何动作之前拒绝" "[ $_unsafe_rc -ne 0 ] && [ ! -s '$_UNSAFE_TRACE' ] && [ -L '$_UNSAFE_HOME/command' ]"
# 入口是无关普通文件时不能删除；底层删除失败必须传播。
printf 'unrelated command\n' > "$_UNSAFE_HOME/unrelated"
_unrelated_rc=0
( XMG_LINK="$_UNSAFE_HOME/unrelated"; xmg_uninstall_remove_command_link ) >/dev/null 2>&1 || _unrelated_rc=$?
t_assert "卸载拒绝删除不属于 XMG 的命令文件" "[ $_unrelated_rc -ne 0 ] && [ -f '$_UNSAFE_HOME/unrelated' ]"
_delete_rc=0
( XMG_HOME="$_UNSAFE_HOME"; rm() { return 31; }; xmg_uninstall_remove_xmg_home ) >/dev/null 2>&1 || _delete_rc=$?
t_assert "安装根目录删除失败不得误报成功" "[ $_delete_rc -ne 0 ]"
_safe_relative_rc=0
xmg_uninstall_check_safe_home relative/xmg >/dev/null 2>&1 || _safe_relative_rc=$?
t_assert "卸载拒绝相对目录" "[ $_safe_relative_rc -ne 0 ]"
unset _UNSAFE_HOME _UNSAFE_OUTSIDE _UNSAFE_TRACE _unsafe_rc _unrelated_rc _delete_rc _safe_relative_rc

# KEEP_BACKUPS 仅清理安装根目录内的内容，不能按外部 XMG_LIB_DIR 删除任意路径。
_KEEP_HOME="$_TUS_ROOT/opt/keep-backups"
_KEEP_OUTSIDE="$_TUS_ROOT/outside-lib"
mkdir -p "$_KEEP_HOME/bin" "$_KEEP_HOME/lib" "$_KEEP_HOME/backups" "$_KEEP_OUTSIDE"
printf '#!/usr/bin/env bash\n' > "$_KEEP_HOME/bin/xmg"
printf 'xmg\nlib/common.sh\nxmg.files\n' > "$_KEEP_HOME/xmg.files"
touch "$_KEEP_HOME/lib/common.sh" "$_KEEP_HOME/backups/keep.tar" "$_KEEP_OUTSIDE/do-not-delete"
export XMG_HOME="$_KEEP_HOME///" XMG_BIN="$_KEEP_HOME/bin/xmg" XMG_BACKUP_DIR="$_KEEP_HOME/backups/" XMG_LIB_DIR="$_KEEP_OUTSIDE" XMG_UNINSTALL_KEEP_BACKUPS=1
xmg_uninstall_stop_services() { :; }
xmg_uninstall_cleanup_systemd_artifacts() { :; }
xmg_uninstall_cleanup_openrc_artifacts() { :; }
xmg_uninstall_cleanup_iptables() { :; }
xmg_uninstall_cleanup_tune_artifacts() { :; }
_keep_rc=0
xmg_uninstall_cli --yes >/dev/null 2>&1 || _keep_rc=$?
t_equals "有效安装可保留备份完成卸载" "$_keep_rc" "0"
t_assert "保留备份目录中的数据" "[ -f '$_KEEP_HOME/backups/keep.tar' ]"
t_assert "不会删除 XMG_LIB_DIR 指向的外部目录" "[ -f '$_KEEP_OUTSIDE/do-not-delete' ]"
# KEEP_BACKUPS 的关键删除失败必须向 CLI 返回非零，保留备份。
_keep_delete_out="$(
    _fail_home="$_TUS_ROOT/opt/keep-delete-fail"
    mkdir -p "$_fail_home/bin" "$_fail_home/lib" "$_fail_home/backups"
    printf 'xmg\nlib/common.sh\nxmg.files\n' > "$_fail_home/xmg.files"
    touch "$_fail_home/bin/xmg" "$_fail_home/lib/common.sh" "$_fail_home/backups/keep.tar"
    XMG_HOME="$_fail_home/" XMG_BIN="$_fail_home/bin/xmg" XMG_BACKUP_DIR="$_fail_home/backups/" XMG_LINK="$_fail_home/no-link" XMG_UNINSTALL_KEEP_BACKUPS=1
    rm() { return 31; }
    _delete_rc=0
    xmg_uninstall_cli --yes >/dev/null 2>&1 || _delete_rc=$?
    printf 'RC=%s\n' "$_delete_rc"
    [ -f "$_fail_home/backups/keep.tar" ] && printf 'BACKUP=present\n'
)"
t_not_contains "KEEP_BACKUPS 删除失败不能报告成功" "$_keep_delete_out" 'RC=0'
t_contains "KEEP_BACKUPS 删除失败保留备份" "$_keep_delete_out" 'BACKUP=present'
unset _keep_delete_out
unset _ROOT_GUARD_HOME _BAD_MARKER_HOME _KEEP_HOME _KEEP_OUTSIDE _root_rc _bad_marker_rc _keep_rc
# 清理测试现场
rm -rf "$_TUS_TMP"
[ -n "$_TUS_SAVED_HOME" ] && export XMG_HOME="$_TUS_SAVED_HOME" || unset XMG_HOME
[ -n "$_TUS_SAVED_BIN" ] && export XMG_BIN="$_TUS_SAVED_BIN" || unset XMG_BIN
[ -n "$_TUS_SAVED_LINK" ] && export XMG_LINK="$_TUS_SAVED_LINK" || unset XMG_LINK
[ -n "$_TUS_SAVED_LIB" ] && export XMG_LIB_DIR="$_TUS_SAVED_LIB" || unset XMG_LIB_DIR
[ -n "$_TUS_SAVED_SYS_DIR" ] && export XMG_SYSTEMD_DIR="$_TUS_SAVED_SYS_DIR" || unset XMG_SYSTEMD_DIR
unset _TUS_SAVED_HOME _TUS_SAVED_BIN _TUS_SAVED_LINK _TUS_SAVED_LIB _TUS_SAVED_SYS_DIR
unset _TUS_TMP _TUS_ROOT _un_content _bad_rc MOCK_LIB_SYS MOCK_USR_LIB_SYS MOCK_ETC_SYS MOCK_XMG_HOME MOCK_LINK
