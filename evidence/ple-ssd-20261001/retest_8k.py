"""Isolated TP5 8K retest. Guard only this runner's server PID.

Every run uses a new evidence directory. Never stops another project's PID.
RSS > 24 GiB or MemAvailable < 8 GiB terminates this test; no CPU/GPU reset.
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
import sys
import threading
import time
import urllib.error
import urllib.request

ROOT = Path(__file__).resolve().parents[2]
MODEL = "/mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4"
PYTHON = "/home/sy/miniconda3/envs/fastllm6/bin/python"
LIB = ROOT / "build-sm75/fastllm-defense/tools/ftllm/libfastllm_tools.so"
PORT = 18090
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
    p = subprocess.run(["nvidia-smi", flag + fields, "--format=csv,noheader,nounits"],
                       capture_output=True, text=True, check=True, timeout=10)
    return [[x.strip() for x in line.split(",")] for line in p.stdout.splitlines() if line.strip()]


def port_free():
    with socket.socket() as s:
        return s.connect_ex(("127.0.0.1", PORT)) != 0


def request(path, body=None):
    data = None if body is None else json.dumps(body, ensure_ascii=False).encode()
    req = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}", data=data,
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


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--gpus", default="5,6,7,8,9", choices=("0,1,2,3,4", "5,6,7,8,9"))
    args = parser.parse_args()
    out = ROOT / "evidence/ple-ssd-20261001" / ("run-" + datetime.now().strftime("%Y%m%d-%H%M%S"))
    out.mkdir(exist_ok=False)
    log_path = out / "server.log"
    progress_path = out / "monitor.jsonl"
    report = {"physical_gpus": args.gpus, "library": str(LIB),
              "library_sha256": hashlib.sha256(LIB.read_bytes()).hexdigest(),
              "rss_limit_kb": RSS_LIMIT_KB, "available_min_kb": AVAILABLE_MIN_KB,
              "context": 8192, "tokens": 8192, "mtp": 1, "status": "PREFLIGHT"}
    def save():
        (out / "result.json").write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    save()
    gate = subprocess.run([PYTHON, "-B", str(ROOT / "tools/tp5_resource_check.py"),
                           "--gpus", args.gpus], capture_output=True, text=True, timeout=15)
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
    env.update(CUDA_VISIBLE_DEVICES=",".join(x["uuid"] for x in gpu_state),
               CUDA_DEVICE_ORDER="PCI_BUS_ID", PYTHONDONTWRITEBYTECODE="1",
               PYTHONPATH=str(ROOT / "build-sm75/fastllm-defense/tools"),
               TMPDIR=str(ROOT / "buildtmp/ple-ssd-20261001"),
               CUDA_CACHE_PATH=str(out / "cuda-cache"),
               HF_HOME=str(ROOT / "task-cache/huggingface"), HF_HUB_OFFLINE="1",
               TRANSFORMERS_OFFLINE="1", FASTLLM_PP="1", FASTLLM_QWEN4_ENABLE_MTP="1",
               FASTLLM_QWEN4_MTP_TRACE="1", NCCL_SHM_DISABLE="1", NCCL_P2P_DISABLE="0",
               NCCL_P2P_LEVEL="PHB", NCCL_DEBUG="INFO")
    cmd = [PYTHON, "-B", "-m", "ftllm.cli", "server", MODEL, "--tp", "0,1,2,3,4",
           "--low_gpu_mem", "--gpu_mem_ratio", "0.9", "--kv_cache_dtype", "fp8_e4m3",
           "--max_batch", "1", "--chunked_prefill_size", "128", "--mtp", "1",
           "--ngram_device", "disk", "--max_context_length", "8192", "--tokens", "8192",
           "--prefix_cache", "false", "--enable_thinking", "false",
           "--startup-progress", "ndjson", "--model_name", "qwen38-8k-tp5",
           "--host", "127.0.0.1", "--port", str(PORT)]
    report["command"] = cmd
    report["transport_environment"] = {k: env[k] for k in ("NCCL_SHM_DISABLE", "NCCL_P2P_DISABLE", "NCCL_P2P_LEVEL")}
    log_file = log_path.open("wb")
    child = subprocess.Popen(["/usr/bin/time", "-v", "-o", str(out / "time.log"), *cmd],
                             cwd=ROOT, env=env, stdout=log_file, stderr=subprocess.STDOUT,
                             stdin=subprocess.DEVNULL, start_new_session=True)
    report["time_pid"] = child.pid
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
            tests["models"] = models
            entry = models["data"][0]
            assert entry["context_window"] == 8192, entry
            assert entry["configured_context_window_limit"] == 8192, entry
            common = {"model": "qwen38-8k-tp5", "stream": False, "temperature": 0,
                      "top_p": 1, "top_k": 1, "repeat_penalty": 1, "max_tokens": 32,
                      "chat_template_kwargs": {"enable_thinking": False}}
            print("SHORT_REQUEST_BEGIN", flush=True)
            tests["short"] = request("/v1/chat/completions", {**common,
                "messages": [{"role": "user", "content": "只输出结果：17乘以23等于多少？"}]})
            assert tests["short"]["choices"][0]["message"]["content"].strip(), tests["short"]
            assert "391" in tests["short"]["choices"][0]["message"]["content"], tests["short"]
            text, count = build_long_prompt()
            tests["long_expected_input_tokens"] = count
            print("LONG_REQUEST_BEGIN input_tokens=" + str(count), flush=True)
            tests["long"] = request("/v1/chat/completions", {**common,
                "messages": [{"role": "user", "content": text}]})
            assert tests["long"]["choices"][0]["message"]["content"].strip(), tests["long"]
            assert "K314159" in tests["long"]["choices"][0]["message"]["content"], tests["long"]
            usage = tests["long"]["usage"]
            assert 8100 <= usage["prompt_tokens"] <= 8160 and usage["total_tokens"] <= 8192, usage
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
                row = {"seconds": round(time.monotonic() - start, 2), "pid": server_pid,
                       **state, "MemAvailable_kb": available_kb()}
                report["rss_peak_kb"] = max(report["rss_peak_kb"], state.get("VmHWM", 0))
                report["swap_peak_kb"] = max(report["swap_peak_kb"], state.get("VmSwap", 0))
                monitor.write(json.dumps(row) + "\n")
                if state.get("VmRSS", 0) > RSS_LIMIT_KB or row["MemAvailable_kb"] < AVAILABLE_MIN_KB:
                    report["status"] = "STOP_MEMORY_GUARD"
                    stop_own_server("RSS limit or MemAvailable guard")
                    break
                if time.monotonic() - start > 1800:
                    report["status"] = "STOP_TEST_TIMEOUT"
                    stop_own_server("30-minute total test timeout")
                    break
                if server_pid and not live_library_verified:
                    maps = Path(f"/proc/{server_pid}/maps").read_text()
                    if str(LIB) in maps:
                        (out / "library-maps.txt").write_text("\n".join(l for l in maps.splitlines() if "libfastllm" in l) + "\n")
                        live_library_verified = True
                if time.monotonic() - last_gpu > 5:
                    last_gpu = time.monotonic()
                    gpus = gpu_query("index,memory.used,utilization.gpu")
                    with (out / "gpu.jsonl").open("a") as f:
                        f.write(json.dumps({"seconds": row["seconds"], "gpus": [r for r in gpus if int(r[0]) in selected]}) + "\n")
                    foreign = [(uuid_map[u], p) for u, p in gpu_query("gpu_uuid,pid", True)
                               if u in uuid_map and int(p) != server_pid]
                    if foreign:
                        report["status"] = "STOP_FOREIGN_GPU_PROCESS"
                        stop_own_server("another project entered required GPU group: " + repr(foreign))
                        break
                with log_path.open("rb") as f:
                    f.seek(log_offset)
                    new_log = f.read().decode(errors="replace")
                    log_offset = f.tell()
                if re.search(r"Channel .* via (SHM|NET|P2P/IPC)", new_log):
                    report["status"] = "STOP_TRANSPORT_GUARD"
                    stop_own_server("data channel did not use direct P2P")
                    break
                ready = ready or '"type":"startup.ready"' in new_log or '"stage":"ready"' in new_log
                if ready and test_thread is None:
                    report["status"] = "REQUEST_TESTS"
                    report["load_seconds"] = row["seconds"]
                    test_thread = threading.Thread(target=run_requests, daemon=True)
                    test_thread.start()
                if tests.get("status"):
                    report["status"] = tests["status"]
                    stop_own_server("request validation complete")
                    break
                save()
                time.sleep(1)
    except Exception as error:
        report["status"] = "MONITOR_ERROR"
        report["error"] = repr(error)
        stop_own_server("monitor exception")
    finally:
        log_file.close()
        if child.poll() is None:
            stop_own_server("runner finalization")
        report["exit_code"] = child.poll()
        report["tests"] = tests
        log = log_path.read_text(errors="replace")
        report["PLE_zero_host_payload_verified"] = "PLE_HOST_BYTES=0" in log
        report["mtp_verified_steps"] = len(re.findall(r"\[Qwen4 MTP\] verified drafts=", log))
        report["live_library_verified"] = live_library_verified
        if report["status"] == "PASS" and (not report["PLE_zero_host_payload_verified"] or not report["mtp_verified_steps"] or not live_library_verified):
            report["status"] = "FAIL_EVIDENCE"
        if not ready and report["status"] == "LOADING":
            report["status"] = "LOAD_FAILED"
        save()
        print(json.dumps(report, ensure_ascii=False, indent=2), flush=True)
    return 0 if report["status"] == "PASS" else 1


if __name__ == "__main__":
    raise SystemExit(main())
