#!/usr/bin/env python3
"""Compressed GPU0-4 Qwen3.5 three-tier T1 probe.

This lane is intentionally independent from the historical acceptance runners.
It uses an explicit 3072-token paged-cache cap (24 pages at the multicuda
pageLen=128) so several short, distinct prefixes can force real L1 recycle
without a long-context run.  The driver never edits product sources, stops
only its own ftllm PID, and records every preflight/request/closeout fact in
the lane directory.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request


ROOT = Path("/mnt/nvme/LLM/0925")
REPO = ROOT / "fastllm"
MODEL = Path("/mnt/nvme/Qwen/Qwen3.8-27B-FP8")
DRAFT = Path("/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2")
PYTHON = Path("/home/sy/miniconda3/envs/fastllm5/bin/python")
BIN = Path("/home/sy/miniconda3/envs/fastllm5/bin/ftllm")
LIB = ROOT / "build-three-tier-534490f2-unit/tools/ftllm/libfastllm_tools.so"
TOOLS = LIB.parent.parent
PORT = 18140
GPU_INDICES = (0, 1, 2, 3, 4)
TOKENS_LIMIT = 3072
PAGE_LEN = 128
L2_GIB = 0.0625
L2_MB = 64
PIN_MB = 16
HOST_MB = 512
INTERVAL = 256
CHUNK = 256
SNAPSHOT_RECORDS = 16
REQUEST_SETTLE_TIMEOUT = 90.0
REQUEST_SETTLE_QUIET = 1.5


def write_json(path: Path, value: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def run_capture(argv: list[str], timeout: float = 60.0) -> dict[str, object]:
    done = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
    return {
        "argv": argv,
        "returncode": done.returncode,
        "stdout": done.stdout,
        "stderr": done.stderr,
    }


def nvidia_snapshot() -> dict[str, object]:
    usage = run_capture([
        "nvidia-smi", "--query-gpu=index,name,memory.used,memory.total,utilization.gpu",
        "--format=csv,noheader,nounits",
    ])
    apps = run_capture([
        "nvidia-smi", "--query-compute-apps=gpu_uuid,pid,process_name,used_memory",
        "--format=csv,noheader",
    ])
    rows: list[dict[str, object]] = []
    if usage["returncode"] == 0:
        for line in str(usage["stdout"]).splitlines():
            fields = [part.strip() for part in line.split(",")]
            if len(fields) == 5 and fields[0].isdigit() and int(fields[0]) in GPU_INDICES:
                rows.append({
                    "index": int(fields[0]), "name": fields[1],
                    "memory_used_mib": int(float(fields[2])),
                    "memory_total_mib": int(float(fields[3])),
                    "utilization_gpu_percent": int(float(fields[4])),
                })
    return {"usage_query": usage, "compute_apps_query": apps, "gpus": rows}


def preflight(run_dir: Path, port: int) -> dict[str, object]:
    snapshot = nvidia_snapshot()
    rows = {int(row["index"]): row for row in snapshot["gpus"]}
    problems: list[str] = []
    if snapshot["usage_query"]["returncode"] != 0 or snapshot["compute_apps_query"]["returncode"] != 0:
        problems.append("nvidia-smi query failed")
    missing = sorted(set(GPU_INDICES) - set(rows))
    if missing:
        problems.append("nvidia-smi missing GPU indices: " + ",".join(map(str, missing)))
    for index in GPU_INDICES:
        row = rows.get(index)
        if row is not None and (row["memory_used_mib"] != 0 or row["utilization_gpu_percent"] != 0):
            problems.append("GPU%d not empty: %s MiB/%s%%" % (
                index, row["memory_used_mib"], row["utilization_gpu_percent"]))
    # Map UUIDs to indices before deciding whether a compute process belongs to this lane.
    uuid_query = run_capture([
        "nvidia-smi", "--query-gpu=index,uuid", "--format=csv,noheader",
    ])
    uuid_to_index: dict[str, int] = {}
    if uuid_query["returncode"] != 0:
        problems.append("cannot map compute-process GPU UUIDs")
    if uuid_query["returncode"] == 0:
        for line in str(uuid_query["stdout"]).splitlines():
            fields = [part.strip() for part in line.split(",")]
            if len(fields) == 2 and fields[0].isdigit():
                uuid_to_index[fields[1]] = int(fields[0])
    compute_apps: list[dict[str, str]] = []
    if snapshot["compute_apps_query"]["returncode"] == 0:
        for line in str(snapshot["compute_apps_query"]["stdout"]).splitlines():
            fields = [part.strip() for part in line.split(",")]
            if len(fields) >= 4 and uuid_to_index.get(fields[0]) in GPU_INDICES:
                compute_apps.append({
                    "gpu": str(uuid_to_index[fields[0]]), "uuid": fields[0],
                    "pid": fields[1], "process_name": fields[2], "used_memory": fields[3],
                })
    if compute_apps:
        problems.append("GPU0-4 compute apps present")
    try:
        listeners = subprocess.run(["ss", "-ltn"], capture_output=True, text=True, timeout=10)
        port_busy = (f":{port}" in listeners.stdout)
    except Exception as exc:  # noqa: BLE001
        port_busy = True
        problems.append(f"cannot inspect listeners: {exc!r}")
    if port_busy:
        problems.append(f"port {port} already listening")
    ftllm = subprocess.run(["pgrep", "-x", "ftllm"], capture_output=True, text=True)
    ftllm_pids = ftllm.stdout.split()
    # The other authorized five-card lane may run concurrently. Compute-app
    # ownership on this lane, not a global ftllm process count, is the gate.
    if not MODEL.is_dir() or not DRAFT.is_dir():
        problems.append("model or draft path is missing")
    if not LIB.is_file():
        problems.append("specified library is missing")
    result = {
        "checked_at_unix": time.time(),
        "gpu_indices": list(GPU_INDICES), "port": port,
        "tokens_limit": TOKENS_LIMIT, "page_len_expected": PAGE_LEN,
        "l2_gib": L2_GIB, "l2_mb": L2_MB, "gpu_pin_limit_mb": PIN_MB,
        "host_limit_mb": HOST_MB, "checkpoint_interval": INTERVAL,
        "chunked_prefill_size": CHUNK, "snapshot": snapshot,
        "compute_apps": compute_apps, "port_busy": port_busy,
        "ftllm_pids_before": ftllm_pids, "problems": problems,
        "ready": not problems,
    }
    write_json(run_dir / "preflight.json", result)
    if problems:
        raise RuntimeError("preflight refused: " + "; ".join(problems))
    return result


def env_for(run_dir: Path) -> dict[str, str]:
    env = os.environ.copy()
    env.update({
        "CUDA_VISIBLE_DEVICES": ",".join(map(str, GPU_INDICES)),
        "CUDA_DEVICE_ORDER": "PCI_BUS_ID",
        "PYTHONPATH": f"{TOOLS}:/home/sy/miniconda3/envs/fastllm5/lib/python3.10/site-packages",
        "PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1",
        "FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS": "1", "FT_TOOLCALL_COMPAT_MODE": "1",
        "FASTLLM_ACTIVATE_NUMA": "ON", "FASTLLM_NUMA_THREADS": "27",
        "FASTLLM_DFLASH_DRAFT_DEVICE": "4", "FASTLLM_CUDA_DFLASH_TP_BACKBONE": "force",
        "FASTLLM_MULTIMODAL_PREFIX_CACHE": "1", "FASTLLM_CUDA_SERVING_WARMUP": "1",
        "FASTLLM_PREFIX_CACHE_CHECKPOINT_INTERVAL": str(INTERVAL),
        "FASTLLM_PREFIX_CACHE_CHECKPOINT_JOBS": "8",
        "FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB": str(HOST_MB),
        "FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB": str(PIN_MB),
        "FASTLLM_PREFIX_CACHE_L2_HOST_KV": "1",
        "FASTLLM_PREFIX_CACHE_L2_HOST_KV_MB": str(L2_MB),
        "FASTLLM_PREFIX_CACHE_SPILL_STATS": "1",
        # The compressed four-prefix lane creates 16 page-aligned linear
        # checkpoints before repeating A. Retain those snapshots so this lane
        # can isolate L2 promotion from the independent linear-state eviction
        # policy; the production default remains unchanged and this setting is
        # recorded in server-environment.json.
        "FASTLLM_PREFIX_CACHE_SNAPSHOT_MAX_RECORDS": str(SNAPSHOT_RECORDS),
        "FASTLLM_PREFIX_CACHE_LOG_LEVEL": "debug",
        "TMPDIR": str(run_dir / "tmp"), "TMP": str(run_dir / "tmp"),
        "TEMP": str(run_dir / "tmp"), "CUDA_CACHE_PATH": str(run_dir / "cuda-cache"),
        "XDG_CACHE_HOME": str(run_dir / "xdg-cache"),
        "TRITON_CACHE_DIR": str(run_dir / "triton-cache"),
        "HF_HUB_OFFLINE": "1", "TRANSFORMERS_OFFLINE": "1",
    })
    return env


def server_command(cache: Path, port: int, restore_policy: str) -> list[str]:
    return [
        str(BIN), "server", str(MODEL), "--tp", "0,1,2,3", "--gpu_mem_ratio", "0.96",
        "--kv_cache_dtype", "fp8_e4m3", "--prefix_cache", "true",
        "--prefix_cache_dir", str(cache), "--prefix_cache_disk_gb", "8",
        "--prefix_cache_restore_policy", restore_policy,
        "--prefix_cache_checkpoint_interval", str(INTERVAL),
        "--prefix_cache_checkpoint_jobs", "8", "--prefix_cache_host_limit_mb", str(HOST_MB),
        "--prefix_cache_l2", "on", "--prefix_cache_l2_gb", str(L2_GIB),
        "--prefix_cache_storage_version", "4", "--tokens", str(TOKENS_LIMIT),
        "--page_size", str(PAGE_LEN), "--chunked_prefill_size", str(CHUNK),
        "--max_batch", "2", "--speculative_algorithm", "dflash",
        "--speculative_draft_model_path", str(DRAFT), "--image_embedding_cache", "2g",
        "--model_name", "Qwen3.8-27B-FP8", "--low_gpu_mem",
        "--prefix_cache_log_level", "debug", "--host", "0.0.0.0", "--port", str(port),
    ]


def make_messages(tokenizer, label: str, target_tokens: int) -> tuple[list[dict[str, str]], int]:
    prefix = f"T1-GPU0-4-{label}-unique-prefix-20261010\n"
    suffix = "\n只回答 OK。"
    unit = (f"{label} data block with immutable identity {label}; ")

    def count(chars: int) -> int:
        content = prefix + (unit * max(1, chars // len(unit))) + suffix
        messages = [{"role": "user", "content": content}]
        encoded = tokenizer.apply_chat_template(messages, tokenize=True,
                                                 add_generation_prompt=True,
                                                 enable_thinking=False)
        return len(encoded["input_ids"])

    lo, hi = 1, max(4096, target_tokens * 12)
    while count(hi) < target_tokens and hi < 1_000_000:
        hi *= 2
    for _ in range(22):
        mid = (lo + hi) // 2
        if count(mid) < target_tokens:
            lo = mid + 1
        else:
            hi = mid
    chars = hi
    content = prefix + unit * max(1, chars // len(unit)) + suffix
    messages = [{"role": "user", "content": content}]
    encoded = tokenizer.apply_chat_template(messages, tokenize=True,
                                             add_generation_prompt=True,
                                             enable_thinking=False)
    return messages, len(encoded["input_ids"])


def post_json(port: int, body: dict[str, object], timeout: float = 180.0) -> dict[str, object]:
    request = urllib.request.Request(
        f"http://127.0.0.1:{port}/v1/chat/completions",
        data=json.dumps(body, ensure_ascii=False).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return json.load(response)


def _parse_log_fields(line: str) -> dict[str, int]:
    """Parse the integer counters emitted by the native cache diagnostics."""
    return {key: int(value) for key, value in re.findall(r"\b([a-z0-9_]+)=([0-9]+)", line)}


def _settle_snapshot(lines: list[str]) -> dict[str, object]:
    watermarks = [line for line in lines if "[Prefix SSD] ssd-watermark:" in line]
    idle_samples = [line for line in watermarks if "event=idle_sample" in line]
    spills = [line for line in lines if "[PrefixCache] spill stats:" in line]
    exports = [line for line in lines if "[Prefix SSD] export-profile:" in line]
    submitted = [line for line in lines if "[Prefix SSD] commit-submitted:" in line]
    durable = [line for line in lines if "[Prefix SSD] v4-durable:" in line]
    latest_watermark = _parse_log_fields(watermarks[-1]) if watermarks else {}
    latest_idle = _parse_log_fields(idle_samples[-1]) if idle_samples else {}
    latest_spill = spills[-1] if spills else ""
    last_ticket = max((i for i, line in enumerate(lines) if "recycle-ticket:" in line), default=-1)
    last_spill_idle = max((i for i, line in enumerate(lines)
                           if "spill stats:" in line and "event=worker_idle" in line), default=-1)
    # The export-profile protection peak is not a current-value proxy. Only
    # a current idle_sample may establish that the owners have been released.
    pinned_lines = [line for line in lines if "pinned_gpu_bytes=" in line]
    latest_pinned = _parse_log_fields(pinned_lines[-1]).get("pinned_gpu_bytes") if pinned_lines else None
    return {
        "export_profiles": len(exports),
        "commit_submitted": len(submitted),
        "v4_durable": len(durable),
        "watermarks": len(watermarks),
        "spill_lines": len(spills),
        "latest_watermark": latest_watermark,
        "idle_samples": len(idle_samples),
        "latest_idle": latest_idle,
        "latest_spill": latest_spill,
        "pinned_gpu_bytes": latest_pinned,
        "d2_idle": bool(latest_watermark) and latest_watermark.get("d2_pending") == 0 and latest_watermark.get("d2_slots") == 0,
        "queued_zero": bool(latest_watermark) and latest_watermark.get("queued") == 0,
        "working_zero": bool(latest_watermark) and latest_watermark.get("working") == 0,
        "host_credits_zero": bool(latest_watermark) and latest_watermark.get("host_credits") == 0,
        "store_inflight_zero": bool(latest_watermark) and latest_watermark.get("store_inflight") == 0,
        "pinned_gpu_bytes_zero": latest_pinned == 0 if latest_pinned is not None else None,
        "spill_worker_idle": "event=worker_idle" in latest_spill and last_spill_idle > last_ticket,
        "idle_zero": bool(latest_idle) and all(
            latest_idle.get(field) == 0 for field in (
                "queued", "working", "host_credits", "pinned_gpu_bytes",
                "export_protected_current_bytes", "queued_state_bytes",
                "pool_inflight", "d2_pending", "d2_slots", "store_inflight",
            )
        ) and latest_idle.get("admitted") == latest_idle.get("terminal"),
    }


def wait_for_request_settle(log_path: Path, line_start: int, label: str,
                            timeout: float = REQUEST_SETTLE_TIMEOUT,
                            quiet: float = REQUEST_SETTLE_QUIET) -> dict[str, object]:
    """Wait for this request's export/D2H/store activity before the next request.

    Export completion is asynchronous with respect to the HTTP response. The
    product emits idle_sample after the worker releases its job owners. Require
    fresh zero ownership samples and a settled spill worker. This also covers
    cache hits that produce no new export jobs. Export/durable counts are
    retained as separate facts and never substitute for current ownership.
    """
    deadline = time.monotonic() + timeout
    previous = (0, 0, 0)
    last_activity = time.monotonic()
    zero_since = None
    zero_samples = 0
    existing = log_path.read_text(errors="replace").splitlines()[line_start:]
    previous_idle_samples = _settle_snapshot(existing)["idle_samples"]
    while True:
        text = log_path.read_text(errors="replace") if log_path.exists() else ""
        lines = text.splitlines()
        new_lines = lines[line_start:]
        snapshot = _settle_snapshot(new_lines)
        counts = (snapshot["export_profiles"], snapshot["v4_durable"],
                  snapshot["commit_submitted"])
        if counts != previous:
            previous = counts
            last_activity = time.monotonic()
        if snapshot["idle_samples"] != previous_idle_samples:
            previous_idle_samples = snapshot["idle_samples"]
            if snapshot["idle_zero"]:
                if zero_since is None:
                    zero_since = time.monotonic()
                zero_samples += 1
            else:
                zero_since = None
                zero_samples = 0
        spill_idle = snapshot["spill_worker_idle"]
        if (spill_idle and snapshot["idle_zero"] and zero_samples >= 3 and
                zero_since is not None and time.monotonic() - zero_since >= quiet and
                time.monotonic() - last_activity >= quiet):
            snapshot.update({
                "label": label,
                "settled": True,
                "settled_by": "fresh_idle_ownership_zero_and_spill_idle",
                "observed_lines": len(new_lines),
                "quiet_seconds": time.monotonic() - last_activity,
                "timeout_seconds": timeout,
            })
            return snapshot
        if time.monotonic() >= deadline:
            snapshot.update({
                "label": label,
                "settled": False,
                "settled_by": "timeout",
                "observed_lines": len(new_lines),
                "quiet_seconds": time.monotonic() - last_activity,
                "timeout_seconds": timeout,
            })
            raise RuntimeError("request %s did not settle: %s" %
                               (label, json.dumps(snapshot, ensure_ascii=False)))
        time.sleep(0.25)


def wait_ready(log_path: Path, process: subprocess.Popen, timeout: float = 600.0) -> None:
    deadline = time.monotonic() + timeout
    while True:
        text = log_path.read_text(errors="replace") if log_path.exists() else ""
        if "Uvicorn running on" in text:
            return
        if process.poll() is not None:
            raise RuntimeError(f"server exited during startup: {process.returncode}")
        if time.monotonic() >= deadline:
            raise TimeoutError("server startup timeout")
        time.sleep(1)


def loaded_library_evidence(pid: int, run_dir: Path) -> None:
    maps = Path(f"/proc/{pid}/maps").read_text(errors="replace")
    matched = [line for line in maps.splitlines() if "libfastllm_tools.so" in line]
    digest = hashlib.sha256(LIB.read_bytes()).hexdigest()
    write_json(run_dir / "loaded-library.json", {
        "pid": pid, "library": str(LIB), "library_sha256": digest,
        "maps_lines": matched,
        "matched": any(str(LIB) in line for line in matched),
    })
    (run_dir / "loaded-library.txt").write_text("\n".join(matched) + "\n")
    if not any(str(LIB) in line for line in matched):
        raise RuntimeError("service maps did not contain the specified libfastllm_tools.so")


def stop_owned(process: subprocess.Popen, log_path: Path) -> int:
    if process.poll() is None:
        process.send_signal(signal.SIGTERM)
        try:
            return process.wait(timeout=180)
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError(f"owned service did not drain in 180s, pid={process.pid}") from exc
    return int(process.returncode)


def wait_for_phase_transition_idle(run_dir: Path, port: int,
                                   timeout: float = 120.0) -> dict[str, object]:
    """Wait for the just-stopped owned service to release CUDA resources.

    A SIGTERM can return from the server process before the driver has
    finished its final CUDA cleanup.  In that window nvidia-smi may report
    zero MiB but a non-zero utilization sample, so immediately starting the
    restart phase would race its own teardown.  Record two consecutive fully
    idle samples before allowing the next phase to run.
    """
    deadline = time.monotonic() + timeout
    samples: list[dict[str, object]] = []
    idle_streak = 0
    while True:
        snapshot = nvidia_snapshot()
        rows = {int(row["index"]): row for row in snapshot["gpus"]}
        compute_apps = snapshot["compute_apps_query"].get("stdout", "")
        gpu_idle = all(
            row.get("memory_used_mib") == 0 and
            row.get("utilization_gpu_percent") == 0
            for index in GPU_INDICES
            for row in ([rows[index]] if index in rows else [])
        ) and set(GPU_INDICES).issubset(rows)
        no_compute = not any(
            line.strip() for line in str(compute_apps).splitlines()
            if line.strip() and "No running processes found" not in line
        )
        listeners = subprocess.run(["ss", "-ltn"], capture_output=True,
                                   text=True, timeout=10)
        port_free = f":{port}" not in listeners.stdout
        sample = {
            "checked_at_unix": time.time(),
            "gpu_idle": gpu_idle, "no_compute_apps": no_compute,
            "port_free": port_free, "gpus": list(rows.values()),
        }
        samples.append(sample)
        if gpu_idle and no_compute and port_free:
            idle_streak += 1
        else:
            idle_streak = 0
        if idle_streak >= 2:
            result = {"settled": True, "samples": samples,
                      "timeout_seconds": timeout}
            write_json(run_dir / "between-phases-idle.json", result)
            return result
        if time.monotonic() >= deadline:
            result = {"settled": False, "samples": samples,
                      "timeout_seconds": timeout}
            write_json(run_dir / "between-phases-idle.json", result)
            raise RuntimeError("owned service teardown did not become idle: " +
                               json.dumps(result, ensure_ascii=False))
        time.sleep(1.0)


def run_phase(run_dir: Path, phase: str, restore_policy: str,
              tokenizer, requests: list[tuple[str, list[dict[str, str]], int]],
              port: int, env: dict[str, str], cache_source: Path | None = None) -> dict[str, object]:
    phase_dir = run_dir / phase
    phase_dir.mkdir(parents=True, exist_ok=False)
    cache = cache_source if cache_source is not None else phase_dir / "cache"
    if cache_source is None:
        cache.mkdir()
    elif not cache.is_dir():
        raise RuntimeError(f"cache source missing: {cache}")
    log_path = phase_dir / "server.log"
    cmd = server_command(cache, port, restore_policy)
    write_json(phase_dir / "command.json", cmd)
    preflight(phase_dir, port)
    log_handle = log_path.open("w")
    process = subprocess.Popen(cmd, cwd=str(REPO), env=env,
                               stdout=log_handle, stderr=subprocess.STDOUT)
    (phase_dir / "server.pid").write_text(f"{process.pid}\n")
    write_json(phase_dir / "process.json", {"pid": process.pid, "restore_policy": restore_policy})
    result: dict[str, object] = {"phase": phase, "pid": process.pid,
                                 "restore_policy": restore_policy, "requests": [],
                                 "error": None}
    try:
        wait_ready(log_path, process)
        loaded_library_evidence(process.pid, phase_dir)
        for label, messages, expected in requests:
            request_line_start = len(log_path.read_text(errors="replace").splitlines())
            body = {"model": "Qwen3.8-27B-FP8", "messages": messages,
                    "temperature": 0, "max_tokens": 8, "stream": False}
            write_json(phase_dir / f"request-{label}.json", body)
            started = time.monotonic()
            try:
                response = post_json(port, body)
                error = None
            except (urllib.error.URLError, TimeoutError, Exception) as exc:  # noqa: BLE001
                response = None
                error = repr(exc)
            elapsed = time.monotonic() - started
            usage = response.get("usage", {}) if isinstance(response, dict) else {}
            if response is not None:
                write_json(phase_dir / f"response-{label}.json", response)
            row = {"label": label, "expected_tokens": expected,
                   "elapsed_seconds": elapsed, "usage": usage,
                   "cached_tokens": usage.get("prompt_tokens_details", {}).get("cached_tokens", 0)
                   if isinstance(usage, dict) else None,
                   "response_ok": response is not None, "error": error}
            result["requests"].append(row)
            write_json(phase_dir / f"result-{label}.json", row)
            if error:
                raise RuntimeError(f"request {label} failed: {error}")
            try:
                settle = wait_for_request_settle(log_path, request_line_start, label)
            except Exception as exc:
                row["settle_error"] = repr(exc)
                write_json(phase_dir / f"result-{label}.json", row)
                raise
            row["settle"] = settle
            write_json(phase_dir / f"settle-{label}.json", settle)
            write_json(phase_dir / f"result-{label}.json", row)
    except Exception as exc:
        result["error"] = repr(exc)
    finally:
        try:
            result["service_exit_code"] = stop_owned(process, log_path)
            result["stop_reason"] = "owned_service_SIGTERM_after_phase"
        except Exception as exc:
            result["stop_error"] = repr(exc)
        finally:
            log_handle.close()
    result["log"] = str(log_path)
    result["log_sha256"] = hashlib.sha256(log_path.read_bytes()).hexdigest()
    text = log_path.read_text(errors="replace")
    result["closed_cleanly"] = (
        result.get("service_exit_code") in (0, -signal.SIGTERM)
        and "SSD prefix cache drain complete" in text
        and "drain timeout" not in text
        and "drain failed:" not in text
    )
    result["succeeded"] = result["error"] is None and result["closed_cleanly"]
    write_json(phase_dir / "phase-result.json", result)
    return result


def main() -> int:
    global GPU_INDICES, L2_GIB, L2_MB, SNAPSHOT_RECORDS
    parser = argparse.ArgumentParser()
    parser.add_argument("--run-dir", default=str(ROOT / "t1-f6dfcd42/gpu0-4"))
    parser.add_argument("--port", type=int, default=PORT)
    parser.add_argument("--scenario", choices=("all", "l2", "l3"), default="all")
    parser.add_argument("--gpu-indices", choices=("0,1,2,3,4", "5,6,7,8,9"),
                        default="0,1,2,3,4")
    parser.add_argument("--l2-mb", type=int, default=L2_MB)
    parser.add_argument("--snapshot-records", type=int, default=16)
    args = parser.parse_args()
    GPU_INDICES = tuple(map(int, args.gpu_indices.split(",")))
    L2_MB = args.l2_mb
    L2_GIB = args.l2_mb / 1024.0
    SNAPSHOT_RECORDS = args.snapshot_records
    run_dir = Path(args.run_dir).resolve()
    if not str(run_dir).startswith(str(ROOT) + os.sep):
        raise SystemExit(f"run dir must stay below {ROOT}")
    if run_dir.exists() and any(run_dir.iterdir()):
        raise SystemExit(f"refuse non-empty run dir: {run_dir}")
    run_dir.mkdir(parents=True, exist_ok=True)
    for name in ("tmp", "cuda-cache", "xdg-cache", "triton-cache"):
        (run_dir / name).mkdir(parents=True, exist_ok=True)
    preflight(run_dir, args.port)
    env = env_for(run_dir)
    from transformers import AutoTokenizer
    tokenizer = AutoTokenizer.from_pretrained(str(MODEL), local_files_only=True)
    # Four distinct 1024-token prefixes exceed the explicit 3072-token pool;
    # repeating A after B/C/D is the local L2-promotion probe.  A second
    # 2048-token prefix is retained for the optional SSD-longer comparison.
    requests: list[tuple[str, list[dict[str, str]], int]] = []
    for label in ("a", "b", "c", "d"):
        messages, actual = make_messages(tokenizer, label, 1024)
        requests.append((label, messages, actual))
    messages_a, actual_a = make_messages(tokenizer, "a", 1024)
    requests.append(("a-repeat", messages_a, actual_a))
    messages_long, actual_long = make_messages(tokenizer, "long", 2048)
    requests.append(("long", messages_long, actual_long))
    write_json(run_dir / "request-plan.json", {
        "pool_tokens": TOKENS_LIMIT, "page_len": PAGE_LEN,
        "pool_pages": TOKENS_LIMIT // PAGE_LEN,
        "requests": [{"label": label, "expected_tokens": actual,
                      "messages": messages} for label, messages, actual in requests],
    })
    results = []
    cold_requests = requests if args.scenario != "l3" else [("long", messages_long, actual_long)]
    results.append(run_phase(run_dir, "phase-l2", "never", tokenizer, cold_requests,
                             args.port, env))
    # SSD comparison is intentionally a separate service phase using the first
    # phase's cache.  The first phase's no-SSD-read promotion evidence remains
    # in its own log; this restart reads the durable L3 object directly.
    if args.scenario != "l2" and results[0]["succeeded"]:
        wait_for_phase_transition_idle(run_dir, args.port)
        results.append(run_phase(run_dir, "phase-l3", "always", tokenizer,
                                 [("long", messages_long, actual_long)], args.port, env,
                                 cache_source=run_dir / "phase-l2/cache"))
    close = nvidia_snapshot()
    write_json(run_dir / "postflight.json", close)
    write_json(run_dir / "summary.json", {"results": results, "postflight": close,
                                          "library_sha256": hashlib.sha256(LIB.read_bytes()).hexdigest()})
    print(json.dumps({"run_dir": str(run_dir), "results": results}, ensure_ascii=False))
    return 0 if all(item.get("succeeded", False) for item in results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
