#!/usr/bin/env bash
# coding: utf-8
#
# acceptance.sh - XMG 跨发行版验收脚本
#
# 设计原则：不为某个发行版写专用断言。脚本启动时自行探测
#   发行版家族 / init 系统 / 包管理器 / 防火墙后端，
# 然后按探测结果选择对应的断言分支，同一套流程覆盖：
#   Debian 11/12、Ubuntu 20.04+、Alpine 3.16+，以及任意 systemd 或 OpenRC 系统
#
# 用法（在目标机器上执行，需要 root）：
#   bash tests/acceptance.sh                 # 真实安装 / 调优 / 卸载，跳过防火墙启用
#   bash tests/acceptance.sh --with-firewall # 额外验证防火墙启用（可能影响 SSH，先在快照机跑）
#   bash tests/acceptance.sh --skip-core     # 仅跳过内核下载，其余系统变更照常执行
#   bash tests/acceptance.sh --keep          # 保留安装现场；临时日志仍自动清理
#   bash tests/acceptance.sh --selftest      # 仅验证脚本 helper；无需 root，不改系统
#
# 说明：
#   - 会真实安装 / 调优 / 卸载，请只在一次性 VPS 或快照上执行
#   - 前置能力不可用时输出 SKIP；已执行操作失败必须计入 FAIL
#   - 可用 ACCEPT_VLESS_ENCRYPTION/ACCEPT_VLESS_DECRYPTION 提供 vlessenc 配对值
#   - 可用 ACCEPT_REALITY_SNI 指定验真目标（默认 www.microsoft.com）
#

unset BASH_ENV ENV 2>/dev/null || true
set -uo pipefail

SKIP_CORE=0
KEEP=0
WITH_FW=0
HELPER_SELFTEST=0
for arg in "$@"; do
    case "$arg" in
        --selftest)      HELPER_SELFTEST=1 ;;
        --skip-core)     SKIP_CORE=1 ;;
        --keep)          KEEP=1 ;;
        --with-firewall) WITH_FW=1 ;;
        -h|--help)       sed -n '2,26p' "$0"; exit 0 ;;
        *) echo "未知参数: $arg" >&2; exit 2 ;;
    esac
done

if [ -t 1 ]; then
    c_g=$'\033[32m'; c_r=$'\033[31m'; c_y=$'\033[33m'; c_0=$'\033[0m'
else
    c_g=''; c_r=''; c_y=''; c_0=''
fi

PASS=0; FAIL=0; SKIP=0
ok()   { PASS=$((PASS+1)); printf '%s[PASS]%s %s\n' "$c_g" "$c_0" "$*"; }
bad()  { FAIL=$((FAIL+1)); printf '%s[FAIL]%s %s\n' "$c_r" "$c_0" "$*"; }
skip() { SKIP=$((SKIP+1)); printf '%s[SKIP]%s %s\n' "$c_y" "$c_0" "$*"; }
section() { printf '\n=== %s ===\n' "$*"; }

# 单命令直接保留参数边界；旧复合检查使用显式单字符串 Bash 命令。
chk() {
    local desc="$1"; shift
    local rc=0
    if [ "$#" -eq 1 ]; then
        bash --noprofile --norc -o pipefail -c "$1" >/dev/null 2>&1 || rc=$?
    else
        "$@" >/dev/null 2>&1 || rc=$?
    fi
    if [ "$rc" -eq 0 ]; then ok "$desc"; else bad "$desc (rc=$rc)"; fi
}
chk_not() {
    local desc="$1"; shift
    if bash --noprofile --norc -o pipefail -c "$*" >/dev/null 2>&1; then bad "$desc"; else ok "$desc"; fi
}

