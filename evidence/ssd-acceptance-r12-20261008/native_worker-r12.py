#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""r12 验收 worker（#5/#6/#7）。

从 r11 的 native_worker-v2.py 派生，三处刻意的差异：
  1. 请求体由 phase.json 指定（以支持多前缀、长前缀）；不再写死 body-A..D；
  2. 请求上限按 phase.json 的 request_timeout_s（256K 长跑需要更长窗口）；
  3. 不含 CPU 调试器段（#9 未获批准），但仍采集空闲窗口的每线程 CPU 采样。

只在本子进程内选择库；不修改产品路径、不构建、不碰 r11 证据。
"""
from pathlib import Path
import os
import sys
import json
import time
import datetime
import ctypes
import hashlib
import re

rd = Path(sys.argv[1]).resolve()
root = rd.parent                 # evidence/ssd-acceptance-r12-20261008
cfg = json.loads((rd / "phase.json").read_text())
library = Path(os.environ["ACCEPT_NATIVE_LIBRARY"]).resolve()
expected = os.environ["ACCEPT_EXPECTED_SHA"]
digest = hashlib.sha256()
with library.open("rb") as f:
    for chunk in iter(lambda: f.read(1048576), b""):
        digest.update(chunk)
observed = digest.hexdigest()
if observed != expected:
    raise RuntimeError("library sha256 mismatch")

# 只在本证据子进程选库，不修改产品路径或任何 .so。
original_cdll = ctypes.CDLL


def choose_library(name, *args, **kwargs):
    if name and Path(str(name)).name == "libfastllm_tools.so":
        name = str(library)
    return original_cdll(name, *args, **kwargs)


ctypes.CDLL = choose_library
from ftllm import llm, util  # noqa: E402

ctypes.CDLL = original_cdll
if Path(llm.fastllm_lib._name).resolve() != library:
    raise RuntimeError("wrong loaded library")

model_argv = list(cfg["model_argv"])
model_argv[model_argv.index("--prefix_cache_dir") + 1] = os.environ["ACCEPT_CACHE"]
from ftllm.cli import args_parser  # noqa: E402

args = args_parser().parse_args(["server"] + model_argv)
(rd / "command.json").write_text(
    json.dumps(
        {
            "python": sys.executable,
            "worker": str(Path(__file__).resolve()),
            "phase": cfg["phase"],
            "argv": model_argv,
            "library": str(library),
            "library_sha256": observed,
            "requests": cfg["requests"],
        },
        ensure_ascii=False,
        indent=2,
    )
)

result = {
    "phase": cfg["phase"],
    "library_sha256": observed,
    "requests": [],
    "state": "STARTING",
    "started_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
}
model = None
log = rd / "server.log"


def save():
    (rd / "result.json").write_text(json.dumps(result, ensure_ascii=False, indent=2))


def infer(name, body):
    start = time.time()
    begin = log.stat().st_size
    first = None
    cap = (ctypes.c_int * 64)()
    tokens = []
    stats = None
    limit_s = float(cfg["request_timeout_s"])
    handle = model.launch_stream_response(
        body["messages"],
        max_length=int(cfg["max_output_tokens"]),
        min_length=int(cfg["max_output_tokens"]),
        do_sample=False,
        temperature=1.0,
        top_k=1,
        repeat_penalty=1.0,
        enable_thinking=False,
    )
    while True:
        if time.time() - start > limit_s:
            llm.fastllm_lib.abort_response_llm_model(model.model, handle)
            raise RuntimeError("bounded request exceeded %ss" % limit_s)
        count = llm.fastllm_lib.fetch_response_tokens_batch_llm_model(model.model, handle, cap, 64)
        if count < -1:
            raise RuntimeError("native error %d" % count)
        if count == -1:
            break
        if count == 0:
            time.sleep(0.001)
            continue
        if first is None:
            first = time.time()
        tokens.extend(int(cap[i]) for i in range(count))
        stats = model.get_response_statistics(handle) or stats
    end = time.time()
    if model.hf_tokenizer is not None:
        text = model.hf_tokenizer.decode(tokens)
    else:
        text = b"".join(model._decode_fastllm_token(t) for t in tokens).decode("utf-8", errors="replace")
    with log.open("rb") as f:
        f.seek(begin)
        delta = f.read().decode("utf-8", "replace")
    row = {
        "name": name,
        "start_epoch": start,
        "end_epoch": end,
        "seconds": end - start,
        "ttft_seconds": None if first is None else first - start,
        "token_ids": tokens,
        "statistics": stats,
        "text": text,
        "text_sha256": hashlib.sha256(text.encode()).hexdigest(),
        "server_log_offset_start": begin,
        "server_log_offset_end": log.stat().st_size,
        "cache_events": [
            s
            for s in delta.splitlines()
            if re.search(
                r"CACHE-HIT:|CACHE-MISS:|CACHE-RESTORE-FAILED|spill restore:|"
                r"request-restore-begin|request-read-complete|restore-ready:|v4-durable:",
                s,
            )
        ],
    }
    result["requests"].append(row)
    save()
    print(
        "NATIVE_RESULT "
        + json.dumps({k: v for k, v in row.items() if k not in ("token_ids", "text")}, ensure_ascii=False),
        flush=True,
    )
    return row


try:
    model = util.make_normal_llm_model(args)
    model.set_verbose(True)
    result.update(
        state="READY",
        ready_at=datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
        kv_pool_tokens=model.get_kv_cache_token_limit(),
        effective_args=vars(args),
    )
    save()
    (rd / "ready.json").write_text(
        json.dumps(
            {
                "pid": os.getpid(),
                "ready_at": result["ready_at"],
                "kv_tokens": result["kv_pool_tokens"],
                "library_sha256": observed,
            },
            indent=2,
        )
    )
    # 主机侧启动预取必须先结束，才能选中"故意未预热"的前缀。
    deadline = time.monotonic() + 30
    while time.monotonic() < deadline:
        if "startup prefetch dispatched:" in log.read_text(errors="replace"):
            break
        time.sleep(0.1)
    bodies_dir = root / "bodies"
    for item in cfg["requests"]:
        body = json.loads((bodies_dir / item["body"]).read_text())
        infer(item["name"], body)
    result["drain_ok"] = model.wait_persistent_prefix_cache(300)
    if not result["drain_ok"]:
        raise RuntimeError("writer drain failed")
    result["state"] = "REQUESTS_FINISHED"
    save()
    if cfg.get("idle_sample"):
        print("CPU_IDLE_WINDOW_BEGIN", flush=True)
        idle_start = time.time()
        ticks = os.sysconf("SC_CLK_TCK")

        def tasks():
            rows = {}
            for p in Path("/proc/self/task").iterdir():
                try:
                    fields = (p / "stat").read_text().split()
                    rows[int(p.name)] = {
                        "ticks": int(fields[13]) + int(fields[14]),
                        "state": fields[2],
                        "wchan": (p / "wchan").read_text().strip(),
                    }
                except (OSError, ValueError, IndexError):
                    pass
            return rows

        a = tasks()
        time.sleep(3)
        b = tasks()
        elapsed = time.time() - idle_start
        cpu = sorted(
            [
                {
                    "tid": tid,
                    "cpu_percent": (row["ticks"] - a.get(tid, row)["ticks"]) / ticks / elapsed * 100,
                    "state": row["state"],
                    "wchan": row["wchan"],
                }
                for tid, row in b.items()
            ],
            key=lambda x: -x["cpu_percent"],
        )
        (rd / "idle-thread-sample.json").write_text(
            json.dumps({"epoch_start": idle_start, "epoch_end": time.time(), "threads": cpu}, indent=2)
        )
    result["state"] = "FINISHED"
    result["finished_at"] = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
    save()
    print("PHASE_FINISHED " + cfg["phase"], flush=True)
except Exception as error:
    result["state"] = "FAILED"
    result["error"] = repr(error)
    save()
    raise
finally:
    if model is not None:
        model.close_persistent_prefix_admission()
        model.release_memory()
    save()
