#!/usr/bin/env bash
# install.sh 与基础安全单元测试
# shellcheck shell=bash

SRC="$TESTS_DIR/.."
# shellcheck source=/dev/null
source "$SRC/install.sh"

# 在测试环境中拦截 die，避免在异常测试路径下直接退出测试进程
die() {
    return 1
}

# --- 1. manifest_entry_validate 测试 ---
is_manifest_entry_valid() {
    manifest_entry_validate "$1" >/dev/null 2>&1
}
is_manifest_entry_invalid() {
    ! manifest_entry_validate "$1" >/dev/null 2>&1
}

t_assert "合法清单项通过: xmg" is_manifest_entry_valid "xmg"
t_assert "合法清单项通过: lib/common.sh" is_manifest_entry_valid "lib/common.sh"
t_assert "合法清单项通过: xmg.files" is_manifest_entry_valid "xmg.files"
t_assert "合法清单项通过: templates/config.template.json" is_manifest_entry_valid "templates/config.template.json"

t_assert "拦截路径穿越 ../etc/passwd" is_manifest_entry_invalid "../etc/passwd"
t_assert "拦截路径穿越 lib/../xmg" is_manifest_entry_invalid "lib/../xmg"
t_assert "拦截路径穿越 dir/.." is_manifest_entry_invalid "dir/.."
t_assert "拦截根路径 /bin/sh" is_manifest_entry_invalid "/bin/sh"
t_assert "拦截根路径 /opt/xmg" is_manifest_entry_invalid "/opt/xmg"
t_assert "拦截空条目" is_manifest_entry_invalid ""
t_assert "拦截未知文件" is_manifest_entry_invalid "lib/foo.py"

# --- 2. manifest_entry_mode 测试 ---
# xmg 为 0755，其余为 0644
t_equals "manifest_entry_mode: xmg 为 0755" "$(manifest_entry_mode "xmg")" "0755"
t_equals "manifest_entry_mode: lib/common.sh 为 0644" "$(manifest_entry_mode "lib/common.sh")" "0644"
t_equals "manifest_entry_mode: xmg.files 为 0644" "$(manifest_entry_mode "xmg.files")" "0644"
t_equals "manifest_entry_mode: templates/config.template.json 为 0644" "$(manifest_entry_mode "templates/config.template.json")" "0644"

# --- 3. install_dirs 权限测试 ---
# 测试 install_dirs 在临时测试目录下创建的 etc 目录权限为 0700
TEST_TMP="$(mktemp -d)"
XMG_HOME="$TEST_TMP/opt/xmg"
XMG_BIN_DIR="$XMG_HOME/bin"
XMG_LIB_DIR="$XMG_HOME/lib"
XMG_ETC_DIR="$XMG_HOME/etc"
XMG_RUN_DIR="$XMG_HOME/run"
XMG_LOG_DIR="$XMG_HOME/log"
XMG_BACKUP_DIR="$XMG_HOME/backups"
XMG_XRAY_DIR="$XMG_HOME/xray"
XMG_LINK="$TEST_TMP/usr/local/bin/xmg"

CHMOD_CALLS=()
chmod() {
    CHMOD_CALLS+=("$*")
    command chmod "$@" 2>/dev/null || true
}

install_dirs

# 验证 install_dirs 调用 chmod 时对敏感目录赋予 700
_has_700_etc=0
_has_755_etc=0
for call in "${CHMOD_CALLS[@]}"; do
    if [[ "$call" == *"700"*"$XMG_ETC_DIR"* ]] || [[ "$call" == *"700"*"$XMG_ETC_DIR" ]]; then
        _has_700_etc=1
    fi
    if [[ "$call" == *"755"*"$XMG_ETC_DIR"* ]] || [[ "$call" == *"755"*"$XMG_ETC_DIR" ]]; then
        _has_755_etc=1
    fi
done

t_assert "install_dirs 对 etc 目录调用 chmod 700" [ "$_has_700_etc" -eq 1 ]
t_assert "install_dirs 未对 etc 目录调用 chmod 755" [ "$_has_755_etc" -eq 0 ]

# 如果当前文件系统支持 POSIX 权限位（如 Linux ext4），直接断言 stat 结果
: > "$TEST_TMP/perm.probe"
command chmod 600 "$TEST_TMP/perm.probe" 2>/dev/null || true
if [ "$(stat -c '%a' "$TEST_TMP/perm.probe" 2>/dev/null)" = "600" ]; then
    t_equals "文件系统 stat: etc 目录权限为 700" "$(stat -c '%a' "$XMG_ETC_DIR")" "700"
    t_equals "文件系统 stat: backups 目录权限为 700" "$(stat -c '%a' "$XMG_BACKUP_DIR")" "700"
    t_equals "文件系统 stat: xray 目录权限为 700" "$(stat -c '%a' "$XMG_XRAY_DIR")" "700"
