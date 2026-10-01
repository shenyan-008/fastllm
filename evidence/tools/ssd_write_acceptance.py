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
import sqlite3
import subprocess
import sys
import threading
import time
import urllib.request
from datetime import datetime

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


# ===========================================================================
# P3 真机测口径（2026-10-01）：把"真正落盘时刻"作为分母，不再用"已受理"。
#
# 产品在每笔检查点真正持久化之后打印（原生 stdout，可能没有 Python 前缀）：
#   [Prefix SSD] v4-durable: key=<64hex> seq=<n> objects_bytes=<n> \
#       accept_to_durable_ms=<f> wall=YYYY-MM-DDTHH:MM:SS.mmm
# wall = 本机本地时间带毫秒。
#
# 口径说明：
#   · 真实持久化吞吐 = 唯一新增对象字节 / (最后一个 v4-durable 的 wall − 第一个的 wall)。
#     唯一新增对象字节以独立审计 测试/ssd_audit_cache_v4.py 为准；本文件同时给出
#     catalog SUM(objects.bytes) 的 cross-check 数值，两者不一致以审计为准。
#   · 端到端持久化完成时间 = 最后一个 v4-durable 的 wall − 本轮请求开始时刻。
#   · 逐笔持久化耗时 = accept_to_durable_ms 的中位/P95/最大（含样本数）。
#   · 产生节拍 λ = 本轮所有请求耗时之和 / 本轮产生的检查点数（平均口径；逐点产生时刻未采集）。
#   · 旧的"已受理"口径字段一律保留，但明确标注不作门禁（old_acceptance_metrics_gate=false）。
# ===========================================================================
DURABLE_RE = re.compile(
    r'\[Prefix SSD\] v4-durable: key=([0-9a-f]+) seq=(\d+) objects_bytes=(\d+) '
    r'accept_to_durable_ms=([0-9.]+) wall=(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3})')
WATERMARK_FIELDS = ('queued', 'host_credits', 'pool_inflight', 'store_inflight',
                    'd2_pending', 'd2_slots')


def parse_wall_ms(text):
    return datetime.strptime(text, '%Y-%m-%dT%H:%M:%S.%f').timestamp() * 1000.0


def durable_lines(text):
    out = []
    for m in DURABLE_RE.finditer(text):
        out.append({'key': m.group(1), 'seq': int(m.group(2)),
                    'objects_bytes': int(m.group(3)),
                    'accept_to_durable_ms': float(m.group(4)),
                    'wall': m.group(5), 'wall_ms': parse_wall_ms(m.group(5))})
    out.sort(key=lambda item: item['wall_ms'])
    return out


def durable_count(text):
    return len(DURABLE_RE.findall(text))


def wait_for_durable(logfile, server, expected_min, timeout=180.0, settle=3.0):
    """等 v4-durable 行稳定下来再停服，避免把停服排空时间算进分母。

    shutdown_check 场景刻意不调用（那里要保持"响应后立刻发停服信号"的原语义）。
    """
    deadline = time.monotonic() + timeout
    last = -1
    stable_since = None
    while True:
        now = time.monotonic()
        n = durable_count(log_text(logfile))
        if n != last:
            last = n
            stable_since = now
        if server.poll() is not None:
            return n
        if n >= expected_min and stable_since is not None and now - stable_since >= settle:
            return n
        if now > deadline:
            return n
        time.sleep(0.25)


def percentile(values, q):
    if not values:
        return None
    ordered = sorted(values)
    if len(ordered) == 1:
        return ordered[0]
    pos = (len(ordered) - 1) * q
    lo = int(pos)
    hi = min(lo + 1, len(ordered) - 1)
    frac = pos - lo
    return ordered[lo] * (1 - frac) + ordered[hi] * frac


def watermark_peaks(text):
    peaks = {field: None for field in WATERMARK_FIELDS}
    for line in text.splitlines():
        if 'ssd-watermark:' not in line:
            continue
        for field in WATERMARK_FIELDS:
            m = re.search(r'\b%s=(\d+)' % field, line)
            if m:
                value = int(m.group(1))
                peaks[field] = value if peaks[field] is None else max(peaks[field], value)
    return peaks


def read_catalog_object_bytes(cache_dir):
    """cross-check 用：catalog.sqlite3 里 SUM(objects.bytes)。

    **不是**权威值——权威字节数以独立审计为准。读不到就返回 None，绝不因此报错退出。
    """
    db = Path(cache_dir) / 'v4' / 'catalog.sqlite3'
    if not db.is_file():
        return None
    try:
        con = sqlite3.connect('file:%s?mode=ro' % db, uri=True)
        try:
            return int(con.execute('SELECT COALESCE(SUM(bytes),0) FROM objects').fetchone()[0])
        finally:
            con.close()
    except Exception:
        return None


