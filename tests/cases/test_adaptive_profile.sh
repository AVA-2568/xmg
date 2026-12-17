#!/usr/bin/env bash
# Xray 官方策略、cgroup 自适应 bufferSize 与三系统运行时同步测试 (Task 2)
# shellcheck shell=bash

_TAP_HAS_HOME="${XMG_HOME+x}"
_TAP_HAS_LIB="${XMG_LIB_DIR+x}"
_TAP_HAS_ETC="${XMG_ETC_DIR+x}"
_TAP_HAS_STATE_DIR="${XMG_XRAY_STATE_DIR+x}"
_TAP_HAS_STATE_FILE="${XMG_STATE_FILE+x}"
_TAP_HAS_LOG_DIR="${XMG_LOG_DIR+x}"
_TAP_HAS_BACKUP_DIR="${XMG_BACKUP_DIR+x}"
_TAP_HAS_XRAY_CONFIG="${XMG_XRAY_CONFIG+x}"
_TAP_HAS_XRAY_BIN="${XMG_XRAY_BIN+x}"
_TAP_HAS_CFG_CMD="${XMG_XRAY_CONFIG_TESTCMD+x}"
_TAP_HAS_RELOAD_CMD="${XMG_XRAY_RELOAD_TESTCMD+x}"
_TAP_HAS_TEST_MODE="${XMG_TEST_MODE+x}"
_TAP_HAS_NO_RELOAD="${XMG_PROXY_NO_RELOAD+x}"
_TAP_HAS_SYS_DIR="${XMG_SYSTEMD_DIR+x}"
_TAP_HAS_INITD_DIR="${XMG_INITD_DIR+x}"
_TAP_HAS_OPENRC="${XMG_XRAY_OPENRC_SCRIPT+x}"
_TAP_HAS_MEMINFO="${XMG_MEMINFO_FILE+x}"
_TAP_HAS_CG_ROOT="${XMG_CGROUP_ROOT+x}"
_TAP_HAS_PROC_CG="${XMG_PROC_CGROUP_FILE+x}"
_TAP_HAS_CG_MAX="${XMG_CGROUP_MEMORY_MAX+x}"
_TAP_HAS_CG_LIMIT="${XMG_CGROUP_MEMORY_LIMIT+x}"
_TAP_HAS_NET_V4="${XMG_NET_IPV4+x}"
_TAP_HAS_NET_V6="${XMG_NET_IPV6+x}"

_TAP_SAVED_HOME="${XMG_HOME-}"
_TAP_SAVED_LIB="${XMG_LIB_DIR-}"
_TAP_SAVED_ETC="${XMG_ETC_DIR-}"
_TAP_SAVED_STATE_DIR="${XMG_XRAY_STATE_DIR-}"
_TAP_SAVED_STATE_FILE="${XMG_STATE_FILE-}"
_TAP_SAVED_LOG_DIR="${XMG_LOG_DIR-}"
_TAP_SAVED_BACKUP_DIR="${XMG_BACKUP_DIR-}"
_TAP_SAVED_XRAY_CONFIG="${XMG_XRAY_CONFIG-}"
_TAP_SAVED_XRAY_BIN="${XMG_XRAY_BIN-}"
_TAP_SAVED_CFG_CMD="${XMG_XRAY_CONFIG_TESTCMD-}"
_TAP_SAVED_RELOAD_CMD="${XMG_XRAY_RELOAD_TESTCMD-}"
_TAP_SAVED_TEST_MODE="${XMG_TEST_MODE-}"
_TAP_SAVED_NO_RELOAD="${XMG_PROXY_NO_RELOAD-}"
_TAP_SAVED_SYS_DIR="${XMG_SYSTEMD_DIR-}"
_TAP_SAVED_INITD_DIR="${XMG_INITD_DIR-}"
_TAP_SAVED_OPENRC="${XMG_XRAY_OPENRC_SCRIPT-}"
_TAP_SAVED_MEMINFO="${XMG_MEMINFO_FILE-}"
_TAP_SAVED_CG_ROOT="${XMG_CGROUP_ROOT-}"
_TAP_SAVED_PROC_CG="${XMG_PROC_CGROUP_FILE-}"
_TAP_SAVED_CG_MAX="${XMG_CGROUP_MEMORY_MAX-}"
_TAP_SAVED_CG_LIMIT="${XMG_CGROUP_MEMORY_LIMIT-}"
_TAP_SAVED_NET_V4="${XMG_NET_IPV4-}"
_TAP_SAVED_NET_V6="${XMG_NET_IPV6-}"
_TAP_SAVED_PATH="$PATH"

