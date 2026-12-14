#!/usr/bin/env bash
SRC="$TESTS_DIR/.."
T_OPS="$(mktemp -d)"
export XMG_LIB_DIR="$SRC/lib" XMG_HOME="$T_OPS/home"
source "$SRC/lib/common.sh"
source "$SRC/lib/ssh.sh"
export XMG_BACKUP_DIR="$T_OPS/backups"
sshd() {
    [ "$1" = -t ] && return 0
    if [ "$1" = -T ]; then
        awk 'tolower($1) == "port" { print "port " $2 }' "$3"
        [ "${MOCK_EXTRA_PORT:-0}" = 1 ] && printf "port 2200\n"
        return 0
    fi
    return 1
}
# Include 在主配置末尾时，写入的设置仍应优先于早先的标量配置。
mkdir -p "$T_OPS/ssh.d"
printf 'PasswordAuthentication yes\nInclude %s/*.conf\n' "$T_OPS/ssh.d" > "$T_OPS/sshd_config"
XMG_SSH_CONFIG="$T_OPS/sshd_config" XMG_SSH_DROPIN_CONF="$T_OPS/ssh.d/00-xmg.conf" xmg_ssh_set_conf PasswordAuthentication no >/dev/null
_t_val="$(XMG_SSH_CONFIG="$T_OPS/sshd_config" _xmg_ssh_conf_lookup PasswordAuthentication)"
t_equals "迟到的 Include 不遮蔽 XMG 密码登录设置" "$_t_val" "no"
printf 'restrict,command="echo hello" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8g admin\n' > "$T_OPS/authorized_keys"
_t_rc=0
XMG_SSH_AUTH_KEYS="$T_OPS/authorized_keys" xmg_ssh_check_authorized_keys >/dev/null 2>&1 || _t_rc=$?
t_equals "authorized_keys 支持带空格的 command 选项前缀" "$_t_rc" "0"
# quiet 自检成功不能因为最后一条 [ quiet != 1 ] 而在 errexit 下中止。
_t_rc=0
bash -Eeuo pipefail -c '
    source "$1/lib/selftest.sh"
    XMG_SELFTEST_QUIET=1
    _st_pass healthy
    printf reached
' _ "$SRC" > "$T_OPS/quiet.out" 2>/dev/null || _t_rc=$?
t_equals "quiet 成功断言保持返回 0" "$_t_rc:$(cat "$T_OPS/quiet.out")" "0:reached"
# Port 只写一个权威值；其他 Include 仍声明端口时必须拒绝并回滚。
printf 'Port 22
PasswordAuthentication yes
Include %s/*.conf
' "$T_OPS/ssh.d" > "$T_OPS/sshd_config"
printf 'Port 22
PermitRootLogin prohibit-password
' > "$T_OPS/ssh.d/00-xmg.conf"
_t_rc=0
XMG_SSH_CONFIG="$T_OPS/sshd_config" XMG_SSH_DROPIN_CONF="$T_OPS/ssh.d/00-xmg.conf" xmg_ssh_set_conf Port 2222 >/dev/null 2>&1 || _t_rc=$?
t_equals "Port 修改成功" "$_t_rc" "0"
_t_ports="$(awk 'tolower($1)=="port" {print $2}' "$T_OPS/sshd_config" "$T_OPS/ssh.d/00-xmg.conf")"
t_equals "主配置及受管 drop-in 不累加旧 Port 或重复新 Port" "$_t_ports" "2222"
t_contains "修改端口保留其他 SSH 加固项" "$(cat "$T_OPS/ssh.d/00-xmg.conf")" "PermitRootLogin prohibit-password"
cp "$T_OPS/sshd_config" "$T_OPS/main.before"
cp "$T_OPS/ssh.d/00-xmg.conf" "$T_OPS/dropin.before"
_t_rc=0
MOCK_EXTRA_PORT=1 XMG_SSH_CONFIG="$T_OPS/sshd_config" XMG_SSH_DROPIN_CONF="$T_OPS/ssh.d/00-xmg.conf" xmg_ssh_set_conf Port 2022 >/dev/null 2>&1 || _t_rc=$?
t_assert "其他 Include 的累加端口导致修改失败" test "$_t_rc" -ne 0
t_assert "端口冲突恢复主配置" cmp -s "$T_OPS/main.before" "$T_OPS/sshd_config"
t_assert "端口冲突恢复 drop-in" cmp -s "$T_OPS/dropin.before" "$T_OPS/ssh.d/00-xmg.conf"
# ssh-keygen 的标准解析支持引号与转义，畸形 key blob 仍须拒绝。
printf 'command="echo \\"hello world\\"",no-pty ssh-ed25519 not-a-key admin
' > "$T_OPS/authorized_keys"
_t_rc=0
XMG_SSH_AUTH_KEYS="$T_OPS/authorized_keys" xmg_ssh_check_authorized_keys >/dev/null 2>&1 || _t_rc=$?
t_assert "带选项的畸形公钥仍被拒绝" test "$_t_rc" -ne 0
rm -rf "$T_OPS"
unset T_OPS _t_rc _t_val
