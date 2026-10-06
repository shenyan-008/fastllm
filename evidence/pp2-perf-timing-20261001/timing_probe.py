"""PP2 stage-timing diagnostic (measurement only, no tuning).

Launches the same ten-GPU TP5 x PP2 server as the formal runner, with
FASTLLM_QWEN4_PP_TIMING=1, sends two greedy requests, and reports the
per-chunk [PP2 TIMING] breakdown so we can see where prefill time goes.

Safety rules honoured:
  * only touches the child process this file spawned;
  * refuses to start when any required GPU is busy or another fastllm/ftllm
    process exists;
  * keeps the runner's RSS / MemAvailable guards;
  * never kills, pauses or reconfigures any other process.
"""
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time
import urllib.error

HERE = Path(__file__).resolve().parent
BASIC = HERE.parents[1] / "evidence/pp2-implementation-20261001"
sys.path.insert(0, str(BASIC))
import retest_pp2_8k as base  # noqa: E402

OUT = HERE / ("run-" + time.strftime("%Y%m%d-%H%M%S"))
RSS_LIMIT_KB = base.RSS_LIMIT_KB
AVAILABLE_MIN_KB = base.AVAILABLE_MIN_KB


def other_fastllm_processes():
    """Any ftllm/fastllm process other than this python and its child."""
    mine = {os.getpid(), os.getppid()}
    found = []
    for entry in Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        if pid in mine:
            continue
        try:
            cmdline = (entry / "cmdline").read_bytes()
        except (FileNotFoundError, PermissionError):
            continue
        if b"ftllm" in cmdline or b"fastllm" in cmdline:
            found.append((pid, cmdline.replace(b"\0", b" ")[:160].decode(
                errors="replace")))
    return found


