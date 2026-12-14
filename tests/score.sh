#!/usr/bin/env bash
# XMG 工程质量评分器；依赖 Bash 与常见 grep/awk/sed 等工具。
# 用法: bash tests/score.sh [--skip-tests]；source 仅加载扫描 helper。
# shellcheck shell=bash
# 扫描器只使用项目已有的 Bash/grep/awk；属于静态启发式，不替代 ShellCheck。
_score_code_lines() {
    # 删除整行及行尾注释；引号内的 # 保留（URL fragment/参数不能被截断）。
    awk '
    {
        sub(/\r$/, "")
        out=""; quote=""; escaped=0
        for (i=1; i<=length($0); i++) {
            c=substr($0,i,1)
            if (escaped) { out=out c; escaped=0; continue }
            if (c=="\\" && quote!="\047") { out=out c; escaped=1; continue }
            if (quote!="") { if (c==quote) quote=""; out=out c; continue }
            if (c=="\047" || c=="\042") { quote=c; out=out c; continue }
            if (c=="#" && (i==1 || substr($0,i-1,1) ~ /[[:space:];]/)) break
            out=out c
        }
        print out
    }' "$@"
}

_count_prod_grep() {
    local hits=""
    hits="$(_score_code_lines "${PROD_FILES[@]}" | grep -Ec "$1" || true)"
    printf '%s' "${hits:-0}"
}

_score_count_sc2155() {
    _count_prod_grep '(^|[;[:space:]])local[[:space:]]+[^;]*=[^;]*\$\([^(]'
}

_score_count_eval() {
    _count_prod_grep '(^[[:space:]]*|[;&|($`][[:space:]]*|[[:space:]](if|then|elif|do|!|command)[[:space:]]+)eval([[:space:];]|$)'
}

_score_count_read_without_r() {
    local line="" args="" token="" option="" flag="" count=0 safe=0
    local pattern='(^[[:space:]]*|[;&|($][[:space:]]*|[[:space:]](if|then|do|while|!)[[:space:]]+|=[^[:space:]]*[[:space:]]+)read[[:space:]]+'
    local quoted="'[^']*'|\"([^\"\\\\]|\\\\.)*\"|\\\\."
    local word="^[[:space:]]*(([^[:space:]'\"\\\\]|$quoted)+)([[:space:]]|$)"
    while IFS= read -r line; do
        [[ "$line" =~ $pattern ]] || continue
        args="${line#*"${BASH_REMATCH[0]}"}"
        safe=0
        while [[ "$args" =~ $word ]]; do
            token="${BASH_REMATCH[1]}"
            args="${args#*"$token"}"
            [[ "$token" == -?* && "$token" != -- ]] || break
            option="${token#-}"
            while [ -n "$option" ]; do
                flag="${option:0:1}"; option="${option:1}"
                [ "$flag" != r ] || safe=1
                # 带值选项消费余下内容或下一个 shell word；提示中的 -r 不算选项。
                case "$flag" in
                    p|a|d|n|N|t|u)
                        if [ -z "$option" ] && [[ "$args" =~ $word ]]; then
                            token="${BASH_REMATCH[1]}"
                            args="${args#*"$token"}"
                        fi
                        option="" ;;
                esac
            done
        done
        [ "$safe" -eq 1 ] || count=$((count + 1))
    done < <(_score_code_lines "${PROD_FILES[@]}")
    printf '%d' "$count"
}

_score_count_network_without_timeout() {
    local line="" block="" rest="" args="" tool="" count=0
    local pattern='(^[[:space:]]*|[;&|($`][[:space:]]*|[[:space:]](if|then|elif|do|!|command|exec)[[:space:]]+)(curl|wget)[[:space:]]+'
    local quoted="'[^']*'|\"([^\"\\\\]|\\\\.)*\"|\\\\."
    # 分隔符仅在引号外截断命令；如 curl -w "%{http_code}|%{remote_ip}"。
    local arg_pattern="^([^;&|()'\"\\\\]|[<>]&[0-9-]+|$quoted)*"
    while IFS= read -r line; do
        block+="$line"
        if [[ "$line" == *\\ ]]; then
            block="${block%\\} "
            continue
        fi
        rest="$block"; block=""
        while [[ "$rest" =~ $pattern ]]; do
            tool="${BASH_REMATCH[3]}"
            rest="${rest#*"${BASH_REMATCH[0]}"}"
            [[ "$rest" =~ $arg_pattern ]]
            args="${BASH_REMATCH[0]}"
            rest="${rest#"$args"}"
            # 普通引号内的 URL、格式串等不能充当参数选项。
            while [[ "$args" =~ $quoted ]]; do args="${args/"${BASH_REMATCH[0]}"/_}"; done
            if [ "$tool" = curl ]; then
                [[ "$args" =~ (^|[[:space:]])(--max-time([=[:space:]])|-m([[:space:]]|[0-9])) ]] || count=$((count + 1))
            else
                [[ "$args" =~ (^|[[:space:]])(--timeout([=[:space:]])|-T([[:space:]]|[0-9])) ]] || count=$((count + 1))
            fi
        done
    done < <(_score_code_lines "${PROD_FILES[@]}")
    printf '%d' "$count"
}

