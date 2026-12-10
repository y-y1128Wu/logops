# 脚本开发 A · 验收证据

> 本文件记录第 4 周定稿前的最后一次复跑结果。
> 测试用假 `docker`、假 `ss`、假 `analyze.sh` 驱动，验证的是 A 岗脚本自身的
> 参数、幂等、退出码、阶段串联和失败回滚，不替代 B/C/D 的真实联调。

## 1. 环境

| 项 | 值 |
| --- | --- |
| 脚本运行环境 | Ubuntu 容器，GNU bash 5.3.9（x86_64-pc-linux-gnu） |
| 静态检查 | ShellCheck 0.11.0（`koalaman/shellcheck:stable`） |
| 容器运行时 | Docker Desktop 29.9.3（真实验收时由小组 Ubuntu 22.04 环境替换） |
| 被测文件 | `logops/init.sh`、`logops/deploy.sh`、`.env.example` |
| 测试日期 | 2026-12-10 |

## 2. 静态检查

```bash
docker run --rm -v "$PWD:/work" -w /work \
  koalaman/shellcheck:stable -x logops/init.sh logops/deploy.sh
```

结果：

```text
（无输出）
rc=0
```

说明：默认规则 0 告警；团队 `.shellcheckrc` 只关闭纯风格项 SC2250。

## 3. 自动化验收

测试脚本用桩件模拟 Docker 与 analyze，覆盖：

- `init.sh`：首次生成、重复执行不覆盖、`--help`、未知参数、缺 docker、
  越界端口、缺失变量、绝对路径、`--force` 备份重建、`.env` 权限 600、
  随机密码 32 位。
- `deploy.sh`：正常流水线、重复执行、`--no-build`、`--skip-analyze`、
  build/up/healthy/analyze 失败、容器 `unhealthy`/`exited`/超时、无 healthcheck、
  端口占用、缺 `.env`/日志/analyze、自定义 `WEB_PORT`/`TOP_N`、`--down`、
  `--keep-on-error`、TERM 信号回滚、`--dry-run`、参数退出码。

最后一次结果：

```text
结果: 118 passed, 0 failed
TEST_RC=0
```

关键用例与证据：

| 用例 | 期望 | 实际 |
| --- | --- | --- |
| `init.sh` 连跑两次 | 第二次输出“已存在，跳过”，`.env` md5 不变 | PASS |
| `init.sh` 缺 docker | `缺少依赖: docker`，rc=1 | PASS |
| `init.sh` 未知参数 | 打印用法，rc=2 | PASS |
| `init.sh --force` | 先备份，再按模板重建 | PASS |
| `init.sh` 绝对 `OUT_DIR` | 拒绝并提示相对路径，rc=1 | PASS |
| `deploy.sh` 正常 | build → up → healthy → analyze → URL | PASS |
| analyze 实参 | `--log data/logs/access.log --top 10 --out out` | PASS |
| `deploy.sh` 重复执行 | 不误报端口占用，rc=0 | PASS |
| up 失败 | 自动 `down --remove-orphans` 回滚 | PASS |
| 容器 exited | 快速失败，不空等 120s | PASS |
| 无 healthcheck | 明确报错并回滚 | PASS |
| 端口占用 | build 前失败，提示改 `WEB_PORT` | PASS |
| 收到 TERM | 打印信号、自动 down 回滚 | PASS |
| analyze 失败 | 默认回滚；`--keep-on-error` 时保留 | PASS |
| analyze 返回 0 但无报告 | 按接口判失败，默认回滚 | PASS |
| `--down` | 只 down，`out/`、`data/logs/` 保留 | PASS |
| `--dry-run` | 无 docker 环境也能打印完整命令 | PASS |

## 4. 手工复核命令（组内/教师现场）

```bash
# 0) 准备：把 B/C 的文件放到仓库根，执行一次初始化
./init.sh

# 1) 幂等（验收清单第 2 项）
md5sum .env
./init.sh
md5sum .env

# 2) 参数与退出码（验收清单第 3、4 项）
./init.sh --help
./deploy.sh --help
./deploy.sh --bogus; echo "rc=$?"        # 期望 2

# 3) 一键部署（验收清单第 12 项）
./deploy.sh
docker compose ps                         # 期望 STATUS 含 (healthy)
curl -fsS "http://127.0.0.1:${WEB_PORT}/" >/dev/null && echo "web OK"

# 4) 报告产物（验收清单第 6 项，B 的输出）
ls -l out/report.md out/summary.csv
head -n 1 out/summary.csv                 # 期望 section,item,value

# 5) 停止但保留数据（验收清单第 10 项）
./deploy.sh --down
ls out/ data/logs/
docker volume ls | grep -i logops || true
```

## 5. 与验收清单的对应关系

| 清单项 | A 岗能证明的部分 | 证据 |
| --- | --- | --- |
| 2 `init.sh` 幂等 | 第二次不覆盖、md5 不变 | 自动化用例 `init-fresh` |
| 3 依赖检查 | 缺 docker 明确提示并 exit 1 | 自动化用例 `init` 缺依赖 |
| 4 analyze 参数 | deploy 固定传 `--log/--top/--out`，缺参由 B 的脚本返回 2 | 自动化用例 `analyze 实参` |
| 6 报表完整 | deploy 校验 `report.md`、`summary.csv` 非空 | 自动化用例 `deploy-ok` / `deploy-no-report` |
| 9 健康检查 | 等 healthy；无 healthcheck 判失败 | 自动化用例 `deploy-no-health` |
| 10 数据持久化 | 回滚/`--down` 不删 `out/`、`data/logs/`、卷 | 自动化用例 `deploy-down` |
| 11 巡检告警 | 不属于 A（D 的 `check.sh`） | 由 D 验收 |
| 12 一键部署 | build → up → healthy → analyze → URL 全链路 | 自动化用例 `deploy-ok` |

## 6. 未完成/待联调

- 本环境没有 B 的真实 `analyze.sh`、C 的真实 `compose.yml`，因此真实
  `docker compose build/up/healthcheck` 的端到端冒烟需在小组仓库执行：
  `./init.sh && ./deploy.sh`。
- 真实 Ubuntu 22.04 + Docker 24 + Compose v2 上建议再跑一次本文件第 4 节命令，
  并把 `docker compose ps`、`curl`、`ls out/` 的截图交给 E 汇总。
- `check.sh`、crontab、nginx 配置、README 分别由 D/C/E 负责，不在本目录。
