# 脚本开发 A · 最终交付说明（第 1–4 周）

> 对应《任务进度安排》中“脚本开发 A”的全部任务：
> `init.sh`、`deploy.sh`、`.env.example`，以及参数解析、依赖检查、目录创建、
> 幂等、异常处理、退出码、compose 启停、健康等待、调用 `analyze.sh`、失败回滚。
>
> 所有路径、变量名、端口、服务名、输出文件、退出码均以《表1 接口冻结值》为准；
> 未改动任何冻结值。

## 1. 交付文件

| 文件 | 作用 | 归属 |
| --- | --- | --- |
| `init.sh` | M1 初始化：依赖检查、建目录、生成并校验 `.env` | 脚本开发 A |
| `deploy.sh` | M5 部署：build → up → healthy → analyze → 打印地址，失败回滚 | 脚本开发 A |
| `.env.example` | 唯一入库的环境变量模板；8 个冻结变量 + 可选 `DB_PASSWORD` | 脚本开发 A |
| `.gitignore` | 忽略 `/.env`、`/out/*`、`/data/logs/*.log` | 脚本开发 A |
| `.shellcheckrc` | 团队 ShellCheck 口径（仅关闭纯风格项 SC2250） | 脚本开发 A |
| `docs/A-交付说明.md` | 本文件：接口对齐、行为、联调、测试 | 脚本开发 A |
| `docs/A-答辩提纲.md` | 第 4 周答辩：流程、取舍、追问答案 | 脚本开发 A |
| `docs/A-验收证据.md` | 自动化验收结果与复跑命令 | 脚本开发 A |

> `compose.yml`、`Dockerfile`、`analyze.sh`、`check.sh`、`conf/`、总 README 分别由
> C、B、D、E 交付。本目录没有代写别人的生产脚本；测试用的 `docker`/`analyze.sh`
> 桩件只存在于验收环境，不进入仓库。

## 2. 接口冻结值落地（逐项对照表 1）

| 接口项 | 冻结值 | A 岗落地位置 |
| --- | --- | --- |
| 日志文件 | `data/logs/access.log`；模拟日志 `data/logs/sample_access.log`；UTF-8；nginx combined；一行一条 | `.env.example` 的 `LOG_FILE` / `SAMPLE_LOG`；`init.sh` 只检查不伪造 |
| 取列 | `$1=IP`、`$4=时间`、`$7=路径`、`$9=状态码` | 由 B 的 `analyze.sh` 解析；A 只按接口传参，不重复实现 |
| 指标口径 | 总请求、独立 IP、TOP N、状态码、5xx、小时 | 由 B 实现；`deploy.sh` 只校验报告产物 |
| 输出文件 | `out/report.md`（六节）；`out/summary.csv`（表头 `section,item,value`） | `deploy.sh` 的 `stage_analyze` 校验两个文件存在且非空 |
| 环境变量 | `WEB_PORT=8080`、`LOG_FILE`、`SAMPLE_LOG`、`OUT_DIR=out`、`TOP_N=10`、`DISK_THRESHOLD=80`、`MEM_THRESHOLD=90`、`ALERT_LOG=out/alert.log` | `.env.example` 与 `init.sh` 的 `REQUIRED_KEYS` 完全一致；`init.sh` 校验键齐全、数值合法、路径为相对路径 |
| 端口 | 容器内 `8080`；宿主 `${WEB_PORT}:8080`；healthcheck `127.0.0.1:8080` | `deploy.sh` 的 `CONTAINER_PORT=8080`；端口映射与 healthcheck 由 C 的 compose 落地；A 负责等待 healthy 与端口占用预检 |
| 挂载 | `data/logs` 可写；`out` 只读；`conf/nginx.conf` 只读 | 由 C 的 compose 落地；A 保证 `out/` 存在且可写，回滚不删目录 |
| 服务命名 | `service=web`；`image=logops-web:1.0`；`network=logops-net` | `deploy.sh` 顶部的 `readonly` 常量；build/up/ps/logs/down 全部使用 |
| 脚本入参 | `analyze: --log --top --out`（兼容 `-log`）；四个脚本都有 `--help` | `deploy.sh` 的 `stage_analyze` 固定长参数调用；`init.sh`/`deploy.sh` 均支持 `--help` |
| 退出码 | `0` 成功；`1` 依赖或运行失败；`2` 参数错误 | `init.sh`/`deploy.sh` 统一：`die`→1、`err`+`exit 2`→2、正常→0 |
| Git | 主干 `main`；分支 `feat/模块名`；忽略 `/.env`、`/out/*`、`/data/logs/*.log`；tag `v0.1`–`v1.0` | `.gitignore` 已对齐，另加 `.env.bak.*`、`.env.tmp*` |
| 变更 | 先发接口变更，确认后再动 | 本次未改冻结值；可选 `DB_PASSWORD` 不在 8 个冻结变量内，见 §9 |

