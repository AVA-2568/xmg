#!/usr/bin/env bash
# shellcheck shell=bash
# 更新生命周期测试：原子替换、失败完整回滚与移除 17 模块硬编码

_TUR_SAVED_HOME="${XMG_HOME-}"
_TUR_SAVED_BIN="${XMG_BIN-}"
_TUR_SAVED_LINK="${XMG_LINK-}"
_TUR_SAVED_LIB="${XMG_LIB_DIR-}"
_TUR_SAVED_ETC="${XMG_ETC_DIR-}"
_TUR_SAVED_BACKUP="${XMG_BACKUP_DIR-}"

_TUR_TMP="$(mktemp -d)"
_TUR_ROOT="$_TUR_TMP/root"
mkdir -p "$_TUR_ROOT"

SRC="$TESTS_DIR/../lib"

# 1. 自声明标签与 17 模块硬编码移除检查
_up_content="$(cat "$SRC/update.sh")"
t_contains "update.sh 包含标准自声明标签" "$_up_content" "# XMG_MENU_LABEL: 版本在线升级"
t_not_contains "update.sh 彻底删除 17 模块硬编码 fallback 列表" "$_up_content" '"firewall.sh" "tune.sh" "doctor.sh" "ssh.sh" "maint.sh"'

# 加载 common.sh 与 update.sh
# shellcheck source=/dev/null
source "$SRC/common.sh"
# shellcheck source=/dev/null
source "$SRC/update.sh"

# 2. 验证清单缺失时 xmg_update_verify 不得基于写死列表假装成功
MOCK_XMG_HOME="$_TUR_ROOT/opt/xmg"
mkdir -p "$MOCK_XMG_HOME/bin" "$MOCK_XMG_HOME/lib" "$MOCK_XMG_HOME/etc/xray" "$MOCK_XMG_HOME/run" "$MOCK_XMG_HOME/log" "$MOCK_XMG_HOME/backups" "$MOCK_XMG_HOME/xray"
touch "$MOCK_XMG_HOME/bin/xmg"
chmod +x "$MOCK_XMG_HOME/bin/xmg"
mkdir -p "$_TUR_ROOT/usr/local/bin"
ln -sf "$MOCK_XMG_HOME/bin/xmg" "$_TUR_ROOT/usr/local/bin/xmg"

export XMG_HOME="$MOCK_XMG_HOME"
export XMG_BIN="$MOCK_XMG_HOME/bin/xmg"
export XMG_LINK="$_TUR_ROOT/usr/local/bin/xmg"
export XMG_LIB_DIR="$MOCK_XMG_HOME/lib"
export XMG_ETC_DIR="$MOCK_XMG_HOME/etc"
export XMG_BACKUP_DIR="$MOCK_XMG_HOME/backups"
export XMG_BIN_DIR="$MOCK_XMG_HOME/bin"
export XMG_RUN_DIR="$MOCK_XMG_HOME/run"
export XMG_LOG_DIR="$MOCK_XMG_HOME/log"
export XMG_XRAY_DIR="$MOCK_XMG_HOME/xray"

# 故意不提供 xmg.files 清单，验证必须拒绝通过
rm -f "$MOCK_XMG_HOME/xmg.files"
_verify_rc=0
xmg_update_verify >/dev/null 2>&1 || _verify_rc=$?
t_assert "缺少 xmg.files 清单时 xmg_update_verify 必须报错拒绝 (非0)" "[ $_verify_rc -ne 0 ]"

# 3. 验证更新失败时的原子回滚（保留原有 lib, bin, templates, xmg.files）
# 初始化原始运行态文件
printf '#!/usr/bin/env bash\nORIG_BIN_V1\n' > "$MOCK_XMG_HOME/bin/xmg"
chmod +x "$MOCK_XMG_HOME/bin/xmg"
printf '# ORIG_COMMON_V1\n' > "$MOCK_XMG_HOME/lib/common.sh"
printf '# ORIG_MENU_V1\n' > "$MOCK_XMG_HOME/lib/menu.sh"
mkdir -p "$MOCK_XMG_HOME/templates"
printf '{"orig": "template_v1"}\n' > "$MOCK_XMG_HOME/templates/config.template.json"
printf 'xmg\nlib/common.sh\nlib/menu.sh\ntemplates/config.template.json\nxmg.files\n' > "$MOCK_XMG_HOME/xmg.files"

