#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""SSD 持久前缀缓存 — 命中(H) vs 不命中(M) 输出逐字节一致性验收工具（v4 适配版）

背景（为什么做）
================
用户把"缓存命中后输出不是乱码、与不开缓存完全一致"列为验收底线。本工具用**同一批
请求**在两个阶段各起一次服务，把每条请求的**完整输出文本 + sha256** 落盘，再逐字节比对：
  · H 阶段：`--prefix_cache true --prefix_cache_restore_policy always`
            先预热写盘（warm），再 SIGTERM 停服、重启同一缓存目录，重放同一批请求
            → 这些输出是**真正从 SSD 恢复（命中）**后生成的；
  · M 阶段：`--prefix_cache true --prefix_cache_restore_policy never`（不恢复 → 基线）；
            可选 `--m-prefix-cache-off` 改为 `--prefix_cache false`（字面意义的"不开缓存"）。
`--compare` 逐字节比对 H/M 输出，全部一致才 PASS；不一致时打印每条请求的首处差异位置。

与旧版（2026-09-27）的差异
==========================
  · 全部路径用**绝对路径**；端口 8081；GPU 组 5,6,7,8,9；storage_version=4；
  · 不再依赖别的项目（旧版写死 `/mnt/nvme/LLM/0925/fastllm/build-ssd/mm-scenes-history.json`）；
  · 请求集在本项目真机证据里自建，并落盘 `<run-dir>/<tag>/requests.json` 以便复现与审计；
  · 起服/停服/收尾口径照 `测试/ssd_write_acceptance.py`：环境变量、`server_cmd()` 同款参数、
    只对自有 PID 发 SIGTERM（不强杀）、跑完核对"无 ftllm 进程 / GPU 5–9 显存归零"。

用法
====
  H 阶段      : python3 测试/ssd_output_ab.py --phase H   --run-dir <绝对路径> --tag <t>
  M 阶段      : python3 测试/ssd_output_ab.py --phase M   --run-dir <绝对路径> --tag <t>
  比对判 PASS : python3 测试/ssd_output_ab.py --compare   --run-dir <绝对路径> --tag <t>
  只构建请求集: python3 测试/ssd_output_ab.py --build-requests --run-dir <绝对路径> --tag <t>
  静态自检    : python3 测试/ssd_output_ab.py --selftest --run-dir <绝对路径>
  仅打印命令  : python3 测试/ssd_output_ab.py --phase H --dry-run ...

产物布局（<run-dir>/<tag>/）
============================
  requests.json               请求集（自建，含来源 sha256）
  preflight.json  H-manifest.json / M-manifest.json  compare.json  compare.txt
  H/warm/{server.log,out-*.txt,out-*.json}   预热写盘（仅诊断，不参与比对）
  H/hit/{server.log,out-*.txt,out-*.json}    H 的命中输出（参与比对）
  H/{phase.json,closeout.json}
  M/{server.log,out-*.txt,out-*.json,phase.json,closeout.json}

