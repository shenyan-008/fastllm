#!/usr/bin/env python3
"""隔离服务的 16K/32K SSD 吞吐对照；所有产物位于显式项目内目录。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import socket
import subprocess
import sys
import time
import urllib.request

ROOT = Path('/mnt/nvme/LLM/0925')
REPO = ROOT / 'fastllm'
MODEL = '/mnt/nvme/Qwen/Qwen3.8-27B-FP8'
DRAFT = '/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2'
BIN = '/home/sy/miniconda3/envs/fastllm5/bin/ftllm'
# 路径可用环境变量覆盖，默认行为与原来完全一致（便于对隔离 worktree 验收）。
RUN = Path(os.environ.get('SSD_RUN', str(REPO / 'build-ssd/ssd-throughput-20260928')))
LIB = Path(os.environ.get('SSD_LIB', str(REPO / 'build-ssd/tools/ftllm/libfastllm_tools.so')))
TOOLS = LIB.parent.parent          # .../<build>/tools，PYTHONPATH 用
PORT = int(os.environ.get('SSD_PORT', '8080'))          # 两组并行时用不同端口（如 8081）
URL = 'http://127.0.0.1:%d/v1/chat/completions' % PORT


def dump(path, data):
    with path.open('x') as f:
        json.dump(data, f, ensure_ascii=False, indent=2)


def log_text(path):
    return path.read_text(errors='replace') if path.exists() else ''


def inspect_log(text):
    enqueued = re.findall(r'enqueue: tokens=(\d+) checkpoint=yes', text)
    commits = re.findall(r'\[Prefix SSD\] (?:committed|commit-submitted): tokens=(\d+) key=([a-f0-9]+)', text)
    skipped = re.findall(r'\[Prefix SSD\] write_skipped: ([^\n]+)', text)
    return {
        'enqueued': len(enqueued),
        'committed': len(commits),
        'lengths': [int(n) for n, _ in commits],
        'keys': [key for _, key in commits],
        'write_skipped': skipped,
        'capture_skipped': re.findall(r'capture skipped: ([^\n]+)', text),
        'already_present': text.count('[Prefix SSD] already_present:'),
    }


def idle_check():
    # 只检查本组要用的端口：两组并行时各组用不同端口，互不干扰。
    with socket.socket() as s:
        if s.connect_ex(('127.0.0.1', PORT)) == 0:
            raise RuntimeError('%d 已被占用，拒绝启动' % PORT)


def stop_server(server):
    if server.poll() is None:
        server.send_signal(signal.SIGTERM)
        try:
            server.wait(timeout=60)
        except subprocess.TimeoutExpired:
            # 不强杀；保留进程与证据供诊断，不把未排空称作成功。
            raise RuntimeError(f'服务优雅退出超时，未强杀，PID={server.pid}')
    return server.returncode


GPU_GROUP = os.environ.get('SSD_GPU_GROUP', '0')      # 0 -> 0-4, 1 -> 5-9
HASH_MODE = os.environ.get('SSD_HASH_MODE', '')        # 空=库默认；inline/pool1/pool4
CPU_SAMPLE = os.environ.get('SSD_CPU_SAMPLE', '0') == '1'


INTERVAL = int(os.environ.get('SSD_INTERVAL', '2048'))
LONG_OUTPUT = os.environ.get('SSD_LONG_OUTPUT', '0') == '1'
MAX_TOKENS = int(os.environ.get('SSD_MAX_TOKENS', '128'))


def environment():
    env = os.environ.copy()
    env.update({
        'CUDA_VISIBLE_DEVICES': '0,1,2,3,4' if GPU_GROUP == '0' else '5,6,7,8,9',
        'CUDA_DEVICE_ORDER': 'PCI_BUS_ID',
        'PYTHONPATH': str(TOOLS) + ':/home/sy/miniconda3/envs/fastllm5/lib/python3.10/site-packages',
        'PYTHONUNBUFFERED': '1', 'PYTHONDONTWRITEBYTECODE': '1',
        'FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS': '1', 'FT_TOOLCALL_COMPAT_MODE': '1',
        'FASTLLM_ACTIVATE_NUMA': 'ON', 'FASTLLM_NUMA_THREADS': '27',
        'FASTLLM_DFLASH_DRAFT_DEVICE': '4', 'FASTLLM_CUDA_DFLASH_TP_BACKBONE': 'force',
        'FASTLLM_MULTIMODAL_PREFIX_CACHE': '1', 'FASTLLM_CUDA_SERVING_WARMUP': '1',
        'FASTLLM_PREFIX_CACHE_CHECKPOINT_INTERVAL': str(INTERVAL),
        'FASTLLM_PREFIX_CACHE_CHECKPOINT_JOBS': '8',
        'FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB': '2048',
        'TMPDIR': str(RUN / 'tmp'), 'CUDA_CACHE_PATH': str(RUN / 'cuda-cache'),
        'XDG_CACHE_HOME': str(RUN / 'xdg-cache'),
        'TRITON_CACHE_DIR': str(RUN / 'triton-cache'),
        'HF_HUB_OFFLINE': '1', 'TRANSFORMERS_OFFLINE': '1',
    })
    if HASH_MODE:
        env['FASTLLM_PREFIX_CACHE_HASH_MODE'] = HASH_MODE
    return env


def server_cmd(cache, storage_version=3):
    cmd = [BIN, 'server', MODEL, '--tp', '0,1,2,3', '--gpu_mem_ratio', '0.96',
        '--kv_cache_dtype', 'fp8_e4m3', '--prefix_cache', 'true',
        '--prefix_cache_dir', str(cache), '--prefix_cache_disk_gb', '64',
        '--prefix_cache_restore_policy', 'always',
        '--prefix_cache_checkpoint_interval', str(INTERVAL), '--prefix_cache_checkpoint_jobs', '8',
        '--prefix_cache_host_limit_mb', '2048', '--speculative_algorithm', 'dflash',
        '--speculative_draft_model_path', DRAFT, '--image_embedding_cache', '2g',
        '--max_batch', '8', '--model_name', 'Qwen3.8-27B-FP8', '--low_gpu_mem',
        '--host', '0.0.0.0', '--port', str(PORT)]
    if storage_version == 4:
        # v4 需要显式请求；库必须声明 WRITE_V4，否则 Python 侧会 fail closed。
        cmd += ['--prefix_cache_storage_version', '4']
    return cmd


def request_body(tokenizer, source, round_id, limit, variant=0, same_prefix=False):
    # 全局共同前缀只限聊天模板；首个用户 block 区分轮次和长度，防止 RAM/SSD 命中污染。
    lane = round_id if same_prefix else round_id * 100 + variant
    prefix = f'SSD-吞吐验收-轮次{lane}-长度{limit}。请阅读以下资料，最后只回答收到。\n'
    suffix = ('\n资料结束。请用约 400 字详细总结全文要点，不要只回答收到。'
              if LONG_OUTPUT else '\n资料结束。只回答：收到。')
    def build(chars):
        return [{'role': 'user', 'content': prefix + source[:chars] + suffix}]
    def token_count(messages):
        encoded = tokenizer.apply_chat_template(messages, tokenize=True,
            add_generation_prompt=True, enable_thinking=False)
        # transformers returns BatchEncoding here; len(BatchEncoding)==2
        # counts fields, not token IDs.
        return len(encoded['input_ids']) if hasattr(encoded, 'keys') else len(encoded)
    # 只编码一个有界样本校准字符/token比例；不要对 15.9 MB 源文本做多轮二分编码。
    sample_chars = min(len(source), 60000)
    sample_tokens = token_count(build(sample_chars))
    target = limit - 256
    chars = min(len(source), max(1, int(sample_chars * target / sample_tokens)))
    messages = build(chars)
    n = token_count(messages)
    return {'model': 'Qwen3.8-27B-FP8', 'messages': messages,
        'temperature': 0, 'max_tokens': MAX_TOKENS, 'stream': False}, n


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--tag', required=True)
    ap.add_argument('--rounds', type=int, default=3)
    ap.add_argument('--sizes', type=int, nargs='+', default=[16384, 32768])
    ap.add_argument('--max-tokens', type=int, default=128,
        help='每个请求的生成上限（默认 128；测解码/DFlash 时给大值，如 512）')
    ap.add_argument('--interval', type=int, default=2048,
        help='检查点间隔（默认 2048；真 interval4096 场景给 4096）')
    ap.add_argument('--requests-per-size', type=int, default=1,
        help='每个尺寸在一轮内发几次（三路前缀场景给 3）')
    ap.add_argument('--same-prefix', action='store_true',
        help='三路请求共用同一前缀（验证唯一提交数/持久化去重），默认各自不同前缀')
    ap.add_argument('--long-output', action='store_true',
        help='要求长输出（约 400 字），用于真正测量解码吞吐与 DFlash 接受率')
    ap.add_argument('--shutdown-check', action='store_true',
        help='最后一个响应后立刻发停服信号，验证 native drain 自己排空（不先等完）')
    ap.add_argument('--restart-hit', action='store_true',
        help='请求后重启服务、对同一缓存目录再发同一请求，要求命中（cached_tokens>0）')
    ap.add_argument('--storage-version', type=int, choices=(3, 4), default=3,
        help='3=旧容器格式（默认，行为不变）；4=新 manifest-tree 格式')
    args = ap.parse_args()
    if not re.fullmatch(r'[a-z0-9_-]+', args.tag):
        raise ValueError('tag 只允许小写字母、数字、下划线与横线')
    if any(s not in (16384, 32768) for s in args.sizes):
        raise ValueError('中间测试只允许 16K/32K')
    global MAX_TOKENS, INTERVAL, LONG_OUTPUT
    MAX_TOKENS = args.max_tokens
    INTERVAL = args.interval
    LONG_OUTPUT = args.long_output
    idle_check()
    out = RUN / args.tag
    out.mkdir(exist_ok=False)
    env = environment()
    os.environ.update(env)
    from transformers import AutoTokenizer
    tokenizer = AutoTokenizer.from_pretrained(MODEL, local_files_only=True)
    raw = (ROOT / '测试/prompt.txt').read_bytes()
    try:
        source = raw.decode('utf-8')
    except UnicodeDecodeError:
        source = raw.decode('gbk', errors='strict')
    digest = hashlib.sha256(LIB.read_bytes()).hexdigest()
    dump(out / 'manifest.json', {'gpu_group': GPU_GROUP, 'port': PORT, 'hash_mode': HASH_MODE or 'library-default',
        'cpu_sampled': CPU_SAMPLE, 'library': str(LIB), 'sha256': digest,
        'storage_version': args.storage_version,
        'git_head': subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=REPO, text=True).strip(),
        'sizes': args.sizes, 'rounds': args.rounds, 'env_overrides': {k: v for k, v in env.items()
            if k.startswith(('FASTLLM_', 'CUDA_', 'FT_'))}, 'source_sha256': hashlib.sha256(raw).hexdigest()})
    summaries = []
    for round_id in range(1, args.rounds + 1):
        idle_check()
        rd = out / f'round-{round_id}'
        rd.mkdir()
        requests = []
        for s in args.sizes:
            for variant in range(max(1, args.requests_per_size)):
                requests.append((s, *request_body(tokenizer, source, round_id, s, variant,
                                                  args.same_prefix)))
        for index, (size, body, expected) in enumerate(requests):
            dump(rd / f'request-{size}-{index}.json', body)
        cmd = server_cmd(rd / 'cache', args.storage_version)
        dump(rd / 'command.json', cmd)
        logfile = rd / 'server.log'
        with logfile.open('x') as log:
            server = subprocess.Popen(cmd, cwd=REPO, env=env, stdout=log, stderr=subprocess.STDOUT)
        (rd / 'server.pid').write_text(str(server.pid) + '\n')
        print(f'{args.tag} round={round_id} server_pid={server.pid} starting', flush=True)
        samplers = []
        try:
            deadline = time.monotonic() + 240
            while 'Uvicorn running on' not in log_text(logfile):
                if server.poll() is not None:
                    raise RuntimeError(f'启动退出 {server.returncode}: {log_text(logfile)[-6000:]}')
                if time.monotonic() > deadline:
                    raise RuntimeError('启动等待 240 秒超时')
                time.sleep(1)
            samplers = []
            if CPU_SAMPLE:
                samplers.append(subprocess.Popen(['mpstat', '-P', 'ALL', '1'],
                    stdout=(rd / 'mpstat.log').open('w'), stderr=subprocess.STDOUT))
                samplers.append(subprocess.Popen(['pidstat', '-t', '-p', str(server.pid), '1'],
                    stdout=(rd / 'pidstat.log').open('w'), stderr=subprocess.STDOUT))
            maps = Path(f'/proc/{server.pid}/maps').read_text()
            loaded = [line for line in maps.splitlines() if 'libfastllm_tools.so' in line]
            if not loaded or any(str(LIB) not in line for line in loaded):
                raise RuntimeError('实际加载库不匹配: ' + '\n'.join(loaded))
            (rd / 'loaded-library.txt').write_text('\n'.join(loaded) + '\n')
            for index, (size, body, expected) in enumerate(requests):
                start_offset = logfile.stat().st_size
                start = time.monotonic()
                req = urllib.request.Request(URL, data=json.dumps(body).encode(),
                    headers={'Content-Type': 'application/json'})
                with urllib.request.urlopen(req, timeout=3600) as response:
                    result = json.load(response)
                response_seconds = time.monotonic() - start
                usage = result.get('usage', {})
                tokens = usage.get('prompt_tokens')
                cached = usage.get('prompt_tokens_details', {}).get('cached_tokens', 0)
                if not isinstance(tokens, int) or tokens > size or tokens < size - 512:
                    raise RuntimeError(f'无效 usage={usage}, expected≈{expected}')
                first_of_size = (index % max(1, args.requests_per_size)) == 0
                if not args.restart_hit and not args.same_prefix and first_of_size and cached:
                    raise RuntimeError(f'冷基线不应命中: usage={usage}')
                # 完成 HTTP 响应不代表后台排空。按累计 enqueue/commit 平衡等待。
                drain_deadline = time.monotonic() + 120
                while True:
                    totals = inspect_log(log_text(logfile))
                    failures = sum('reason=checkpoint_queue_limit' not in s and
                        'reason=host_budget' not in s and 'reason=gpu_pin_budget' not in s and
                        'reason=queue_limit' not in s for s in totals['write_skipped'])
                    if totals['enqueued'] == totals['committed'] + totals['already_present'] + failures:
                        break
                    if server.poll() is not None or time.monotonic() > drain_deadline:
                        raise RuntimeError(f'后台未排空: {totals}')
                    time.sleep(0.25)
                elapsed = time.monotonic() - start
                with logfile.open('rb') as f:
                    f.seek(start_offset)
                    segment = f.read().decode(errors='replace')
                stats = inspect_log(segment)
                stats.update(size_limit=size, usage=usage, response_seconds=response_seconds,
                    total_with_drain_seconds=elapsed, expected_tokenizer_tokens=expected)
                dump(rd / f'result-{size}-{index}.json', stats)
                summaries.append({'round': round_id, **stats})
                print(json.dumps({'round': round_id, **stats}, ensure_ascii=False), flush=True)
            if args.shutdown_check:
                # 立刻发停服信号（不等脚本先排空），验证 native drain 自身能否排空。
                started = time.monotonic()
                code = stop_server(server)
                log_now = log_text(logfile)
                timed_out = 'drain timeout' in log_now
                stats = {'round': round_id, 'shutdown_check': True, 'exit_code': code,
                    'drain_timeout': timed_out, 'seconds': time.monotonic() - started,
                    'clean': (code == 0 and not timed_out)}
                dump(rd / 'shutdown.json', stats)
                summaries.append(stats)
                print(json.dumps(stats, ensure_ascii=False), flush=True)
                server = subprocess.Popen(['/bin/true'])   # finally 中 stop_server 幂等
            if args.restart_hit:
                # 重启同一个缓存目录：验证"能从 SSD 命中"而不是靠 RAM。
                code0 = stop_server(server)
                print(f'round={round_id} cold-pass stopped exit={code0}', flush=True)
                hitlog = rd / 'server-hit.log'
                with hitlog.open('x') as log2:
                    server = subprocess.Popen(cmd, cwd=REPO, env=env, stdout=log2, stderr=subprocess.STDOUT)
                (rd / 'server-hit.pid').write_text(str(server.pid) + '\n')
                deadline = time.monotonic() + 240
                while 'Uvicorn running on' not in log_text(hitlog):
                    if server.poll() is not None:
                        raise RuntimeError(f'命中轮启动退出 {server.returncode}')
                    if time.monotonic() > deadline:
                        raise RuntimeError('命中轮启动超时')
                    time.sleep(1)
                for size, body, expected in requests:
                    start = time.monotonic()
                    req = urllib.request.Request(URL, data=json.dumps(body).encode(),
                        headers={'Content-Type': 'application/json'})
                    with urllib.request.urlopen(req, timeout=3600) as response:
                        result = json.load(response)
                    seconds = time.monotonic() - start
                    usage = result.get('usage', {})
                    cached = usage.get('prompt_tokens_details', {}).get('cached_tokens', 0)
                    restored = re.findall(r'restored (\d+)', log_text(hitlog))
                    stats = {'round': round_id, 'restart_hit': True, 'size_limit': size,
                        'usage': usage, 'response_seconds': seconds,
                        'restored': [int(x) for x in restored],
                        'hit_ok': cached > 0}
                    dump(rd / f'hit-{size}.json', stats)
                    summaries.append(stats)
                    print(json.dumps(stats, ensure_ascii=False), flush=True)
        finally:
            for sampler in samplers:
                sampler.terminate()
            for sampler in samplers:
                try: sampler.wait(timeout=10)
                except subprocess.TimeoutExpired: sampler.kill()
            code = stop_server(server)
            print(f'round={round_id} stopped exit={code}', flush=True)
        idle_check()
        auditor = 'ssd_audit_cache_v4.py' if args.storage_version == 4 else 'ssd_audit_cache.py'
        audit = subprocess.run([sys.executable, '-B', str(ROOT / '测试' / auditor), str(rd / 'cache')],
            capture_output=True, text=True)
        (rd / 'audit.log').write_text(audit.stdout + audit.stderr)
        print(audit.stdout, flush=True)
        if audit.returncode:
            raise RuntimeError('独立审计失败')
    dump(out / 'summary.json', summaries)
    print(f'COMPLETE {out}', flush=True)


if __name__ == '__main__':
    main()
