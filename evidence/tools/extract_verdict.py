#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""从一次实机跑的日志里自动汇总"八条硬门槛"（只读；不启服务、不占 GPU）。

用法：
  python3 evidence/tools/extract_verdict.py \
      --logdir <repo>/evidence/machine-accept-20261001/one-session-r13 \
      --rundir <repo>/build-rewrite/ssd-throughput-v4/random-seg-20261002j

输出：每条门槛的 判定 + 实测值 + 取数位置；缺失项标"未取得"（不猜）。
依据：evidence/machine-accept-20261001/ONE-RUN-CONTRACT.md 与 B-VERIFY-CHECKLIST.md。
"""
import argparse
import glob
import os
import re
import subprocess
import sys


def read(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except OSError:
        return ""


def newest(pattern):
    hits = sorted(glob.glob(pattern), key=os.path.getmtime)
    return hits[-1] if hits else ""


def sh(cmd):
    try:
        done = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=60)
        return (done.stdout + done.stderr).strip()
    except Exception as exc:                                        # noqa: BLE001
        return f"(命令失败: {exc})"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--logdir", required=True)
    ap.add_argument("--rundir", required=True)
    args = ap.parse_args()

    server_log = newest(os.path.join(args.rundir, "*", "server.log"))
    restart_log = newest(os.path.join(args.rundir, "*", "server-restart.log"))
    main_log = newest(os.path.join(args.logdir, "*-main.log"))
    ab_compare = os.path.join(args.logdir, "output-ab-compare.log")
    # ⑤⑥ 的取数必须"属于本轮"：优先本轮 run-dir 内的产物；logdir 内回退时必须比本轮 server.log 更新。
    srv_mtime = os.path.getmtime(server_log) if server_log and os.path.exists(server_log) else 0.0
    probe = newest(os.path.join(args.rundir, "*", "routeb-probe.log"))
    if not probe:
        cand = newest(os.path.join(args.logdir, "run-*-routeb-probe.log"))
        if cand and os.path.getmtime(cand) >= srv_mtime:
            probe = cand
    audit = newest(os.path.join(args.rundir, "*", "audit.log"))
    stale_note = ""
    if not audit:
        cand = newest(os.path.join(args.logdir, "audit-*.log"))
        if cand and os.path.getmtime(cand) >= srv_mtime:
            audit = cand
        elif cand:
            stale_note = f"（已忽略更早轮次的 {os.path.basename(cand)}）"

    srv = read(server_log)
    rows = []

    # ① 零丢点
    skips = re.findall(r"write_skipped:.*?reason=([a-z0-9_]+)", srv)
    hist = {}
    for reason in skips:
        hist[reason] = hist.get(reason, 0) + 1
    rows.append(("① 零丢点（write_skipped=0）", "PASS" if not skips else "FAIL",
                 f"count={len(skips)} {hist or ''}", os.path.basename(server_log)))

    # ② 可持续：v4-durable 的 accept_to_durable_ms 分布（p50/p95/max）
    dur = [float(x) for x in re.findall(r"accept_to_durable_ms=([0-9.]+)", srv)]
    if dur:
        dur_sorted = sorted(dur)
        p50 = dur_sorted[len(dur_sorted) // 2]
        p95 = dur_sorted[min(len(dur_sorted) - 1, int(len(dur_sorted) * 0.95))]
        rows.append(("② 可持续（μ≤λ/1.2，尾部不超线）", "见值（需对照 λ）",
                     f"n={len(dur)} p50={p50:.1f}ms p95={p95:.1f}ms max={max(dur):.1f}ms",
                     "v4-durable accept_to_durable_ms"))
    else:
        rows.append(("② 可持续", "未取得", "无 v4-durable 行", os.path.basename(server_log)))

    # ③ 重启命中
    restore = re.findall(r"restore: cached=(\d+) need_recompute=(\d+) all=(\d+)", read(restart_log))
    if restore:
        cached, need, allt = map(int, restore[-1])
        ratio = cached / allt if allt else 0.0
        rows.append(("③ 重启命中 ≥99%", "PASS" if ratio >= 0.99 else "FAIL",
                     f"cached={cached} all={allt} ratio={ratio:.4f}", os.path.basename(restart_log)))
    else:
        rows.append(("③ 重启命中", "未取得", "无 restore 行", os.path.basename(restart_log) or "缺失"))

    # ④ 输出逐字节一致
    cmp_text = read(ab_compare)
    verdict = re.search(r"verdict=(\w+)", cmp_text)
    rows.append(("④ 输出逐字节一致（H vs prefix_cache=false）",
                 "PASS" if verdict and verdict.group(1).upper() == "PASS" else
                 ("FAIL" if verdict else "未取得"),
                 (verdict.group(1) if verdict else "无 compare 结果"), "output-ab-compare.log"))

    # ⑤ 恢复字节一致（探针）
    probe_text = read(probe) if probe else ""
    ok5 = "PROBE PASS" in probe_text and "kv_byte_identical=1" in probe_text
    rows.append(("⑤ 按链恢复逐字节一致", "PASS" if ok5 else ("FAIL" if probe_text else "未取得"),
                 "PROBE PASS + kv_byte_identical=1" if ok5 else (probe_text.strip().splitlines()[-1] if probe_text else "无探针日志"),
                 os.path.basename(probe) or "缺失"))

    # ⑥ 独立审计
    audit_text = read(audit) if audit else ""
    rc = re.search(r"AUDIT_RC=(\d+)", audit_text)
    rows.append(("⑥ 独立审计", "PASS" if rc and rc.group(1) == "0" else
                 ("FAIL" if rc else "未取得"),
                 f"AUDIT_RC={rc.group(1) if rc else '?'} {stale_note}".strip(),
                 os.path.basename(audit) or "缺失"))

    # ⑦ SELFCHECK
    self_lines = re.findall(r"SELFCHECK: checkpoints=\d+ checked=\d+ restorable=(\d+) unrestorable=(\d+)", srv)
    if self_lines:
        restorable, unrestorable = self_lines[-1]
        rows.append(("⑦ SELFCHECK unrestorable=0", "PASS" if unrestorable == "0" else "FAIL",
                     f"restorable={restorable} unrestorable={unrestorable}", "server.log SELFCHECK"))
    else:
        rows.append(("⑦ SELFCHECK", "未取得", "无 SELFCHECK 行（需 FASTLLM_PREFIX_CACHE_SELFCHECK=1）", "server.log"))

    # ⑧ 资源清零（只读核对当下状态）
    ftllm = sh("pgrep -x ftllm | tr '\\n' ' '")
    port = sh("ss -ltn 2>/dev/null | grep -c ':8081' || true")
    gpu = sh("nvidia-smi --query-gpu=index,memory.used --format=csv,noheader,nounits -i 5,6,7,8,9 | tr '\\n' ' '")
    clean = (ftllm.strip() == "") and (port.strip() in ("0", "")) and all(
        int(x.split(",")[1]) == 0 for x in gpu.replace(" ", "").split("|") if "," in x) if False else None
    rows.append(("⑧ 资源清零", "见值",
                 f"ftllm=[{ftllm}] 8081监听={port} GPU5-9=[{gpu}]", "ps/ss/nvidia-smi（只读）"))

    print(f"# 八条硬门槛汇总\nlogdir={args.logdir}\nrundir={args.rundir}\n")
    for name, verdict_, value, source in rows:
        print(f"- {name}: **{verdict_}** | {value} | 取数: {source}")
    print("\n（缺失项一律标“未取得”，不得猜测；②需人工对照当轮 λ 计算 μ≤λ/1.2）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
