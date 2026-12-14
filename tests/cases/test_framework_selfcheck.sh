#!/usr/bin/env bash
# 框架自检 — 确认断言函数行为正确
# shellcheck shell=bash

t_assert "true 应通过" true
t_contains "子串命中" "hello world" "lo wo"
t_not_contains "子串未命中" "hello world" "zzz"
t_equals "字符串相等" "abc" "abc"
# 每次子 Bash 只验证一个方向，避免计数相互抵消。
_SELFTEST_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"
_arity_out="$(bash -c 'source "$1"; t_contains; t_contains 缺参 内容; t_not_contains; t_not_contains 缺参 内容; t_equals 缺参 内容; t_equals 多参 内容 内容 多余; t_summary' _ "$_SELFTEST_LIB" 2>&1)"
t_contains '字符串断言缺参/equals 多参均失败' "$_arity_out" 'PASS=0 FAIL=6'
_multi_ok="$(bash -c 'source "$1"; t_contains 全部命中 abc a b c; t_not_contains 全部不含 abc x y z; t_summary' _ "$_SELFTEST_LIB" 2>&1)"
t_contains '多个 needle 全部满足仅计一次 PASS' "$_multi_ok" 'PASS=2 FAIL=0'
_multi_missing="$(bash -c 'source "$1"; t_contains 最后缺失 abc a b MISSING; t_summary' _ "$_SELFTEST_LIB" 2>&1)"
t_contains '最后一个 needle 缺失必须失败' "$_multi_missing" 'PASS=0 FAIL=1'
_multi_forbidden="$(bash -c 'source "$1"; t_not_contains 最后命中 abc x y c; t_summary' _ "$_SELFTEST_LIB" 2>&1)"
t_contains '最后一个禁止 needle 命中必须失败' "$_multi_forbidden" 'PASS=0 FAIL=1'

# 验证失败会被正确计数。
# 注意：不能用子 shell 验证——子 shell 内计数器自增不会影响外层，
# 外层读到的始终是初始值 0，断言必然失败。
# 正确做法：在同一层先存快照，制造一次失败，比对增量，最后恢复。
_f0="$TESTS_FAIL"
_p0="$TESTS_PASS"
t_assert "故意失败" false 2>/dev/null
t_assert "失败被正确计数" test "$TESTS_FAIL" -eq "$((_f0 + 1))"
t_assert "通过计数未受影响" test "$TESTS_PASS" -eq "$((_p0 + 1))"
TESTS_FAIL="$_f0"

# 回归：命令里带管道时，计数必须发生在当前 shell（曾因管道进子shell 而丢计数）。
# 期望写法是把整条命令写成字符串，由 t_assert 内部 eval 展开。
_qf0="$TESTS_FAIL"
_qp0="$TESTS_PASS"
t_assert "管道成功应通过" "printf hello | grep -q hello"
t_assert "管道左段失败应被计数" "printf hello | grep -q NOTEXIST" 2>/dev/null
t_assert "管道失败被正确计数" test "$TESTS_FAIL" -eq "$((_qf0 + 1))"
t_assert "管道成功计数正确" test "$TESTS_PASS" -eq "$((_qp0 + 2))"
# 管道右段失败同样算失败（语义同 pipefail）
t_assert "管道右段失败应被计数" "echo hi | grep -q NOTEXIST" 2>/dev/null
t_assert "管道右段失败被正确计数" test "$TESTS_FAIL" -eq "$((_qf0 + 2))"
TESTS_FAIL="$_qf0"

