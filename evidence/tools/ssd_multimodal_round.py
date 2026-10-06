#!/usr/bin/env python3
"""多模态三场景一轮：起服务 → write 阶段 → 停服 → 再起 → hit 阶段（重启命中）。
历史文件强制落在本轮的 run-dir，绝不覆盖 build-ssd 里的旧证据（计划 §17.2 要求）。
用法：SSD_RUN=<run根> SSD_LIB=<库> python 测试/ssd_multimodal_round.py --tag <tag>
"""
import argparse, json, os, subprocess, sys, time
from pathlib import Path

ROOT = Path('/mnt/nvme/LLM/0925')
sys.path.insert(0, str(ROOT / '测试'))
import ssd_write_acceptance as acc

def wait_up(logfile, server, deadline_seconds=300):
    deadline = time.monotonic() + deadline_seconds
    while 'Uvicorn running on' not in acc.log_text(logfile):
        if server.poll() is not None:
            raise RuntimeError('服务退出 %d: %s' % (server.returncode, acc.log_text(logfile)[-4000:]))
        if time.monotonic() > deadline:
            raise RuntimeError('启动等待超时')
        time.sleep(1)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--tag', required=True)
    args = ap.parse_args()
    acc.idle_check()
    out = acc.RUN / args.tag
    out.mkdir(exist_ok=False)
    env = acc.environment()
    os.environ.update(env)
    cmd = acc.server_cmd(out / 'cache', 4)
    acc.dump(out / 'command.json', cmd)
    history = out / 'mm-history.json'
    results = {}
    log1 = out / 'server-write.log'
    with log1.open('x') as log:
        server = subprocess.Popen(cmd, cwd=acc.REPO, env=env, stdout=log, stderr=subprocess.STDOUT)
    (out / 'server-write.pid').write_text(str(server.pid) + '\n')
    try:
        wait_up(log1, server)
        write = subprocess.run([sys.executable, '-B', str(ROOT / '测试' / 'ssd_multimodal_3scenes.py'),
            '--phase', 'write', '--history', str(history)], capture_output=True, text=True, env=env)
        (out / 'mm-write.log').write_text(write.stdout + write.stderr)
        results['write_ok'] = write.returncode == 0
    finally:
        acc.stop_server(server)
    log2 = out / 'server-hit.log'
    with log2.open('x') as log:
        server = subprocess.Popen(cmd, cwd=acc.REPO, env=env, stdout=log, stderr=subprocess.STDOUT)
    (out / 'server-hit.pid').write_text(str(server.pid) + '\n')
    try:
        wait_up(log2, server)
        hit = subprocess.run([sys.executable, '-B', str(ROOT / '测试' / 'ssd_multimodal_3scenes.py'),
            '--phase', 'hit', '--history', str(history)], capture_output=True, text=True, env=env)
        (out / 'mm-hit.log').write_text(hit.stdout + hit.stderr)
        results['hit_ok'] = hit.returncode == 0
        results['hit_cached'] = [int(x) for x in __import__('re').findall(r'cached=(\d+)', hit.stdout)]
    finally:
        acc.stop_server(server)
    acc.dump(out / 'multimodal.json', results)
    print(json.dumps(results, ensure_ascii=False), flush=True)
    return 0 if results.get('write_ok') and results.get('hit_ok') else 1

if __name__ == '__main__':
    sys.exit(main())