## 3. `init.sh` 行为

```bash
./init.sh                 # 首次生成 .env；再次执行只校验，不修改
./init.sh --force         # 先备份 .env，再按模板重建
./init.sh --quiet         # 只输出错误，适合 cron / CI
./init.sh --help
```

执行顺序：

1. **依赖检查**：`bash`、`docker`、`docker compose version`、`awk`、`sed`、`grep`。
   缺一个就打印名字并 `exit 1`。
2. **建目录**：`data/logs`、`out`、`conf`；已存在打印“目录已存在，跳过”，不覆盖内容。
3. **生成 `.env`**：逐行读 `.env.example`，保留注释和顺序；CRLF 统一为 LF；
   `__RANDOM__` 或空的 `*PASSWORD=` 自动填 32 位十六进制随机串（不打印），权限 `600`。
4. **校验 `.env`**：
   - 8 个冻结键齐全；
   - `WEB_PORT` 1–65535、`TOP_N` 1–1000、两个阈值 1–100；
   - `LOG_FILE`、`SAMPLE_LOG`、`OUT_DIR`、`ALERT_LOG` 非空且必须是仓库内相对路径，
     不允许 `/...` 或 `..`。
5. **幂等保护**：`.env` 已存在时只走校验分支，不写入、不改权限、不覆盖；
   只有 `--force` 才备份并重建。
6. **执行位兼容**：从 Windows/压缩包拷来的 `*.sh` 丢失执行位时自动 `chmod +x`。

退出码：`0` 成功；`1` 缺依赖/校验失败/运行失败；`2` 参数错误。

## 4. `deploy.sh` 行为

### 4.1 正常流水线

```text
载入 .env 并校验
  -> 前置检查（docker / compose v2 / daemon / compose.yml / analyze.sh / 日志 / out）
  -> docker compose build
  -> docker compose up -d --remove-orphans
  -> 轮询 docker compose ps -a -q web + docker inspect，直到 healthy
  -> ./analyze.sh --log "$LOG_FILE" --top "$TOP_N" --out "$OUT_DIR"
  -> 校验 out/report.md、out/summary.csv 非空
  -> 打印 http://127.0.0.1:${WEB_PORT}/ 与报告路径
```

### 4.2 参数

| 命令 | 作用 |
| --- | --- |
| `./deploy.sh` | 完整部署 |
| `./deploy.sh --down`（`--stop`） | 停止并移除容器/网络，保留 `out/`、`data/logs/`、数据卷 |
| `./deploy.sh --no-build` | 跳过 build，`up` 时传 `--no-build`（C 已构建过镜像时用） |
| `./deploy.sh --skip-analyze` | 只起服务，不要求 `analyze.sh`/日志（与 C 联调时用） |
| `./deploy.sh --keep-on-error` | 失败后保留容器现场，默认是失败即回滚 |
| `./deploy.sh --timeout 60` | 健康等待秒数，默认 120 |
| `./deploy.sh --dry-run` | 只打印命令，不调用 docker |
| `./deploy.sh --help` | 用法、接口、退出码 |

### 4.3 失败语义（不允许“静默成功”）

| 失败点 | 行为 | 退出码 |
| --- | --- | --- |
| 未知选项、位置参数、`--timeout` 非正整数 | 打印原因 + 用法 | 2 |
| 缺 `.env` | 提示先执行 `./init.sh` | 1 |
| 缺 docker / compose v2 / daemon 不可用 | 指出缺什么、怎么启动 | 1 |
| `compose.yml` 校验失败 | 在 build 前报错 | 1 |
| 宿主端口被占用（本项目的 web 未运行） | 提示改 `WEB_PORT` 或停占用进程 | 1 |
| 缺 `analyze.sh` / 缺 `access.log` | 指出缺什么、由谁交付、怎么补 | 1 |
| build 失败 | 报阶段 + 命令返回码；不产生容器 | 1 |
| up 失败 | 抓 `logs --tail=50`，默认 `down --remove-orphans` 回滚 | 1 |
| 容器 `unhealthy` / `exited` / 超时 | 抓日志、回滚、报最后状态 | 1 |
| 容器没有 healthcheck | 明确报错并回滚，不把 `running` 当 `healthy` | 1 |
| `analyze.sh` 返回非 0 | 报 analyze 的退出码；默认回滚，`--keep-on-error` 可保留 | 1 |
| analyze 返回 0 但报告缺失/为空 | 按接口契约判失败；默认回滚 | 1 |
| 回滚 | 只 `down`，不 `down -v`；数据卷、`out/`、`data/logs/` 保留 | — |
| Ctrl-C / TERM | 先回滚再退出（130/143） | 130/143 |

### 4.4 幂等与回滚的两个细节