# 只看本地地址和 socket 状态：TCP LISTEN=0A，UDP 已绑定=07。
# /proc 根可注入 fixture，selftest 不读写真实 socket。
socket_bound() {
    local protocol="$1" port="$2" proc_dir="${3:-/proc/net}" family="${4:-any}"
    local want="0A" port_hex="" file="" sl="" local_addr="" remote_addr="" state="" tail=""
    case "$protocol" in tcp) ;; udp) want="07" ;; *) return 2 ;; esac
    [[ "$port" =~ ^[0-9]+$ ]] && [ "${#port}" -le 5 ] || return 2
    port=$((10#$port))
    [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || return 2
    printf -v port_hex '%04X' "$port"
    local -a files=()
    case "$family" in
        4) files=("$proc_dir/$protocol") ;;
        6) files=("$proc_dir/${protocol}6") ;;
        any) files=("$proc_dir/$protocol" "$proc_dir/${protocol}6") ;;
        *) return 2 ;;
    esac
    for file in "${files[@]}"; do
        [ -r "$file" ] || continue
        while read -r sl local_addr remote_addr state tail; do
            if [[ "${local_addr##*:}" == "$port_hex" && "$state" == "$want" ]]; then return 0; fi
        done < "$file"
    done
    return 1
}

_accept_cleanup() {
    local rc=$?
    trap - EXIT
    if [ -n "${ACCEPT_TMP:-}" ]; then rm -rf -- "$ACCEPT_TMP"; fi
    exit "$rc"
}

_accept_helper_selftest() {
    local fixtures="" label=""
    fixtures="$(mktemp -d "${TMPDIR:-/tmp}/xmg-accept-selftest.XXXXXX")" || return 1
    ACCEPT_TMP="$fixtures"
    trap _accept_cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    printf '0: 0100007F:0438 00000000:0000 0A rest\n' > "$fixtures/tcp"
    printf '0: 00000000000000000000000000000000:20FB 00000000:0000 0A rest\n' > "$fixtures/tcp6"
    printf '0: 00000000:20FC 00000000:0000 07 rest\n' > "$fixtures/udp"
    printf '0: 00000000000000000000000000000000:20FD 00000000:0000 07 rest\n' > "$fixtures/udp6"
    for label in 'tcp 1080' 'tcp 8443' 'udp 8444' 'udp 8445'; do
        if socket_bound ${label} "$fixtures"; then ok "$label"; else bad "$label"; fi
    done
    printf '0: 0100007F:0438 00000000:0000 01 rest\n0: 0100007F:1234 0100007F:0438 0A rest\n' > "$fixtures/tcp"
    if socket_bound tcp 1080 "$fixtures"; then bad 'TCP 排除 ESTABLISHED/远端端口'; else ok 'TCP 排除 ESTABLISHED/远端端口'; fi
    printf '0: 00000000:20FC 00000000:0000 01 rest\n' > "$fixtures/udp"
    if socket_bound udp 8444 "$fixtures"; then bad 'UDP 排除错误状态'; else ok 'UDP 排除错误状态'; fi
    printf 'PASS=%d FAIL=%d\n' "$PASS" "$FAIL"
    [ "$FAIL" -eq 0 ]
}

if [ "$HELPER_SELFTEST" -eq 1 ]; then
    _accept_helper_selftest
    exit $?
fi

# ================================================================
# 环境探测（脚本自带，同时用于校验 XMG 的识别结果）
# ================================================================
OS_ID="unknown"; OS_LIKE=""; OS_PRETTY="unknown"
if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_ID="${ID:-unknown}"
    OS_LIKE="${ID_LIKE:-}"
    OS_PRETTY="${PRETTY_NAME:-$OS_ID}"
fi

case "$OS_ID" in
    debian|ubuntu|raspbian|linuxmint|devuan|armbian|kali) EXP_FAMILY=debian ;;
    alpine)                                              EXP_FAMILY=alpine ;;
    rhel|centos|rocky|almalinux|fedora|ol|amzn)           EXP_FAMILY=rhel ;;
    arch|manjaro)                                        EXP_FAMILY=arch ;;
    opensuse*|sles)                                      EXP_FAMILY=suse ;;
    *) EXP_FAMILY=unknown ;;
esac

if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then
    INIT=systemd
elif command -v rc-service >/dev/null 2>&1 && command -v rc-update >/dev/null 2>&1; then
    INIT=openrc
elif command -v service >/dev/null 2>&1; then
    INIT=sysvinit
else
    INIT=none
fi

if command -v apk >/dev/null 2>&1; then PKG=apk
elif command -v apt-get >/dev/null 2>&1; then PKG=apt
elif command -v dnf >/dev/null 2>&1; then PKG=dnf
elif command -v yum >/dev/null 2>&1; then PKG=yum
elif command -v pacman >/dev/null 2>&1; then PKG=pacman
elif command -v zypper >/dev/null 2>&1; then PKG=zypper
else PKG=none; fi