# 回归：t_assert 被放进子shell（管道/命令替换）时必须显式报错，不能静默通过。
# 计数器无法回传父进程是 bash 固有行为，框架能做的只有把误用暴露成显式错误。
# 因此这里断言的是"错误信息确实打出来了"，而不是去断言子shell 里的计数器。
_err="$(t_assert "子shell误用" false 2>&1 >/dev/null)"
t_contains "子shell误用应显式报错" "$_err" "子 shell 中被调用"
t_contains "子shell误用应给出正确写法" "$_err" 't_assert "描述" "cmd | cat"'
# 子shell 内的计数改动不得污染父进程。
# 快照必须取在上面两条断言之后——它们自身也会正常计入计数器。
_mp0="$TESTS_PASS"
_mf0="$TESTS_FAIL"
t_assert "子shell误用不污染PASS" test "$TESTS_PASS" -eq "$_mp0"
t_assert "子shell误用不污染FAIL" test "$TESTS_FAIL" -eq "$_mf0"

# 回归：t_contains 的失败输出用纯 bash 截断，长内容不应拖垮输出。
_l500="$(printf '%0.sA' $(seq 1 500))"
t_assert "长内容截断不报错" test "${#_l500}" -eq 500
t_assert "bash 截取前400字符" test "${_l500:0:400}" = "$(printf '%0.sA' $(seq 1 400))"

# 回归：多参数里的 shell 元字符不得被二次解析。
# 起因：t_assert 曾用 $* 拼接来判断是否走 eval，$* 会丢掉参数内部的引号，
# 于是 `grep -qE "listen|inbounds" <文件>` 被拼成 `grep -qE listen|inbounds <文件>`，
# | 误判为管道 → eval 把正则拆成两个命令 → 明明匹配成功却判FAIL（假失败），
# 反向则 `false "|| true"` 变成真管道而假通过。
#
# 【关键】这些断言必须绕开本进程计数器，改在子 bash 里断言 t_summary 的可观测输出。
# 原因：若在方向断言之后用「计数增量核对」来验账，两条方向相反的错误会恰好抵消——
#   A(含| 的正则，旧实现假失败) FAIL+1
#   B(含 || 的用例，旧实现假通过) PASS+1
# 核对 "PASS 增量==1 且 FAIL 增量==1" 看到的是净变化，恒等于期望值 → 全部蒙混过关，
# 回归检测力为零（实测装回旧 lib.sh 仍是 PASS=16 FAIL=0、退出码 0）。
# 对称性越强，检测力越为零。子 bash 每次只跑一条断言，不存在抵消。
_MC_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/lib.sh"
t_assert "自检用例能定位 lib.sh" test -f "$_MC_LIB"

# 反向：参数里的 || 不得被当成真的"或"，false 必须判FAIL（旧实现假通过）
_mcA="$(bash -c 'source "$1"; t_assert "探针" false "|| true" 2>&1; t_summary' _ "$_MC_LIB" 2>&1)"
t_contains "多参含||必须判FAIL" "$_mcA" "PASS=0 FAIL=1"

# 正向：正则交替含 | ，真实 rc=0，必须判PASS（旧实现假失败）
_mcB="$(bash -c 'source "$1"; t_assert "探针" grep -qE "listen|inbounds" <(printf "listen: 0.0.0.0\ninbounds: []\n") 2>&1; t_summary' _ "$_MC_LIB" 2>&1)"
t_contains "多参正则含|必须判PASS" "$_mcB" "PASS=1 FAIL=0"

# 回归：单参数为空字符串时必须判FAIL（无可执行命令，语义同 $# -eq 0）。
# $# 分派后 eval "" 得到 PIPESTATUS=(0)、rc=0，会把"没给命令"静默判成通过。
_mcC="$(bash -c 'source "$1"; t_assert "探针" "" 2>&1; t_summary' _ "$_MC_LIB" 2>&1)"
t_contains "单参空串必须判FAIL" "$_mcC" "PASS=0 FAIL=1"

# 回归：单参数带 `! ` 取反前缀时应按整体退出码判定，不得因 PIPESTATUS[0] 反转
_mcD="$(bash -c 'source "$1"; t_assert "取反假命令" "! false"; t_assert "取反真命令" "! true" 2>/dev/null; t_summary' _ "$_MC_LIB" 2>&1)"
t_contains "单参取反命令应判PASS且反向判FAIL" "$_mcD" "PASS=1 FAIL=1"