_TAP_TMP="$(mktemp -d)"
trap 'rm -rf "$_TAP_TMP"' EXIT

export XMG_HOME="$_TAP_TMP/opt_xmg"
export XMG_LIB_DIR="$TESTS_DIR/../lib"
export XMG_ETC_DIR="$_TAP_TMP/etc"
export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
export XMG_LOG_DIR="$_TAP_TMP/log"
export XMG_BACKUP_DIR="$_TAP_TMP/backups"
export XMG_XRAY_CONFIG="$_TAP_TMP/xray/config.json"
export XMG_XRAY_BIN="$_TAP_TMP/fake-xray"
export XMG_SYSTEMD_DIR="$_TAP_TMP/systemd"
export XMG_INITD_DIR="$_TAP_TMP/init.d"
export XMG_XRAY_OPENRC_SCRIPT="$XMG_INITD_DIR/xray"
export XMG_CGROUP_ROOT="$_TAP_TMP/no_cgroup"
export XMG_PROC_CGROUP_FILE="$_TAP_TMP/no_proc_cgroup"
export XMG_CGROUP_MEMORY_MAX="$_TAP_TMP/no_cg_max"
export XMG_CGROUP_MEMORY_LIMIT="$_TAP_TMP/no_cg_limit"
export XMG_NET_IPV4=1
export XMG_NET_IPV6=0
export XMG_TEST_MODE=1
export XMG_PROXY_NO_RELOAD=1
export XMG_XRAY_CONFIG_TESTCMD="true"
export XMG_XRAY_RELOAD_TESTCMD="true"

mkdir -p "$XMG_XRAY_STATE_DIR" "$XMG_LOG_DIR" "$XMG_BACKUP_DIR" \
    "$(dirname "$XMG_XRAY_CONFIG")" "$XMG_SYSTEMD_DIR" "$XMG_INITD_DIR" "$_TAP_TMP/bin"

cat > "$XMG_XRAY_BIN" <<'FAKE'
#!/usr/bin/env bash
case "${1:-}" in
    version) echo "Xray 26.9.30 (Xray, Penetrates Everything.) mock" ;;
    uuid)    echo "11111111-2222-4333-8444-555555555555" ;;
    run)     exit 0 ;;
    *)       exit 0 ;;
esac
FAKE
chmod +x "$XMG_XRAY_BIN"

for _stub in systemctl rc-service rc-update; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$_TAP_TMP/bin/$_stub"
    chmod +x "$_TAP_TMP/bin/$_stub"
done
unset _stub
export PATH="$_TAP_TMP/bin:$PATH"

# shellcheck source=../../lib/common.sh
source "$TESTS_DIR/../lib/common.sh"
# shellcheck source=../../lib/os.sh
source "$TESTS_DIR/../lib/os.sh"
# shellcheck source=../../lib/detect.sh
source "$TESTS_DIR/../lib/detect.sh"
# shellcheck source=../../lib/state.sh
source "$TESTS_DIR/../lib/state.sh"
# shellcheck source=../../lib/render.sh
source "$TESTS_DIR/../lib/render.sh"
# shellcheck source=../../lib/xray.sh
source "$TESTS_DIR/../lib/xray.sh"
# shellcheck source=../../lib/proxy.sh
source "$TESTS_DIR/../lib/proxy.sh"
# shellcheck source=../../lib/doctor.sh
source "$TESTS_DIR/../lib/doctor.sh"

# ============================================================================
# 1. 四档内存与 cgroup 限额下的自适应 bufferSize
# ============================================================================
t_equals "extreme_low (220160 kB) bufferSize 映射为 16" \
    "$(MOCK_MEM_TOTAL_KB=220160 xmg_state_adaptive_buffer_size)" "16"
t_equals "low (524288 kB) bufferSize 映射为 64" \
    "$(MOCK_MEM_TOTAL_KB=524288 xmg_state_adaptive_buffer_size)" "64"