# 构造一个损坏的 staging 更新包（例如损坏的语法或缺失关键文件）
_bad_update_src="$_TUR_ROOT/bad_update"
mkdir -p "$_bad_update_src/bin" "$_bad_update_src/lib"
printf 'THIS IS INVALID SYNTAX {{{(' > "$_bad_update_src/bin/xmg"
printf '# corrupted lib\n' > "$_bad_update_src/lib/common.sh"

_apply_rc=0
xmg_update_apply_atomic "$_bad_update_src" >/dev/null 2>&1 || _apply_rc=$?
t_assert "应用损坏更新包时必须失败退出 (返回非0)" "[ $_apply_rc -ne 0 ]"

# 断言：原子回滚确保原始文件分毫不差
t_contains "回滚后 bin/xmg 内容保持原版 V1" "$(cat "$MOCK_XMG_HOME/bin/xmg")" "ORIG_BIN_V1"
t_contains "回滚后 lib/common.sh 内容保持原版 V1" "$(cat "$MOCK_XMG_HOME/lib/common.sh")" "ORIG_COMMON_V1"
t_contains "回滚后 lib/menu.sh 内容保持原版 V1" "$(cat "$MOCK_XMG_HOME/lib/menu.sh")" "ORIG_MENU_V1"
t_contains "回滚后 templates 内容保持原版 V1" "$(cat "$MOCK_XMG_HOME/templates/config.template.json")" "template_v1"
t_contains "回滚后 xmg.files 保持原版清单" "$(cat "$MOCK_XMG_HOME/xmg.files")" "config.template.json"

# 4. 验证从备份完整回滚功能 (lib, bin, templates, xmg.files)
_manual_backup="$MOCK_XMG_HOME/backups/update_manual_test"
mkdir -p "$_manual_backup/bin" "$_manual_backup/lib" "$_manual_backup/templates"
printf '#!/usr/bin/env bash\nBACKUP_BIN_OK\n' > "$_manual_backup/bin/xmg"
chmod +x "$_manual_backup/bin/xmg"
printf '# BACKUP_LIB_OK\n' > "$_manual_backup/lib/common.sh"
printf '{"backup": "ok"}\n' > "$_manual_backup/templates/config.template.json"
printf 'xmg\nlib/common.sh\ntemplates/config.template.json\nxmg.files\n' > "$_manual_backup/xmg.files"

# 破坏当前工作态
rm -rf "$MOCK_XMG_HOME/lib" "$MOCK_XMG_HOME/templates" "$MOCK_XMG_HOME/xmg.files"
printf 'BROKEN_BIN' > "$MOCK_XMG_HOME/bin/xmg"

# 回滚必须要求 root，并在拒绝时保持当前文件原样
xmg_require_root() { return 77; }
_root_rc=0
xmg_update_rollback "$_manual_backup" >/dev/null 2>&1 || _root_rc=$?
t_equals "非 root 回滚操作被拒绝" "$_root_rc" "77"
t_contains "拒绝回滚时未覆盖现有主程序" "$(cat "$MOCK_XMG_HOME/bin/xmg")" "BROKEN_BIN"
xmg_require_root() { return 0; }

# 新版本新增文件不在备份中，回滚后应移除；既有数据与用户配置保持不变。
mkdir -p "$MOCK_XMG_HOME/lib"
printf '# ADDED AFTER UPDATE\n' > "$MOCK_XMG_HOME/lib/new-module.sh"
printf '#!/usr/bin/env bash\nADDED_TOOL\n' > "$MOCK_XMG_HOME/bin/new-tool"
chmod +x "$MOCK_XMG_HOME/bin/new-tool"

# 调用回滚
xmg_update_rollback "$_manual_backup" >/dev/null 2>&1

t_contains "手动回滚后 bin/xmg 完整恢复" "$(cat "$MOCK_XMG_HOME/bin/xmg")" "BACKUP_BIN_OK"
t_contains "手动回滚后 lib/common.sh 完整恢复" "$(cat "$MOCK_XMG_HOME/lib/common.sh")" "BACKUP_LIB_OK"
t_contains "手动回滚后 templates 完整恢复" "$(cat "$MOCK_XMG_HOME/templates/config.template.json")" "ok"
t_contains "手动回滚后 xmg.files 完整恢复" "$(cat "$MOCK_XMG_HOME/xmg.files")" "templates/config.template.json"
t_assert "手动回滚后命令入口已正确就绪" "[ -L '$XMG_LINK' ] || [ -e '$XMG_LINK' ]"