def main():
    OUT.mkdir(parents=True, exist_ok=False)
    log_path = OUT / "server.log"
    report = {
        "library": str(base.LIB),
        "library_sha256": __import__("hashlib").sha256(
            base.LIB.read_bytes()).hexdigest(),
        "query_dir": str(HERE),
        "status": "PREFLIGHT",
    }

    def save():
        (OUT / "result.json").write_text(
            json.dumps(report, ensure_ascii=False, indent=2) + "\n")

    save()

    # --- gate 1: our own view of the ten GPUs (index + memory + util) ---
    state = base.gpu_query("index,memory.used,utilization.gpu")
    busy = [row for row in state if int(row[1]) != 0 or int(row[2]) != 0]
    report["gpu_state"] = state
    if busy:
        report["status"] = "WAIT_GPU_BUSY"
        report["busy"] = busy
        save()
        print(json.dumps(report, ensure_ascii=False), flush=True)
        return 3
    apps = base.gpu_query("gpu_uuid,pid,used_memory", apps=True)
    report["compute_apps"] = apps
    if apps:
        report["status"] = "WAIT_GPU_APPS"
        save()
        print(json.dumps(report, ensure_ascii=False), flush=True)
        return 3

    # --- gate 2: no other fastllm project may be running ---
    others = other_fastllm_processes()
    report["other_fastllm_processes"] = others
    if others:
        report["status"] = "WAIT_OTHER_FASTLLM"
        save()
        print(json.dumps(report, ensure_ascii=False), flush=True)
        return 3

    if not base.port_free():
        report["status"] = "WAIT_PORT_BUSY"
        save()
        print(json.dumps(report, ensure_ascii=False), flush=True)
        return 3
    if base.available_kb() < AVAILABLE_MIN_KB:
        report["status"] = "WAIT_LOW_MEMORY"
        save()
        print(json.dumps(report, ensure_ascii=False), flush=True)
        return 3

    env = os.environ.copy()
    visible = ",".join(row[1] for row in base.gpu_query("index,uuid"))
    env.update(
        CUDA_VISIBLE_DEVICES=visible,
        CUDA_DEVICE_ORDER="PCI_BUS_ID", PYTHONDONTWRITEBYTECODE="1",
        PYTHONPATH=str(base.ROOT / "build-sm75/fastllm-defense/tools"),
        TMPDIR=str(base.ROOT / "buildtmp/pp2-timing-20261001"),
        CUDA_CACHE_PATH=str(OUT / "cuda-cache"),
        HF_HOME=str(base.ROOT / "task-cache/huggingface"), HF_HUB_OFFLINE="1",
        TRANSFORMERS_OFFLINE="1", FASTLLM_PP="1",
        FASTLLM_QWEN4_PP_DEVICES="cuda:0,1,2,3,4;cuda:5,6,7,8,9",
        FASTLLM_QWEN4_ENABLE_MTP="1",
        FASTLLM_QWEN4_PP_TIMING="1",
        FASTLLM_QWEN4_PP_TRACE="0",
        FASTLLM_SKIP_WARMUP="1",
        FASTLLM_QWEN4_MTP_TRACE="1", NCCL_SHM_DISABLE="1",
        NCCL_P2P_DISABLE="0", NCCL_P2P_LEVEL="PHB", NCCL_DEBUG="WARN")
    cmd = [
        base.PYTHON, "-B", "-m", "ftllm.cli", "server", base.MODEL,
        "--tp", base.ALL_GPUS, "--atype", "float16", "--low_gpu_mem",
        "--gpu_mem_ratio", "0.9",
        "--kv_cache_dtype", "fp8_e4m3", "--max_batch", "1",
        "--chunked_prefill_size", "128", "--mtp", "1",
        "--ngram_device", "disk", "--prefix_cache", "false",
        "--temperature", "0", "--top_p", "1", "--top_k", "1",
        "--repeat_penalty", "1", "--enable_thinking", "false",
        "--startup-progress", "ndjson", "--model_name", "qwen38-8k-pp2",
        "--host", "127.0.0.1", "--port", str(base.PORT),
        "--max_context_length", "8192", "--tokens", "8192",
    ]
    report["command"] = cmd
    save()
    log_file = log_path.open("wb")
    child = subprocess.Popen(
        ["/usr/bin/time", "-v", "-o", str(OUT / "time.log"), *cmd],
        cwd=base.ROOT, env=env, stdout=log_file,
        stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
        start_new_session=True)
    print("RUN_EVIDENCE=" + str(OUT), flush=True)
    print("TIME_PID=" + str(child.pid), flush=True)

    server_pid = None
    started = time.monotonic()
    ready = False
    stop_reason = "request validation complete"

    def stop_own_server(reason):
        nonlocal stop_reason
        stop_reason = reason
        if server_pid is not None and Path(f"/proc/{server_pid}/cmdline").exists():
            cmdline = Path(f"/proc/{server_pid}/cmdline").read_bytes()
            if b"ftllm.cli" in cmdline and base.MODEL.encode() in cmdline:
                os.kill(server_pid, signal.SIGTERM)
                try:
                    child.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    os.kill(server_pid, signal.SIGKILL)
                    child.wait(timeout=15)

    results = {}
    server_pid_out = None
    try:
        while child.poll() is None and time.monotonic() - started < 1800:
            if server_pid is None:
                children = Path(f"/proc/{child.pid}/task/{child.pid}/children")
                if children.exists():
                    for pid_text in children.read_text().split():
                        p = Path(f"/proc/{pid_text}/cmdline")
                        if p.exists() and b"ftllm.cli" in p.read_bytes():
                            server_pid = int(pid_text)
                            print("SERVER_PID=" + pid_text, flush=True)
            if server_pid is None:
                time.sleep(0.5)
                continue
            status = base.proc_values(server_pid)
            if status.get("VmRSS", 0) > RSS_LIMIT_KB or \
                    base.available_kb() < AVAILABLE_MIN_KB:
                stop_own_server("RSS or MemAvailable guard")
                results["guard"] = status
                break
            log_text = log_path.read_text(errors="replace")
            if not ready and "startup.ready" in log_text:
                ready = True
                report["startup_ready"] = True
                save()

                def ask(prompt, max_tokens, tag):
                    body = {
                        "model": "qwen38-8k-pp2", "stream": False,
                        "temperature": 0, "top_p": 1, "top_k": 1,
                        "repeat_penalty": 1, "max_tokens": max_tokens,
                        "chat_template_kwargs": {"enable_thinking": False},
                        "messages": [{"role": "user", "content": prompt}],
                    }
                    mark = log_path.stat().st_size
                    t0 = time.monotonic()
                    try:
                        answer = base.request("/v1/chat/completions", body)
                        elapsed = time.monotonic() - t0
                        usage = answer.get("usage", {})
                        results[tag] = {
                            "wall_seconds": round(elapsed, 3),
                            "prompt_tokens": usage.get("prompt_tokens"),
                            "completion_tokens": usage.get("completion_tokens"),
                            "finish_reason": answer["choices"][0].get(
                                "finish_reason"),
                        }
                    except urllib.error.HTTPError as error:
                        results[tag] = {"http_status": error.code,
                                        "body": error.read().decode(
                                            errors="replace")[:400]}
                    # timing lines emitted during this request
                    with log_path.open(errors="replace") as handle:
                        handle.seek(mark)
                        results[tag]["timing_lines"] = [
                            line.strip() for line in handle
                            if line.startswith("[PP2 TIMING]")]

                text, count = base.build_long_prompt()
                results["long_input_tokens"] = count
                ask(text, 4, "long_8154")
                ask("只输出结果：17乘以23等于多少？", 16, "short_decode")
                stop_own_server("request validation complete")
                break
            time.sleep(1.0)
        else:
            if child.poll() is None:
                stop_own_server("30-minute timeout")
    finally:
        try:
            server_pid_out = server_pid
            child.wait(timeout=30)
        except subprocess.TimeoutExpired:
            os.kill(child.pid, signal.SIGKILL)
            child.wait(timeout=30)
            server_pid_out = server_pid
        report["server_pid"] = server_pid_out
        report["child_returncode"] = child.returncode
        report["stop_reason"] = stop_reason
        report["wall_seconds"] = round(time.monotonic() - started, 2)
        report["requests"] = results
        report["startup_ready"] = ready
        log_text = log_path.read_text(errors="replace")
        report["fatal_errors"] = re.findall(
            r"^(?:FastLLM Error:|Traceback \(most recent call last\):|.*Segmentation fault).*?$",
            log_text, re.MULTILINE)[:20]
        report["peer_handoffs"] = len(re.findall(
            r"\[Qwen4 PP2\] cudaMemcpyPeerAsync 0 -> 5 bytes=\d+, CPU_STAGING=0\.",
            log_text))
        report["mtp_verified"] = len(re.findall(
            r"\[Qwen4 MTP\] verified drafts=\d+", log_text))
        report["status"] = (
            "MEASURED" if results.get("long_8154", {}).get("timing_lines")
            else "NO_TIMING_DATA")
        save()
        print(json.dumps({k: report[k] for k in (
            "status", "child_returncode", "stop_reason", "wall_seconds",
            "peer_handoffs", "mtp_verified", "fatal_errors")},
            ensure_ascii=False), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
