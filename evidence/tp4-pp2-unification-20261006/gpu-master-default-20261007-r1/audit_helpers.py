import csv
import hashlib
import json
import os
import re
import signal
import subprocess
import time
from pathlib import Path

def save(path, value):
    Path(path).write_text(json.dumps(value, ensure_ascii=False, indent=2) + '\n')

def sha(path):
    h = hashlib.sha256()
    with Path(path).open('rb') as f:
        for part in iter(lambda: f.read(1048576), b''):
            h.update(part)
    return h.hexdigest()

def query(kind, fields):
    data = subprocess.check_output(['nvidia-smi', '--query-' + kind + '=' + fields,
            '--format=csv,noheader,nounits'], text=True, timeout=12)
    return list(csv.reader(data.splitlines(), skipinitialspace=True))

def gpu_state():
    cards = [{'index': int(r[0]), 'uuid': r[1].strip(), 'memory_mib': int(r[2]),
              'util_percent': int(r[3]), 'sm_clock_mhz': int(r[4]),
              'memory_clock_mhz': int(r[5]), 'power_w': float(r[6]), 'temperature_c': int(r[7])}
             for r in query('gpu', 'index,uuid,memory.used,utilization.gpu,clocks.sm,clocks.mem,power.draw,temperature.gpu')]
    apps = [{'uuid': r[0].strip(), 'pid': int(r[1])} for r in query('compute-apps', 'gpu_uuid,pid')]
    assert sorted(c['index'] for c in cards) == list(range(10)), 'Incomplete GPU query'
    return {'gpus': cards, 'apps': apps}

def proc(pid):
    try:
        line = Path('/proc', str(pid), 'stat').read_text()
        parts = line[line.rfind(')') + 2:].split()
        return {'pid': int(pid), 'state': parts[0], 'ppid': int(parts[1]), 'start': parts[19]}
    except (OSError, ValueError, IndexError):
        return None

def owned(pid, start, registry):
    rows = {int(p.name): proc(p.name) for p in Path('/proc').iterdir() if p.name.isdigit()}
    root = rows.get(pid)
    if root and root['start'] == start:
        group = {pid}
        while True:
            extra = {p for p, value in rows.items() if value and value['ppid'] in group} - group
            if not extra:
                break
            group.update(extra)
        registry.update({p: rows[p]['start'] for p in group})
    return [p for p, value in rows.items() if value and p in registry
            and value['start'] == registry[p] and value['state'] != 'Z']

def stop_owned(process, start, registry, directory):
    sent = []
    for _ in range(2):
        for pid in owned(process.pid, start, registry):
            current = proc(pid)
            if current and current['start'] == registry[pid]:
                try:
                    os.kill(pid, signal.SIGTERM)
                    sent.append(pid)
                except ProcessLookupError:
                    pass
        for _ in range(30):
            if not owned(process.pid, start, registry):
                break
            time.sleep(.5)
        if not owned(process.pid, start, registry):
            break
    remaining = owned(process.pid, start, registry)
    save(directory / 'cleanup.json', {'sigterm_pids': sorted(set(sent)), 'remaining': remaining})
    if remaining:
        raise RuntimeError('Owned workers failed to exit: ' + str(remaining))
    process.wait(timeout=10)

def extract_prefill(text):
    return [{'input_tokens': int(a), 'seconds': float(b), 'tokens_per_second': float(c)}
            for a, b, c in re.findall(r'\[Prompt\] (\d+) Tokens\. Time: ([\d.]+) s\. Speed: ([\d.]+) tokens / s\.', text)]