# 回滚路径必须限制在专用备份目录内，且不得自动重渲染用户代理配置。
_outside_backup="$_TUR_ROOT/outside-backup"
mkdir -p "$_outside_backup"
_outside_rc=0
xmg_update_rollback "$_outside_backup" >/dev/null 2>&1 || _outside_rc=$?
t_assert "拒绝从备份根目录之外回滚" "[ $_outside_rc -ne 0 ]"
_rb_body="$(sed -n '/^xmg_update_rollback() {/,/^}/p' "$SRC/update.sh")"
t_not_contains "回滚不自动执行 proxy apply" "$_rb_body" "proxy apply"
t_assert "回滚清理更新后新增模块" "[ ! -e '$MOCK_XMG_HOME/lib/new-module.sh' ]"
t_assert "回滚清理更新后新增命令" "[ ! -e '$MOCK_XMG_HOME/bin/new-tool' ]"

# 在组件已切换后注入入口失败，验证模板副本、命令入口一起回滚。
_update_link_fail_out="$(
    _good="$_TUR_ROOT/good-update"
    mkdir -p "$_good/lib" "$_good/templates"
    printf '#!/bin/sh\necho UPDATE_NEW\n' > "$_good/xmg"
    printf '# UPDATE_NEW_COMMON\n' > "$_good/lib/common.sh"
    printf '{"new":true}\n' > "$_good/templates/config.template.json"
    printf 'xmg\nlib/common.sh\ntemplates/config.template.json\nxmg.files\n' > "$_good/xmg.files"
    printf '{"runtime":"old"}\n' > "$XMG_ETC_DIR/xray/config.template.json"
    _failed=0
    mv() {
        if [ "${*: -1}" = "$XMG_LINK" ] && [ "$_failed" = 0 ]; then _failed=1; return 43; fi
        command mv "$@"
    }
    _txn_rc=0
    xmg_update_apply_atomic "$_good" >/dev/null 2>&1 || _txn_rc=$?
    unset -f mv
    printf 'RC=%s\n' "$_txn_rc"
    cat "$XMG_BIN" "$XMG_LIB_DIR/common.sh" "$XMG_ETC_DIR/xray/config.template.json"
    printf 'LINK=%s\n' "$(readlink "$XMG_LINK")"
)"
t_not_contains "更新入口切换失败不得报告成功" "$_update_link_fail_out" 'RC=0'
t_contains "入口失败恢复更新前主程序" "$_update_link_fail_out" BACKUP_BIN_OK
t_contains "入口失败恢复更新前模块" "$_update_link_fail_out" BACKUP_LIB_OK
t_contains "入口失败恢复运行时模板副本" "$_update_link_fail_out" '"runtime":"old"'
t_not_contains "入口失败不残留更新后文件" "$_update_link_fail_out" UPDATE_NEW
# 新更新包不含模板时，不得复制未纳入本次事务快照的旧模板；入口父目录需可新建。
_update_template_scope_out="$(
    _scope="$_TUR_ROOT/template-scope"
    mkdir -p "$_scope/home/bin" "$_scope/home/lib" "$_scope/home/templates" "$_scope/home/etc/xray" "$_scope/backups" "$_scope/source/lib"
    printf '#!/bin/sh\n' > "$_scope/home/bin/xmg"
    printf '# old common\n' > "$_scope/home/lib/common.sh"
    printf '{"old":true}\n' > "$_scope/home/templates/stale.json"
    printf '{"runtime":"must-stay"}\n' > "$_scope/home/etc/xray/stale.json"
    printf 'xmg\nlib/common.sh\nxmg.files\n' > "$_scope/home/xmg.files"
    printf '#!/bin/sh\necho new\n' > "$_scope/source/xmg"
    printf '# new common\n' > "$_scope/source/lib/common.sh"
    printf 'xmg\nlib/common.sh\nxmg.files\n' > "$_scope/source/xmg.files"
    XMG_HOME="$_scope/home" XMG_BIN="$_scope/home/bin/xmg" XMG_LIB_DIR="$_scope/home/lib" XMG_ETC_DIR="$_scope/home/etc" XMG_BACKUP_DIR="$_scope/backups" XMG_LINK="$_scope/new/parent/command/xmg"
    export XMG_HOME XMG_BIN XMG_LIB_DIR XMG_ETC_DIR XMG_BACKUP_DIR XMG_LINK
    _scope_rc=0
    xmg_update_apply_atomic "$_scope/source" >/dev/null 2>&1 || _scope_rc=$?
    printf 'RC=%s\nRUNTIME=%s\nLINK=%s\n' "$_scope_rc" "$(cat "$XMG_ETC_DIR/xray/stale.json")" "$(readlink "$XMG_LINK")"
)"
t_contains "无模板更新成功且自动创建命令父目录" "$_update_template_scope_out" 'RC=0'
t_contains "无模板更新不触碰未快照运行时模板" "$_update_template_scope_out" 'RUNTIME={"runtime":"must-stay"}'
t_contains "命令入口已创建" "$_update_template_scope_out" 'LINK='
unset _update_template_scope_out

