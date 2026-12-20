#!/usr/bin/env bash
# =============================================================================
# init.sh —— logops 初始化（M1，第 4 周定稿版）
#
#   1) 依赖检查：bash / docker（含 compose v2）/ awk / sed / grep
#   2) 目录创建：data/logs  out  conf（幂等，已存在不报错）
#   3) 配置生成：.env.example -> .env，自动填充随机密码占位符
#   4) 配置校验：8 个冻结变量齐全、取值合法（与 C/D 的读取口径一致）
#   5) 幂等保护：已存在的 .env 不覆盖；仅 --force 重建且先备份
#   6) 日志兜底：LOG_FILE 缺失且 conf/gen_logs.sh 存在时，自动生成并复制
#
# 第 1-4 周 A 岗交付：依赖检查、目录创建、完整 .env、参数与退出码、
# 幂等、路径/数值校验、日志自动生成、注释与提示打磨。
#
# 接口依据《表1 接口冻结值》：路径、变量名、退出码不得擅自变更。
# 退出码：0 成功 | 1 依赖缺失或运行失败 | 2 参数错误
# =============================================================================
set -euo pipefail

SCRIPT_NAME="${0##*/}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_NAME SCRIPT_DIR

# ---- 接口冻结值（表1）：目录、模板、变量清单 ----
readonly ENV_FILE=".env"
readonly ENV_TEMPLATE=".env.example"
readonly LOG_DIR="data/logs"
readonly OUT_DIR="out"
readonly CONF_DIR="conf"
readonly ACCESS_LOG="${LOG_DIR}/access.log"
readonly REQUIRED_CMDS=(bash docker awk sed grep)
readonly REQUIRED_KEYS=(WEB_PORT LOG_FILE SAMPLE_LOG OUT_DIR TOP_N \
  DISK_THRESHOLD MEM_THRESHOLD ALERT_LOG)

FORCE=0
QUIET=0