if command -v ufw >/dev/null 2>&1; then FW=ufw
elif command -v iptables >/dev/null 2>&1; then FW=iptables
else FW=none; fi

svc_active() {
    case "$INIT" in
        systemd) systemctl is-active --quiet "$1" ;;
        openrc)  rc-service "$1" status >/dev/null 2>&1 ;;
        sysvinit) service "$1" status >/dev/null 2>&1 ;;
        *) return 1 ;;
    esac
}

svc_enabled() {
    case "$INIT" in
        systemd) systemctl is-enabled --quiet "$1" 2>/dev/null ;;
        openrc)  rc-update show 2>/dev/null | grep -qw "$1" ;;
        sysvinit) return 0 ;;
        *) return 1 ;;
    esac
}

pkg_install() {
    case "$PKG" in
        apk)    apk add --no-cache "$@" ;;
        apt)    DEBIAN_FRONTEND=noninteractive apt-get install -y "$@" ;;
        dnf)    dnf install -y "$@" ;;
        yum)    yum install -y "$@" ;;
        pacman) pacman -Sy --noconfirm "$@" ;;
        zypper) zypper --non-interactive install "$@" ;;
        *) return 1 ;;
    esac
}

# 自动回答交互式确认
# 必须关掉 pipefail：yes 在命令退出后会收到 SIGPIPE(141)，否则整条管道恒为失败
run_yes() {
    ( set +o pipefail; yes 2>/dev/null | "$@" )
}

# ================================================================
section "0. 前置检查"
echo "    发行版 : $OS_PRETTY  (id=$OS_ID, family=$EXP_FAMILY)"
echo "    init   : $INIT"
echo "    包管理 : $PKG"
echo "    防火墙 : $FW"
echo

chk "以 root 运行" '[ "$(id -u)" -eq 0 ]'

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
chk "找到 XMG 源码" "[ -f '$REPO_DIR/install.sh' ] && [ -d '$REPO_DIR/lib' ]"

if [ "$(id -u)" -ne 0 ] || [ ! -f "$REPO_DIR/install.sh" ]; then
    echo "前置条件不满足，终止" >&2
    exit 2
fi

if [ -e /opt/xmg ] || [ -e /usr/local/bin/xmg ] || [ -L /usr/local/bin/xmg ]; then
    printf '拒绝覆盖已有安装；请在空白的一次性 VPS/快照运行验收。\n' >&2
    exit 2
fi
umask 077
ACCEPT_TMP="$(mktemp -d "${TMPDIR:-/tmp}/xmg-acceptance.XXXXXX")" || exit 2
trap _accept_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# 关键变更保留退出码；日志仅存放在受限临时目录，退出时清理。
run_logged() {
    local name="$1" desc="$2"; shift 2
    local rc=0
    "$@" > "$ACCEPT_TMP/$name.log" 2>&1 || rc=$?
    if [ "$rc" -eq 0 ]; then
        ok "$desc"
        return 0
    fi
    bad "$desc (rc=$rc)"
    # 不打印含密钥的 vlessenc、导出或配置日志。
    tail -20 "$ACCEPT_TMP/$name.log"
    return "$rc"
}

# 脚本自身依赖
for tool in curl bash; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        printf '安装脚本依赖 %s ...\n' "$tool"
        pkg_install "$tool" >/dev/null 2>&1 || true
    fi
done

have_net=0
if curl -fsSL --connect-timeout 5 --max-time 10 https://api.github.com/ >/dev/null 2>&1; then
    have_net=1; ok "外网可达"
else
    skip "外网不可达，下载类步骤将跳过"
fi

# ================================================================
section "1. 安装与入口"

if ! run_logged install "install.sh 执行成功" bash "$REPO_DIR/install.sh"; then exit 1; fi

chk "命令入口可用" "command -v xmg"
chk "核心模块齐全" "[ -f /opt/xmg/lib/os.sh ] && [ -f /opt/xmg/lib/common.sh ]"
chk "xmg version 可执行" "xmg version"
chk "清单模块全部落盘" '[ "$(grep -c "^lib/" /opt/xmg/xmg.files)" -ge 18 ] && [ -f /opt/xmg/lib/os.sh ]'

