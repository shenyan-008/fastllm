#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""随机分段真实流量场景：SSD 前缀缓存长上下文验收（用户 2026-10-01 裁定 B 方案）。

用户口径（原话）：实机不可能"直接 256K 开干"；真实流量是一串**长短不一的随机分段请求**
（如 5K 5K 3K 3K 4K 8K 30K 6K 12K 这种），长上下文只能靠**多轮累积**长出来。

本场景因此由三条车道组成，全部是随机分段（种子固定、写进 manifest，可复现）：
  lane A 随机流量：16 条串行请求，长度按混合分布随机抽（3K–12K 为主，少量 12K–65K），
         资料起点也随机（随机分段，不是从头截断）；前缀各不相同 ⇒ 各自独立落盘、各自成根。
  lane C 混合并发：3 条不同随机长度的请求同时发（模拟多用户并发、长短混在一起）。
  lane B 多轮累积：从几 K 起步，一段接一段把随机分段接到同一段对话后面（每轮重发整段对话，
         前缀复用），**一直累积到 256K**（段数由累积量决定，通常十几段）。

判据（批0 后的口径；编号一律以 ONE-RUN-CONTRACT.md §1 的**合同门号**为准，不用旧的自编号）：
  ① 零丢点：write_skipped 按 reason 分别 0、capture_skipped = 0、degraded = 0、expected == durable；
  ② 可持续：μ ≤ λ/1.2 **且 p99 ≤ 10 s**（λ 是循环判据，仅作参考量）；
  ③ 重启命中（2026-10-04 用户拍板改口径＝C 方案）：判"对齐零缺口"——cached > 0 且
     cached % G == 0 且 prompt_tokens - cached < G，其中 G ＝ **检查点粒度**（由
     model->GetChunkedPrefillSize() 决定，qwen3_5 默认 2048；--prefix_cache_checkpoint_interval
     只能在捕获点上再筛、**无法加密**它）。同时报告 ratio 与 ratio_ok(≥0.99) 作为**观测量**。
     为什么改：2048 粒度下短请求（lane A 首条由 draw_len 抽 3K–12K）的 ratio 上限只有
     floor(N/G)*G/N，要 ≥0.99 需 N ≥ 204700，而 draw_len 上限 65536 ⇒ 只卡 ratio 在 T1/T2
     **结构性不可达**；合同 §1③ 原文也只要求判"重放最长请求"。详见
     evidence/machine-accept-20261001/FINDING-GATE3-GRANULARITY-20261004.md
  ④ 独立审计：rc == 0 且 missing_refs == 0 / orphan_leaked == 0 /
     catalog_journal_consistent is true / catalog_block_edges_checked > 0；
  ⑤ 按链恢复逐字节一致：本驱动不跑 routeb_probe（合同 §8 第 3 条：T2 后 CPU 补跑）；
  ⑥ 资源清零（无 ftllm 进程、端口空、GPU5-9 显存归零）；
  ⑦ 自检 SELFCHECK：取 server.log + server-restart.log 的**末条**，unrestorable == 0；
  ⑧ 附加：prompt_tokens ≤ 模型上限 - 256。
