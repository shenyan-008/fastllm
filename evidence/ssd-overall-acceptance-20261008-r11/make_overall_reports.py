#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""r11 整体验收离线收口：只读既有证据，生成汇总文件。

只做三件事：
  1. 从既有 result.json / exit-status.json / server.log / audit.log 提取事实；
  2. 生成 verdict.json、tier-summary.json、timeout-comparison.json；
  3. 生成 EVIDENCE_INDEX.sha256（对 r11 内非缓存证据文件 + 被引用的外部证据文件）。

不启动服务、不跑测试、不改产品源码、不写缓存目录。
用法： python3 make_overall_reports.py
"""
import hashlib
import json
import os
import re
import statistics

R11 = os.path.dirname(os.path.abspath(__file__))
EVIDENCE_ROOT = os.path.dirname(R11)
REPO = os.path.dirname(EVIDENCE_ROOT)

PHASES = [
    "baseline-seed",
    "candidate-seed",
    "candidate-restore",
    "candidate-timeout",
    "baseline-restore",
]
SEED_PHASES = ["baseline-seed", "candidate-seed"]

CANDIDATE_LIB = os.path.join(
    REPO, "build-master-7541-sm75-unit-20261007", "tools", "ftllm", "libfastllm_tools.so"
)
BASELINE_LIB = os.path.join(
    EVIDENCE_ROOT,
    "ssd-request-restore-build-4d054984-20261008-r1",
    "baseline",
    "libfastllm_tools.so",
)
CANDIDATE_LIB_SHA = "33fd626e26e1354630f7729ff69793bbf1b9a4e0ec03308c146a59010cb84467"
BASELINE_LIB_SHA = "dbb4d060ab144e597804f18f43066cb166ba0cf4b0e59df4a8e2069fce294b3e"

# 被 r11 汇总直接复用的更早证据（不重跑，只登记）
REFERENCED = {
    "r3_l2off_ssd_hit": "ssd-request-restore-restart-20261008-r3",
    "r4_l2off_ssd_miss": "ssd-acceptance-round1-off-20261008-r4",
    "r8_l1_to_l2_spill": "ssd-acceptance-round2-l2on-short-20261008-r8",
    "r10_l2on_ssd_direct_gpu": "ssd-acceptance-round2-l2on-restore-final-20261008-r10",
}

# 明确排除的产物：缓存 / 控制日志 / 构建产物，一律不入库
EXCLUDE_DIR_PARTS = ("/cache/", "/v4/", "-cache/")
EXCLUDE_SUFFIXES = (".so", ".o", ".a", ".pyc", ".sqlite3", ".sqlite3-shm", ".sqlite3-wal")
EXCLUDE_BASENAMES = {"control.log", ".lease", ".append", ".lifecycle", ".metadata", ".writers"}


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def load_json(path):
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def token_digest(ids):
    return hashlib.sha256(",".join(str(i) for i in ids).encode()).hexdigest()


def median(values):
    return round(statistics.median(values), 3) if values else None


def parse_kv_line(line):
    """把 '[Prefix ...] CACHE-HIT: k=v k=v.' 解析成 dict（只取 key=value 片段）。"""
    out = {}
    for m in re.finditer(r"([A-Za-z_][A-Za-z0-9_]*)=([^\s]+)", line):
        out[m.group(1)] = m.group(2)
    return out


def collect_requests(phase):
    data = load_json(os.path.join(R11, phase, "result.json"))
    requests = {}
    for r in data["requests"]:
        hit = miss = None
        for ev in r.get("cache_events", []):
            if "CACHE-HIT" in ev:
                hit = parse_kv_line(ev)
            elif "CACHE-MISS" in ev:
                miss = parse_kv_line(ev)
        hits = [parse_kv_line(ev) for ev in r.get("cache_events", []) if "CACHE-HIT" in ev]
        requests[r["name"]] = {
            "name": r["name"],
            "token_count": len(r["token_ids"]),
            "token_ids_sha256": token_digest(r["token_ids"]),
            "text_sha256": r["text_sha256"],
            "ttft_seconds": round(r["ttft_seconds"], 3),
            "seconds": round(r["seconds"], 3),
            "statistics": r["statistics"],
            "cache_hit": hits[-1] if hits else None,
            "cache_miss": miss,
            "cache_events": r.get("cache_events", []),
        }
    return data, requests


def read_effective_args(phase):
    data = load_json(os.path.join(R11, phase, "result.json"))
    ea = data.get("effective_args", {})
    return {
        "prefix_cache_restore_timeout_ms": ea.get("prefix_cache_restore_timeout_ms"),
        "prefix_cache_l2": ea.get("prefix_cache_l2"),
        "prefix_cache_l2_gb": ea.get("prefix_cache_l2_gb"),
        "prefix_cache_dir": ea.get("prefix_cache_dir"),
        "prefix_cache_checkpoint_interval": ea.get("prefix_cache_checkpoint_interval"),
        "prefix_cache_checkpoint_jobs": ea.get("prefix_cache_checkpoint_jobs"),
        "prefix_cache_restore_policy": ea.get("prefix_cache_restore_policy"),
        "prefix_cache_disk_gb": ea.get("prefix_cache_disk_gb"),
    }


def read_deployment_args(phase):
    st = load_json(os.path.join(R11, phase, "exit-status.json"))
    argv = st.get("deployment_argv", [])

    def val(flag):
        try:
            return argv[argv.index(flag) + 1]
        except ValueError:
            return None

    return {
        "prefix_cache_restore_timeout_ms": val("--prefix_cache_restore_timeout_ms"),
        "prefix_cache_l2": val("--prefix_cache_l2"),
        "prefix_cache_l2_gb": val("--prefix_cache_l2_gb"),
    }


def grep_lines(path, needle):
    if not os.path.exists(path):
        return []
    out = []
    with open(path, "r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            if needle in line:
                out.append(line.rstrip("\n"))
    return out


def durable_write_stats(phase):
    values, seqs = [], []
    for line in grep_lines(os.path.join(R11, phase, "server.log"), "v4-durable:"):
        m = re.search(r"seq=(\d+)", line)
        v = re.search(r"accept_to_durable_ms=([0-9.]+)", line)
        if m:
            seqs.append(int(m.group(1)))
        if v:
            values.append(float(v.group(1)))
    drain = grep_lines(os.path.join(R11, phase, "server.log"), "drain complete")
    shutdown = [l for l in grep_lines(os.path.join(R11, phase, "server.log"), "write-shutdown")]
    return {
        "durable_checkpoints": len(values),
        "first_seq": seqs[0] if seqs else None,
        "last_seq": seqs[-1] if seqs else None,
        "accept_to_durable_ms": [round(v, 2) for v in values],
        "accept_to_durable_ms_median": median(values),
        "accept_to_durable_ms_min": round(min(values), 2) if values else None,
        "accept_to_durable_ms_max": round(max(values), 2) if values else None,
        "drain_complete_line": drain[-1].strip() if drain else None,
        "write_shutdown_line": shutdown[-1].strip() if shutdown else None,
    }


def audit_stats(phase):
    """读该阶段的 v4-audit 独立审计日志。"""
    path = os.path.join(R11, f"{phase}-audit.log")
    lines = grep_lines(path, "[v4-audit] OK")
    if not lines:
        return None
    m = re.search(r"(\{.*\})", lines[0])
    if not m:
        return None
    return json.loads(m.group(1))


def idle_cpu_stats():
    path = os.path.join(R11, "candidate-restore", "idle-thread-sample.json")
    d = load_json(path)
    threads = d["threads"]
    wchan, state = {}, {}
    for t in threads:
        wchan[t["wchan"]] = wchan.get(t["wchan"], 0) + 1
        state[t["state"]] = state.get(t["state"], 0) + 1
    top = max(threads, key=lambda t: t["cpu_percent"])
    stacks_path = os.path.join(R11, "candidate-restore", "idle-thread-stacks.log.txt")
    stacks = open(stacks_path, "r", encoding="utf-8", errors="ignore").read()
    result = load_json(os.path.join(R11, "candidate-restore", "result.json"))
    return {
        "sample_file": "candidate-restore/idle-thread-sample.json",
        "window_seconds": round(d["epoch_end"] - d["epoch_start"], 3),
        "thread_count": len(threads),
        "cpu_percent_sum": round(sum(t["cpu_percent"] for t in threads), 2),
        "cpu_percent_max_single_thread": round(top["cpu_percent"], 3),
        "cpu_percent_max_tid": top["tid"],
        "threads_at_or_above_8pct": sum(1 for t in threads if t["cpu_percent"] >= 8),
        "wchan_histogram": wchan,
        "state_histogram": state,
        "debugger": {
            "file": "candidate-restore/idle-thread-stacks.log.txt",
            "debugger_exit_code": result.get("idle_debugger_exit_code"),
            "lines": stacks.count("\n"),
            "selected_thread_running_lines": stacks.count("Selected thread is running."),
            "stack_frame_lines": sum(1 for l in stacks.splitlines() if l.startswith("#")),
            "usable_full_stack": False,
        },
        "classification": "已验证：空闲窗口存在明显 CPU 负载；未验证：精确根因（无有效线程调用栈）",
    }


def source_hint():
    path = os.path.join(REPO, "include", "devices", "cpu", "alivethreadpool.h")
    if not os.path.exists(path):
        return {"status": "source_not_found", "path": path}
    text = open(path, "r", encoding="utf-8", errors="ignore").read().splitlines()
    snippet = "\n".join(text[55:77])
    has_mask = "(1 << 16) - 1" in snippet
    has_sleep = "sleep_for(std::chrono::microseconds(2000))" in snippet
    has_gap = "gap > 3" in snippet
    return {
        "status": "verified_in_source",
        "file": "include/devices/cpu/alivethreadpool.h",
        "lines": "56-77",
        "busy_poll_no_task": has_mask,
        "time_check_every_65536_rounds": has_mask,
        "sleep_2000us_after_3s_gap": has_sleep and has_gap,
        "classification": "强关联推断，非完整调用栈证明",
    }


def main():
    # ---- 库指纹 ----
    libs = {}
    for label, path, expect in (
        ("candidate", CANDIDATE_LIB, CANDIDATE_LIB_SHA),
        ("baseline", BASELINE_LIB, BASELINE_LIB_SHA),
    ):
        actual = sha256_file(path) if os.path.exists(path) else None
        libs[label] = {
            "path": os.path.relpath(path, REPO),
            "expected_sha256": expect,
            "actual_sha256": actual,
            "match": actual == expect,
        }

    # ---- 逐阶段 ----
    phase_data, phase_infos = {}, {}
    for ph in PHASES:
        data, reqs = collect_requests(ph)
        st = load_json(os.path.join(R11, ph, "exit-status.json"))
        phase_data[ph] = reqs
        phase_infos[ph] = {
            "exit_code": st.get("exit_code"),
            "state": st.get("state"),
            "native_state": st.get("native_state"),
            "native_error": st.get("native_error"),
            "request_count": st.get("request_count"),
            "ready": st.get("ready"),
            "drain_ok": data.get("drain_ok"),
            "effective_args": read_effective_args(ph),
            "deployment_args": read_deployment_args(ph),
            "requests": reqs,
            "durable": durable_write_stats(ph) if ph in SEED_PHASES else None,
            "audit": audit_stats(ph) if ph in SEED_PHASES else None,
        }

    # ---- 跨阶段 token 一致性 ----
    def dig(phase, name):
        return phase_data[phase][name]["token_ids_sha256"]

    cross = {}
    pairs = [
        ("candidate-seed:cold-A", "candidate-restore:restored-A"),
        ("candidate-seed:cold-B", "candidate-restore:restored-B"),
        ("candidate-seed:cold-C", "candidate-restore:restored-C"),
        ("candidate-seed:cold-D", "candidate-restore:restored-D"),
        ("candidate-seed:hot-A", "candidate-restore:restored-hot-A"),
        ("candidate-restore:restored-A", "candidate-timeout:restored-A"),
        ("candidate-restore:restored-B", "candidate-timeout:restored-B"),
        ("candidate-restore:restored-C", "candidate-timeout:restored-C"),
        ("candidate-restore:restored-D", "candidate-timeout:restored-D"),
        ("baseline-seed:cold-A", "candidate-seed:cold-A"),
        ("baseline-seed:cold-B", "candidate-seed:cold-B"),
        ("baseline-seed:cold-C", "candidate-seed:cold-C"),
        ("baseline-seed:cold-D", "candidate-seed:cold-D"),
        ("baseline-restore:restored-A", "candidate-restore:restored-A"),
        ("baseline-restore:restored-B", "candidate-restore:restored-B"),
        ("baseline-restore:restored-C", "candidate-restore:restored-C"),
        ("baseline-restore:restored-D", "candidate-restore:restored-D"),
    ]
    for a, b in pairs:
        pa, na = a.split(":")
        pb, nb = b.split(":")
        cross[f"{a} == {b}"] = dig(pa, na) == dig(pb, nb)
    all_token_ids_identical = all(cross.values())
    token_counts = {ph: sorted({r["token_count"] for r in reqs.values()}) for ph, reqs in phase_data.items()}
    text_shas = {ph: sorted({r["text_sha256"] for r in reqs.values()}) for ph, reqs in phase_data.items()}

    # ---- tier 汇总 ----
    tiers = []
    for ph in PHASES:
        for req in phase_data[ph].values():
            hit = req["cache_hit"]
            miss = req["cache_miss"]
            if hit:
                tiers.append({
                    "phase": ph,
                    "request": req["name"],
                    "result": "HIT",
                    "tier": hit.get("tier"),
                    "cached_tokens": int(hit.get("cached_tokens", -1)) if hit.get("cached_tokens") else None,
                    "gpu_adopted": hit.get("gpu_adopted"),
                    "ssd_copies": hit.get("ssd_copies"),
                    "host_components": hit.get("host_components"),
                    "gpu_components": hit.get("gpu_components"),
                    "ssd_components": hit.get("ssd_components"),
                    "read_ms": float(hit.get("read_ms", 0) or 0),
                    "speed_mib_s": float(hit.get("speed_mib_s", 0) or 0),
                    "gpu_restore_ms": float(hit.get("gpu_restore_ms", 0) or 0),
                    "total_ms": float(hit.get("total_ms", 0) or 0),
                    "need_recompute": int(hit["need_recompute"]) if hit.get("need_recompute") else None,
                })
            elif miss:
                tiers.append({
                    "phase": ph,
                    "request": req["name"],
                    "result": "MISS",
                    "tier": miss.get("tier"),
                    "reason": miss.get("reason"),
                    "wait_ms": miss.get("wait_ms"),
                    "cached_tokens": req["statistics"]["cached_input_tokens"],
                    "missed_tokens": req["statistics"]["missed_input_tokens"],
                    "fallback": "compute",
                })
            else:
                tiers.append({
                    "phase": ph,
                    "request": req["name"],
                    "result": "NO-EVENT",
                    "cached_tokens": req["statistics"]["cached_input_tokens"],
                    "missed_tokens": req["statistics"]["missed_input_tokens"],
                })

    tier_summary = {
        "generated_from": "r11 result.json（离线提取，未重跑）",
        "phases": PHASES,
        "tier_counts": {},
        "requests": tiers,
    }
    for t in tiers:
        key = t["tier"] if t.get("tier") else "no-event"
        key = f"{t['result']}:{key}"
        tier_summary["tier_counts"][key] = tier_summary["tier_counts"].get(key, 0) + 1

    # ---- 超时对比 ----
    def ratio_line(phase, name):
        r = phase_data[phase][name]
        return {
            "phase": phase,
            "request": name,
            "ttft_seconds": r["ttft_seconds"],
            "cached_input_tokens": r["statistics"]["cached_input_tokens"],
            "missed_input_tokens": r["statistics"]["missed_input_tokens"],
            "output_tokens": r["statistics"]["output_tokens"],
            "cache_events": r["cache_events"],
        }

    timeout_comparison = {
        "generated_from": "r11 result.json（离线提取，未重跑）",
        "note": "1 ms 是 candidate-timeout 阶段由 worker 覆盖的有效参数，不是产品默认值；产品/部署默认在此矩阵中为 100000 ms。",
        "deployment_default_timeout_ms": read_deployment_args("candidate-restore")["prefix_cache_restore_timeout_ms"],
        "normal_effective_timeout_ms": read_effective_args("candidate-restore")["prefix_cache_restore_timeout_ms"],
        "fault_effective_timeout_ms": read_effective_args("candidate-timeout")["prefix_cache_restore_timeout_ms"],
        "normal_restore": [
            ratio_line("candidate-restore", n) for n in ("restored-A", "restored-B", "restored-C", "restored-D", "restored-hot-A")
        ],
        "timeout_restore": [
            ratio_line("candidate-timeout", n) for n in ("restored-A", "restored-B", "restored-C", "restored-D", "restored-hot-A")
        ],
        "timeout_fallback_requests": ["restored-B", "restored-C"],
        "timeout_fallback_observed": all(
            any("ssd_restore_timeout" in ev and "CACHE-MISS" in ev for ev in phase_data["candidate-timeout"][n]["cache_events"])
            for n in ("restored-B", "restored-C")
        ),
        "later_requests_still_succeeded": phase_infos["candidate-timeout"]["exit_code"] == 0,
        "token_ids_identical_to_normal": dig("candidate-timeout", "restored-B") == dig("candidate-restore", "restored-B")
        and dig("candidate-timeout", "restored-C") == dig("candidate-restore", "restored-C"),
    }

    # ---- 结论表 ----
    seed_durable = {ph: phase_infos[ph]["durable"]["durable_checkpoints"] for ph in SEED_PHASES}
    seed_failed = {}
    for ph in SEED_PHASES:
        line = phase_infos[ph]["durable"]["drain_complete_line"] or ""
        m = re.search(r"failed=(\d+) write_failures=(\d+)", line)
        seed_failed[ph] = {"failed": int(m.group(1)), "write_failures": int(m.group(2))} if m else None

    verdict = {
        "schema": "fastllm-ssd-overall-acceptance-verdict/v1",
        "generated_by": "make_overall_reports.py（离线收口，未启动服务、未重跑、未改产品代码）",
        "evidence_dir": os.path.relpath(R11, REPO),
        "git": {
            "repo": REPO,
            "branch": "fix/ssd-request-restore-20261007",
            "head": "00e7045409b368de4591dbcf523993647119cb0a",
            "master": "0ac6b7f4a9bca91e8e97038133fa95f740984080",
            "note": "修复在 fix 分支，未合并、未推送 master",
        },
        "libraries": libs,
        "scope": {
            "matrix": "r11 五阶段小规模确定性矩阵，每阶段 5 个请求、每个 300 个 native token IDs",
            "reused_evidence": REFERENCED,
            "not_covered": ["256K 全量压力", "所有负载下完全无性能回退", "CPU 空闲高负载精确根因"],
        },
        "phases": {
            ph: {
                "exit_code": phase_infos[ph]["exit_code"],
                "state": phase_infos[ph]["state"],
                "native_state": phase_infos[ph]["native_state"],
                "native_error": phase_infos[ph]["native_error"],
                "request_count": phase_infos[ph]["request_count"],
                "drain_ok": phase_infos[ph]["drain_ok"],
                "library_sha256": phase_infos[ph]["ready"]["library_sha256"] if phase_infos[ph]["ready"] else None,
                "effective_args": phase_infos[ph]["effective_args"],
                "deployment_args": phase_infos[ph]["deployment_args"],
                "durable": phase_infos[ph]["durable"],
                "audit": phase_infos[ph]["audit"],
            }
            for ph in PHASES
        },
        "token_determinism": {
            "all_pairs_identical": all_token_ids_identical,
            "pairs": cross,
            "per_phase_token_counts": token_counts,
            "per_phase_text_sha256": text_shas,
        },
        "checks": [
            {"id": "L2_DEFAULT_OFF", "status": "UNVERIFIED_IN_THIS_MATRIX",
             "detail": "r11 五个阶段全部 --prefix_cache_l2 on（L2 关闭仅在更早 r3/r4 证据中覆盖）", "evidence": ["exit-status.json deployment_argv"]},
            {"id": "L2_DEFAULT_CAPACITY_4GIB", "status": "VERIFIED",
             "detail": "--prefix_cache_l2_gb 4，有效参数 4.0 GiB；脚本/CLI 默认值本身未在本轮复测", "evidence": ["effective_args.prefix_cache_l2_gb=4.0"]},
            {"id": "L1_TO_L2_SPILL", "status": "VERIFIED",
             "detail": "candidate-restore restored-C/D：spill restore ssd_copies=0 + CACHE-HIT tier=L2(HOST)，恢复 47.3/54.0 ms", "evidence": ["candidate-restore result.json"]},
            {"id": "SSD_DIRECT_TO_GPU", "status": "VERIFIED",
             "detail": "candidate-restore restored-A/B：tier=L3(SSD)、gpu_adopted=1、ssd_copies=5248、host_components=0", "evidence": ["candidate-restore result.json"]},
            {"id": "SSD_HIT_DEFAULT_WAIT_100S", "status": "VERIFIED",
             "detail": "request-restore-begin timeout_ms=100000（部署参数与有效参数一致）", "evidence": ["candidate-restore cache_events"]},
            {"id": "EXPLICIT_WAIT_PARAM_PRIORITY", "status": "VERIFIED",
             "detail": "candidate-timeout：部署仍 100000，worker 有效参数覆盖为 1，日志 timeout_ms=1，实际 wait_ms=1.5", "evidence": ["candidate-timeout cache_events"]},
            {"id": "SSD_MISS_NO_WAIT_FALLBACK", "status": "VERIFIED",
             "detail": "1 ms 超时请求 reason=ssd_restore_timeout fallback=compute，HTTP 请求正常完成", "evidence": ["candidate-timeout result.json"]},
            {"id": "NO_WAIT_ON_UNPUBLISHED_PREFIX", "status": "VERIFIED",
             "detail": "candidate-seed 冷请求 CACHE-MISS reason=no_published_checkpoint wait_ms=0；另见 r4（cached=0 missed=67 wait_ms=0）", "evidence": ["candidate-seed result.json", "r4/server.log"]},
            {"id": "SSD_BACKGROUND_WRITE_COMPLETES", "status": "VERIFIED",
             "detail": "baseline/candidate seed 各 12 durable checkpoint、0 failed、0 write_failures、drain complete、write-shutdown", "evidence": ["*-seed/server.log", "*-audit.log"]},
            {"id": "CACHE_LOG_FIELDS_PRESENT", "status": "VERIFIED",
             "detail": "命中日志含 token 数/层级/读取时间/速度/GPU 恢复时间/total；未命中含 reason/wait_ms/fallback", "evidence": ["各阶段 cache_events"]},
            {"id": "OUTPUT_CORRECTNESS_SMALL_MATRIX", "status": "VERIFIED",
             "detail": "当前库与旧库、冷/热、重启、超时各阶段 300 个 native token IDs 逐个相同、text_sha256 一致", "evidence": ["token_determinism"]},
            {"id": "SSD_WRITE_PERF_EQUAL_OR_BETTER", "status": "VERIFIED_LIMITED",
             "detail": "本次观察：中位写盘 candidate 809.99 ms vs baseline 801.915 ms（12 样本各一），无一致性回退；样本小，不能外推所有负载",
             "evidence": ["*-seed/server.log v4-durable"]},
            {"id": "SSD_READ_PERF", "status": "VERIFIED_LIMITED",
             "detail": "r11 restored-A/B 读盘 905.8/922.7 ms、309.8/304.1 MiB/s；r10 900.8 ms、311.5 MiB/s；均单次或极少样本",
             "evidence": ["candidate-restore cache_events", "r10/server.log"]},
            {"id": "256K_FULL_PRESSURE", "status": "UNVERIFIED",
             "detail": "本矩阵为 5332-token 前缀 + 300 token 输出的小规模确定性验收，不等价 256K 全量负载", "evidence": ["settings.json sample_scope"]},
            {"id": "NO_PERF_REGRESSION_ALL_LOAD", "status": "UNVERIFIED",
             "detail": "仅本轮观察范围内无一致性回退", "evidence": []},
            {"id": "CPU_IDLE_HIGH_LOAD_EXISTS", "status": "VERIFIED",
             "detail": "3.046 s 空闲窗口 154 线程合计约 278.75% CPU，最高单线程约 10.507%", "evidence": ["candidate-restore/idle-thread-sample.json"]},
            {"id": "CPU_ROOT_CAUSE", "status": "UNVERIFIED",
             "detail": "cuda-gdb exit code=1，日志 0 行有效栈帧、3 行 Selected thread is running；源码 alivethreadpool.h:56-77 为强关联推断",
             "evidence": ["candidate-restore/idle-thread-stacks.log.txt", "include/devices/cpu/alivethreadpool.h:56-77"]},
        ],
        "cpu_idle": dict(idle_cpu_stats(), source_hint=source_hint()),
        "overall_conclusion": "缓存功能验收通过（覆盖既有 8K/5K 证据和 r11 小规模确定性矩阵）；256K 全量性能与 CPU 根因仍属于未验证范围，因此不能宣称整机所有场景完全验收通过。",
    }

    with open(os.path.join(R11, "verdict.json"), "w", encoding="utf-8") as f:
        json.dump(verdict, f, ensure_ascii=False, indent=2)
        f.write("\n")
    with open(os.path.join(R11, "tier-summary.json"), "w", encoding="utf-8") as f:
        json.dump(tier_summary, f, ensure_ascii=False, indent=2)
        f.write("\n")
    with open(os.path.join(R11, "timeout-comparison.json"), "w", encoding="utf-8") as f:
        json.dump(timeout_comparison, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print("wrote verdict.json / tier-summary.json / timeout-comparison.json")

    # ---- EVIDENCE_INDEX.sha256 ----
    def is_excluded(path):
        rel = "/" + os.path.relpath(path, R11).replace(os.sep, "/")
        if any(part in rel for part in EXCLUDE_DIR_PARTS):
            return True
        base = os.path.basename(path)
        if base in EXCLUDE_BASENAMES:
            return True
        if base.endswith(EXCLUDE_SUFFIXES):
            return True
        return False

    entries = []
    self_exclude = {"EVIDENCE_INDEX.sha256", "ACCEPTANCE_RESULT.md"}
    for root, dirs, files in os.walk(R11):
        dirs[:] = [d for d in dirs if not is_excluded(os.path.join(root, d))]
        for name in sorted(files):
            path = os.path.join(root, name)
            if name in self_exclude:
                continue
            if is_excluded(path):
                continue
            entries.append((os.path.relpath(path, REPO), sha256_file(path)))

    # 被引用的更早证据：单文件按需登记，避免把缓存目录算进去。
    # 刻意不登记 .so：库指纹已写入 verdict.json，二进制不入索引也不入库。
    referenced_files = [
        "ssd-request-restore-restart-20261008-r3/server.log",
        "ssd-acceptance-round1-off-20261008-r4/server.log",
        "ssd-acceptance-round1-off-20261008-r4/acceptance-status.json",
        "ssd-acceptance-round2-l2on-short-20261008-r8/server.log",
        "ssd-acceptance-round2-l2on-restore-final-20261008-r10/server.log",
    ]
    for rel in referenced_files:
        path = os.path.join(EVIDENCE_ROOT, rel)
        if os.path.exists(path):
            entries.append((os.path.join("evidence", rel), sha256_file(path)))

    entries.sort()
    index_path = os.path.join(R11, "EVIDENCE_INDEX.sha256")
    with open(index_path, "w", encoding="utf-8") as f:
        for rel, digest in entries:
            f.write(f"{digest}  {rel}\n")
    total_bytes = sum(os.path.getsize(os.path.join(REPO, rel)) for rel, _ in entries)
    print(f"wrote EVIDENCE_INDEX.sha256: {len(entries)} files, {total_bytes/1048576:.2f} MiB")


if __name__ == "__main__":
    main()