退出码：0=PASS/成功；1=输出不一致(FAIL)；2=参数或环境错误；3=比对无效(未观测到命中/基线被污染)。
"""
import argparse
import copy
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import subprocess
import sys
import time
import urllib.request
from datetime import datetime

# ---------------------------------------------------------------------------
# 内置默认（一律绝对路径；均可用命令行覆盖）
# ---------------------------------------------------------------------------
ROOT = Path('/mnt/nvme/LLM/0925')
REWRITE = ROOT / 'fastllm-ssd-rewrite'
EVIDENCE_R9 = (REWRITE / 'build-rewrite/ssd-throughput-v4'
               / 'random-seg-20261002f/random-seg-r9')
DEFAULT_RUN_DIR = REWRITE / 'build-rewrite/ssd-throughput-v4/output-ab'
DEFAULT_REPO = REWRITE
DEFAULT_LIBRARY = REWRITE / 'build-rewrite/tools/ftllm/libfastllm_tools.so'
DEFAULT_BIN = Path('/home/sy/miniconda3/envs/fastllm5/bin/ftllm')
DEFAULT_MODEL = Path('/mnt/nvme/Qwen/Qwen3.8-27B-FP8')
DEFAULT_DRAFT = Path('/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2')
DEFAULT_MODEL_NAME = 'Qwen3.8-27B-FP8'
SITE_PACKAGES = '/home/sy/miniconda3/envs/fastllm5/lib/python3.10/site-packages'
TRASH_ROOT = ROOT / '.trash'

# 请求集默认取本项目真机证据 random-seg-r9 的 A 车道（选材理由见 ssd_output_ab_runner.md）
DEFAULT_PICK = ['a-12', 'a-05', 'a-03', 'a-15']

# v4 真正落盘证据行（与 测试/ssd_write_acceptance.py 同款正则）
DURABLE_RE = re.compile(
    r'\[Prefix SSD\] v4-durable: key=([0-9a-f]+) seq=(\d+) objects_bytes=(\d+) '
    r'accept_to_durable_ms=([0-9.]+) wall=(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3})')
ENQUEUE_RE = re.compile(r'enqueue: tokens=(\d+) checkpoint=yes')
COMMIT_RE = re.compile(r'\[Prefix SSD\] (?:committed|commit-submitted): tokens=(\d+) key=([a-f0-9]+)')
SKIP_RE = re.compile(r'\[Prefix SSD\] write_skipped: ([^\n]+)')
# S4a（2026-10-03 统一口径）：**默认严格** —— 任何 reason 的 `write_skipped` 都算失败。
# 下面这组"良性跳过"只在显式调试开关下才豁免（不是验收档）：
#   `--allow-benign-skip` 或环境变量 `SSD_ALLOW_BENIGN_SKIP=1`。
# 对齐 测试/ssd_random_seg_acceptance.py 判据②（skip==0）与 ONE-RUN-CONTRACT 判据①（零丢点）。
SKIP_BENIGN = ('checkpoint_queue_limit', 'host_budget', 'gpu_pin_budget', 'queue_limit')
ALLOW_BENIGN_SKIP = os.environ.get('SSD_ALLOW_BENIGN_SKIP', '0') == '1'


def skip_mode_label(allow_benign=None):
    if allow_benign is None:
        allow_benign = ALLOW_BENIGN_SKIP
    return '宽容(allow-benign-skip, 仅调试)' if allow_benign else '严格(strict, 默认)'


# ===========================================================================
# 基础工具
# ===========================================================================
def now_iso():
    return datetime.now().astimezone().isoformat(timespec='milliseconds')


def write_json_atomic(path, data):
    """原子写 JSON：先写 .tmp 再 os.replace，避免半截文件。"""
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + '.tmp')
    with tmp.open('w', encoding='utf-8') as handle:
        json.dump(data, handle, ensure_ascii=False, indent=2)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(tmp, path)


def read_json(path):
    return json.loads(Path(path).read_text(encoding='utf-8'))


def dump(path, data):
    write_json_atomic(path, data)


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def sha256_file(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


def log_text(path):
    path = Path(path)
    return path.read_text(errors='replace') if path.exists() else ''


def require_absolute(path, what):
    if not os.path.isabs(str(path)):
        raise ValueError(f'{what} 必须是绝对路径（审计踩过相对路径的坑）: {path!r}')
    return Path(path)


def path_ok(path, kind):
    path = Path(path)
    return path.is_file() if kind == 'file' else path.is_dir()


# ===========================================================================
# 日志证据（排空 / 落盘稳定）
# ===========================================================================
def durable_count(text):
    return len(DURABLE_RE.findall(text))


def inspect_log(text, allow_benign=None):
    """统计日志计数。write_failed = 计入失败的 write_skipped 条数。

    严格档（默认，allow_benign=False）：**所有** write_skipped 都算失败。
    宽容档（仅调试）：白名单 reason 当"良性跳过"，不算失败，另记 write_skipped_benign。
    """
    if allow_benign is None:
        allow_benign = ALLOW_BENIGN_SKIP
    enqueued = ENQUEUE_RE.findall(text)
    commits = COMMIT_RE.findall(text)
    skipped = SKIP_RE.findall(text)
    if allow_benign:
        failures = [s for s in skipped if not any(b in s for b in SKIP_BENIGN)]
    else:
        failures = list(skipped)
    return {'enqueued': len(enqueued), 'committed': len(commits),
            'already_present': text.count('[Prefix SSD] already_present:'),
            'write_skipped': skipped, 'write_failed': len(failures),
            'write_skipped_benign': len(skipped) - len(failures),
            'allow_benign_skip': allow_benign, 'skip_mode': skip_mode_label(allow_benign)}


def wait_drain(logfile, server, timeout=180.0, allow_benign=None):
    """等后台提交队列排空（enqueue == commit + already_present + 计入失败的跳过）。

    严格档（默认）下"跳过"同样是"非提交"的一种收尾，恒等式照常成立；
    宽容档把白名单跳过排除在等式外，恒等式可能永远不成立（仅供调试，不用于验收）。
    """
    deadline = time.monotonic() + timeout
    while True:
        totals = inspect_log(log_text(logfile), allow_benign=allow_benign)
        if totals['enqueued'] == (totals['committed'] + totals['already_present']
                                  + totals['write_failed']):
            return totals
        if server.poll() is not None:
            return totals
        if time.monotonic() > deadline:
            return totals
        time.sleep(0.25)


def wait_for_durable(logfile, server, timeout=120.0, settle=3.0):
    """等 v4-durable 行稳定，避免把停服排空时间算进来。"""
    deadline = time.monotonic() + timeout
    last, stable_since = -1, None
    while True:
        now = time.monotonic()
        n = durable_count(log_text(logfile))
        if n != last:
            last, stable_since = n, now
        if server.poll() is not None or (stable_since is not None and now - stable_since >= settle):
            return n
        if now > deadline:
            return n
        time.sleep(0.25)


# ===========================================================================
# 进程 / GPU / 端口核对（与 测试/ssd_write_acceptance.py 同口径）
# ===========================================================================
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


def gpu_indices(group):
    """接受 '0'/'1'（旧 runner 口径）或显式设备表 '5,6,7,8,9'。"""
    text = str(group).strip()
    if text == '0':
        return [0, 1, 2, 3, 4]
    if text == '1':
        return [5, 6, 7, 8, 9]
    parts = [p.strip() for p in text.split(',') if p.strip()]
    if not parts or not all(p.isdigit() for p in parts):
        raise ValueError(f'--gpu-group 只接受 0/1 或逗号设备表（如 5,6,7,8,9）: {group!r}')
    return [int(p) for p in parts]


def gpu_group_usage(group):
    indices = ','.join(str(i) for i in gpu_indices(group))
    try:
        done = subprocess.run(['nvidia-smi', '--query-gpu=index,memory.used',
                               '--format=csv,noheader,nounits', '-i', indices],
                              capture_output=True, text=True, timeout=30)
    except Exception as exc:                                     # noqa: BLE001
        return {'verified': False, 'reason': repr(exc), 'indices': indices}
    if done.returncode != 0:
        return {'verified': False, 'reason': (done.stderr or done.stdout).strip(),
                'indices': indices}
    used = {}
    for line in done.stdout.strip().splitlines():
        parts = [piece.strip() for piece in line.split(',')]
        if len(parts) == 2 and parts[1].isdigit():
            used[int(parts[0])] = int(parts[1])
    return {'verified': True, 'used_mib': used, 'total_mib': sum(used.values()),
            'indices': indices}


def port_busy(port):
    with socket.socket() as sock:
        return sock.connect_ex(('127.0.0.1', port)) == 0


def closeout_check(args):
    """§18.4 收尾核对：无 ftllm 进程、端口无监听、本组显存回基线。

    查不到就如实记 'unverified'，绝不把权限错误解释成"显存已归零"。
    """
    baseline = getattr(args, 'gpu_baseline_mib', None)
    facts = {'checked_at': now_iso(), 'port': args.port, 'gpu_group': str(args.gpu_group),
             'gpu_baseline_mib': baseline}
    facts['port_busy'] = port_busy(args.port)
    usage = gpu_group_usage(args.gpu_group)
    facts['gpu_usage'] = usage
    pids = pgrep_ftllm()
    facts['ftllm_pids'] = pids
    problems = []
    if facts['port_busy']:
        problems.append(f'端口 {args.port} 仍有监听')
    if usage.get('verified'):
        total = usage.get('total_mib', 0)
        if baseline is not None and total > baseline + 500:
            problems.append(f'GPU 组 {args.gpu_group} 显存未回基线: now={total} MiB '
                            f'baseline={baseline} MiB')
        elif baseline is None and total > 2000:
            problems.append(f'GPU 组 {args.gpu_group} 显存未归零: {total} MiB')
    else:
        facts['gpu_note'] = (f'显存无法核验（nvidia-smi 不可用/无权限）: {usage.get("reason")}；'
                             '不得解释成"显存已归零"')
    if pids is None:
        facts['pgrep_note'] = 'pgrep -x ftllm 无法核验'
    elif pids:
        problems.append('仍有 ftllm 进程: ' + ' '.join(pids))
    facts['problems'] = problems
    return facts, problems


def report_closeout(facts):
    """把"如何核对无 ftllm 进程 / 显存归零"打印出来，供实机会话当场判读。"""
    usage = facts.get('gpu_usage') or {}
    if usage.get('verified'):
        gpu_line = (f"nvidia-smi -i {usage.get('indices')} --query-gpu=index,memory.used "
                    f"→ {usage.get('used_mib')}，合计 {usage.get('total_mib')} MiB"
                    f"（基线 {facts.get('gpu_baseline_mib')} MiB）")
    else:
        gpu_line = f"无法核验({usage.get('reason')})——不得当作已归零"
    pids = facts.get('ftllm_pids')
    proc_line = 'pgrep -x ftllm → ' + ('无法核验' if pids is None
                                       else ('无 ftllm 进程' if not pids else ' '.join(pids)))
    print(f"[收尾] 端口 {facts['port']} 监听={facts['port_busy']}；{proc_line}；显存核对：{gpu_line}",
          flush=True)
    for problem in facts.get('problems') or []:
        print(f'[收尾][问题] {problem}', flush=True)


# ===========================================================================
# 服务启动 / 停止（只 SIGTERM 关自有 PID）
# ===========================================================================
def stop_server(server, timeout=60.0):
    if server.poll() is None:
        server.send_signal(signal.SIGTERM)
        try:
            server.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            # 不强杀：保留进程与证据供诊断，不把未排空称作成功。
            raise RuntimeError(f'服务优雅退出超时（未强杀），PID={server.pid}')
    return server.returncode


def start_server(args, cmd, env, logfile, pidfile):
    logfile.parent.mkdir(parents=True, exist_ok=True)
    with logfile.open('w') as log:
        server = subprocess.Popen(cmd, cwd=str(args.repo), env=env,
                                  stdout=log, stderr=subprocess.STDOUT)
    pidfile.write_text(str(server.pid) + '\n')
    print(f'[启动] PID={server.pid} 日志={logfile} 等待 "Uvicorn running on" ...', flush=True)
    deadline = time.monotonic() + args.startup_timeout
    try:
        while 'Uvicorn running on' not in log_text(logfile):
            if server.poll() is not None:
                raise RuntimeError(f'服务启动即退出 code={server.returncode}: '
                                   f'{log_text(logfile)[-4000:]}')
            if time.monotonic() > deadline:
                raise RuntimeError(f'服务启动等待 {args.startup_timeout:.0f} 秒超时')
            time.sleep(1)
    except BaseException:
        # 启动失败也必须只 SIGTERM 关掉这个自有 PID，绝不留下进程
        try:
            stop_server(server, timeout=max(30.0, args.shutdown_timeout))
            print(f'[启动][清理] 启动失败，已 SIGTERM 停掉自有 PID={server.pid}', flush=True)
        except Exception as exc:                                 # noqa: BLE001
            print(f'[启动][清理][警告] 停自有 PID={server.pid} 未成功（未强杀）: {exc!r}',
                  flush=True)
        raise
    print(f'[启动] PID={server.pid} 就绪（{now_iso()}）', flush=True)
    return server


def environment(args):
    """环境变量口径照 测试/ssd_write_acceptance.py::environment()，仅按本工具路径覆盖。"""
    tools_dir = Path(args.library).parent.parent      # .../<build>/tools，PYTHONPATH 用
    run = Path(args.tag_dir)
    env = os.environ.copy()
    env.update({
        'CUDA_VISIBLE_DEVICES': ','.join(str(i) for i in gpu_indices(args.gpu_group)),
        'CUDA_DEVICE_ORDER': 'PCI_BUS_ID',
        'PYTHONPATH': str(tools_dir) + ':' + SITE_PACKAGES,
        'PYTHONUNBUFFERED': '1', 'PYTHONDONTWRITEBYTECODE': '1',
        'FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS': '1', 'FT_TOOLCALL_COMPAT_MODE': '1',
        'FASTLLM_ACTIVATE_NUMA': 'ON', 'FASTLLM_NUMA_THREADS': '27',
        'FASTLLM_DFLASH_DRAFT_DEVICE': '4', 'FASTLLM_CUDA_DFLASH_TP_BACKBONE': 'force',
        'FASTLLM_MULTIMODAL_PREFIX_CACHE': '1', 'FASTLLM_CUDA_SERVING_WARMUP': '1',
        'FASTLLM_PREFIX_CACHE_CHECKPOINT_INTERVAL': str(args.interval),
        'FASTLLM_PREFIX_CACHE_CHECKPOINT_JOBS': '8',
        'TMPDIR': str(run / 'tmp'), 'CUDA_CACHE_PATH': str(run / 'cuda-cache'),
        'XDG_CACHE_HOME': str(run / 'xdg-cache'), 'TRITON_CACHE_DIR': str(run / 'triton-cache'),
        'HF_HUB_OFFLINE': '1', 'TRANSFORMERS_OFFLINE': '1',
    })
    # 2026-10-04（用户拍板）：AB 阶段必须用**正式口径**的 GPU pin 预算。
    # 背景（t1-i256-a4 实测）：本函数是 os.environ.copy() ⇒ 调用方为 T1 压缩短跑设的
    # FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB=29 会被 AB 继承，造出 2 次
    # `write_skipped reason=ssd_pin_window_budget`（同一跑的主验收是 0 次），
    # 直接把门④ 判成 FAIL(write_skipped>0)。而合同 §5:59 的正式口径要求
    # **GPU pin 用默认（不设该变量）**。
    # 规则：默认**清掉**继承值（=正式口径）；确需压缩时显式传 SSD_AB_GPU_PIN_LIMIT_MB=<MiB>。
    _ab_pin = os.environ.get('SSD_AB_GPU_PIN_LIMIT_MB', '')
    if _ab_pin:
        env['FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB'] = str(_ab_pin)
    else:
        env.pop('FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB', None)
    print('[AB] GPU pin limit env = %s（%s）'
          % (env.get('FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB', '<unset>'),
             '正式口径：默认' if not _ab_pin else '压缩口径：显式 SSD_AB_GPU_PIN_LIMIT_MB'),
          flush=True)
    return env


def server_cmd(args, cache, mode):
    """起服命令。mode: 'H'（always）/ 'M'（never）/ 'M_OFF'（prefix_cache false）。

    参数照 测试/ssd_write_acceptance.py::server_cmd()，v4 时追加
    `--prefix_cache_storage_version 4`（库必须声明 WRITE_V4，否则 Python 侧 fail closed）。
    """
    cmd = [str(args.bin), 'server', str(args.model),
           '--tp', '0,1,2,3', '--gpu_mem_ratio', '0.96',
           '--kv_cache_dtype', 'fp8_e4m3',
           '--speculative_algorithm', 'dflash',
           '--speculative_draft_model_path', str(args.draft),
           '--image_embedding_cache', '2g',
           '--max_batch', '8', '--model_name', args.model_name, '--low_gpu_mem',
           '--host', '0.0.0.0', '--port', str(args.port)]
    if mode == 'M_OFF':
        cmd += ['--prefix_cache', 'false']
        return cmd
    policy = 'always' if mode == 'H' else 'never'
    cmd += ['--prefix_cache', 'true',
            '--prefix_cache_dir', str(cache),
            '--prefix_cache_disk_gb', str(args.disk_gb),
            '--prefix_cache_restore_policy', policy,
            '--prefix_cache_checkpoint_interval', str(args.interval),
            '--prefix_cache_checkpoint_jobs', '8']
    if args.storage_version == 4:
        cmd += ['--prefix_cache_storage_version', '4']
    return cmd


# ===========================================================================
# 请求集：从本项目真机证据自建并落盘
# ===========================================================================
def _content_len(content):
    return len(content) if isinstance(content, str) else len(json.dumps(content, ensure_ascii=False))


def build_requests(args):
    source_dir = Path(args.source_dir).resolve()
    items = []
    seen = set()
    for name in args.pick:
        candidate = Path(name)
        if not candidate.is_absolute():
            candidate = source_dir / (name if name.endswith('.json') else name + '.json')
        candidate = candidate.resolve()
        if not candidate.is_file():
            raise RuntimeError(f'请求来源不存在: {candidate}')
        raw = candidate.read_bytes()
        data = json.loads(raw.decode('utf-8'))
        body_in = data.get('request')
        if not isinstance(body_in, dict) or not body_in.get('messages'):
            raise RuntimeError(f'{candidate} 里没有可用的 request.messages')
        key = candidate.stem
        if key in seen:
            raise RuntimeError(f'请求 key 重复: {key}')
        seen.add(key)
        body = {
            'model': args.model_name,
            'messages': copy.deepcopy(body_in['messages']),
            'temperature': 0,
            'max_tokens': args.max_tokens,
            'stream': False,
        }
        if getattr(args, 'logprobs', False):
            # P4-3（批0-b）：仅显式开 --logprobs 时才带；默认关闭（服务端返回结构未核验）。
            body['logprobs'] = True
            body['top_logprobs'] = 0
        content = (body['messages'][0] or {}).get('content')
        items.append({
            'key': key,
            'source_file': str(candidate),
            'source_sha256': sha256_bytes(raw),
            'source_prompt_tokens': data.get('prompt_tokens'),
            'source_target_tokens': data.get('target_tokens'),
            'prompt_chars': _content_len(content),
            'body': body,
        })
    return {
        'schema': 'ssd-output-ab-requests/1',
        'created_at': now_iso(),
        'generator': {
            'source_dir': str(source_dir),
            'pick': list(args.pick),
            'model_name': args.model_name,
            'max_tokens': args.max_tokens,
            'temperature': 0,
        },
        'requests': items,
    }


def request_signature(generator):
    return (generator.get('source_dir'), tuple(generator.get('pick') or []),
            generator.get('max_tokens'), generator.get('model_name'))


def load_or_build_requests(args, tag_dir, write=True):
    """已有 requests.json 且生成参数一致 → 复用（保证 H/M 用同一批请求）。"""
    path = Path(tag_dir) / 'requests.json'
    built = build_requests(args)
    if path.is_file() and not args.rebuild_requests:
        existing = read_json(path)
        if request_signature(existing.get('generator') or {}) != request_signature(built['generator']):
            raise RuntimeError('已有 requests.json 与本次参数不一致（source-dir/pick/max-tokens/'
                               'model-name）；拒绝用不同请求集比对，如确认重建请加 --rebuild-requests')
        return existing, path
    if write:
        dump(path, built)
    return built, path


# ===========================================================================
# 发请求 / 单阶段执行
# ===========================================================================
def send_request(args, body):
    payload = json.dumps(body, ensure_ascii=False).encode('utf-8')
    req = urllib.request.Request(f'http://127.0.0.1:{args.port}/v1/chat/completions',
                                 data=payload, headers={'Content-Type': 'application/json'})
    start = time.monotonic()
    with urllib.request.urlopen(req, timeout=args.http_timeout) as response:
        result = json.loads(response.read().decode('utf-8'))
    elapsed = time.monotonic() - start
    message = (result.get('choices') or [{}])[0].get('message') or {}
    content = message.get('content')
    if content is None:
        content = ''
    return content, elapsed, (result.get('usage') or {}), result


def send_batch(args, requests, out_dir, tag):
    """串行发一批请求，保存完整输出文本（二进制原样）+ sha256 + usage。"""
    out_dir.mkdir(parents=True, exist_ok=True)
    print(f'[{tag}] 开始发 {len(requests)} 条请求（串行，temperature=0）...', flush=True)
    rows = []
    for item in requests:
        key = item['key']
        content, elapsed, usage, full = send_request(args, item['body'])
        raw = content.encode('utf-8')
        (out_dir / f'out-{key}.txt').write_bytes(raw)
        if getattr(args, 'logprobs', False):
            # P4-3（批0-b）：把**完整响应 JSON**留档，供 token/分布级比对。
            # 注意用 resp-*.json 命名：out-*.json 已被"本条元数据"占用，不能覆盖。
            dump(out_dir / f'resp-{key}.json', full)
            # D6（2026-10-04 用户批准）：服务端实测**不返回 logprobs**
            # （fastllm_completion.py 全部响应路径把它硬编码为 None）。既然分数级层拿不到数，
            # 就**不许静默降级**：显式开了 --logprobs 却拿到 null/缺失 ⇒ 立即硬失败，
            # 避免把"未取得的层"当成"已通过"。
            got = ((full.get('choices') or [{}])[0]).get('logprobs')
            if not got:
                raise RuntimeError(
                    f'--logprobs 已开启，但服务端未返回 logprobs（key={key}）'
                    ' ⇒ 分数级等价层不可用。按 D6 约定硬失败，不静默降级。')
        cached = (usage.get('prompt_tokens_details') or {}).get('cached_tokens')
        row = {
            'key': key, 'sha256': sha256_bytes(raw), 'bytes': len(raw),
            'chars': len(content), 'elapsed_seconds': elapsed,
            'prompt_tokens': usage.get('prompt_tokens'),
            'cached_tokens': cached,
            'completion_tokens': usage.get('completion_tokens'),
            'output_file': f'out-{key}.txt',
        }
        dump(out_dir / f'out-{key}.json', row)
        rows.append(row)
        print(f"[{tag}] {key}: 耗时={elapsed:.1f}s prompt={row['prompt_tokens']} "
              f"cached={cached} completion={row['completion_tokens']} "
              f"bytes={len(raw)} sha={row['sha256'][:16]}", flush=True)
    return rows


def preflight(args, tag_dir, requests):
    """启动前预校验；返回 (facts, problems, warnings)。"""
    facts = {'strict': True, 'checked_at': now_iso(), 'tag_dir': str(tag_dir)}
    problems, warnings = [], []
    for label, path, kind in (('库', args.library, 'file'), ('ftllm', args.bin, 'file'),
                              ('模型', args.model, 'dir'), ('草稿模型', args.draft, 'dir'),
                              ('repo', args.repo, 'dir'), ('请求来源目录', args.source_dir, 'dir')):
        if not path_ok(path, kind):
            problems.append(f'{label}路径不存在({kind}): {path}')
    if port_busy(args.port):
        problems.append(f'端口 {args.port} 已被占用，拒绝启动')
    usage = gpu_group_usage(args.gpu_group)
    facts['gpu_group'] = str(args.gpu_group)
    facts['gpu_usage'] = usage
    if usage.get('verified'):
        if usage.get('total_mib', 0) > 2000:
            problems.append(f'GPU 组 {args.gpu_group} 非空闲: total={usage["total_mib"]} MiB '
                            f'used={usage.get("used_mib")}')
    else:
        warnings.append(f'GPU 组空闲无法核验（nvidia-smi 不可用/无权限）: {usage.get("reason")}')
    try:
        probe = Path(tag_dir)
        while not probe.exists() and probe != probe.parent:
            probe = probe.parent
        free = shutil.disk_usage(probe).free
        need = int(2 * max(args.disk_gb, 0.0) * 1.15 * 1e9) + 10 * 10 ** 9
        facts['disk_probe'] = str(probe)
        facts['disk_free_bytes'] = free
        facts['disk_need_bytes'] = need
        if free < need:
            problems.append(f'磁盘余量不足: free={free / 1e9:.1f}GB < need≈{need / 1e9:.1f}GB ({probe})')
    except Exception as exc:                                     # noqa: BLE001
        warnings.append(f'磁盘余量无法核验: {exc!r}')
    pids = pgrep_ftllm()
    facts['ftllm_pids'] = pids
    if pids is None:
        warnings.append('pgrep -x ftllm 无法核验')
    elif pids:
        problems.append('已有 ftllm 进程在跑（要求先停，只允许停自己保存的 PID）: '
                        + ' '.join(pids))
    facts['requests'] = [{'key': r['key'], 'source_file': r['source_file'],
                          'prompt_chars': r['prompt_chars']} for r in requests]
    return facts, problems, warnings


def run_pass(args, requests, cache, mode, out_dir, label, drain_timeout=180.0):
    """起一次服务、发一批请求、存盘、SIGTERM 停服。返回 rows。"""
    out_dir = Path(out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    # 临时/缓存目录先建好，避免 TMPDIR/CUDA_CACHE_PATH 指向不存在的目录
    for sub in ('tmp', 'cuda-cache', 'xdg-cache', 'triton-cache'):
        (Path(args.tag_dir) / sub).mkdir(parents=True, exist_ok=True)
    env = environment(args)
    cmd = server_cmd(args, cache, mode)
    dump(out_dir / 'command.json', cmd)
    server = None
    try:
        server = start_server(args, cmd, env, out_dir / 'server.log', out_dir / 'server.pid')
        rows = send_batch(args, requests, out_dir, label)
        totals = wait_drain(out_dir / 'server.log', server, timeout=drain_timeout)
        durable = wait_for_durable(out_dir / 'server.log', server)
        dump(out_dir / 'drain.json', {'enqueue_commit': totals, 'durable_lines': durable})
        print(f'[{label}] 排空: enqueued={totals["enqueued"]} committed={totals["committed"]} '
              f'already_present={totals["already_present"]} write_skipped={len(totals["write_skipped"])} '
              f'计入失败={totals["write_failed"]} 跳过口径={skip_mode_label()} '
              f'v4-durable={durable}', flush=True)
        return rows
    finally:
        if server is not None:
            code = stop_server(server, timeout=args.shutdown_timeout)
            print(f'[{label}] 已 SIGTERM 停服 code={code}', flush=True)
            dump(out_dir / 'stop.json', {'exit_code': code, 'stopped_at': now_iso()})


def phase_H(args, requests):
    phase_dir = Path(args.tag_dir) / 'H'
    phase_dir.mkdir(parents=True, exist_ok=True)
    cache = Path(args.cache_root) / 'cache-H'
    result = {'phase': 'H', 'started_at': now_iso(), 'cache_dir': str(cache),
              'restore_policy': 'always'}
    if args.skip_warm:
        if not cache.exists():
            raise RuntimeError(f'--skip-warm 需要已存在的 H 缓存目录: {cache}')
        result['warm'] = 'skipped'
    else:
        rows = run_pass(args, requests, cache, 'H', phase_dir / 'warm', 'H/warm')
        result['warm'] = {'cached_tokens': [r['cached_tokens'] for r in rows]}
    rows = run_pass(args, requests, cache, 'H', phase_dir / 'hit', 'H/hit')
    result['requests'] = rows
    result['hit_ok'] = all((r['cached_tokens'] or 0) > 0 for r in rows)
    result['finished_at'] = now_iso()
    dump(phase_dir / 'phase.json', result)
    dump(Path(args.tag_dir) / 'H-summary.json', result)
    if not result['hit_ok']:
        print('[H][警告] 有请求 cached_tokens=0，未观测到真正命中；比对将判无效'
              '（如只是要排查可加 --allow-no-hit）', flush=True)
    return result


def phase_H2(args, requests):
    """P4-1（批0-b）：H 的**自一致基线**——复用 H 的缓存，再跑一次命中重放。

    为什么要它：若 H 自己两次都不逐字节相同（同缓存、同输入），那么"H vs M 逐字节一致"
    这条门**从原理上就不可判定**，必须改走分数级等价（合同 §8 第 4 条）。这一步只多起一次服务。
    """
    h_cache = Path(args.cache_root) / 'cache-H'
    if not h_cache.exists():
        raise RuntimeError(f'H2 需要已存在的 H 缓存目录（请先跑 --phase H）: {h_cache}')
    phase_dir = Path(args.tag_dir) / 'H2'
    phase_dir.mkdir(parents=True, exist_ok=True)
    result = {'phase': 'H2', 'started_at': now_iso(), 'cache_dir': str(h_cache),
              'restore_policy': 'always', 'purpose': 'H 自一致基线（复用 H 缓存）'}
    rows = run_pass(args, requests, h_cache, 'H', phase_dir / 'hit', 'H2/hit')
    result['requests'] = rows
    result['hit_ok'] = all((r['cached_tokens'] or 0) > 0 for r in rows)
    result['finished_at'] = now_iso()
    dump(phase_dir / 'phase.json', result)
    dump(Path(args.tag_dir) / 'H2-summary.json', result)
    return result


def phase_M(args, requests):
    phase_dir = Path(args.tag_dir) / 'M'
    phase_dir.mkdir(parents=True, exist_ok=True)
    cache = Path(args.cache_root) / 'cache-M'
    mode = 'M_OFF' if args.m_prefix_cache_off else 'M'
    result = {'phase': 'M', 'started_at': now_iso(), 'cache_dir': str(cache),
              'restore_policy': 'never' if mode == 'M' else 'prefix_cache=false',
              'prefix_cache': mode != 'M_OFF'}
    rows = run_pass(args, requests, cache, mode, phase_dir, 'M')
    result['requests'] = rows
    result['miss_ok'] = all((r['cached_tokens'] or 0) == 0 for r in rows)
    result['finished_at'] = now_iso()
    dump(phase_dir / 'phase.json', result)
    dump(Path(args.tag_dir) / 'M-summary.json', result)
    if not result['miss_ok']:
        print('[M][警告] 有请求 cached_tokens>0，基线被污染', flush=True)
    return result


# ===========================================================================
# 比对（逐字节）
# ===========================================================================
def _answer_of(raw):
    """P4-5（批0-b）：**答案级等价的代理**——取正文最后一段非空行并归一化空白。

    诚实标注：这只是轻量代理，**不等于**业界 gsm8k / lm_eval 的分数级评测；
    合同 §8 第 4 条要求的是后者。这里先给出"可自动计算的近似"，供 H/M 分叉时参考。
    """
    text = raw.decode('utf-8', errors='replace')
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    return ' '.join((lines[-1] if lines else '').split())


def first_difference(left, right):
    n = min(len(left), len(right))
    for i in range(n):
        if left[i] != right[i]:
            return {'type': 'content', 'byte_offset': i, 'same_prefix_bytes': i,
                    'left_byte': left[i], 'right_byte': right[i]}
    if len(left) != len(right):
        return {'type': 'length', 'byte_offset': n,
                'left_len': len(left), 'right_len': len(right),
                'left_tail_hex': left[n:n + 32].hex(), 'right_tail_hex': right[n:n + 32].hex()}
    return None


def _context(raw, offset, width=60):
    lo = max(0, offset - width)
    hi = min(len(raw), offset + width)
    return raw[lo:hi].decode('utf-8', errors='replace')


def phase_skip_failures(tag_dir):
    """汇总 H/warm、H/hit、M 三份 drain.json 里"计入失败的 write_skipped"。

    严格档（默认）下这是所有 write_skipped；宽容档只有白名单外的。缺文件记 None（不猜）。
    """
    total, detail = 0, {}
    for rel in ('H/warm', 'H/hit', 'M'):
        path = Path(tag_dir) / rel / 'drain.json'
        if not path.is_file():
            detail[rel] = None
            continue
        try:
            totals = read_json(path).get('enqueue_commit') or {}
        except Exception:                                        # noqa: BLE001
            detail[rel] = None
            continue
        count = int(totals.get('write_failed') or 0)
        detail[rel] = count
        total += count
    return total, detail


def compare_phases(args):
    phase_h = Path(args.tag_dir) / 'H'
    phase_h2 = Path(args.tag_dir) / 'H2'      # P4-1（批0-b）：H 的自一致基线（可选阶段）
    phase_m = Path(args.tag_dir) / 'M'
    requests_path = Path(args.tag_dir) / 'requests.json'
    if not requests_path.is_file():
        raise RuntimeError(f'缺少请求集（应先跑 H/M 阶段）: {requests_path}')
    requests = read_json(requests_path)['requests']

    def summary(name):
        path = Path(args.tag_dir) / f'{name}-summary.json'
        return read_json(path) if path.is_file() else {}

    h_summary, m_summary = summary('H'), summary('M')
    hit_ok = h_summary.get('hit_ok') if h_summary else None
    miss_ok = m_summary.get('miss_ok') if m_summary else None

    rows, mismatch = [], 0
    for item in requests:
        key = item['key']
        h_path = phase_h / 'hit' / f'out-{key}.txt'
        m_path = phase_m / f'out-{key}.txt'
        h2_path = phase_h2 / 'hit' / f'out-{key}.txt'
        row = {'key': key, 'h_file': str(h_path), 'm_file': str(m_path),
               'h2_file': str(h2_path) if h2_path.is_file() else None}
        if not h_path.is_file() or not m_path.is_file():
            row.update({'status': 'MISSING', 'reason': 'H 或 M 输出文件缺失'})
            mismatch += 1
            rows.append(row)
            continue
        hb, mb = h_path.read_bytes(), m_path.read_bytes()
        h2b = h2_path.read_bytes() if h2_path.is_file() else None
        row.update({'h_bytes': len(hb), 'm_bytes': len(mb),
                    'h_sha256': sha256_bytes(hb), 'm_sha256': sha256_bytes(mb),
                    'identical': hb == mb,
                    'h_self_identical': (hb == h2b) if h2b is not None else None,
                    'h_self_answer_identical': (_answer_of(hb) == _answer_of(h2b))
                                               if h2b is not None else None,
                    'answer_agreement': _answer_of(hb) == _answer_of(mb)})
        if h2b is not None:
            row['h2_sha256'] = sha256_bytes(h2b)
        if hb == mb:
            row['status'] = 'IDENTICAL'
        else:
            mismatch += 1
            diff = first_difference(hb, mb)
            diff['left_context'] = _context(hb, diff['byte_offset'])
            diff['right_context'] = _context(mb, diff['byte_offset'])
            # P4-4（批0-b）：分叉量——差异字节数 / 占比（相对较长一侧）/ 相同前缀长度。
            n = min(len(hb), len(mb))
            diff['diff_byte_count'] = (sum(1 for i in range(n) if hb[i] != mb[i])
                                       + abs(len(hb) - len(mb)))
            diff['diff_ratio'] = round(diff['diff_byte_count'] / max(1, max(len(hb), len(mb))), 6)
            row['status'] = 'DIFF'
            row['first_difference'] = diff
        rows.append(row)

    # P4-1（批0-b）：H 自一致基线。H1 != H2 ⇒ "H vs M 逐字节一致"这条门**从原理上不可判定**。
    # D6（2026-10-04 用户批准，推荐方案 A）：门④改**两层**判据 ——
    #   第 1 层（证据层）字节一致：只记录、只作旁证，H 自身不可复现时该层不判生死；
    #   第 2 层（判定层）答案级：以 H-vs-H2 的答案级一致数作**噪声底**，要求 H-vs-M 不差于它；
    #   样本量 n < SAMPLE_MIN ⇒ 判 INVALID（拒绝盖章）——小样本上的"一致"没有统计意义。
    #   分数级（logprob）层：服务端实测不返回 ⇒ **声明不可用**；若显式开 --logprobs 拿到 null，
    #   send_batch 已硬失败（不静默降级）。
    # 业界参照（已读全文）：lm-eval-harness #3831 —— 业界用**配对检验**（McNemar／paired bootstrap）
    #   且必须**逐样本**；vLLM 官方《Reproducibility》——默认不保证可复现，要复现须开 batch invariance。
    #   本脚本当前只有"正文末段非空行归一化"这一**代理**，故如实标注为代理，**不等于**业界分数级评测。
    self_rows = [r for r in rows if r.get('h_self_identical') is not None]
    h_self_ok = all(r['h_self_identical'] for r in self_rows) if self_rows else None
    answer_agree = sum(1 for r in rows if r.get('answer_agreement'))
    answer_total = sum(1 for r in rows if 'answer_agreement' in r)
    floor_rows = [r for r in rows if r.get('h_self_answer_identical') is not None]
    floor_agree = sum(1 for r in floor_rows if r['h_self_answer_identical'])
    floor_total = len(floor_rows)
    sample_n = min(answer_total, floor_total)
    all_identical = (mismatch == 0 and answer_total > 0
                     and all(r.get('identical') for r in rows if r.get('identical') is not None))
    # 生产默认 300；仅 --selftest 传小值（见 --gate4-sample-min 帮助）。
    SAMPLE_MIN = int(getattr(args, 'gate4_sample_min', 300) or 300)

    skip_failed, skip_detail = phase_skip_failures(args.tag_dir)

    if skip_failed:
        verdict, code = 'FAIL(write_skipped>0)', 1
    elif hit_ok is False and not args.allow_no_hit:
        verdict, code = 'INVALID(未观测到H命中)', 3
    elif miss_ok is False and not args.allow_no_hit:
        verdict, code = 'INVALID(M基线被污染)', 3
    elif hit_ok is None or miss_ok is None:
        verdict, code = 'INVALID(缺少阶段摘要)', 3
    elif all_identical:
        # 2026-10-04 用户拍板：门④ 以**字节级一致**为准。
        # 理由：字节级逐条一致是最强证据，不需要统计功效；样本量下限（默认 300）只针对
        # 更弱的"答案级代理"路径（下一条分支）。原实现把它排在字节级之前 ⇒
        # 出现"字节级 0 不一致，却因 n<300 判 INVALID"（t1-i256-a4 实测 n=4）。
        # 业界做法（**归纳，非逐字引文**）：SGLang/vLLM 的缓存一致性以逐 token/逐字节等价比对为主；
        # 300 样本配对检验（lm-eval #3831，本会话已全文读过）针对的是**准确率类指标**的统计功效，
        # 不是"缓存是否篡改输出"。⚠️ 如实声明未读：MLPerf inference_rules.adoc 与
        # vLLM batch_invariance.md（当时 raw.githubusercontent 取不到、curl 无网）。
        verdict, code = (f'PASS(字节级逐条一致 {len(rows)} 条 —— 最强证据；'
                         f'答案级 n={sample_n} 仅作参考，其 {SAMPLE_MIN} 下限不适用于本路径)'), 0
    elif sample_n < SAMPLE_MIN:
        verdict, code = (f'INVALID(字节级不一致且样本不足 n={sample_n} < {SAMPLE_MIN} '
                         '⇒ 只能退到答案级，而答案级不可判定；需扩样本或改用业界分数级评测)'), 3
    elif h_self_ok is True and answer_agree >= floor_agree:
        verdict, code = (f'PASS(仅答案级等价：H-vs-M {answer_agree}/{answer_total} ≥ 噪声底 '
                         f'H-vs-H2 {floor_agree}/{floor_total}；字节级不一致 {mismatch} 条；'
                         '分数级层服务端不返回 logprobs ⇒ 声明不可用)'), 0
    else:
        verdict, code = (f'FAIL(H-vs-M 答案级 {answer_agree}/{answer_total} 差于噪声底 '
                         f'H-vs-H2 {floor_agree}/{floor_total}；字节级不一致 {mismatch} 条)'), 1

    report = {
        'verdict': verdict, 'exit_code': code, 'compared_at': now_iso(),
        'requests_sha256': sha256_file(requests_path),
        'H_hit_ok': hit_ok, 'M_miss_ok': miss_ok,
        'identical_count': len(rows) - mismatch, 'mismatch_count': mismatch,
        # P4-1 / P4-5（批0-b）
        'h_self_consistent': h_self_ok,
        'h2_rows_compared': len(self_rows),
        'answer_agreement_proxy': {'agree': answer_agree, 'total': answer_total,
                                   'note': '轻量代理（正文末段非空行归一化比较），'
                                           '不等于业界 gsm8k/lm_eval 分数级评测'},
        # D6（2026-10-04 用户批准）：门④两层判据的判定量，全部落进报告，便于外部复核。
        'gate4_two_layer': {
            'sample_n': sample_n, 'sample_min': SAMPLE_MIN,
            'layer1_bytes_identical': all_identical,
            'layer1_mismatch_count': mismatch,
            'layer2_noise_floor': {'agree': floor_agree, 'total': floor_total,
                                   'source': 'H1 vs H2（同缓存同请求跑两次）＝引擎自身噪声底'},
            'layer2_h_vs_m': {'agree': answer_agree, 'total': answer_total},
            'layer3_score_level': 'unavailable：服务端不返回 logprobs'
                                  '（fastllm_completion.py 硬编码 None）；开了 --logprobs 拿到 null 即硬失败',
        },
        'skip_mode': skip_mode_label(),
        'skipped_counted_as_failure': skip_failed,
        'skipped_by_phase': skip_detail,
        'rows': rows,
    }
    dump(Path(args.tag_dir) / 'compare.json', report)

    lines = [f'SSD 输出一致性比对  verdict={verdict}  时间={report["compared_at"]}',
             f'请求集 sha256={report["requests_sha256"]}',
             f'H 命中观测={hit_ok}  M 不命中观测={miss_ok}',
             f'write_skipped 计入失败={skip_failed}（{skip_detail}）  跳过口径={skip_mode_label()}',
             f'一致 {report["identical_count"]}/{len(rows)} 条',
             f'H 自一致(H1 vs H2)={h_self_ok}（可比 {len(self_rows)} 条）  '
             f'答案级一致(代理)={answer_agree}/{answer_total}', '']
    # D6（2026-10-04）：两层判据的判定量逐条打印，禁止只藏在 json 里。
    lines.append(f'[门④两层] 样本量 n={sample_n}（下限 {SAMPLE_MIN}）  '
                 f'第1层字节级一致={all_identical}（不一致 {mismatch} 条）')
    lines.append(f'[门④两层] 第2层答案级：H-vs-M {answer_agree}/{answer_total}  '
                 f'vs 噪声底 H-vs-H2 {floor_agree}/{floor_total}')
    lines.append('[门④两层] 第3层分数级(logprob)：**不可用**——服务端不返回 logprobs；'
                 '开了 --logprobs 拿到 null 即硬失败（不静默降级）')
    lines.append('')
    if h_self_ok is False:
        lines.append('⚠️ H 自身两次都不逐字节相同 ⇒ 字节级口径不可判定，'
                     '按 D6 两层判据只看第 2 层（答案级 vs 噪声底），勿把引擎自身不稳说成缓存导致分叉。')
        lines.append('')
    for row in rows:
        if row['status'] == 'MISSING':
            lines.append(f"[缺失] {row['key']}: {row['reason']}")
            continue
        mark = '一致' if row['identical'] else '不一致'
        lines.append(f"[{mark}] {row['key']}: H={row['h_sha256'][:16]} M={row['m_sha256'][:16]} "
                     f"bytes {row['h_bytes']}/{row['m_bytes']}")
        diff = row.get('first_difference')
        if diff:
            if diff['type'] == 'content':
                lines.append(f"         首处差异 @ 字节 {diff['byte_offset']}："
                             f"H=0x{diff['left_byte']:02x} M=0x{diff['right_byte']:02x}")
            else:
                lines.append(f"         长度差异 @ 字节 {diff['byte_offset']}："
                             f"H={diff['left_len']} M={diff['right_len']}")
            lines.append(f"         H 上下文: {diff['left_context']!r}")
            lines.append(f"         M 上下文: {diff['right_context']!r}")
    text = '\n'.join(lines) + '\n'
    (Path(args.tag_dir) / 'compare.txt').write_text(text, encoding='utf-8')
    print(text, flush=True)
    return code


# ===========================================================================
# 静态自检：不启动服务、不碰 GPU，用构造的假输出验证比对逻辑
# ===========================================================================
def selftest(args):
    stamp = datetime.now().strftime('%Y%m%d-%H%M%S')
    work = Path(args.run_dir).resolve() / f'selftest-{stamp}'
    h_dir, m_dir = work / 'H' / 'hit', work / 'M'
    h2_dir = work / 'H2' / 'hit'      # D6：H 的自一致基线（噪声底）；本自检里令 H2 ≡ H
    h_dir.mkdir(parents=True, exist_ok=False)
    m_dir.mkdir(parents=True, exist_ok=True)
    h2_dir.mkdir(parents=True, exist_ok=True)

    same = '缓存命中输出一致。\n第二行同样的文本。'.encode('utf-8')
    prefix = '缓存命中'.encode('utf-8')                       # 12 字节
    diff_left = prefix + b'LEFT' + '尾巴'.encode('utf-8')
    diff_right = prefix + b'RGHT' + '尾巴'.encode('utf-8')    # 首处差异 @ 字节 12
    long_left = '前缀一致但H更长'.encode('utf-8')
    long_right = '前缀一致'.encode('utf-8')                   # 长度差异 @ 字节 12

    for name, data in (('same', same), ('diff', diff_left), ('short', long_left)):
        (h_dir / f'out-{name}.txt').write_bytes(data)
        (h2_dir / f'out-{name}.txt').write_bytes(data)   # D6：H2 ≡ H ⇒ 噪声底为 100%
    for name, data in (('same', same), ('diff', diff_right), ('short', long_right)):
        (m_dir / f'out-{name}.txt').write_bytes(data)
    (work / 'requests.json').write_text(json.dumps(
        {'requests': [{'key': k} for k in ('same', 'diff', 'short')]}, ensure_ascii=False),
        encoding='utf-8')
    # 构造为"已观测命中/不命中"，让自检的 verdict 只由字节是否一致决定
    (work / 'H-summary.json').write_text(json.dumps({'hit_ok': True}), encoding='utf-8')
    (work / 'M-summary.json').write_text(json.dumps({'miss_ok': True}), encoding='utf-8')

    probe = copy.copy(args)
    probe.tag_dir = str(work)
    probe.allow_no_hit = False
    probe.gate4_sample_min = 3        # D6：仅自检用；生产默认 300
    code = compare_phases(probe)
    report = read_json(work / 'compare.json')
    rows = {r['key']: r for r in report['rows']}
    two = report['gate4_two_layer']
    expectations = [
        ('一致→IDENTICAL', rows['same']['status'] == 'IDENTICAL'),
        ('不一致→DIFF', rows['diff']['status'] == 'DIFF'),
        ('不一致首处位置=12', rows['diff']['first_difference']['byte_offset'] == 12),
        ('不一致→FAIL(code=1)', code == 1 and report['verdict'].startswith('FAIL')),
        ('长度差异→DIFF', rows['short']['status'] == 'DIFF'),
        ('长度差异类型=length', rows['short']['first_difference']['type'] == 'length'),
        ('D6 噪声底 H-vs-H2 = 3/3',
         (two['layer2_noise_floor']['agree'], two['layer2_noise_floor']['total']) == (3, 3)),
        ('D6 第1层字节级一致=False', two['layer1_bytes_identical'] is False),
        ('D6 第3层分数级=unavailable', str(two['layer3_score_level']).startswith('unavailable')),
    ]
    print('\n==== 静态自检（第一组：含不一致，应 FAIL）====', flush=True)
    all_ok = True
    for name, ok in expectations:
        print(f'  [{"OK" if ok else "FAIL"}] {name}', flush=True)
        all_ok = all_ok and ok

    # 第二组：把 M 的 diff/short 覆盖成与 H 相同 → 应 PASS
    for name in ('diff', 'short'):
        (m_dir / f'out-{name}.txt').write_bytes((h_dir / f'out-{name}.txt').read_bytes())
    code2 = compare_phases(probe)
    report2 = read_json(work / 'compare.json')
    ok2 = (code2 == 0 and report2['verdict'].startswith('PASS')
           and report2['identical_count'] == 3)
    print(f'  [{"OK" if ok2 else "FAIL"}] 全部一致→PASS(code=0)', flush=True)
    all_ok = all_ok and ok2

    # 第三组（2026-10-04 口径变更后重写）：门④ 以**字节级一致**为准
    #   3a：全部一致 + 样本下限 4（> 现有 3 条）⇒ **PASS**
    #       （字节级逐条一致是最强证据，不需要统计功效；旧口径在此判 INVALID 是错的）
    probe3 = copy.copy(probe)
    probe3.gate4_sample_min = 4
    code3 = compare_phases(probe3)
    report3 = read_json(work / 'compare.json')
    ok3 = (code3 == 0 and report3['verdict'].startswith('PASS')
           and report3['gate4_two_layer']['sample_n'] == 3)
    print(f'  [{"OK" if ok3 else "FAIL"}] 字节级全一致＋样本不足(3<4)→PASS(code=0)',
          flush=True)
    all_ok = all_ok and ok3

    #   3b：把 M 的 diff 改回不一致 + 样本下限 4 ⇒ **INVALID**
    #       （样本量下限只对更弱的"答案级"路径生效）
    (m_dir / 'out-diff.txt').write_bytes(b'DELIBERATELY-DIFFERENT-PAYLOAD-0123456789')
    probe4 = copy.copy(probe)
    probe4.gate4_sample_min = 4
    code4 = compare_phases(probe4)
    report4 = read_json(work / 'compare.json')
    ok4 = (code4 == 3 and report4['verdict'].startswith('INVALID')
           and report4['gate4_two_layer']['sample_n'] == 3)
    print(f'  [{"OK" if ok4 else "FAIL"}] 字节级不一致＋样本不足(3<4)→INVALID(code=3)',
          flush=True)
    all_ok = all_ok and ok4

    final = {'selftest_passed': all_ok,
             'expectations': {n: bool(o) for n, o in expectations},
             'small_sample_identical_verdict': report3['verdict'],
             'small_sample_mismatch_verdict': report4['verdict'],
             'all_identical_verdict': report2['verdict'], 'work_dir': str(work)}
    dump(work / 'selftest.json', final)
    print(f"\n自检{'通过' if all_ok else '未通过'}；临时目录：{work}", flush=True)

    # 依约束：临时文件移入项目内回收站（不删除任何东西）
    trash = TRASH_ROOT / datetime.now().strftime('%Y%m%d')
    trash.mkdir(parents=True, exist_ok=True)
    target = trash / work.name
    if target.exists():
        target = trash / f'{work.name}-{os.getpid()}'
    shutil.move(str(work), str(target))
    print(f'临时文件已移入回收站（未删除）：{target}', flush=True)
    return 0 if all_ok else 1


# ===========================================================================
# 主流程
# ===========================================================================
def resolve_mode(args):
    if args.phase:
        return args.phase
    if args.compare:
        return 'compare'
    if args.selftest:
        return 'selftest'
    if args.build_requests:
        return 'build-requests'
    return None


def main():
    ap = argparse.ArgumentParser(
        description='SSD 缓存命中(H) vs 不命中(M) 输出逐字节一致性验收（v4）',
        formatter_class=argparse.ArgumentDefaultsHelpFormatter)
    ap.add_argument('--phase', choices=('H', 'H2', 'M', 'compare', 'build-requests', 'selftest'),
                    default=None, help='H=命中阶段(restore always, 先预热再重启重放)；'
                                       'H2=再跑一次命中重放（H 的自一致基线，复用 H 的缓存；'
                                       '批0-b/P4-1）；M=不命中阶段(restore never)；compare=比对；'
                                       'build-requests=只构建请求集；selftest=静态自检')
    ap.add_argument('--compare', action='store_true', help='等价于 --phase compare')
    ap.add_argument('--selftest', action='store_true', help='等价于 --phase selftest（不启动服务）')
    ap.add_argument('--build-requests', action='store_true', help='等价于 --phase build-requests')
    ap.add_argument('--run-dir', default=str(DEFAULT_RUN_DIR),
                    help='本次运行输出根目录（绝对路径）；实际产物在 <run-dir>/<tag>/')
    ap.add_argument('--tag', default='output-ab', help='本次运行的标签（小写字母/数字/下划线/横线）')
    ap.add_argument('--port', type=int, default=8081, help='服务端口')
    ap.add_argument('--gpu-group', default='5,6,7,8,9',
                    help="GPU 组：'0'→0-4，'1'→5-9，或显式设备表如 5,6,7,8,9")
    ap.add_argument('--repo', default=str(DEFAULT_REPO), help='被测 worktree 路径（绝对）')
    ap.add_argument('--library', default=str(DEFAULT_LIBRARY), help='实际要加载的 .so（绝对）')
    ap.add_argument('--bin', default=str(DEFAULT_BIN), help='ftllm 可执行文件（绝对）')
    ap.add_argument('--model', default=str(DEFAULT_MODEL), help='主模型目录（绝对）')
    ap.add_argument('--draft', default=str(DEFAULT_DRAFT), help='DFlash 草稿模型目录（绝对）')
    ap.add_argument('--model-name', default=DEFAULT_MODEL_NAME, help='请求体与服务的 model 名')
    ap.add_argument('--max-tokens', type=int, default=512,
                    help='每条请求的生成上限（批0-b/P4-2：由 128 提到 512，'
                         '让 H/M 比对覆盖足够长的生成段，128 太短测不出长程漂移）')
    ap.add_argument('--interval', type=int, default=2048, help='前缀检查点间隔(token)')
    ap.add_argument('--disk-gb', type=float, default=64.0, help='每阶段缓存磁盘配额 GB')
    ap.add_argument('--storage-version', type=int, choices=(3, 4), default=4,
                    help='3=旧容器格式；4=新 manifest-tree 格式（本次验收用 4）')
    ap.add_argument('--source-dir', default=str(EVIDENCE_R9),
                    help='请求集来源目录（本项目真机证据，绝对路径）')
    ap.add_argument('--pick', nargs='+', default=DEFAULT_PICK,
                    help='从 --source-dir 取哪些 *.json（默认最短/中/较长/最长各一条）')
    ap.add_argument('--rebuild-requests', action='store_true',
                    help='忽略已有 requests.json，按本次参数重建（会改变请求集，H/M 需一致）')
    ap.add_argument('--m-prefix-cache-off', action='store_true',
                    help="M 阶段改用 --prefix_cache false（字面意义的'不开缓存'基线）")
    ap.add_argument('--skip-warm', action='store_true',
                    help='H 阶段跳过预热（要求 H 缓存目录已存在且已写盘）')
    ap.add_argument('--allow-no-hit', action='store_true',
                    help='即使未观测到 H 命中/M 未命中污染，也按字节是否一致给结论')
    ap.add_argument('--overwrite', action='store_true', help='允许覆盖已存在的阶段产物')
    ap.add_argument('--dry-run', action='store_true', help='只打印命令与请求集，不启动任何服务')
    ap.add_argument('--startup-timeout', type=float, default=300.0, help='服务启动等待秒数')
    ap.add_argument('--shutdown-timeout', type=float, default=60.0, help='SIGTERM 后等待秒数（超时不强杀）')
    ap.add_argument('--http-timeout', type=float, default=3600.0, help='单请求 HTTP 超时秒数')
    ap.add_argument('--allow-benign-skip', action='store_true',
                    help='调试档：把 checkpoint_queue_limit/host_budget/gpu_pin_budget/queue_limit '
                         '当"良性跳过"不计失败（默认严格：所有 write_skipped 都算失败）。'
                         '等价环境变量 SSD_ALLOW_BENIGN_SKIP=1')
    ap.add_argument('--logprobs', action='store_true',
                    help='（批0-b/P4-3）请求体里打开 logprobs，并把**响应 JSON** 一并落盘'
                         '（out-<key>.json）供 token/分布级比对；默认关闭——'
                         '服务端 logprobs 的返回结构本项目尚未核验，T2 主链默认不开以免请求失败')
    ap.add_argument('--gate4-sample-min', type=int, default=300,
                    help='（D6，2026-10-04）门④两层判据的**样本量下限**：n 低于该值一律判 INVALID'
                         '（拒绝盖章）。生产默认 300；仅 CPU 级 --selftest 才可传小值，'
                         '以免默认口径被悄悄放宽。')
    args = ap.parse_args()

    global ALLOW_BENIGN_SKIP
    if args.allow_benign_skip:
        ALLOW_BENIGN_SKIP = True
    print(f'[口径] write_skipped 判定档位={skip_mode_label()}'
          f'（严格=任何 reason 的 write_skipped 都算失败）', flush=True)

    mode = resolve_mode(args)
    if mode is None:
        ap.error('必须指定 --phase H|M|compare|build-requests|selftest'
                 '（或 --compare/--selftest/--build-requests）')
    if not re.fullmatch(r'[a-z0-9_-]+', args.tag):
        raise ValueError('tag 只允许小写字母、数字、下划线与横线')

    if mode == 'selftest':
        return selftest(args)

    require_absolute(args.run_dir, '--run-dir')
    require_absolute(args.source_dir, '--source-dir')
    args.tag_dir = str(Path(args.run_dir).resolve() / args.tag)

    if mode == 'build-requests':
        doc, path = load_or_build_requests(args, args.tag_dir, write=True)
        print(f'已写请求集 {path}')
        for item in doc['requests']:
            print(f"  {item['key']}: chars={item['prompt_chars']} "
                  f"source_prompt_tokens={item['source_prompt_tokens']} <- {item['source_file']}")
        return 0

    if mode == 'compare':
        return compare_phases(args)

    # 阶段 H / M
    for label, value in (('--library', args.library), ('--repo', args.repo),
                         ('--model', args.model), ('--draft', args.draft), ('--bin', args.bin)):
        require_absolute(value, label)
    Path(args.tag_dir).mkdir(parents=True, exist_ok=True)
    args.cache_root = str(Path(args.tag_dir))

    doc, requests_path = load_or_build_requests(args, args.tag_dir, write=True)
    requests = doc['requests']
    requests_sha = sha256_file(requests_path)

    if args.dry_run:
        env = environment(args)
        dry_cache = Path(args.tag_dir) / ('cache-H' if mode in ('H', 'H2') else f'cache-{mode}')
        cmd = server_cmd(args, dry_cache,
                         'H' if mode in ('H', 'H2') else ('M_OFF' if args.m_prefix_cache_off else 'M'))
        print('=== DRY-RUN：不启动任何服务 ===')
        print('tag_dir      :', args.tag_dir)
        print('requests.json:', requests_path, 'sha256=', requests_sha)
        for item in requests:
            print(f"  {item['key']}: chars={item['prompt_chars']} "
                  f"source_prompt_tokens={item['source_prompt_tokens']} <- {item['source_file']}")
        print('CUDA_VISIBLE_DEVICES=', env['CUDA_VISIBLE_DEVICES'], ' PYTHONPATH=', env['PYTHONPATH'])
        print('server_cmd   :', ' '.join(cmd))
        return 0

    facts, problems, warnings = preflight(args, args.tag_dir, requests)
    write_json_atomic(Path(args.tag_dir) / 'preflight.json',
                      {'facts': facts, 'problems': problems, 'warnings': warnings})
    for warning in warnings:
        print(f'[预检][警告] {warning}', flush=True)
    if problems:
        raise RuntimeError('输入预校验失败，拒绝启动:\n  - ' + '\n  - '.join(problems))

    usage = facts.get('gpu_usage') or {}
    args.gpu_baseline_mib = usage.get('total_mib') if usage.get('verified') else None

    phase_dir = Path(args.tag_dir) / mode
    if phase_dir.exists() and any(phase_dir.glob('**/out-*.json')) and not args.overwrite:
        raise RuntimeError(f'阶段产物已存在（拒绝覆盖证据，如确认请加 --overwrite）: {phase_dir}')

    fingerprint = {'library': str(Path(args.library).resolve()),
                   'library_sha256': sha256_file(args.library) if Path(args.library).is_file() else None,
                   'requests_sha256': requests_sha, 'gpu_group': str(args.gpu_group),
                   'port': args.port, 'storage_version': args.storage_version,
                   'model': str(args.model), 'draft': str(args.draft),
                   'interval': args.interval, 'disk_gb': args.disk_gb,
                   'max_tokens': args.max_tokens, 'model_name': args.model_name,
                   'skip_mode': skip_mode_label(), 'allow_benign_skip': bool(ALLOW_BENIGN_SKIP),
                   'tag': args.tag, 'phase': mode, 'started_at': now_iso()}
    dump(Path(args.tag_dir) / f'{mode}-manifest.json', fingerprint)

    closeout_problems = []
    try:
        if mode == 'H':
            phase_H(args, requests)
        elif mode == 'H2':
            phase_H2(args, requests)          # P4-1（批0-b）：H 的自一致基线，复用 H 缓存
        else:
            phase_M(args, requests)
    finally:
        closeout, closeout_problems = closeout_check(args)
        dump(phase_dir / 'closeout.json', closeout)
        report_closeout(closeout)
    if closeout_problems:
        raise RuntimeError('收尾核对失败（§18.4）: ' + '; '.join(closeout_problems))
    print(f'COMPLETE phase={mode} dir={args.tag_dir}', flush=True)
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except SystemExit:
        raise
    except KeyboardInterrupt:
        print('\n[中断] 收到 KeyboardInterrupt；已由各阶段的 finally 停服/收尾', flush=True)
        sys.exit(130)
    except BaseException as exc:                                 # noqa: BLE001
        print(f'[失败] {type(exc).__name__}: {exc}', flush=True)
        sys.exit(2)