t_equals "mid (1048576 kB) bufferSize 映射为 256" \
    "$(MOCK_MEM_TOTAL_KB=1048576 xmg_state_adaptive_buffer_size)" "256"
t_equals "high (4194304 kB) bufferSize 映射为 512" \
    "$(MOCK_MEM_TOTAL_KB=4194304 xmg_state_adaptive_buffer_size)" "512"

# cgroup v2 限额应压过宿主机大内存
printf 'MemTotal: 8388608 kB\nMemAvailable: 6291456 kB\n' > "$_TAP_TMP/host_meminfo"
printf '268435456\n' > "$_TAP_TMP/cg_256m"
t_equals "cgroup 256MB 限额容器自适应 bufferSize 为 16" \
    "$(XMG_MEMINFO_FILE="$_TAP_TMP/host_meminfo" XMG_CGROUP_MEMORY_MAX="$_TAP_TMP/cg_256m" xmg_state_adaptive_buffer_size)" "16"
printf '536870912\n' > "$_TAP_TMP/cg_512m"
t_equals "cgroup 512MB 限额容器自适应 bufferSize 为 64" \
    "$(XMG_MEMINFO_FILE="$_TAP_TMP/host_meminfo" XMG_CGROUP_MEMORY_MAX="$_TAP_TMP/cg_512m" xmg_state_adaptive_buffer_size)" "64"

# ============================================================================
# 2. XMG_BUFFER_AUTO 默认值、校验与老 state.env 升级兼容（Review Focus #2）
# ============================================================================
xmg_state_init >/dev/null 2>&1
t_equals "新初始化 state.env 保留静态默认 XMG_BUFFER_SIZE=16" "$(xmg_state_get XMG_BUFFER_SIZE)" "16"
t_equals "新初始化 state.env 默认开启 XMG_BUFFER_AUTO=1" "$(xmg_state_get XMG_BUFFER_AUTO)" "1"

xmg_state_set XMG_BUFFER_AUTO 2 >/dev/null 2>&1
xmg_state_validate 2>/dev/null
t_equals "XMG_BUFFER_AUTO 非 0/1 应校验失败返回 2" "$?" "2"

# 遗留老 state.env：显式写 XMG_BUFFER_SIZE=4 且不含 XMG_BUFFER_AUTO 行
cat > "$XMG_STATE_FILE" <<'EOF'
PROXY_SOCKS_ENABLED=1
PROXY_SOCKS_LISTEN=0.0.0.0
PROXY_SOCKS_PORT=1080
PROXY_SOCKS_USER=alice
PROXY_SOCKS_PASS=supersecret
PROXY_SOCKS_UDP=0
XMG_BUFFER_SIZE=4
XMG_BACKUP_KEEP=5
EOF
xmg_state_load >/dev/null 2>&1
t_equals "遗留老 state.env 加载后 XMG_BUFFER_AUTO 为 0" "$(xmg_state_get XMG_BUFFER_AUTO)" "0"

# 即使在非测试模式、4GB 高配机下，无参 xmg_proxy_apply 也不得篡改遗留 bufferSize=4
MOCK_MEM_TOTAL_KB=4194304 XMG_TEST_MODE=0 XMG_PROXY_NO_RELOAD=1 xmg_proxy_apply >/dev/null 2>&1
t_equals "遗留老配置无参 proxy apply 返回 0" "$?" "0"
t_equals "遗留老配置无参 proxy apply 保持 XMG_BUFFER_SIZE=4" "$(xmg_state_get XMG_BUFFER_SIZE)" "4"
t_equals "遗留老配置无参 proxy apply 保持 XMG_BUFFER_AUTO=0" "$(xmg_state_get XMG_BUFFER_AUTO)" "0"
t_contains "遗留老配置渲染 config.json 保留 bufferSize: 4" "$(cat "$XMG_XRAY_CONFIG")" '"bufferSize": 4'
t_contains "遗留老配置渲染 config.json 跟随保守 connIdle: 180" "$(cat "$XMG_XRAY_CONFIG")" '"connIdle": 180'

