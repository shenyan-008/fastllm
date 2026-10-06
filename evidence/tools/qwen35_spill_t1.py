#!/usr/bin/env python3
"""Bounded GPU spill probe, using the existing acceptance runner's setup.

Every invocation requires a fresh run directory. A/B/A forces reclamation
with an explicit small page pool; it never fills the machine's VRAM/RAM.
"""
import argparse
import http.client
import importlib.util
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import time


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--run-dir', type=Path, required=True)
    parser.add_argument('--tokens', type=int, default=8192)
    parser.add_argument('--prompt-tokens', type=int, default=5120)
    parser.add_argument('--port', type=int, default=18080)
    args = parser.parse_args()
    if not 2048 <= args.tokens <= 16384:
        parser.error('T1 page pool must be between 2048 and 16384 tokens')
    if not 0 < args.prompt_tokens < args.tokens * 4 // 5:
        parser.error('each prompt must fit below the scheduler 80% limit')
    repo = Path(__file__).resolve().parents[2]
    rd = args.run_dir.resolve()
    rd.mkdir(parents=True, exist_ok=False)
    spec = importlib.util.spec_from_file_location('spill_acceptance',
                                                repo / 'evidence/tools/ssd_write_acceptance.py')
    acceptance = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(acceptance)
    lib = repo / 'build-rewrite/tools/ftllm/libfastllm_tools.so'
    acceptance.configure_paths(repo=repo, library=lib, run_dir=rd)
    acceptance.GPU_GROUP = '1'
    acceptance.PORT = args.port
    acceptance.idle_check()
    env = acceptance.environment()
    env.update({'FASTLLM_PREFIX_CACHE_L2_HOST_KV': '1',
                'FASTLLM_PREFIX_CACHE_SPILL_STATS': '1',
                'FASTLLM_PREFIX_CACHE_L2_HOST_KV_MB': '512'})
    for name in ('tmp', 'cuda-cache', 'xdg-cache', 'triton-cache'):
        (rd / name).mkdir()
    cmd = acceptance.server_cmd(rd / 'cache', 4)
    cmd[cmd.index('--prefix_cache_restore_policy') + 1] = 'never'
    cmd += ['--tokens', str(args.tokens)]
    manifest = {'command': cmd, 'library_sha256': acceptance.sha256_file(lib),
                'head': acceptance._git_output(repo, 'rev-parse', 'HEAD'),
                'token_pool': args.tokens, 'prompt_target': args.prompt_tokens,
                'tier': 'T1', 'T0_applicable': False,
                'reason': 'store-only probes do not execute model paged KV/CUDA',
                'env': {k: v for k, v in env.items()
                        if k.startswith(('FASTLLM_', 'CUDA_', 'PYTHON'))}}
    (rd / 'manifest.json').write_text(json.dumps(manifest, indent=2))
    from transformers import AutoTokenizer
    tokenizer = AutoTokenizer.from_pretrained(acceptance.MODEL, local_files_only=True)
    raw = (repo.parent / '测试/prompt.txt').read_bytes()
    try:
        source = raw.decode('utf-8')
    except UnicodeDecodeError:
        source = raw.decode('gbk')
    bodies = []
    for variant in (0, 1):
        body, expected = acceptance.request_body(tokenizer, source, 1006,
                                                  args.prompt_tokens, variant=variant)
        body['max_tokens'] = 8
        bodies.append(body)
        (rd / ('body-%d.json' % variant)).write_text(json.dumps(body, ensure_ascii=False))
        print('prepared variant=%d prompt_tokens=%d' % (variant, expected), flush=True)
    server = None
    sampler = None
    verdict = {'requests': [], 'completed': False, 'all_pass': False}
    logfile = rd / 'server.log.txt'
    try:
        with logfile.open('x') as handle:
            server = subprocess.Popen(cmd, cwd=repo, env=env, stdout=handle,
                                      stderr=subprocess.STDOUT, start_new_session=True)
        (rd / 'server.pid').write_text(str(server.pid) + '\n')
        print('server_pid=%d' % server.pid, flush=True)
        deadline = time.monotonic() + 240
        while 'Uvicorn running on' not in logfile.read_text(errors='replace'):
            if server.poll() is not None:
                raise RuntimeError('startup exited %d' % server.returncode)
            if time.monotonic() >= deadline:
                raise RuntimeError('startup timeout')
            time.sleep(1)
        acceptance.verify_loaded_library(server.pid, lib, server, [rd / 'loaded-library.json'])
        registrations = re.findall(r'hook_registrations=(\d+)', logfile.read_text(errors='replace'))
        if not registrations or max(map(int, registrations)) == 0:
            raise RuntimeError('no spill hooks registered after warmup; stop before requests')
        with (rd / 'gpu-samples.log.txt').open('x') as handle:
            sampler = subprocess.Popen(['nvidia-smi', '-i', '5,6,7,8',
                '--query-gpu=timestamp,index,utilization.gpu,memory.used',
                '--format=csv,noheader,nounits', '-lms', '100'],
                stdout=handle, stderr=subprocess.STDOUT)
        request_deadline = time.monotonic() + 120
        for name, body in [('A', bodies[0]), ('B', bodies[1]), ('A-revisit', bodies[0])]:
            if time.monotonic() >= request_deadline:
                raise RuntimeError('T1 request budget exceeded')
            start = time.time()
            conn = http.client.HTTPConnection('127.0.0.1', args.port,
                                             timeout=min(45, request_deadline - time.monotonic()))
            try:
                conn.request('POST', '/v1/chat/completions',
                             body=json.dumps(body, ensure_ascii=False).encode(),
                             headers={'Content-Type': 'application/json'})
                response = conn.getresponse()
                payload = response.read()
                record = {'name': name, 'start_epoch': start, 'end_epoch': time.time(),
                          'status': response.status, 'seconds': time.time() - start,
                          'response': json.loads(payload)}
            finally:
                conn.close()
            verdict['requests'].append(record)
            (rd / ('response-%s.json' % name)).write_text(json.dumps(record, ensure_ascii=False, indent=2))
            print(json.dumps({k: record[k] for k in ('name', 'status', 'seconds')}), flush=True)
            if record['status'] != 200:
                raise RuntimeError('HTTP request failed')
            # Wait only in the probe between requests, never inside inference.
            time.sleep(2)
        time.sleep(2)
        verdict['completed'] = True
    except Exception as exc:
        verdict['error'] = repr(exc)
        print('probe failure: %r' % exc, flush=True)
    finally:
        if sampler is not None:
            sampler.terminate()
            sampler.wait(timeout=10)
        if server is not None and server.poll() is None:
            server.send_signal(signal.SIGTERM)
            try:
                server.wait(timeout=45)
            except subprocess.TimeoutExpired:
                verdict['shutdown_timeout'] = True
                print('server did not stop after SIGTERM; pid=%d' % server.pid, flush=True)
        text = logfile.read_text(errors='replace') if logfile.exists() else ''
        rows = re.findall(r'\[PrefixCache\] spill stats: ([^\n]+)', text)
        counters = {}
        for row in rows:
            for key, value in re.findall(r'(\w+)=(\d+)', row):
                counters[key] = max(counters.get(key, 0), int(value))
        verdict['counters_max'] = counters
        verdict['spill_restore_lines'] = text.count('[PrefixCache] spill restore:')
        verdict['kv_pool_lines'] = [line for line in text.splitlines()
                                   if 'KV Cache Token limit:' in line]
        verdict['server_exit_code'] = server.poll() if server is not None else None
        verdict['all_pass'] = (verdict['completed']
            and counters.get('on_record_page', 0) > 0
            and counters.get('spill_success_pages', 0) > 0
            and counters.get('restore_hit_pages', 0) > 0
            and verdict['spill_restore_lines'] > 0
            and verdict['server_exit_code'] in (0, -signal.SIGTERM))
        (rd / 'verdict.json').write_text(json.dumps(verdict, ensure_ascii=False, indent=2))
        print('verdict=' + json.dumps({k: v for k, v in verdict.items() if k != 'requests'},
                                     ensure_ascii=False), flush=True)
    return 0 if verdict['all_pass'] else 1


if __name__ == '__main__':
    raise SystemExit(main())