# ================================================================
section "2. 环境识别一致性（XMG vs 脚本独立探测）"

os_out="$(xmg os 2>&1)"
os_rc=$?
if [ "$os_rc" -eq 0 ]; then ok "xmg os 退出码"; else bad "xmg os rc=$os_rc"; fi
printf '%s\n' "$os_out" | sed 's/^/    /'

# 用正则而非固定空格匹配，避免输出格式微调导致误判
if printf '%s' "$os_out" | grep -qE "\(family=${EXP_FAMILY}[,)]"; then
    ok "家族识别一致: $EXP_FAMILY"
else
    bad "家族识别不一致，期望 $EXP_FAMILY"
fi
if printf '%s' "$os_out" | grep -qE "^Init[[:space:]]*:[[:space:]]*${INIT}\$"; then
    ok "init 识别一致: $INIT"
else
    bad "init 识别不一致，期望 $INIT"
fi
if printf '%s' "$os_out" | grep -qE "包管理[[:space:]]*:[[:space:]]*${PKG}\$"; then
    ok "包管理器识别一致: $PKG"
else
    bad "包管理器识别不一致，期望 $PKG"
fi

# doctor 在缺服务/缺证书等场景会返回非 0，这里只校验卡片能正常产出
doc_out="$(xmg doctor --dry-run 2>&1 || true)"
if printf '%s' "$doc_out" | grep -q '\[环境\]'; then
    ok "doctor 输出正常"
else
    bad "doctor 未输出诊断卡片"
fi
chk "detect status 可运行" "xmg detect status"

# ================================================================
section "3. 内核安装与服务注册"

if [ "$SKIP_CORE" -eq 1 ]; then
    skip "--skip-core，跳过内核安装"
elif [ "$have_net" -eq 0 ]; then
    skip "无外网，跳过内核安装"
else
    run_logged core "xmg core install" xmg core install || true

    chk "xray 二进制就位" "[ -x /usr/local/bin/xray ]"
    chk "内核版本可读" "xmg core version"

    case "$INIT" in
        systemd)
            chk "systemd unit 已注册" \
                "[ -f /etc/systemd/system/xray.service ] || [ -f /lib/systemd/system/xray.service ]"
            chk "drop-in 注入 GOMEMLIMIT" \
                "grep -q 'GOMEMLIMIT=' /etc/systemd/system/xray.service.d/20-xmg.conf"
            chk "已设置开机自启" "systemctl is-enabled xray"
            ;;
        openrc)
            chk "OpenRC 脚本已生成" "[ -f /etc/init.d/xray ]"
            chk "脚本含 GOMEMLIMIT" "grep -q 'GOMEMLIMIT=' /etc/init.d/xray"
            chk "脚本含 rc_ulimit" "grep -q 'rc_ulimit' /etc/init.d/xray"
            chk "已加入运行级" "rc-update show | grep -w xray >/dev/null"
            ;;
        *)
            skip "init=$INIT，跳过服务注册断言"
            ;;
    esac
fi

# ================================================================
section "4. 代理配置闭环"

if [ ! -x /usr/local/bin/xray ]; then
    skip "未安装内核，跳过代理配置"
