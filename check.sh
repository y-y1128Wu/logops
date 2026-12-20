#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "用法: $0 [-h|--help]"
  echo "巡检磁盘、内存、web 容器和端口"
  echo "退出码: 0 正常; 1 异常; 2 参数错误"
}

if (( $# == 1 )) && [[ $1 == -h || $1 == --help ]]; then
  usage
  exit 0
fi
if (( $# )); then usage >&2; exit 2; fi

cd -- "$(dirname -- "$0")"
export LC_ALL=C

die() { echo "巡检失败: $*" >&2; exit 1; }

# 1. 读取配置文件
[[ -r .env ]] || die '请先执行 ./init.sh 生成 .env'

unset WEB_PORT DISK_THRESHOLD MEM_THRESHOLD ALERT_LOG

while IFS='=' read -r key value || [[ -n $key ]]; do
  case "$key" in
    WEB_PORT|DISK_THRESHOLD|MEM_THRESHOLD|ALERT_LOG)
      printf -v "$key" '%s' "${value%$'\r'}" ;;
  esac
done < .env

[[ ${ALERT_LOG:-} != /* && -n ${ALERT_LOG:-} && $ALERT_LOG != *..* ]] ||
  die 'ALERT_LOG 应为相对路径且不含 ..'

mkdir -p -- "$(dirname -- "$ALERT_LOG")" ||
  die '无法创建告警目录'

# 2. 定义日志及告警函数
rc=0

log() {
  printf '[%s] %s\n' "$(date '+%F %T')" "$*"
}

alert() {
  rc=1
  log "ALERT: $*"
  log "ALERT: $*" >> "$ALERT_LOG" ||
    die "无法写入 $ALERT_LOG"
}

# 3. 检查配置参数是否合法
for key in DISK_THRESHOLD MEM_THRESHOLD WEB_PORT; do
  value=${!key:-}
  max=100
  if [[ $key == WEB_PORT ]]; then max=65535; fi
  if [[ ! $value =~ ^[1-9][0-9]{0,4}$ ]] || (( value > max )); then
    alert "$key 缺失或超出 1–$max"
    exit 1
  fi
done

# 4. 检查磁盘使用率
if use=$(df -P / | awk 'NR==2 {sub(/%$/,"",$5); print $5}') && [[ $use =~ ^[0-9]+$ ]]; then
  log "磁盘使用率: $use%"
  if (( use > DISK_THRESHOLD )); then
    alert "磁盘 $use% 超过阈值 $DISK_THRESHOLD%"
  fi
else
  alert "磁盘采集失败"
fi

# 5. 检查内存使用率
if mem=$(free | awk '/^Mem:/ && $2>0 && $3~/^[0-9]+$/ {printf "%d",$3/$2*100}') && [[ $mem =~ ^[0-9]+$ ]]; then
  log "内存使用率: $mem%"
  if (( mem > MEM_THRESHOLD )); then
    alert "内存 $mem% 超过阈值 $MEM_THRESHOLD%"
  fi
else
  alert "内存采集失败"
fi

# 6. 检查 web 容器
if ! services=$(docker compose ps --services --status running); then
  alert "无法查询 Docker Compose 状态"
elif grep -Fxq web <<< "$services"; then
  log "web 容器运行中"
else
  alert "web 容器未运行"
fi

# 7. 检查端口监听
if ! sockets=$(ss -H -ltn); then
  alert "无法查询 TCP 监听端口"
elif awk -v p=":$WEB_PORT" '$4 ~ (p "$"){ok=1} END{exit !ok}' <<< "$sockets"; then
  log "端口 $WEB_PORT 监听中"
else
  alert "端口 $WEB_PORT 未监听"
fi

# 8. 输出巡检结果
if (( rc )); then
  log "巡检异常，详见 $ALERT_LOG"
else
  log "巡检通过"
fi

exit "$rc"
