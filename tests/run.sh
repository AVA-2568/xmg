#!/usr/bin/env bash
# 测试入口 — 用法: bash tests/run.sh [case_file...]
# 每个 case 使用独立 Bash；断言收据与进程退出码分别汇总。
# shellcheck shell=bash
unset BASH_ENV ENV 2>/dev/null || true
set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$TESTS_DIR/.." || exit 1
# shellcheck source=lib.sh
source "$TESTS_DIR/lib.sh"

if [ "$#" -gt 0 ]; then
    CASES=("$@")
else
    CASES=("$TESTS_DIR"/cases/test_*.sh)
fi

_RUN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/xmg-runner.XXXXXX")" || exit 1
trap 'rm -rf -- "$_RUN_TMP"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
_RUN_INDEX=0
for case_file in "${CASES[@]}"; do
    _RUN_INDEX=$((_RUN_INDEX + 1))
    if [ ! -f "$case_file" ]; then
        t_fail "用例不存在: $case_file"
        continue
    fi
    printf '== %s ==\n' "${case_file##*/}" >&2
    _RUN_RESULT="$_RUN_TMP/$_RUN_INDEX.counts"
    _RUN_RC=0
    # if 包住的是新进程；不会像 if source/函数那样屏蔽 case 内的 set -e。
    # 不安装子进程 EXIT trap，让用例自己的 trap 在进程退出时原生执行。
    if BASH_ENV= ENV= "$BASH" --noprofile --norc -uo pipefail -c '
        export TESTS_DIR="${1%/*}"
        builtin source "$1"
        readonly _runner_result="$3"
        builtin source "$2"
        _runner_case_rc=$?
        builtin printf "%s %s %s\n" "$TESTS_PASS" "$TESTS_FAIL" "$_runner_case_rc" > "$_runner_result" || builtin exit 1
        if [ "$_runner_case_rc" -ne 0 ] || [ "$TESTS_FAIL" -ne 0 ]; then
            builtin exit 1
        fi
    ' _ "$TESTS_DIR/lib.sh" "$case_file" "$_RUN_RESULT"; then
        _RUN_RC=0
    else
        _RUN_RC=$?
    fi
    _RUN_PASS=""; _RUN_FAIL=""; _RUN_CASE_RC=""; _RUN_EXTRA=""
    if [ -f "$_RUN_RESULT" ] \
        && IFS=' ' read -r _RUN_PASS _RUN_FAIL _RUN_CASE_RC _RUN_EXTRA < "$_RUN_RESULT" \
        && [[ "$_RUN_PASS" =~ ^[0-9]+$ && "$_RUN_FAIL" =~ ^[0-9]+$ && "$_RUN_CASE_RC" =~ ^[0-9]+$ ]] \
        && [ -z "$_RUN_EXTRA" ]; then
        TESTS_PASS=$((TESTS_PASS + 10#$_RUN_PASS))
        TESTS_FAIL=$((TESTS_FAIL + 10#$_RUN_FAIL))
        # 即使用例的 EXIT trap 执行 exit 0，source 的非零返回值也不能被抹掉。
        if [ "$_RUN_FAIL" -eq 0 ] && { [ "$_RUN_CASE_RC" -ne 0 ] || [ "$_RUN_RC" -ne 0 ]; }; then
            t_fail "${case_file##*/}: 用例返回 $_RUN_CASE_RC，进程退出 $_RUN_RC"
        fi
    else
        t_fail "${case_file##*/}: 未产生完整计数，rc=$_RUN_RC（提前 exit/errexit/语法错误）"
    fi
done
t_summary