# 测试模式 XMG_TEST_MODE=1 下，即使 XMG_BUFFER_AUTO=1，无参 apply 也不得擅自改动 bufferSize
rm -f "$XMG_STATE_FILE"
xmg_state_init >/dev/null 2>&1
MOCK_MEM_TOTAL_KB=4194304 XMG_TEST_MODE=1 xmg_proxy_apply --socks on --socks-port 1080 --socks-user alice --socks-pass supersecret >/dev/null 2>&1
t_equals "XMG_TEST_MODE=1 下无参 bufferSize 保持 16" "$(xmg_state_get XMG_BUFFER_SIZE)" "16"

# 非测试模式新装（XMG_BUFFER_AUTO=1）下，无参 apply 自动随内存升配同步
MOCK_MEM_TOTAL_KB=4194304 XMG_TEST_MODE=0 XMG_PROXY_NO_RELOAD=1 xmg_proxy_apply >/dev/null 2>&1
t_equals "生产模式下 XMG_BUFFER_AUTO=1 自动同步为 512" "$(xmg_state_get XMG_BUFFER_SIZE)" "512"
t_contains "生产模式下渲染 config.json 包含 bufferSize: 512" "$(cat "$XMG_XRAY_CONFIG")" '"bufferSize": 512'

# ============================================================================
# 3. --buffer-size auto / <KB> / 非法值边界测试
# ============================================================================
# 先切回遗留静态状态，验证 --buffer-size auto 可重新启用自适应
xmg_state_set XMG_BUFFER_SIZE 16 >/dev/null 2>&1
xmg_state_set XMG_BUFFER_AUTO 0 >/dev/null 2>&1
MOCK_MEM_TOTAL_KB=4194304 xmg_proxy_apply --buffer-size auto >/dev/null 2>&1
t_equals "proxy apply --buffer-size auto 返回 0" "$?" "0"
t_equals "--buffer-size auto 后 XMG_BUFFER_SIZE 为 512" "$(xmg_state_get XMG_BUFFER_SIZE)" "512"
t_equals "--buffer-size auto 后 XMG_BUFFER_AUTO 为 1" "$(xmg_state_get XMG_BUFFER_AUTO)" "1"
_CFG_AUTO="$(cat "$XMG_XRAY_CONFIG")"
t_contains "--buffer-size auto 写入 config.json bufferSize: 512" "$_CFG_AUTO" '"bufferSize": 512'
t_contains "--buffer-size auto 写入 config.json connIdle: 300" "$_CFG_AUTO" '"connIdle": 300'
t_contains "--buffer-size auto 写入 config.json uplinkOnly: 2" "$_CFG_AUTO" '"uplinkOnly": 2'
t_contains "--buffer-size auto 写入 config.json downlinkOnly: 5" "$_CFG_AUTO" '"downlinkOnly": 5'

xmg_proxy_apply --buffer-size 64 >/dev/null 2>&1
t_equals "proxy apply --buffer-size 64 返回 0" "$?" "0"
t_equals "--buffer-size 64 后 XMG_BUFFER_SIZE 为 64" "$(xmg_state_get XMG_BUFFER_SIZE)" "64"
t_equals "--buffer-size 64 后 XMG_BUFFER_AUTO 为 0" "$(xmg_state_get XMG_BUFFER_AUTO)" "0"
t_contains "--buffer-size 64 写入 config.json bufferSize: 64" "$(cat "$XMG_XRAY_CONFIG")" '"bufferSize": 64'

xmg_proxy_apply --buffer-size 0 >/dev/null 2>&1
t_equals "--buffer-size 0 应返回 2" "$?" "2"
xmg_proxy_apply --buffer-size abc >/dev/null 2>&1
t_equals "--buffer-size abc 应返回 2" "$?" "2"
t_equals "非法 --buffer-size 不污染 XMG_BUFFER_SIZE" "$(xmg_state_get XMG_BUFFER_SIZE)" "64"

# ============================================================================
# 4. 三系统运行时同步 xmg_xray_sync_runtime (Debian systemd / Alpine OpenRC)
# ============================================================================
xmg_proxy_apply --buffer-size auto >/dev/null 2>&1
rm -f "$XMG_SYSTEMD_DIR/xray.service.d/20-xmg.conf" "$XMG_XRAY_OPENRC_SCRIPT"

