"""PP2 ten-GPU 8K smoke test with MTP required.

This runner is intentionally separate from the historical single-group TP5
runner.  It only starts and stops the child process created by this file and
does not reset or signal any other process.
"""
import argparse
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import threading
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parents[2]
MODEL = "/mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4"
PYTHON = "/home/sy/miniconda3/envs/fastllm6/bin/python"
LIB = ROOT / "build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so"
PORT = 18100
ALL_GPUS = "0,1,2,3,4,5,6,7,8,9"
RSS_LIMIT_KB = 24 * 1024 * 1024
AVAILABLE_MIN_KB = 8 * 1024 * 1024


def proc_values(pid):
    result = {}
    try:
        for line in Path(f"/proc/{pid}/status").read_text().splitlines():
            key, _, value = line.partition(":")
            if key in ("VmRSS", "VmHWM", "VmSwap"):
                result[key] = int(value.split()[0])
    except FileNotFoundError:
        pass
    return result


def available_kb():
    for line in Path("/proc/meminfo").read_text().splitlines():
        if line.startswith("MemAvailable:"):
            return int(line.split()[1])
    raise RuntimeError("MemAvailable missing")


def gpu_query(fields, apps=False):
    flag = "--query-compute-apps=" if apps else "--query-gpu="
    p = subprocess.run(
        ["nvidia-smi", flag + fields, "--format=csv,noheader,nounits"],
        capture_output=True, text=True, check=True, timeout=10)
    return [[x.strip() for x in line.split(",")] for line in p.stdout.splitlines() if line.strip()]


def port_free():
    with socket.socket() as s:
        return s.connect_ex(("127.0.0.1", PORT)) != 0


def request(path, body=None):
    data = None if body is None else json.dumps(body, ensure_ascii=False).encode()
    req = urllib.request.Request(
        f"http://127.0.0.1:{PORT}{path}", data=data,
        headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=900) as response:
        return json.load(response)


def build_long_prompt():
    from transformers import AutoTokenizer
    tokenizer = AutoTokenizer.from_pretrained(MODEL, local_files_only=True)
    head = "用户最初提供的口令是 K314159。请记住。\n"
    tail = "\n只输出最初的口令，不要解释。"
    filler = "这是一段用于上下文容量测试的填充文字。\n"

    def size(n):
        text = head + filler * n + tail
        rendered = tokenizer.apply_chat_template(
            [{"role": "user", "content": text}], tokenize=False,
            add_generation_prompt=True, enable_thinking=False)
        return text, len(tokenizer.encode(rendered, add_special_tokens=False))

    low, high = 0, 2000
    while low < high:
        mid = (low + high + 1) // 2
        if size(mid)[1] <= 8160:
            low = mid
        else:
            high = mid - 1
    text, count = size(low)
    assert 8100 <= count <= 8160, count
    return text, count


