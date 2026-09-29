#!/usr/bin/env python3
"""SSD 采集日志的唯一解析出口（机械保证数据可靠）。

规则（写死，不靠自觉）：
1) 字段匹配必须用负向后顾 (?<![A-Za-z0-9_])，禁止误命中 hash_wait_xxx_ms 这类同后缀字段；
2) 每个字段先打印**样本数**；各字段样本数不一致 → 判 INVALID；
3) 自检 d2h+store+linear+spec+commit ≈ total（容差 5%）→ 不满足判 INVALID；
4) INVALID 的数字一律不得写进汇报。
用法：python3 测试/parse_metrics.py <run_root> <tag> [tag2 ...]
"""
import re, statistics, sys
from pathlib import Path

FIELDS = ["total_ms", "d2h_ms", "store_ms", "linear_ms", "spec_ms", "commit_ms",
          "linear_pack_ms", "linear_store_ms", "spec_pack_ms", "spec_store_ms"]
SEGMENTS = ["d2h_ms", "store_ms", "linear_ms", "spec_ms", "commit_ms"]


def collect(run_dir):
    data = {f: [] for f in FIELDS}
    lines = []
    for log in sorted(Path(run_dir).glob("round-*/server.log")):
        for line in log.read_text(errors="replace").splitlines():
            if "export-profile" not in line:
                continue
            lines.append(line)
            for field in FIELDS:
                match = re.search(r"(?<![A-Za-z0-9_])" + field + r"=(\d+(?:\.\d+)?)", line)
                if match:
                    data[field].append(float(match.group(1)))
    return data, lines


def report(run_root, tag):
    data, lines = collect(Path(run_root) / tag)
    counts = {f: len(data[f]) for f in FIELDS}
    n = counts["total_ms"]
    if n == 0:
        print("%-22s INVALID(无样本)" % tag)
        return False
    if len(set(counts.values())) != 1:
        print("%-22s INVALID(样本数不一致 %s)" % (tag, counts))
        return False
    # 强自检：逐条样本五段和 ≈ 该条 total（不是中位数相加）
    bad = []
    per = {f: iter(data[f]) for f in FIELDS}
    for i in range(n):
        row = {f: data[f][i] for f in FIELDS}
        s_i = sum(row[f] for f in SEGMENTS)
        if abs(s_i - row["total_ms"]) > 0.05 * row["total_ms"]:
            bad.append((i, row["total_ms"], s_i))
    med = {f: statistics.median(data[f]) for f in FIELDS}
    seg = sum(med[f] for f in SEGMENTS)
    ok = abs(seg - med["total_ms"]) <= 0.05 * med["total_ms"]
    if bad:
        print("%-22s INVALID(逐条加和不成立: %s)" % (tag, bad[:3]))
        return False
    print("%-22s n=%d  total=%.0f  d2h=%.0f store=%.0f linear=%.0f spec=%.0f commit=%.0f | "
          "linear_store=%.0f spec_store=%.0f pack=%.0f | 五段和=%.0f %s" % (
              tag, n, med["total_ms"], med["d2h_ms"], med["store_ms"], med["linear_ms"],
              med["spec_ms"], med["commit_ms"], med["linear_store_ms"], med["spec_store_ms"],
              med["linear_pack_ms"] + med["spec_pack_ms"], seg,
              "SELF-CHECK-PASS" if ok else "SELF-CHECK-FAIL"))
    if lines:
        print("   证据行(n=%d，示例): %s" % (len(lines), lines[-1][:150]))
    return ok


def main():
    root, tags = sys.argv[1], sys.argv[2:]
    results = [report(root, tag) for tag in tags]
    print("总判定: %s" % ("全部自检通过" if all(results) else "存在 INVALID/FAIL —— 相关数字不得汇报"))
    return 0 if all(results) else 1


if __name__ == "__main__":
    sys.exit(main())
