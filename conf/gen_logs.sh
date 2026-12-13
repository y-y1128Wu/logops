#!/usr/bin/env bash
# 生成 10 万行 nginx 格式的假访问日志
set -euo pipefail

# 支持帮助信息
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    echo "用法: ./conf/gen_logs.sh"
    echo "功能: 生成 10 万行 Nginx 格式的模拟访问日志"
    echo "输出: data/logs/sample_access.log"
    exit 0
fi

# 检查是否传入了不支持的参数
if [[ $# -gt 0 ]]; then
    echo "错误: 不支持的参数 $1" >&2
    echo "请使用 --help 查看帮助信息" >&2
    exit 2
fi

cd "$(dirname "$0")/.."      # 确保不管在哪运行，都回到项目根目录

OUT="data/logs/sample_access.log"
mkdir -p data/logs           # 确保日志目录存在
: > "$OUT"                   # 清空之前的内容

PAGES=("/" "/index.html" "/course.html" "/login" "/api/list")
CODES=(200 200 200 404 500)  # 模拟正常、找不到、服务器错误
METHODS=(GET GET POST)

for i in $(seq 1 100000); do
  ip="192.168.$((RANDOM % 10)).$((RANDOM % 255))"
  day=$(( (RANDOM % 7) + 10 ))
  hour=$(( RANDOM % 24 ))
  min=$(( RANDOM % 60 ))
  sec=$(( RANDOM % 60 ))
  page=${PAGES[$((RANDOM % ${#PAGES[@]}))]}
  code=${CODES[$((RANDOM % ${#CODES[@]}))]}
  method=${METHODS[$((RANDOM % ${#METHODS[@]}))]}
  size=$(( RANDOM % 5000 + 100 ))
  printf '%s - - [%02d/May/2025:%02d:%02d:%02d +0800] "%s %s HTTP/1.1" %s %s\n' \
    "$ip" "$day" "$hour" "$min" "$sec" "$method" "$page" "$code" "$size"
done >> "$OUT"

echo "生成完成：$(wc -l < "$OUT") 行"