# 回归门禁：生产代码零 sed -i / 零 echo -e，测试代码零相对路径 source lib/
_PROJ_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# 回归：runner 的每个用例都必须处于干净 shell 环境；前一用例不能泄漏变量、
# builtin 同名函数、普通函数、errtrace 或 EXIT trap，且其 EXIT 清理应先完成。
_ri_tmp="$(mktemp -d "${TMPDIR:-/tmp}/xmg-runner-isolation.XXXXXX")"
RUNNER_FIXTURE_DIR="$_ri_tmp"
export RUNNER_FIXTURE_DIR
_ri_a="$_ri_tmp/01-contaminate.sh"
_ri_b="$_ri_tmp/02-observe.sh"
cat > "$_ri_a" <<'EOF'
t_assert "污染用例能建立基线" true
export RUNNER_LEAK_VAR=from-first-case
command() { return 0; }
chmod() { return 0; }
install_only_function() { :; }
ordinary_case_function() { :; }
set -E
trap 'printf done > "$RUNNER_FIXTURE_DIR/first-exit-ran"' EXIT
EOF
cat > "$_ri_b" <<'EOF'
t_assert "普通导出变量不跨用例" test -z "${RUNNER_LEAK_VAR:-}"
t_assert "command 函数覆写不跨用例" "! declare -F command >/dev/null"
t_assert "chmod 函数覆写不跨用例" "! declare -F chmod >/dev/null"
t_assert "安装脚本普通函数不跨用例" "! declare -F install_only_function >/dev/null"
t_assert "普通用例函数不跨用例" "! declare -F ordinary_case_function >/dev/null"
t_assert "errtrace shell option 不跨用例" "! shopt -qo errtrace"
t_assert "EXIT trap 不跨用例" test -z "$(trap -p EXIT)"
t_assert "前一用例 EXIT 清理已执行" test -f "$RUNNER_FIXTURE_DIR/first-exit-ran"
t_assert "runner 导出 TESTS_DIR 到 case" bash -uc 'test -r "$TESTS_DIR/lib.sh"'
EOF
_ri_out="$(bash "$_PROJ_ROOT/tests/run.sh" "$_ri_a" "$_ri_b" 2>&1)"
_ri_rc=$?
t_equals "runner 隔离回归套件退出码" "$_ri_rc" "0"
t_contains "runner 隔离回归套件断言全部通过" "$_ri_out" "PASS=10 FAIL=0"
# 异常用例必须汇总失败：无收据、errexit、EXIT trap 非零，及 trap 隐藏 source 非零。
printf 'exit 0\n' > "$_ri_tmp/early.sh"
printf 'set -e\nfalse\n' > "$_ri_tmp/errexit.sh"
printf "trap 'exit 13' EXIT\n" > "$_ri_tmp/trap.sh"
printf "trap 'exit 0' EXIT\nreturn 7\n" > "$_ri_tmp/return.sh"
_ri_bad="$(bash "$_PROJ_ROOT/tests/run.sh" "$_ri_tmp/early.sh" "$_ri_tmp/errexit.sh" "$_ri_tmp/trap.sh" "$_ri_tmp/return.sh" 2>&1)"
_ri_rc=$?
t_equals "runner 异常用例退出非零" "$_ri_rc" "1"
t_contains "runner 汇总所有异常用例" "$_ri_bad" "early.sh: 未产生完整计数" "errexit.sh: 未产生完整计数" "trap.sh: 用例返回 0，进程退出 13" "return.sh: 用例返回 7，进程退出 0" "PASS=0 FAIL=4"
rm -rf "$_ri_tmp"
unset RUNNER_FIXTURE_DIR