# NUL 事务清单必须先校验目标白名单及完整记录，再允许恢复产生副作用。
_update_bad_txn_out="$(
    _bad_txn="$_TUR_ROOT/bad-transaction"
    mkdir -p "$_bad_txn/.transaction/snapshots"
    printf '%s\0%s\0%s\0' '/tmp/xmg-out-of-scope' "$_bad_txn/.transaction/snapshots/0" 0 > "$_bad_txn/.transaction/targets.nul"
    printf '1\n' > "$_bad_txn/.transaction/target-count"
    _bad_rc=0
    _xmg_update_restore_transaction "$_bad_txn" >/dev/null 2>&1 || _bad_rc=$?
    printf 'RC=%s\n' "$_bad_rc"
)"
t_not_contains "事务记录含越权目标时拒绝恢复" "$_update_bad_txn_out" 'RC=0'
unset _update_bad_txn_out

# NUL 事务清单必须先校验目标白名单及完整记录，再允许恢复产生副作用。
_update_bad_txn_out="$(
    _bad_txn="$_TUR_ROOT/bad-transaction"
    mkdir -p "$_bad_txn/.transaction/snapshots"
    printf '%s\0%s\0%s\0' '/tmp/xmg-out-of-scope' "$_bad_txn/.transaction/snapshots/0" 0 > "$_bad_txn/.transaction/targets.nul"
    printf '1
' > "$_bad_txn/.transaction/target-count"
    _bad_rc=0
    _xmg_update_restore_transaction "$_bad_txn" >/dev/null 2>&1 || _bad_rc=$?
    printf 'RC=%s
' "$_bad_rc"
)"
t_not_contains "事务记录含越权目标时拒绝恢复" "$_update_bad_txn_out" 'RC=0'
unset _update_bad_txn_outunset _update_link_fail_out

# 更新入口保留动作失败状态，不能用 || true 静默吞掉。
xmg_update_current_version() { printf 'v1\n'; }
_xmg_update_banner() { :; }
_xmg_update_pause() { :; }
xmg_update_run() { return 23; }
_menu_out="$(printf '2\n0\n' | xmg_update_menu 2>&1)"
_menu_rc=$?
t_equals "更新菜单退出时传播更新失败状态" "$_menu_rc" "23"

_up_content="$(cat "$SRC/update.sh")"
t_contains "更新生命周期识别 SS2022 托管入站" "$_up_content" "PROXY_SS2022_ENABLED"
t_contains "升级时明确要求用户重新配置既有 VLESS 节点" "$_up_content" "VLESS"
t_not_contains "update.sh 不包含第三方镜像域名" "$_up_content" "ghfast.top"
t_not_contains "update.sh 不包含备用镜像域名" "$_up_content" "ghproxy"