printf 'MemTotal: 4194304 kB\nMemAvailable: 3145728 kB\n' > "$_TAP_TMP/mi_high"
touch "$XMG_SYSTEMD_DIR/xray.service"
MOCK_OS_ID=debian MOCK_INIT=systemd MOCK_MEM_TOTAL_KB=4194304 MOCK_CPU_CORES=4 \
    XMG_MEMINFO_FILE="$_TAP_TMP/mi_high" xmg_xray_sync_runtime >/dev/null 2>&1
t_equals "Debian/systemd xmg_xray_sync_runtime 返回 0" "$?" "0"
_DEB_DROPIN="$XMG_SYSTEMD_DIR/xray.service.d/20-xmg.conf"
t_assert "Debian/systemd 生成 20-xmg.conf" test -f "$_DEB_DROPIN"
t_contains "20-xmg.conf 包含 GOMEMLIMIT=150MiB" "$(cat "$_DEB_DROPIN")" 'Environment="GOMEMLIMIT=150MiB"'
t_contains "20-xmg.conf 包含 GOMAXPROCS=4" "$(cat "$_DEB_DROPIN")" 'Environment="GOMAXPROCS=4"'
t_equals "Debian/systemd 同步 XMG_BUFFER_SIZE=512" "$(xmg_state_get XMG_BUFFER_SIZE)" "512"
t_contains "Debian/systemd 同步 config.json bufferSize: 512" "$(cat "$XMG_XRAY_CONFIG")" '"bufferSize": 512'

rm -f "$XMG_XRAY_OPENRC_SCRIPT"
printf 'MemTotal: 524288 kB\nMemAvailable: 393216 kB\n' > "$_TAP_TMP/mi_low"
MOCK_OS_ID=alpine MOCK_INIT=openrc MOCK_MEM_TOTAL_KB=524288 MOCK_CPU_CORES=1 \
    XMG_MEMINFO_FILE="$_TAP_TMP/mi_low" xmg_xray_sync_runtime >/dev/null 2>&1
t_equals "Alpine/OpenRC xmg_xray_sync_runtime 返回 0" "$?" "0"
t_assert "Alpine/OpenRC 生成 OpenRC init 脚本" test -f "$XMG_XRAY_OPENRC_SCRIPT"
t_contains "OpenRC init 脚本声明 openrc-run" "$(cat "$XMG_XRAY_OPENRC_SCRIPT")" "#!/sbin/openrc-run"
t_contains "OpenRC init 脚本包含 GOMEMLIMIT=64MiB" "$(cat "$XMG_XRAY_OPENRC_SCRIPT")" "export GOMEMLIMIT=64MiB"
t_contains "OpenRC init 脚本包含 GOMAXPROCS=1" "$(cat "$XMG_XRAY_OPENRC_SCRIPT")" "export GOMAXPROCS=1"
t_equals "Alpine/OpenRC 降配同步 XMG_BUFFER_SIZE=64" "$(xmg_state_get XMG_BUFFER_SIZE)" "64"
t_contains "Alpine/OpenRC 同步 config.json bufferSize: 64" "$(cat "$XMG_XRAY_CONFIG")" '"bufferSize": 64'

