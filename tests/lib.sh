#!/usr/bin/env bash
# 测试断言框架 — 零依赖，仅用 bash 内建
#
# 重要约束：所有断言函数必须直接在当前 shell 调用。
# 一旦放进管道左端、$(...) 或后台任务，就会进入子 shell，
# 计数器自增只改副本，父进程读到的仍是旧值（失败会静默通过）。
# 框架会用 BASHPID 检测这种误用并直接报错。
#
# shellcheck shell=bash

unset BASH_ENV ENV 2>/dev/null || true

# 确保 TMPDIR 为纯 POSIX 路径且未挂载为 noexec（防止测试中创建的桩脚本执行报 Permission denied）
_t_ensure_exec_tmpdir() {
    local cand="${TMPDIR:-/tmp}"
    case "$cand" in
        *:*) cand="/tmp" ;;
    esac
    local probe=""
    probe="$(TMPDIR="$cand" mktemp 2>/dev/null || true)"
    if [ -n "$probe" ]; then
        printf '#!/bin/sh\nexit 0\n' > "$probe" 2>/dev/null || true
        chmod +x "$probe" 2>/dev/null || true
        if "$probe" >/dev/null 2>&1; then
            rm -f "$probe" 2>/dev/null || true
            export TMPDIR="$cand"
            return 0
        fi
        rm -f "$probe" 2>/dev/null || true
    fi
    local fb
    fb="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.tmp"
    mkdir -p "$fb" 2>/dev/null || true
    export TMPDIR="$fb"
}
_t_ensure_exec_tmpdir
unset -f _t_ensure_exec_tmpdir

TESTS_PASS=0
TESTS_FAIL=0

# 本 shell 的身份。BASHPID 在子 shell 里会变，$$ 不会，故用 BASHPID 检测。
# 老 bash 无 BASHPID 时两者都为空串，退化为不检测（行为同修复前）。
T_LIB_PID="${BASHPID:-}"

# 若当前处于子 shell，打印显式错误并返回 0（让调用方走失败计数分支）。
# 无法在函数内部补救——子 shell 的变量改动无法回传父进程，只能让误用暴露出来。
_t_guard_subshell() {
    if [ "${BASHPID:-}" != "$T_LIB_PID" ]; then
        printf '  [ERROR] %s: 断言在子 shell 中被调用，计数无法回传，判定结果不可信。\n' "$1" >&2
        printf '         请直接调用，不要放进管道 / $(...) / 后台任务。\n' >&2
        printf '         命令本身需要管道时，把整条命令写成字符串：t_assert "描述" "cmd | cat"\n' >&2
        return 0
    fi
    return 1
}

t_assert() {
    local desc="$1"
    shift

    if _t_guard_subshell "$desc"; then
        TESTS_FAIL=$((TESTS_FAIL + 1))
        return 0
    fi

    # 没有命令可比对退出码，判失败（与修复前 "command not found" 的结果一致）。
    if [ "$#" -eq 0 ]; then
        TESTS_FAIL=$((TESTS_FAIL + 1))
        printf '  [FAIL] %s\n' "$desc" >&2
        printf '         未提供待执行的命令\n' >&2
        return 0
    fi

    # 分派规则：只有「参数整体就是一条命令字符串」（$# -eq 1）才走 eval。
    #
    # 绝不能用 $* 判断是否含元字符：$* 是把所有参数用空格拼成一个字符串，
    # 参数内部的引号信息全部丢失。于是
    #     t_assert "描述" grep -qE "listen|inbounds" file
    # 拼接后变成 `grep -qE listen|inbounds file`，| 被误判为管道而走 eval，
    # eval 又把它解析成真管道 → 正则被拆成两个命令，判定完全失真
    # （假失败：明明匹配成功却判FAIL；假通过：false "|| true" 变成 true）。
    #
    # $# -eq 1 说明调用方自己把整条命令写成了一个字符串，此时它本就该被
    # 当作 shell 代码解析；$# -gt 1 说明参数边界由调用方用引号定好了，
    # 必须原样交给 execve，绝不二次解析。
    local rc=0
    if [ "$#" -eq 1 ]; then
        # 单参数为空字符串：没有可执行的命令，语义同 $# -eq 0，判失败。
        # 必须显式拦下：`eval ""` 不报错且 PIPESTATUS=(0)，rc=0，
        # 会把"调用方根本没给命令"静默判成通过（$# 分派引入的行为变化）。
        if [ -z "$1" ]; then
            TESTS_FAIL=$((TESTS_FAIL + 1))
            printf '  [FAIL] %s\n' "$desc" >&2
            printf '         未提供待执行的命令\n' >&2
            return 0
        fi

        # 整条命令是一个字符串：必须 eval 在当前 shell 展开，
        # 否则 "$@" 会把整串当成单个命令名去查找，必然 command not found。
        #
        # 开启 pipefail 执行单条命令字符串并直接采信 eval 退出码：
        # 既保证管道任一段失败即判 FAIL，又正确支持 `! cmd` 取反与复合命令（避免 PIPESTATUS 忽略 `!` 前缀）。
        local _t_pf=""
        _t_pf="$(shopt -po pipefail 2>/dev/null || true)"
        set -o pipefail
        eval "$1" >/dev/null 2>&1 || rc=1
        eval "$_t_pf" 2>/dev/null || true
    else
        # 多参数：参数边界与引号由 bash 正常处理，直接调用，不做任何二次解析。
        "$@" >/dev/null 2>&1 || rc=1
    fi

    if [ "$rc" -eq 0 ]; then
        TESTS_PASS=$((TESTS_PASS + 1))
    else
        TESTS_FAIL=$((TESTS_FAIL + 1))
        printf '  [FAIL] %s\n' "$desc" >&2
        printf '         命令失败: %s\n' "$*" >&2
    fi
    return 0
}

