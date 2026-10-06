#!/usr/bin/env python3
"""隔离服务的 16K/32K SSD 吞吐对照；所有产物位于显式项目内目录。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import sqlite3
import subprocess
import sys
import threading
import time
import traceback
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


# S4a（2026-10-03 统一口径）：**默认严格** —— 任何 reason 的 `write_skipped` 都算失败。
# 历史白名单只在显式调试开关下豁免（不是验收档）：环境变量 `SSD_ALLOW_BENIGN_SKIP=1`
# （ssd_output_ab.py 另有等价的 `--allow-benign-skip`）。
# 对齐 测试/ssd_random_seg_acceptance.py 判据②（skip==0）与 ONE-RUN-CONTRACT 判据①（零丢点）。
SKIP_BENIGN = ('checkpoint_queue_limit', 'host_budget', 'gpu_pin_budget', 'queue_limit')
ALLOW_BENIGN_SKIP = os.environ.get('SSD_ALLOW_BENIGN_SKIP', '0') == '1'


def skip_mode_label():
    return '宽容(allow-benign-skip, 仅调试)' if ALLOW_BENIGN_SKIP else '严格(strict, 默认)'


def skip_failures(skipped, allow_benign=None):
    """返回"计入失败"的 write_skipped 列表：严格档=全部；宽容档=白名单之外。"""
    if allow_benign is None:
        allow_benign = ALLOW_BENIGN_SKIP
    if allow_benign:
        return [s for s in skipped if not any(b in s for b in SKIP_BENIGN)]
    return list(skipped)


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
        'write_failed': len(skip_failures(skipped)),
        'write_skipped_benign': len(skipped) - len(skip_failures(skipped)),
        'skip_mode': skip_mode_label(),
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
# 2026-10-04（A1 试验，用户拍板）：分块 prefill 的切片大小。
# 检查点粒度 ＝ model->GetChunkedPrefillSize()（src/models/qwen3_5.cpp:9098 默认 2048），
# 而检查点只在"快照捕获点"判定（qwen3_5_persistent.inc:1517），故要让
# --prefix_cache_checkpoint_interval 真正生效，必须先把它调小。−1 ＝ 不传（沿用模型默认）。
CHUNKED_PREFILL = int(os.environ.get('SSD_CHUNKED_PREFILL', '-1'))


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
    if CHUNKED_PREFILL > 0:
        # A1 试验：把分块 prefill 切片压小，使检查点捕获点变密（这是门③ 粒度能否真变细的关键）
        cmd += ['--chunked_prefill_size', str(CHUNKED_PREFILL)]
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
        failures = len(skip_failures(totals['write_skipped']))   # S4a：默认严格，所有跳过都计入
        if totals['enqueued'] == totals['committed'] + totals['already_present'] + failures:
            break
        if server.poll() is not None or time.monotonic() > drain_deadline:
            raise RuntimeError(f'后台未排空(并发): {totals}')
        time.sleep(0.25)
    if not args.shutdown_check:
        wait_for_durable(logfile, server, int(totals.get('committed') or 0))


def model_context_limit():
    """模型自身声明的上下文上限（即 API limit）。只读本地 config.json，失败返回 None。

    250K 最终验收判据①要用它做对照：实际 prompt_tokens 必须不超这个值。
    """
    try:
        cfg = json.loads((Path(MODEL) / 'config.json').read_text())
        limit = cfg.get('max_position_embeddings')
        if limit is None:
            limit = cfg.get('text_config', {}).get('max_position_embeddings')
        return int(limit) if limit else None
    except Exception:                                        # noqa: BLE001
        return None


# ===========================================================================
# D1-1 统一 runner 契约（方案 §18.3）：--run-dir/--repo/--library/--baseline-manifest/
# --matrix/--resume-from/--final-250k + new→running→passed/failed 状态机 +
# baseline 绑定（§16.2）+ 启动前预校验（run-dir/模型/GPU/磁盘）。
#
# 全部为**增量**：不传任何新参数时 strict=False，下列分支都不触发，
# 行为与旧版逐字节一致（仅多写一个 state.json 证据文件）。
# ===========================================================================
RUNNER_STATES = ('new', 'running', 'passed', 'failed')
_STATE = None          # main() 创建；异常时由 __main__ 的 _finalize_failure 收尾
_RUN_CONTEXT = None    # {'out','strict','facts'}，供 _finalize_failure 收尾核对


def now_iso():
    return datetime.now().astimezone().isoformat(timespec='milliseconds')


def write_json_atomic(path, data):
    """原子写 JSON：先写 .tmp 再 os.replace，避免半截 state.json。"""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + '.tmp')
    with tmp.open('w') as handle:
        json.dump(data, handle, ensure_ascii=False, indent=2)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(tmp, path)


class RunState:
    """new → running → passed/failed 状态机；只写 run-dir 内的 state.json。"""

    def __init__(self, path, tag, matrix):
        self.path = Path(path)
        existing = {}
        if self.path.is_file():
            try:
                existing = json.loads(self.path.read_text())
            except Exception:                                    # noqa: BLE001
                existing = {}
        self.data = {
            'tag': tag, 'matrix': matrix, 'state': existing.get('state'),
            'stage': existing.get('stage'), 'round': existing.get('round'),
            'created_at': existing.get('created_at') or now_iso(),
            'updated_at': existing.get('updated_at'), 'finished_at': existing.get('finished_at'),
            'exit_code': existing.get('exit_code'), 'failure_reason': existing.get('failure_reason'),
            'runner_pid': os.getpid(), 'history': list(existing.get('history') or []),
        }

    def set(self, state, stage=None, round=None, exit_code=None, failure_reason=None):
        if state not in RUNNER_STATES:
            raise ValueError('非法 runner 状态: %r' % state)
        self.data['state'] = state
        if stage is not None:
            self.data['stage'] = stage
        if round is not None:
            self.data['round'] = round
        self.data['exit_code'] = exit_code
        self.data['failure_reason'] = failure_reason
        self.data['updated_at'] = now_iso()
        if state in ('passed', 'failed'):
            self.data['finished_at'] = self.data['updated_at']
        self.data['history'].append({
            'state': state, 'stage': self.data['stage'], 'round': self.data['round'],
            'at': self.data['updated_at'], 'exit_code': exit_code,
            'failure_reason': failure_reason,
        })
        write_json_atomic(self.path, self.data)
        return self.data


def configure_paths(repo=None, library=None, run_dir=None):
    """把 --repo/--library/--run-dir 落进模块级全局，供 environment()/server_cmd() 使用。

    只覆盖显式给定的项；未给定则沿用环境变量/内置默认，保证旧调用不变。
    """
    global REPO, LIB, TOOLS, RUN
    if repo is not None:
        REPO = Path(repo).resolve()
    if library is not None:
        LIB = Path(library).resolve()
    elif repo is not None and 'SSD_LIB' not in os.environ:
        LIB = REPO / 'build-ssd/tools/ftllm/libfastllm_tools.so'
    if run_dir is not None:
        RUN = Path(run_dir).resolve()
    elif repo is not None and 'SSD_RUN' not in os.environ:
        RUN = REPO / 'build-ssd/ssd-throughput-20260928'
    TOOLS = LIB.parent.parent          # .../<build>/tools，PYTHONPATH 用


def sha256_file(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


def _git_output(repo, *argv):
    """只读 git 查询；成功返回 stdout 字符串，失败返回 {'error': ...}。绝不写仓库。"""
    try:
        done = subprocess.run(['git', *argv], cwd=str(repo), capture_output=True,
                              text=True, timeout=60)
    except Exception as exc:                                     # noqa: BLE001
        return {'error': repr(exc)}
    if done.returncode != 0:
        return {'error': (done.stderr or done.stdout).strip(), 'returncode': done.returncode}
    return done.stdout


def product_fingerprint(repo, library):
    """本次要验收的产品指纹：库 sha256/大小/inode + git HEAD + git diff --stat。"""
    repo = Path(repo)
    library = Path(library)
    stat = library.stat() if library.is_file() else None
    head = _git_output(repo, 'rev-parse', 'HEAD')
    diff_stat = _git_output(repo, 'diff', '--stat')
    status = _git_output(repo, 'status', '--porcelain')
    return {
        'repo': str(repo),
        'library': str(library),
        'library_realpath': str(library.resolve()) if library.exists() else None,
        'library_sha256': sha256_file(library) if library.is_file() else None,
        'library_size': stat.st_size if stat else None,
        'library_inode': stat.st_ino if stat else None,
        'git_head': head.strip() if isinstance(head, str) else None,
        'git_diff_stat': diff_stat if isinstance(diff_stat, str) else None,
        'git_status_porcelain': status if isinstance(status, str) else None,
        'git_errors': {key: value for key, value in
                       (('head', head), ('diff_stat', diff_stat), ('status', status))
                       if isinstance(value, dict)},
    }


def _pick(node, dotted):
    for part in dotted.split('.'):
        if not isinstance(node, dict) or part not in node:
            return None
        node = node[part]
    return node if node not in (None, '', [], {}) else None


def baseline_binding_fields(manifest):
    """从 baseline manifest 里抽出可绑定字段，兼容多种写法。"""
    def pick(*candidates):
        for candidate in candidates:
            value = _pick(manifest, candidate)
            if value is not None:
                return value
        return None
    return {
        'library_sha256': pick('library_sha256', 'sha256', 'library.sha256',
                               'product.library_sha256', 'product.library.sha256'),
        'git_head': pick('git_head', 'head', 'git.head', 'commit',
                         'product.git_head', 'git.commit'),
        'git_diff_stat': pick('git_diff_stat', 'diff_stat', 'git.diff_stat',
                              'product.git_diff_stat'),
        'prerequisites_all_pass': pick('prerequisites_all_pass', 'all_pass',
                                       'prerequisites.all_pass', 'matrix.all_pass'),
    }


def _normalise_stat(text):
    if not isinstance(text, str):
        return None
    return '\n'.join(line.rstrip() for line in text.strip().splitlines() if line.strip())


def bind_baseline(fingerprint, baseline_path, matrix, require_prerequisites=False):
    """把本次产品指纹绑定到 --baseline-manifest；不一致显式拒绝（§16.2）。"""
    baseline_path = Path(baseline_path)
    if not baseline_path.is_file():
        raise RuntimeError('baseline-manifest 不存在: %s' % baseline_path)
    manifest = json.loads(baseline_path.read_text())
    fields = baseline_binding_fields(manifest)
    if not any(fields[key] is not None for key in ('library_sha256', 'git_head', 'git_diff_stat')):
        raise RuntimeError('baseline-manifest 没有可绑定的产品指纹字段'
                           '（library_sha256/git_head/git_diff_stat 全缺失）: %s' % baseline_path)
    mismatches = []
    expected_head = fields['git_head']
    actual_head = fingerprint['git_head']
    if expected_head is not None:
        same = (expected_head == actual_head
                or (isinstance(expected_head, str) and isinstance(actual_head, str)
                    and (actual_head.startswith(expected_head)
                         or expected_head.startswith(actual_head))))
        if not same:
            mismatches.append('git HEAD: baseline=%s actual=%s' % (expected_head, actual_head))
    if fields['library_sha256'] is not None and fields['library_sha256'] != fingerprint['library_sha256']:
        mismatches.append('library sha256: baseline=%s actual=%s (library=%s)'
                          % (fields['library_sha256'], fingerprint['library_sha256'],
                             fingerprint['library']))
    expected_diff = _normalise_stat(fields['git_diff_stat'])
    actual_diff = _normalise_stat(fingerprint['git_diff_stat'])
    if expected_diff is not None and expected_diff != actual_diff:
        mismatches.append('git diff --stat 不一致:\n--- baseline ---\n%s\n--- actual ---\n%s'
                          % (expected_diff, actual_diff))
    if mismatches:
        raise RuntimeError('baseline 绑定失败，拒绝开跑'
                           '（改动产品后旧矩阵不得继承为新版本通过，§16.2）:\n  - '
                           + '\n  - '.join(mismatches))
    if require_prerequisites and fields['prerequisites_all_pass'] is not True:
        raise RuntimeError('--final-250k 要求 baseline-manifest 记录 prerequisites_all_pass=true'
                           '（前置矩阵全部通过）; actual=%r' % fields['prerequisites_all_pass'])
    return {
        'baseline_manifest': str(baseline_path), 'matrix': matrix,
        'bound_fields': {k: v for k, v in fields.items() if v is not None},
    }


def pgrep_ftllm():
    """只查名为 ftllm 的进程（pgrep -x，禁止 pgrep -f/pkill -f 自匹配）。"""
    try:
        done = subprocess.run(['pgrep', '-x', 'ftllm'], capture_output=True, text=True, timeout=15)
    except Exception:                                            # noqa: BLE001
        return None
    if done.returncode == 0:
        return done.stdout.split()
    if done.returncode == 1:
        return []
    return None


def _gpu_group_indices(group):
    return [0, 1, 2, 3, 4] if str(group) == '0' else [5, 6, 7, 8, 9]


def gpu_group_usage(group):
    indices = ','.join(str(i) for i in _gpu_group_indices(group))
    try:
        done = subprocess.run(['nvidia-smi', '--query-gpu=index,memory.used',
                               '--format=csv,noheader,nounits', '-i', indices],
                              capture_output=True, text=True, timeout=30)
    except Exception as exc:                                     # noqa: BLE001
        return {'verified': False, 'reason': repr(exc)}
    if done.returncode != 0:
        return {'verified': False, 'reason': (done.stderr or done.stdout).strip()}
    used = {}
    for line in done.stdout.strip().splitlines():
        parts = [piece.strip() for piece in line.split(',')]
        if len(parts) == 2 and parts[1].isdigit():
            used[int(parts[0])] = int(parts[1])
    return {'verified': True, 'used_mib': used, 'total_mib': sum(used.values())}


def preflight_inputs(run_dir, library, strict, budget_gb):
    """启动前输入预校验；返回 (facts, problems, warnings)。

    strict=False（未传新参数）时不做任何检查，完全保持旧行为。
    strict=True 时：模型/草稿模型路径、GPU 组空闲、磁盘余量、已有 ftllm 进程。
    查不到（无 nvidia-smi/无权限）时记入 warnings 标"未验证"，不伪称空闲。
    """
    facts = {'strict': strict, 'library': str(library)}
    problems, warnings = [], []
    if not strict:
        return facts, problems, warnings
    if not Path(MODEL).is_dir():
        problems.append('模型路径不存在: %s' % MODEL)
    if not Path(DRAFT).is_dir():
        problems.append('草稿模型路径不存在: %s' % DRAFT)
    if not Path(library).is_file():
        problems.append('library 不存在: %s' % library)
    usage = gpu_group_usage(GPU_GROUP)
    facts['gpu_group'] = GPU_GROUP
    facts['gpu_usage'] = usage
    if usage.get('verified'):
        if usage.get('total_mib', 0) > 2000:
            problems.append('GPU 组 %s 非空闲: total=%s MiB used=%r'
                            % (GPU_GROUP, usage['total_mib'], usage.get('used_mib')))
    else:
        warnings.append('GPU 组空闲无法核验（nvidia-smi 不可用/无权限）: %s'
                        % usage.get('reason'))
    try:
        probe = Path(run_dir)
        while not probe.exists() and probe != probe.parent:
            probe = probe.parent
        free = shutil.disk_usage(probe).free
        facts['disk_probe'] = str(probe)
        facts['disk_free_bytes'] = free
        need = int(max(budget_gb, 0.0) * 1.15 * 1e9) + 5 * 10 ** 9
        facts['disk_need_bytes'] = need
        if free < need:
            problems.append('磁盘余量不足: free=%.1fGB < need≈%.1fGB (%s)'
                            % (free / 1e9, need / 1e9, probe))
    except Exception as exc:                                     # noqa: BLE001
        warnings.append('磁盘余量无法核验: %r' % exc)
    pids = pgrep_ftllm()
    facts['ftllm_pids'] = pids
    if pids is None:
        warnings.append('pgrep -x ftllm 无法核验')
    elif pids:
        problems.append('已有 ftllm 进程在跑（§18.3 要求先停，只允许停自己保存的 PID）: %s'
                        % ' '.join(pids))
    return facts, problems, warnings


def parse_resume_stage(text):
    match = re.fullmatch(r'(?:round-)?(\d+)', str(text).strip())
    if not match:
        raise ValueError('--resume-from 只接受 round-N 或轮次序号 N: %r' % text)
    return int(match.group(1))


def closeout_check(strict, gpu_baseline_mib=None):
    """§18.4 收尾核对：无 ftllm 进程、端口无监听、本组显存回到基线。

    查不到就如实记 'unverified'，不得把权限错误解释成"显存已归零"。
    """
    facts = {'checked_at': now_iso(), 'strict': strict, 'port': PORT, 'gpu_group': GPU_GROUP}
    with socket.socket() as sock:
        facts['port_busy'] = (sock.connect_ex(('127.0.0.1', PORT)) == 0)
    usage = gpu_group_usage(GPU_GROUP)
    facts['gpu_usage'] = usage
    pids = pgrep_ftllm()
    facts['ftllm_pids'] = pids
    problems = []
    if facts['port_busy']:
        problems.append('端口 %d 仍有监听' % PORT)
    if usage.get('verified'):
        total = usage.get('total_mib', 0)
        if gpu_baseline_mib is not None and total > gpu_baseline_mib + 500:
            problems.append('GPU 组 %s 显存未回到基线: now=%s MiB baseline=%s MiB'
                            % (GPU_GROUP, total, gpu_baseline_mib))
        elif gpu_baseline_mib is None and total > 2000:
            problems.append('GPU 组 %s 显存未归零: %s MiB' % (GPU_GROUP, total))
    else:
        facts['gpu_note'] = ('显存无法核验（nvidia-smi 不可用/无权限）: %s；'
                             '不得解释成"显存已归零"' % usage.get('reason'))
    if pids is None:
        facts['pgrep_note'] = 'pgrep -x ftllm 无法核验'
    elif pids and strict:
        problems.append('仍有 ftllm 进程: %s' % ' '.join(pids))
    facts['problems'] = problems
    return facts, problems


# ---------------------------------------------------------------------------
# D1-2 实际加载库核验（方案 §18.1/§13.6）：读 /proc/<pid>/maps + python 侧 __file__/sys.path
# ---------------------------------------------------------------------------
def _maps_lines_for(pid, library):
    maps = Path('/proc/%s/maps' % pid)
    text = maps.read_text()
    base = Path(library).name
    return text, [line for line in text.splitlines() if base in line]


def loaded_library_evidence(pid, library, server_proc=None):
    """只读核验：服务进程实际映射的 .so 是否就是 --library 指定的那份。

    比对 解析后的真实路径 / inode / sha256 三者；附带 python 侧 sys.path、
    fastllm_pytools 各模块 __file__、子进程 PYTHONPATH（/proc/<pid>/environ）与 cmdline。
    """
    library = Path(library)
    expected_real = library.resolve()
    try:
        maps_text, lines = _maps_lines_for(pid, library)
        maps_error = None
    except Exception as exc:                                     # noqa: BLE001
        maps_text, lines, maps_error = '', [], repr(exc)
    mapped = []
    for line in lines:
        parts = line.split(None, 5)
        if len(parts) < 6:
            continue
        path = parts[5]
        mapped.append({
            'line': line,
            'device': parts[3],
            'inode': int(parts[4]) if parts[4].isdigit() else parts[4],
            'path': path,
            'path_realpath': str(Path(path).resolve()) if Path(path).exists() else None,
            'sha256': sha256_file(path) if Path(path).is_file() else None,
        })
    expected_inode = library.stat().st_ino if library.exists() else None
    expected_sha = sha256_file(library) if library.is_file() else None
    matched = bool(mapped) and all(
        item['path_realpath'] == str(expected_real)
        and item['inode'] == expected_inode
        and item['sha256'] == expected_sha
        for item in mapped)
    python_side = {'sys_path': [str(entry) for entry in sys.path],
                   'module_files': {}}
    for name in ('fastllm_pytools', 'fastllm_pytools.llm', 'fastllm_pytools.server',
                 'fastllm_pytools.persistent_prefix'):
        try:
            module = __import__(name, fromlist=['__file__'])
            python_side['module_files'][name] = getattr(module, '__file__', None)
        except Exception as exc:                                 # noqa: BLE001
            python_side['module_files'][name] = 'import-failed: %r' % exc
    child_env = {}
    environ = Path('/proc/%s/environ' % pid)
    if environ.is_file():
        try:
            for item in environ.read_bytes().split(b'\0'):
                if not item:
                    continue
                key, _, value = item.partition(b'=')
                name = key.decode(errors='replace')
                if name in ('PYTHONPATH', 'PATH', 'LD_LIBRARY_PATH'):
                    child_env[name] = value.decode(errors='replace')
        except Exception as exc:                                 # noqa: BLE001
            child_env['error'] = repr(exc)
    return {
        'pid': pid,
        'checked_at': now_iso(),
        'expected_library': str(library),
        'expected_realpath': str(expected_real),
        'expected_inode': expected_inode,
        'expected_sha256': expected_sha,
        'matched': matched,
        'maps_error': maps_error,
        'mapped_entries': mapped,
        'maps_lines': lines,
        'maps_sha256': hashlib.sha256(maps_text.encode()).hexdigest() if maps_text else None,
        'python_side': python_side,
        'child_env_subset': child_env,
        'server_cmd': list(server_proc.args) if getattr(server_proc, 'args', None) else None,
    }, matched


def verify_loaded_library(pid, library, server_proc, evidence_paths):
    evidence, matched = loaded_library_evidence(pid, library, server_proc)
    for path in evidence_paths:
        write_json_atomic(path, evidence)
    if not matched:
        raise RuntimeError('实际加载库不匹配（§13.6/§18.1）: expected=%s inode=%s sha256=%s; mapped=%r'
                           % (evidence['expected_realpath'], evidence['expected_inode'],
                              evidence['expected_sha256'], evidence['maps_lines']))
    return evidence


def _finalize_failure(exc):
    """main() 抛错时的统一收尾：记录 failed/closeout/failure，并按 state 里的退出码退出。

    刻意放在 main() 之外：这样 main() 的既有主体不需要整体缩进，diff 里没有格式噪音。
    """
    if _STATE is None:
        raise exc
    state = _STATE
    context = _RUN_CONTEXT or {}
    out = context.get('out')
    if out is not None and state.data.get('state') != 'passed':
        if state.data.get('state') != 'failed':
            state.set('failed', stage=state.data.get('stage'), exit_code=1,
                      failure_reason='%s: %s' % (type(exc).__name__, exc))
        try:
            usage = (context.get('facts') or {}).get('gpu_usage') or {}
            gpu_baseline = usage.get('total_mib') if usage.get('verified') else None
            closeout, closeout_problems = closeout_check(context.get('strict', False), gpu_baseline)
            closeout['problems_at_failure'] = closeout_problems
            write_json_atomic(out / 'closeout.json', closeout)
        except Exception:                                        # noqa: BLE001
            pass
        write_json_atomic(out / 'failure.json',
                          {'stage': state.data.get('stage'), 'at': now_iso(),
                           'error': '%s: %s' % (type(exc).__name__, exc),
                           'failure_reason': state.data.get('failure_reason')})
    traceback.print_exc()
    raise SystemExit(state.data.get('exit_code') or 1)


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
    ap.add_argument('--run-dir', default=None,
        help='本次运行输出根目录（默认沿用 SSD_RUN 或仓库内 build-ssd 目录；不传=旧行为）')
    ap.add_argument('--repo', default=None,
        help='待验收 worktree 路径（默认沿用内置 fastllm；不传=旧行为）')
    ap.add_argument('--library', default=None,
        help='明确指定实际要加载的 .so（默认沿用 SSD_LIB 或 <repo>/build-ssd/tools/ftllm/libfastllm_tools.so）')
    ap.add_argument('--baseline-manifest', default=None,
        help='基线 manifest（S1 证据或上一版 manifest.json）；记录库 sha256/git HEAD/git diff --stat，'
             '与本次产品指纹不一致时显式拒绝开跑（§16.2）')
    ap.add_argument('--matrix', default=None,
        help='矩阵名（如 write-core），记录进 manifest.json 与 state.json')
    ap.add_argument('--resume-from', default=None,
        help='从失败阶段续跑（round-N 或 N）；仅当产品指纹与上次完全相同且上次状态为 failed 时允许')
    ap.add_argument('--final-250k', action='store_true',
        help='开启最终 250K 一次性验收（强制 sizes=250000、storage-version 4、rounds 1、单请求；'
             '要求 baseline-manifest 记录 prerequisites_all_pass=true）')
    args = ap.parse_args()
    print(f'[口径] write_skipped 判定档位={skip_mode_label()}'
          f'（严格=任何 reason 的 write_skipped 都算失败；宽容仅调试由 SSD_ALLOW_BENIGN_SKIP=1 开启）',
          flush=True)
    if not re.fullmatch(r'[a-z0-9_-]+', args.tag):
        raise ValueError('tag 只允许小写字母、数字、下划线与横线')
    if args.final_250k:
        # 一次性 250K：按方案 §17.5 强制单请求 v4，与既有 250K 校验一致。
        args.sizes = [250000]
        args.storage_version = 4
        args.rounds = 1
        args.requests_per_size = 1
        args.concurrency = 1
    if any(s not in (16384, 32768, 250000) for s in args.sizes):
        raise ValueError('中间测试只允许 16K/32K；250000 只保留给用户批准的最终 250K 一次性验收')
    if 250000 in args.sizes and (args.storage_version != 4 or args.rounds != 1
                                 or args.requests_per_size != 1 or args.concurrency != 1):
        raise ValueError('250K 最终验收必须 --storage-version 4 --rounds 1 --requests-per-size 1（单请求）')
    global MAX_TOKENS, INTERVAL, LONG_OUTPUT, DISK_GB, HOST_LIMIT_MB, _STATE, _RUN_CONTEXT
    MAX_TOKENS = args.max_tokens
    INTERVAL = args.interval
    LONG_OUTPUT = args.long_output
    DISK_GB = args.disk_gb
    if args.host_limit_mb is not None:
        HOST_LIMIT_MB = args.host_limit_mb
    # 新参数是否使用：决定是否启用严格预校验/状态机/baseline 绑定。
    strict = any([args.run_dir, args.repo, args.library, args.baseline_manifest,
                  args.matrix, args.resume_from, args.final_250k])
    configure_paths(repo=args.repo, library=args.library, run_dir=args.run_dir)
    idle_check()
    matrix = args.matrix or 'write-core'
    out = RUN / args.tag
    resume_round = None
    if args.resume_from:
        resume_round = parse_resume_stage(args.resume_from)
        if not out.is_dir():
            raise RuntimeError('--resume-from 需要已存在的 run-dir: %s' % out)
        if not 1 <= resume_round <= args.rounds:
            raise ValueError('--resume-from 轮次超界: %s (rounds=%d)' % (resume_round, args.rounds))
        if (out / ('round-%d' % resume_round)).exists():
            raise RuntimeError('--resume-from 目标轮次已存在，拒绝覆盖旧报告: round-%d' % resume_round)
    else:
        out.mkdir(parents=True, exist_ok=False)
    state = RunState(out / 'state.json', args.tag, matrix)
    _STATE = state
    _RUN_CONTEXT = {'out': out, 'strict': strict, 'facts': {}}
    previous_state_value = state.data.get('state')   # 续跑前先读旧状态（set('new') 会覆盖）
    state.set('new', stage='init')
    run_manifest = None
    facts = {}
    fingerprint = product_fingerprint(REPO, LIB)
    facts, problems, warnings = preflight_inputs(out, LIB, strict, DISK_GB)
    _RUN_CONTEXT['facts'] = facts
    write_json_atomic(out / 'preflight.json',
                      {'facts': facts, 'problems': problems, 'warnings': warnings})
    if problems:
        state.set('failed', stage='preflight', exit_code=2,
                  failure_reason='; '.join(problems))
        raise RuntimeError('输入预校验失败，拒绝启动:\n  - ' + '\n  - '.join(problems))
    baseline_binding = None
    if args.baseline_manifest:
        baseline_binding = bind_baseline(fingerprint, args.baseline_manifest, matrix,
                                         require_prerequisites=args.final_250k)
    if resume_round:
        previous = json.loads((out / 'manifest.json').read_text())
        if previous_state_value != 'failed':
            raise RuntimeError('--resume-from 只允许在上次状态 failed 时使用; actual=%r'
                               % previous_state_value)
        same = (previous.get('sha256') == fingerprint['library_sha256']
                and previous.get('git_head') == fingerprint['git_head']
                and _normalise_stat(previous.get('git_diff_stat'))
                    == _normalise_stat(fingerprint['git_diff_stat']))
        if not same:
            raise RuntimeError('--resume-from 拒绝：产品指纹与上次不同（改动后旧矩阵不得继承，§16.2）')
        for done_round in range(1, resume_round):
            if not (out / ('round-%d' % done_round)).is_dir():
                raise RuntimeError('--resume-from 拒绝：缺少已通过的 round-%d' % done_round)
    env = environment()
    os.environ.update(env)
    from transformers import AutoTokenizer
    tokenizer = AutoTokenizer.from_pretrained(MODEL, local_files_only=True)
    raw = (ROOT / '测试/prompt.txt').read_bytes()
    try:
        source = raw.decode('utf-8')
    except UnicodeDecodeError:
        source = raw.decode('gbk', errors='strict')
    run_manifest = {
        'tag': args.tag, 'matrix': matrix, 'run_dir': str(out),
        'gpu_group': GPU_GROUP, 'port': PORT, 'hash_mode': HASH_MODE or 'library-default',
        'cpu_sampled': CPU_SAMPLE, 'library': str(LIB), 'sha256': fingerprint['library_sha256'],
        'library_inode': fingerprint['library_inode'], 'library_size': fingerprint['library_size'],
        'storage_version': args.storage_version, 'sizes': args.sizes, 'rounds': args.rounds,
        'git_head': fingerprint['git_head'], 'git_diff_stat': fingerprint['git_diff_stat'],
        'git_status_porcelain': fingerprint['git_status_porcelain'],
        'source_sha256': hashlib.sha256(raw).hexdigest(),
        'model_api_limit': model_context_limit(),
        'baseline_manifest': str(args.baseline_manifest) if args.baseline_manifest else None,
        'baseline_binding': baseline_binding,
        'resume_from': args.resume_from, 'strict_preflight': strict,
        'preflight_facts': facts, 'preflight_warnings': warnings,
        'env_overrides': {k: v for k, v in env.items()
            if k.startswith(('FASTLLM_', 'CUDA_', 'FT_'))}}
    if not resume_round:
        write_json_atomic(out / 'manifest.json', run_manifest)
    summaries = []
    start_round = resume_round or 1
    if resume_round and (out / 'summary.json').is_file():
        # 续跑：保留已通过轮次的汇总，只追加本次新跑的轮次。
        try:
            prior = json.loads((out / 'summary.json').read_text())
        except Exception:                                    # noqa: BLE001
            prior = None
        if isinstance(prior, list):
            summaries = [item for item in prior
                         if not isinstance(item, dict) or item.get('round', 0) < resume_round]
    for round_id in range(start_round, args.rounds + 1):
        state.set('running', stage='round-%d' % round_id, round=round_id)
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
            # D1-2 §13.6：读 /proc/<pid>/maps + python 侧 __file__/sys.path，比对
            # 真实路径/inode/sha256，证明服务实际加载的就是 --library 指定的那份 .so。
            evidence = verify_loaded_library(server.pid, LIB, server,
                [rd / 'loaded-library.json', out / 'loaded-library.json'])
            (rd / 'loaded-library.txt').write_text('\n'.join(evidence['maps_lines']) + '\n')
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
                    failures = len(skip_failures(totals['write_skipped']))   # S4a：默认严格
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
    # §18.4 收尾核对：进程/端口/显存；严格模式不通过即失败。
    gpu_baseline = (facts.get('gpu_usage') or {}).get('total_mib') \
        if (facts.get('gpu_usage') or {}).get('verified') else None
    closeout, closeout_problems = closeout_check(strict, gpu_baseline)
    write_json_atomic(out / 'closeout.json', closeout)
    if strict and closeout_problems:
        raise RuntimeError('收尾核对失败（§18.4）: ' + '; '.join(closeout_problems))
    write_json_atomic(out / 'summary.json', summaries)
    print(f'COMPLETE {out}', flush=True)
    state.set('passed', stage='done', exit_code=0)


if __name__ == '__main__':
    try:
        main()
    except BaseException as exc:                                 # noqa: BLE001
        _finalize_failure(exc)