# 独立加载 proxy.sh（未预先 source xray.sh）在生产路径下按需加载 xray.sh 且无递归死循环
_LAZY_SUB_DIR="$_TAP_TMP/lazy_sub"
mkdir -p "$_LAZY_SUB_DIR/etc/xray" "$_LAZY_SUB_DIR/log" "$_LAZY_SUB_DIR/backups" "$_LAZY_SUB_DIR/xray" "$_LAZY_SUB_DIR/systemd"
touch "$_LAZY_SUB_DIR/systemd/xray.service"
_LAZY_RES="$(bash -c '
    export XMG_HOME="'"$_LAZY_SUB_DIR"'"
    export XMG_LIB_DIR="'"$TESTS_DIR/../lib"'"
    export XMG_ETC_DIR="$XMG_HOME/etc"
    export XMG_XRAY_STATE_DIR="$XMG_ETC_DIR/xray"
    export XMG_STATE_FILE="$XMG_XRAY_STATE_DIR/state.env"
    export XMG_LOG_DIR="$XMG_HOME/log"
    export XMG_BACKUP_DIR="$XMG_HOME/backups"
    export XMG_XRAY_CONFIG="$XMG_HOME/xray/config.json"
    export XMG_XRAY_BIN="'"$XMG_XRAY_BIN"'"
    export XMG_SYSTEMD_DIR="$XMG_HOME/systemd"
    export XMG_TEST_MODE=0
    export XMG_PROXY_NO_RELOAD=0
    export MOCK_OS_ID=debian MOCK_INIT=systemd MOCK_MEM_TOTAL_KB=4194304 MOCK_CPU_CORES=4
    export XMG_MEMINFO_FILE="'"$_TAP_TMP"'/mi_high"
    export PATH="'"$_TAP_TMP"'/bin:$PATH"
    source "$XMG_LIB_DIR/common.sh"
    source "$XMG_LIB_DIR/os.sh"
    source "$XMG_LIB_DIR/detect.sh"
    source "$XMG_LIB_DIR/state.sh"
    source "$XMG_LIB_DIR/render.sh"
    source "$XMG_LIB_DIR/proxy.sh"
    declare -F xmg_xray_sync_runtime >/dev/null 2>&1 && { echo "PRELOADED"; exit 1; }
    xmg_is_root() { return 0; }
    xmg_svc_restart_verified() { return 0; }
    xmg_proxy_apply --socks on --socks-port 1080 --socks-user alice --socks-pass supersecret --buffer-size auto >/dev/null 2>&1 || exit 2
    declare -F xmg_xray_sync_runtime >/dev/null 2>&1 || { echo "NOT_LAZY_LOADED"; exit 3; }
    [ -f "$XMG_SYSTEMD_DIR/xray.service.d/20-xmg.conf" ] || { echo "NO_DROPIN"; exit 4; }
    echo "LAZY_OK:$(xmg_state_get XMG_BUFFER_SIZE)"
' 2>/dev/null || true)"
t_equals "proxy.sh 生产路径按需加载 xray.sh 并同步 drop-in 与 bufferSize" "$_LAZY_RES" "LAZY_OK:512"

# 无托管入站时，xmg_xray_sync_runtime 不得覆写用户自定义 config.json
xmg_state_set PROXY_SOCKS_ENABLED 0 >/dev/null 2>&1
printf '{"custom":"keep-me"}\n' > "$XMG_XRAY_CONFIG"
MOCK_OS_ID=debian MOCK_INIT=systemd MOCK_MEM_TOTAL_KB=4194304 MOCK_CPU_CORES=4 \
    XMG_MEMINFO_FILE="$_TAP_TMP/mi_high" xmg_xray_sync_runtime >/dev/null 2>&1
t_contains "无托管入站时保留现网自定义 config.json" "$(cat "$XMG_XRAY_CONFIG")" '"custom":"keep-me"'
t_equals "无托管入站但 XMG_BUFFER_AUTO=1 时仍同步 state XMG_BUFFER_SIZE=512" "$(xmg_state_get XMG_BUFFER_SIZE)" "512"

# ============================================================================
# 5. Doctor bufferSize 漂移提示（仅提示，不触发 CRITICAL）
# ============================================================================
xmg_state_set XMG_BUFFER_SIZE 16 >/dev/null 2>&1
_DOC_DRIFT_RC=0
_DOC_DRIFT_OUT="$(MOCK_VIRT=kvm MOCK_MEM_TOTAL_KB=4194304 MOCK_CPU_CORES=4 \
    MOCK_NET_IPV4=1 MOCK_NET_IPV6=1 MOCK_NET_NAT=0 MOCK_NET_NAT64=0 \
    MOCK_XRAY_VERSION="Xray 26.9.30" MOCK_XRAY_STATUS="running" \
    MOCK_XRAY_CONFIG_VALID=1 MOCK_GOMEMLIMIT="150MiB" MOCK_GOMAXPROCS=4 \
    MOCK_CERT_STATUS="未配置" MOCK_DOH_LATENCY="20ms (优秀)" \
    XMG_MEMINFO_FILE="$_TAP_TMP/mi_high" xmg_doctor_run --dry-run 2>&1)" || _DOC_DRIFT_RC=$?