usage() {
  cat <<EOF
用法: ./${SCRIPT_NAME} [选项]

初始化 logops 运行环境：检查依赖、创建目录、由 ${ENV_TEMPLATE} 生成 ${ENV_FILE}。
本脚本可重复执行：${ENV_FILE} 已存在时只校验、不修改。

选项:
  -h, --help    显示本帮助并退出
  -f, --force   重建 ${ENV_FILE}（旧文件先备份为 ${ENV_FILE}.bak.<时间戳>）
  -q, --quiet   精简输出：只打印错误（适合 cron / CI 调用）

生成的目录:
  ${LOG_DIR}/   原始/模拟访问日志目录（数据与巡检负责人 D 交付）
  ${OUT_DIR}/           报告输出目录（report.md、summary.csv、alert.log）
  ${CONF_DIR}/          配置目录（nginx.conf、crontab 模板，由 C/D 交付）

冻结变量（共 ${#REQUIRED_KEYS[@]} 个，与 C、D 共用）:
  WEB_PORT LOG_FILE SAMPLE_LOG OUT_DIR TOP_N DISK_THRESHOLD MEM_THRESHOLD ALERT_LOG

说明:
  * 首次生成 ${ENV_FILE} 时，值为 __RANDOM__ 或形如 *_PASSWORD= 的占位符
    会自动填入 32 位十六进制随机串；随机值不会打印到终端。
  * ${LOG_DIR}/access.log 缺失时，若存在 ${CONF_DIR}/gen_logs.sh，
    会先自动生成 ${LOG_DIR}/sample_access.log，再复制为 access.log；
    这样干净 clone 在 init 之后可以直接跑 analyze.sh / deploy.sh。
  * 从 Windows 拷贝来的脚本可能丢失执行位，本脚本会补 chmod +x。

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
  if ((QUIET == 0)); then
    printf '[%s] %s\n' "$now" "$*"
  fi
}

warn() {
  local now
  now="$(ts)"
  if ((QUIET == 0)); then
    printf '[%s] 警告: %s\n' "$now" "$*" >&2
  fi
}

die() {
  local now
  now="$(ts)"
  printf '[%s] 错误: %s\n' "$now" "$*" >&2
  exit 1
}

# 参数错误统一出口：打印原因与用法，退出码 2
err() {
  local now
  now="$(ts)"
  printf '[%s] 参数错误: %s\n\n' "$now" "$*" >&2
  usage >&2
}

# 逐条检查外部依赖；缺一个就明确报出名字并 exit 1（验收项 3）
need() {
  local cmd="$1"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    die "缺少依赖: ${cmd}，请先安装后重试"
  fi
}

check_deps() {
  local cmd
  for cmd in "${REQUIRED_CMDS[@]}"; do
    need "$cmd"
  done
  # compose v2 是 docker 子命令，不能只靠 command -v docker 判断
  if ! docker compose version >/dev/null 2>&1; then
    die "缺少 docker compose v2，请安装 docker-compose-plugin 后重试"
  fi
  log "依赖检查通过（bash / docker compose v2 / awk / sed / grep）"
}

# 生成 32 位十六进制随机串：优先 openssl，失败则退化为 /dev/urandom
gen_password() {
  local secret=""
  if command -v openssl >/dev/null 2>&1; then
    secret="$(openssl rand -hex 16 2>/dev/null || true)"
  fi
  if [[ -z $secret ]] && [[ -r /dev/urandom ]]; then
    secret="$(od -An -N16 -tx1 /dev/urandom 2>/dev/null | tr -d ' \n' || true)"
  fi
  [[ -n $secret ]] || die "随机密码生成失败（openssl / /dev/urandom 均不可用）"
  printf '%s' "$secret"
}

ensure_dirs() {
  local dir
  for dir in "$LOG_DIR" "$OUT_DIR" "$CONF_DIR"; do
    if [[ -d $dir ]]; then
      log "目录已存在，跳过: ${dir}/"
    else
      mkdir -p -- "$dir" || die "创建目录失败: ${dir}"
      log "创建目录: ${dir}/"
    fi
  done
}

# 读取 .env 中某个键的值（不执行 .env，避免任意代码执行）
env_get() {
  local key="$1" line value=""
  [[ -f $ENV_FILE ]] || return 0
  while IFS= read -r line || [[ -n $line ]]; do
    line="${line%$'\r'}"
    [[ $line == "${key}="* ]] && value="${line#*=}"
  done <"$ENV_FILE"
  # 去掉成对引号，与 deploy.sh / compose 的取值口径保持一致
  if ((${#value} >= 2)); then
    case "$value" in
      \"*\" | \'*\') value="${value:1:${#value}-2}" ;;
    esac
  fi
  printf '%s' "$value"
}

# 校验 .env 是否覆盖全部冻结变量（接口对齐、后续 C/D 都读它）
check_env_keys() {
  local key missing=0
  for key in "${REQUIRED_KEYS[@]}"; do
    if ! grep -qE "^[[:space:]]*${key}=" -- "$ENV_FILE"; then
      warn "${ENV_FILE} 缺少变量 ${key}"
      missing=1
    fi
  done
  if ((missing != 0)); then
    die "${ENV_FILE} 与接口冻结变量清单不一致，请对照 ${ENV_TEMPLATE} 修正，或执行 ./${SCRIPT_NAME} --force 重建"
  fi
  log "变量清单校验通过（${#REQUIRED_KEYS[@]} 个冻结变量齐全）"
}

# 接口里的路径一律相对仓库根：绝对路径会导致容器挂载/报告落到意外位置。
check_relative_path() {
  local key="$1" value="$2"
  if [[ $value == /* ]]; then
    die "${key} 必须是相对仓库根的路径，当前值: ${value}"
  fi
  case "/${value}/" in
    */../*) die "${key} 不能包含 '..'，当前值: ${value}" ;;
  esac
}

# 校验取值：非法值会直接破坏 C 的端口映射或 D 的告警阈值，必须尽早失败
check_env_values() {
  local value

  value="$(env_get WEB_PORT)"
  [[ $value =~ ^[0-9]+$ ]] || die "WEB_PORT 取值非法: '${value}'（应为 1-65535 的整数）"
  ((10#$value >= 1 && 10#$value <= 65535)) || die "WEB_PORT 越界: ${value}（应为 1-65535）"

  value="$(env_get TOP_N)"
  [[ $value =~ ^[0-9]+$ ]] || die "TOP_N 取值非法: '${value}'（应为 1-1000 的整数）"
  ((10#$value >= 1 && 10#$value <= 1000)) || die "TOP_N 越界: ${value}（应为 1-1000）"

  value="$(env_get DISK_THRESHOLD)"
  [[ $value =~ ^[0-9]+$ ]] || die "DISK_THRESHOLD 取值非法: '${value}'（应为 1-100 的整数）"
  ((10#$value >= 1 && 10#$value <= 100)) || die "DISK_THRESHOLD 越界: ${value}（应为 1-100 的百分比）"

  value="$(env_get MEM_THRESHOLD)"
  [[ $value =~ ^[0-9]+$ ]] || die "MEM_THRESHOLD 取值非法: '${value}'（应为 1-100 的整数）"
  ((10#$value >= 1 && 10#$value <= 100)) || die "MEM_THRESHOLD 越界: ${value}（应为 1-100 的百分比）"

  local key
  for key in LOG_FILE SAMPLE_LOG OUT_DIR ALERT_LOG; do
    value="$(env_get "$key")"
    [[ -n $value ]] || die "${key} 不能为空（接口约定为相对仓库根的路径）"
    check_relative_path "$key" "$value"
  done
  log "变量取值校验通过（端口/TOP-N/阈值合法，路径均为仓库内相对路径）"
}

# 由模板生成 .env：逐行处理，保留注释与顺序；仅替换密码占位符
make_env() {
  [[ -f $ENV_TEMPLATE ]] || die "缺少模板 ${ENV_TEMPLATE}，无法生成 ${ENV_FILE}"

  local tmp="${ENV_FILE}.tmp.$$"
  local old_umask line key value secrets=0
  old_umask="$(umask)"
  umask 077
  rm -f -- "$tmp"

  # 模板统一转为 LF，避免 Windows 编辑器带入 CRLF 影响 compose 读取
  while IFS= read -r line || [[ -n $line ]]; do
    line="${line%$'\r'}"
    if [[ $line =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      key="${BASH_REMATCH[1]}"
      value="${BASH_REMATCH[2]}"
      # 支持两种占位：显式 __RANDOM__，或 *_PASSWORD= 留空
      if [[ $value == "__RANDOM__" ]] || [[ -z $value && $key == *PASSWORD* ]]; then
        value="$(gen_password)"
        secrets=$((secrets + 1))
      fi
      printf '%s=%s\n' "$key" "$value"
    else
      printf '%s\n' "$line"
    fi
  done <"$ENV_TEMPLATE" >"$tmp"

  chmod 600 -- "$tmp" || die "设置 ${tmp} 权限失败"
  mv -f -- "$tmp" "$ENV_FILE" || die "生成 ${ENV_FILE} 失败"
  umask "$old_umask"
  log "${ENV_FILE} 已生成（来源 ${ENV_TEMPLATE}，权限 600）"
  if ((secrets > 0)); then
    log "已写入 ${secrets} 项随机凭据（值不打印）"
  fi
}

# 保证脚本可执行：从 Windows/压缩包拷来时常丢执行位
chmod_scripts() {
  local script
  for script in init.sh deploy.sh analyze.sh check.sh; do
    if [[ -f $script ]]; then
      chmod +x -- "$script" 2>/dev/null || warn "无法设置执行位: ${script}"
    fi
  done
}

print_summary() {
  log "接口变量核对（与 C、D 共用）:"
  log "  WEB_PORT=$(env_get WEB_PORT)  TOP_N=$(env_get TOP_N)  OUT_DIR=$(env_get OUT_DIR)"
  log "  DISK_THRESHOLD=$(env_get DISK_THRESHOLD)  MEM_THRESHOLD=$(env_get MEM_THRESHOLD)"
  log "  LOG_FILE=$(env_get LOG_FILE)"
  log "  SAMPLE_LOG=$(env_get SAMPLE_LOG)"
  log "  ALERT_LOG=$(env_get ALERT_LOG)"
}

# 干净 clone 里 data/logs/*.log 会被 .gitignore 忽略，直接跑 analyze/deploy 会缺日志。
# 约定：conf/gen_logs.sh 生成 sample_access.log，本函数负责复制成接口要求的 LOG_FILE。
# 已存在 LOG_FILE 时绝不覆盖，保证重复执行幂等。
ensure_access_log() {
  local log_file sample_log generator
  log_file="$(env_get LOG_FILE)"
  sample_log="$(env_get SAMPLE_LOG)"
  generator="${CONF_DIR}/gen_logs.sh"

  if [[ -s $log_file ]]; then
    log "访问日志已存在，跳过生成: ${log_file}"
    return 0
  fi

  if [[ -f $generator ]]; then
    if [[ ! -f $sample_log ]]; then
      log "未找到 ${log_file}，调用 ${generator} 生成模拟日志（10 万行，可能需要几分钟）"
      if [[ -x $generator ]]; then
        "$generator" || die "执行 ${generator} 失败"
      else
        bash "$generator" || die "执行 ${generator} 失败（已尝试 bash 调用）"
      fi
    else
      log "未找到 ${log_file}，复用已有 ${sample_log}"
    fi
  elif [[ ! -f $sample_log ]]; then
    return 1
  fi

  [[ -f $sample_log ]] || die "${generator} 执行后仍未找到 ${sample_log}"
  mkdir -p -- "$(dirname -- "$log_file")" || die "创建日志目录失败: $(dirname -- "$log_file")"
  cp -- "$sample_log" "$log_file" || die "复制 ${sample_log} -> ${log_file} 失败"
  log "已生成访问日志: ${log_file}（来源 ${sample_log}）"
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      -h | --help)
        usage
        exit 0
        ;;
      -f | --force) FORCE=1 ;;
      -q | --quiet) QUIET=1 ;;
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
}

main() {
  parse_args "$@"

  if ! cd -- "$SCRIPT_DIR" 2>/dev/null; then
    die "无法进入脚本目录: ${SCRIPT_DIR}"
  fi

  log "开始初始化 logops（目录: ${SCRIPT_DIR}）"
  check_deps
  ensure_dirs
  chmod_scripts

  if [[ -f $ENV_FILE ]]; then
    if ((FORCE == 1)); then
      local backup
      backup="${ENV_FILE}.bak.$(date +%Y%m%d%H%M%S)"
      cp -- "$ENV_FILE" "$backup" || die "备份旧 ${ENV_FILE} 失败"
      log "已备份旧 ${ENV_FILE} -> ${backup}"
      make_env
    else
      log "${ENV_FILE} 已存在，跳过（保持不变；如需重建请加 --force）"
    fi
  else
    make_env
  fi

  # 无论新生成还是复用，都按冻结清单校验一遍
  check_env_keys
  check_env_values
  print_summary

  # 日志兜底：优先自动生成；没有生成器也没有样例时才警告，不阻塞初始化
  if ! ensure_access_log; then
    warn "未找到 ${ACCESS_LOG}，且 ${CONF_DIR}/gen_logs.sh / ${LOG_DIR}/sample_access.log 都不存在"
    warn "请让数据与巡检负责人 D 提供日志；当前 analyze.sh / deploy.sh 还无法运行"
  fi

  log "初始化完成"
  log "  日志目录: ${LOG_DIR}/   输出目录: ${OUT_DIR}/   配置目录: ${CONF_DIR}/"
  log "  环境文件: ${ENV_FILE}（含凭据，按约定不入库）"
  log "  下一步:   ./deploy.sh --dry-run 预览流程，或 ./deploy.sh 正式部署"
}

main "$@"