_score_count_dead_functions() {
    local -a files=("${PROD_FILES[@]}")
    [ "$#" -eq 0 ] || files=("$@")
    local code="" fn="" refs=0 count=0
    # 测试引用、注释、unset -f 清理名单均不构成生产调用。
    code="$(_score_code_lines "${files[@]}" | grep -vE '^[[:space:]]*unset[[:space:]]+-f([[:space:]]|$)' || true)"
    while IFS= read -r fn; do
        [ -n "$fn" ] || continue
        refs="$(grep -ow "$fn" <<< "$code" | wc -l)"
        if [ "$refs" -le 1 ]; then count=$((count + 1)); fi
    done < <(grep -oE '^[[:space:]]*_?xmg_[a-zA-Z0-9_]+[[:space:]]*\(\)' <<< "$code" | sed 's/^[[:space:]]*//; s/[[:space:]]*()$//' | sort -u)
    printf '%d' "$count"
}

_score_main() {
    unset BASH_ENV ENV 2>/dev/null || true
    set -uo pipefail
    local ROOT_DIR=""
    ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    cd "$ROOT_DIR" || return 1
    local SKIP_TESTS=0
    case "${1:-}" in
        '') ;;
        --skip-tests) SKIP_TESTS=1 ;;
        *) printf '用法: bash tests/score.sh [--skip-tests]\n' >&2; return 2 ;;
    esac
    [ "$#" -le 1 ] || return 2
    PROD_FILES=("xmg" "install.sh" lib/*.sh)
# ==============================================================================
# 维度 1: 语法与静态安全门禁 (20 分)
# ==============================================================================
s1=20
d1_notes=()

# 1.1 bash -n 全量语法检查 (5 分)
syntax_err=0
for f in "${PROD_FILES[@]}" tests/*.sh tests/cases/test_*.sh; do
    [ -f "$f" ] || continue
    if ! bash -n "$f" 2>/dev/null; then
        syntax_err=$((syntax_err + 1))
    fi
done
if [ "$syntax_err" -gt 0 ]; then
    s1=$((s1 - 5))
    d1_notes+=("语法错误=${syntax_err}(-5)")
fi

# 1.2 危险/非兼容语法清零: sed -i, echo -e, eval, grep -P, curl -k (5 分，每类 -1)
for pair in \
    'sed_i:\bsed[[:space:]]+-i\b' \
    'echo_e:\becho[[:space:]]+-e\b' \
    'grep_P:\bgrep[[:space:]][^|]*-[a-zA-Z]*P' \
    'curl_k:\bcurl[[:space:]][^|]*([[:space:]]-k\b|--insecure)'; do
    label="${pair%%:*}"
    pat="${pair#*:}"
    cnt="$(_count_prod_grep "$pat")"
    if [ "$cnt" -gt 0 ]; then
        s1=$((s1 - 1))
        d1_notes+=("${label}=${cnt}(-1)")
    fi
done

eval_count="$(_score_count_eval)"
if [ "$eval_count" -gt 0 ]; then
    s1=$((s1 - 1))
    d1_notes+=("eval=${eval_count}(-1)")
fi

# 1.3 read 缺 -r / 硬编码 /tmp/xmg 路径 (5 分)
read_no_r="$(_score_count_read_without_r)"
hard_tmp="$(_count_prod_grep '/tmp/xmg[a-zA-Z0-9_.-]*')"
if [ "$read_no_r" -gt 0 ] || [ "$hard_tmp" -gt 0 ]; then
    s1=$((s1 - 5))
    d1_notes+=("read_no_r=${read_no_r},hard_tmp=${hard_tmp}(-5)")
fi

# 1.4 curl / wget 网络请求超时保护 (5 分，每处 -2，最多扣 5)
no_to="$(_score_count_network_without_timeout)"
if [ "$no_to" -gt 0 ]; then
    ded=$((no_to * 2))
    [ "$ded" -gt 5 ] && ded=5
    s1=$((s1 - ded))
    d1_notes+=("curl/wget缺超时=${no_to}(-${ded})")
fi
[ "$s1" -lt 0 ] && s1=0

# ==============================================================================
# 维度 2: 低配 VPS 零 Fork 性能规范 (20 分)
# ==============================================================================
s2=20
d2_notes=()

# 2.1 无用 cat <file> | ... 管道（排除 systemctl cat）(4 分，每处 -2)
cat_pipe_hits="$(grep -rnE '\bcat[[:space:]]+[^|]+\|[[:space:]]*(grep|awk|sed|head|tail|wc|tr|cut|jq)\b' "${PROD_FILES[@]}" 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' | grep -v 'systemctl cat' || true)"
cat_pipe=0
if [ -n "$cat_pipe_hits" ]; then
    while IFS= read -r _l; do [ -n "$_l" ] && cat_pipe=$((cat_pipe + 1)); done <<< "$cat_pipe_hits"
fi
if [ "$cat_pipe" -gt 0 ]; then
    ded=$((cat_pipe * 2))
    [ "$ded" -gt 4 ] && ded=4
    s2=$((s2 - ded))
    d2_notes+=("cat管道=${cat_pipe}(-${ded})")
fi

# 2.2 无用 echo/printf | grep/awk/sed/tr/cut/wc 字符串管道（排除命令替换内部如 echo "$(cmd | grep)"）(16 分，每处 -1)
str_pipe_hits="$(grep -rnE '(^|[;&|[:space:]])(echo|printf)[[:space:]]+[^$|]+\|[[:space:]]*(grep|awk|sed|tr|cut|wc)\b' "${PROD_FILES[@]}" 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)"
# 再精确扫描 echo "$var" | ... / printf '%s\n' "$var" | ...
str_pipe_hits2="$(grep -rnE '(^|[;&|[:space:]])(echo|printf)[[:space:]]+[^|]*\|[[:space:]]*(grep|awk|sed|tr|cut|wc)\b' "${PROD_FILES[@]}" 2>/dev/null | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' | grep -vE '(echo|printf)[[:space:]]+[^|]*\$\([^)]*\|' || true)"
str_pipe=0
if [ -n "$str_pipe_hits2" ]; then
    while IFS= read -r _l; do [ -n "$_l" ] && str_pipe=$((str_pipe + 1)); done <<< "$str_pipe_hits2"
fi
if [ "$str_pipe" -gt 0 ]; then
    ded="$str_pipe"
    [ "$ded" -gt 16 ] && ded=16
    s2=$((s2 - ded))
    d2_notes+=("echo/printf管道=${str_pipe}(-${ded})")
fi
[ "$s2" -lt 0 ] && s2=0

# ==============================================================================
# 维度 3: 跨平台与边界健壮性 (20 分)
# ==============================================================================
s3=20
d3_notes=()

# 3.1 零 SC2155 (local x=$(...)) (5 分)
sc2155="$(_score_count_sc2155)"
if [ "$sc2155" -gt 0 ]; then
    s3=$((s3 - 5))
    d3_notes+=("SC2155=${sc2155}(-5)")
fi

# 3.2 xmg.files 清单完整性 (5 分)
manifest_err=0
if [ ! -f xmg.files ]; then
    manifest_err=1
else
    while IFS= read -r mf; do
        [ -z "$mf" ] && continue
        [ -f "$mf" ] || manifest_err=$((manifest_err + 1))
    done < xmg.files
    for libf in lib/*.sh; do
        grep -Fxq "$libf" xmg.files || manifest_err=$((manifest_err + 1))
    done
fi
if [ "$manifest_err" -gt 0 ]; then
    s3=$((s3 - 5))
    d3_notes+=("清单不一致=${manifest_err}(-5)")
fi

# 3.3 测试框架隔离：零相对路径 source lib/ + run.sh 清理 BASH_ENV (5 分)
rel_src="$(grep -rnE '\bsource[[:space:]]+lib/' tests/cases/ 2>/dev/null | grep -v 'test_framework_selfcheck.sh' | grep -vE '^[^:]+:[0-9]+:[[:space:]]*#' || true)"
if [ -n "$rel_src" ] || ! grep -q 'unset BASH_ENV' tests/run.sh; then
    s3=$((s3 - 5))
    d3_notes+=("测试隔离不完整(-5)")
fi

# 3.4 仅检查生产代码中的孤立函数；测试/注释不算生产使用。
dead_cnt="$(_score_count_dead_functions)"
if [ "$dead_cnt" -gt 0 ]; then
    ded=$((dead_cnt * 2))
    [ "$ded" -gt 5 ] && ded=5
    s3=$((s3 - ded))
    d3_notes+=("孤立死函数=${dead_cnt}(-${ded})")
fi
[ "$s3" -lt 0 ] && s3=0

# ==============================================================================
# 维度 4: 单元测试与核心覆盖度 (20 分)
# ==============================================================================
s4=20
d4_notes=()

# 4.1 全量测试套件执行 (10 分)
test_summary="SKIPPED（测试执行未验证）"
if [ "$SKIP_TESTS" -eq 0 ]; then
    test_out="$(BASH_ENV= bash tests/run.sh 2>&1)"
    test_rc=$?
    test_summary="$(printf '%s\n' "$test_out" | grep -E '^PASS=[0-9]+ FAIL=[0-9]+' | tail -n 1 || true)"
    if [ "$test_rc" -ne 0 ] || [[ "$test_summary" != *"FAIL=0"* ]] || [ -z "$test_summary" ]; then
        s4=$((s4 - 10))
        d4_notes+=("全量测试未通过:${test_summary:-rc=$test_rc}(-10)")
    fi
fi

# 4.2 全部 lib/*.sh 模块覆盖度：每个模块至少被 >=2 个测试文件引用 (10 分，每个不足 -3)
low_cov=0
for libf in lib/*.sh; do
    bn="${libf##*/}"
    c="$(grep -rl "$bn" tests/cases/ 2>/dev/null | wc -l | tr -d ' ')"
    if [ "${c:-0}" -lt 2 ]; then
        low_cov=$((low_cov + 1))
        d4_notes+=("低覆盖:${bn}=${c}")
    fi
