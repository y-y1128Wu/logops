# -*- coding: utf-8 -*-
"""独立复算 analyze.sh 的指标，并与 report.md 里的数字逐项比对（仅用于本地验证）。

刻意不复用脚本里的 awk 逻辑：用 Python 重新解析一遍原始日志，
两边都算出同样的数字，才能证明"结果与手工核对一致"，而不是"自己证明自己"。

用法: python3 verify_metrics.py <access.log> <report.md>
"""
import re
import sys
from collections import Counter

LINE_RE = re.compile(
    r'^(\S+) \S+ \S+ \[([^\]]*)\] "(\S+) (\S+) [^"]*" (\d{3}) (\S+)'
)


def analyse(path):
    total = bad = 0
    ips = set()
    urls = Counter()
    status = Counter()
    err_url = Counter()
    err_code = Counter()
    hourly = Counter()

    opener = open
    if path.endswith(".gz"):
        import gzip
        opener = gzip.open

    with opener(path, "rt", encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            line = raw.rstrip("\n")
            if not line.strip():
                continue
            total += 1
            f = line.split()
            if len(f) < 9:
                bad += 1
                continue
            ips.add(f[0])
            urls[f[6]] += 1
            if re.fullmatch(r"\d{3}", f[8]):
                status[f[8]] += 1
                if f[8].startswith("5"):
                    err_url[f[6]] += 1
                    err_code[f[8]] += 1
            t = f[3]
            if t.startswith("["):
                parts = t.split(":")
                if len(parts) >= 2 and re.fullmatch(r"\d{2}", parts[1]):
                    hourly[parts[1]] += 1

    return {
        "total": total,
        "bad": bad,
        "ips": len(ips),
        "urls": urls,
        "status": status,
        "err_url": err_url,
        "err_code": err_code,
        "hourly": hourly,
        "n5xx": sum(err_code.values()),
    }


def cells(line):
    return [c.strip() for c in line.strip().strip("|").split("|")]


def parse_report(path):
    out = {"urls": {}, "status": {}, "err_code": {}, "hourly": {}}
    section = None
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            s = line.strip()
            if s.startswith("## "):
                section = None
                if s.startswith("## 2."):
                    section = "urls"
                elif s.startswith("## 3."):
                    section = "status"
                elif s.startswith("## 4."):
                    section = "err_code"
                elif s.startswith("## 5."):
                    section = "hourly"
                continue
            if s.startswith("### "):
                if s.startswith("### 4.1"):
                    section = "err_code"
                elif s.startswith("### 4.2"):
                    section = "err_url"
                else:
                    section = None
                continue
            if not s.startswith("|"):
                continue
            c = cells(s)
            if len(c) < 2 or set(c[0]) <= {"-"} or c[0] in ("指标", "排名", "状态码", "小时"):
                continue
            if section is None:
                if c[0] in ("总请求数", "独立 IP 数", "5xx 错误数", "无法解析行数"):
                    out[c[0]] = int(c[1])
            elif section == "urls" and len(c) >= 3:
                out["urls"][c[1].strip("`")] = int(c[2])
            elif section == "status" and len(c) >= 2:
                out["status"][c[0]] = int(c[1])
            elif section == "err_code" and len(c) == 3:
                out["err_code"][c[0]] = int(c[2])
            elif section == "hourly" and len(c) >= 2:
                out["hourly"][c[0].split()[0]] = int(c[1])
    return out


def main():
    log, report = sys.argv[1], sys.argv[2]
    a = analyse(log)
    r = parse_report(report)

    checks = [
        ("总请求数", a["total"], r.get("总请求数")),
        ("独立 IP 数", a["ips"], r.get("独立 IP 数")),
        ("5xx 错误数", a["n5xx"], r.get("5xx 错误数")),
        ("无法解析行数", a["bad"], r.get("无法解析行数")),
        ("状态码分布", dict(a["status"]), r["status"]),
        ("5xx 按状态码", dict(a["err_code"]), r["err_code"]),
        ("每小时请求数", dict(a["hourly"]), r["hourly"]),
    ]
    # TOP 榜比对：报告只列前 N，这里取前 N 名逐个比
    for i, (url, cnt) in enumerate(a["urls"].most_common(10), 1):
        checks.append((f"TOP{i} {url}", cnt, r["urls"].get(url)))

    ok = True
    for name, expect, got in checks:
        flag = "OK  " if expect == got else "FAIL"
        if expect != got:
            ok = False
            print(f"[{flag}] {name}\n        期望={expect}\n        报告={got}")
        else:
            print(f"[{flag}] {name}: {expect}")

    print()
    print("全部一致：报告数字 = 独立复算结果" if ok else "存在不一致，需检查脚本")
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
