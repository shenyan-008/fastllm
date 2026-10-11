#!/usr/bin/env python3
"""Compressed Qwen3.5 three-tier T1 lane for physical GPUs 5--9.

This driver owns one fresh run directory and one cache directory.  It reuses
the existing ``ssd_write_acceptance.py`` request/tokenizer helpers, but builds
the product command locally so the test cannot silently fall back to the old
default GPU pool or to L2=off.  It deliberately keeps the workload short:
two 16K input requests, a graceful drain, then one restart request against the
same SSD cache for direct SSD->L1 and output comparison.
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import sys
import time
import urllib.request


ROOT = Path("/mnt/nvme/LLM/0925")
REPO = ROOT / "fastllm"
LIB = ROOT / "build-three-tier-534490f2-unit/tools/ftllm/libfastllm_tools.so"
ACCEPTANCE = ROOT / "测试/ssd_write_acceptance.py"
MODEL = Path("/mnt/nvme/Qwen/Qwen3.8-27B-FP8")
DRAFT = Path("/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2")
PYTHON = Path("/home/sy/miniconda3/envs/fastllm5/bin/python")


def write_json(path: Path, value: object) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def run_capture(argv: list[str], *, env: dict[str, str] | None = None,
                cwd: Path | None = None, timeout: int = 60) -> tuple[int, str]:
    result = subprocess.run(argv, cwd=str(cwd) if cwd else None, env=env,
                            capture_output=True, text=True, timeout=timeout)
    return result.returncode, (result.stdout + result.stderr)


def gpu_snapshot() -> dict[str, object]:
    rc, text = run_capture([
        "nvidia-smi", "--query-gpu=index,name,memory.used,memory.total,utilization.gpu",
        "--format=csv,noheader,nounits",
    ])
    cards: dict[str, dict[str, object]] = {}
    if rc == 0:
        for line in text.splitlines():
            fields = [part.strip() for part in line.split(",")]
            if len(fields) != 5:
                continue
            try:
                cards[fields[0]] = {
                    "name": fields[1],
                    "memory_used_mib": int(fields[2]),
                    "memory_total_mib": int(fields[3]),
                    "utilization_gpu_pct": int(fields[4]),
                }
            except ValueError:
                continue
    apps_rc, apps_text = run_capture([
        "nvidia-smi", "--query-compute-apps=gpu_uuid,pid,process_name,used_memory",
        "--format=csv,noheader,nounits",
    ])
    compute = [line.strip() for line in apps_text.splitlines() if line.strip()]
    watched = {str(index) for index in range(5, 10)}
    watched_cards = {key: value for key, value in cards.items() if key in watched}
    return {
        "query_rc": rc,
        "cards": cards,
        "gpu5_9": watched_cards,
        "compute_query_rc": apps_rc,
        "compute_apps_raw": compute,
        "all_gpu5_9_zero": bool(watched_cards) and all(
            int(value["memory_used_mib"]) == 0 and int(value["utilization_gpu_pct"]) == 0
            for value in watched_cards.values()
        ),
    }


def preflight(port: int) -> dict[str, object]:
    snap = gpu_snapshot()
    pgrep_rc, pgrep_text = run_capture(["pgrep", "-x", "ftllm"])
    with socket.socket() as sock:
        port_busy = sock.connect_ex(("127.0.0.1", port)) == 0
    problems: list[str] = []
    if snap["query_rc"] != 0 or snap["compute_query_rc"] != 0:
        problems.append("nvidia-smi query failed")
    if not snap["all_gpu5_9_zero"]:
        problems.append("GPU5-9 memory/utilization is not zero")
    if snap["compute_apps_raw"]:
        problems.append("compute applications are present")
    if pgrep_rc == 0 and pgrep_text.strip():
        problems.append("an ftllm process is already running: " + pgrep_text.strip())
    if port_busy:
        problems.append(f"port {port} is already listening")
    result = {
        "checked_at_unix": time.time(),
        "gpu": snap,
        "ftllm_pgrep_rc": pgrep_rc,
        "ftllm_pids_raw": pgrep_text,
        "port": port,
        "port_busy": port_busy,
        "problems": problems,
        "ready": not problems,
    }
    return result


def load_acceptance():
    spec = importlib.util.spec_from_file_location("three_tier_acceptance", ACCEPTANCE)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot import {ACCEPTANCE}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def wait_for_ready(log_path: Path, proc: subprocess.Popen[str], timeout: int = 900) -> None:
    deadline = time.monotonic() + timeout
    while True:
        if "Uvicorn running on" in log_path.read_text(errors="replace"):
            return
        code = proc.poll()
        if code is not None:
            raise RuntimeError(f"server exited during startup: {code}")
        if time.monotonic() >= deadline:
            raise RuntimeError("server startup timeout")
        time.sleep(2)


def stop_owned(proc: subprocess.Popen[str]) -> int:
    if proc.poll() is None:
        proc.send_signal(signal.SIGTERM)
        try:
            proc.wait(timeout=120)
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError(f"owned server did not drain within 120s; PID={proc.pid}") from exc
    return int(proc.returncode)


def post_json(url: str, body: dict[str, object], timeout: int = 900) -> dict[str, object]:
    request = urllib.request.Request(
        url, data=json.dumps(body, ensure_ascii=False).encode("utf-8"),
        headers={"Content-Type": "application/json"}, method="POST")
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return json.load(response)


def log_metrics(text: str) -> dict[str, object]:
    def count(pattern: str) -> int:
        return len(re.findall(pattern, text))

    spill = []
    for line in text.splitlines():
        if "spill stats:" in line:
            spill.append(line)
    return {
        "cache_hits": count(r"CACHE-HIT"),
        "cache_misses": count(r"CACHE-MISS"),
        "ssd_direct_restore_loaded": count(r"\[Prefix SSD\] loaded:"),
        "ssd_restore_begins": count(r"request-restore-begin"),
        "ssd_restore_failures": count(r"CACHE-RESTORE-FAILED|restore miss:"),
        "spill_success_pages": [int(value) for value in re.findall(
            r"spill_success_pages=(\d+)", text)],
        "spill_pool_bytes": [int(value) for value in re.findall(
            r"spill_pool_bytes=(\d+)", text)],
        "spill_stats_lines": spill,
        "write_skipped": re.findall(r"\[Prefix SSD\] write_skipped: ([^\n]+)", text),
        "capture_skipped": re.findall(r"\[Prefix SSD\] capture skipped: ([^\n]+)", text),
        "degraded": [int(value) for value in re.findall(r"degraded=(\d+)", text)],
        "drain_timeouts": count(r"drain timeout|drain timed out"),
        "input_checkpoint_lengths": [int(value) for value in re.findall(
            r"(?:enqueue: tokens=|committed: tokens=)(\d+)", text)],
        "ssd_to_l2_prefetch_disabled": count(r"ssd_to_l2_prefetch"),
    }


def audit_cache(cache: Path, output: Path) -> int:
    result = subprocess.run([
        str(PYTHON), "-B", str(ROOT / "测试/ssd_audit_cache_v4.py"), str(cache),
    ], capture_output=True, text=True)
    output.write_text(result.stdout + result.stderr)
    return result.returncode


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--run-root", required=True,
                        help="fresh directory; the driver writes all artifacts here")
    parser.add_argument("--port", type=int, default=18141)
    parser.add_argument("--tokens", type=int, default=3072,
                        help="explicit paged KV token pool; this is not GPU pin budget")
    parser.add_argument("--pin-mb", type=int, default=8)
    parser.add_argument("--interval", type=int, default=256)
    parser.add_argument("--host-limit-mb", type=int, default=256)
    parser.add_argument("--l2-gb", type=float, default=0.0625)
    args = parser.parse_args()

    run_root = Path(args.run_root).resolve()
    if run_root.exists() and any(run_root.iterdir()):
        raise RuntimeError(f"run-root must be fresh and empty: {run_root}")
    run_root.mkdir(parents=True, exist_ok=False)
    cache = run_root / "cache"
    cache.mkdir()
    (run_root / "tmp").mkdir()
    (run_root / "cuda-cache").mkdir()
    (run_root / "xdg-cache").mkdir()
    (run_root / "triton-cache").mkdir()

    env = os.environ.copy()
    env.update({
        "SSD_RUN": str(run_root),
        "SSD_LIB": str(LIB),
        "SSD_GPU_GROUP": "1",
        "SSD_PORT": str(args.port),
        "SSD_INTERVAL": str(args.interval),
        "SSD_HOST_LIMIT_MB": str(args.host_limit_mb),
        "SSD_CHUNKED_PREFILL": "-1",
        "FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB": str(args.pin_mb),
        "FASTLLM_PREFIX_CACHE_CHECKPOINT_INTERVAL": str(args.interval),
        "FASTLLM_PREFIX_CACHE_CHECKPOINT_JOBS": "2",
        "FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB": str(args.host_limit_mb),
        "FASTLLM_PREFIX_CACHE_L2_HOST_KV": "1",
        "FASTLLM_PREFIX_CACHE_L2_HOST_KV_MB": str(int(args.l2_gb * 1024)),
        "FASTLLM_PREFIX_CACHE_LOG_LEVEL": "debug",
        "FASTLLM_PREFIX_CACHE_SPILL_STATS": "1",
        "FASTLLM_PREFIX_CACHE_SELFCHECK": "1",
        "FASTLLM_PREFIX_CACHE_SELFCHECK_MAX": "0",
        "FASTLLM_PREFIX_CACHE_SELFCHECK_WAIT_S": "30",
        "FASTLLM_PREFIX_CACHE_MIN_CONTEXT_TOKENS": "0",
        "FASTLLM_PREFIX_CACHE_WRITE_MIN_REUSE": "0",
        "TMPDIR": str(run_root / "tmp"),
        "TMP": str(run_root / "tmp"),
        "TEMP": str(run_root / "tmp"),
        "CUDA_CACHE_PATH": str(run_root / "cuda-cache"),
        "XDG_CACHE_HOME": str(run_root / "xdg-cache"),
        "TRITON_CACHE_DIR": str(run_root / "triton-cache"),
        "HF_HUB_OFFLINE": "1",
        "TRANSFORMERS_OFFLINE": "1",
        "PYTHONDONTWRITEBYTECODE": "1",
    })
    write_json(run_root / "config.json", {
        "source": str(REPO), "source_head_expected": "0fe7268d6d8d4fb0edb74d62a77e76e418766fe1",
        "library": str(LIB), "library_sha256": sha256(LIB),
        "model": str(MODEL), "draft": str(DRAFT), "python": str(PYTHON),
        "gpu_group": "5,6,7,8,9", "port": args.port,
        "tokens_page_pool": args.tokens, "gpu_pin_limit_mb": args.pin_mb,
        "checkpoint_interval": args.interval, "host_limit_mb": args.host_limit_mb,
        "l2_gb": args.l2_gb, "storage_version": 4,
        "reason": "compressed T1; GPU pin limit is only export pin, --tokens is the paged pool",
    })

    gate = preflight(args.port)
    write_json(run_root / "preflight.json", gate)
    if not gate["ready"]:
        print(json.dumps({"phase": "preflight", "exit_code": 2, "gate": gate}, ensure_ascii=False))
        return 2
    if not LIB.is_file() or not MODEL.is_dir() or not DRAFT.is_dir():
        raise RuntimeError("library/model/draft path missing")

    # Import only after environment is pinned.  The helper's module constants
    # then point at this lane's library, run root, GPU group, and port.
    acceptance = load_acceptance()
    acceptance.REPO = REPO
    acceptance.LIB = LIB
    acceptance.TOOLS = LIB.parent.parent
    acceptance.RUN = run_root
    acceptance.PORT = args.port
    acceptance.URL = f"http://127.0.0.1:{args.port}/v1/chat/completions"
    acceptance.GPU_GROUP = "1"
    acceptance.INTERVAL = args.interval
    acceptance.HOST_LIMIT_MB = args.host_limit_mb
    acceptance.CHUNKED_PREFILL = -1

    original_server_cmd = acceptance.server_cmd

    def lane_server_cmd(cache_path: Path, storage_version: int = 4) -> list[str]:
        command = original_server_cmd(cache_path, storage_version)
        # The existing helper intentionally leaves these deployment knobs at
        # their old defaults.  This lane owns the explicit values below.
        command += [
            "--tokens", str(args.tokens),
            "--prefix_cache_l2", "on",
            "--prefix_cache_l2_gb", str(args.l2_gb),
            "--prefix_cache_log_level", "debug",
        ]
        return command

    acceptance.server_cmd = lane_server_cmd
    child_env = acceptance.environment()
    child_env.update(env)
    child_env["PYTHONPATH"] = str(acceptance.TOOLS) + ":/home/sy/miniconda3/envs/fastllm5/lib/python3.10/site-packages"
    write_json(run_root / "server-environment.json", {
        key: child_env[key] for key in sorted(child_env)
        if key.startswith(("FASTLLM_", "CUDA_", "SSD_", "TMP", "XDG_", "TRITON_", "PYTHONPATH"))
    })

    tokenizer_module = acceptance.AutoTokenizer if hasattr(acceptance, "AutoTokenizer") else None
    if tokenizer_module is None:
        from transformers import AutoTokenizer
        tokenizer_module = AutoTokenizer
    tokenizer = tokenizer_module.from_pretrained(str(MODEL), local_files_only=True)
    source = (ROOT / "测试/prompt.txt").read_text(encoding="utf-8", errors="strict")
    # Same body is sent cold and after restart.  A second unique body in the
    # cold phase forces page pressure and gives the L2 spill hook a chance.
    body_a, expected_a = acceptance.request_body(tokenizer, source, 1, 16384, 0, False)
    body_b, expected_b = acceptance.request_body(tokenizer, source, 2, 16384, 0, False)
    write_json(run_root / "request-a.json", {"expected_prompt_tokens": expected_a, "body": body_a})
    write_json(run_root / "request-b.json", {"expected_prompt_tokens": expected_b, "body": body_b})

    cold_dir = run_root / "cold"
    cold_dir.mkdir()
    cold_log = cold_dir / "server.log"
    command = lane_server_cmd(cold_dir / "cache", 4)
    # Both rounds intentionally use one cache directory.  A separate cold
    # cache would make the restart test unable to prove SSD direct restore.
    command[command.index("--prefix_cache_dir") + 1] = str(cache)
    write_json(cold_dir / "command.json", command)
    proc: subprocess.Popen[str] | None = None
    cold_response: dict[str, object] | None = None
    cold_exit: int | None = None
    try:
        with cold_log.open("x") as stream:
            proc = subprocess.Popen(command, cwd=str(REPO), env=child_env,
                                    stdout=stream, stderr=subprocess.STDOUT,
                                    text=True)
        (cold_dir / "server.pid").write_text(str(proc.pid) + "\n")
        wait_for_ready(cold_log, proc)
        loaded = acceptance.verify_loaded_library(proc.pid, LIB, proc,
            [cold_dir / "loaded-library.json", run_root / "loaded-library.json"])
        write_json(cold_dir / "loaded-library.json", loaded)
        cold_response = post_json(acceptance.URL, body_a)
        write_json(cold_dir / "response-a.json", cold_response)
        # A distinct prompt creates pressure beyond the explicit 3072-token
        # page pool while preserving a response/output comparison baseline.
        response_b = post_json(acceptance.URL, body_b)
        write_json(cold_dir / "response-b.json", response_b)
        # Let the native writer publish durable rows before SIGTERM.  Shutdown
        # itself remains the authoritative drain/exit check.
        time.sleep(8)
        cold_exit = stop_owned(proc)
        proc = None
    finally:
        if proc is not None:
            try:
                stop_owned(proc)
            except Exception as exc:  # leave the owned PID visible for diagnosis
                (cold_dir / "stop-error.txt").write_text(repr(exc) + "\n")
    cold_text = cold_log.read_text(errors="replace")
    write_json(cold_dir / "metrics.json", log_metrics(cold_text))
    write_json(cold_dir / "closeout.json", preflight(args.port))
    write_json(cold_dir / "exit.json", {"server_exit_code": cold_exit})

    audit_rc = audit_cache(cache, cold_dir / "audit.log")
    (cold_dir / "audit-exit-code.txt").write_text(str(audit_rc) + "\n")
    if cold_response is None:
        raise RuntimeError("cold request did not return a response")

    restart_dir = run_root / "restart"
    restart_dir.mkdir()
    restart_log = restart_dir / "server.log"
    restart_command = lane_server_cmd(cache, 4)
    write_json(restart_dir / "command.json", restart_command)
    restart_proc: subprocess.Popen[str] | None = None
    restart_response: dict[str, object] | None = None
    restart_exit: int | None = None
    restart_error: str | None = None
    try:
        gate2 = preflight(args.port)
        write_json(restart_dir / "preflight.json", gate2)
        if not gate2["ready"]:
            raise RuntimeError("restart preflight failed: " + json.dumps(gate2, ensure_ascii=False))
        with restart_log.open("x") as stream:
            restart_proc = subprocess.Popen(restart_command, cwd=str(REPO), env=child_env,
                                            stdout=stream, stderr=subprocess.STDOUT,
                                            text=True)
        (restart_dir / "server.pid").write_text(str(restart_proc.pid) + "\n")
        wait_for_ready(restart_log, restart_proc)
        loaded = acceptance.verify_loaded_library(restart_proc.pid, LIB, restart_proc,
            [restart_dir / "loaded-library.json"])
        write_json(restart_dir / "loaded-library.json", loaded)
        restart_response = post_json(acceptance.URL, body_a)
        write_json(restart_dir / "response-a.json", restart_response)
        time.sleep(8)
        restart_exit = stop_owned(restart_proc)
        restart_proc = None
    except Exception as exc:
        restart_error = repr(exc)
        raise
    finally:
        if restart_proc is not None:
            try:
                stop_owned(restart_proc)
            except Exception as exc:  # do not kill a non-draining owned process
                (restart_dir / "stop-error.txt").write_text(repr(exc) + "\n")
    restart_text = restart_log.read_text(errors="replace")
    write_json(restart_dir / "metrics.json", log_metrics(restart_text))
    write_json(restart_dir / "closeout.json", preflight(args.port))
    write_json(restart_dir / "exit.json", {"server_exit_code": restart_exit, "error": restart_error})
    restart_audit_rc = audit_cache(cache, restart_dir / "audit.log")
    (restart_dir / "audit-exit-code.txt").write_text(str(restart_audit_rc) + "\n")

    # Output equality is deliberately byte-for-byte on the returned assistant
    # message; usage fields are reported separately because cached_tokens is
    # expected to differ between cold and direct SSD restore.
    cold_text_output = ((cold_response.get("choices") or [{}])[0].get("message") or {}).get("content")
    restart_text_output = ((restart_response or {}).get("choices") or [{}])[0].get("message") or {}
    restart_text_output = restart_text_output.get("content")
    output_equal = cold_text_output == restart_text_output
    write_json(run_root / "output-compare.json", {
        "byte_equal": output_equal,
        "cold_message_sha256": hashlib.sha256(str(cold_text_output).encode()).hexdigest(),
        "restart_message_sha256": hashlib.sha256(str(restart_text_output).encode()).hexdigest(),
        "cold_usage": cold_response.get("usage"),
        "restart_usage": (restart_response or {}).get("usage"),
    })

    cold_metrics = log_metrics(cold_text)
    restart_metrics = log_metrics(restart_text)
    checkpoint_lengths = cold_metrics["input_checkpoint_lengths"] + restart_metrics["input_checkpoint_lengths"]
    input_only = bool(checkpoint_lengths) and max(checkpoint_lengths) <= max(expected_a, expected_b)
    direct_to_l1 = restart_metrics["ssd_direct_restore_loaded"] > 0 and restart_metrics["ssd_restore_failures"] == 0
    l2_not_growing_on_direct_restore = (
        bool(restart_metrics["spill_pool_bytes"])
        and restart_metrics["spill_pool_bytes"][-1] == 0
    )
    summary = {
        "lane": "gpu5-9",
        "server_exit_codes": {"cold": cold_exit, "restart": restart_exit},
        "audit_exit_codes": {"cold": audit_rc, "restart": restart_audit_rc},
        "library": str(LIB), "library_sha256": sha256(LIB),
        "source_head": "0fe7268d6d8d4fb0edb74d62a77e76e418766fe1",
        "preflight_ready": gate["ready"],
        "direct_ssd_to_l1": direct_to_l1,
        "l2_not_growing_on_direct_restore": l2_not_growing_on_direct_restore,
        "input_only_checkpoint_bound": input_only,
        "output_byte_equal": output_equal,
        "cold_metrics": cold_metrics,
        "restart_metrics": restart_metrics,
        "cache": str(cache),
        "logs": {"cold": str(cold_log), "restart": str(restart_log)},
    }
    write_json(run_root / "summary.json", summary)
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0 if all([
        cold_exit == 0, restart_exit == 0, audit_rc == 0, restart_audit_rc == 0,
        direct_to_l1, l2_not_growing_on_direct_restore, input_only, output_equal,
    ]) else 3


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except BaseException as exc:
        print(f"T1_GPU5_9_ERROR: {exc!r}", file=sys.stderr)
        raise
