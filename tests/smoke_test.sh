#!/usr/bin/env bash
# =============================================================================
# smoke_test.sh —— analyze.sh 的自动化冒烟测试（29 项断言）
#
# 用法:
#   ./tests/smoke_test.sh
#
# 覆盖：--help、缺参、未知参数、--top 非法、文件不存在、目录、空日志、.gz、
#       Windows 换行、路径带空格、坏行、无 5xx、--top 生效、异目录执行、重复执行
# =============================================================================
set -uo pipefail

cd "$(dirname -- "$0")/.." || exit 1
ROOT=$(pwd)
SCRIPT="$ROOT/analyze.sh"
WORK=$(mktemp -d)
trap 'rm -rf -- "$WORK"' EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  [PASS] %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  [FAIL] %s  （%s）\n' "$1" "$2"; }

# 跑一条命令并断言退出码：expect_exit "描述" 期望码 命令...
expect_exit() {
  local desc=$1 want=$2
  shift 2
  "$@" >/dev/null 2>&1
  local rc=$?
  if [[ $rc -eq $want ]]; then ok "$desc"; else bad "$desc" "exit=$rc 期望=$want"; fi
}

# 断言报告里出现（或不出现）某段文本：expect_grep "描述" "文本" 文件
expect_grep() {
  local desc=$1 pat=$2 file=$3
  if grep -qF -- "$pat" "$file"; then ok "$desc"; else bad "$desc" "报告中未找到: $pat"; fi
}
expect_no_grep() {
  local desc=$1 pat=$2 file=$3
  if grep -qF -- "$pat" "$file"; then bad "$desc" "报告中不应出现: $pat"; else ok "$desc"; fi
}

# ---- 准备数据：5000 行样例日志（跑得快，指标关系不变） ----------------------
LOG="$WORK/access.log"
"$ROOT/tools/gen_sample_log.sh" 5000 "$LOG" >/dev/null || { echo "无法生成样例日志"; exit 1; }

echo "== 1. 参数与帮助 =="
expect_exit "--help 返回 0" 0 "$SCRIPT" --help
expect_exit "完全不传参数 → 2（缺 --log）" 2 "$SCRIPT"
expect_exit "未知参数 → 2" 2 "$SCRIPT" --bogus
expect_exit "--log 后面没值 → 2" 2 "$SCRIPT" --log
expect_exit "--top 0 → 2" 2 "$SCRIPT" --log "$LOG" --top 0
expect_exit "--top abc → 2" 2 "$SCRIPT" --log "$LOG" --top abc

echo "== 2. 文件校验 =="
expect_exit "日志不存在 → 1" 1 "$SCRIPT" --log "$WORK/nope.log"
expect_exit "日志是目录 → 1" 1 "$SCRIPT" --log "$WORK"

echo "== 3. 正常分析 =="
OUT1="$WORK/out1"
expect_exit "5000 行日志分析成功 → 0" 0 "$SCRIPT" --log "$LOG" --top 5 --out "$OUT1"
expect_grep "report.md 已生成" "# 访问日志分析报告" "$OUT1/report.md"
expect_grep "summary.csv 已生成" "总请求数,5000" "$OUT1/summary.csv"
top_rows=$(sed -n '/^## 2\./,/^## 3\./p' "$OUT1/report.md" | grep -c '^| [0-9]')
[[ $top_rows -eq 5 ]] && ok "--top 5 只输出 5 行" || bad "--top 5 只输出 5 行" "实际 $top_rows 行"

echo "== 4. 边界数据 =="
: > "$WORK/empty.log"
expect_exit "空日志 → 0（业务上允许，只告警）" 0 "$SCRIPT" --log "$WORK/empty.log" --out "$WORK/out_empty"
expect_grep "空日志报告总请求为 0" "| 总请求数 | 0 |" "$WORK/out_empty/report.md"

gzip -c -- "$LOG" > "$WORK/access.log.gz"
expect_exit ".gz 日志 → 0" 0 "$SCRIPT" --log "$WORK/access.log.gz" --out "$WORK/out_gz"
expect_grep ".gz 与普通文件结果一致" "总请求数,5000" "$WORK/out_gz/summary.csv"

sed 's/$/\r/' "$LOG" > "$WORK/crlf.log"
expect_exit "Windows 换行(CRLF)日志 → 0" 0 "$SCRIPT" --log "$WORK/crlf.log" --out "$WORK/out_crlf"
expect_grep "CRLF 日志状态码仍被正确识别" "| 200 |" "$WORK/out_crlf/report.md"
expect_grep "CRLF 没有被当成坏行" "| 无法解析行数 | 0 |" "$WORK/out_crlf/report.md"

awk '$9 !~ /^5/' "$LOG" > "$WORK/no5xx.log"
expect_exit "无 5xx 的日志 → 0" 0 "$SCRIPT" --log "$WORK/no5xx.log" --out "$WORK/out_no5xx"
expect_grep "无 5xx 时报告明确写出来" "（无 5xx）" "$WORK/out_no5xx/report.md"

cp -- "$LOG" "$WORK/bad.log"
printf 'garbage line\n\npartial 200\n' >> "$WORK/bad.log"
expect_exit "含坏行的日志 → 0 且不崩" 0 "$SCRIPT" --log "$WORK/bad.log" --out "$WORK/out_bad"
expect_grep "坏行被如实计数" "| 无法解析行数 | 2 |" "$WORK/out_bad/report.md"

mkdir -p "$WORK/dir with space"
cp -- "$LOG" "$WORK/dir with space/a b.log"
expect_exit "路径带空格 → 0" 0 "$SCRIPT" --log "$WORK/dir with space/a b.log" --out "$WORK/out space"
expect_grep "路径带空格时报告正常" "总请求数,5000" "$WORK/out space/summary.csv"

echo "== 5. 可重复执行与异目录执行 =="
expect_exit "重复执行第二次也成功" 0 "$SCRIPT" --log "$LOG" --out "$WORK/out1"
[[ $(grep -c '^## 2\.' "$WORK/out1/report.md") -eq 1 ]] \
  && ok "重复执行不追加、只覆盖" || bad "重复执行不追加、只覆盖" "## 2. 出现了多次"

mkdir -p "$WORK/repo"
cp -- "$SCRIPT" "$WORK/repo/analyze.sh"
( cd "$WORK" && "$WORK/repo/analyze.sh" --log "$LOG" >/dev/null 2>&1 )
if [[ -f "$WORK/repo/out/report.md" ]]; then
  ok "从其他目录执行时，默认输出落在脚本所在目录的 out/"
else
  bad "从其他目录执行时，默认输出落在脚本所在目录的 out/" "没找到 $WORK/repo/out/report.md"
fi

( cd "$WORK" && "$SCRIPT" --log "$LOG" --out relout >/dev/null 2>&1 )
if [[ -f "$WORK/relout/report.md" ]]; then
  ok "相对路径 --out 按当前工作目录解析"
else
  bad "相对路径 --out 按当前工作目录解析" "没找到 $WORK/relout/report.md"
fi

echo
printf '通过 %d 项，失败 %d 项\n' "$PASS" "$FAIL"
[[ $FAIL -eq 0 ]] || exit 1
