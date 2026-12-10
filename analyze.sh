#!/usr/bin/env bash
# =============================================================================
# analyze.sh —— 访问日志分析（课程设计 M2，负责人：脚本开发 B）
# 严格遵循《接口冻结值（表1）》与 4.4 技术约束
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

VERSION="1.1.0"
SCRIPT_DIR=$(cd -- "$(dirname -- "$0")" && pwd)

# 默认参数
LOG="${LOG_FILE:-}"
TOP="${TOP_N:-10}"
OUT="${OUT_DIR:-$SCRIPT_DIR/out}"

# ------------------------------- 日志与报错 ---------------------------------
log()  { printf '[%s] %s\n'      "$(date +%T)" "$*"; }
warn() { printf '[%s] 警告: %s\n' "$(date +%T)" "$*" >&2; }
die()  { printf '[%s] 错误: %s\n' "$(date +%T)" "$*" >&2; exit 1; }

usage() {
  cat <<'USAGE'
用法: analyze.sh [选项]

选项:
  -log, --log PATH   待分析的日志文件（必填，支持 .gz）
  --top N            榜单条数，正整数（默认 10）
  --out DIR          报告输出目录（默认 <脚本目录>/out）
  -h, --help         显示本帮助并退出
USAGE
}

die_usage() {
  printf '[%s] 参数错误: %s\n\n' "$(date +%T)" "$*" >&2
  usage >&2
  exit 2
}

need() { command -v "$1" >/dev/null 2>&1 || die "缺少依赖命令: $1"; }

# ------------------------------- 参数解析 -----------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    # 兼容规范要求的 -log 和 --log
    -log|--log)  [[ $# -ge 2 ]] || die_usage "--log 需要一个文件路径"; LOG="$2"; shift 2 ;;
    --top)       [[ $# -ge 2 ]] || die_usage "--top 需要一个数字";     TOP="$2"; shift 2 ;;
    --out)       [[ $# -ge 2 ]] || die_usage "--out 需要一个目录";     OUT="$2"; shift 2 ;;
    -h|--help)   usage; exit 0 ;;
    *)           die_usage "未知参数: $1（用 --help 查看用法）" ;;
  esac
done

# ------------------------------- 前置校验 -----------------------------------
[[ -n "$LOG" ]] || die_usage "缺少必填参数 --log（用 --help 查看用法）"
[[ "$TOP" =~ ^[1-9][0-9]*$ ]] || die_usage "--top 必须是正整数，收到: $TOP"
[[ -e "$LOG" ]] || die "日志文件不存在: $LOG"
[[ -f "$LOG" ]] || die "不是普通文件: $LOG"
[[ -r "$LOG" ]] || die "日志文件不可读: $LOG"
[[ -s "$LOG" ]] || warn "日志文件是空文件: $LOG"

for c in awk sort uniq wc zcat tr date; do need "$c"; done

mkdir -p -- "$OUT" || die "无法创建输出目录: $OUT"
[[ -w "$OUT" ]] || die "输出目录不可写: $OUT"

# 统一读取入口
log_lines() { zcat -f -- "$LOG" | tr -d '\r'; }

REPORT="$OUT/report.md"
CSV="$OUT/summary.csv"

# ------------------------------- 指标计算（严格对齐表1） --------------------------
# 1) 总请求数：非空行数
total=$(log_lines | awk 'NF' | wc -l | tr -d ' ')

# 2) 独立 IP 数：$1 去重
ips=$(log_lines | awk 'NF { print $1 }' | sort -u | wc -l | tr -d ' ')

# 3) TOP N URL：$7 原样
top_rows=$(log_lines \
  | awk 'NF >= 7 && $7 != "-" { c[$7]++ } END { for (u in c) printf "%d\t%s\n", c[u], u }' \
  | sort -k1,1nr -k2,2)

# 4) 状态码分布：$9 统计
status_rows=$(log_lines \
  | awk 'NF >= 9 && $9 ~ /^[0-9][0-9][0-9]$/ { c[$9]++ } END { for (s in c) printf "%s %d\n", s, c[s] }' \
  | sort -k2,2nr -k1,1n)

# 5) 5xx 错误：$9 以 5 开头
n5xx=$(log_lines | awk 'NF >= 9 && $9 ~ /^5/' | wc -l | tr -d ' ')

# 6) 按小时趋势：按冒号切 $4 取第二段
hourly_rows=$(log_lines \
  | awk 'NF >= 4 && $4 ~ /^\[/ {
           n = split($4, t, ":")
           if (n >= 2 && t[2] ~ /^[0-9][0-9]$/) c[t[2]]++
         }
         END { for (i = 0; i < 24; i++) { k = sprintf("%02d", i); if (c[k] > 0) printf "%s,%d\n", k, c[k] } }')

# ------------------------------- 生成 summary.csv (严格按契约) --------------------
{
  # 写入 UTF-8 BOM 防 Excel 乱码
  printf '\xef\xbb\xbf'
  # 表头严格要求为：section,item,value
  printf 'section,item,value\n'
  printf '总览,总请求数,%d\n' "$total"
  printf '总览,独立IP数,%s\n' "$ips"
  printf '总览,5xx错误数,%s\n' "$n5xx"
  
  # 把 TOP N 也塞进 csv，方便看板读取
  printf '%s\n' "$top_rows" | awk -v n="$TOP" 'NR <= n && NF {
      i = index($0, "\t")
      if (i == 0) next
      printf "TOP页面,\"%s\",%s\n", substr($0, i + 1), substr($0, 1, i - 1)
    }'
} > "$CSV"

# ------------------------------- 生成 report.md (六节固定顺序) --------------------
{
  printf '# 日志分析报告\n\n'
  
  printf '## 1. 总览\n'
  printf '| 指标 | 数值 |\n| --- | --- |\n'
  printf '| 总请求数 | %d |\n' "$total"
  printf '| 独立 IP 数 | %s |\n' "$ips"
  printf '\n'

  printf '## 2. TOP %s 页面\n' "$TOP"
  printf '| 排名 | URL | 请求数 |\n| --- | --- | --- |\n'
  printf '%s\n' "$top_rows" | awk -v n="$TOP" 'NR <= n && NF {
      i = index($0, "\t")
      if (i == 0) next
      printf "| %d | `%s` | %d |\n", NR, substr($0, i + 1), substr($0, 1, i - 1)
    }'
  if [[ -z "$top_rows" ]]; then printf '| - | （无数据） | 0 |\n'; fi
  printf '\n'

  printf '## 3. 状态码分布\n'
  printf '| 状态码 | 次数 |\n| --- | --- |\n'
  printf '%s\n' "$status_rows" | awk 'NF == 2 { printf "| %s | %d |\n", $1, $2 }'
  if [[ -z "$status_rows" ]]; then printf '| - | 0 |\n'; fi
  printf '\n'

  printf '## 4. 5xx 错误明细\n'
  printf '共发现 **%s** 条 5xx 错误。\n\n' "$n5xx"
  printf '\n'

  printf '## 5. 按小时访问趋势\n'
  printf '| 小时 | 请求数 |\n| --- | --- |\n'
  printf '%s\n' "$hourly_rows" | awk -F, '{ printf "| %s 点 | %d |\n", $1, $2 }'
  if [[ -z "$hourly_rows" ]]; then printf '| - | 0 |\n'; fi
  printf '\n'

  printf '## 6. 生成时间\n'
  printf '%s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
} > "$REPORT"

log "✅ 分析完成！"
printf '  报告: %s\n  汇总: %s\n' "$REPORT" "$CSV"
