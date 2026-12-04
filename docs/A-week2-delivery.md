# 脚本开发 A · 第 2 周交付说明

> 对应《任务进度安排》第二周（ddl 12.5）脚本开发 A：
> 完善 `init.sh`（完整 `.env` 模板）；完善 `deploy.sh`（compose 启停、退出码捕获、调用 `analyze.sh`）。
> 所有路径、变量、端口、退出码均以《表1 接口冻结值》为准。

## 1. 本次交付文件

| 文件 | 作用 | 本次变化 |
| --- | --- | --- |
| `init.sh` | M1 初始化：依赖检查、建目录、生成并校验 `.env` | 补齐 8 个冻结变量、数值校验、随机凭据填充、`--force` 备份重建 |
| `deploy.sh` | M5 部署：build → up → healthy → analyze → 打印地址 | 增加 `--down` 启停、逐命令退出码捕获、健康检查、失败回滚、报告产物校验 |
| `.env.example` | 环境变量模板（唯一的入库配置） | 按接口表补全注释与可选 `DB_PASSWORD` 占位 |
| `.gitignore` | 忽略 `.env`、`out/`、`data/logs/*.log` | 补充 `.env.tmp*` |
| `docs/A-week2-delivery.md` | 本说明（交付/接口对齐/自测记录） | 新增 |

> `compose.yml`、`analyze.sh`、`check.sh`、`Dockerfile`、`conf/` 分别由 C、B、D 交付，本目录未代写。
> 联调时只要它们按接口表落地，`deploy.sh` 即可直接串起来。

## 2. 接口对齐（逐项对照表 1）

| 接口项 | 冻结值 | 脚本中的落地 |
| --- | --- | --- |
| 日志文件 | `data/logs/access.log`；模拟数据 `data/logs/sample_access.log` | `.env` 的 `LOG_FILE` / `SAMPLE_LOG` 默认值；`init.sh` 只警告缺失，不伪造日志 |
| 取列 | `$1=IP`、`$4=时间`、`$7=路径`、`$9=状态码` | 由 B 的 `analyze.sh` 实现；A 只负责传参，不重复解析 |
| 输出文件 | `out/report.md`、`out/summary.csv`（表头 `section,item,value`） | `deploy.sh` 在 analyze 返回 0 后校验两个文件存在且非空 |
| 环境变量 | `WEB_PORT=8080`、`LOG_FILE`、`SAMPLE_LOG`、`OUT_DIR=out`、`TOP_N=10`、`DISK_THRESHOLD=80`、`MEM_THRESHOLD=90`、`ALERT_LOG=out/alert.log` | `.env.example` 与 `init.sh` 的 `REQUIRED_KEYS` 完全一致；`init.sh` 校验键齐全、数值合法 |
| 端口 | 容器内 `8080`；宿主 `${WEB_PORT}:8080`；healthcheck `127.0.0.1:8080` | `deploy.sh` 的 `CONTAINER_PORT=8080`；容器端口由 C 的 compose 映射 |
| 挂载 | `data/logs` 可写；`out` 只读；`conf/nginx.conf` 只读 | 由 C 的 compose 落地；`deploy.sh` 只保证 `out/` 存在且可写 |
| 服务命名 | `service=web`；`image=logops-web:1.0`；`network=logops-net` | `deploy.sh` 常量 `SERVICE_NAME` / `IMAGE_NAME` / `NETWORK_NAME`；日志与 `--down` 均使用 |
| 脚本入参 | `analyze --log --top --out`（兼容 `-log`）；四个脚本都有 `--help` | `deploy.sh` 固定调用 `--log "$LOG_FILE" --top "$TOP_N" --out "$OUT_DIR"`；`init.sh`/`deploy.sh` 支持 `--help` |
| 退出码 | `0` 成功；`1` 依赖或运行失败；`2` 参数错误 | 两个脚本统一：`die`→1、`err`→2、正常→0 |
| Git | 主干 `main`；分支 `feat/模块名`；忽略 `/.env`、`/out/*`、`/data/logs/*.log` | `.gitignore` 已对齐（另加 `.env.bak.*`、`.env.tmp*`） |
| 变更 | 先发接口变更，确认后再动 | 本次未改任何冻结值；新增变量仅模板末尾的可选 `DB_PASSWORD`（见 §7） |

## 3. `init.sh` 行为

```bash
./init.sh          # 首次生成 .env；再次执行只校验，不修改
./init.sh --force  # 备份旧 .env 后按模板重建
./init.sh --help
```