t_equals "bufferSize 漂移时 doctor 返回 0（不升格为 CRITICAL）" "$_DOC_DRIFT_RC" "0"
t_contains "bufferSize 漂移时输出 [提示]" "$_DOC_DRIFT_OUT" "[提示]"
t_contains "bufferSize 漂移提示包含当前值 bufferSize=16" "$_DOC_DRIFT_OUT" "bufferSize=16"
t_contains "bufferSize 漂移提示包含推荐值 512" "$_DOC_DRIFT_OUT" "512"
t_contains "bufferSize 漂移提示包含同步命令" "$_DOC_DRIFT_OUT" "--buffer-size auto"

xmg_state_set XMG_BUFFER_SIZE 512 >/dev/null 2>&1
_DOC_OK_OUT="$(MOCK_VIRT=kvm MOCK_MEM_TOTAL_KB=4194304 MOCK_CPU_CORES=4 \
    MOCK_NET_IPV4=1 MOCK_NET_IPV6=1 MOCK_NET_NAT=0 MOCK_NET_NAT64=0 \
    MOCK_XRAY_VERSION="Xray 26.9.30" MOCK_XRAY_STATUS="running" \
    MOCK_XRAY_CONFIG_VALID=1 MOCK_GOMEMLIMIT="150MiB" MOCK_GOMAXPROCS=4 \
    MOCK_CERT_STATUS="未配置" MOCK_DOH_LATENCY="20ms (优秀)" \
    XMG_MEMINFO_FILE="$_TAP_TMP/mi_high" xmg_doctor_run --dry-run 2>&1)"
t_not_contains "bufferSize 与机型一致时不输出漂移提示" "$_DOC_OK_OUT" "bufferSize="