- **重复部署**：`check_host_port` 先看 `docker compose ps --status running -q web`；
  本项目 web 已运行时不误报端口占用，因此 `./deploy.sh` 可以反复执行。
- **半启动保护**：`STACK_TOUCHED` 在 `up` 前置 1；`fail_stage`/`on_error` 都会调用
  `rollback`，但 `rollback` 不会删卷、不删报告、不删日志。

## 5. 第 1–4 周任务对照

| 周次 | 进度表要求 | 本目录实现 |
| --- | --- | --- |
| 第 1 周 | `init.sh`、`deploy.sh` 骨架；`.env.example` 占位；依赖检查、目录创建、幂等、参数判断、基础报错 | 两个脚本均可执行；重复 `init.sh` 不覆盖 `.env`；参数错误有提示 |
| 第 2 周 | 完整 `.env` 模板；compose 启停、退出码捕获、调用 `analyze.sh` 的基础调用逻辑 | 8 个冻结变量齐全；`--down`；`run()` 捕获每个外部命令返回码；按接口调用 analyze |
| 第 3 周 | 完整流水线 build → up → 等待 healthy → analyze → 打印地址；失败回滚、异常捕获 | 全流水线；`ps -a -q` 快速发现 exited；ERR/INT/TERM 兜底；默认失败即回滚 |
| 第 4 周 | 优化提示文字、注释；清理冗余；复习幂等/异常/退出码，准备答辩 | 提示分层（阶段/错误/排查命令）；`docs/A-答辩提纲.md`；`docs/A-验收证据.md` |

## 6. 联调约定（给 B / C / D / E）

- **B（analyze）**：`deploy.sh` 固定调用
  `./analyze.sh --log "$LOG_FILE" --top "$TOP_N" --out "$OUT_DIR"`，请保持
  `--log/--top/--out` 长参数，并生成 `out/report.md`、`out/summary.csv`；
  返回 0 但没有这两个文件时，deploy 会判失败。
- **C（compose）**：service 名必须是 `web`；镜像 `logops-web:1.0`；网络 `logops-net`；
  端口 `${WEB_PORT}:8080`；healthcheck 指向容器内 `127.0.0.1:8080`。
  `deploy.sh` 会先 `docker compose config --quiet`。`data/logs` 请挂**可写**，
  `out` 可只读；`--skip-analyze` 可用于 C 单独联调。
- **D（check/cron）**：直接读取 `.env` 的 `DISK_THRESHOLD`、`MEM_THRESHOLD`、
  `ALERT_LOG`；不要改这 3 个键名。
- **E（测试/文档）**：验收命令见 `docs/A-验收证据.md`；`--dry-run` 适合没装 Docker
  的机器演示流程，正式验收不要加。

## 7. 测试结果

- 环境：Ubuntu 容器（bash 5.3.9）+ 假 `docker`/`ss`/`analyze.sh` 桩件；
  ShellCheck 0.11.0；Docker Desktop 29.9.3。
- `shellcheck -x init.sh deploy.sh`：**0 告警，rc=0**。
- 自动化验收：**118 passed / 0 failed**，覆盖幂等、缺参、缺依赖、build/up/healthy/
  analyze 失败、端口占用、无 healthcheck、TERM 信号回滚、`--keep-on-error`、
  `--down`、`--dry-run`、自定义 `WEB_PORT`/`TOP_N` 等。
- 详细证据与复跑命令见 `docs/A-验收证据.md`。

## 8. 合入小组仓库时

把本目录文件复制到仓库根后，在 Linux 上补一次执行位（Git 只记录 `100755`）：

```bash
chmod +x init.sh deploy.sh
git add init.sh deploy.sh
git update-index --chmod=+x init.sh deploy.sh
```

如果从 Windows 压缩包解压后执行，同样先 `chmod +x`；`init.sh` 也会尝试自动补
`init.sh`、`deploy.sh`、`analyze.sh`、`check.sh` 的执行位。

## 9. 已知边界

1. 本目录只放 A 岗文件；真实 `compose.yml`、`analyze.sh` 未随附。最终联调需把
   B/C 的文件放到仓库根，再执行 `./init.sh && ./deploy.sh`。
2. `DB_PASSWORD` 是可选变量，不在 8 个冻结变量内：M1 要求“写入随机密码”，
   选做 db 也需要凭据，因此模板末尾保留；不启用 db 时该键不会被读取。
   若小组决定严格只保留 8 个变量，删除模板末尾的 `DB_PASSWORD=` 即可，两个脚本兼容。
3. `--skip-analyze` 只验证服务链路；正式验收不要加。
4. Windows 上 `chmod 600` 可能只映射为 644；交付/验收以 Linux 为准。
5. 回滚只做 `down`，不做 `down -v`；这是“数据不丢”的刻意取舍。