else
    run_logged socks 'SOCKS5 TCP/UDP apply' xmg proxy apply --socks on --socks-port 1080 \
        --socks-user testu --socks-pass testpass123 --socks-udp on || true
    chk '配置文件已生成' test -s /opt/xmg/xray/config.json
    chk '配置校验通过' xmg xray validate
    chk 'proxy status 可读' xmg proxy status
    if [ "$INIT" != none ]; then
        if svc_active xray; then ok '服务处于运行态'; else bad '服务未运行'; fi
    fi
    chk '1080 TCP LISTEN（IPv4 或 IPv6）' socket_bound tcp 1080
    chk '1080 UDP 已绑定（IPv4 或 IPv6）' socket_bound udp 1080

    # 不伪造 VLESS 密钥；由内核生成配对值，或使用调用者提供的真实配对值。
    v_encryption="${ACCEPT_VLESS_ENCRYPTION:-}"
    v_decryption="${ACCEPT_VLESS_DECRYPTION:-}"
    if [ -z "$v_encryption" ] && [ -z "$v_decryption" ]; then
        if /usr/local/bin/xray vlessenc > "$ACCEPT_TMP/vlessenc.log" 2>&1; then
            while IFS= read -r v_line; do
                case "${v_line,,}" in
                    *decryption:*) v_decryption="${v_line#*:}" ;;
                    *encryption:*) v_encryption="${v_line#*:}" ;;
                esac
            done < "$ACCEPT_TMP/vlessenc.log"
            v_encryption="${v_encryption//[[:space:]]/}"
            v_decryption="${v_decryption//[[:space:]]/}"
        else
            bad 'xray vlessenc 生成失败'
        fi
    fi
    if [ -n "$v_encryption" ] && [ -n "$v_decryption" ] && [ "$v_encryption" != "$v_decryption" ]; then
        if command -v openssl >/dev/null 2>&1 && openssl req -x509 -newkey rsa:2048 -nodes \
            -keyout "$ACCEPT_TMP/vless.key" -out "$ACCEPT_TMP/vless.crt" -days 1 \
            -subj '/CN=acceptance.example.com' > "$ACCEPT_TMP/cert.log" 2>&1; then
            mkdir -p /opt/xmg/etc/xray/acceptance || exit 1
            chmod 700 /opt/xmg/etc/xray/acceptance || exit 1
            cp "$ACCEPT_TMP/vless.crt" /opt/xmg/etc/xray/acceptance/vless.crt || exit 1
            cp "$ACCEPT_TMP/vless.key" /opt/xmg/etc/xray/acceptance/vless.key || exit 1
            chmod 600 /opt/xmg/etc/xray/acceptance/vless.* || exit 1
            run_logged vless 'VLESS Encryption + Vision + XHTTP/TLS apply'  xmg proxy apply \
                --vless on --vless-port 18443 --vless-domain acceptance.example.com \
                --vless-encryption "$v_encryption" --vless-decryption "$v_decryption" \
                --vless-cert-source user --vless-cert-file /opt/xmg/etc/xray/acceptance/vless.crt \
                --vless-key-file /opt/xmg/etc/xray/acceptance/vless.key || true
            chk 'VLESS 内核配置验证' xmg xray validate
            chk 'VLESS Encryption/Vision/TLS 字段' jq -e --arg dec "$v_decryption" \
                '.inbounds[] | select(.tag == "inbound-vless") | .settings.decryption == $dec and (.settings.users // .settings.clients)[0].flow == "xtls-rprx-vision" and .streamSettings.network == "xhttp" and .streamSettings.security == "tls"' /opt/xmg/xray/config.json
            chk '18443 VLESS TCP LISTEN' socket_bound tcp 18443
            chk 'VLESS 链接导出' xmg proxy link vless
        else
            bad '生成验收 TLS 证书失败'
        fi
    else
        bad 'VLESS 缺少有效 encryption/decryption 配对值（可通过 ACCEPT_VLESS_* 指定）'
    fi

    run_logged reality 'REALITY apply' xmg proxy apply --reality on --reality-port 18444 \
        --reality-sni "${ACCEPT_REALITY_SNI:-www.microsoft.com}" || true
    chk 'REALITY 内核配置验证' xmg xray validate
    chk 'REALITY 字段及免证书结构' jq -e \
        '.inbounds[] | select(.tag == "inbound-reality") | .streamSettings.security == "reality" and (.streamSettings.realitySettings.privateKey | length > 0) and (.streamSettings.realitySettings.shortIds | length > 0) and (.streamSettings | has("tlsSettings") | not)' /opt/xmg/xray/config.json
    chk '18444 REALITY TCP LISTEN' socket_bound tcp 18444
    chk 'REALITY 链接导出' xmg proxy link reality

    ss_password="$(openssl rand -base64 16 2>/dev/null)"
    if [ -n "$ss_password" ]; then
        run_logged ss2022 'SS2022 apply' xmg proxy apply --ss2022 on --ss2022-port 18388 \
            --ss2022-password "$ss_password" || true
        chk 'SS2022 内核配置验证' xmg xray validate
        chk 'SS2022 method/password/sniffing' jq -e --arg password "$ss_password" \
            '.inbounds[] | select(.tag == "inbound-ss2022") | .settings.method == "2022-blake3-aes-128-gcm" and .settings.password == $password and .sniffing.enabled == true' /opt/xmg/xray/config.json
        chk '18388 SS2022 TCP LISTEN' socket_bound tcp 18388
        chk '18388 SS2022 UDP 已绑定' socket_bound udp 18388
        chk 'SS2022 链接导出' xmg proxy link ss2022
    else
        bad '生成 SS2022 16 字节密钥失败'
    fi
    # 显式 IPv6 绑定能力验证；不把存在空 if_inet6 文件等同于可用 IPv6。
    if [ -r /proc/net/if_inet6 ] && grep -q '[^[:space:]]' /proc/net/if_inet6 && [ -r /proc/net/tcp6 ]; then
        run_logged socks6 'SOCKS5 IPv6 apply' xmg proxy apply --socks-listen :: || true
        chk '1080 IPv6 TCP LISTEN' socket_bound tcp 1080 /proc/net 6
        chk '1080 IPv6 UDP 已绑定' socket_bound udp 1080 /proc/net 6
    else
        skip 'IPv6 未启用，跳过 IPv6 绑定检查'
    fi
    chk 'xmg selftest（失败退出码不得被吞）' xmg selftest
    chk 'xmg selftest -q' xmg selftest -q

