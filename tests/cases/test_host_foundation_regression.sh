#!/usr/bin/env bash
# 主机基础能力行为回归；只 mock 外部系统边界。
SRC="$TESTS_DIR/.."
T_HOST="$(mktemp -d)"
export XMG_LIB_DIR="$SRC/lib"
source "$SRC/lib/common.sh"
source "$SRC/lib/detect.sh"
source "$SRC/lib/system.sh"

mkdir -p "$T_HOST/cgroup/parent/leaf"
printf 'MemTotal: 4194304 kB\nMemAvailable: 3145728 kB\n' > "$T_HOST/meminfo"
printf '536870912\n' > "$T_HOST/cgroup/parent/memory.max"
printf '419430400\n' > "$T_HOST/cgroup/parent/memory.current"
printf 'max\n' > "$T_HOST/cgroup/parent/leaf/memory.max"
printf '10485760\n' > "$T_HOST/cgroup/parent/leaf/memory.current"
export XMG_MEMINFO_FILE="$T_HOST/meminfo" XMG_CGROUP_ROOT="$T_HOST/cgroup"
export XMG_CGROUP_MEMORY_MAX="$T_HOST/cgroup/parent/leaf/memory.max"
export XMG_CGROUP_MEMORY_LIMIT="$T_HOST/missing"
t_equals "叶节点 unlimited 仍受祖先 512MiB 限额约束" "$(xmg_detect_mem_total_mb)" "512"
t_equals "祖先共享用量限制剩余内存为 112MiB" "$(xmg_mem_available_mb)" "112"
t_equals "有效内存结合祖先 headroom 为 140MiB" "$(xmg_mem_effective_mb)" "140"
t_equals "系统内存显示使用相同祖先限额及用量" "$(xmg_read_mem)" "78%|400Mi/512Mi"
printf '536870912\n' > "$T_HOST/cgroup/parent/memory.current"
t_equals "cgroup 内存耗尽不回退为全部限额" "$(xmg_mem_effective_mb)" "0"
printf '0::/parent/leaf\n' > "$T_HOST/self.cgroup"
unset XMG_CGROUP_MEMORY_MAX
export XMG_PROC_CGROUP_FILE="$T_HOST/self.cgroup"
t_equals "根据当前进程 cgroup 路径查找祖先额度" "$(xmg_detect_mem_total_mb)" "512"
unset XMG_MEMINFO_FILE XMG_CGROUP_ROOT XMG_CGROUP_MEMORY_LIMIT XMG_PROC_CGROUP_FILE

ip() {
    case "$*" in
        '-4 addr show'*) printf '2: veth0: <UP>\n    inet 198.51.100.9/24 scope global veth0\n3: eth0: <UP>\n    inet 198.51.100.10/24 scope global eth0\n' ;;
        '-6 addr show'*) printf '3: eth0: <UP>\n    inet6 2001:db8::1/64 scope global\n' ;;
    esac
}
unset XMG_NET_IPV4 XMG_NET_IPV6 XMG_NET_NAT XMG_NET_NAT64
XMG_TEST_MODE=1 xmg_detect_network
t_equals "排除 veth 通配符不误伤 eth0 IPv4" "$XMG_NET_IPV4" "1"
t_equals "排除隧道不误伤 eth0 IPv6" "$XMG_NET_IPV6" "1"
unset -f ip

UI_ANSWER=old
xmg_ui_prompt_input UI_ANSWER test fallback <<< '  1  ' 2>/dev/null
t_equals "普通输入裁剪首尾空白" "$UI_ANSWER" "1"
xmg_ui_prompt_input UI_ANSWER test fallback <<< '   ' 2>/dev/null
t_equals "空白输入采用默认值" "$UI_ANSWER" "fallback"
xmg_ui_prompt_input UI_ANSWER test fallback <<< ' q ' 2>/dev/null
_t_rc=$?
t_equals "带空白的 q 取消且保留原值" "$_t_rc:$UI_ANSWER" "1:fallback"
t_equals "sda10 提取完整磁盘名" "$(_xmg_root_disk /dev/sda10)" "/dev/sda"
t_equals "nvme 分区保留设备内部数字" "$(_xmg_root_disk /dev/nvme0n1p10)" "/dev/nvme0n1"
printf 'sl local_address rem_address st\n0: 00000000:01bb 00000000:0000 0a\n' > "$T_HOST/tcp"
XMG_PROC_TCP_FILE="$T_HOST/tcp" XMG_PROC_TCP6_FILE="$T_HOST/missing" xmg_proc_port_listening 443
_t_rc=$?
t_equals "proc 十六进制端口和状态均忽略大小写" "$_t_rc" "0"
rm -rf "$T_HOST"
unset T_HOST _t_rc
