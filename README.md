# LogOps 日志分析服务

## 测试命令
1. `./init.sh`
2. `./deploy.sh`
3. `./analyze.sh`
# LogOps 日志分析服务

一键交付：基于 Shell 与 Docker 的学院网站访问报告系统。clone 后一条命令完成初始化、部署、分析与巡检。

## 环境要求
- Ubuntu 22.04
- Docker 24+ / Docker Compose v2

## 快速开始（三条命令）
```bash
git clone https://github.com/y-j1128Wu/logops.git && cd logops
./init.sh
./deploy.sh
```
部署后浏览器打开 http://<主机IP>:8080/ ，报告在 http://<主机IP>:8080/report.md 。

## 单独运行
```bash
./init.sh                                                   # 初始化（可重复执行）
./analyze.sh --log data/logs/access.log --top 10 --out out  # 生成报告
./check.sh                                                  # 巡检，异常 exit 1 并写 alert.log
docker compose up -d          # 只起服务
docker compose down           # 停服务（数据保留）
```

## 环境变量（.env）
| 变量 | 说明 | 默认值 |
|------|------|--------|
| WEB_PORT | web 服务端口 | 8080 |
| TOP_N | TOP 榜单条数 | 10 |
| OUT_DIR | 报告输出目录 | out |
| DISK_THRESHOLD / MEM_THRESHOLD | 巡检阈值（%） | 80 / 90 |

> 密码不入库：仓库只提交 .env.example，.env 由 init.sh 生成并加入 .gitignore。

## 目录结构
```
logops/
├── init.sh / analyze.sh / check.sh / deploy.sh   四个脚本
├── Dockerfile / compose.yml                      镜像与编排
├── .env.example                                  环境变量模板
├── conf/                                         nginx 配置、日志生成脚本
├── data/logs/                                    挂载进容器的日志
├── out/                                          报告与告警（不入库）
├── evidence/                                     验收截图证据
└── README.md
```

## 验收记录
14 项验收逐项结果见测试报告；当前全部通过（含 deploy 37s、check 告警、指标误差 0）。

## 分工表
| 姓名 | 学号 | 角色 | 负责模块 |
|------|------|------|---------|
| 【倪岚溪】 | 【202421090115】 | 组长/架构 | 整体拆分与评审 |
| 【王瑞盈】 | 【202421090223】 | 脚本开发 A | init.sh、deploy.sh（M1、M5） |
| 【吴盈盈】 | 【202321090280】 | 脚本开发 B | analyze.sh（M2） |
| 【倪岚溪】 | 【202421090115】 | 容器与镜像 C | Dockerfile、compose.yml（M3、M4） |
| 【朱思齐】 | 【202421090088】 | 数据与巡检 D | 模拟日志、check.sh、crontab（M5） |
| 【易纾安】 | 【202421090243】 | 测试与文档 E | 验收清单、README、报告、演示材料 |