"""
import argparse
import importlib.util
import json
import os
import random
import re
import socket
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path

ROOT = Path('/mnt/nvme/LLM/0925')
ACC = ROOT / '测试' / 'ssd_write_acceptance.py'

# ── 批0（2026-10-03 用户批准"批0+批0-b+批1"）──
# 门③（合同 §1③）：cached/all >= 0.99。旧口径 `cached > 0` 是空盖章——离线回放已实证
# 96.85% / 90.68% 也会判 pass（EXPERIENCE #435）。
HIT_RATIO_MIN = 0.99
# 门②的"线"（合同 §8 第 1 条）：p99 <= 10 s，替代原先未定义的"max 不超线"。
# 说明：λ 由本轮落盘检查点数算出，丢点越多 λ 越大、越容易通过（循环判据）⇒ 只作参考量。
DURABLE_P99_LIMIT_MS = 10000.0


def boot_env(argv):
    """导入既有验收脚本之前先落地环境变量（该脚本在 import 期读取这些常量）。"""
    ap = argparse.ArgumentParser()
    ap.add_argument('--tag', required=True)
    ap.add_argument('--seed', type=int, default=20261001)
    ap.add_argument('--run-dir', required=True)
    ap.add_argument('--traffic', type=int, default=16, help='lane A 随机流量请求条数')
    ap.add_argument('--concurrency', type=int, default=3, help='lane C 并发条数')
    ap.add_argument('--turns', type=int, default=200, help='lane B 轮数安全上限（实际轮数由累积量决定）')
    ap.add_argument('--final-tokens', type=int, default=256000,
                    help='lane B 最终累积上下文目标 token 数（用户口径：累计到 256K；硬上限 262144-256）')
    ap.add_argument('--interval', type=int, default=2048)
    ap.add_argument('--disk-gb', type=float, default=64.0)
    ap.add_argument('--port', type=int, default=8081)
    ap.add_argument('--gpu-group', default='1')
    # 2026-10-04 拍板（C 方案）：门③ 改判"对齐零缺口"，需要知道检查点粒度 G。
    # G 由 model->GetChunkedPrefillSize() 决定（src/models/qwen3_5.cpp:9098 默认 2048），
    # 与 --interval 无关；跑 A1 试验（SSD_CHUNKED_PREFILL=256）时本值应同步传 256。
    ap.add_argument('--checkpoint-granularity', type=int, default=2048,
                    help='检查点粒度 G（token）：cached 必须是 G 的整数倍且缺口 < G；默认 2048')
    # D1-1 统一 runner 契约（方案 §18.3）新增参数；不传时行为与旧版一致。
    ap.add_argument('--repo', default=None, help='待验收 worktree（默认沿用内置 fastllm）')
    ap.add_argument('--library', default=None, help='明确要加载的 .so（默认沿用 SSD_LIB）')
    ap.add_argument('--baseline-manifest', default=None,
                    help='基线 manifest；库 sha256/git HEAD/git diff --stat 不一致时拒绝开跑（§16.2）')
    ap.add_argument('--matrix', default=None, help='矩阵名，记录进 manifest.json/state.json')
    ap.add_argument('--resume-from', default=None,
                    help='从失败阶段续跑（round-N/N）；产品指纹必须与上次完全相同')
    ap.add_argument('--final-250k', action='store_true',
                    help='开启最终 250K 一次性验收（要求 baseline-manifest prerequisites_all_pass=true）')
    args = ap.parse_args(argv)
    if args.library:
        os.environ['SSD_LIB'] = args.library
    if args.repo:
        os.environ['SSD_REPO'] = args.repo
    os.environ.setdefault('SSD_RUN', args.run_dir)
    os.environ.setdefault('SSD_LIB', str(ROOT / 'fastllm-ssd-rewrite/build-rewrite/tools/ftllm/libfastllm_tools.so'))
    os.environ.setdefault('SSD_GPU_GROUP', args.gpu_group)
    os.environ.setdefault('SSD_PORT', str(args.port))
    os.environ.setdefault('SSD_INTERVAL', str(args.interval))
    os.environ.setdefault('SSD_GRANULARITY', str(args.checkpoint_granularity))
    os.environ.setdefault('SSD_DISK_GB', str(args.disk_gb))
    os.environ.setdefault('SSD_MAX_TOKENS', '128')
    os.environ.setdefault('SSD_CPU_SAMPLE', '0')
    os.environ.setdefault('PYTHONDONTWRITEBYTECODE', '1')
    return args


def load_acc():
    spec = importlib.util.spec_from_file_location('acc', ACC)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


ARGS = boot_env(sys.argv[1:])
A = load_acc()
_HIT_SPEC = importlib.util.spec_from_file_location('hitmon', ROOT / '测试' / 'ssd_hit_monitor.py')
_hit_monitor = importlib.util.module_from_spec(_HIT_SPEC)
_HIT_SPEC.loader.exec_module(_hit_monitor)
OUT = Path(ARGS.run_dir) / ARGS.tag
DONE = {}
_STATE = None          # D1-1 状态机；main() 里创建，异常时由 __main__ 收尾置 failed


def dump(path, data):
    Path(path).parent.mkdir(parents=True, exist_ok=True)
    with Path(path).open('w') as f:
        json.dump(data, f, ensure_ascii=False, indent=2)


def now():
    return time.strftime('%H:%M:%S')


def log(msg):
    print(f'[{now()}] {msg}', flush=True)


# ---------------------------------------------------------------- 工具
def wait_gpu_idle(limit_mib=2000, timeout=600):
    deadline = time.monotonic() + timeout
    while True:
        try:
            out = subprocess.run(['nvidia-smi', '--query-gpu=memory.used', '--format=csv,noheader,nounits',
                                  '-i', '5,6,7,8,9'], capture_output=True, text=True, timeout=30)
            total = sum(int(x) for x in out.stdout.split())
        except Exception:                                     # noqa: BLE001
            return None
        if total < limit_mib:
            return total
        if time.monotonic() > deadline:
            return total
        time.sleep(10)


def start_server(cache, logfile, timeout=900):
    wait_gpu_idle()
    handle = Path(logfile).open('x')
    proc = subprocess.Popen(A.server_cmd(str(cache), 4), cwd=str(A.REPO), env=ENV,
                            stdout=handle, stderr=subprocess.STDOUT)
    (Path(logfile).parent / 'server.pid').write_text(str(proc.pid) + '\n')
    deadline = time.monotonic() + timeout
    while 'Uvicorn running on' not in A.log_text(Path(logfile)):
        if proc.poll() is not None:
            raise RuntimeError('服务启动即退出 code=%s' % proc.returncode)
        if time.monotonic() > deadline:
            raise RuntimeError('服务启动超时')
        time.sleep(2)
    log('服务就绪 pid=%d' % proc.pid)
    # D1-2 §13.6：读 /proc/<pid>/maps 证明实际加载的就是 A.LIB（路径/inode/sha256）。
    evidence = A.verify_loaded_library(proc.pid, A.LIB, proc,
        [Path(logfile).parent / 'loaded-library.json', OUT / 'loaded-library.json'])
    (Path(logfile).parent / 'loaded-library.txt').write_text(
        '\n'.join(evidence['maps_lines']) + '\n')
    return proc


def send(msgs, max_tokens=128, timeout=3600):
    body = {'model': 'Qwen3.8-27B-FP8', 'messages': msgs, 'temperature': 0,
            'max_tokens': max_tokens, 'stream': False}
    req = urllib.request.Request(A.URL, data=json.dumps(body).encode(),
                                 headers={'Content-Type': 'application/json'})
    t0 = time.monotonic()
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        result = json.load(resp)
    return result, time.monotonic() - t0, body


def last_watermark(text):
    """取**最后一条** ssd-watermark 的在途计数（不是峰值）。没有就返回 None。"""
    last = None
    for line in text.splitlines():
        if 'ssd-watermark:' in line:
            last = line
    if last is None:
        return None
    out = {}
    for field in ('queued', 'host_credits', 'pool_inflight', 'store_inflight', 'd2_pending', 'd2_slots'):
        m = re.search(r'\b%s=(\d+)' % field, last)
        if m:
            out[field] = int(m.group(1))
    return out


def audit_stats_from_log(text):
    """取审计输出里最后一条 `[v4-audit] ... {json}` 的 stats（取不到返回 {}）。"""
    stats = {}
    for line in text.splitlines():
        if '[v4-audit]' in line and '{' in line and line.rstrip().endswith('}'):
            blob = line[line.index('{'):line.rindex('}') + 1]
            try:
                stats = json.loads(blob)
            except Exception:                                     # noqa: BLE001
                pass
    return stats


def selfcheck_summary(text):
    """S4e-3：FASTLLM_PREFIX_CACHE_SELFCHECK 自检行（unrestorable=0 才算过）。

    产品在 store 创建时打印（disk_prefix_cache.cpp:5581/5583）：
      `SELFCHECK: checkpoints=… checked=… restorable=… unrestorable=…`
      `SELFCHECK-MANIFEST: missing=…`
    两行同时打印。SELFCHECK 主要看**重启后**那份日志（重启时库里已有检查点）。
    """
    hits = re.findall(
        r'SELFCHECK: checkpoints=(\d+) checked=(\d+) restorable=(\d+) unrestorable=(\d+)', text)
    manifest = re.findall(r'SELFCHECK-MANIFEST: missing=(\d+)', text)
    # 2026-10-04（对抗性复核⑦）：合同 §1⑦ 明文"SELFCHECK-COVERAGE 显示 PARTIAL
    # （被上限截断）一律不得判 PASS" ⇒ 必须解析 COVERAGE 行（`checked=… limit=…`，
    # limit=0 表示全量；被截断时行尾带 PARTIAL）。
    cov = re.findall(
        r'SELFCHECK-COVERAGE: checkpoints=(\d+) checked=(\d+) limit=(\d+)([^\n]*)', text)
    cov_last = cov[-1] if cov else None
    if not hits:
        return {'present': False, 'unrestorable': None, 'manifest_missing': None,
                'coverage_present': cov_last is not None,
                'coverage_partial': (('PARTIAL' in cov_last[3]) if cov_last else None),
                'coverage_total': int(cov_last[0]) if cov_last else None,
                'coverage_checked': int(cov_last[1]) if cov_last else None,
                'coverage_limit': int(cov_last[2]) if cov_last else None}
    checkpoints, checked, restorable, unrestorable = (int(x) for x in hits[-1])
    return {'present': True, 'checkpoints': checkpoints, 'checked': checked,
            'restorable': restorable, 'unrestorable': unrestorable,
            'manifest_missing': int(manifest[-1]) if manifest else None,
            'coverage_present': cov_last is not None,
            'coverage_partial': (('PARTIAL' in cov_last[3]) if cov_last else None),
            'coverage_total': int(cov_last[0]) if cov_last else None,
            'coverage_checked': int(cov_last[1]) if cov_last else None,
            'coverage_limit': int(cov_last[2]) if cov_last else None}


def checkpoint_accounting(text):
    """S4e-4：检查点账目 expected_checkpoints == durable（权威口径，2026-10-03 定）。

    哪个数权威：
      · `expected_checkpoints`（模型侧 native capture 事件）= **权威分母**（模型决定要写且成功入队的检查点数）。
      · durable 权威值 = **`v4-durable` 成功行计数**（产品只在真落盘时打印该行）。
      · `v4-store-cum` 行里的 `durable_checkpoints` 是**滞后快照**：它在"最后一笔提交完成之前"打印，
        直接拿它比 expected 会假报丢点。

    差异因何（t1e 实测 56 vs 58）：末条 store-cum（server.log:808）快照 durable=56 / expected=58，
    但其后还有 2 条 `v4-durable`（第 810、811 行）⇒ 最终 durable 行数 = 58 = expected，
    这 2 个只是"打印快照时仍在途"，**不是丢点**（该轮 write_skipped=0 / degraded=0）。
    """
    expected = [int(x) for x in re.findall(r'expected_checkpoints=(\d+)', text)]
    snaps = re.findall(r'durable_checkpoints=(\d+) expected_checkpoints=(\d+)', text)
    durable_lines = len(re.findall(r'v4-durable: key=', text))
    snap_durable = int(snaps[-1][0]) if snaps else None
    snap_expected = int(snaps[-1][1]) if snaps else None
    return {'expected_checkpoints': max(expected) if expected else None,
            'durable_checkpoints_lines': durable_lines,
            'store_snapshot_durable': snap_durable,
            'store_snapshot_expected': snap_expected,
            'store_snapshot_in_flight': (snap_expected - snap_durable)
                                        if snap_durable is not None else None}


def drain_timeout_count(text):
    """S4e（2026-10-03 新增）：drain 超时出现次数，必须为 0。

    产品/服务端在 native drain 未按时收尾时打印（`drain timeout: …` +
    `ERROR: SSD prefix cache drain timed out; … exit code 3`）。t1e / s1-verify 实测
    两者都出现过，而旧七项判据一条都不覆盖 ⇒ 驱动仍判 all_pass=True。
    """
    return (len(re.findall(r'\[Prefix SSD\] drain timeout', text))
            + len(re.findall(r'drain timed out', text)))


def degraded_max(text):
    """S4e：取所有 `degraded=N` 的最大值（准入失败/预算不足/队列满/gpu_pin 拒绝被丢弃的检查点数）。"""
    values = [int(x) for x in re.findall(r'degraded=(\d+)', text)]
    return max(values) if values else None


def published_refs_unreadable(server_text, audit_text):
    """S4e-5：发布后引用不可读 = 0（服务端标志位 + 审计引用核对双重计数）。"""
    stats = audit_stats_from_log(audit_text)
    coverage = stats.get('manifest_coverage') or {}
    audit_unreadable = stats.get('published_refs_unreadable')
    if audit_unreadable is None:
        audit_unreadable = coverage.get('missing_refs')       # 旧版审计输出无该字段时的回退
    counts = {
        'object_unreadable': len(re.findall(r'v4 object unreadable', server_text)),
        'publish_refused': len(re.findall(r'v4 publish refused', server_text)),
        'withheld': len(re.findall(r'v4 checkpoint withheld', server_text)),
        'audit_unreadable_refs': audit_unreadable,
    }
    counts['total'] = sum(v for v in counts.values() if isinstance(v, int))
    return counts


def drain(server, logfile, timeout=300, quiet=4.0):
    """等后台写盘收尾（口径第二次修正 2026-10-01）。

    教训一（已修）：不能等 durable 行数 ≥ 已受理数——去重命中按设计不打印 durable 行。
    教训二（本次）：**不能用计数恒等式** enqueued == committed + write_skipped——
      admission 阶段被拒的检查点（host_budget / gpu_pin_budget / queue_limit 等）
      **根本没有 enqueue 行**，等式永远不成立（实测 enqueued=93 / committed=85 / skips=44）。
    教训三（本次实测）：在途计数也**不会归零**——实测 store_inflight 长期停在 190–383 MB、
      queued=0，且其后再无 durable 行（疑似 host_budget 拒绝后额度未释放，见 FINDING-*）。
    最终口径（只用可观测的"稳定"）：**日志行集合与在途水位连续 quiet 秒没有变化**即认为写盘收尾。
      在途水位只作为证据字段记录（request item 与超时信息里），不作门禁。
    """
    deadline = time.monotonic() + timeout
    last_sig, stable_since = None, None
    while True:
        text = A.log_text(Path(logfile))
        totals = A.inspect_log(text)
        wm = last_watermark(text)
        in_flight = None
        if wm is not None:
            in_flight = sum(wm.get(k, 0) for k in
                            ('queued', 'pool_inflight', 'store_inflight', 'd2_pending', 'd2_slots'))
        sig = (totals['enqueued'], totals['committed'], len(totals['write_skipped']),
               len(totals['capture_skipped']), A.durable_count(text), in_flight)
        now = time.monotonic()
        if sig != last_sig:
            last_sig, stable_since = sig, now
        if stable_since is not None and now - stable_since >= quiet:
            totals['last_watermark'] = wm
            return totals
        if server.poll() is not None:
            raise RuntimeError('服务已退出且后台未排空: %r' % totals)
        if now > deadline:
            raise RuntimeError('后台未排空超时: %r 最后水位=%r' % (totals, wm))
        time.sleep(0.5)


def gap_check(usage, target, model_limit):
    """宽松而明确的自检：对照目标值（不是对照 size），容差 max(512, 3%)，且不超模型上限。"""
    tokens = usage.get('prompt_tokens')
    if not isinstance(tokens, int):
        raise RuntimeError('usage 无 prompt_tokens: %r' % usage)
    if tokens > model_limit - 256:
        raise RuntimeError('超出模型上下文上限: %d > %d' % (tokens, model_limit - 256))
    if abs(tokens - target) > max(512, int(0.03 * target)):
        raise RuntimeError('实际 token 与目标偏差过大: %d vs %d' % (tokens, target))
    return tokens


# ---------------------------------------------------------------- 请求构造
TOK = None
SOURCE = ''
SFX = ''
MODEL_LIMIT = None
SAMPLE_CHARS = 0
SAMPLE_TOKENS = 0


def ntok(msgs):
    enc = TOK.apply_chat_template(msgs, tokenize=True, add_generation_prompt=True, enable_thinking=False)
    return len(enc['input_ids']) if hasattr(enc, 'keys') else len(enc)


def calibrate(prefix):
    global SAMPLE_CHARS, SAMPLE_TOKENS
    SAMPLE_CHARS = min(len(SOURCE), 60000)
    SAMPLE_TOKENS = ntok([{'role': 'user', 'content': prefix + SOURCE[:SAMPLE_CHARS] + SFX}])
    return SAMPLE_TOKENS


def fit_segment(base_msgs, offset, target_total, rng):
    """把一段资料接到已有对话后面，使**整段对话**的 token 数逼近 target_total。

    关键：新段只能吃掉"剩余额度"（target_total − 已有对话 token 数），并按"每字符 token 数"
    的局部比例修正；同时用 262144−512 做硬上限保护，绝不把请求顶穿模型上下文。
    """
    base_tokens = ntok(base_msgs) if base_msgs else 0
    room = MODEL_LIMIT - 512 - base_tokens
    need = max(512, min(target_total - base_tokens, room))
    chars = max(512, int(SAMPLE_CHARS * need / SAMPLE_TOKENS))
    best = None
    for _ in range(6):
        chars = max(512, min(chars, len(SOURCE) - offset, max(512, int(len(SOURCE) * 0.9))))
        msgs = base_msgs + [{'role': 'user', 'content': SOURCE[offset:offset + chars] + SFX}]
        n = ntok(msgs)
        best = (msgs, n, chars)
        if abs(n - target_total) <= max(256, int(0.02 * target_total)):
            break
        seg_tokens = max(1, n - base_tokens)
        want = target_total - base_tokens
        chars = int(chars * want / seg_tokens)
        if n > MODEL_LIMIT - 512:                             # 顶穿上限时按剩余空间回缩
            chars = int(chars * max(512, MODEL_LIMIT - 512 - base_tokens) / seg_tokens)
    return best


def draw_len(rng):
    """随机分段长度：60% 3K–12K、25% 12K–32K、15% 32K–65K（用户示例 5K/3K/4K/8K/30K/6K/12K 的量级）。"""
    r = rng.random()
    if r < 0.60:
        return rng.randint(3072, 12288)
    if r < 0.85:
        return rng.randint(12288, 32768)
    return rng.randint(32768, 65536)


# ---------------------------------------------------------------- 主流程
def main():
    global ENV, TOK, SOURCE, SFX, MODEL_LIMIT, _STATE
    # D1-1：先落 --repo/--library 覆盖，再建 run-dir/状态/schema 校验。
    A.configure_paths(repo=ARGS.repo, library=ARGS.library, run_dir=ARGS.run_dir)
    if ARGS.resume_from:
        raise RuntimeError('random-seg runner 是单次场景（无分轮矩阵），不支持 --resume-from；'
                           '分轮矩阵续跑请用 ssd_write_acceptance.py')
    A.idle_check()
    OUT.mkdir(parents=True, exist_ok=False)
    matrix = ARGS.matrix or 'random-seg'
    strict = any([ARGS.repo, ARGS.library, ARGS.baseline_manifest, ARGS.matrix, ARGS.final_250k])
    _STATE = A.RunState(OUT / 'state.json', ARGS.tag, matrix)
    _STATE.set('new', stage='init')
    fingerprint = A.product_fingerprint(A.REPO, A.LIB)
    binding = None
    if ARGS.baseline_manifest:
        binding = A.bind_baseline(fingerprint, ARGS.baseline_manifest, matrix,
                                  require_prerequisites=ARGS.final_250k)
    facts, problems, warnings = A.preflight_inputs(OUT, A.LIB, strict, A.DISK_GB)
    A.write_json_atomic(OUT / 'preflight.json',
                        {'facts': facts, 'problems': problems, 'warnings': warnings})
    if problems:
        _STATE.set('failed', stage='preflight', exit_code=2, failure_reason='; '.join(problems))
        raise RuntimeError('输入预校验失败，拒绝启动:\n  - ' + '\n  - '.join(problems))
    _STATE.set('running', stage='lanes')
    Path(A.RUN, 'tmp').mkdir(parents=True, exist_ok=True)
    ENV = A.environment()
    os.environ.update(ENV)
    MODEL_LIMIT = A.model_context_limit()
    if not MODEL_LIMIT:
        raise RuntimeError('拿不到模型上下文上限')

    from transformers import AutoTokenizer
    TOK = AutoTokenizer.from_pretrained(A.MODEL, local_files_only=True)
    raw = (ROOT / '测试/prompt.txt').read_bytes()
    try:
        SOURCE = raw.decode('utf-8')
    except UnicodeDecodeError:
        SOURCE = raw.decode('gbk', errors='strict')
    SFX = '\n资料结束。只回答：收到。'
    rng = random.Random(ARGS.seed)
    calibrate('SSD-随机分段验收。请阅读以下资料，最后只回答收到。\n')
    cache = OUT / 'cache'
    logfile = OUT / 'server.log'
    dump(OUT / 'manifest.json', {
        'scenario': 'random-segmented-realistic-traffic',
        'seed': ARGS.seed, 'traffic': ARGS.traffic, 'concurrency': ARGS.concurrency,
        'turns': ARGS.turns, 'final_tokens_target': ARGS.final_tokens,
        'model_api_limit': MODEL_LIMIT, 'interval': A.INTERVAL, 'disk_gb': A.DISK_GB,
        # 2026-10-04（C 方案）：门③ 判据需要粒度 G；同时记录 A1 试验的 chunked prefill 取值
        'checkpoint_granularity': ARGS.checkpoint_granularity,
        'chunked_prefill': os.environ.get('SSD_CHUNKED_PREFILL', '-1'),
        'storage_version': 4, 'library': str(A.LIB),
        'library_sha256': fingerprint['library_sha256'],
        'git_head': fingerprint['git_head'],
        'git_diff_stat': fingerprint['git_diff_stat'],
        'matrix': matrix, 'baseline_manifest': ARGS.baseline_manifest,
        'baseline_binding': binding, 'strict_preflight': strict,
        'source_sha256': __import__('hashlib').sha256(raw).hexdigest(),
        'env_overrides': {k: v for k, v in ENV.items() if k.startswith(('FASTLLM_', 'CUDA_', 'FT_'))},
    })
    results = {'lane_A': [], 'lane_C': [], 'lane_B': []}
    server = None
    hit_stop = threading.Event()
    hit_thread = None
    try:
        server = start_server(cache, logfile)
        # 实时命中监控（用户 2026-10-01 要求：跑随机上下文必须同时盯缓存命中）
        hit_thread = threading.Thread(target=_hit_monitor.monitor, args=(OUT,),
                                      kwargs={'stop_event': hit_stop, 'quiet': True}, daemon=True)
        hit_thread.start()
        log('实时命中监控已启动（hit-monitor.jsonl / hit-monitor-summary.json）')

        # ---- lane A：随机流量（串行、各自不同前缀、冷启动）
        log('lane A 随机流量 %d 条' % ARGS.traffic)
        for i in range(1, ARGS.traffic + 1):
            target = draw_len(rng)
            offset = rng.randint(0, max(0, len(SOURCE) - 200000))
            pfx = 'SSD-随机分段-A%d-长度%d。请阅读资料，最后只回答收到。\n' % (i, target)
            msgs, pred, chars = fit_segment([], offset, target, rng)
            msgs[0]['content'] = pfx + msgs[0]['content']
            t0 = time.monotonic()
            res, secs, body = send(msgs)
            usage = res.get('usage', {})
            tokens = gap_check(usage, target, MODEL_LIMIT)
            totals = drain(server, logfile)
            item = {'lane': 'A', 'idx': i, 'target_tokens': target, 'chars': chars,
                    'prompt_tokens': tokens, 'cached_tokens': usage.get('prompt_tokens_details', {}).get('cached_tokens', 0),
                    'response_seconds': secs, 'wall_seconds': time.monotonic() - t0,
                    'enqueued': totals['enqueued'], 'committed': totals['committed'],
                    'write_skipped': len(totals['write_skipped']), 'capture_skipped': len(totals['capture_skipped'])}
            dump(OUT / ('a-%02d.json' % i), {**item, 'request': body})
            results['lane_A'].append(item)
            log('A%02d 目标=%d 实际=%d 命中=%d %.1fs enq=%d commit=%d skip=%d' % (
                i, target, tokens, item['cached_tokens'], secs, totals['enqueued'],
                totals['committed'], item['write_skipped']))

        # ---- lane C：混合并发（不同随机长度同时发）
        log('lane C 混合并发 %d 条' % ARGS.concurrency)
        conc = []
        for j in range(1, ARGS.concurrency + 1):
            target = draw_len(rng)
            offset = rng.randint(0, max(0, len(SOURCE) - 200000))
            pfx = 'SSD-随机分段-C%d-长度%d。请阅读资料，最后只回答收到。\n' % (j, target)
            msgs, pred, chars = fit_segment([], offset, target, rng)
            msgs[0]['content'] = pfx + msgs[0]['content']
            conc.append((j, target, chars, msgs))
        t0 = time.monotonic()
        boxes = {}

        def worker(j, target, chars, msgs):
            try:
                res, secs, body = send(msgs)
                boxes[j] = (res, secs, body, target, chars)
            except Exception as exc:                          # noqa: BLE001
                boxes[j] = exc

        threads = [threading.Thread(target=worker, args=item) for item in conc]
        for th in threads:
            th.start()
        for th in threads:
            th.join()
        totals = drain(server, logfile)
        for j, target, chars, msgs in conc:
            box = boxes.get(j)
            if isinstance(box, Exception):
                raise RuntimeError('lane C 第 %d 条失败: %r' % (j, box))
            res, secs, body, target, chars = box
            usage = res.get('usage', {})
            tokens = gap_check(usage, target, MODEL_LIMIT)
            item = {'lane': 'C', 'idx': j, 'target_tokens': target, 'chars': chars,
                    'prompt_tokens': tokens, 'cached_tokens': usage.get('prompt_tokens_details', {}).get('cached_tokens', 0),
                    'response_seconds': secs, 'wall_seconds': time.monotonic() - t0,
                    'enqueued': totals['enqueued'], 'committed': totals['committed'],
                    'write_skipped': len(totals['write_skipped']), 'capture_skipped': len(totals['capture_skipped'])}
            dump(OUT / ('c-%02d.json' % j), {**item, 'request': body})
            results['lane_C'].append(item)
            log('C%02d 目标=%d 实际=%d 命中=%d %.1fs' % (j, target, tokens, item['cached_tokens'], secs))

        # ---- lane B：多轮累积（随机分段一段段接上去，直到累计到 256K；长上下文靠累积长出来）
        log('lane B 随机分段累积 → 约 %d token（段数由累积量决定，上限 %d 轮）' % (ARGS.final_tokens, ARGS.turns))
        base = []
        cumulative = 0
        segs = []
        replay = None
        k = 0
        while cumulative < ARGS.final_tokens and k < ARGS.turns:
            k += 1
            seg = draw_len(rng)
            if cumulative + seg >= ARGS.final_tokens:
                seg = ARGS.final_tokens - cumulative          # 最后一段收口到目标
            cumulative += seg
            segs.append(seg)
            offset = rng.randint(0, max(0, len(SOURCE) - 200000))
            msgs, pred, chars = fit_segment(base, offset, cumulative, rng)
            t0 = time.monotonic()
            res, secs, body = send(msgs)
            usage = res.get('usage', {})
            tokens = gap_check(usage, cumulative, MODEL_LIMIT)
            totals = drain(server, logfile)
            item = {'lane': 'B', 'turn': k, 'segment_target': segs[k - 1],
                    'cumulative_target': cumulative, 'chars': chars, 'prompt_tokens': tokens,
                    'cached_tokens': usage.get('prompt_tokens_details', {}).get('cached_tokens', 0),
                    'response_seconds': secs, 'wall_seconds': time.monotonic() - t0,
                    'enqueued': totals['enqueued'], 'committed': totals['committed'],
                    'write_skipped': len(totals['write_skipped']), 'capture_skipped': len(totals['capture_skipped'])}
            dump(OUT / ('b-%02d.json' % k), {**item, 'request': body})
            results['lane_B'].append(item)
            log('B%02d 累积=%d 实际=%d 命中=%d %.1fs skip=%d' % (
                k, cumulative, tokens, item['cached_tokens'], secs, item['write_skipped']))
            base = msgs + [{'role': 'assistant', 'content': '收到'}]
            replay = {'msgs': msgs, 'target': cumulative, 'tokens': tokens}
        results['lane_B_seq'] = segs

        # ---- 停服 + 独立审计
        code = A.stop_server(server)
        server = None
        shutdown_exit_code = code   # 修复5：落进结果与报告（旧代码只打印、不进判据）
        log('停服 exit=%s，开始独立审计' % code)
        auditor = ROOT / '测试' / 'ssd_audit_cache_v4.py'
        audit = subprocess.run([sys.executable, '-B', str(auditor), str(cache)],
                               capture_output=True, text=True)
        (OUT / 'audit.log').write_text(audit.stdout + audit.stderr)
        results['audit'] = {'returncode': audit.returncode, 'passed': audit.returncode == 0,
                            'audit_object_bytes': A.read_audit_object_bytes(audit.stdout + audit.stderr)}
        log('审计 returncode=%d' % audit.returncode)

        # ---- 重启命中（重放最长的一条：lane B 末轮）
        server = start_server(cache, OUT / 'server-restart.log')
        for label, item in (('B-final', replay), ('A-1', None)):
            if item is None:
                first = results['lane_A'][0]
                body = json.loads((OUT / 'a-01.json').read_text())['request']
                msgs, target = body['messages'], first['target_tokens']
            else:
                msgs, target = item['msgs'], item['tokens']
            res, secs, body = send(msgs)
            usage = res.get('usage', {})
            cached = usage.get('prompt_tokens_details', {}).get('cached_tokens', 0)
            prompt_tokens = usage.get('prompt_tokens') or 0
            # 门③（合同 §1③；2026-10-04 用户拍板＝C 方案）：
            #   通过条件 = "对齐零缺口"：cached>0 且 cached 是 G 的整数倍 且 缺口 < G。
            #   ratio / ratio_ok 降为**观测量**（不再是通过条件；理由见文件头 ③）。
            #   旧口径 cached>0 是空盖章（EXPERIENCE #435）；只卡 ratio≥0.99 则在 2048 粒度下
            #   对短请求结构性不可达（FINDING-GATE3-GRANULARITY-20261004.md）。
            _gran = max(1, int(ARGS.checkpoint_granularity))
            hit_ratio = (float(cached) / float(prompt_tokens)) if prompt_tokens > 0 else 0.0
            ratio_ok = (cached > 0) and (hit_ratio >= HIT_RATIO_MIN)
            gap = max(0, prompt_tokens - cached)
            gap_ok = (cached > 0) and (cached % _gran == 0) and (gap < _gran)
            # candidates：服务端 lookup 行的候选检查点数（交叉证据：理应等于 cached/G）
            _cands = [int(x) for x in re.findall(r'candidates=(\d+)',
                                                 A.log_text(OUT / 'server-restart.log'))]
            candidates = _cands[-1] if _cands else None
            restored = [int(x) for x in re.findall(r'restored (\d+)', A.log_text(OUT / 'server-restart.log'))]
            _rec = {'prompt_tokens': prompt_tokens, 'cached_tokens': cached,
                    'hit_ratio': hit_ratio, 'hit_ok': ratio_ok,
                    'granularity': _gran, 'gap': gap, 'gap_ok': gap_ok,
                    'candidates': candidates, 'restored': restored,
                    'response_seconds': secs}
            dump(OUT / ('hit-%s.json' % label), {'label': label, **_rec})
            results.setdefault('restart', {})[label] = _rec
            log('重启重放 %s: prompt=%s cached=%s %.1fs' % (label, usage.get('prompt_tokens'), cached, secs))

        # ---- 重启服务停服前：有界等待 SELFCHECK（2026-10-04，门⑦ 落修；**位置已修正**）
        # 位置很关键：必须在**重启服务的重放之后、它被停掉之前**（重启服务的 stop 在 finally 里）。
        # 原因：门⑦ 的轻量自检在服务端**后台线程**里跑（qwen3_5_persistent.inc:821-830），
        # 实测 ≈3.55 s/检查点；而重启服务本就活得短（a4 实测 ~32 s，58 检查点则需 ≈206 s）
        # ⇒ 不等就永远打不出非空自检行，门⑦ 只能读到首启那次"空检查"。
        # 设计要点：**严格有界、非致命** —— 超时只如实记录"未取得"，绝不阻塞、绝不判死本跑。
        _sc_env = os.environ.get('FASTLLM_PREFIX_CACHE_SELFCHECK') is not None
        # 2026-10-04：默认 900 s，与**全量**自检成本匹配（合同 §5:88 实测 3.46 s/检查点；
        # G=2048 时 256K ≈125 检查点 ⇒ ≈430 s；G=256 时 ≈1000 ⇒ ≈58 min，需显式加大）。
        # 注意：合同 §1⑦ 明文禁止用 SELFCHECK_MAX 截断（PARTIAL 不得判 PASS）⇒ 必须全量。
        try:
            _sc_wait = int(os.environ.get('SSD_SELFCHECK_WAIT_S', '900') or 900)
        except ValueError:
            _sc_wait = 900
            log('SSD_SELFCHECK_WAIT_S 非数值，回退 900 s')
        _sc_cols = {'present': False}
        if _sc_env and _sc_wait > 0:
            _t0 = time.monotonic()
            while time.monotonic() - _t0 < _sc_wait:
                _sc_cols = selfcheck_summary(A.log_text(OUT / 'server-restart.log'))
                if _sc_cols.get('present'):
                    break
                time.sleep(5)          # 5 s：避免对 256K 重放的日志高频全量重读
            log('SELFCHECK 等待: %s（%.1fs；checkpoints=%s checked=%s unrestorable=%s partial=%s）'
                % ('已出现 ✓' if _sc_cols.get('present') else '超时未出现（门⑦ 将如实记未取得）',
                   time.monotonic() - _t0, _sc_cols.get('checkpoints'),
                   _sc_cols.get('checked'), _sc_cols.get('unrestorable'),
                   _sc_cols.get('coverage_partial')))

        # ---- 逐检查点落盘口径（μ ≤ λ/1.2）
        text = A.log_text(logfile)
        dlines = A.durable_lines(text)
        mus = [d['accept_to_durable_ms'] for d in dlines]
        total_seconds = sum(i['response_seconds'] for lane in ('lane_A', 'lane_C', 'lane_B')
                            for i in results[lane])
        nresp = sum(len(results[lane]) for lane in ('lane_A', 'lane_C', 'lane_B'))
        lam_ms = (total_seconds / max(1, len(mus))) * 1000.0
        results['durable'] = {
            'checkpoints': len(mus),
            'accept_to_durable_ms_median': A.percentile(mus, 0.5),
            'accept_to_durable_ms_p95': A.percentile(mus, 0.95),
            # 批0：门②的"线"用 p99（原合同只写"max 不超线"，未定义线）
            'accept_to_durable_ms_p99': A.percentile(mus, 0.99),
            'accept_to_durable_ms_max': max(mus) if mus else None,
            'lambda_ms': lam_ms, 'mu_over_lambda_gate_1.2': (A.percentile(mus, 0.5) or 0) <= lam_ms / 1.2,
            'p99_limit_ms': DURABLE_P99_LIMIT_MS,
            'p99_ok': (A.percentile(mus, 0.99) or 0) <= DURABLE_P99_LIMIT_MS,
            'watermark_peaks': A.watermark_peaks(text),
            'responses': nresp,
        }
    finally:
        hit_stop.set()
        if hit_thread is not None:
            hit_thread.join(timeout=15)     # 监控线程收尾时会写 hit-monitor-summary.json
        if server is not None:
            try:
                A.stop_server(server)
            except Exception as exc:                          # noqa: BLE001
                log('停服异常（不强杀）: %r' % exc)

    # ---- 判据汇总
    allreq = results['lane_A'] + results['lane_C'] + results['lane_B']
    skipped = sum(i['write_skipped'] + i['capture_skipped'] for i in allreq)
    max_tokens = max(i['prompt_tokens'] for i in allreq)
    hits = results.get('restart', {})
    hit_summary = {}
    try:
        hit_summary = json.loads((OUT / 'hit-monitor-summary.json').read_text())
    except Exception:                                         # noqa: BLE001
        log('未读到 hit-monitor-summary.json（监控未收尾）')
    results['hit_monitor'] = hit_summary
    b_hits = ((hit_summary.get('lanes') or {}).get('B') or {}).get('cached_tokens', [])
    zero = wait_gpu_idle(limit_mib=100, timeout=180)
    with socket.socket() as s:
        port_busy = s.connect_ex(('127.0.0.1', A.PORT)) == 0
    procs = subprocess.run(['ps', '-eo', 'comm'], capture_output=True, text=True).stdout.split()
    ftllm_left = sum(1 for c in procs if c.startswith('ftllm'))
    # ---- S4e 新增必查项（2026-10-03）：自检 / 检查点账目 / 发布后引用不可读
    srv_text = A.log_text(OUT / 'server.log') + '\n' + A.log_text(OUT / 'server-restart.log')
    audit_text = A.log_text(OUT / 'audit.log')
    selfchk = selfcheck_summary(srv_text)
    acct = checkpoint_accounting(A.log_text(OUT / 'server.log'))
    pubrefs = published_refs_unreadable(srv_text, audit_text)
    drain_to = drain_timeout_count(srv_text)
    degraded = degraded_max(A.log_text(OUT / 'server.log'))
    # ── 批0：门① 必须**按 reason 分别**为 0（合同 §1①）──
    # 只允许匹配 "[Prefix SSD] write_skipped: " 前缀行：日志里还有 lookup 的 reason
    # （memory_prefix_available / no_checkpoint / prefix_mismatch），泛匹配 "reason=" 会串口径。
    ws_lines = re.findall(r'\[Prefix SSD\] write_skipped: ([^\n]+)', srv_text)
    ws_by_reason = {}
    for _line in ws_lines:
        _m = re.search(r'reason=([A-Za-z_0-9]+)', _line)
        _k = _m.group(1) if _m else 'unknown'
        ws_by_reason[_k] = ws_by_reason.get(_k, 0) + 1
    benign_skip_env = os.environ.get('SSD_ALLOW_BENIGN_SKIP')
    # ── 批0：门⑥ 不能只看 rc（合同 §1⑥ 要求四条字段）──
    # 解析 audit.log 的 "[v4-audit] OK <dir> {stats}" 行；字段缺失视为"未取得"（不得判过）。
    audit_ok_line = '[v4-audit] OK' in audit_text
    audit_stats = {}
    for _line in audit_text.splitlines():
        _idx = _line.find('{')
        if _line.startswith('[v4-audit]') and _idx >= 0:
            try:
                audit_stats = json.loads(_line[_idx:])
            except Exception:                                      # noqa: BLE001
                audit_stats = {}
    audit_missing_refs = (audit_stats.get('manifest_coverage') or {}).get('missing_refs')
    audit_orphan = audit_stats.get('orphan_leaked')
    audit_consistent = audit_stats.get('catalog_journal_consistent')
    audit_edges = (audit_stats.get('block_chain') or {}).get('catalog_block_edges_checked')
    audit_four_ok = (audit_ok_line and audit_missing_refs == 0 and audit_orphan == 0
                     and audit_consistent is True
                     and isinstance(audit_edges, int) and audit_edges > 0)
    results['write_skipped_by_reason'] = ws_by_reason
    results['audit_four_fields'] = {'audit_ok_line': audit_ok_line, 'missing_refs': audit_missing_refs,
                                    'orphan_leaked': audit_orphan,
                                    'catalog_journal_consistent': audit_consistent,
                                    'catalog_block_edges_checked': audit_edges,
                                    'pass': audit_four_ok}
    results['selfcheck'] = selfchk
    results['accounting'] = acct
    results['published_refs_unreadable'] = pubrefs
    results['drain_timeout_count'] = drain_to
    results['degraded_max'] = degraded
    # 修复5（2026-10-03，RCA G/H）：补三项原先**无人检查**的必查项。
    #   ⑬ lane B 是否真跑到目标（合同 §2 阶段 3 要求 ≥256,000；旧脚本没有任何判据检查它）；
    #   ⑭ 配额淘汰（`v4 admission eviction`）是否发生（旧脚本不查；淘汰会把最老存活检查点
    #      置 live=0 并写 ERASE ⇒ 历史根消失，属"脏状态"，必须显式可见）；
    #   另把"停服 exit code"落进结果（旧脚本只打印，不进判据；drain timeout 时会 exit 3）。
    evictions = len(re.findall(r'v4 admission eviction', srv_text))
    shutdown_exit_code = locals().get('shutdown_exit_code', None)
    results['admission_evictions'] = evictions
    results['shutdown_exit_code'] = shutdown_exit_code
    results['skip_mode'] = '严格(strict, 默认)：write_skipped/capture_skipped/degraded 全 0'
    results['verdict'] = {
        # ── 命名规范（批0）── 键名一律用「合同 §1 门号 + 名称」，与 ONE-RUN-CONTRACT.md 对齐。
        # 旧键名（①不超上下文…⑭配额淘汰）与合同门号整体错位，曾导致把 driver 的某条 pass
        # 误读成"合同那条门过了"（例如 driver ⑤重启命中 其实是合同 ③）。旧键名不再使用。
        '附加:prompt≤上限-256': {'max_prompt_tokens': max_tokens, 'model_api_limit': MODEL_LIMIT,
                             'pass': max_tokens <= MODEL_LIMIT - 256},
        '合同①零丢点': {'write_or_capture_skipped': skipped,
                    'write_skipped_by_reason': ws_by_reason,
                    'capture_skipped_total': sum(i['capture_skipped'] for i in allreq),
                    'degraded_max': degraded, 'benign_skip_env': benign_skip_env,
                    'pass': skipped == 0 and degraded == 0 and not benign_skip_env},
        '合同①附:expected==durable': {
            'pass': acct.get('expected_checkpoints') is not None
                    and acct.get('expected_checkpoints') == acct.get('durable_checkpoints_lines'),
            **acct},
        '合同②可持续(μ≤λ/1.2且p99≤10s)': {
            'pass': bool(results['durable']['mu_over_lambda_gate_1.2'])
                    and bool(results['durable']['p99_ok']),
            'mu_median_ms': results['durable']['accept_to_durable_ms_median'],
            'p95_ms': results['durable']['accept_to_durable_ms_p95'],
            'p99_ms': results['durable']['accept_to_durable_ms_p99'],
            'max_ms': results['durable']['accept_to_durable_ms_max'],
            'lambda_ms': results['durable']['lambda_ms'],
            'p99_limit_ms': results['durable']['p99_limit_ms'],
            'note': 'λ 是循环判据（丢点越多 λ 越大越易过），仅作参考量'},
        '合同③重启命中≥99%': {
            # 2026-10-04 用户拍板（C 方案）：通过条件＝"对齐零缺口"；ratio 降为观测量。
            # 键名沿用旧名以兼容 extract_verdict.py 与包装器的判据汇报，判据原文见 criterion。
            'pass': all(v['gap_ok'] for v in hits.values()) if hits else False,
            'criterion': ('对齐零缺口：cached>0 且 cached %% G == 0 且 prompt_tokens-cached < G'
                          '（G＝检查点粒度，由 chunked prefill 步长决定）；'
                          '同时报告 ratio 与 ratio_ok(cached/prompt_tokens >= %.2f)' % HIT_RATIO_MIN),
            'granularity': max(1, int(ARGS.checkpoint_granularity)),
            'interval': ARGS.interval,
            'detail': {k: {'cached': v['cached_tokens'], 'all': v['prompt_tokens'],
                           'gap': v.get('gap'), 'ratio': round(v.get('hit_ratio', 0.0), 6),
                           'ratio_ok': v.get('hit_ok'), 'gap_ok': v.get('gap_ok'),
                           'candidates': v.get('candidates')} for k, v in hits.items()},
            'note': ('粒度 G 由 model->GetChunkedPrefillSize() 决定（qwen3_5.cpp:9098 默认 2048）；'
                     '--prefix_cache_checkpoint_interval 只在捕获点上再筛、无法加密，'
                     '故末尾 <G token 必然重算（实测 cached == floor(N/G)*G）。')},
        '合同④输出一致(H/M)': {
            'pass': None,
            'source': '主验收不含该门；由 ssd_output_ab.py 的 H/M/compare 单独产出'
                      '（run_one_session.sh 阶段 2），并写入 output-ab-*.log / 报告'},
        '合同⑤按链恢复字节一致': {
            'pass': None,
            'source': '本驱动不跑 routeb_probe ⇒ 结构性"未取得"；按合同 §8 第 3 条在 T2 后'
                      'CPU 补跑并把 routeb-probe.log 写入 run-dir（extract_verdict 从那里取）'},
        '合同⑥独立审计(四字段)': {
            'pass': bool(results['audit']['passed']) and bool(audit_four_ok),
            'returncode': results['audit']['returncode'], 'audit_ok_line': audit_ok_line,
            'missing_refs': audit_missing_refs, 'orphan_leaked': audit_orphan,
            'catalog_journal_consistent': audit_consistent,
            'catalog_block_edges_checked': audit_edges,
            'source': 'audit.log: [v4-audit] OK + stats（合同 §1⑥ 四字段逐条判定）'},
        '合同⑦自检SELFCHECK': {
            # 2026-10-04（逐字对齐合同 §1⑦ / §8 第 2 条）：
            #   ① checkpoints==0 的**空检查**不得判 PASS；
            #   ② `SELFCHECK-COVERAGE` 显示 **PARTIAL**（被上限截断）也不得判 PASS；
            #   ③ 覆盖必须非空：checked >= checkpoints >= 1。
            # 完整性主链仍在读路径（v4 逐对象摘要校验，失败即当 miss）+ 门⑥ 离线深审。
            'pass': bool(selfchk.get('present')) and (selfchk.get('checkpoints') or 0) > 0
                    and selfchk.get('unrestorable') == 0
                    and selfchk.get('manifest_missing') == 0
                    and selfchk.get('coverage_present') is True
                    and selfchk.get('coverage_partial') is not True
                    and (selfchk.get('coverage_checked') or 0)
                        >= (selfchk.get('checkpoints') or 0),
            'note': '合同 §1⑦/§8-2：末条自检非空且 unrestorable==0；COVERAGE 为 PARTIAL'
                    '（被 SELFCHECK_MAX 截断）一律不得判 PASS；覆盖比例见 SELFCHECK-COVERAGE 行',
            **selfchk},
        '合同⑧资源清零': {'pass': (not port_busy) and ftllm_left == 0 and (zero == 0),
                     'gpu5_9_total_mib': zero, 'port_busy': port_busy, 'ftllm_processes': ftllm_left},
        '附:实时命中监控': {
            'pass': bool(hit_summary) and hit_summary.get('cached_tokens_total', 0) > 0
                    and any(int(x) > 0 for x in b_hits),
            'overall_hit_ratio': hit_summary.get('overall_hit_ratio'),
            'cached_tokens_total': hit_summary.get('cached_tokens_total'),
            'prompt_tokens_total': hit_summary.get('prompt_tokens_total'),
            'lane_B_cached_tokens': b_hits,
            'CACHE_HIT_lines': (hit_summary.get('server_lines') or {}).get('CACHE-HIT'),
            'CACHE_MISS_lines': (hit_summary.get('server_lines') or {}).get('CACHE-MISS'),
            'restored_events': (hit_summary.get('server_lines') or {}).get('restored_events'),
            'restored_tokens': (hit_summary.get('server_lines') or {}).get('restored_tokens'),
            'restore_not_adopted': (hit_summary.get('server_lines') or {}).get('restore_not_adopted'),
        },
        '附加:发布后引用不可读=0': {'pass': pubrefs.get('total') == 0, **pubrefs},
        '附:drain 未超时(次数=0)': {
            'pass': drain_to == 0, 'drain_timeout_count': drain_to,
            'source': 'server.log/server-restart.log: drain timeout / drain timed out'},
        '附:lane B 达标≥目标 token': {
            'pass': cumulative >= ARGS.final_tokens, 'cumulative_tokens': cumulative,
            'target_tokens': ARGS.final_tokens,
            'source': 'lane B 累积循环终值（合同 §2 阶段 3）'},
        '附:配额淘汰=0': {
            'pass': evictions == 0, 'admission_eviction_lines': evictions,
            'source': 'server.log/server-restart.log: v4 admission eviction'},
    }
    # 批0：all_pass 只统计"本驱动能判"的门。pass=None 表示该门由别的阶段/工具产出
    # （合同④输出一致由 AB 脚本、合同⑤按链恢复由 routeb_probe）⇒ 既不因此把本轮判死，
    # 也绝不视作通过；单独列进 not_covered_by_driver 供报告逐条交代。
    _gates = {k: v for k, v in results['verdict'].items()
              if k != 'all_pass' and isinstance(v, dict)}
    results['verdict']['not_covered_by_driver'] = sorted(
        k for k, v in _gates.items() if v.get('pass') is None)
    results['verdict']['all_pass'] = all(v.get('pass') for v in _gates.values()
                                        if v.get('pass') is not None)
    dump(OUT / 'summary.json', results)
    log('跳过/脏状态口径: ' + results['skip_mode'])
    # 批0 修复（2026-10-04 T1 实测崩溃）：'not_covered_by_driver' 是**列表**，下面这行若直接
    # 对所有值调 .get('pass') 会抛 AttributeError: 'list' object has no attribute 'get'
    # （T1 首跑即崩在此，state.json 记 stage=lanes/exit_code=1）。改为非字典值原样输出。
    log('判据: ' + json.dumps({k: (v.get('pass') if isinstance(v, dict) else v)
                              for k, v in results['verdict'].items()
                              if k != 'all_pass'}, ensure_ascii=False))
    failed = [k for k, v in _gates.items() if v.get('pass') is not None and not v.get('pass')]
    log('COMPLETE %s all_pass=%s' % (OUT, results['verdict']['all_pass']))
    # S4e 配套（2026-10-03）：all_pass=False 时状态机必须落 failed（旧代码无条件 set('passed')，
    # 于是 t1e 在 drain timeout + 新判据不过的情况下仍被记为 passed）。
    if results['verdict']['all_pass']:
        _STATE.set('passed', stage='done', exit_code=0)
    else:
        _STATE.set('failed', stage='done', exit_code=3,
                   failure_reason='判据未全过: ' + ', '.join(failed))


if __name__ == '__main__':
    try:
        main()
    except BaseException as exc:                                 # noqa: BLE001
        if _STATE is None:
            raise
        if _STATE.data.get('state') != 'failed':
            _STATE.set('failed', stage=_STATE.data.get('stage'), exit_code=1,
                       failure_reason='%s: %s' % (type(exc).__name__, exc))
        # 让进程退出码与 state.json 记录一致（预校验失败=2，其余=1）。
        raise SystemExit(_STATE.data.get('exit_code') or 1)