- 依赖检查：`bash`、`docker`（`docker compose version`）、`awk`、`sed`、`grep`；缺一个就打印名字并 `exit 1`。
- 建目录：`data/logs`、`out`、`conf`；已存在打印“目录已存在，跳过”。
- 生成 `.env`：逐行读取 `.env.example`，保留注释与顺序；把 CRLF 统一为 LF；`__RANDOM__` 或空的 `*PASSWORD=` 占位填 32 位十六进制随机串（不打印）；权限 `600`。
- 幂等：`.env` 已存在时打印 `已存在，跳过（保持不变；如需重建请加 --force）`，不写入任何内容；已用 md5 验证二次执行前后完全一致。
- 校验：8 个冻结键齐全；`WEB_PORT` 1–65535、`TOP_N` 1–1000、两个阈值 1–100；路径非空。校验失败 `exit 1` 并指出具体键。
- 兼容：从 Windows/压缩包拷来的 `*.sh` 丢失执行位时，自动 `chmod +x`。

## 4. `deploy.sh` 行为

### 正常流程

```text
载入 .env → 前置检查（docker/compose/daemon/compose.yml/analyze.sh/日志/out）
→ docker compose build
→ docker compose up -d --remove-orphans
→ 轮询 docker compose ps -a -q web + docker inspect 直到 healthy
→ ./analyze.sh --log "$LOG_FILE" --top "$TOP_N" --out "$OUT_DIR"
→ 校验 out/report.md、out/summary.csv 非空
→ 打印 http://127.0.0.1:${WEB_PORT}/
```

### 启停与参数

| 命令 | 作用 |
| --- | --- |
| `./deploy.sh` | 完整部署 |
| `./deploy.sh --down`（`--stop`） | 停止并移除容器/网络，保留 `out/`、`data/logs/`、数据卷 |
| `./deploy.sh --no-build` | 跳过 build，`up` 时传 `--no-build` |
| `./deploy.sh --skip-analyze` | 只起服务，不要求 analyze/日志，与 C 联调时用 |
| `./deploy.sh --timeout 60` | 健康检查等待秒数，默认 120 |
| `./deploy.sh --dry-run` | 只打印命令，不调用 docker；已备好 `.env` 时，无 docker 的机器也能演示 |
| `./deploy.sh --help` | 用法与退出码 |

### 失败语义（“不允许静默成功”）

| 失败点 | 行为 | 退出码 |
| --- | --- | --- |
| 参数/未知选项/`--timeout` 非正整数 | 打印原因 + 用法 | 2 |
| 缺 `.env` / docker / compose / analyze / 日志 | 指出缺什么、该找谁/怎么补 | 1 |
| `compose.yml` 校验失败 | 在 build 前报错 | 1 |
| build 失败 | 报阶段 + 命令返回码（不产生容器） | 1 |
| up 失败 | 抓 `logs --tail=50`，`down --remove-orphans` 回滚，保留目录 | 1 |
| 容器 `unhealthy` / `exited` / 超时 | 抓日志、回滚、报最后状态 | 1 |
| analyze 返回非 0 | 报 analyze 的退出码；**服务保留**便于排查 | 1 |
| analyze 返回 0 但报告缺失/为空 | 按接口契约判失败，服务保留 | 1 |

> 回滚只执行 `down`，不执行 `down -v`：数据卷、`out/`、`data/logs/` 一律保留。
> analyze 失败不拆服务，是刻意取舍：报告问题不应把已健康的 web 一起停掉；需要停止时执行 `./deploy.sh --down`。

### 两个真实坑（可写进报告）

1. **`compose ps -q` 看不到已退出容器**：容器启动即崩溃时，`ps -q` 返回空，健康轮询会空等满 120s。改为 `ps -a -q` 后能立刻读到 `exited`，快速失败并回滚。临时 nginx 冒烟测试（错误地把 `data/logs` 挂成 `:ro`，nginx 无法写日志而秒退）复现了该问题。
2. **Windows 编辑器的 CRLF**：`.env` 若带 `\r`，`WEB_PORT=8080\r` 会让端口/路径校验失败。`init.sh` 生成时统一转 LF，`deploy.sh` 读取时逐行去掉 `\r`。

## 5. 自测记录

环境：
- Windows 11 + MSYS2 bash 5.2（只做语法/流程测试）；
- Ubuntu 容器（`ubuntu:latest`，bash 5.x）做真实 Linux 权限与执行位测试；
- Docker Desktop 29.9.3 / Compose v5.7.0 做真实 nginx 冒烟。

结果：

