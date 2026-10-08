#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""r12 验收 runner（#5/#6/#7）。

用法：python3 run_r12.py <phase-name> [...]
每个阶段：写 phase.json -> 起 native_worker-r12.py -> 起 monitor_resources.py ->
等 ready -> 等结束 -> 停机 -> 写 exit-status.json。不做任何汇总判定。

安全约束：
  - 起服务前用 comm 精确匹配确认无 ftllm 残留、8080 无监听；不满足则拒绝启动；
  - 阶段结束用自己记录的 PID 停机（本 worker 由 --tokens/-1 自然结束）；
  - 只写本目录，不碰产品代码、模型目录与 r11 证据。
"""
from pathlib import Path
import datetime
import json
import os
import shlex
import subprocess
import sys
import time

R12 = Path(__file__).resolve().parent
REPO = R12.parents[1]
PY = "/home/sy/miniconda3/envs/fastllm5/bin/python"
MON_PY = "/home/sy/miniconda3/envs/fastllm6/bin/python"
TOOL_PATH = str(REPO / "build-master-7541-sm75-unit-20261007" / "tools")
CANDIDATE = REPO / "build-master-7541-sm75-unit-20261007" / "tools" / "ftllm" / "libfastllm_tools.so"
CANDIDATE_SHA = "33fd626e26e1354630f7729ff69793bbf1b9a4e0ec03308c146a59010cb84467"
BASELINE = REPO / "evidence" / "ssd-request-restore-build-4d054984-20261008-r1" / "baseline" / "libfastllm_tools.so"
BASELINE_SHA = "dbb4d060ab144e597804f18f43066cb166ba0cf4b0e59df4a8e2069fce294b3e"


def library_choice():
    """默认用当前候选库；ACCEPT_LIB_KIND=baseline 时用旧基线库做同条件对照。"""
    kind = os.environ.get("ACCEPT_LIB_KIND", "candidate")
    if kind == "baseline":
        return str(BASELINE), BASELINE_SHA, "baseline"
    return str(CANDIDATE), CANDIDATE_SHA, "candidate"
SHORT_CACHE = R12 / "cache-short"
LONG_CACHE = R12 / "cache-long"
CLOSE_TOLERANCE_S = 20.0


def base_argv(cache: Path, restore_timeout_ms: int, prefix_cache: bool = True) -> list:
    return [
        "/mnt/nvme/Qwen/Qwen3.8-27B-FP8",
        "--tp", "0,1,2,3",
        "--gpu_mem_ratio", "0.96",
        "--kv_cache_dtype", "fp8_e4m3",
        "--max_context_length", "262144",
        "--prefix_cache", "true" if prefix_cache else "false",
        "--prefix_cache_dir", str(cache),
        "--prefix_cache_storage_version", "4",
        "--prefix_cache_disk_gb", "256",
        "--prefix_cache_restore_policy", "auto",
        "--prefix_cache_restore_timeout_ms", str(restore_timeout_ms),
        "--prefix_cache_l2", "on",
        "--prefix_cache_l2_gb", "4",
        "--prefix_cache_checkpoint_interval", "1024",
        "--prefix_cache_checkpoint_jobs", "2",
        "--speculative_algorithm", "dflash",
        "--speculative_draft_model_path", "/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2",
        "--image_embedding_cache", "2g",
        "--max_batch", "8",
        "--model_name", "Qwen3.8-27B-FP8",
        "--low_gpu_mem",
        "--host", "0.0.0.0",
        "--port", "8080",
        "--startup-progress", "ndjson",
    ]


def req(name, body):
    return {"name": name, "body": body}


PHASES = {
    # #8 之后的 #5/#6 第一段：用全新缓存目录建立 6 个互不相同的前缀 + 1 个短控制前缀
    "short-seed": {
        "cache": SHORT_CACHE,
        "timeout_ms": 100000,
        "max_output_tokens": 32,
        "request_timeout_s": 240,
        "phase_timeout_s": 1800,
        "idle_sample": False,
        "requests": [
            req("control-C1", "short/control-C1.json"),
            req("cold-A", "short/short-A.json"),
            req("cold-B", "short/short-B.json"),
            req("cold-C", "short/short-C.json"),
            req("cold-D", "short/short-D.json"),
            req("cold-E", "short/short-E.json"),
            req("cold-F", "short/short-F.json"),
        ],
    },
    # #5 + #6：重启后 A/B 应为 L3(SSD) 直达 GPU，C/D/E/F 应落到 L2(HOST)；hot-A 命中 L1
    "short-restore": {
        "cache": SHORT_CACHE,
        "timeout_ms": 100000,
        "max_output_tokens": 32,
        "request_timeout_s": 240,
        "phase_timeout_s": 1800,
        "idle_sample": True,
        "requests": [
            req("restored-A", "short/short-A.json"),
            req("restored-B", "short/short-B.json"),
            req("restored-C", "short/short-C.json"),
            req("restored-D", "short/short-D.json"),
            req("restored-E", "short/short-E.json"),
            req("restored-F", "short/short-F.json"),
            req("restored-hot-A", "short/short-A.json"),
        ],
    },
    # #5 的决定性一段：复用已发布检查点的缓存目录（L2 on），换一个"SSD 里没有"的新前缀 +
    # 1 ms 覆盖，必须出现 tier=L3(SSD) 的未命中，且立即回退（wait_ms=0）
    "short-timeout": {
        "cache": SHORT_CACHE,
        "timeout_ms": 1,
        "max_output_tokens": 32,
        "request_timeout_s": 240,
        "phase_timeout_s": 1800,
        "idle_sample": False,
        "requests": [
            req("timeout-cold-G", "short/short-G.json"),
            req("timeout-cold-A", "short/short-A.json"),
            req("timeout-hot-A", "short/short-A.json"),
        ],
    },
    # #7：256K 压力第一段（写入）
    "long-seed": {
        "cache": LONG_CACHE,
        "timeout_ms": 100000,
        "max_output_tokens": 32,
        "request_timeout_s": 1800,
        "phase_timeout_s": 7200,
        "idle_sample": False,
        "requests": [
            req("long-cold-L1", "long/long-L1.json"),
            req("short-control-A", "short/short-A.json"),
        ],
    },
    # #6 对照：同一长前缀负载、完全关闭 prefix_cache，量化"缓存功能本身"对延迟的代价
    "long-nocache": {
        "prefix_cache": False,
        "cache": R12 / "cache-unused",
        "timeout_ms": 100000,
        "max_output_tokens": 32,
        "request_timeout_s": 1800,
        "phase_timeout_s": 7200,
        "idle_sample": False,
        "requests": [req("nocache-cold-L1", "long/long-L1.json")],
    },
    # #7：256K 压力第二段（重启 + 恢复）
    "long-restore": {
        "cache": LONG_CACHE,
        "timeout_ms": 100000,
        "max_output_tokens": 32,
        "request_timeout_s": 1800,
        "phase_timeout_s": 7200,
        "idle_sample": False,
        "requests": [
            req("long-restored-L1", "long/long-L1.json"),
            req("long-restored-hot-L1", "long/long-L1.json"),
        ],
    },
}


def cache_for(cfg, lib_kind):
    """基线对照必须用独立缓存目录，否则会命中候选写的对象（reused）而测不到真实写入。"""
    cache = Path(cfg["cache"])
    if lib_kind == "baseline":
        return cache.with_name(cache.name + "-baseline")
    return cache


def preflight(phase):
    procs = subprocess.run(["ps", "-eo", "comm"], capture_output=True, text=True).stdout.split()
    if "ftllm" in procs:
        raise SystemExit("REFUSED: ftllm 进程仍在运行，先确认无残留：" + str(procs.count("ftllm")))
    ss = subprocess.run(["ss", "-ltn"], capture_output=True, text=True).stdout
    if ":8080" in ss:
        raise SystemExit("REFUSED: 8080 已被监听，拒绝重复启动（避免污染他人服务）")


def run_phase(name):
    cfg = PHASES[name]
    lib_path, lib_sha, lib_kind = library_choice()
    rd = R12 / (name if lib_kind == "candidate" else f"{name}-{lib_kind}")
    rd.mkdir(exist_ok=True)
    for sub in ("tmp", "cuda-cache", "triton-cache", "xdg-cache"):
        (rd / sub).mkdir(exist_ok=True)
    cfg["phase"] = name
    cfg["cache"] = cache_for(cfg, lib_kind)
    cfg["model_argv"] = base_argv(cfg["cache"], cfg["timeout_ms"], cfg.get("prefix_cache", True))
    serializable = dict(cfg, cache=str(cfg["cache"]))
    (rd / "phase.json").write_text(json.dumps(serializable, ensure_ascii=False, indent=2) + "\n")

    env = os.environ.copy()
    for k in list(env):
        if k.startswith("FASTLLM_PREFIX_CACHE_") or k.startswith("SSD_"):
            env.pop(k, None)
    env.update(
        CUDA_VISIBLE_DEVICES="0,1,2,3,4",
        CUDA_DEVICE_ORDER="PCI_BUS_ID",
        PYTHONNOUSERSITE="1",
        PYTHONUNBUFFERED="1",
        PYTHONDONTWRITEBYTECODE="1",
        PYTHONPATH=TOOL_PATH,
        LD_LIBRARY_PATH="/usr/local/cuda-13.4/lib64",
        FASTLLM_ACTIVATE_NUMA="ON",
        FASTLLM_NUMA_THREADS="27",
        FASTLLM_DFLASH_DRAFT_DEVICE="4",
        FASTLLM_CUDA_DFLASH_TP_BACKBONE="force",
        FASTLLM_MULTIMODAL_PREFIX_CACHE="1",
        FASTLLM_CUDA_SERVING_WARMUP="1",
        FASTLLM_PREFIX_CACHE_SPILL_STATS="1",
        HF_HUB_OFFLINE="1",
        TRANSFORMERS_OFFLINE="1",
        TMPDIR=str(rd / "tmp"),
        CUDA_CACHE_PATH=str(rd / "cuda-cache"),
        TRITON_CACHE_DIR=str(rd / "triton-cache"),
        XDG_CACHE_HOME=str(rd / "xdg-cache"),
        ACCEPT_NATIVE_LIBRARY=lib_path,
        ACCEPT_EXPECTED_SHA=lib_sha,
        ACCEPT_CACHE=str(cfg["cache"]),
    )
    cmd = [PY, "-B", str(R12 / "native_worker-r12.py"), str(rd), name]
    with (rd / "server.log").open("ab") as out:
        out.write(b"\n=== r12 phase start %s ===\n" % name.encode())
        proc = subprocess.Popen(
            cmd, cwd=str(REPO), env=env, stdout=out, stderr=subprocess.STDOUT,
            stdin=subprocess.DEVNULL, start_new_session=True,
        )
    (rd / "worker.pid").write_text(str(proc.pid) + "\n")
    mc = [
        MON_PY, "-B", str(R12 / "monitor_resources.py"),
        "--run-dir", str(rd), "--pid-file", str(rd / "worker.pid"),
        "--device", "nvme0n1", "--gpus", "0,1,2,3,4",
        "--interval", "1", "--max-seconds", str(cfg["phase_timeout_s"]),
    ]
    with (rd / "monitor.stdout.log").open("ab") as out:
        mon = subprocess.Popen(
            mc, cwd=str(REPO), env=env, stdout=out, stderr=subprocess.STDOUT,
            stdin=subprocess.DEVNULL, start_new_session=True,
        )
    (rd / "monitor.pid").write_text(str(mon.pid) + "\n")
    row = {
        "phase": name,
        "state": "STARTING",
        "worker_pid": proc.pid,
        "monitor_pid": mon.pid,
        "command": cmd,
        "monitor_command": mc,
        "deployment_argv": cfg["model_argv"],
        "library": lib_path,
        "library_sha256": lib_sha,
        "cache_dir": str(cfg["cache"]),
        "started_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
        "ready_seen": False,
    }
    (rd / "launch.json").write_text(json.dumps(row, ensure_ascii=False, indent=2))
    (rd / "command.txt").write_text(shlex.join(cmd) + "\n" + shlex.join(mc) + "\n")
    print(f"阶段启动 {name} PID={proc.pid} 监控={mon.pid}", flush=True)

    deadline = time.monotonic() + cfg["phase_timeout_s"]
    last_print = 0.0
    while proc.poll() is None and time.monotonic() < deadline:
        if not row["ready_seen"] and (rd / "ready.json").exists():
            row["ready_seen"] = True
            row["state"] = "REQUEST_TESTS"
            row["ready"] = json.loads((rd / "ready.json").read_text())
            (rd / "exit-status.json").write_text(json.dumps(row, ensure_ascii=False, indent=2))
            print(f"阶段就绪 {name} KV={row['ready']['kv_tokens']}", flush=True)
        if mon.poll() is not None:
            proc.terminate()
            row["monitor_early_exit"] = mon.returncode
            break
        now = time.monotonic()
        if now - last_print > 120:
            last_print = now
            n = 0
            if (rd / "result.json").exists():
                n = len(json.loads((rd / "result.json").read_text()).get("requests", []))
            print(f"  运行中 {name} 已完成请求={n} 用时={int(now - (deadline - cfg['phase_timeout_s']))}s", flush=True)
        time.sleep(0.5)
    if proc.poll() is None:
        proc.terminate()
        try:
            proc.wait(timeout=60)
        except subprocess.TimeoutExpired:
            row["shutdown_unfinished"] = True
    row["exit_code"] = proc.poll()
    if mon.poll() is None:
        mon.terminate()
    try:
        mon.wait(timeout=15)
    except subprocess.TimeoutExpired:
        row["monitor_shutdown_unfinished"] = True
    row["finished_at"] = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
    row["state"] = "FINISHED" if proc.poll() == 0 else "FAILED"
    if (rd / "result.json").exists():
        x = json.loads((rd / "result.json").read_text())
        row["request_count"] = len(x.get("requests", []))
        row["native_state"] = x.get("state")
        row["native_error"] = x.get("error")
        row["drain_ok"] = x.get("drain_ok")
    (rd / "exit-status.json").write_text(json.dumps(row, ensure_ascii=False, indent=2))
    print(f"阶段结束 {name} code={row['exit_code']} requests={row.get('request_count')}", flush=True)
    return row["exit_code"]


def main():
    names = sys.argv[1:]
    if not names:
        raise SystemExit("usage: run_r12.py <phase> [...]\nphases: " + ", ".join(PHASES))
    for name in names:
        if name not in PHASES:
            raise SystemExit(f"unknown phase: {name}")
        preflight(name)
        rc = run_phase(name)
        if rc != 0:
            raise SystemExit(f"phase {name} failed with {rc}")
    print("全部指定阶段已结束；待逐项判定，不提前宣布通过", flush=True)


if __name__ == "__main__":
    main()
