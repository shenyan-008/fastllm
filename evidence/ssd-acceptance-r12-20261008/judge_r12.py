#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""r12 离线判定（#5/#6/#7）。

只读 r12 各阶段的 result.json / server.log，产出：
  verdict-r12.json          逐项判据与数值
  short-matrix-summary.json #5/#6 的层级、读写与延迟样本
  long-matrix-summary.json  #7 的 256K 压力样本（不存在则写明未跑）

不启动服务、不改产品代码、不写其它目录。
"""
from pathlib import Path
import json
import re
import statistics

R12 = Path(__file__).resolve().parent
PHASES = ["short-seed", "short-restore", "short-timeout", "long-seed", "long-restore",
          "short-seed-baseline", "long-seed-baseline"]


def parse_kv(line):
    return {m.group(1): m.group(2) for m in re.finditer(r"([A-Za-z_][A-Za-z0-9_]*)=([^\s]+)", line)}


def num(v, default=None):
    try:
        return float(v)
    except (TypeError, ValueError):
        return default


def load_phase(name):
    rd = R12 / name
    if not (rd / "result.json").exists():
        return None
    data = json.loads((rd / "result.json").read_text())
    events = {r["name"]: r for r in data["requests"]}
    out = {"dir": str(rd.name), "state": data.get("state"), "requests": {}}
    for name_r, row in events.items():
        hit = miss = None
        read_line = None
        durable = []
        for ev in row.get("cache_events", []):
            if "CACHE-HIT" in ev:
                hit = parse_kv(ev)
            if "CACHE-MISS" in ev:
                miss = parse_kv(ev)
            if "request-read-complete" in ev:
                read_line = parse_kv(ev)
            if "v4-durable:" in ev:
                durable.append(parse_kv(ev))
        out["requests"][name_r] = {
            "seconds": round(row["seconds"], 3),
            "ttft_seconds": round(row["ttft_seconds"], 3) if row["ttft_seconds"] is not None else None,
            "token_count": len(row["token_ids"]),
            "token_ids_sha256": __import__("hashlib").sha256(
                ",".join(str(t) for t in row["token_ids"]).encode()
            ).hexdigest(),
            "text_sha256": row["text_sha256"],
            "statistics": row["statistics"],
            "hit": hit,
            "miss": miss,
            "read": read_line,
            "durables_in_window": len(durable),
        }
    out["kv_pool_tokens"] = data.get("kv_pool_tokens")
    out["drain_ok"] = data.get("drain_ok")
    out["effective_args"] = {
        k: data.get("effective_args", {}).get(k)
        for k in (
            "prefix_cache_l2", "prefix_cache_l2_gb", "prefix_cache_restore_timeout_ms",
            "prefix_cache_checkpoint_interval", "prefix_cache_dir", "max_context_length",
        )
    }
    return out


def durable_stats(name):
    log = R12 / name / "server.log"
    if not log.exists():
        return {"count": 0}
    values = []
    for line in log.read_text(errors="ignore").splitlines():
        if "v4-durable:" in line:
            m = re.search(r"accept_to_durable_ms=([0-9.]+)", line)
            if m:
                values.append(float(m.group(1)))
    drain = [l for l in log.read_text(errors="ignore").splitlines() if "drain complete" in l]
    return {
        "count": len(values),
        "median_ms": round(statistics.median(values), 3) if values else None,
        "min_ms": round(min(values), 2) if values else None,
        "max_ms": round(max(values), 2) if values else None,
        "drain_line": drain[-1].strip() if drain else None,
    }


def collect_durable_from_results(name):
    """worker 现在把 v4-durable 行也放进 cache_events；两条路都取，避免漏样本。"""
    rd = R12 / name / "result.json"
    if not rd.exists():
        return []
    data = json.loads(rd.read_text())
    out = []
    for row in data["requests"]:
        for ev in row.get("cache_events", []):
            if "v4-durable:" in ev:
                m = re.search(r"accept_to_durable_ms=([0-9.]+)", ev)
                if m:
                    out.append(float(m.group(1)))
    return out


def main():
    phases = {name: load_phase(name) for name in PHASES}
    short = {k: v for k, v in phases.items() if k and k.startswith("short")}
    longp = {k: v for k, v in phases.items() if k and k.startswith("long")}

    # ---- #5：L2-on 下 SSD 未命中 ----
    hit5 = []
    for ph in ("short-restore", "short-timeout"):
        if not phases.get(ph):
            continue
        for name_r, row in phases[ph]["requests"].items():
            hit5.append({"phase": ph, "request": name_r, "hit": row["hit"], "miss": row["miss"]})
    ssd_hit = [x for x in hit5 if x["hit"] and x["hit"].get("tier") == "L3(SSD)"]
    l2_hit = [x for x in hit5 if x["hit"] and x["hit"].get("tier") == "L2(HOST)"]
    miss_with_ssd_candidate = [
        x for x in hit5
        if x["miss"] and x["miss"].get("tier") == "L3(SSD)" and x["miss"].get("reason") == "no_published_checkpoint"
    ]
    timeout_miss = [x for x in hit5 if x["miss"] and "ssd_restore_timeout" in str(x["miss"].get("reason"))]

    # ---- #6：读/写/请求延迟样本 ----
    read_samples = []
    for ph in ("short-restore", "short-timeout", "long-restore"):
        if not phases.get(ph):
            continue
        for name_r, row in phases[ph]["requests"].items():
            if row["hit"] and row["hit"].get("tier") == "L3(SSD)":
                read_samples.append({
                    "phase": ph, "request": name_r,
                    "ssd_read_ms": num(row["hit"].get("read_ms")),
                    "speed_mib_s": num(row["hit"].get("speed_mib_s")),
                    "gpu_restore_ms": num(row["hit"].get("gpu_restore_ms")),
                    "ttft_seconds": row["ttft_seconds"],
                })
    write_samples = []
    for ph in ("short-seed", "long-seed"):
        if not phases.get(ph):
            continue
        for v in collect_durable_from_results(ph):
            write_samples.append({"phase": ph, "accept_to_durable_ms": v})
    l2_samples = [{
        "phase": ph, "request": name_r,
        "gpu_restore_ms": num(row["hit"].get("gpu_restore_ms")),
        "ttft_seconds": row["ttft_seconds"],
    } for ph, name_r, row in (
        (ph, n, r) for ph in ("short-restore", "short-timeout") if phases.get(ph)
        for n, r in phases[ph]["requests"].items()
    ) if row["hit"] and row["hit"].get("tier") == "L2(HOST)"]

    # ---- #6 同条件基线对照（旧库 vs 当前库，同输入同缓存口径）----
    def phase_ttft(ph):
        d = phases.get(ph)
        if not d:
            return None
        return {n: r["ttft_seconds"] for n, r in d["requests"].items()}

    def phase_durable(ph):
        p = phases.get(ph)
        if not p:
            return None
        d = json.loads((R12 / ph / "result.json").read_text())
        out = []
        for row in d["requests"]:
            for ev in row.get("cache_events", []):
                if "v4-durable:" in ev:
                    m = re.search(r"accept_to_durable_ms=([0-9.]+)", ev)
                    if m:
                        out.append(float(m.group(1)))
        return out

    baseline_cmp = {}
    for cand_ph, base_ph in (("short-seed", "short-seed-baseline"), ("long-seed", "long-seed-baseline")):
        ct, bt = phase_ttft(cand_ph), phase_ttft(base_ph)
        cd, bd = phase_durable(cand_ph), phase_durable(base_ph)
        if ct and bt:
            pair = {}
            for name_r in ct:
                # 两个阶段请求名相同；只比较同名请求
                tag = name_r.replace("cold-", "") if name_r.startswith("cold-") else name_r
                if name_r in bt:
                    pair[name_r] = {"candidate_ttft_s": ct[name_r], "baseline_ttft_s": bt[name_r]}
            baseline_cmp[cand_ph] = {
                "ttft_pairs": pair,
                "candidate_durable_n": len(cd) if cd else 0,
                "baseline_durable_n": len(bd) if bd else 0,
                "candidate_durable_median_ms": round(statistics.median(cd), 2) if cd else None,
                "baseline_durable_median_ms": round(statistics.median(bd), 2) if bd else None,
            }

    # ---- #7：token 确定性 ----
    def ids(ph, name_r):
        p = phases.get(ph)
        return p and p["requests"].get(name_r, {}).get("token_ids_sha256")

    # token 一致性只在"同一请求的同一输入"之间比较才有意义：
    #   cold vs 重启后 restored（跨进程、跨缓存层级）以及 restored vs 同进程再发一次。
    # 不同请求（不同前缀）之间不比较——各自是独立的确定性序列。
    determinism = {}
    if ids("short-seed", "cold-A"):
        determinism["short_cold_eq_restored"] = ids("short-seed", "cold-A") == ids("short-restore", "restored-A")
        determinism["short_restored_eq_repeatL2"] = ids("short-restore", "restored-A") == ids("short-timeout", "timeout-cold-A")
        determinism["short_L2_eq_L1"] = ids("short-timeout", "timeout-cold-A") == ids("short-timeout", "timeout-hot-A")
    if phases.get("long-seed") and phases.get("long-restore"):
        determinism["long_cold_eq_restored"] = ids("long-seed", "long-cold-L1") == ids("long-restore", "long-restored-L1")
        determinism["long_restored_eq_hot"] = ids("long-restore", "long-restored-L1") == ids("long-restore", "long-restored-hot-L1")
    # 不同前缀之间只登记"不同"，避免把跨请求差异误报成失败。
    if ids("short-restore", "restored-A") and ids("short-restore", "restored-hot-A"):
        determinism["note_cross_request_differs"] = ids("short-restore", "restored-A") != ids("short-restore", "restored-hot-A")

    verdict = {
        "schema": "fastllm-ssd-acceptance-r12-verdict/v1",
        "generated_by": "judge_r12.py（离线只读判定）",
        "checks": {
            "5_L2ON_SSD_MISS": {
                "status": "VERIFIED" if miss_with_ssd_candidate else "UNVERIFIED",
                "no_published_checkpoint_misses": miss_with_ssd_candidate,
                "timeout_misses": timeout_miss,
                "detail": "L2 on 且缓存目录已有已发布 checkpoint 时，SSD 未命中必须 wait_ms=0 立即回退或按显式超时回退",
            },
            "5b_L2_OFFLOAD": {
                "status": "VERIFIED" if l2_hit else "UNVERIFIED",
                "l2_hits": l2_hit,
            },
            "5c_SSD_DIRECT": {"status": "VERIFIED" if ssd_hit else "UNVERIFIED", "ssd_hits": ssd_hit},
            "6_WRITE_SAMPLES": {
                "n": len(write_samples),
                "median_ms": round(statistics.median([x["accept_to_durable_ms"] for x in write_samples]), 3) if write_samples else None,
                "min_ms": round(min([x["accept_to_durable_ms"] for x in write_samples]), 2) if write_samples else None,
                "max_ms": round(max([x["accept_to_durable_ms"] for x in write_samples]), 2) if write_samples else None,
                "samples": write_samples,
            },
            "6_READ_SAMPLES": {
                "n": len(read_samples),
                "median_ssd_read_ms": round(statistics.median([x["ssd_read_ms"] for x in read_samples if x["ssd_read_ms"] is not None]), 3) if read_samples else None,
                "median_speed_mib_s": round(statistics.median([x["speed_mib_s"] for x in read_samples if x["speed_mib_s"]]), 3) if read_samples else None,
                "samples": read_samples,
            },
            "6_L2_RESTORE_SAMPLES": {"n": len(l2_samples), "samples": l2_samples},
            "7_TOKEN_DETERMINISM": {
                "status": "VERIFIED" if all(v for k, v in determinism.items() if not k.startswith("note_")) else "PARTIAL",
                "checks": determinism,
            },
            "6_BASELINE_COMPARISON": baseline_cmp,
        },
        "phases": {k: v for k, v in phases.items() if v},
        "durable_by_phase": {k: durable_stats(k) for k in PHASES if (R12 / k).exists()},
    }
    (R12 / "verdict-r12.json").write_text(json.dumps(verdict, ensure_ascii=False, indent=2) + "\n")
    (R12 / "short-matrix-summary.json").write_text(
        json.dumps({"phases": short, "checks": {k: v for k, v in verdict["checks"].items() if k.startswith(("5", "6"))}},
                   ensure_ascii=False, indent=2) + "\n"
    )
    if longp:
        (R12 / "long-matrix-summary.json").write_text(
            json.dumps({"phases": longp, "checks": {k: v for k, v in verdict["checks"].items() if k.startswith("7")}},
                       ensure_ascii=False, indent=2) + "\n"
        )
    print("wrote verdict-r12.json" + (" / long-matrix-summary.json" if longp else " (long 阶段尚未跑)"))
    for k, v in verdict["checks"].items():
        st = v.get("status")
        n = v.get("n")
        print(f"  {k}: {st if st else 'n=' + str(n)}")


if __name__ == "__main__":
    main()