fi

# ================================================================
section "5. 防火墙（后端: $FW）"

chk "firewall status 可运行" "xmg firewall status"

case "$FW" in
    ufw)
        # Debian 默认不预装 ufw，先走 XMG 自己的安装路径
        if ! command -v ufw >/dev/null 2>&1; then
            run_logged fw-install "防火墙安装" run_yes xmg firewall install || true
        fi
        # ufw status 的输出里不含 "ufw" 字样，用状态行判断
        chk "ufw 可用" "ufw status 2>/dev/null | grep -qi 'Status:'"
        if [ "$WITH_FW" -eq 1 ]; then
            run_logged fw-enable "防火墙启用" run_yes xmg firewall enable || true
            chk "UFW 已启用" "ufw status | grep -q 'Status: active'"
            chk "22/tcp 已放行" "ufw status | grep -q '22/tcp'"
            chk "IPV6 未被禁用" "! grep -qiE '^[[:space:]]*IPV6=[[:space:]]*no' /etc/default/ufw"
            run_logged fw-disable "防火墙禁用" run_yes xmg firewall disable || true
        else
            skip "未指定 --with-firewall，跳过启用（避免影响 SSH）"
        fi
        ;;
    iptables)
        if ! command -v iptables >/dev/null 2>&1; then
            run_logged fw-install "防火墙安装" run_yes xmg firewall install || true
        fi
        chk "后端识别为 iptables" "xmg firewall status 2>&1 | grep -qi iptables"
        run_logged fw-allow "防火墙放行" xmg firewall allow || true
        chk "放行列表已写入" "[ -s /opt/xmg/etc/firewall/allow.list ]"
        chk "放行列表含 22/tcp" "grep -qx '22/tcp' /opt/xmg/etc/firewall/allow.list"

        if [ "$WITH_FW" -eq 1 ]; then
            run_logged fw-enable "防火墙启用" run_yes xmg firewall enable || true
            if iptables -S XMG-IN >/dev/null 2>&1; then
                ok "XMG-IN 链已创建"
                chk "链末尾为 DROP" "iptables -S XMG-IN | tail -1 | grep -q -- '-j DROP'"
                chk "已挂载到 INPUT" "iptables -S INPUT | grep -q -- '-j XMG-IN'"
                chk "放行规则存在" "iptables -S XMG-IN | grep -q -- '--dport 22'"
                case "$INIT" in
                    systemd)
                        chk 'systemd 防火墙重放 unit' test -f /etc/systemd/system/xmg-firewall.service
                        chk 'systemd 防火墙开机自启' systemctl is-enabled xmg-firewall
                        ;;
                    openrc)
                        chk 'OpenRC 防火墙重放脚本' test -x /etc/init.d/xmg-firewall
                        chk 'OpenRC 防火墙运行级' svc_enabled xmg-firewall
                        ;;
                    *) skip "init=$INIT，不支持开机重放断言" ;;
                esac

                if [ -r /proc/net/if_inet6 ] && grep -q '[^[:space:]]' /proc/net/if_inet6; then
                    chk "IPv6 链已创建" "ip6tables -S XMG-IN"
                    chk "IPv6 放通 NDP" "ip6tables -S XMG-IN | grep -q -- '--icmpv6-type 135'"
                    chk "IPv6 放通 DHCPv6" "ip6tables -S XMG-IN | grep -q -- '--dport 546'"
                else
                    skip "主机未启用 IPv6，跳过双栈断言"
                fi

                run_logged fw-disable "防火墙禁用" run_yes xmg firewall disable || true
                chk_not "禁用后链已摘除" "iptables -S XMG-IN"
            else
                bad "XMG-IN 链未创建（见本次 fw-enable.log）"
                tail -10 "$ACCEPT_TMP/fw-enable.log"
            fi
        else
            skip "未指定 --with-firewall，跳过启用"
        fi
        ;;
    *)
        skip "未检测到受支持的防火墙后端"
        ;;
