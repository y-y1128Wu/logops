# analyze.sh 手工核对记录

- 测试数据：data/logs/access.log
- 测试时间：2026-12-03

| 核对指标 | 脚本生成的数值 | 手工命令验证 | 结果 |
| --- | --- | --- | --- |
| 总请求数 | 5 | `awk 'NF' data/logs/access.log \| wc -l` 输出 5 | ✅ 一致 |
| 独立 IP 数 | 3 | `awk '{print $1}' data/logs/access.log \| sort -u \| wc -l` 输出 3 | ✅ 一致 |
| 5xx 错误数 | 1 | `awk '$9 ~ /^5/' data/logs/access.log \| wc -l` 输出 1 | ✅ 一致 |

结论：完全体脚本计算结果与人工手工计算结果 100% 吻合，验证通过。