# ============================================================================
# 环境清理与恢复（避免污染 run.sh 后续用例）
# ============================================================================
export PATH="$_TAP_SAVED_PATH"
[ -n "$_TAP_HAS_HOME" ] && export XMG_HOME="$_TAP_SAVED_HOME" || unset XMG_HOME
[ -n "$_TAP_HAS_LIB" ] && export XMG_LIB_DIR="$_TAP_SAVED_LIB" || unset XMG_LIB_DIR
[ -n "$_TAP_HAS_ETC" ] && export XMG_ETC_DIR="$_TAP_SAVED_ETC" || unset XMG_ETC_DIR
[ -n "$_TAP_HAS_STATE_DIR" ] && export XMG_XRAY_STATE_DIR="$_TAP_SAVED_STATE_DIR" || unset XMG_XRAY_STATE_DIR
[ -n "$_TAP_HAS_STATE_FILE" ] && export XMG_STATE_FILE="$_TAP_SAVED_STATE_FILE" || unset XMG_STATE_FILE
[ -n "$_TAP_HAS_LOG_DIR" ] && export XMG_LOG_DIR="$_TAP_SAVED_LOG_DIR" || unset XMG_LOG_DIR
[ -n "$_TAP_HAS_BACKUP_DIR" ] && export XMG_BACKUP_DIR="$_TAP_SAVED_BACKUP_DIR" || unset XMG_BACKUP_DIR
[ -n "$_TAP_HAS_XRAY_CONFIG" ] && export XMG_XRAY_CONFIG="$_TAP_SAVED_XRAY_CONFIG" || unset XMG_XRAY_CONFIG
[ -n "$_TAP_HAS_XRAY_BIN" ] && export XMG_XRAY_BIN="$_TAP_SAVED_XRAY_BIN" || unset XMG_XRAY_BIN
[ -n "$_TAP_HAS_CFG_CMD" ] && export XMG_XRAY_CONFIG_TESTCMD="$_TAP_SAVED_CFG_CMD" || unset XMG_XRAY_CONFIG_TESTCMD
[ -n "$_TAP_HAS_RELOAD_CMD" ] && export XMG_XRAY_RELOAD_TESTCMD="$_TAP_SAVED_RELOAD_CMD" || unset XMG_XRAY_RELOAD_TESTCMD
[ -n "$_TAP_HAS_TEST_MODE" ] && export XMG_TEST_MODE="$_TAP_SAVED_TEST_MODE" || unset XMG_TEST_MODE
[ -n "$_TAP_HAS_NO_RELOAD" ] && export XMG_PROXY_NO_RELOAD="$_TAP_SAVED_NO_RELOAD" || unset XMG_PROXY_NO_RELOAD
[ -n "$_TAP_HAS_SYS_DIR" ] && export XMG_SYSTEMD_DIR="$_TAP_SAVED_SYS_DIR" || unset XMG_SYSTEMD_DIR
[ -n "$_TAP_HAS_INITD_DIR" ] && export XMG_INITD_DIR="$_TAP_SAVED_INITD_DIR" || unset XMG_INITD_DIR
[ -n "$_TAP_HAS_OPENRC" ] && export XMG_XRAY_OPENRC_SCRIPT="$_TAP_SAVED_OPENRC" || unset XMG_XRAY_OPENRC_SCRIPT
[ -n "$_TAP_HAS_MEMINFO" ] && export XMG_MEMINFO_FILE="$_TAP_SAVED_MEMINFO" || unset XMG_MEMINFO_FILE
[ -n "$_TAP_HAS_CG_ROOT" ] && export XMG_CGROUP_ROOT="$_TAP_SAVED_CG_ROOT" || unset XMG_CGROUP_ROOT
[ -n "$_TAP_HAS_PROC_CG" ] && export XMG_PROC_CGROUP_FILE="$_TAP_SAVED_PROC_CG" || unset XMG_PROC_CGROUP_FILE
[ -n "$_TAP_HAS_CG_MAX" ] && export XMG_CGROUP_MEMORY_MAX="$_TAP_SAVED_CG_MAX" || unset XMG_CGROUP_MEMORY_MAX
[ -n "$_TAP_HAS_CG_LIMIT" ] && export XMG_CGROUP_MEMORY_LIMIT="$_TAP_SAVED_CG_LIMIT" || unset XMG_CGROUP_MEMORY_LIMIT
[ -n "$_TAP_HAS_NET_V4" ] && export XMG_NET_IPV4="$_TAP_SAVED_NET_V4" || unset XMG_NET_IPV4
[ -n "$_TAP_HAS_NET_V6" ] && export XMG_NET_IPV6="$_TAP_SAVED_NET_V6" || unset XMG_NET_IPV6
unset _TAP_HAS_HOME _TAP_HAS_LIB _TAP_HAS_ETC _TAP_HAS_STATE_DIR _TAP_HAS_STATE_FILE
unset _TAP_HAS_LOG_DIR _TAP_HAS_BACKUP_DIR _TAP_HAS_XRAY_CONFIG _TAP_HAS_XRAY_BIN
unset _TAP_HAS_CFG_CMD _TAP_HAS_RELOAD_CMD _TAP_HAS_TEST_MODE _TAP_HAS_NO_RELOAD
unset _TAP_HAS_SYS_DIR _TAP_HAS_INITD_DIR _TAP_HAS_OPENRC _TAP_HAS_MEMINFO
unset _TAP_HAS_CG_ROOT _TAP_HAS_PROC_CG _TAP_HAS_CG_MAX _TAP_HAS_CG_LIMIT _TAP_HAS_NET_V4 _TAP_HAS_NET_V6
unset _TAP_SAVED_HOME _TAP_SAVED_LIB _TAP_SAVED_ETC _TAP_SAVED_STATE_DIR _TAP_SAVED_STATE_FILE
unset _TAP_SAVED_LOG_DIR _TAP_SAVED_BACKUP_DIR _TAP_SAVED_XRAY_CONFIG _TAP_SAVED_XRAY_BIN
unset _TAP_SAVED_CFG_CMD _TAP_SAVED_RELOAD_CMD _TAP_SAVED_TEST_MODE _TAP_SAVED_NO_RELOAD
unset _TAP_SAVED_SYS_DIR _TAP_SAVED_INITD_DIR _TAP_SAVED_OPENRC _TAP_SAVED_MEMINFO
unset _TAP_SAVED_CG_ROOT _TAP_SAVED_PROC_CG _TAP_SAVED_CG_MAX _TAP_SAVED_CG_LIMIT _TAP_SAVED_NET_V4 _TAP_SAVED_NET_V6 _TAP_SAVED_PATH
unset _CFG_AUTO _DEB_DROPIN _DOC_DRIFT_RC _DOC_DRIFT_OUT _DOC_OK_OUT _LAZY_SUB_DIR _LAZY_RES
XMG_STATE=()
