#!/usr/bin/env bash
# =============================================================================
# gen_sample_log.sh —— 生成 nginx combined 格式的样例访问日志（用于本地测试）
#
# 用法:
#   ./tools/gen_sample_log.sh [行数] [输出路径]
#   ./tools/gen_sample_log.sh 100000 data/logs/access.log
#
# 说明:
#   * 固定随机种子 42，同样参数每次生成的内容完全一致，方便"结果可复现"的验收；
#   * 时间按"白天高、深夜低"的分时权重分布，趋势图看起来才像真流量；
#   * 只用 awk，不引入 python 等额外依赖（课程约束：bash + docker）。
# =============================================================================
set -euo pipefail

N="${1:-100000}"
OUT="${2:-data/logs/access.log}"

[[ "$N" =~ ^[1-9][0-9]*$ ]] || { printf '用法: %s [行数] [输出路径]\n' "${0##*/}" >&2; exit 2; }

mkdir -p -- "$(dirname -- "$OUT")"

awk -v n="$N" '
BEGIN {
  srand(42)

  # 常用 URL：首页占大头，静态资源与接口占中头，404 藏在细节里
  u[1] = "/";                 u[2] = "/index.html";     u[3] = "/login"
  u[4] = "/api/v1/list";      u[5] = "/api/v1/detail";  u[6] = "/static/app.js"
  u[7] = "/static/style.css"; u[8] = "/favicon.ico";    u[9] = "/search"
  u[10] = "/about";           u[11] = "/api/v1/comment"

  # 2500 个互不重复的客户端 IP：真实课程网站一周的独立 IP 正是这个量级，
  # 而不是"每行一个新 IP"——那样算出来的独立 IP 数会接近总请求数，一看就假
  np = 2500
  for (i = 1; i <= np; i++) {
    pool[i] = sprintf("10.%d.%d.%d", int((i - 1) / 65536), int((i - 1) / 256) % 256, (i - 1) % 256)
  }

  # 每小时权重：8-12 点与 19-22 点是高峰，0-5 点最闲；
  # 再乘一个 ±15% 的随机抖动，否则每个小时的请求数会整齐得像假数据
  for (i = 0; i < 24; i++) {
    if (i >= 19 && i <= 22)      w[i] = 8
    else if (i >= 8 && i <= 12)  w[i] = 6
    else if (i < 6)              w[i] = 1
    else                         w[i] = 3
    w[i] = w[i] * (0.85 + rand() * 0.3)
    cum[i] = (i == 0 ? w[i] : cum[i - 1] + w[i])
  }
  # 累计占比：把"第 k 行"映射到"一天中的第几秒"，既按时间递增，又保留高峰
  for (i = 0; i < 24; i++) cfrac[i] = cum[i] / cum[23]

  for (k = 0; k < n; k++) {
    # ---- 客户端 IP：从固定池里抽，热门用户自然被重复访问 --------------------
    ip = pool[1 + int(rand() * np)]

    # ---- 时间：随行号单调递增（真实日志按时间顺序写），密度按分时权重 -------
    x = k / n
    hour = 0
    for (i = 0; i < 24; i++) { if (x <= cfrac[i]) { hour = i; break } }
    lo = (hour == 0 ? 0 : cfrac[hour - 1])
    frac = (cfrac[hour] > lo) ? (x - lo) / (cfrac[hour] - lo) : 0
    sec = int(frac * 3600 + (rand() - 0.5) * 40)
    if (sec < 0) sec = 0
    if (sec > 3599) sec = 3599
    ts = sprintf("10/Oct/2026:%02d:%02d:%02d +0800", hour, int(sec / 60), sec % 60)

    # ---- URL：按热门程度抽，30% 的情况带查询串 ------------------------------
    p = u[1]
    r = rand()
    if      (r < 0.42) p = u[1]           # /
    else if (r < 0.52) p = u[2]           # /index.html
    else if (r < 0.60) p = u[3]           # /login
    else if (r < 0.68) p = u[4]           # /api/v1/list
    else if (r < 0.75) p = u[5]           # /api/v1/detail
    else if (r < 0.82) p = u[6]           # /static/app.js
    else if (r < 0.88) p = u[7]           # /static/style.css
    else if (r < 0.92) p = u[8]           # /favicon.ico
    else if (r < 0.96) p = u[9]           # /search
    else if (r < 0.98) p = u[10]          # /about
    else               p = u[11]          # /api/v1/comment
    if (rand() < 0.30) p = p "?id=" int(rand() * 1000)

    # ---- 方法论：只有登录/评论用 POST ---------------------------------------
    method = "GET"
    if (p ~ /^\/(login|api\/v1\/comment)/ && rand() < 0.8) method = "POST"

    # ---- 状态码：85% 正常，5xx 约 3%，404 约 5% -----------------------------
    r = rand()
    if      (r < 0.850) { st = 200; size = 1024 + int(rand() * 79000) }
    else if (r < 0.900) { st = 304; size = 0 }
    else if (r < 0.920) { st = 301; size = 162 }
    else if (r < 0.970) { st = 404; size = 153 }
    else if (r < 0.985) { st = 499; size = 0 }
    else if (r < 0.995) { st = 500; size = 0 }
    else if (r < 0.999) { st = 502; size = 0 }
    else                { st = 503; size = 0 }

    # ---- User-Agent：4 种，够 TOP 分析用 -----------------------------------
    ua[0] = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/120.0"
    ua[1] = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Safari/605.1"
    ua[2] = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0) Mobile/15E148"
    ua[3] = "curl/7.81.0"

    printf "%s - - [%s] \"%s %s HTTP/1.1\" %d %d \"-\" \"%s\"\n", \
           ip, ts, method, p, st, size, ua[int(rand() * 4)]
  }
}' > "$OUT"

printf '已生成 %s 行样例日志: %s\n' "$(wc -l < "$OUT" | tr -d ' ')" "$OUT"