def read_audit_object_bytes(audit_text):
    """从独立审计输出里取权威对象字节总数（"object_bytes": N）。读不到返回 None。"""
    m = re.search(r'"object_bytes":\s*(\d+)', audit_text)
    return int(m.group(1)) if m else None


def durable_summary(text, round_start_ms, totals, cache_dir, catalog_bytes, response_sum,
                    audit_bytes=None):
    lines = durable_lines(text)
    base = {
        'durable_checkpoints': len(lines),
        'unique_bytes_source': 'audit: 测试/ssd_audit_cache_v4.py（权威字节数）',
        'cache_dir': str(cache_dir),
        'watermark_peaks': watermark_peaks(text),
        'old_acceptance_metrics_gate': False,
        'old_acceptance_metrics_note': '响应耗时/committed 只代表“已受理”，不作门禁',
    }
    if not lines:
        base['note'] = ('no durable lines：本轮日志里没有 v4-durable 行（旧库或该场景未产生）；'
                        '新口径字段置空，旧字段仍保留但不作门禁')
        base['durable_window_seconds'] = None
        base['accept_to_durable_ms_median'] = None
        base['accept_to_durable_ms_p95'] = None
        base['accept_to_durable_ms_max'] = None
        base['durable_window_MBps_audit_required'] = True
        base['unique_bytes_audit'] = None
        base['durable_window_MBps_audit'] = None
        base['gate_metric'] = None
        return base
    walls = [item['wall_ms'] for item in lines]
    window_s = (max(walls) - min(walls)) / 1000.0
    accept = [item['accept_to_durable_ms'] for item in lines]
    base.update({
        'durable_first_wall': min(item['wall'] for item in lines),
        'durable_last_wall': max(item['wall'] for item in lines),
        'durable_window_seconds': window_s,
        'durable_e2e_ms_from_round_start': (max(walls) - round_start_ms) if round_start_ms else None,
        'accept_to_durable_ms_n': len(accept),
        'accept_to_durable_ms_median': percentile(accept, 0.5),
        'accept_to_durable_ms_p95': percentile(accept, 0.95),
        'accept_to_durable_ms_max': max(accept),
        'accept_to_durable_ms_sum': sum(accept),
        'objects_bytes_sum_from_durable_lines': sum(item['objects_bytes'] for item in lines),
    })
    if catalog_bytes is not None:
        base['unique_bytes_catalog_crosscheck'] = catalog_bytes
        base['durable_window_MBps_catalog_crosscheck'] = (
            catalog_bytes / 1e6 / window_s) if window_s > 0 else None
        base['durable_window_MBps_note'] = (
            'cross-check 用 catalog SUM(objects.bytes)；门禁必须用独立审计的字节数，'
            '两者不一致以审计为准')
    else:
        base['durable_window_MBps_audit_required'] = True
        base['durable_window_MBps_note'] = (
            'catalog 字节数读不到；请用独立审计输出计算唯一新增字节后除以 durable_window_seconds')
    if audit_bytes is not None:
        base['unique_bytes_audit'] = audit_bytes
        base['durable_window_MBps_audit'] = (audit_bytes / 1e6 / window_s) if window_s > 0 else None
        base['gate_metric'] = 'durable_window_MBps_audit'
    else:
        base['unique_bytes_audit'] = None
        base['durable_window_MBps_audit'] = None
        base['gate_metric'] = None
        base['gate_metric_note'] = '审计输出里没有 object_bytes；门禁字段为空，需用权威审计字节补算'
    enqueued = int(totals.get('enqueued') or 0)
    if response_sum and enqueued:
        base['cadence_lambda_avg_seconds'] = response_sum / enqueued
        base['cadence_lambda_n'] = enqueued
        base['cadence_note'] = ('λ = 本轮所有请求耗时之和 / 本轮产生检查点数（平均口径；'
                                '逐点产生时刻未采集，不能当作逐点间隔分布）')
    return base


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
DISK_GB = float(os.environ.get('SSD_DISK_GB', '64'))     # 小配额可逼产品真实淘汰/压缩
LONG_OUTPUT = os.environ.get('SSD_LONG_OUTPUT', '0') == '1'
MAX_TOKENS = int(os.environ.get('SSD_MAX_TOKENS', '128'))
# 主机预算（MiB）。压小可逼产品走"预算拒绝"分支，用于极端过载压测（D1 决策取证）。
# 0 = **不传给产品**（让产品按可用内存自动取额度，2026-10-01 用户裁定）；>0 = 精确使用该值
HOST_LIMIT_MB = int(os.environ.get('SSD_HOST_LIMIT_MB', '0'))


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
        'TMPDIR': str(RUN / 'tmp'), 'CUDA_CACHE_PATH': str(RUN / 'cuda-cache'),
        'XDG_CACHE_HOME': str(RUN / 'xdg-cache'),
        'TRITON_CACHE_DIR': str(RUN / 'triton-cache'),
        'HF_HUB_OFFLINE': '1', 'TRANSFORMERS_OFFLINE': '1',
    })
    if HOST_LIMIT_MB > 0:
        env['FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB'] = str(HOST_LIMIT_MB)
    if HASH_MODE:
        env['FASTLLM_PREFIX_CACHE_HASH_MODE'] = HASH_MODE
    return env