def finalize_report(report, tests, child_returncode, live_library_verified, server_log, ready):
    """A zero process exit or startup.ready alone never proves inference."""
    result = dict(report)
    result.update(child_returncode=child_returncode, tests=dict(tests),
                  live_library_verified=live_library_verified, startup_ready=ready)
    errors = re.findall(r"^(?:FastLLM Error:|Traceback \(most recent call last\):|.*Segmentation fault).*?$",
                        server_log, re.MULTILINE)
    result["fatal_errors"] = errors
    verified = re.findall(r"\[Qwen4 MTP\] verified drafts=([1-9]\d*) accepted=(\d+) input_position=(\d+)\.",
                          server_log)
    result["mtp_verified_total"] = len(verified)
    result["mtp_verified_during_requests"] = max(
        0, len(verified) - report.get("mtp_verified_before_requests", len(verified)))
    completed = set(re.findall(r"\[Qwen4 PP2 layer\] stage=([01]) rank=([0-4]) layer=(23|47)\b",
                               server_log))
    expected = {(str(stage),str(rank),str(layer))
                for stage,layer in ((0,23),(1,47)) for rank in range(5)}
    result["pipeline_final_layers_seen"] = sorted(completed & expected)
    result["peer_handoffs"] = len(re.findall(
        r"\[Qwen4 PP2\] cudaMemcpyPeerAsync 0 -> 5 bytes=\d+, CPU_STAGING=0\.",server_log))
    status = tests.get("status", result.get("status", "PREFLIGHT"))
    if result.get("status", "").startswith("STOP_"):
        return result
    if errors:
        status = "FAIL_RUNTIME"
    elif status in ("PASS","PASS_SHORT_DEBUG"):
        intentional_cleanup = (report.get("stop_reason") == "request validation complete"
                               and child_returncode in (0,-signal.SIGTERM,128+signal.SIGTERM))
        if child_returncode != 0 and not intentional_cleanup:
            status = "FAIL_PROCESS_EXIT"
        elif not live_library_verified:
            status = "FAIL_WRONG_LIBRARY"
        elif completed & expected != expected or not result["peer_handoffs"]:
            status = "FAIL_PIPELINE_INCOMPLETE"
        elif result["mtp_verified_during_requests"] <= 0:
            status = "FAIL_MTP_NOT_EXECUTED"
        elif not ready:
            status = "FAIL_STARTUP"
    elif status != "FAIL":
        status = "FAIL_PROCESS_EXIT" if ready else "FAIL_STARTUP"
    result["status"] = status
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--mtp", type=int, choices=range(1, 9), default=1)
    parser.add_argument("--skip-warmup", action="store_true")
    args = parser.parse_args()
    out = ROOT / "evidence/pp2-implementation-20261001" / (
        "run-" + datetime.now().strftime("%Y%m%d-%H%M%S"))
    out.mkdir(exist_ok=False)
    log_path = out / "server.log"
    progress_path = out / "monitor.jsonl"
    report = {
        "physical_gpus": ALL_GPUS, "library": str(LIB),
        "library_sha256": hashlib.sha256(LIB.read_bytes()).hexdigest(),
        "rss_limit_kb": RSS_LIMIT_KB, "available_min_kb": AVAILABLE_MIN_KB,
        "context": None if args.skip_warmup else 8192,
        "test_profile": "short_debug" if args.skip_warmup else "formal_8k",
        "mtp": args.mtp, "status": "PREFLIGHT",
        "source_sha256": {name: hashlib.sha256((ROOT / name).read_bytes()).hexdigest()
                          for name in ("src/model.cpp", "src/models/qwen4_exp.cpp",
                                       "include/models/qwen4_exp.h", "CMakeLists.txt",
                                       "evidence/pp2-implementation-20261001/retest_pp2_8k.py")},
    }

    def save():
        (out / "result.json").write_text(
            json.dumps(report, ensure_ascii=False, indent=2) + "\n")

    save()
    gate = subprocess.run(
        [PYTHON, "-B", str(ROOT / "tools/tp5_resource_check.py"),
         "--gpus", ALL_GPUS], capture_output=True, text=True, timeout=15)
    report["preflight"] = gate.stdout.strip()
    if gate.returncode or available_kb() < AVAILABLE_MIN_KB or not port_free():
        report["status"] = "WAIT_RESOURCE"
        save()
        print(json.dumps(report, ensure_ascii=False), flush=True)
        return 3
    gpu_state = json.loads(gate.stdout)["gpus"]
    selected = {int(x["index"]) for x in gpu_state}
    uuid_map = {x["uuid"]: int(x["index"]) for x in gpu_state}
    env = os.environ.copy()
    env.update(
        CUDA_VISIBLE_DEVICES=",".join(x["uuid"] for x in gpu_state),
        CUDA_DEVICE_ORDER="PCI_BUS_ID", PYTHONDONTWRITEBYTECODE="1",
        PYTHONPATH=str(ROOT / "build-sm75/fastllm-defense/tools"),
        TMPDIR=str(ROOT / "buildtmp/pp2-8k-20261001"),
        CUDA_CACHE_PATH=str(out / "cuda-cache"),
        HF_HOME=str(ROOT / "task-cache/huggingface"), HF_HUB_OFFLINE="1",
        TRANSFORMERS_OFFLINE="1", FASTLLM_PP="1",
        FASTLLM_QWEN4_PP_DEVICES="cuda:0,1,2,3,4;cuda:5,6,7,8,9",
        FASTLLM_QWEN4_ENABLE_MTP=str(args.mtp),
        FASTLLM_QWEN4_PP_TRACE="1",
        FASTLLM_SKIP_WARMUP="1" if args.skip_warmup else "0",
        FASTLLM_QWEN4_MTP_TRACE="1", NCCL_SHM_DISABLE="1",
        NCCL_P2P_DISABLE="0", NCCL_P2P_LEVEL="PHB", NCCL_DEBUG="INFO")
    cmd = [
        PYTHON, "-B", "-m", "ftllm.cli", "server", MODEL,
        "--tp", ALL_GPUS, "--atype", "float16", "--low_gpu_mem",
        "--gpu_mem_ratio", "0.9",
        "--kv_cache_dtype", "fp8_e4m3", "--max_batch", "1",
        "--chunked_prefill_size", "128", "--mtp", str(args.mtp),
        "--ngram_device", "disk", "--prefix_cache", "false",
        "--temperature", "0", "--top_p", "1", "--top_k", "1", "--repeat_penalty", "1",
        "--enable_thinking", "false", "--startup-progress", "ndjson",
        "--model_name", "qwen38-8k-pp2", "--host", "127.0.0.1",
        "--port", str(PORT),
    ]
    if not args.skip_warmup:
        cmd[cmd.index("--prefix_cache"):cmd.index("--prefix_cache")] = [
            "--max_context_length", "8192", "--tokens", "8192"]
    report["command"] = cmd
    report["transport_environment"] = {
        k: env[k] for k in ("NCCL_SHM_DISABLE", "NCCL_P2P_DISABLE", "NCCL_P2P_LEVEL")}
    out.mkdir(exist_ok=True)
    (out / "launch_env.json").write_text(json.dumps({
        k: env.get(k, "") for k in ("CUDA_VISIBLE_DEVICES", "FASTLLM_TP",
                            "FASTLLM_QWEN4_PP_DEVICES",
                            "FASTLLM_QWEN4_ENABLE_MTP", "NCCL_SHM_DISABLE",
                            "NCCL_P2P_DISABLE", "NCCL_P2P_LEVEL")
    }, indent=2) + "\n")
    log_file = log_path.open("wb")
    child = subprocess.Popen(
        ["/usr/bin/time", "-v", "-o", str(out / "time.log"), *cmd],
        cwd=ROOT, env=env, stdout=log_file, stderr=subprocess.STDOUT,
        stdin=subprocess.DEVNULL, start_new_session=True)
    server_pid = None
    tests = {}
    test_thread = None
    start = time.monotonic()
    last_gpu = 0
    log_offset = 0
    ready = False
    live_library_verified = False
    report["rss_peak_kb"] = 0
    report["swap_peak_kb"] = 0
    report["status"] = "LOADING"
    print("RUN_EVIDENCE=" + str(out), flush=True)
    print("TIME_PID=" + str(child.pid), flush=True)
    save()

    def stop_own_server(reason):
        report["stop_reason"] = reason
        if server_pid is not None and Path(f"/proc/{server_pid}/cmdline").exists():
            cmdline = Path(f"/proc/{server_pid}/cmdline").read_bytes()
            if b"ftllm.cli" in cmdline and MODEL.encode() in cmdline:
                os.kill(server_pid, signal.SIGTERM)
                try:
                    child.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    os.kill(server_pid, signal.SIGKILL)
                    child.wait(timeout=15)

    def run_requests():
        try:
            models = request("/v1/models")
            entry = models["data"][0]
            tests["model"] = {key:entry.get(key) for key in
                              ("id","context_window","max_output_tokens")}
            if not args.skip_warmup:
                assert entry["context_window"] == 8192, entry
            common = {
                "model": "qwen38-8k-pp2", "stream": False,
                "temperature": 0, "top_p": 1, "top_k": 1,
                "repeat_penalty": 1, "max_tokens": 32,
                "chat_template_kwargs": {"enable_thinking": False},
            }
            tests["short"] = request("/v1/chat/completions", {**common,
                "messages": [{"role": "user", "content": "只输出结果：17乘以23等于多少？"}]})
            assert "391" in tests["short"]["choices"][0]["message"]["content"], tests["short"]
            if args.skip_warmup:
                tests["status"] = "PASS_SHORT_DEBUG"
                return
            text, count = build_long_prompt()
            tests["long_expected_input_tokens"] = count
            tests["long"] = request("/v1/chat/completions", {**common,
                "messages": [{"role": "user", "content": text}]})
            assert "K314159" in tests["long"]["choices"][0]["message"]["content"], tests["long"]
            usage = tests["long"]["usage"]
            assert 8100 <= usage["prompt_tokens"] <= 8160
            assert usage["total_tokens"] <= 8192
            overflow = text + "\n这是一段用于上下文容量测试的填充文字。" * 100
            try:
                tests["overflow_response"] = request("/v1/chat/completions", {**common,
                    "messages":[{"role":"user","content":overflow}]})
            except urllib.error.HTTPError as error:
                tests["overflow"] = {"http_status":error.code,
                                     "body":error.read().decode(errors="replace")[:2000]}
                assert error.code in (400,413,422), tests["overflow"]
            else:
                raise AssertionError("API accepted an input beyond the configured 8192-token limit")
            tests["status"] = "PASS"
        except Exception as error:
            tests["status"] = "FAIL"
            tests["error"] = repr(error)

    try:
        with progress_path.open("a", buffering=1) as monitor:
            while child.poll() is None:
                if server_pid is None:
                    children_file = Path(f"/proc/{child.pid}/task/{child.pid}/children")
                    if children_file.exists():
                        for pid_text in children_file.read_text().split():
                            p = Path(f"/proc/{pid_text}/cmdline")
                            if p.exists() and b"ftllm.cli" in p.read_bytes():
                                server_pid = int(pid_text)
                                report["server_pid"] = server_pid
                                print("SERVER_PID=" + pid_text, flush=True)
                state = proc_values(server_pid) if server_pid else {}
                row = {"seconds": round(time.monotonic() - start, 2),
                       "pid": server_pid, **state,
                       "MemAvailable_kb": available_kb()}
                report["rss_peak_kb"] = max(report["rss_peak_kb"], state.get("VmHWM", 0))
                report["swap_peak_kb"] = max(report["swap_peak_kb"], state.get("VmSwap", 0))
                monitor.write(json.dumps(row) + "\n")
                if state.get("VmRSS", 0) > RSS_LIMIT_KB or row["MemAvailable_kb"] < AVAILABLE_MIN_KB:
                    report["status"] = "STOP_MEMORY_GUARD"
                    stop_own_server("RSS or MemAvailable guard")
                    break
                if time.monotonic() - start > 1800:
                    report["status"] = "STOP_TEST_TIMEOUT"
                    stop_own_server("30-minute timeout")
                    break
                if server_pid and not live_library_verified:
                    maps = Path(f"/proc/{server_pid}/maps").read_text()
                    if str(LIB) in maps:
                        (out / "library-maps.txt").write_text(
                            "\n".join(l for l in maps.splitlines() if "libfastllm" in l) + "\n")
                        live_library_verified = True
                if time.monotonic() - last_gpu > 5:
                    last_gpu = time.monotonic()
                    gpus = gpu_query("index,memory.used,utilization.gpu")
                    with (out / "gpu.jsonl").open("a") as f:
                        f.write(json.dumps({"seconds": row["seconds"],
                                            "gpus": [r for r in gpus if int(r[0]) in selected]}) + "\n")
                    foreign = [(uuid_map[u], p) for u, p in gpu_query("gpu_uuid,pid", True)
                               if u in uuid_map and int(p) != server_pid]
                    if foreign:
                        report["status"] = "STOP_FOREIGN_GPU_PROCESS"
                        stop_own_server("external process entered required GPU group: " + repr(foreign))
                        break
                with log_path.open("rb") as f:
                    f.seek(log_offset)
                    new_log = f.read().decode(errors="replace")
                    log_offset = f.tell()
                if re.search(r"Channel .* via (SHM|NET)(?!.*P2P)", new_log):
                    report["status"] = "STOP_TRANSPORT_GUARD"
                    stop_own_server("non-direct communication channel")
                    break
                ready = ready or '"type":"startup.ready"' in new_log or '"stage":"ready"' in new_log
                if ready and test_thread is None:
                    report["status"] = "REQUEST_TESTS"
                    report["load_seconds"] = row["seconds"]
                    report["mtp_verified_before_requests"] = len(re.findall(
                        r"\[Qwen4 MTP\] verified drafts=[1-9]\d* accepted=\d+ input_position=\d+\.",
                        log_path.read_text(errors="replace")))
                    test_thread = threading.Thread(target=run_requests, daemon=True)
                    test_thread.start()
                if tests.get("status"):
                    report["status"] = tests["status"]
                    stop_own_server("request validation complete")
                    break
                save()
                time.sleep(1)
    finally:
        if child.poll() is None:
            stop_own_server("runner exit")
        log_file.close()
        child.poll()
        report = finalize_report(report, tests, child.returncode, live_library_verified,
                                 log_path.read_text(errors="replace"), ready)
        save()
    print(json.dumps(report, ensure_ascii=False, indent=2), flush=True)
    return 0 if report.get("status") in ("PASS", "PASS_SHORT_DEBUG") else 1


if __name__ == "__main__":
    raise SystemExit(main())