# 多个 needle 是一次断言：全部满足才 PASS，任意不满足只记一次 FAIL。
t_contains() {
    local desc="${1:-<无描述>}"
    if _t_guard_subshell "$desc"; then
        TESTS_FAIL=$((TESTS_FAIL + 1))
        return 0
    fi
    if [ "$#" -lt 3 ]; then
        TESTS_FAIL=$((TESTS_FAIL + 1))
        printf '  [FAIL] %s\n         用法: t_contains <描述> <实际内容> <期望子串...>（至少 3 个参数）\n' "$desc" >&2
        return 0
    fi
    local hay="$2" needle=""
    shift 2
    for needle in "$@"; do
        if [[ "$hay" != *"$needle"* ]]; then
            TESTS_FAIL=$((TESTS_FAIL + 1))
            printf '  [FAIL] %s\n         期望包含: %s\n         实际内容: %s\n' "$desc" "$needle" "${hay:0:400}" >&2
            return 0
        fi
    done
    TESTS_PASS=$((TESTS_PASS + 1))
    return 0
}

t_not_contains() {
    local desc="${1:-<无描述>}"
    if _t_guard_subshell "$desc"; then
        TESTS_FAIL=$((TESTS_FAIL + 1))
        return 0
    fi
    if [ "$#" -lt 3 ]; then
        TESTS_FAIL=$((TESTS_FAIL + 1))
        printf '  [FAIL] %s\n         用法: t_not_contains <描述> <实际内容> <禁止子串...>（至少 3 个参数）\n' "$desc" >&2
        return 0
    fi
    local hay="$2" needle=""
    shift 2
    for needle in "$@"; do
        if [[ "$hay" == *"$needle"* ]]; then
            TESTS_FAIL=$((TESTS_FAIL + 1))
            printf '  [FAIL] %s\n         不应包含: %s\n' "$desc" "$needle" >&2
            return 0
        fi
    done
    TESTS_PASS=$((TESTS_PASS + 1))
    return 0
}

t_equals() {
    local desc="${1:-<无描述>}"
    if _t_guard_subshell "$desc"; then
        TESTS_FAIL=$((TESTS_FAIL + 1))
        return 0
    fi
    if [ "$#" -ne 3 ]; then
        TESTS_FAIL=$((TESTS_FAIL + 1))
        printf '  [FAIL] %s\n         用法: t_equals <描述> <实际值> <期望值>（恰好 3 个参数）\n' "$desc" >&2
        return 0
    fi
    local actual="$2" expected="$3"
    if [[ "$actual" == "$expected" ]]; then
        TESTS_PASS=$((TESTS_PASS + 1))
    else
        TESTS_FAIL=$((TESTS_FAIL + 1))
        printf '  [FAIL] %s\n         期望: %s\n         实际: %s\n' "$desc" "$expected" "$actual" >&2
    fi
    return 0
}

t_fail() {
    local desc="$*"

    if _t_guard_subshell "$desc"; then
        TESTS_FAIL=$((TESTS_FAIL + 1))
        return 0
    fi

    TESTS_FAIL=$((TESTS_FAIL + 1))
    printf '  [FAIL] %s\n' "$desc" >&2
    return 0
}

t_summary() {
    printf '\nPASS=%d FAIL=%d\n' "$TESTS_PASS" "$TESTS_FAIL" >&2
    [ "$TESTS_FAIL" -eq 0 ]
}
