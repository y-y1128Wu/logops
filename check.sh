#!/usr/bin/env bash
# check.sh - 系统巡检脚本
set -euo pipefail
cd "$(dirname "$0")"

# 1. 设置报警阈值
DISK_THRESHOLD="${DISK_THRESHOLD:-80}" # 磁盘超80%报警
MEM_THRESHOLD="${MEM_THRESHOLD:-90}"   # 内存超90%报警
WEB_PORT="${WEB_PORT:-8080}"           # 检查8080端口
ALERT_LOG="out/alert.log"              # 报警记录写这里
mkdir -p out

# 2. 定义日志打印工具
log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %T')" "$*"; }
alert() {
  local msg="$*"
  log "ALERT: $msg"
  printf '[%s] ALERT: %s\n' "$(date '+%Y-%m-%d %T')" "$msg" >> "$ALERT_LOG"
}

# 3. 支持 --help 提示
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  echo "用法: $0"
  echo "巡检磁盘、内存、web容器、端口状态。"
  echo "退出码: 0 全部正常; 1 有异常"
  exit 0
fi

rc=0 # 准备一个变量记录状态，0代表没事，1代表出事

# 4. 检查磁盘
use=$(df -P / | awk 'NR==2{gsub(/%/,"",$5); print $5}')
log "磁盘使用率: ${use}%"
if [[ "$use" -gt "$DISK_THRESHOLD" ]]; then
  alert "磁盘 ${use}% 超过阈值 ${DISK_THRESHOLD}%"
  rc=1
fi

# 5. 检查内存
mem=$(free | awk '/Mem:/{printf "%d", $3/$2*100}')
# 如果上面抓取不到，换一种兼容写法
if [[ -z "$mem" || "$mem" == "0" ]]; then
  mem=$(free | awk 'NR==2{printf "%d", $3/$2*100}')
fi
log "内存使用率: ${mem}%"
if [[ "$mem" -gt "$MEM_THRESHOLD" ]]; then
  alert "内存 ${mem}% 超过阈值 ${MEM_THRESHOLD}%"
  rc=1
fi

# 6. 检查容器
if command -v docker >/dev/null 2>&1; then
  if docker compose ps --status running 2>/dev/null | grep -q web; then
    log "web 容器运行中"
  else
    alert "web 容器未运行"
    rc=1
  fi
else
  alert "未找到 Docker 命令，请检查 Docker 是否安装"
  rc=1
fi

# 7. 检查端口
if ss -ltn 2>/dev/null | awk '{print $4}' | grep -q ":${WEB_PORT}$"; then
  log "端口 ${WEB_PORT} 监听中"
else
  alert "端口 ${WEB_PORT} 未监听"
  rc=1
fi

# 8. 结局
if [[ $rc -eq 0 ]]; then
  log "巡检通过，全部正常"
else
  log "巡检发现异常，详见 $ALERT_LOG"
fi

exit $rc