# 回归：评分器扫描需覆盖带引号 local 命令替换、read 选项、复合语句 eval、
# 含告警/for/die 文案的真实网络请求，并忽略注释与 runner 的 unset 清理名单。
_score_fixture="$(mktemp "${TMPDIR:-/tmp}/xmg-score-regression.XXXXXX")"
cat > "$_score_fixture" <<'EOF'
score_fixture() {
    local quoted="$(printf value)"
    local prefixed="prefix-$(printf value)"
    local arithmetic=$((1 + 2))
    local quoted_arithmetic="$((2 + 3))"
    read -rsn1 -t 1 key
    read -p 'prompt -r' -r answer
    read -sr -p 'prompt' secret
    read -s secret
    read -p 'prompt' answer
    result="$(eval printf value)"
    if eval true; then :; fi
    curl https://example.invalid || xmg_warn "failed for retry"
    wget https://example.invalid || die "failed for retry"
    curl --connect-timeout 5 --max-time 10 https://example.invalid
    result="$(curl -w '%{http_code}|%{remote_ip}' \
        --max-time 3 'https://example.invalid/?x=1&y=2')"
    curl -w ' --max-time 3 ' https://example.invalid
    wget -T 5 https://example.invalid
}
_xmg_score_dead_probe() { :; }
# _xmg_score_dead_probe is mentioned here only and must remain unused.
EOF
PROD_FILES=("$_score_fixture")
# shellcheck source=../score.sh
source "$_PROJ_ROOT/tests/score.sh"
t_equals "评分器识别命令替换并排除算术展开" "$(_score_count_sc2155)" "2"
t_equals "评分器识别 read -s/-p 并正确解析 -rsn1/提示参数" "$(_score_count_read_without_r)" "2"
t_equals "评分器识别命令替换与 if 中 eval" "$(_score_count_eval)" "2"
t_equals "评分器仅识别网络命令自身选项且支持多行/引号" "$(_score_count_network_without_timeout)" "3"
_score_quotes="$(mktemp "${TMPDIR:-/tmp}/xmg-score-quotes.XXXXXX")"
cat > "$_score_quotes" <<'EOF'
quoted_network_fixture() {
    curl -w '--max-time 2' https://example.invalid
    curl --max-time 2 'https://example.invalid/?value=--max-time'
    curl \
        -sS https://example.invalid \
        --max-time 3
    wget --timeout=4 https://example.invalid
    wget 'https://example.invalid/-T5'
}
EOF
PROD_FILES=("$_score_quotes")
t_equals "URL/格式字符串中的超时文本不冒充选项" "$(_score_count_network_without_timeout)" "2"
rm -f "$_score_quotes"
PROD_FILES=("$_score_fixture")
t_equals "评分器不把注释算作函数引用" "$(_score_count_dead_functions "$_score_fixture")" "1"
rm -f "$_score_fixture"
PROD_FILES=("$_PROJ_ROOT/xmg" "$_PROJ_ROOT/install.sh" "$_PROJ_ROOT"/lib/*.sh)

# 验收脚本的无破坏性自检模式覆盖 /proc socket 解析：TCP 必须为 0A，
# UDP 必须为 07，并分别识别 IPv4/IPv6 与本地端口字段。
_accept_test_out="$(bash "$_PROJ_ROOT/tests/acceptance.sh" --selftest 2>&1)"
_accept_test_rc=$?
t_equals "验收 socket helper 自检退出码" "$_accept_test_rc" "0"
t_contains "验收 socket helper 覆盖 TCP/UDP 与 IPv4/IPv6" "$_accept_test_out" "PASS=6 FAIL=0"
_sed_i_hits="$(grep -rnE '\bsed[[:space:]]+-i\b' "$_PROJ_ROOT/xmg" "$_PROJ_ROOT/install.sh" "$_PROJ_ROOT/lib/" 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)"
t_equals "生产代码 sed -i 清零" "$_sed_i_hits" ""
_echo_e_hits="$(grep -rnE '\becho[[:space:]]+-e\b' "$_PROJ_ROOT/xmg" "$_PROJ_ROOT/install.sh" "$_PROJ_ROOT/lib/" 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)"
t_equals "生产代码 echo -e 清零" "$_echo_e_hits" ""
_rel_src_hits="$(grep -rnE '\bsource[[:space:]]+lib/' "$_PROJ_ROOT/tests/cases/" 2>/dev/null | grep -v 'test_framework_selfcheck.sh' | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)"
t_equals "测试脚本相对路径 source lib/ 清零" "$_rel_src_hits" ""

# 回归门禁：生产代码零无用 cat 管道、零 echo/printf 字符串管道、网络请求 100% 带超时
_cat_pipe_hits="$(grep -rnE '\bcat[[:space:]]+[^|]+\|[[:space:]]*(grep|awk|sed|head|tail|wc|tr|cut|jq)\b' "$_PROJ_ROOT/xmg" "$_PROJ_ROOT/install.sh" "$_PROJ_ROOT/lib/" 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' | grep -v 'systemctl cat' || true)"
t_equals "生产代码无用 cat 管道清零" "$_cat_pipe_hits" ""

_str_pipe_hits="$(grep -rnE '(^|[;&|[:space:]])(echo|printf)[[:space:]]+[^|]*\|[[:space:]]*(grep|awk|sed|tr|cut|wc)\b' "$_PROJ_ROOT/xmg" "$_PROJ_ROOT/install.sh" "$_PROJ_ROOT/lib/" 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' | grep -vE '(echo|printf)[[:space:]]+[^|]*\$\([^)]*\|' || true)"
t_equals "生产代码 echo/printf 字符串管道清零" "$_str_pipe_hits" ""

t_equals "生产代码网络请求超时保护全覆盖" "$(_score_count_network_without_timeout)" "0"

# 区分 CRLF 行尾与行内/EOF 裸 CR；不扫描/改写域外文件的正常 CRLF 工作树状态。
_t_file_cr_kind() {
    local _cr_line="" _saw_crlf=0
    while IFS= read -r _cr_line; do
        if [[ "${_cr_line%$'\r'}" == *$'\r'* ]]; then return 1; fi
        [[ "$_cr_line" == *$'\r' ]] && _saw_crlf=1
    done < "$1"
    [[ "$_cr_line" == *$'\r'* ]] && return 1
    [ "$_saw_crlf" -eq 1 ] && return 2
    return 0
}
_cr_fixture="$(mktemp "${TMPDIR:-/tmp}/xmg-cr-regression.XXXXXX")"
printf 'CRLF\r\nLF\n' > "$_cr_fixture"
_t_file_cr_kind "$_cr_fixture"; t_equals 'CRLF 不误判为裸 CR' "$?" '2'
printf 'inside\rline\n' > "$_cr_fixture"
_t_file_cr_kind "$_cr_fixture"; t_equals '发现行内裸 CR' "$?" '1'
printf 'trailing\r' > "$_cr_fixture"
_t_file_cr_kind "$_cr_fixture"; t_equals '发现 EOF 裸 CR' "$?" '1'
rm -f "$_cr_fixture"
_raw_cr_hits=""
for _cr_file in "$_PROJ_ROOT/xmg" "$_PROJ_ROOT/install.sh" "$_PROJ_ROOT"/lib/*.sh \
    "$_PROJ_ROOT"/tests/*.sh "$_PROJ_ROOT"/tests/cases/*.sh; do
    _cr_rc=0; _t_file_cr_kind "$_cr_file" || _cr_rc=$?
    [ "$_cr_rc" -ne 1 ] || _raw_cr_hits+="$_cr_file"$'\n'
done
t_equals "生产与测试脚本零裸 CR（CRLF 行尾不误报）" "$_raw_cr_hits" ""
unset -f _t_file_cr_kind