esac

# ================================================================
section "6. 调优与持久化"

if run_yes xmg tune bbr >"$ACCEPT_TMP/bbr.log" 2>&1; then
    ok "tune bbr 执行完成"
    chk "BBR 配置已落盘" "[ -f /etc/sysctl.d/99-xmg-bbr.conf ]"
else
    bad "tune bbr 失败；请检查 $ACCEPT_TMP/bbr.log"
fi

run_logged net "tune net" run_yes xmg tune net || true
chk "网络调优配置已落盘" "[ -f /etc/sysctl.d/99-xmg-tune.conf ]"
chk "limits 配置已落盘" "[ -f /etc/security/limits.d/99-xmg-nofile.conf ]"

case "$INIT" in
    systemd)
        chk "systemd DefaultLimitNOFILE 已写入" \
            "[ -f /etc/systemd/system.conf.d/99-xmg-limits.conf ]"
        skip "systemd 环境不写 /etc/sysctl.conf（由 sysctl.d 自动加载）"
        ;;
    *)
        chk "sysctl.conf 已同步标记块" "grep -q '# >>> xmg:' /etc/sysctl.conf"
        chk "标记块幂等（仅一份）" \
            "[ \$(grep -c '# >>> xmg:99-xmg-tune.conf >>>' /etc/sysctl.conf) -eq 1 ]"
        ;;
esac

# ================================================================
if [ -x /usr/local/bin/xray ]; then chk "调优后 selftest" xmg selftest; fi
section "7. 卸载与残留清理"

if [ "$KEEP" -eq 1 ]; then
    skip "--keep，保留现场"
else
    run_logged uninstall "卸载" run_yes xmg uninstall run --yes || true

    chk_not "命令入口已移除" "[ -e /usr/local/bin/xmg ]"
    chk_not "主目录已移除" "[ -d /opt/xmg ]"

    case "$INIT" in
        systemd)
            chk_not "drop-in 已清理" "[ -d /etc/systemd/system/xray.service.d ]"
            ;;
        openrc)
            chk_not "OpenRC 脚本已清理" "[ -f /etc/init.d/xray ]"
            chk_not "运行级已移除" "rc-update show | grep -w xray >/dev/null"
            ;;
        *) ;;
    esac

    chk_not "调优 sysctl 文件已清理" "[ -f /etc/sysctl.d/99-xmg-tune.conf ]"
    chk_not "调优 limits 文件已清理" "[ -f /etc/security/limits.d/99-xmg-nofile.conf ]"
    chk_not "sysctl.conf 标记块已清理" "grep -q '# >>> xmg:' /etc/sysctl.conf"
    chk_not "xmg-warp 服务文件已清理" "[ -f /etc/systemd/system/xmg-warp.service ]"

    if command -v iptables >/dev/null 2>&1; then
        chk_not "iptables 链已清理" "iptables -S XMG-IN"
    fi
    if command -v ufw >/dev/null 2>&1; then
        skip "UFW 属于用户策略，未做自动关闭（如需请手动 ufw disable）"
    fi
fi

# ================================================================
printf '\n============================================\n'
printf 'PASS=%d  FAIL=%d  SKIP=%d   (%s / %s / %s)\n' \
    "$PASS" "$FAIL" "$SKIP" "$OS_ID" "$INIT" "$FW"
printf '============================================\n'

[ "$FAIL" -eq 0 ]
