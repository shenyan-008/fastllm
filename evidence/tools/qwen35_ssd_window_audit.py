#!/usr/bin/env python3
"""Audit all five GPU samples and the first restart request's CUDA timeline.

Reads an existing run only; never loads a model or warms a cache.
"""
import argparse
import csv
import datetime
import json
import sqlite3
from pathlib import Path


def sample_windows(path, requests):
    samples, group = [], []
    with path.open() as stream:
        for row in csv.reader(stream):
            if len(row) != 4:
                raise ValueError("invalid GPU sample: " + repr(row))
            stamp, device, busy, _ = [value.strip() for value in row]
            group.append((datetime.datetime.strptime(
                stamp, "%Y/%m/%d %H:%M:%S.%f").timestamp(), int(device), int(busy)))
            if len(group) == 5:
                if {value[1] for value in group} != {5, 6, 7, 8, 9}:
                    raise ValueError("sample does not include all five GPUs")
                samples.append((sum(value[0] for value in group) / 5,
                                all(value[2] == 0 for value in group)))
                group = []
    if not samples:
        raise ValueError("no complete GPU samples")
    result = {}
    for role, data in requests.items():
        result[role] = {}
        for request in data["requests"]:
            selected = [(stamp, zero) for stamp, zero in samples
                        if request["start_epoch"] <= stamp <= request["end_epoch"]]
            begin, previous, longest = None, None, 0.0
            for stamp, zero in selected:
                if not zero or (previous is not None and stamp - previous > 0.3):
                    begin = None
                if zero:
                    if begin is None:
                        begin = stamp
                    longest = max(longest, stamp - begin)
                previous = stamp
            result[role][request["name"]] = {
                "max_zero_busy_seconds": longest, "sample_count": len(selected)}
    return result


def longest_gap(db, tables, begin, end):
    intervals = []
    for table in tables:
        intervals.extend(db.execute(
            'SELECT start,end FROM "' + table + '" WHERE end>? AND start<?',
            (begin, end)).fetchall())
    if not intervals:
        raise ValueError("CUDA trace has no activities in the request")
    position, longest, gap_start = begin, 0, begin
    for start, finish in sorted(intervals):
        start, finish = max(start, begin), min(finish, end)
        if start - position > longest:
            longest, gap_start = start - position, position
        position = max(position, finish)
    if end - position > longest:
        longest, gap_start = end - position, position
    return {"max_idle_seconds": longest / 1e9,
            "longest_gap_request_start_seconds": (gap_start - begin) / 1e9,
            "first_activity_seconds": max(0, min(start for start, _ in intervals) - begin) / 1e9,
            "interval_count": len(intervals)}


def summarize(run):
    verdict = json.loads((run / "verdict.json").read_text())
    manifest = json.loads((run / "manifest.json").read_text())
    requests = {role: json.loads((run / role / "result.json").read_text())
                for role in ("off", "on", "restart")}
    windows = sample_windows(run / "gpu-all5.log.txt", requests)
    restart = requests["restart"]
    first = next(row for row in restart["requests"] if row["name"] == "restart-first")
    capture = restart["cuda_timeline"]
    begin_ns = first.get("start_monotonic_ns", capture["start_monotonic_ns"])
    end_ns = first.get("end_monotonic_ns", capture["stop_monotonic_ns"])
    database = (run / "restart/cuda-timeline.sqlite").resolve()
    with sqlite3.connect(database.as_uri() + "?mode=ro", uri=True) as db:
        session = db.execute("SELECT systemClockNs FROM TARGET_INFO_SESSION_START_TIME").fetchone()[0]
        begin, end = begin_ns - session, end_ns - session
        if not 0 <= begin < end:
            raise ValueError("invalid request / CUDA session clock alignment")
        kernel = longest_gap(db, ["CUPTI_ACTIVITY_KIND_KERNEL"], begin, end)
        activity = longest_gap(db, ["CUPTI_ACTIVITY_KIND_KERNEL",
                                  "CUPTI_ACTIVITY_KIND_MEMCPY",
                                  "CUPTI_ACTIVITY_KIND_MEMSET"], begin, end)
    sample = windows["restart"]["restart-first"]
    return {"run": run.name, "head": manifest["head"],
            "library_sha256": manifest["library_sha256"],
            "all_pass": verdict["all_pass"],
            "failed_gates": {key: value for key, value in verdict.get("gates", {}).items() if not value},
            "historical_window_seconds": 3.940,
            "all_five_zero_utilization_sample_seconds": sample["max_zero_busy_seconds"],
            "all_five_sample_count": sample["sample_count"],
            "all_five_request_windows": windows,
            "cuda_no_kernel": kernel, "cuda_no_kernel_or_transfer": activity,
            "restart_ttft_seconds": first["ttft_seconds"],
            "restart_seconds": first["seconds"],
            "restart_cached_tokens": first["statistics"]["cached_input_tokens"],
            "timeline_clock": {"session_monotonic_ns": session,
                               "request_start_ns": begin, "request_end_ns": end,
                               "direct_request_monotonic": "start_monotonic_ns" in first},
            "measurement_limitation": "Utilization sampling and CUDA activity gaps have different resolutions; profiling may affect timing."}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    summary = summarize(args.run.resolve())
    with args.output.open("x") as stream:
        json.dump(summary, stream, ensure_ascii=False, indent=2)
    print(json.dumps(summary, ensure_ascii=False, indent=2))