def server_cmd(cache, storage_version=3):
    cmd = [BIN, 'server', MODEL, '--tp', '0,1,2,3', '--gpu_mem_ratio', '0.96',
        '--kv_cache_dtype', 'fp8_e4m3', '--prefix_cache', 'true',
        '--prefix_cache_dir', str(cache), '--prefix_cache_disk_gb', str(DISK_GB),
        '--prefix_cache_restore_policy', 'always',
        '--prefix_cache_checkpoint_interval', str(INTERVAL), '--prefix_cache_checkpoint_jobs', '8',
        '--speculative_algorithm', 'dflash',
        '--speculative_draft_model_path', DRAFT, '--image_embedding_cache', '2g',
        '--max_batch', '8', '--model_name', 'Qwen3.8-27B-FP8', '--low_gpu_mem',
        '--host', '0.0.0.0', '--port', str(PORT)]
    if HOST_LIMIT_MB > 0:
        cmd += ['--prefix_cache_host_limit_mb', str(HOST_LIMIT_MB)]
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


def run_concurrent_round(logfile, rd, requests, args, summaries, round_id, server):
    """并发档：同时发 len(requests) 个请求；全部返回后做一次整轮排空 + 等落盘稳定。

    口径与串行档一致：吞吐仍用「审计字节 ÷ 落盘窗口」，队列/在途峰值仍从 ssd-watermark 取。
    """
    results = [None] * len(requests)

    def fire(index, item):
        size, body, expected = item
        start = time.monotonic()
        req = urllib.request.Request(URL, data=json.dumps(body).encode(),
            headers={'Content-Type': 'application/json'})
        with urllib.request.urlopen(req, timeout=3600) as response:
            results[index] = {'size': size, 'expected': expected,
                              'response_seconds': time.monotonic() - start,
                              'result': json.load(response)}

    threads = [threading.Thread(target=fire, args=(i, item)) for i, item in enumerate(requests)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    for index, item in enumerate(results):
        if item is None:
            raise RuntimeError(f'并发请求 {index} 无结果')
        usage = item['result'].get('usage', {})
        tokens = usage.get('prompt_tokens')
        cached = usage.get('prompt_tokens_details', {}).get('cached_tokens', 0)
        if not isinstance(tokens, int) or tokens > item['size'] or tokens < item['size'] - 512:
            raise RuntimeError(f'无效 usage={usage}, expected≈{item["expected"]}')
        if not args.restart_hit and not args.same_prefix and cached:
            raise RuntimeError(f'冷基线不应命中: usage={usage}')
        stats = {'round': round_id, 'concurrency': args.concurrency, 'size_limit': item['size'],
                 'usage': usage, 'response_seconds': item['response_seconds'],
                 'expected_tokenizer_tokens': item['expected']}
        dump(rd / f'result-conc-{item["size"]}-{index}.json', stats)
        summaries.append(stats)
        print(json.dumps(stats, ensure_ascii=False), flush=True)
    drain_deadline = time.monotonic() + 600
    while True:
        totals = inspect_log(log_text(logfile))
        failures = sum('reason=checkpoint_queue_limit' not in s and
            'reason=host_budget' not in s and 'reason=gpu_pin_budget' not in s and
            'reason=queue_limit' not in s for s in totals['write_skipped'])
        if totals['enqueued'] == totals['committed'] + totals['already_present'] + failures:
            break
        if server.poll() is not None or time.monotonic() > drain_deadline:
            raise RuntimeError(f'后台未排空(并发): {totals}')
        time.sleep(0.25)
    if not args.shutdown_check:
        wait_for_durable(logfile, server, int(totals.get('committed') or 0))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--tag', required=True)
    ap.add_argument('--rounds', type=int, default=3)
    ap.add_argument('--sizes', type=int, nargs='+', default=[16384, 32768])
    ap.add_argument('--max-tokens', type=int, default=128,
        help='每个请求的生成上限（默认 128；测解码/DFlash 时给大值，如 512）')
    ap.add_argument('--interval', type=int, default=2048,
        help='检查点间隔（默认 2048；真 interval4096 场景给 4096）')
    ap.add_argument('--disk-gb', type=float, default=64.0,
        help='缓存磁盘配额 GB（默认 64；给小值可逼产品真实淘汰/压缩）')
    ap.add_argument('--requests-per-size', type=int, default=1,
        help='每个尺寸在一轮内发几次（三路前缀场景给 3）')
    ap.add_argument('--concurrency', type=int, default=1,
        help='并发档：一轮内同时发 C 个请求（默认 1 = 原串行行为不变）；'
             'C>1 时忽略 --requests-per-size，按 sizes 轮流分配、各自不同前缀')
    ap.add_argument('--same-prefix', action='store_true',
        help='三路请求共用同一前缀（验证唯一提交数/持久化去重），默认各自不同前缀')
    ap.add_argument('--long-output', action='store_true',
        help='要求长输出（约 400 字），用于真正测量解码吞吐与 DFlash 接受率')
    ap.add_argument('--shutdown-check', action='store_true',
        help='最后一个响应后立刻发停服信号，验证 native drain 自己排空（不先等完）')
    ap.add_argument('--kill9-check', action='store_true',
        help='强杀演练：响应返回后再等 --kill9-delay 秒直接 SIGKILL（不给收尾机会）；'
             '不等排空/落盘，随后照常审计缓存。可与 --restart-hit 同用验证已提交数据可恢复。'
             '（仅与默认 --concurrency 1 搭配）')
    ap.add_argument('--kill9-delay', type=float, default=0.5,
        help='强杀前等待秒数（默认 0.5；此时后台通常仍在写盘）')
    ap.add_argument('--kill9-after-commits', type=int, default=0,
        help='>0 时改为"日志出现第 K 条 commit-submitted 就立刻 SIGKILL"（真正写入途中杀；'
             '请求本身会失败，属预期）')
    ap.add_argument('--restart-hit', action='store_true',
        help='请求后重启服务、对同一缓存目录再发同一请求，要求命中（cached_tokens>0）')
    ap.add_argument('--storage-version', type=int, choices=(3, 4), default=3,
        help='3=旧容器格式（默认，行为不变）；4=新 manifest-tree 格式')
    ap.add_argument('--host-limit-mb', type=int, default=None,
        help='覆盖主机预算 MiB（默认 2048）；压小用于极端过载压测，逼出预算拒绝分支')
    args = ap.parse_args()
    if not re.fullmatch(r'[a-z0-9_-]+', args.tag):
        raise ValueError('tag 只允许小写字母、数字、下划线与横线')
    if any(s not in (16384, 32768) for s in args.sizes):
        raise ValueError('中间测试只允许 16K/32K')
    global MAX_TOKENS, INTERVAL, LONG_OUTPUT, DISK_GB, HOST_LIMIT_MB
    MAX_TOKENS = args.max_tokens
    INTERVAL = args.interval
    LONG_OUTPUT = args.long_output
    DISK_GB = args.disk_gb
    if args.host_limit_mb is not None:
        HOST_LIMIT_MB = args.host_limit_mb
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
        if args.concurrency > 1:
            counts = {s: 0 for s in args.sizes}
            for i in range(args.concurrency):
                s = args.sizes[i % len(args.sizes)]
                variant = counts[s]
                counts[s] += 1
                requests.append((s, *request_body(tokenizer, source, round_id, s, variant,
                                                  args.same_prefix)))
        else:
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
            if args.kill9_check and args.kill9_after_commits > 0:
                # 真正"写入途中"的强杀：一看到第 K 条 commit-submitted 就 SIGKILL。
                def _watch_and_kill(path, pid, target):
                    deadline = time.monotonic() + 600
                    while time.monotonic() < deadline:
                        try:
                            if inspect_log(log_text(path))['committed'] >= target:
                                break
                        except Exception:            # noqa: BLE001
                            return
                        if not Path(f'/proc/{pid}').exists():
                            return
                        time.sleep(0.2)
                    try:
                        os.kill(pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                threading.Thread(target=_watch_and_kill,
                                 args=(logfile, server.pid, args.kill9_after_commits),
                                 daemon=True).start()
            round_start_ms = time.time() * 1000.0   # P3 口径：本轮请求开始时刻（墙钟）
            if args.concurrency > 1:
                # 并发档：C 个请求同时发；整轮只做一次排空与落盘稳定等待（口径与串行一致）。
                run_concurrent_round(logfile, rd, requests, args, summaries, round_id, server)
                requests = []   # 已处理完，跳过下面的串行循环
            for index, (size, body, expected) in enumerate(requests):
                start_offset = logfile.stat().st_size
                start = time.monotonic()
                req = urllib.request.Request(URL, data=json.dumps(body).encode(),
                    headers={'Content-Type': 'application/json'})
                try:
                    with urllib.request.urlopen(req, timeout=3600) as response:
                        result = json.load(response)
                except Exception as exc:                 # noqa: BLE001
                    if not args.kill9_check:
                        raise
                    # 强杀演练：服务在写入途中被杀，请求失败是**预期**；记下后继续做审计。
                    stats = {'round': round_id, 'kill9_check': True, 'size_limit': size,
                             'request_failed': repr(exc),
                             'response_seconds': time.monotonic() - start}
                    dump(rd / f'result-killed-{size}-{index}.json', stats)
                    summaries.append(stats)
                    print(json.dumps(stats, ensure_ascii=False), flush=True)
                    break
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
                while not args.kill9_check:   # 强杀演练：不等排空，尽快杀
                    totals = inspect_log(log_text(logfile))
                    failures = sum('reason=checkpoint_queue_limit' not in s and
                        'reason=host_budget' not in s and 'reason=gpu_pin_budget' not in s and
                        'reason=queue_limit' not in s for s in totals['write_skipped'])
                    if totals['enqueued'] == totals['committed'] + totals['already_present'] + failures:
                        break
                    if server.poll() is not None or time.monotonic() > drain_deadline:
                        raise RuntimeError(f'后台未排空: {totals}')
                    time.sleep(0.25)
                # P3 真机测口径：再等"真正落盘"的 v4-durable 行稳定下来，避免把停服排空
                # 的时间算进分母。shutdown_check 场景刻意不等，保持"响应后立刻停服"的原语义。
                if not args.shutdown_check and not args.kill9_check:
                    wait_for_durable(logfile, server, int(totals.get('committed') or 0))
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
            if args.kill9_check:
                # 强杀演练：若请求/看门狗还没杀掉，则再等 kill9_delay 秒后 SIGKILL。
                if server.poll() is None:
                    time.sleep(max(0.0, args.kill9_delay))
                    os.kill(server.pid, signal.SIGKILL)
                before = inspect_log(log_text(logfile))
                code = server.wait()
                stats = {'round': round_id, 'kill9_check': True, 'exit_code': code,
                    'delay_seconds': args.kill9_delay,
                    'enqueued_at_kill': before['enqueued'],
                    'committed_at_kill': before['committed'],
                    'already_present_at_kill': before['already_present'],
                    'durable_at_kill': durable_count(log_text(logfile)),
                    'write_skipped_at_kill': len(before['write_skipped'])}
                dump(rd / 'kill9.json', stats)
                summaries.append(stats)
                print(json.dumps(stats, ensure_ascii=False), flush=True)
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
        # P3 真机测口径：从本轮日志提取"真正落盘"证据（窗口/逐笔耗时/水位峰值/节拍）。
        round_log = log_text(logfile)
        round_totals = inspect_log(round_log)
        response_sum = sum(item.get('response_seconds', 0.0) for item in summaries
                           if item.get('round') == round_id and 'response_seconds' in item)
        durable_round = durable_summary(round_log, round_start_ms, round_totals,
                                        rd / 'cache', read_catalog_object_bytes(rd / 'cache'),
                                        response_sum,
                                        read_audit_object_bytes(audit.stdout + audit.stderr))
        dump(rd / 'durable-summary.json', durable_round)
        summaries.append({'round': round_id, 'durable_summary': True, **durable_round})
        print(json.dumps(durable_round, ensure_ascii=False), flush=True)
    dump(out / 'summary.json', summaries)
    print(f'COMPLETE {out}', flush=True)


if __name__ == '__main__':
    main()