# 回归测试：xmg_update_pull 在 set -Eeuo pipefail 下不得触发 RETURN trap 的 tmp_dir: unbound variable，
# 且无论成功或失败都必须清理暂存目录、不残留 RETURN trap。
_pull_test_out="$(
    _pt="$_TUR_ROOT/pull-test"
    mkdir -p "$_pt/src/xmg-main/lib" "$_pt/home/bin" "$_pt/home/lib" "$_pt/backups" "$_pt/etc/xray" "$_pt/bin-link" "$_pt/tmp-ok" "$_pt/tmp-fail"
    printf '#!/usr/bin/env bash\necho PULLED_OK\n' > "$_pt/src/xmg-main/xmg"
    printf '# pulled common\n' > "$_pt/src/xmg-main/lib/common.sh"
    printf 'xmg\nlib/common.sh\nxmg.files\n' > "$_pt/src/xmg-main/xmg.files"
    tar -czf "$_pt/archive.tar.gz" -C "$_pt/src" xmg-main
    set -Eeuo pipefail
    export XMG_HOME="$_pt/home" XMG_BIN="$_pt/home/bin/xmg" XMG_LIB_DIR="$_pt/home/lib"
    export XMG_ETC_DIR="$_pt/etc" XMG_BACKUP_DIR="$_pt/backups" XMG_LINK="$_pt/bin-link/xmg"
    export _PT_ARCHIVE="$_pt/archive.tar.gz"
    if ! mkdir -m 0700 "$_pt/mode-probe" 2>/dev/null; then
        mkdir() {
            local -a _args=()
            while [ "$#" -gt 0 ]; do
                if [ "$1" = "-m" ] && [ "${2:-}" = "0700" ]; then shift 2; continue; fi
                _args+=("$1"); shift
            done
            command mkdir "${_args[@]}"
        }
    fi
    _pt_mode=ok
    curl() {
        local out=""
        while [ "$#" -gt 0 ]; do
            if [ "$1" = "-o" ]; then out="$2"; shift 2; continue; fi
            shift
        done
        if [ "$_pt_mode" = "ok" ]; then
            cp "$_PT_ARCHIVE" "$out"
            return 0
        fi
        return 22
    }
    _ok_rc=0
    TMPDIR="$_pt/tmp-ok" xmg_update_pull main 2>&1 || _ok_rc=$?
    printf 'OK_RC=%s\n' "$_ok_rc"
    printf 'OK_TRAP=%s\n' "$(trap -p RETURN)"
    _ok_left="$(find "$_pt/tmp-ok" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
    printf 'OK_LEFT=%s\n' "$_ok_left"
    _pt_mode=fail
    _fail_rc=0
    TMPDIR="$_pt/tmp-fail" xmg_update_pull main 2>&1 || _fail_rc=$?
    printf 'FAIL_RC=%s\n' "$_fail_rc"
    printf 'FAIL_TRAP=%s\n' "$(trap -p RETURN)"
    _fail_left="$(find "$_pt/tmp-fail" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')"
    printf 'FAIL_LEFT=%s\n' "$_fail_left"
    unset -f curl
)"
_pull_test_rc=$?
t_equals "xmg_update_pull 回归子进程正常完成" "$_pull_test_rc" "0"
t_not_contains "xmg_update_pull 不报 tmp_dir 未绑定" "$_pull_test_out" "unbound variable"
t_contains "xmg_update_pull 成功返回 0" "$_pull_test_out" "OK_RC=0"
t_contains "xmg_update_pull 成功后不残留 RETURN trap" "$_pull_test_out" "OK_TRAP="
t_not_contains "xmg_update_pull 成功后不残留 tmp_dir trap" "$_pull_test_out" "OK_TRAP=trap"
t_contains "xmg_update_pull 成功后清理暂存目录" "$_pull_test_out" "OK_LEFT=0"
t_not_contains "xmg_update_pull 下载失败返回非 0" "$_pull_test_out" "FAIL_RC=0"
t_not_contains "xmg_update_pull 失败后不残留 tmp_dir trap" "$_pull_test_out" "FAIL_TRAP=trap"
t_contains "xmg_update_pull 失败后清理暂存目录" "$_pull_test_out" "FAIL_LEFT=0"
unset _pull_test_out _pull_test_rc
unset _root_rc _outside_backup _outside_rc _rb_body _menu_out _menu_rc _up_content
# 清理测试现场
rm -rf "$_TUR_TMP"
[ -n "$_TUR_SAVED_HOME" ] && export XMG_HOME="$_TUR_SAVED_HOME" || unset XMG_HOME
[ -n "$_TUR_SAVED_BIN" ] && export XMG_BIN="$_TUR_SAVED_BIN" || unset XMG_BIN
[ -n "$_TUR_SAVED_LINK" ] && export XMG_LINK="$_TUR_SAVED_LINK" || unset XMG_LINK
[ -n "$_TUR_SAVED_LIB" ] && export XMG_LIB_DIR="$_TUR_SAVED_LIB" || unset XMG_LIB_DIR
[ -n "$_TUR_SAVED_ETC" ] && export XMG_ETC_DIR="$_TUR_SAVED_ETC" || unset XMG_ETC_DIR
[ -n "$_TUR_SAVED_BACKUP" ] && export XMG_BACKUP_DIR="$_TUR_SAVED_BACKUP" || unset XMG_BACKUP_DIR
unset _TUR_SAVED_HOME _TUR_SAVED_BIN _TUR_SAVED_LINK _TUR_SAVED_LIB _TUR_SAVED_ETC _TUR_SAVED_BACKUP
unset _TUR_TMP _TUR_ROOT _up_content _verify_rc _bad_update_src _apply_rc _manual_backup
