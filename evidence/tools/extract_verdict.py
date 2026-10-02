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
    ap.add_argument("--tag", default="",
                    help="本轮驱动的 tag（驱动写 <tag>-main.log；与 run-dir 目录名不保证相同）")
    args = ap.parse_args()

    server_log = newest(os.path.join(args.rundir, "*", "server.log"))
    restart_log = newest(os.path.join(args.rundir, "*", "server-restart.log"))
    # main 日志必须"属于本轮"：按 run-dir 的 tag 精确取名（driver 写的是 <tag>-main.log）；
    # 取不到就视为"无 lane B 窗口"（② 退化为全量分布），**绝不**用别轮的 *-main.log。
    # 陈旧防护的基准取**本轮 run-dir 目录 mtime**（≈本轮起点），而不是 server.log 的 mtime：
    # 主日志总在服停笔之前就不再增长，用 server.log 的 mtime 会把本轮正确的 main 日志误排除。
    _start_mtime = os.path.getmtime(args.rundir) if os.path.exists(args.rundir) else 0.0
    # main 日志必须属于本轮：驱动写 <tag>-main.log，而 tag 与 run-dir 目录名**不保证相同**
    # （真机 r13：tag=random-seg-r13、run-dir=...-20261002j）⇒ 依次尝试 --tag、run-dir 目录名，
    # 再回退到 logdir 内 mtime 不早于本轮 server.log 的最新 *-main.log（陈旧防护，绝不用别轮日志）。
    main_log = ""
    for _name in [c for c in (args.tag, os.path.basename(args.rundir.rstrip("/"))) if c]:
        _candidate = os.path.join(args.logdir, f"{_name}-main.log")
        if os.path.exists(_candidate):
            main_log = _candidate
            break
    if not main_log:
        for _candidate in glob.glob(os.path.join(args.logdir, "*-main.log")):
            if os.path.getmtime(_candidate) < _start_mtime:
                continue
            if not main_log or os.path.getmtime(_candidate) > os.path.getmtime(main_log):
                main_log = _candidate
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

    # ② 可持续：λ 用 lane B（长上下文解码段）窗口算；μ 用该窗口内 v4-durable 的 accept_to_durable_ms 算。
    #    判据：p95(μ) ≤ λ/1.2 且 max(μ) 不超线（同一 λ/1.2）。窗口无法判定时退化为"全量分布 + 需人工对照 λ"。
    def hms(text):
        h, m, s = (int(x) for x in text.split(":"))
        return h * 3600 + m * 60 + s

    def wall_secs(text):
        part = text.split("T")[-1][:8]
        return hms(part)

    b_lines = re.findall(r"\[(\d\d:\d\d:\d\d)\]\s+B\d+\s+累积=(\d+)\s+实际=(\d+)", read(main_log))
    lam_ms = None
    window = ""
    if len(b_lines) >= 2:
        t0, tok0 = hms(b_lines[0][0]), int(b_lines[0][1])
        t1, tok1 = hms(b_lines[-1][0]), int(b_lines[-1][1])
        count = max(1, (tok1 - tok0) // 256)
        lam_s = max(1e-6, (t1 - t0) / count)
        lam_ms = lam_s * 1000.0
        window = f"[{b_lines[0][0]}..{b_lines[-1][0]}] Δtok={tok1 - tok0} cps={count} λ={lam_s:.3f}s/点"

    walls = re.findall(r"accept_to_durable_ms=([0-9.]+)\s+wall=([0-9T:.\-]+)", srv)
    dur = [float(ms) for ms, wall in walls] if not window else [
        float(ms) for ms, wall in walls
        if len(b_lines) >= 2 and hms(b_lines[0][0]) <= wall_secs(wall) <= hms(b_lines[-1][0])]
    if dur:
        dur_sorted = sorted(dur)
        p50 = dur_sorted[len(dur_sorted) // 2]
        p95 = dur_sorted[min(len(dur_sorted) - 1, int(len(dur_sorted) * 0.95))]
        if lam_ms:
            limit = lam_ms / 1.2
            verdict_ = "PASS" if (p95 <= limit and max(dur) <= limit) else "FAIL"
            rows.append((f"② 可持续（μ≤λ/1.2）", verdict_,
                         f"{window}；μ n={len(dur)} p50={p50:.1f} p95={p95:.1f} max={max(dur):.1f} ms；限={limit:.1f}ms",
                         "lane B 窗口 + 窗口内 v4-durable"))
        else:
            rows.append(("② 可持续（需人工对照 λ）", "见值",
                         f"n={len(dur)} p50={p50:.1f} p95={p95:.1f} max={max(dur):.1f}ms（无 lane B 窗口）",
                         "v4-durable accept_to_durable_ms"))
    else:
        rows.append(("② 可持续", "未取得", "无 v4-durable 行或窗口内无数据", os.path.basename(server_log)))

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
