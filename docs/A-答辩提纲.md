# 脚本开发 A · 答辩提纲

> 目标：8 分钟演示里能独立讲清 `init.sh` 与 `deploy.sh` 的每一行关键逻辑；
> 教师追问时能落到具体文件、具体分支，而不是背概念。

## 1. 一分钟讲清我负责的模块

我负责 M1 和 M5 的脚本部分：

- `init.sh` 解决“环境可复现”——查依赖、建目录、从模板生成 `.env`；
  第二次执行只校验不覆盖，保证幂等。
- `deploy.sh` 解决“一键交付”——读同一份 `.env`，按
  `build → up -d → 等 healthy → analyze → 校验报告 → 打印地址` 串起来；
  容器启动后的任何失败默认 `down` 回滚，且回滚不带 `-v`，数据不丢。
- 两个脚本统一退出码：`0` 成功、`1` 依赖/运行失败、`2` 参数错误。

## 2. `init.sh` 的关键分支

### Q1：第二次执行为什么不覆盖 `.env`？哪一行保证的？

`init.sh` 的主分支是：

```bash
if [[ -f $ENV_FILE ]]; then
  if ((FORCE == 1)); then
    # 先备份，再 make_env
  else
    log "${ENV_FILE} 已存在，跳过（保持不变；如需重建请加 --force）"
  fi
else
  make_env
fi
```

只要 `.env` 是普通文件且没有 `--force`，就只走 `check_env_keys` /
`check_env_values`，不会调用 `make_env`，所以内容、权限、mtime 都不变。
验收时用 `md5sum .env` 前后对比即可。

### Q2：为什么先生成临时文件再 `mv`？

`make_env` 写 `${ENV_FILE}.tmp.$$`，`chmod 600` 后再 `mv -f` 到 `.env`。
这样即使生成中途失败，也不会留下半个 `.env`；`umask 077` 保证临时文件一开始
就不是全局可读。模板里的随机密码只写入文件，不打印到终端。

### Q3：`set -euo pipefail` 各自解决什么？

- `-e`：任何未捕获命令失败立即退出，避免“错了还继续”；
- `-u`：引用未定义变量立即报错，防止空值被当成合法配置；
- `-o pipefail`：管道中任意一段失败都算失败，不只看最后一个命令；
- `deploy.sh` 额外用 `-E`，让 `ERR` 陷阱在函数内部也生效。

### Q4：`.env` 为什么不用 `source`？

`source .env` 会执行文件里的任意 shell 代码。`deploy.sh` 用逐行 `KEY=VALUE`
解析，只接受合法变量名，去掉 CRLF 和成对引号，再 `printf -v` 赋值。
这样既能兼容 Windows 编辑器，又不会把配置当代码执行。

## 3. `deploy.sh` 的关键分支

### Q5：一条命令的完整调用链是什么？

```text
stage_env       读 .env，校验 8 个键和数值
stage_preflight 查 docker/compose/daemon/config/端口/analyze/日志/out
stage_build     docker compose --env-file .env -f compose.yml build
stage_up        docker compose ... up -d --remove-orphans
stage_wait_healthy
                docker compose ... ps -a -q web
                docker inspect 取 .State.Health.Status
stage_analyze   ./analyze.sh --log "$LOG_FILE" --top "$TOP_N" --out "$OUT_DIR"
stage_report    校验 report.md / summary.csv 非空，打印 URL
```

### Q6：为什么健康轮询用 `ps -a -q`，不只用 `ps -q`？

`ps -q` 默认只看运行中的容器。容器如果启动即崩溃，`ps -q` 返回空，
脚本会一直空等到 120s 超时，现场很难看。改成 `ps -a -q` 后能立刻拿到
`exited` 状态，进入失败分支、抓日志、回滚，通常几秒内结束。

### Q7：没有 healthcheck 为什么判失败？

接口冻结值要求 compose 配 healthcheck，验收也要求 `compose ps` 显示 healthy。
如果 `docker inspect` 只能拿到 `running`，说明没有 healthcheck，无法证明
“服务可用”，所以 `deploy.sh` 明确报错并回滚，而不是把 `running` 当成功。
这是“不允许静默成功”的体现。

