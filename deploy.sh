#!/usr/bin/env bash
# =============================================================================
# deploy.sh —— 一键部署流水线（M5，第 4 周定稿版）
#
#   正常流程：载入配置 -> 前置检查 -> build -> up -d -> 等待 healthy
#             -> 调用 analyze.sh -> 校验报告 -> 打印访问地址
#   停止流程：./deploy.sh --down  停止并移除容器/网络（保留 out/、data/logs/）
#
# 交付点（对照任务进度表第 1-4 周）：
#   * compose 启停：up -d 起服务，--down 停服务
#   * 退出码捕获：每个外部命令的返回码都被记录并在失败阶段报出
#   * 调用 analyze：参数严格按接口约定 --log / --top / --out
#   * 失败保护：build/up/healthy/analyze 任一步失败都明确报错；
#     容器启动后的失败默认 down 回滚（--keep-on-error 可保留现场）
#   * 日志兜底：LOG_FILE 缺失时用 conf/gen_logs.sh 生成并复制，干净 clone 可跑
#   * 日志权限：up 前自动修复 bind mount 的日志目录/文件权限，兼容非 root nginx
#   * 异常捕获：ERR 陷阱兜底、INT/TERM 信号也先回滚再退出
#
# 接口遵循《表1 接口冻结值》：
#   service=web、image=logops-web:1.0、network=logops-net、
#   容器内 8080、宿主 ${WEB_PORT}:8080、healthcheck 127.0.0.1:8080。
# 退出码：0 成功 | 1 依赖缺失或运行失败 | 2 参数错误
# =============================================================================
set -Eeuo pipefail

SCRIPT_NAME="${0##*/}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_NAME SCRIPT_DIR

# ---- 接口冻结值（表1）----
readonly ENV_FILE=".env"
readonly COMPOSE_FILE="compose.yml"
readonly SERVICE_NAME="web"
readonly IMAGE_NAME="logops-web:1.0"
readonly NETWORK_NAME="logops-net"
readonly CONTAINER_PORT=8080
readonly ANALYZE_SCRIPT="./analyze.sh"
readonly LOG_GENERATOR="conf/gen_logs.sh"
readonly REQUIRED_KEYS=(WEB_PORT LOG_FILE SAMPLE_LOG OUT_DIR TOP_N \
  DISK_THRESHOLD MEM_THRESHOLD ALERT_LOG)