done
if [ "$low_cov" -gt 0 ]; then
    ded=$((low_cov * 3))
    [ "$ded" -gt 10 ] && ded=10
    s4=$((s4 - ded))
fi
[ "$s4" -lt 0 ] && s4=0

# ==============================================================================
# 维度 5: 工程规范与交付一致性 (20 分)
# ==============================================================================
s5=20
d5_notes=()

# 5.1 版本号格式规范 (5 分)
ver="$(sed -n 's/.*XMG_VERSION:-\([0-9][0-9.]*\).*/\1/p' xmg | head -n 1)"
if ! [[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    s5=$((s5 - 5))
    d5_notes+=("版本号异常(-5)")
fi

# 5.2 静态门禁固化在 test_framework_selfcheck.sh (10 分)
gate_file="tests/cases/test_framework_selfcheck.sh"
for kw in "sed -i" "echo -e" "source lib/" "字符串管道" "超时"; do
    if ! grep -q "$kw" "$gate_file" 2>/dev/null; then
        s5=$((s5 - 2))
        d5_notes+=("缺少门禁:${kw}(-2)")
    fi
done

# 5.3 自动化评分器就绪 (5 分)
[ -f tests/score.sh ] || { s5=$((s5 - 5)); d5_notes+=("缺少score.sh(-5)"); }
[ "$s5" -lt 0 ] && s5=0

# ==============================================================================
# 汇总输出
# ==============================================================================
total=$((s1 + s2 + s3 + s4 + s5))

printf '============================================================\n'
printf ' XMG 工程质量评分报告 (版本: v%s)\n' "${ver:-unknown}"
printf '============================================================\n'
printf ' 1. 语法与静态安全门禁   : %2d / 20  %s\n' "$s1" "${d1_notes[*]:-OK}"
printf ' 2. 低配零Fork性能规范   : %2d / 20  %s\n' "$s2" "${d2_notes[*]:-OK}"
printf ' 3. 跨平台与边界健壮性   : %2d / 20  %s\n' "$s3" "${d3_notes[*]:-OK}"
printf ' 4. 单元测试与核心覆盖度 : %2d / 20  %s (%s)\n' "$s4" "${d4_notes[*]:-OK}" "$test_summary"
printf ' 5. 工程规范与交付一致性 : %2d / 20  %s\n' "$s5" "${d5_notes[*]:-OK}"
printf -- '------------------------------------------------------------\n'
printf ' 综合总分                : %3d / 100\n' "$total"
printf '============================================================\n'

if [ "$SKIP_TESTS" -eq 1 ]; then
    printf '注：跳过了全量测试，分数不代表测试通过。\n'
fi
[ "$total" -eq 100 ]

}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    _score_main "$@"
fi