fi

unset -f chmod
rm -rf "$TEST_TMP"

# --- 4. common.sh xmg_mkdirs 与 xmg_systemctl 及解耦测试 ---
# shellcheck source=/dev/null
source "$SRC/lib/common.sh"

TEST_TMP_COMMON="$(mktemp -d)"
XMG_ETC_DIR="$TEST_TMP_COMMON/etc"
XMG_RUN_DIR="$TEST_TMP_COMMON/run"
XMG_LOG_DIR="$TEST_TMP_COMMON/log"
XMG_BACKUP_DIR="$TEST_TMP_COMMON/backups"
XMG_XRAY_DIR="$TEST_TMP_COMMON/xray"

CHMOD_CALLS_MKDIRS=()
chmod() {
    CHMOD_CALLS_MKDIRS+=("$*")
    command chmod "$@" 2>/dev/null || true
}

xmg_mkdirs

t_not_contains "xmg_mkdirs 绝不使用 777" "${CHMOD_CALLS_MKDIRS[*]}" "777"
t_not_contains "xmg_mkdirs 绝不使用 666" "${CHMOD_CALLS_MKDIRS[*]}" "666"
t_contains "xmg_mkdirs 使用 0750 保护日志目录" "${CHMOD_CALLS_MKDIRS[*]}" "0750"
t_contains "xmg_mkdirs 使用 0640 保护日志文件" "${CHMOD_CALLS_MKDIRS[*]}" "0640"

unset -f chmod
rm -rf "$TEST_TMP_COMMON"

# 测试 xmg_systemctl 状态返回码在 set -e 下安全返回
systemctl() {
    return 3
}
_sub_rc=0
xmg_systemctl is-active fake-service >/dev/null 2>&1 || _sub_rc=$?
t_equals "xmg_systemctl is-active 正常返回退出码 3" "$_sub_rc" "3"
unset -f systemctl

# 验证 common.sh 解耦：不自动加载 doctor.sh 与 detect.sh
_leak_doc="$(bash -c "source '$SRC/lib/common.sh'; declare -F xmg_doctor || true")"
t_equals "common.sh 解耦：不反向加载 doctor.sh" "$_leak_doc" ""

_leak_det="$(bash -c "source '$SRC/lib/common.sh'; declare -F xmg_detect_os || true")"
t_equals "common.sh 解耦：不反向加载 detect.sh" "$_leak_det" ""

# 恢复 shell 状态，避免对后续用例造成影响
set +e
IFS=$' \t\n'

# --- 审查回归：先完整校验清单与 Bash 语法，失败不得触碰现有安装 ---
_INSTALL_TMP="$(mktemp -d)"
_install_good="$_INSTALL_TMP/good"
mkdir -p "$_install_good/lib"
printf '#!/usr/bin/env bash\nexit 0\n' > "$_install_good/xmg"
printf '# valid module\n' > "$_install_good/lib/common.sh"
printf 'xmg\nlib/common.sh\nxmg.files\n' > "$_install_good/xmg.files"
t_assert "完整且无重复项的安装清单通过校验" _xmg_install_manifest_load "$_install_good/xmg.files"
t_equals "安装清单包含 3 个条目" "${#XMG_INSTALL_MANIFEST_ENTRIES[@]}" "3"
t_assert "清单文件对应源码均存在且 Bash 语法通过" "_xmg_install_manifest_sources_validate '$_install_good/xmg.files' '$_install_good'"

printf 'xmg\nlib/common.sh\nlib/common.sh\nxmg.files\n' > "$_install_good/duplicate.files"
t_assert "清单重复项被拒绝" "! _xmg_install_manifest_load '$_install_good/duplicate.files'"
printf 'xmg\nlib/common.sh\n' > "$_install_good/incomplete.files"
t_assert "缺少 xmg.files 自包含项的清单被拒绝" "! _xmg_install_manifest_load '$_install_good/incomplete.files'"
printf '#!/usr/bin/env bash\nif then\n' > "$_install_good/lib/common.sh"
t_assert "语法损坏的远程模块在安装前被拒绝" "! _xmg_install_manifest_sources_validate '$_install_good/xmg.files' '$_install_good'"

