#!/usr/bin/env python3
"""低开销持续监控：真实服务 PID、CPU、GPU、SSD 和缓存日志。"""
import argparse
import json
import os
import re
import subprocess
import time
from pathlib import Path


EVENT_RE = re.compile(
    r"(?:CACHE-HIT|CACHE-MISS|request-restore-(?:begin|progress)|request-read-complete|"
    r"restore-ready|write workers|commit-submitted|write_failed|"
    r"drain timeout|degraded=|spill|startup prefetch|lookup:|restore-ready|"
    r"v4-store-cum)"
)


def read_pid(path):
    try:
        value = int(Path(path).read_text().strip())
        os.kill(value, 0)
        return value
    except (OSError, ValueError, FileNotFoundError):
        return 0


def proc_sample(pid):
    if not pid:
        return {}
    out = {"pid": pid}
    try:
        fields = Path(f"/proc/{pid}/stat").read_text().split()
        out["proc_ticks"] = int(fields[13]) + int(fields[14])
        out["threads"] = int(fields[19])
    except (OSError, ValueError, IndexError):
        return out
    try:
        for line in Path(f"/proc/{pid}/status").read_text().splitlines():
            if line.startswith("VmRSS:"):
                out["rss_kib"] = int(line.split()[1])
                break
    except (OSError, ValueError):
        pass
    try:
        for line in Path(f"/proc/{pid}/io").read_text().splitlines():
            key, value = line.split(":", 1)
            if key in ("rchar", "wchar", "read_bytes", "write_bytes"):
                out[key] = int(value.strip())
    except (OSError, ValueError):
        pass
    return out


def total_ticks():
    try:
        return sum(int(x) for x in Path("/proc/stat").read_text().splitlines()[0].split()[1:])
    except (OSError, ValueError):
        return 0


def disk_sample(device):
    try:
        for line in Path("/proc/diskstats").read_text().splitlines():
            fields = line.split()
            if len(fields) >= 10 and fields[2] == device:
                return {"device": device, "sectors_read": int(fields[5]),
                        "sectors_written": int(fields[9])}
    except (OSError, ValueError):
        pass
    return {"device": device}


def gpu_sample(indices):
    try:
        raw = subprocess.check_output(
            ["nvidia-smi", "-i", ",".join(indices),
             "--query-gpu=timestamp,index,utilization.gpu,memory.used,power.draw",
             "--format=csv,noheader,nounits"], stderr=subprocess.STDOUT,
            text=True, timeout=10)
        rows = []
        for line in raw.splitlines():
            fields = [x.strip() for x in line.split(",")]
            if len(fields) >= 5:
                rows.append({"timestamp": fields[0], "index": int(fields[1]),
                             "utilization_gpu": fields[2], "memory_used_mib": fields[3],
                             "power_w": fields[4]})
        return {"ok": True, "gpus": rows}
    except Exception as exc:  # noqa: BLE001
        return {"ok": False, "error": repr(exc)}


def filesystem_sample(path):
    try:
        stat = os.statvfs(path)
        return {"free_bytes": stat.f_bavail * stat.f_frsize,
                "available_bytes": stat.f_bavail * stat.f_frsize,
                "total_bytes": stat.f_blocks * stat.f_frsize}
    except OSError as exc:
        return {"error": repr(exc)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--run-dir", required=True)
    ap.add_argument("--pid-file", required=True)
    ap.add_argument("--device", default="nvme0n1")
    ap.add_argument("--gpus", default="0,1,2,3,4")
    ap.add_argument("--interval", type=float, default=1.0)
    ap.add_argument("--max-seconds", type=float, default=21600.0)
    ap.add_argument("--suffix", default="", help="输出文件后缀，便于替换监控实例")
    args = ap.parse_args()
    run = Path(args.run_dir)
    samples = run / ("resource-monitor%s.jsonl" % args.suffix)
    events = run / ("event-monitor%s.jsonl" % args.suffix)
    summary_path = run / ("resource-monitor-summary%s.json" % args.suffix)
    log_offsets = {}
    previous_proc_ticks = None
    previous_total = None
    previous_disk = None
    start = time.monotonic()
    counts = {}
    while time.monotonic() - start < args.max_seconds:
        pid = read_pid(args.pid_file)
        now = time.time()
        proc = proc_sample(pid)
        total = total_ticks()
        if previous_proc_ticks is not None and previous_total and proc.get("proc_ticks") is not None:
            proc_delta = proc["proc_ticks"] - previous_proc_ticks
            total_delta = total - previous_total
            if total_delta > 0:
                proc["cpu_percent_all_cores"] = round(100.0 * proc_delta / total_delta * os.cpu_count(), 2)
        previous_proc_ticks, previous_total = proc.get("proc_ticks"), total
        disk = disk_sample(args.device)
        if previous_disk and disk.get("sectors_read") is not None:
            dt = max(args.interval, 0.001)
            disk["read_mib_s"] = round((disk["sectors_read"] - previous_disk.get("sectors_read", 0)) * 512 / dt / 1048576, 3)
            disk["write_mib_s"] = round((disk["sectors_written"] - previous_disk.get("sectors_written", 0)) * 512 / dt / 1048576, 3)
        previous_disk = disk
        row = {"time": now, "elapsed_s": round(time.monotonic() - start, 3),
               "service": proc, "disk": disk,
               "filesystem": filesystem_sample("/mnt/nvme"),
               "gpu": gpu_sample([x.strip() for x in args.gpus.split(",") if x.strip()])}
        with samples.open("a") as out:
            out.write(json.dumps(row, ensure_ascii=False) + "\n")
        for log_path in sorted(run.glob("server*.log")):
            key = str(log_path)
            try:
                size = log_path.stat().st_size
                offset = min(log_offsets.get(key, 0), size)
                with log_path.open("r", errors="replace") as log:
                    log.seek(offset)
                    chunk = log.read()
                    log_offsets[key] = log.tell()
                for line in chunk.splitlines():
                    if EVENT_RE.search(line):
                        kind = EVENT_RE.search(line).group(0)
                        counts[kind] = counts.get(kind, 0) + 1
                        with events.open("a") as event_file:
                            event_file.write(json.dumps({"time": now, "file": log_path.name,
                                                         "kind": kind, "line": line}, ensure_ascii=False) + "\n")
            except OSError:
                pass
        if Path(args.run_dir, "STOP_MONITOR").exists():
            break
        if not pid and Path(args.pid_file).exists() and time.monotonic() - start > 10:
            break
        time.sleep(args.interval)
    summary = {"started": start, "ended": time.time(), "event_counts": counts,
               "pid_file": args.pid_file, "device": args.device, "gpus": args.gpus,
               "samples": str(samples), "events": str(events)}
    summary_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