# compose 命令前缀：--env-file 保证 compose 与脚本读同一份 .env
readonly COMPOSE_CMD=(docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE")

# 健康等待参数：120s 足够覆盖首次构建后的冷启动，可用 --timeout 覆盖
readonly HEALTH_INTERVAL=2
HEALTH_TIMEOUT=120

DRY_RUN=0
MODE="up" # up | down
DO_BUILD=1
DO_ANALYZE=1
KEEP_ON_ERROR=0 # 默认失败即回滚；置 1 时保留容器现场便于排查
STACK_TOUCHED=0 # 只要执行过 up（哪怕失败）就置 1，供回滚判断
FAILED=0
CURRENT_STAGE="准备"

usage() {
  cat <<EOF
用法: ./${SCRIPT_NAME} [选项]

一键部署 logops：build -> up -d -> 等待 healthy -> 执行 analyze -> 打印访问地址。
停止服务：./${SCRIPT_NAME} --down

选项:
  -h, --help        显示本帮助并退出
  -n, --dry-run     干跑：只打印将要执行的命令，不调用 docker
  --down, --stop    停止并移除容器与网络（保留 out/、data/logs/ 和数据卷）
  --no-build        跳过镜像构建，直接 up -d（C 已构建过镜像时用）
  --skip-analyze    只起服务、不调用 analyze.sh（与 C 联调时用）
  --keep-on-error   失败后保留容器现场便于排查（默认失败即回滚）
  --timeout SEC     健康检查等待秒数（默认 ${HEALTH_TIMEOUT}）

接口约定:
  * 服务名 ${SERVICE_NAME}；镜像 ${IMAGE_NAME}；网络 ${NETWORK_NAME}
  * 容器内端口 ${CONTAINER_PORT}；宿主映射 \${WEB_PORT}:${CONTAINER_PORT}
  * analyze 入参：--log "\$LOG_FILE" --top "\$TOP_N" --out "\$OUT_DIR"
  * 报告文件：\$OUT_DIR/report.md、\$OUT_DIR/summary.csv

失败处理:
  * 缺日志：LOG_FILE 不存在时，先调用 conf/gen_logs.sh 生成 sample_access.log，
    再复制为 LOG_FILE；两者都没有才失败
  * 日志权限：up 前自动给日志目录/文件补 a+rwX，避免非 root nginx 写 bind mount 被拒
  * build 失败：直接终止并报出返回码，不产生容器
  * up / 等待 healthy 失败：自动 down 回滚，保留 out/ 与 data/logs/
  * analyze 失败或未按接口产出报告：默认同样回滚；加 --keep-on-error 可保留服务
  * Ctrl-C / TERM：先回滚再退出，不留下半启动的容器
  * 容器启动后的失败会输出最近 50 行日志，便于定位

退出码: 0 成功 | 1 依赖缺失或运行失败 | 2 参数错误
EOF
}

# 时间戳先取到变量，避免命令替换的退出码被 printf 掩盖
ts() {
  date +%T
}

log() {
  local now
  now="$(ts)"
  printf '[%s] %s\n' "$now" "$*"
}

warn() {
  local now
  now="$(ts)"
  printf '[%s] 警告: %s\n' "$now" "$*" >&2
}

die() {
  local now
  now="$(ts)"
  FAILED=1
  printf '[%s] 错误: 阶段「%s」: %s\n' "$now" "$CURRENT_STAGE" "$*" >&2
  exit 1
}

# 参数错误统一出口：打印原因与用法，退出码 2
err() {
  local now
  now="$(ts)"
  printf '[%s] 参数错误: %s\n\n' "$now" "$*" >&2
  usage >&2
}

# 通用依赖检查
need() {
  local cmd="$1"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    die "缺少依赖: ${cmd}，请先安装（Ubuntu: sudo apt-get install -y ${cmd}）"
  fi
}

# 读取 .env：只接受 KEY=VALUE；忽略注释/空行，兼容 Windows 换行与成对引号
load_env() {
  local line key value lineno=0
  while IFS= read -r line || [[ -n $line ]]; do
    lineno=$((lineno + 1))
    line="${line%$'\r'}"
    [[ -z ${line//[[:space:]]/} ]] && continue
    [[ $line == \#* ]] && continue
    if [[ ! $line =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      warn "忽略 ${ENV_FILE} 第 ${lineno} 行：不是 KEY=VALUE 格式"
      continue
    fi
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"
    if ((${#value} >= 2)); then
      case "$value" in
        \"*\" | \'*\') value="${value:1:${#value}-2}" ;;
      esac
    fi
    printf -v "$key" '%s' "$value"
    # 间接导出：${key?} 展开为变量名，既避开 SC2163 又能在键缺失时立即报错
    export "${key?}"
  done <"$ENV_FILE"
}

# 变量缺失/为空：接口不一致直接失败（保证 C、D 读到同一套配置）
validate_env() {
  local key missing=0
  for key in "${REQUIRED_KEYS[@]}"; do
    if [[ -z ${!key-} ]]; then
      warn "${ENV_FILE} 缺少变量 ${key}"
      missing=1
    fi
  done
  if ((missing != 0)); then
    die "${ENV_FILE} 与接口冻结变量清单不一致，请对照 .env.example 修正"
  fi

  # 数值必须能参与运算；10# 前缀防止 08/09 被当作非法八进制
  [[ $WEB_PORT =~ ^[0-9]+$ ]] || die "WEB_PORT 取值非法: '${WEB_PORT}'"
  ((10#$WEB_PORT >= 1 && 10#$WEB_PORT <= 65535)) || die "WEB_PORT 越界: ${WEB_PORT}"
  [[ $TOP_N =~ ^[0-9]+$ ]] || die "TOP_N 取值非法: '${TOP_N}'"
  ((10#$TOP_N >= 1 && 10#$TOP_N <= 1000)) || die "TOP_N 越界: ${TOP_N}"
  [[ $DISK_THRESHOLD =~ ^[0-9]+$ ]] || die "DISK_THRESHOLD 取值非法: '${DISK_THRESHOLD}'"
  ((10#$DISK_THRESHOLD >= 1 && 10#$DISK_THRESHOLD <= 100)) || die "DISK_THRESHOLD 越界: ${DISK_THRESHOLD}"
  [[ $MEM_THRESHOLD =~ ^[0-9]+$ ]] || die "MEM_THRESHOLD 取值非法: '${MEM_THRESHOLD}'"
  ((10#$MEM_THRESHOLD >= 1 && 10#$MEM_THRESHOLD <= 100)) || die "MEM_THRESHOLD 越界: ${MEM_THRESHOLD}"
}

# 宿主端口占用检查：提前失败，比让 compose 在 build 之后报错更省时间。
# 若本项目的 web 已经在运行，则允许重复部署（幂等要求），不误报占用。
check_host_port() {
  ((DRY_RUN == 0)) || return 0

  local running listeners
  running="$("${COMPOSE_CMD[@]}" ps --status running -q "$SERVICE_NAME" 2>/dev/null || true)"
  if [[ -n $running ]]; then
    return 0
  fi
  if ! command -v ss >/dev/null 2>&1; then
    warn "未安装 ss（iproute2），跳过宿主端口占用预检；端口冲突将由 compose 报错"
    return 0
  fi
  listeners="$(ss -H -ltn "sport = :${WEB_PORT}" 2>/dev/null || true)"
  if [[ -n $listeners ]]; then
    die "宿主端口 ${WEB_PORT} 已被占用，请修改 .env 的 WEB_PORT，或先停止占用该端口的进程"
  fi
}

# 文件缺失：dry-run 只警告（此时不碰 docker），真实部署直接失败
require_file() {
  local path="$1" hint="${2:-}"
  if [[ -f $path ]]; then
    return 0
  fi
  if ((DRY_RUN == 1)); then
    warn "缺少 ${path}${hint}（dry-run 继续；正式部署会在此失败）"
    return 0
  fi
  die "缺少 ${path}${hint}"
}

# 干净 clone 的 data/logs/*.log 被 .gitignore 忽略，deploy 直接跑会缺文件。
# 与 init.sh 保持同一约定：有 LOG_GENERATOR 就生成样例，再复制成 LOG_FILE；
# LOG_FILE 已存在时绝不覆盖（幂等）。
ensure_log_file() {
  [[ -f $LOG_FILE ]] && return 0

  if [[ -f $LOG_GENERATOR ]]; then
    if [[ ! -f $SAMPLE_LOG ]]; then
      log "未找到 ${LOG_FILE}，调用 ${LOG_GENERATOR} 生成模拟日志（10 万行，可能需要几分钟）"
      if [[ -x $LOG_GENERATOR ]]; then
        "$LOG_GENERATOR" || return 1
      else
        bash "$LOG_GENERATOR" || return 1
      fi
    else
      log "未找到 ${LOG_FILE}，复用已有 ${SAMPLE_LOG}"
    fi
  elif [[ ! -f $SAMPLE_LOG ]]; then
    return 1
  fi

  [[ -f $SAMPLE_LOG ]] || return 1
  mkdir -p -- "$(dirname -- "$LOG_FILE")" || return 1
  cp -- "$SAMPLE_LOG" "$LOG_FILE" || return 1
  log "已生成日志: ${LOG_FILE}（来源 ${SAMPLE_LOG}）"
}

# 宿主日志目录/文件默认由当前用户创建（常见 644），而 nginx 容器以非 root 用户运行，
# 直接 bind mount 会写不进去。这里只做最小修复：目录可读写进入，日志文件可读写。
# 生产环境更推荐按容器 UID chown；课程演示环境用 a+rwX 保证干净 clone 可一键跑通。
prepare_log_permissions() {
  ((DRY_RUN == 0)) || return 0

  local log_dir
  log_dir="$(dirname -- "$LOG_FILE")"
  [[ -d $log_dir ]] || return 0

  chmod a+rwx -- "$log_dir" 2>/dev/null || warn "无法设置日志目录权限: ${log_dir}"
  if [[ -f $LOG_FILE ]]; then
    chmod a+rw -- "$LOG_FILE" 2>/dev/null || warn "无法设置日志文件权限: ${LOG_FILE}"
  fi
  find "$log_dir" -maxdepth 1 -type f -name '*.log' -exec chmod a+rw -- {} + 2>/dev/null || true
}

# 统一执行入口：记录返回码；非 0 进入失败处理（含回滚）
run() {
  if ((DRY_RUN == 1)); then
    log "[dry-run] $*"
    return 0
  fi
  log "执行: $*"
  local rc=0
  "$@" || rc=$?
  if ((rc != 0)); then
    fail_stage "$rc"
  fi
}

# 失败统一出口：报出阶段与返回码 -> 回滚 -> exit 1
fail_stage() {
  local rc="${1:-1}" now
  now="$(ts)"
  FAILED=1
  printf '[%s] 错误: 阶段「%s」失败（命令退出码 %s）\n' \
    "$now" "$CURRENT_STAGE" "$rc" >&2
  # 服务已尝试启动时，先抓最近日志再回滚，避免现场被清掉
  if ((STACK_TOUCHED == 1 && DRY_RUN == 0)); then
    printf '[%s] 排查: %s logs --tail=50 %s\n' \
      "$now" "${COMPOSE_CMD[*]}" "$SERVICE_NAME" >&2
    warn "收集 ${SERVICE_NAME} 最近日志，便于定位："
    "${COMPOSE_CMD[@]}" logs --tail=50 "$SERVICE_NAME" 2>&1 || true
  fi
  if ((KEEP_ON_ERROR == 1)); then
    warn "按 --keep-on-error 保留容器现场；排查后执行 ./${SCRIPT_NAME} --down 停止"
  else
    rollback
  fi
  exit 1
}

# 事件驱动的兜底：未被 run 捕获的异常命令也要回滚，避免留下半启动的栈
# 配合 set -E，函数内部未捕获的失败也会进入这里。
on_error() {
  local rc=$?
  if ((FAILED == 1)); then
    exit "$rc"
  fi
  FAILED=1
  printf '[%s] 错误: 阶段「%s」异常退出（rc=%s）\n' \
    "$(ts)" "$CURRENT_STAGE" "$rc" >&2
  if ((KEEP_ON_ERROR == 1)); then
    warn "按 --keep-on-error 保留容器现场；排查后执行 ./${SCRIPT_NAME} --down 停止"
  else
    rollback
  fi
  exit 1
}

# Ctrl-C / kill：先回滚，避免留下半启动的容器；退出码按 shell 惯例 130/143
on_signal() {
  local sig="$1" rc="$2"
  trap - INT TERM
  FAILED=1
  printf '\n[%s] 收到 %s，终止部署并回滚\n' "$(ts)" "$sig" >&2
  rollback
  exit "$rc"
}

# 回滚只做 down，不带 -v：数据卷、out/、data/logs/ 一律保留
rollback() {
  if ((STACK_TOUCHED == 0 || DRY_RUN == 1)); then
    return 0
  fi
  warn "回滚：停止本次启动的容器与网络（保留 ${OUT_DIR:-out}/、data/logs/ 和数据卷）"
  if "${COMPOSE_CMD[@]}" down --remove-orphans; then
    warn "回滚完成"
  else
    warn "回滚失败，请手工执行: ${COMPOSE_CMD[*]} down --remove-orphans"
  fi
  STACK_TOUCHED=0
}

# ----------------------------------------------------------------------------
# 阶段 1：载入并校验配置
# ----------------------------------------------------------------------------
stage_env() {
  CURRENT_STAGE="载入配置"
  if [[ ! -f $ENV_FILE ]]; then
    die "缺少 ${ENV_FILE}，请先执行 ./init.sh 生成配置"
  fi
  load_env
  validate_env
  log "配置载入完成: WEB_PORT=${WEB_PORT} TOP_N=${TOP_N} OUT_DIR=${OUT_DIR}"
}

# ----------------------------------------------------------------------------
# 阶段 2：前置检查（依赖、文件、目录）
# ----------------------------------------------------------------------------
stage_preflight() {
  CURRENT_STAGE="前置检查"

  if ((DRY_RUN == 0)); then
    need docker
    docker compose version >/dev/null 2>&1 || die "缺少 docker compose v2（docker-compose-plugin）"
    docker info >/dev/null 2>&1 || die "docker 守护进程不可用（未运行或当前用户无权限），请启动 docker 并确认 docker info 可用"
  fi

  require_file "$COMPOSE_FILE" "（由容器与镜像负责人 C 交付）"
  if ((DRY_RUN == 0)) && [[ -f $COMPOSE_FILE ]]; then
    # 提前暴露 YAML / 变量插值错误，避免构建到一半才失败
    "${COMPOSE_CMD[@]}" config --quiet || die "compose.yml 校验失败（docker compose config）"
  fi

  if [[ $MODE == "up" ]]; then
    check_host_port
    if ((DO_ANALYZE == 1)); then
      require_file "$ANALYZE_SCRIPT" "（由脚本开发 B 交付）"
      if [[ ! -f $LOG_FILE ]]; then
        if ((DRY_RUN == 1)); then
          warn "缺少日志 ${LOG_FILE}（dry-run 继续；正式部署会尝试自动生成）"
        elif ! ensure_log_file; then
          die "缺少日志 ${LOG_FILE}，且自动生成失败（需要 ${LOG_GENERATOR} 或 ${SAMPLE_LOG}）"
        fi
      fi
    fi

    prepare_log_permissions

    if [[ ! -d $OUT_DIR ]]; then
      if ((DRY_RUN == 1)); then
        warn "输出目录 ${OUT_DIR} 不存在（dry-run 继续；正式部署会创建）"
      else
        mkdir -p -- "$OUT_DIR" || die "创建输出目录失败: ${OUT_DIR}"
        log "创建输出目录: ${OUT_DIR}/"
      fi
    fi
    if ((DRY_RUN == 0)) && [[ ! -w $OUT_DIR ]]; then
      die "输出目录 ${OUT_DIR} 不可写，请检查权限"
    fi
  fi

  log "前置检查通过"
}

# ----------------------------------------------------------------------------
# 阶段 3：构建镜像
# ----------------------------------------------------------------------------
stage_build() {
  CURRENT_STAGE="构建镜像"
  log "构建镜像 ${IMAGE_NAME}（docker compose build）"
  run "${COMPOSE_CMD[@]}" build
}

# ----------------------------------------------------------------------------
# 阶段 4：后台启动
# ----------------------------------------------------------------------------
stage_up() {
  CURRENT_STAGE="启动容器"
  STACK_TOUCHED=1
  local up_args=(up -d --remove-orphans)
  if ((DO_BUILD == 0)); then
    up_args+=(--no-build)
  fi
  log "启动服务 ${SERVICE_NAME}（宿主 ${WEB_PORT} -> 容器 ${CONTAINER_PORT}，网络 ${NETWORK_NAME}）"
  run "${COMPOSE_CMD[@]}" "${up_args[@]}"
}

# ----------------------------------------------------------------------------
# 阶段 5：等待健康检查通过
# ----------------------------------------------------------------------------
stage_wait_healthy() {
  CURRENT_STAGE="等待健康检查"

  if ((DRY_RUN == 1)); then
    log "[dry-run] 轮询 ${SERVICE_NAME} 健康状态，最长 ${HEALTH_TIMEOUT}s"
    return 0
  fi

  local start=$SECONDS deadline=$((SECONDS + HEALTH_TIMEOUT))
  local cid="" status="" last=""
  log "等待 ${SERVICE_NAME} 进入 healthy（最长 ${HEALTH_TIMEOUT}s，每 ${HEALTH_INTERVAL}s 轮询）"

  while ((SECONDS < deadline)); do
    # 用 -a 取容器：容器启动即崩溃时也要能看到 exited，而不是空等超时
    cid="$("${COMPOSE_CMD[@]}" ps -a -q "$SERVICE_NAME" 2>/dev/null || true)"
    cid="${cid%%$'\n'*}"
    if [[ -n $cid ]]; then
      # 区分三种情况：有 healthcheck 但还在 starting、没有配置 healthcheck（none）、
      # 以及容器已 exited。不能把“刚启动、Health 对象还没建好”误判成没有 healthcheck。
      status="$(docker inspect \
        --format '{{if .State.Health}}{{.State.Health.Status}}{{else if .Config.Healthcheck}}starting{{else}}none{{end}}' \
        "$cid" 2>/dev/null || true)"
      status="${status%$'\r'}"
      case "$status" in
        healthy)
          log "${SERVICE_NAME} 已 healthy（耗时 $((SECONDS - start))s）"
          return 0
          ;;
        unhealthy | exited | dead)
          warn "容器进入异常状态: ${status}"
          break
          ;;
        none)
          warn "容器没有 healthcheck（接口要求配置），无法确认服务可用"
          fail_stage 1
          ;;
        starting | running | created | restarting)
          # 继续轮询；超时仍失败
          ;;
        *)
          # 未知状态也继续观察，最终由超时兜底
          ;;
      esac
      if [[ $status != "$last" ]]; then
        log "当前状态: ${status:-未知}（已等待 $((SECONDS - start))s）"
        last="$status"
      fi
    fi
    sleep "$HEALTH_INTERVAL"
  done

  warn "${SERVICE_NAME} 未进入 healthy（最后状态: ${status:-未知}，已等待 $((SECONDS - start))s）"
  fail_stage 1
}

# ----------------------------------------------------------------------------
# 阶段 6：调用 analyze.sh 出报告
# ----------------------------------------------------------------------------
stage_analyze() {
  CURRENT_STAGE="生成报告"
  if ((DO_ANALYZE == 0)); then
    warn "按 --skip-analyze 跳过报告生成"
    return 0
  fi

  local cmd=()
  if [[ -x $ANALYZE_SCRIPT ]]; then
    cmd=("$ANALYZE_SCRIPT")
  else
    # git 在 Windows 上可能丢执行位；退化为 bash 调用，不改变接口
    warn "${ANALYZE_SCRIPT} 缺少执行位，改用 bash 调用"
    cmd=(bash "$ANALYZE_SCRIPT")
  fi
  local args=(--log "$LOG_FILE" --top "$TOP_N" --out "$OUT_DIR")
  if ((DRY_RUN == 1)); then
    log "[dry-run] ${cmd[*]} ${args[*]}"
    return 0
  fi
  log "执行: ${cmd[*]} ${args[*]}"

  local rc=0
  "${cmd[@]}" "${args[@]}" || rc=$?
  if ((rc != 0)); then
    FAILED=1
    printf '[%s] 错误: 阶段「生成报告」失败：analyze.sh 退出码 %s\n' "$(ts)" "$rc" >&2
    if ((KEEP_ON_ERROR == 1)); then
      warn "按 --keep-on-error 保留服务；排查后执行 ./${SCRIPT_NAME} --down 停止"
    else
      rollback
    fi
    exit 1
  fi

  # 按接口校验产物，防止 analyze "返回 0 但没出报告" 的静默成功
  local report="${OUT_DIR}/report.md"
  local csv="${OUT_DIR}/summary.csv"
  local miss=0
  [[ -s $report ]] || {
    warn "缺少或为空: ${report}"
    miss=1
  }
  [[ -s $csv ]] || {
    warn "缺少或为空: ${csv}"
    miss=1
  }
  if ((miss != 0)); then
    FAILED=1
    printf '[%s] 错误: analyze.sh 返回 0，但未按接口生成 report.md/summary.csv\n' "$(ts)" >&2
    printf '[%s] 报告问题请找脚本开发 B；本次部署按失败处理\n' "$(ts)" >&2
    if ((KEEP_ON_ERROR == 1)); then
      warn "按 --keep-on-error 保留服务；排查后执行 ./${SCRIPT_NAME} --down 停止"
    else
      rollback
    fi
    exit 1
  fi
  log "报告已生成: ${report}  ${csv}"
}

# ----------------------------------------------------------------------------
# 阶段 7：打印访问地址
# ----------------------------------------------------------------------------
stage_report() {
  CURRENT_STAGE="打印访问地址"
  local base="http://127.0.0.1:${WEB_PORT}"

  log "部署完成，服务已就绪"
  log "  访问地址: ${base}/"
  log "  报告页面: ${base}/report.md（conf/nginx.conf 将 out/ 映射到站点根目录）"
  log "  汇总文件: ${base}/summary.csv"
  log "  报告文件: ${OUT_DIR}/report.md  ${OUT_DIR}/summary.csv"
  log "  健康检查: 容器内 http://127.0.0.1:${CONTAINER_PORT}/"
  if ((DO_ANALYZE == 0)); then
    log "  说明: 本次使用 --skip-analyze，未生成新报告"
  fi
  if ((DRY_RUN == 1)); then
    warn "以上为 dry-run 结果，未真正启动容器"
  fi
}

# ----------------------------------------------------------------------------
# 停止流程：compose down
# ----------------------------------------------------------------------------
stage_down() {
  CURRENT_STAGE="停止服务"
  log "停止并移除 ${SERVICE_NAME} 容器与网络（${NETWORK_NAME}）"
  run "${COMPOSE_CMD[@]}" down --remove-orphans
  STACK_TOUCHED=0
  log "已停止；保留 ${OUT_DIR}/、data/logs/ 和数据卷（未执行 down -v）"
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      -h | --help)
        usage
        exit 0
        ;;
      -n | --dry-run) DRY_RUN=1 ;;
      --down | --stop) MODE="down" ;;
      --no-build) DO_BUILD=0 ;;
      --skip-analyze) DO_ANALYZE=0 ;;
      --keep-on-error) KEEP_ON_ERROR=1 ;;
      --timeout)
        (($# >= 2)) || {
          err "--timeout 需要一个正整数参数（秒）"
          exit 2
        }
        HEALTH_TIMEOUT="$2"
        shift
        ;;
      --timeout=*) HEALTH_TIMEOUT="${1#*=}" ;;
      --)
        shift
        break
        ;;
      -*)
        err "未知选项: $1"
        exit 2
        ;;
      *)
        err "不接受位置参数: $1"
        exit 2
        ;;
    esac
    shift
  done
  if (($# > 0)); then
    err "不接受位置参数: $1"
    exit 2
  fi
  if [[ ! $HEALTH_TIMEOUT =~ ^[1-9][0-9]*$ ]]; then
    err "--timeout 必须是正整数（秒），当前值: '${HEALTH_TIMEOUT}'"
    exit 2
  fi
  HEALTH_TIMEOUT=$((10#$HEALTH_TIMEOUT))
}

main() {
  parse_args "$@"

  if ! cd -- "$SCRIPT_DIR" 2>/dev/null; then
    die "无法进入脚本目录: ${SCRIPT_DIR}"
  fi
  trap on_error ERR
  trap 'on_signal INT 130' INT
  trap 'on_signal TERM 143' TERM

  if ((DRY_RUN == 1)); then
    log "部署开始（仓库: ${SCRIPT_DIR}，dry-run 模式）"
  else
    log "部署开始（仓库: ${SCRIPT_DIR}，模式: ${MODE}）"
  fi

  stage_env
  stage_preflight

  if [[ $MODE == "down" ]]; then
    stage_down
    return 0
  fi

  if ((DO_BUILD == 1)); then
    stage_build
  else
    warn "按 --no-build 跳过镜像构建"
  fi
  stage_up
  stage_wait_healthy
  stage_analyze
  stage_report
}

main "$@"