_install_dst="$_INSTALL_TMP/live.sh"
_install_src="$_INSTALL_TMP/new.sh"
printf 'OLD CONTENT\n' > "$_install_dst"
printf 'NEW CONTENT\n' > "$_install_src"
install() { return 1; }
cp() { return 1; }
_install_copy_rc=0
install_one_file "$_install_src" "$_install_dst" 0644 >/dev/null 2>&1 || _install_copy_rc=$?
unset -f install cp
t_assert "暂存复制失败时原文件保持不变" "[ $_install_copy_rc -ne 0 ] && grep -qx 'OLD CONTENT' '$_install_dst'"

_install_url_log="$_INSTALL_TMP/urls"
: > "$_install_url_log"
curl() {
    local arg=""
    for arg in "$@"; do case "$arg" in https://*) printf '%s\n' "$arg" >> "$_install_url_log" ;; esac; done
    return 22
}
_download_rc=0
download_to_temp 'https://raw.githubusercontent.com/AVA-2568/xmg/main/xmg.files' >/dev/null 2>&1 || _download_rc=$?
unset -f curl
t_assert "安装官方源下载失败返回非零" test "$_download_rc" -ne 0
t_equals "安装官方源失败时不访问第三方镜像" "$(cat "$_install_url_log")" "https://raw.githubusercontent.com/AVA-2568/xmg/main/xmg.files"
_install_source="$(cat "$SRC/install.sh")"
t_not_contains "install.sh 不包含第三方镜像域名" "$_install_source" "ghfast.top"
t_not_contains "install.sh 不包含备用镜像域名" "$_install_source" "ghproxy"
t_contains "安装升级流程识别 SS2022 托管入站" "$_install_source" "PROXY_SS2022_ENABLED"
rm -rf -- "$_INSTALL_TMP"
unset _INSTALL_TMP _install_good _install_dst _install_src _install_copy_rc _install_url_log _download_rc _install_source

# 整体安装事务必须在中途失败时恢复所有已替换文件与入口。
_install_txn_out="$(
    _txn_root="$(mktemp -d)"
    trap 'rm -rf -- "$_txn_root"' EXIT
    SCRIPT_DIR="$_txn_root/source"
    XMG_HOME="$_txn_root/home"
    XMG_BIN_DIR="$XMG_HOME/bin"; XMG_BIN="$XMG_BIN_DIR/xmg"
    XMG_LIB_DIR="$XMG_HOME/lib"; XMG_ETC_DIR="$XMG_HOME/etc"
    XMG_RUN_DIR="$XMG_HOME/run"; XMG_LOG_DIR="$XMG_HOME/log"
    XMG_BACKUP_DIR="$XMG_HOME/backups"; XMG_XRAY_DIR="$XMG_HOME/xray"
    XMG_LINK="$_txn_root/command/xmg"
    ensure_jq() { :; }
    mkdir -p "$SCRIPT_DIR/lib" "$XMG_BIN_DIR" "$XMG_LIB_DIR" "$(dirname "$XMG_LINK")"
    printf '#!/bin/sh\necho NEW\n' > "$SCRIPT_DIR/xmg"
    printf '# NEW COMMON\n' > "$SCRIPT_DIR/lib/common.sh"
    printf 'xmg\nlib/common.sh\nxmg.files\n' > "$SCRIPT_DIR/xmg.files"
    printf '#!/bin/sh\necho OLD\n' > "$XMG_BIN"
    printf '# OLD COMMON\n' > "$XMG_LIB_DIR/common.sh"
    cp "$SCRIPT_DIR/xmg.files" "$XMG_HOME/xmg.files"
    chmod 0755 "$XMG_BIN"
    ln -s "$XMG_BIN" "$XMG_LINK"
    _failed=0
    mv() {
        if [ "${*: -1}" = "$XMG_LIB_DIR/common.sh" ] && [ "$_failed" = 0 ]; then _failed=1; return 29; fi
        command mv "$@"
    }
    _txn_rc=0
    install_local >/dev/null 2>&1 || _txn_rc=$?
    unset -f mv
    printf 'RC=%s\n' "$_txn_rc"
    cat "$XMG_BIN" "$XMG_LIB_DIR/common.sh"
    printf 'LINK=%s\n' "$(readlink "$XMG_LINK")"
)"
t_not_contains "本地安装中途失败不能返回成功" "$_install_txn_out" 'RC=0'
t_contains "本地安装中途失败恢复旧入口内容" "$_install_txn_out" 'echo OLD'
t_contains "本地安装中途失败保留旧模块" "$_install_txn_out" '# OLD COMMON'
t_not_contains "本地安装中途失败不遗留混合版本" "$_install_txn_out" 'echo NEW'
t_assert "安装清单不允许子目录折叠到同一目标" "! manifest_entry_validate 'lib/sub/common.sh'"
unset _install_txn_out