| 测试 | 结果 |
| --- | --- |
| `shellcheck init.sh deploy.sh`（默认规则，含团队 `.shellcheckrc`） | 0 告警，rc=0 |
| 假 docker 自测（MSYS） | 101 通过 / 0 失败 |
| 假 docker 自测（Ubuntu 容器，含 `.env` 600、analyze 无执行位退化） | 103 通过 / 0 失败 |
| 真实 Docker 冒烟（临时 nginx，容器内 8080，宿主 18081） | build→up→healthy(3s)→analyze→report 全通；`compose ps` 为 healthy；容器内可读 `out/report.md`；`--down` 后目录保留 |

关键用例（节选）：

- `init.sh` 连跑两次：第二次输出“已存在，跳过”，`.env` md5 不变；
- `init.sh` 缺 docker：`缺少依赖: docker`，rc=1；
- `init.sh` 未知参数：rc=2；`--help`：rc=0；
- `deploy.sh` 正常：analyze 实参为 `--log data/logs/access.log --top 10 --out out`；
- `deploy.sh` 重复执行：rc=0（幂等）；
- `deploy.sh` `FAKE_UP_RC=1`：rc=1，自动 `down` 回滚；
- `deploy.sh` `FAKE_BUILD_RC=1`：rc=1，不执行 up、不产生需要回滚的容器；
- `deploy.sh` 容器 `unhealthy` / `exited` / 超时：rc=1，回滚并抓日志；
- `deploy.sh` analyze 返回 3：rc=1，提示 `analyze.sh 退出码 3`，**不** down；
- `deploy.sh` analyze 返回 0 但不产报告：rc=1，提示未按接口生成；
- `deploy.sh --down`：只 down，不 up，`out/` 与日志仍在；
- 自定义 `.env`：`TOP_N=5`、`WEB_PORT=18080` 时，analyze 参数与打印地址随之变化（无硬编码）。

> 自测脚本用假 `docker` 驱动，不依赖真实容器；本轮脚本放在工作区 `_a_verify/`，未放入仓库，避免污染交付目录。

## 6. 给 B / C / D / E 的联调说明

- **B（analyze）**：`deploy.sh` 固定调用 `./analyze.sh --log "$LOG_FILE" --top "$TOP_N" --out "$OUT_DIR"`，请保持 `--log/--top/--out` 长参数，并生成 `out/report.md`、`out/summary.csv`。返回 0 但没有这两个文件时，deploy 会判失败。
- **C（compose）**：`compose.yml` 放在仓库根；service 名必须是 `web`，镜像 `logops-web:1.0`，端口 `${WEB_PORT}:8080`，healthcheck 指向容器内 `127.0.0.1:8080`；`deploy.sh` 会先跑 `docker compose config --quiet`。`data/logs` 请挂**可写**（nginx 要写 access/error log），`out` 可只读。C 单独联调时可用 `./deploy.sh --skip-analyze`，此时不要求 `analyze.sh` 和访问日志。
- **D（check/cron）**：`.env` 已有 `DISK_THRESHOLD`、`MEM_THRESHOLD`、`ALERT_LOG`，直接读取即可；`ALERT_LOG=out/alert.log`。`check.sh` 不归 A。
- **E（测试/文档）**：可直接执行 `./init.sh` 两次、`./analyze.sh`、`./deploy.sh`、`./deploy.sh --down`；已备好 `.env` 时，`--dry-run` 适合没装 Docker 的机器演示流程。

## 7. 已知边界与第 3 周待办

- **端口占用自检**：尚未在 up 前检查 `${WEB_PORT}` 是否被占；占用时由 compose 报错并回滚。第 3 周与 C 联调时补。
- **`--skip-analyze`**：只验证服务链路；正式验收不要加。
- **可选 `DB_PASSWORD`**：8 个冻结变量中没有密码项，但 M1 要求“写入随机密码”，且选做 db 需要凭据。因此模板末尾保留 `DB_PASSWORD=`（注释标明不在冻结清单内），`init.sh` 会填随机值；当前 compose 不启用 db 时该键不被读取。若组内决定严格只保留 8 个变量，删除模板末尾该键即可，两个脚本均兼容。
- **Windows 上 `chmod 600`**：MSYS/Cygwin 只能映射读写位，显示为 644；在目标 Ubuntu 上实测为 600。交付/验收以 Linux 为准。
- **未实现**：crontab 安装、日志轮转、报告网页美化（分别归 D/C/B）。

## 8. 快速验收命令

```bash
# 1) 幂等
./init.sh && ./init.sh          # 第二次应出现“已存在，跳过”
md5sum .env                     # 两次一致

# 2) 参数与帮助
./deploy.sh --help
./deploy.sh --bogus; echo $?    # 2

# 3) 真实部署（需 B/C 文件就位）
./deploy.sh
docker compose ps               # STATUS 含 (healthy)

# 4) 停止但保留数据
./deploy.sh --down
ls out/ data/logs/
```
