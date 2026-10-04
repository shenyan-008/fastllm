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
import json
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


def newest_any(*patterns):
    """跨多个 glob 取最新（含递归 **）。

    2026-10-04（用户批准方案 A）：本仓 `.gitignore:1 = *.log` 全局忽略日志，证据入库时
    统一改成 `<name>.log.txt`；且证据目录按 run-data/ab-data/grain-probe-data 分子目录存放。
    ⇒ 取数必须同时接受 `.log` 与 `.log.txt`、并递归子目录，否则"证据已入库但工具读不到"
    （实测：把工具指向纯版本库内容 ⇒ ②③④ 全报"未取得"）。
    """
    hits = []
    for pat in patterns:
        if not pat:
            continue
        hits += glob.glob(pat, recursive=True)
    hits = sorted(set(hits), key=os.path.getmtime)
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
    ap.add_argument("--granularity", type=int, default=0,
                    help="检查点粒度 G（token）。0=自动：优先读 driver summary.json 的 verdict，"
                         "读不到才用本值；本值也<=0 时按实测恢复网格默认 2048"
                         "（依据 FINDING-GATE3-GRANULARITY-20261004.md）")
    args = ap.parse_args()

    # 方案 A（2026-10-04）：`.log` 与 `.log.txt` 都接受，且递归（证据按子目录入库）
    server_log = newest_any(os.path.join(args.rundir, "**", "server.log"),
                            os.path.join(args.rundir, "**", "server.log.txt"))
    restart_log = newest_any(os.path.join(args.rundir, "**", "server-restart.log"),
                             os.path.join(args.rundir, "**", "server-restart.log.txt"))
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
        for _suffix in ("-main.log", "-main.log.txt"):   # 驱动可能写 <tag>-main.log；证据入库为 .log.txt
            _candidate = os.path.join(args.logdir, f"{_name}{_suffix}")
            if os.path.exists(_candidate):
                main_log = _candidate
                break
        if main_log:
            break
    # 修复5b（2026-10-03，RCA 3 同源）：本仓部分轮的驱动日志直接叫 **`main.log`**（无 tag 前缀），
    # 旧实现只匹配 `*-main.log` ⇒ main_log 为空 ⇒ lane B 窗口与"停服 exit"全部读不到（实测
    # merge-verify-a1 的 `main.log` 里确有 `停服 exit=-15`，却报"未取得"）。这里显式补上该候选。
    if not main_log:
        _plain = os.path.join(args.logdir, "main.log")
        if os.path.exists(_plain) and os.path.getmtime(_plain) >= _start_mtime:
            main_log = _plain
    if not main_log:
        _cands = []
        for _pat in (os.path.join(args.logdir, "*-main.log"),
                     os.path.join(args.logdir, "*-main.log.txt")):
            _cands += glob.glob(_pat)
        for _candidate in sorted(_cands, key=os.path.getmtime):
            if os.path.getmtime(_candidate) < _start_mtime:
                continue
            if not main_log or os.path.getmtime(_candidate) > os.path.getmtime(main_log):
                main_log = _candidate
    ab_compare = os.path.join(args.logdir, "output-ab-compare.log")
    if not os.path.exists(ab_compare) and os.path.exists(ab_compare + ".txt"):
        ab_compare = ab_compare + ".txt"
    # ⑤⑥ 的取数必须"属于本轮"：优先本轮 run-dir 内的产物；logdir 内回退时必须比本轮 server.log 更新。
    srv_mtime = os.path.getmtime(server_log) if server_log and os.path.exists(server_log) else 0.0
    probe = newest_any(os.path.join(args.rundir, "**", "routeb-probe.log"),
                       os.path.join(args.rundir, "**", "routeb-probe.log.txt"))
    if not probe:
        cand = newest_any(os.path.join(args.logdir, "run-*-routeb-probe.log"),
                          os.path.join(args.logdir, "run-*-routeb-probe.log.txt"))
        if cand and os.path.getmtime(cand) >= srv_mtime:
            probe = cand
    audit = newest_any(os.path.join(args.rundir, "**", "audit.log"),
                       os.path.join(args.rundir, "**", "audit.log.txt"))
    stale_note = ""
    if not audit:
        cand = newest_any(os.path.join(args.logdir, "audit-*.log"),
                          os.path.join(args.logdir, "audit-*.log.txt"))
        if cand and os.path.getmtime(cand) >= srv_mtime:
            audit = cand
        elif cand:
            stale_note = f"（已忽略更早轮次的 {os.path.basename(cand)}）"

    srv = read(server_log)
    rows = []

    # ① 零丢点（合同 §1①：write_skipped 按 reason 分别 0、capture_skipped=0、degraded=0）
    # 2026-10-04（对抗性复核⑬）：改为统计**两份日志**并纳入 capture_skipped 与 degraded，
    # 与 driver 口径一致（旧实现只看 server.log 的 write_skipped ⇒ 出现 capture_skipped>0
    # 或重启阶段丢点时 driver FAIL、本工具 PASS）。
    _both = srv + '\n' + read(restart_log)
    skips = re.findall(r"write_skipped:.*?reason=([a-z0-9_]+)", _both)
    _caps = re.findall(r"capture skip:", _both)
    _deg = [int(x) for x in re.findall(r"degraded=(\d+)", _both)]
    _deg_max = max(_deg) if _deg else 0
    hist = {}
    for reason in skips:
        hist[reason] = hist.get(reason, 0) + 1
    _ok1 = (not skips) and (not _caps) and _deg_max == 0
    rows.append(("① 零丢点（write_skipped/capture_skipped/degraded）", "PASS" if _ok1 else "FAIL",
                 f"write_skipped={len(skips)} {hist or ''} capture_skipped={len(_caps)} "
                 f"degraded_max={_deg_max}",
                 "server.log+server-restart.log"))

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
    # 2026-10-04（对抗性复核⑩）：退化路径必须是**全量**（合同 §8 第 1 条：取数＝`v4-durable`
    # 行的 accept_to_durable_ms，全量）。旧实现在能算出 lane B 窗口时把样本过滤进窗口
    # （a4 实测 n=20，全量 72）⇒ 同一份数据 driver PASS、本工具 FAIL。窗口 λ 仅作参考量。
    dur = [float(ms) for ms, wall in walls]
    if dur:
        dur_sorted = sorted(dur)
        p50 = dur_sorted[len(dur_sorted) // 2]
        p95 = dur_sorted[min(len(dur_sorted) - 1, int(len(dur_sorted) * 0.95))]
        p99r = dur_sorted[min(len(dur_sorted) - 1, int(len(dur_sorted) * 0.99))]
        # 2026-10-04（对齐合同 §8 第 1 条 + 消除与 driver 的矛盾）：
        #   合同判据＝每检查点 p99 ≤ 10 s **且** μ ≤ λ/1.2，取数＝**全量** v4-durable；
        #   λ 是循环判据、只作参考。原实现只看 lane B 窗口 ⇒ 与 driver（全量）矛盾
        #   （a4 实测：driver 判 PASS，本工具判 FAIL）。
        #   取数优先级：①driver 的 summary.json verdict（单一来源）；②退化＝全量自算。
        v2 = None
        try:
            _s2 = sorted(glob.glob(os.path.join(args.rundir, "**", "summary.json"), recursive=True),
                         key=os.path.getmtime)
            if _s2:
                v2 = (json.load(open(_s2[-1], encoding="utf-8")).get("verdict") or {}).get(
                    "合同②可持续(μ≤λ/1.2且p99≤10s)")
        except Exception:                                           # noqa: BLE001
            v2 = None
        if isinstance(v2, dict):
            # 2026-10-04（对抗性复核⑨）：**不再**用 --granularity 关闭本路径。
            # 该 flag 的语义只属于门③；旧条件会让"沿用 T1 旧例传 --granularity 2048"的
            # 操作员退回到 lane-B 自算路径，从而与 driver 判 PASS 直接矛盾（a4 实测复现）。
            rows.append(("② 可持续（p99≤10s 且 μ≤λ/1.2，与 driver 同源）",
                         "PASS" if v2.get("pass") else "FAIL",
                         "μ_median=%s p95=%s p99=%s max=%s λ=%s 限(p99)=%s ms" % (
                             v2.get("mu_median_ms"), v2.get("p95_ms"), v2.get("p99_ms"),
                             v2.get("max_ms"), v2.get("lambda_ms"), v2.get("p99_limit_ms")),
                         "summary.json: verdict['合同②可持续…']"))
        elif lam_ms:
            limit = lam_ms / 1.2
            verdict_ = "PASS" if (p99r <= 10000.0 and p50 <= limit) else "FAIL"
            rows.append(("② 可持续（全量自算：p99≤10s 且 μ≤λ/1.2）", verdict_,
                         f"{window}；μ n={len(dur)} p50={p50:.1f} p95={p95:.1f} p99={p99r:.1f} "
                         f"max={max(dur):.1f} ms；λ参考限={limit:.1f}ms",
                         "全量 v4-durable accept_to_durable_ms"))
        else:
            rows.append(("② 可持续（需人工对照 λ）", "见值",
                         f"n={len(dur)} p50={p50:.1f} p95={p95:.1f} p99={p99r:.1f} "
                         f"max={max(dur):.1f}ms（无 lane B 窗口，λ 无法算）",
                         "全量 v4-durable accept_to_durable_ms"))
    else:
        rows.append(("② 可持续", "未取得", "无 v4-durable 行或窗口内无数据", os.path.basename(server_log)))

    # ③ 重启命中（2026-10-04 用户拍板改口径：判"对齐零缺口"，ratio 降为附注）
    #   通过条件＝cached>0 且 cached % G == 0 且 all-cached < G（G＝检查点粒度）。
    #   为什么改：粒度由 model->GetChunkedPrefillSize() 决定（实测 2048），
    #   --prefix_cache_checkpoint_interval 无法加密 ⇒ 只卡 ratio≥0.99 对短请求结构性不可达。
    #   取数优先级：①driver 的 summary.json verdict（**单一判据来源**，与驱动逐字一致）；
    #   ②退化：从 server-restart.log 自算（G 用 --granularity，缺省按实测 2048）。
    #   依据：evidence/machine-accept-20261001/FINDING-GATE3-GRANULARITY-20261004.md
    v3 = None
    try:
        # 优先本轮 run-dir 内的 summary.json；**只有**找不到才回退 logdir。
        # （2026-10-04 修正：若把 logdir 一起并入排序，会挑到 logdir 里更晚的
        #   grain-probe-data/summary.json ⇒ 门③ 读到探针那组数，而不是主跑的。）
        _sums = sorted(glob.glob(os.path.join(args.rundir, "**", "summary.json"), recursive=True),
                       key=os.path.getmtime)
        if not _sums:
            _sums = sorted(glob.glob(os.path.join(args.logdir, "**", "summary.json"), recursive=True),
                           key=os.path.getmtime)
        if _sums:
            v3 = (json.load(open(_sums[-1], encoding="utf-8")).get("verdict") or {}).get(
                "合同③重启命中≥99%")
    except Exception:                                               # noqa: BLE001
        v3 = None
    if isinstance(v3, dict) and int(getattr(args, "granularity", 0) or 0) <= 0:
        _d = v3.get("detail") or {}
        _txt = "；".join(
            "%s: cached=%s all=%s gap=%s ratio=%s ratio_ok=%s" % (
                k, x.get("cached"), x.get("all"), x.get("gap"), x.get("ratio"), x.get("ratio_ok"))
            for k, x in _d.items())
        rows.append(("③ 重启命中（对齐零缺口，与 driver 同源）",
                     "PASS" if v3.get("pass") else "FAIL",
                     "G=%s；%s" % (v3.get("granularity"), _txt or "(detail 空)"),
                     "summary.json: verdict['合同③重启命中≥99%']"))
    else:
        restore = re.findall(r"restore: cached=(\d+) need_recompute=(\d+) all=(\d+)", read(restart_log))
        if restore:
            _g = int(getattr(args, "granularity", 0) or 0)
            if _g <= 0:
                _g = 2048          # 实测恢复网格（见 FINDING-GATE3-GRANULARITY-20261004.md）
            _det, _allok = [], True
            # 判**全部**重放（原实现只取 restore[-1]，会漏判更长的请求）
            for _i, (_c, _n, _a) in enumerate(restore, 1):
                _c, _a = int(_c), int(_a)
                _ratio = _c / _a if _a else 0.0
                _gap = max(0, _a - _c)
                _ok = (_c > 0) and (_c % _g == 0) and (_gap < _g)
                _allok = _allok and _ok
                _det.append("#%d cached=%d all=%d gap=%d ratio=%.4f ok=%s"
                            % (_i, _c, _a, _gap, _ratio, _ok))
            rows.append(("③ 重启命中（对齐零缺口，自算，共 %d 条重放）" % len(restore),
                         "PASS" if _allok else "FAIL",
                         "G=%d；%s（ratio≥0.99 仅作附注）" % (_g, "；".join(_det)),
                         os.path.basename(restart_log)))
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
    # 注意（2026-10-03 复核）：`run_one_session.sh` 的"唯一一次"驱动**不跑** routeb_probe，
    # 因此本项在这条链路上必然取不到值 —— 如实标"未取得/需单独补跑"，绝不伪造成通过。
    probe_text = read(probe) if probe else ""
    ok5 = "PROBE PASS" in probe_text and "kv_byte_identical=1" in probe_text
    if ok5:
        rows.append(("⑤ 按链恢复逐字节一致", "PASS", "PROBE PASS + kv_byte_identical=1",
                     os.path.basename(probe)))
    elif probe_text:
        rows.append(("⑤ 按链恢复逐字节一致", "FAIL", probe_text.strip().splitlines()[-1],
                     os.path.basename(probe)))
    else:
        rows.append(("⑤ 按链恢复逐字节一致", "未取得（需单独补跑 routeb_probe）",
                     "本轮 run-dir 与 logdir 均无 routeb-probe.log；run_one_session.sh 不跑该探针",
                     "缺失"))

    # ⑥ 独立审计（2026-10-03 修：审计脚本从不打印 AUDIT_RC=，实际输出是
    #     `[v4-audit] OK|FAIL <dir> {...}` 与结尾 `[v4-audit] N/M 个目录通过`）。
    audit_text = read(audit) if audit else ""
    audit_rc = re.search(r"AUDIT_RC=(\d+)", audit_text)                 # 旧格式兼容
    audit_passed = re.search(r"\[v4-audit\]\s+(\d+)/(\d+)\s+个目录通过", audit_text)
    audit_status = re.findall(r"\[v4-audit\]\s+(OK|FAIL)\s", audit_text)
    # 2026-10-04（对抗性复核⑭）：合同 §1⑥ 还要求 `catalog_block_edges_checked > 0`。
    # 审计脚本在 route_b_chains 为空时该字段为 0 且**仍打印 OK**（ssd_audit_cache_v4.py
    # :165/845-848/893）⇒ 旧实现会 driver FAIL / 本工具 PASS。这里补上该字段判定。
    _edges = [int(x) for x in re.findall(r'"catalog_block_edges_checked"\s*:\s*(\d+)', audit_text)]
    _edges_ok = bool(_edges) and max(_edges) > 0
    _edges_txt = f"catalog_block_edges_checked={max(_edges) if _edges else '未取得'}"
    if audit_passed:
        good, total = (int(x) for x in audit_passed.groups())
        _ok6 = (good == total) and _edges_ok
        rows.append(("⑥ 独立审计", "PASS" if _ok6 else "FAIL",
                     f"{good}/{total} 个目录通过；状态={audit_status or '无'}；{_edges_txt} "
                     f"{stale_note}".strip(),
                     os.path.basename(audit)))
    elif audit_rc:
        _ok6 = (audit_rc.group(1) == "0") and _edges_ok
        rows.append(("⑥ 独立审计", "PASS" if _ok6 else "FAIL",
                     f"AUDIT_RC={audit_rc.group(1)}；{_edges_txt} {stale_note}".strip(),
                     os.path.basename(audit)))
    elif audit_status:
        _ok6 = all(s == "OK" for s in audit_status) and _edges_ok
        rows.append(("⑥ 独立审计", "PASS" if _ok6 else "FAIL",
                     f"状态={audit_status}；{_edges_txt} {stale_note}".strip(), os.path.basename(audit)))
    else:
        rows.append(("⑥ 独立审计", "未取得", f"无 [v4-audit] 输出 {stale_note}".strip(),
                     os.path.basename(audit) or "缺失"))

    # ⑦ SELFCHECK（修复4，RCA 4）：旧实现只读 `server.log` ⇒ 首次启动的空检查
    # （checkpoints=0）会被判成 PASS（"空绿"）。真实检查点覆盖出现在**重启阶段**的
    # `server-restart.log`（SELFCHECK 只在进程内 store 首次创建时触发一次）。
    # 这里把两份日志按【首服 → 重启】顺序拼接后取**最后一条**；
    # 并对"空检查"与"覆盖被上限截断"（SELFCHECK-COVERAGE ... PARTIAL）显式标注，
    # 绝不给出静默通过。
    srv_all = srv + "\n" + read(restart_log)
    self_hits = re.findall(
        r"SELFCHECK: checkpoints=(\d+) checked=(\d+) restorable=(\d+) unrestorable=(\d+)", srv_all)
    cover_hits = re.findall(
        r"SELFCHECK-COVERAGE: checkpoints=(\d+) checked=(\d+) limit=(\d+) \(0=all\)( PARTIAL)?", srv_all)
    self_src = "server.log+server-restart.log 末条 SELFCHECK"
    if self_hits:
        ckpts, checked, restorable, unrestorable = self_hits[-1]
        note = f"checkpoints={ckpts} checked={checked} restorable={restorable} unrestorable={unrestorable}"
        if ckpts == "0":
            rows.append(("⑦ SELFCHECK unrestorable=0", "未取得",
                         f"{note}（空检查：0 个检查点，不构成有效覆盖）", self_src))
        else:
            status = "PASS" if unrestorable == "0" else "FAIL"
            if cover_hits:
                c_cp, c_ck, c_lim, partial = cover_hits[-1]
                if partial or c_ck != c_cp:
                    status = "FAIL"
                    note += f"；覆盖被上限截断 limit={c_lim}（PARTIAL）"
            rows.append(("⑦ SELFCHECK unrestorable=0", status, note, self_src))
    else:
        rows.append(("⑦ SELFCHECK", "未取得", "无 SELFCHECK 行（需 FASTLLM_PREFIX_CACHE_SELFCHECK=1）",
                     "server.log+server-restart.log"))

    # ⑧ 资源清零（只读核对当下状态；2026-10-03 修：原 `if False else None` 是死代码，恒"见值"）
    ftllm = sh("pgrep -x ftllm | tr '\\n' ' '")
    port = sh("ss -ltn 2>/dev/null | grep -c ':8081' || true")
    gpu = sh("nvidia-smi --query-gpu=index,memory.used --format=csv,noheader,nounits -i 5,6,7,8,9 | tr '\\n' ' '")
    gpu_pairs = [(int(i), int(m)) for i, m in re.findall(r"(\d+)\s*,\s*(\d+)", gpu)]
    ftllm_ok = ftllm.strip() == ""
    port_ok = port.strip() in ("0", "")
    gpu_ok = bool(gpu_pairs) and all(m == 0 for _, m in gpu_pairs)
    detail8 = (f"ftllm=[{ftllm or '无'}]（{'OK' if ftllm_ok else 'FAIL'}） "
               f"8081监听={port or '?'}（{'OK' if port_ok else 'FAIL'}） "
               f"GPU5-9=[{gpu or '?'}]（{'OK' if gpu_ok else 'FAIL/未取得'}）")
    if not gpu_pairs:
        rows.append(("⑧ 资源清零", "未取得",
                     detail8 + "；nvidia-smi 无有效 (index,memory.used) 输出，无法核验显存",
                     "ps/ss/nvidia-smi（只读）"))
    else:
        rows.append(("⑧ 资源清零", "PASS" if (ftllm_ok and port_ok and gpu_ok) else "FAIL",
                     detail8, "ps/ss/nvidia-smi（只读）"))

    # ①附 检查点账目（S4e-4，2026-10-03 追加）：expected（模型侧）== durable（v4-durable 成功行）。
    # 口径：`v4-store-cum` 行里的 durable_checkpoints 是**滞后快照**（最后一笔提交前打印），
    # 不能直接拿来比 expected；权威 durable 取 `v4-durable` 成功行计数。
    exp_all = [int(x) for x in re.findall(r"expected_checkpoints=(\d+)", srv)]
    durable_lines = len(re.findall(r"v4-durable: key=", srv))
    snap = re.findall(r"durable_checkpoints=(\d+)", srv)
    if exp_all:
        ok_acct = max(exp_all) == durable_lines
        rows.append(("①附 检查点账目 expected==durable",
                     "PASS" if ok_acct else "FAIL",
                     f"expected={max(exp_all)} durable(v4-durable 行)={durable_lines} "
                     f"store快照durable={snap[-1] if snap else '?'}",
                     "server.log expected_checkpoints / v4-durable"))
    else:
        rows.append(("①附 检查点账目 expected==durable", "未取得",
                     "无 expected_checkpoints 行", "server.log"))

    # ⑨ 发布后引用不可读（S4e-5，2026-10-03 追加）：服务端标志位 + 审计引用核对。
    self_unread = (len(re.findall(r"v4 object unreadable", srv))
                   + len(re.findall(r"v4 publish refused", srv))
                   + len(re.findall(r"v4 checkpoint withheld", srv)))
    audit_unread = None
    for line in audit_text.splitlines():
        if "[v4-audit]" in line and "{" in line and line.rstrip().endswith("}"):
            try:
                stats = json.loads(line[line.index("{"):line.rindex("}") + 1])
                audit_unread = stats.get("published_refs_unreadable")
                if audit_unread is None:
                    audit_unread = (stats.get("manifest_coverage") or {}).get("missing_refs")
            except Exception:                                       # noqa: BLE001
                pass
    total_unread = self_unread + (audit_unread or 0)
    rows.append(("⑨ 发布后引用不可读=0", "PASS" if total_unread == 0 else "FAIL",
                 f"object_unreadable/publish_refused/withheld={self_unread} "
                 f"audit_unreadable_refs={audit_unread if audit_unread is not None else '未取得'}",
                 "server.log 标志位 + audit.log published_refs_unreadable"))

    # ⑩ drain 未超时（2026-10-03 新增，S4e）：`drain timeout` / `drain timed out` 出现次数必须为 0。
    # 实据：t1e-accounting-a1 / s1-verify-a1 的 server.log 都有 drain timeout + "exit code 3"，
    # 而旧判据一条都不覆盖 ⇒ 驱动仍判 all_pass=True。
    drain_hits = (len(re.findall(r"\[Prefix SSD\] drain timeout", srv))
                  + len(re.findall(r"drain timed out", srv)))
    rows.append(("⑩ drain 未超时（次数=0）", "PASS" if drain_hits == 0 else "FAIL",
                 f"drain timeout/timed out 出现 {drain_hits} 次"
                 + ("；本轮 server.log 无 drain timeout" if drain_hits == 0
                    else "（drain 超时 ⇒ 服务端以 exit 3 退出）"),
                 "server.log drain timeout / drain timed out"))

    # ⑪ degraded=0（2026-10-03 新增，S4e）：所有 `degraded=` 行的最大值必须为 0。
    deg = [int(x) for x in re.findall(r"degraded=(\d+)", srv)]
    rows.append(("⑪ degraded=0", "PASS" if deg and max(deg) == 0 else ("未取得" if not deg else "FAIL"),
                 f"出现行数={len(deg)} max={max(deg) if deg else '?'}",
                 "server.log ssd-watermark/export-profile/v4-store-cum"))

    # ⑫ 配额淘汰=0（修复5，2026-10-03，RCA G）：`v4 admission eviction` 会把**最老的存活检查点**
    # 置 `roots.live=0` 并写 ERASE（历史根消失、物理字节不回收）⇒ 属"脏状态"，旧脚本完全不查。
    evict_hits = re.findall(r"v4 admission eviction", srv_all)
    rows.append(("⑫ 配额淘汰=0", "PASS" if len(evict_hits) == 0 else "FAIL",
                 f"v4 admission eviction 行数={len(evict_hits)}",
                 "server.log+server-restart.log"))

    # ⑬ 停服 exit code（修复5）：旧脚本只打印不判定 ⇒ 这里把驱动日志里的 `停服 exit=N` 显式列出。
    # 语义：native drain 正常应为 0；drain 超时（修复1 之前）会走 exit 3；被 SIGTERM 终止常见 -15。
    # 注意：它**不是**判据（合同未把 exit code 列为门槛），只作为人工判定依据显式呈现。
    stop_exit = ""
    if main_log:
        m = re.findall(r"停服 exit=(-?\d+)", read(main_log))
        stop_exit = m[-1] if m else ""
    rows.append(("⑬ 停服 exit code（人工判定）", stop_exit if stop_exit else "未取得",
                 f"停服 exit={stop_exit}" if stop_exit else "驱动日志无 `停服 exit=` 行",
                 os.path.basename(main_log) if main_log else "缺失"))

    print(f"# 八条硬门槛汇总（含 S4e 追加细项 ①附/⑨/⑩/⑪ 与修复5 追加 ⑫/⑬）\nlogdir={args.logdir}\nrundir={args.rundir}\n")
    for name, verdict_, value, source in rows:
        print(f"- {name}: **{verdict_}** | {value} | 取数: {source}")
    print("\n（缺失项一律标“未取得”，不得猜测；②需人工对照当轮 λ 计算 μ≤λ/1.2）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