### Q8：失败回滚具体回滚什么？

`fail_stage` / `on_error` 调 `rollback`：

```bash
docker compose --env-file .env -f compose.yml down --remove-orphans
```

只 `down`，不 `down -v`。因此：

- 容器、网络被清理，不会留下半启动的栈；
- `out/`、`data/logs/`、命名卷都保留，排查和复跑都能用；
- analyze 失败默认也回滚；如果现场要看服务，加 `--keep-on-error`。

### Q9：退出码怎么保证不丢？

`run()` 不用 `set -e` 直接退出，而是：

```bash
local rc=0
"$@" || rc=$?
if ((rc != 0)); then
  fail_stage "$rc"
fi
```

这样能拿到真实返回码，在错误信息里打印“阶段 + 命令退出码”。
`analyze.sh` 单独捕获 `rc`，并额外校验 `report.md` / `summary.csv` 非空，
防止“返回 0 但没出报告”的假成功。

### Q10：Ctrl-C 会不会留下容器？

会先回滚。脚本注册了：

```bash
trap on_error ERR
trap 'on_signal INT 130' INT
trap 'on_signal TERM 143' TERM
```

`on_signal` 打印收到的信号，调用 `rollback`，再按 130/143 退出。
`set -E` 保证函数内部未捕获的错误也能进 `on_error`。

### Q11：端口冲突怎么提前发现？

`check_host_port` 先看本项目 web 是否已在运行；已运行则允许重复部署。
没运行才用 `ss -H -ltn "sport = :${WEB_PORT}"` 查宿主监听。
发现占用就在 build 前失败，提示改 `WEB_PORT` 或停占用进程，避免构建完才报错。
如果机器没有 `ss`，只警告并交给 compose 兜底。

### Q12：为什么 `analyze.sh` 没有执行位也能跑？

`[[ -x $ANALYZE_SCRIPT ]]` 不成立时，退化为 `bash ./analyze.sh`，接口参数不变。
这是为了兼容 Windows/压缩包拷贝后丢失执行位的情况；在 Linux 上正常有执行位时
仍然直接执行。

## 4. 三个取舍（教师常问）

1. **为什么分 `init.sh` 和 `deploy.sh`？**
   初始化和部署失败代价不同：初始化只碰目录和配置，应该可以反复跑；
   部署会碰容器和端口，需要失败回滚。拆开后职责单一，cron/CI 也能只跑 init。
2. **为什么失败默认回滚，而不是保留现场？**
   验收要求“失败即回滚”，避免半启动容器占端口、污染下一次部署。
   排查需求用 `--keep-on-error` 显式打开，默认行为对验收最安全。
3. **为什么回滚不带 `-v`？**
   `down -v` 会删命名卷，日志和报告也可能丢；课程要求数据持久化。
   所以只清容器/网络，保留 `out/`、`data/logs/` 和数据卷。

## 5. 现场演示顺序（A 岗部分）

```bash
# 1. 幂等
md5sum .env
./init.sh
md5sum .env                  # 不变，输出“已存在，跳过”

# 2. 参数与帮助
./init.sh --help
./deploy.sh --help
./deploy.sh --bogus; echo $? # 2

# 3. 一键部署（需 B/C 文件就位）
./deploy.sh
docker compose ps            # 状态含 (healthy)
curl -fsS "http://127.0.0.1:${WEB_PORT}/" >/dev/null && echo OK

# 4. 停止但保留数据
./deploy.sh --down
ls out/ data/logs/
```

## 6. 可能被追问的“边界”

- 本目录没有真实 `compose.yml`/`analyze.sh`，最终联调由 C/B 提供；
  接口不一致时 `deploy.sh` 会在前置检查阶段明确失败，不会静默跳过。
- `DB_PASSWORD` 是可选变量，不在 8 个冻结变量内；不启用 db 时不读取。
- `--dry-run` 只演示命令，不替代真实部署。
- Windows 的 `chmod 600` 可能显示为 644，验收以 Linux 为准。
