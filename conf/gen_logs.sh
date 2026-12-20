#!/usr/bin/env bash
# 生成10万行Nginx模拟访问日志
set -euo pipefail

if (( $# == 1 )) && [[ $1 == --help || $1 == -h ]]; then
  echo "用法: ./conf/gen_logs.sh"
  echo "功能: 生成10万行Nginx模拟访问日志"
  exit 0
fi

if (( $# )); then
  echo "错误: 不支持的参数 $1，请使用 --help" >&2
  exit 2
fi

cd "$(dirname "$0")/.."

# 读取日志路径配置
OUT="data/logs/sample_access.log"

if [[ -r .env ]]; then
  while IFS='=' read -r key value || [[ -n $key ]]; do
    if [[ $key == SAMPLE_LOG ]]; then
      OUT=${value%$'\r'}
    fi
    if [[ $key == LOG_FILE ]]; then
      live=${value%$'\r'}
    fi
  done < .env
fi

# 防止覆盖正式日志
if [[ -z $OUT || $OUT == /* || $OUT == *..* || -d $OUT ]] ||
   [[ $(realpath -m -- "$OUT") == "$(realpath -m -- "${live:-data/logs/access.log}")" ]]; then
  echo "样例路径无效或与正式日志冲突" >&2
  exit 1
fi

mkdir -p -- "$(dirname -- "$OUT")"
tmp=$(mktemp -- "$OUT.tmp.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT

PAGES=("/" "/index.html" "/course.html" "/login" "/api/list")
CODES=(200 200 200 404 500)
METHODS=(GET GET POST)

for ((i=0; i<100000; i++)); do
  ip="192.168.$((RANDOM % 10)).$((RANDOM % 255))"
  day=$((RANDOM % 7 + 10))
  hour=$((RANDOM % 24))
  min=$((RANDOM % 60))
  sec=$((RANDOM % 60))
  page=${PAGES[$((RANDOM % ${#PAGES[@]}))]}
  code=${CODES[$((RANDOM % ${#CODES[@]}))]}
  method=${METHODS[$((RANDOM % ${#METHODS[@]}))]}
  size=$((RANDOM % 5000 + 100))

  printf '%s - - [%02d/May/2025:%02d:%02d:%02d +0800] "%s %s HTTP/1.1" %s %s\n' \
    "$ip" "$day" "$hour" "$min" "$sec" "$method" "$page" "$code" "$size"
done >> "$tmp"

# 验证日志完整性后再替换
[[ $(wc -l < "$tmp") == 100000 ]] || {
  echo "日志行数异常" >&2
  exit 1
}

chmod 644 "$tmp"
mv -fT -- "$tmp" "$OUT"

echo "生成完成：$(wc -l < "$OUT") 行"
