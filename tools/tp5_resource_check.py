"""Read-only CPU/GPU admission snapshot for the isolated TP5 task.

Exit 0 means READY at the sampled instant; 3 means WAIT; 2 means UNKNOWN.
This does not reserve devices, change processes, allocate CUDA buffers or
prove GPU-direct transport. Recheck immediately before actual resource use.
"""

import argparse
import csv
import io
import json
from pathlib import Path
import subprocess
import time


def cpu_counters():
    values = [int(x) for x in Path('/proc/stat').read_text().splitlines()[0].split()[1:9]]
    if len(values) != 8:
        raise RuntimeError('Incomplete CPU counters')
    return sum(values), values[3] + values[4]


def query_nvidia(fields, selected, apps=False):
    flag = '--query-compute-apps=' if apps else '--query-gpu='
    result = subprocess.run(
        ['nvidia-smi', flag + fields, '--format=csv,noheader,nounits', '--id=' + ','.join(str(x) for x in selected)],
        capture_output=True, text=True, timeout=10, check=False,
    )
    if result.returncode != 0:
        raise RuntimeError('GPU state query failed: ' + (result.stderr or result.stdout).strip())
    return [row for row in csv.reader(io.StringIO(result.stdout)) if row]


def gpu_ids(value):
    try:
        result = [int(x.strip()) for x in value.split(',')]
    except ValueError as exc:
        raise argparse.ArgumentTypeError('Use comma-separated GPU IDs') from exc
    if not result or any(x < 0 or x > 9 for x in result) or len(set(result)) != len(result):
        raise argparse.ArgumentTypeError('GPU IDs must be unique and in 0..9')
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--gpus', type=gpu_ids, help='Only these devices gate the operation')
    parser.add_argument('--cpu-only', action='store_true', help='CPU snapshot; no GPU command')
    args = parser.parse_args()
    if args.cpu_only == bool(args.gpus):
        parser.error('Select --cpu-only or --gpus')
    report = {'read_only': True, 'snapshot_only': True, 'cpu_limit_percent': 50, 'required_gpus': args.gpus or []}
    try:
        before = cpu_counters()
        time.sleep(1)
        after = cpu_counters()
        total = after[0] - before[0]
        if total <= 0:
            raise RuntimeError('CPU counters did not advance')
        busy = total - (after[1] - before[1])
        report['cpu_busy_percent'] = round(busy * 100 / total, 2)
        reasons = []
        if busy * 100 > total * 50:
            reasons.append('CPU_BUSY_ABOVE_50_PERCENT')
        if args.gpus:
            all_gpus = {}
            for row in query_nvidia('index,uuid,memory.used,utilization.gpu', args.gpus):
                if len(row) != 4:
                    raise RuntimeError('Incomplete GPU row')
                try:
                    all_gpus[int(row[0])] = {'uuid': row[1].strip(), 'memory_mib': int(row[2]), 'utilization_percent': int(row[3])}
                except ValueError as exc:
                    raise RuntimeError('Unknown GPU memory or utilization') from exc
            missing = set(args.gpus) - set(all_gpus)
            if missing:
                raise RuntimeError('Required GPU IDs missing: ' + str(sorted(missing)))
            selected_uuid = {all_gpus[x]['uuid']: x for x in args.gpus}
            processes = {x: [] for x in args.gpus}
            for row in query_nvidia('gpu_uuid,pid', args.gpus, apps=True):
                if len(row) != 2:
                    raise RuntimeError('Incomplete GPU process row')
                if row[0].strip() in selected_uuid:
                    processes[selected_uuid[row[0].strip()]].append(int(row[1].strip()))
            report['gpus'] = []
            for gpu_id in args.gpus:
                state = all_gpus[gpu_id]
                report['gpus'].append({'index': gpu_id, **state, 'compute_pids': processes[gpu_id]})
                if processes[gpu_id] or state['memory_mib'] != 0 or state['utilization_percent'] != 0:
                    reasons.append('GPU_' + str(gpu_id) + '_IN_USE')
        report['status'] = 'WAIT' if reasons else 'READY'
        report['reasons'] = reasons
        print(json.dumps(report, ensure_ascii=False, sort_keys=True))
        return 3 if reasons else 0
    except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired) as exc:
        report['status'] = 'UNKNOWN'
        report['error'] = str(exc)
        print(json.dumps(report, ensure_ascii=False, sort_keys=True))
        return 2


if __name__ == '__main__':
    raise SystemExit(main())
