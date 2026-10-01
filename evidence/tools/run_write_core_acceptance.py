#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""SSD 写核心统一验收 runner（计划 §18.3）

设计边界（务必先读）：
- 本脚本**只做编排**：真正的采集仍由 测试/ssd_write_acceptance.py 执行，独立审计仍由
  测试/ssd_audit_cache_v4.py 执行。它不重新实现业务逻辑，也不改产品行为。
- 每个阶段写一份独立状态文件（phases/<name>.json，含 new/running/passed/failed），
  **绝不覆盖旧报告**；run-dir 必须是项目内的全新目录。
- 每份结果都绑定 library / source / config 的 sha256；`--resume-from` 只有在
  **库与源码指纹都相同**时才跳过已 passed 的阶段，旧版本 passed 不得继承。
- 任何临时文件都写在 run-dir 内（TMPDIR 也指过去），项目规则禁止写 /tmp。
- 本脚本不发信号杀别人进程：服务生命周期由采集脚本自己负责（它有 finally）。

用法示例（真机）：
  setsid -w nohup /home/sy/miniconda3/envs/fastllm5/bin/python \
      测试/run_write_core_acceptance.py \
      --run-dir <项目内新目录> --repo /mnt/nvme/LLM/0925/fastllm-ssd-rewrite \
      --library <...>/libfastllm_tools.so --rounds 3 --matrix write-core \
      > <run-dir>/runner.log 2>&1 &

空跑自检（不需要 GPU、不启动服务）：
  测试/run_write_core_acceptance.py --run-dir <项目内新目录> --dry-run
"""

import argparse
import datetime
import hashlib
import json
import os
import subprocess
import sys
import time
from pathlib import Path

PROJECT_ROOT = Path('/mnt/nvme/LLM/0925')
ACCEPTANCE = PROJECT_ROOT / '测试' / 'ssd_write_acceptance.py'
AUDIT = PROJECT_ROOT / '测试' / 'ssd_audit_cache_v4.py'
DEFAULT_PYTHON = '/home/sy/miniconda3/envs/fastllm5/bin/python'
SOURCE_FILES = [
    'src/utils/disk_prefix_cache.cpp',
    'include/utils/disk_prefix_cache.h',
    'src/utils/disk_prefix_format_v4.cpp',
    'src/models/qwen3_5_persistent.inc',
]


def now():
    return datetime.datetime.now().strftime('%Y-%m-%dT%H:%M:%S')


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, 'rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest()


def source_fingerprint(repo):
    parts = []
    for name in SOURCE_FILES:
        path = Path(repo) / name
        parts.append('%s=%s' % (name, sha256_file(path) if path.exists() else 'MISSING'))
    return hashlib.sha256('\n'.join(parts).encode()).hexdigest()


def require_project_path(path, label):
    resolved = Path(path).resolve()
    if not str(resolved).startswith(str(PROJECT_ROOT) + os.sep):
        raise SystemExit('[runner] 拒绝：%s 必须在项目内（%s）：%s' % (label, PROJECT_ROOT, resolved))
    if str(resolved).startswith('/tmp'):
        raise SystemExit('[runner] 拒绝：%s 不得在 /tmp 下：%s' % (label, resolved))
    return resolved


def preflight(repo, port):
    """返回 (ok, 报告 dict)。任何一项查不到一律视为"不能开跑"，不当作空闲。"""
    report = {'checked_at': now(), 'problems': []}
    try:
        smi = subprocess.run(
            ['nvidia-smi', '--query-gpu=index,uuid,memory.used,utilization.gpu',
             '--format=csv,noheader'], capture_output=True, text=True)
    except FileNotFoundError:
        report['problems'].append('nvidia-smi 不存在')
        return False, report
    if smi.returncode != 0:
        report['problems'].append('nvidia-smi 查询失败（不视为空闲）')
        return False, report
    gpus, uuid_to_index = {}, {}
    for line in smi.stdout.strip().splitlines():
        index, uuid, mem, util = [item.strip() for item in line.split(',')]
        gpus[index] = {'mem': mem, 'util': util}
        uuid_to_index[uuid] = index
    report['gpus'] = gpus
    apps = subprocess.run(
        ['nvidia-smi', '--query-compute-apps=gpu_uuid,pid,used_memory',
         '--format=csv,noheader'], capture_output=True, text=True)
    busy = []
    if apps.returncode == 0:
        for line in apps.stdout.strip().splitlines():
            if not line.strip():
                continue
            uuid, pid, mem = [item.strip() for item in line.split(',')]
            if uuid_to_index.get(uuid) in ('5', '6', '7', '8', '9'):
                busy.append({'gpu': uuid_to_index[uuid], 'pid': pid, 'mem': mem})
    report['gpu5_9_compute_apps'] = busy
    if busy:
        report['problems'].append('GPU5-9 有别人的计算进程')
    try:
        with open('/proc/loadavg') as stream:
            report['loadavg'] = stream.read().strip()
    except OSError:
        pass
    meminfo = {}
    try:
        with open('/proc/meminfo') as stream:
            for line in stream:
                key, _, rest = line.partition(':')
                meminfo[key] = rest.strip()
        available = int(meminfo.get('MemAvailable', '0 kB').split()[0]) // 1024
        report['mem_available_mib'] = available
        if available < 8192:
            report['problems'].append('可用内存不足 8 GiB')
    except (OSError, ValueError):
        report['problems'].append('读不到 /proc/meminfo')
    listeners = subprocess.run(['ss', '-ltn'], capture_output=True, text=True).stdout
    report['port_busy'] = (':%d' % port) in listeners
    if report['port_busy']:
        report['problems'].append('端口 %d 已被占用（停止，不请求别人的服务）' % port)
    ftllm = subprocess.run(['pgrep', '-x', 'ftllm'], capture_output=True, text=True)
    report['ftllm_pids'] = ftllm.stdout.split()
    if report['ftllm_pids']:
        report['problems'].append('已有 ftllm 进程在跑')
    report['library_exists'] = (Path(repo) / 'build-rewrite/tools/ftllm/libfastllm_tools.so').exists()
    return not report['problems'], report


GPU_WAIT_INDICES = tuple(range(5, 10))  # GPU5-9


def wait_for_gpu_idle(run_dir, timeout_seconds=180, threshold_mib=500, poll_seconds=3):
    """阶段开始前等待 GPU5-9 显存回落到安全水位。

    - 用 nvidia-smi --query-gpu=index,memory.used 取所有卡，只看索引 5..9；
    - 合计显存 < threshold_mib 视为空闲 -> 返回 True；
    - 超时或 nvidia-smi 查询失败 -> 返回 False（查询失败**绝不**当作空闲），并打印清晰原因；
    - 每次轮询结果（时间戳 + 合计 MiB）追加写入 run-dir/logs/gpu-wait.log，便于事后核对。
    """
    log_path = Path(run_dir) / 'logs' / 'gpu-wait.log'
    log_path.parent.mkdir(parents=True, exist_ok=True)
    watched = {str(index) for index in GPU_WAIT_INDICES}
    deadline = time.monotonic() + max(0.0, float(timeout_seconds))

    def note(message):
        with open(log_path, 'a', encoding='utf-8') as stream:
            stream.write(message + '\n')

    def fail(reason):
        note('%s\tQUERY-FAIL\t%s' % (now(), reason))
        print('[runner] 等待 GPU 显存回落失败：%s' % reason)
        return False

    while True:
        try:
            smi = subprocess.run(
                ['nvidia-smi', '--query-gpu=index,memory.used',
                 '--format=csv,noheader,nounits'],
                capture_output=True, text=True)
        except FileNotFoundError:
            return fail('nvidia-smi 不存在，无法确认 GPU5-9 显存（不视为空闲）')
        if smi.returncode != 0:
            return fail('nvidia-smi 查询失败（returncode=%d，不视为空闲）%s' % (
                smi.returncode, (smi.stderr or '').strip()))
        total_mib, seen = 0, set()
        try:
            for line in smi.stdout.strip().splitlines():
                if not line.strip():
                    continue
                index, mem = [item.strip() for item in line.split(',')]
                if index in watched:
                    total_mib += int(float(mem))
                    seen.add(index)
        except (ValueError, IndexError):
            return fail('nvidia-smi 输出无法解析（不视为空闲）：%r' % smi.stdout)
        if watched - seen:
            return fail('nvidia-smi 未返回 GPU %s，无法确认显存（不视为空闲）'
                        % ','.join(sorted(watched - seen, key=int)))
        idle = total_mib < threshold_mib
        note('%s\t%d MiB\t%s' % (now(), total_mib, 'idle' if idle else 'busy'))
        if idle:
            print('[runner] GPU5-9 合计显存 %d MiB < %d MiB，视为空闲'
                  % (total_mib, threshold_mib))
            return True
        if time.monotonic() >= deadline:
            reason = ('等待 GPU5-9 显存回落超时（%ss）：当前合计 %d MiB >= %d MiB'
                      % (timeout_seconds, total_mib, threshold_mib))
            note('%s\tTIMEOUT\t%s' % (now(), reason))
            print('[runner] 等待 GPU 显存回落失败：%s' % reason)
            return False
        print('[runner] GPU5-9 合计显存 %d MiB >= %d MiB，%ss 后重试'
              % (total_mib, threshold_mib, poll_seconds))
        time.sleep(poll_seconds)


def build_phases(args):
    """按矩阵返回阶段列表；每个阶段 = (名字, 说明, 子进程命令, 子进程 env 覆盖)。"""
    run_dir = args.run_dir
    sizes = [str(size) for size in args.sizes]
    common_env = {
        'SSD_RUN': str(run_dir / 'collect'),
        'SSD_LIB': str(args.library),
        'SSD_GPU_GROUP': str(args.gpu_group),
        'SSD_PORT': str(args.port),
        'SSD_HASH_MODE': args.hash_mode,
        'SSD_CPU_SAMPLE': '1' if args.cpu_sample else '0',
        'PYTHONDONTWRITEBYTECODE': '1',
        'TMPDIR': str(run_dir / 'tmp'),
    }
    python = args.python
    acceptance = str(ACCEPTANCE)

    def acceptance_cmd(tag, extra):
        return [python, acceptance, '--tag', tag, '--rounds', str(args.rounds),
                '--sizes', *sizes, '--storage-version', '4', *extra]

    phases = [
        ('serial-2048', '真机 interval=2048 串行',
         acceptance_cmd('runner-serial-2048', ['--interval', '2048']), common_env),
        ('serial-4096', '真机 interval=4096 串行',
         acceptance_cmd('runner-serial-4096', ['--interval', '4096']), common_env),
    ]
    for concurrency in (2, 4, 8):
        phases.append((
            'conc-%d' % concurrency, '并发 C=%d' % concurrency,
            acceptance_cmd('runner-conc-%d' % concurrency,
                           ['--interval', '4096', '--concurrency', str(concurrency)]),
            common_env))
    phases.append((
        'shutdown', '正常停服（SIGTERM）后核对排空',
        acceptance_cmd('runner-shutdown', ['--interval', '4096', '--shutdown-check']),
        common_env))
    phases.append((
        'kill9', '写入途中强杀 + 重启恢复',
        acceptance_cmd('runner-kill9', ['--interval', '4096', '--kill9-check',
                                        '--kill9-after-commits', '3', '--restart-hit']),
        common_env))
    phases.append((
        'erase-compact', '小配额逼真实淘汰 + 真实压缩',
        acceptance_cmd('runner-erase', ['--interval', '4096', '--disk-gb', '1',
                                        '--restart-hit']),
        common_env))
    phases.append((
        'audit', '独立审计：对每个阶段的缓存目录逐对象核对',
        [python, str(AUDIT)] + [str(run_dir / 'collect' / tag / ('round-%d' % rnd) / 'cache')
                                for tag in ('runner-serial-2048', 'runner-serial-4096',
                                            'runner-kill9', 'runner-erase')
                                for rnd in range(1, args.rounds + 1)],
        common_env))
    return phases


def load_records(phases_dir):
    records = {}
    if phases_dir.exists():
        for path in sorted(phases_dir.glob('*.json')):
            if path.name == 'state.json':
                continue
            try:
                records[path.stem] = json.loads(path.read_text())
            except (OSError, ValueError):
                continue
    return records


def write_record(phases_dir, name, record):
    (phases_dir / ('%s.json' % name)).write_text(
        json.dumps(record, ensure_ascii=False, indent=2), encoding='utf-8')


def write_state(phases_dir, records):
    state = {name: record.get('status', 'new') for name, record in sorted(records.items())}
    (phases_dir / 'state.json').write_text(
        json.dumps({'updated_at': now(), 'phases': state}, ensure_ascii=False, indent=2),
        encoding='utf-8')


def main():
    parser = argparse.ArgumentParser(description='SSD 写核心统一验收 runner（计划 §18.3）')
    parser.add_argument('--run-dir', required=True, help='项目内的全新目录')
    parser.add_argument('--repo', default=str(PROJECT_ROOT / 'fastllm-ssd-rewrite'))
    parser.add_argument('--library',
                        default=str(PROJECT_ROOT / 'fastllm-ssd-rewrite/build-rewrite/tools/ftllm/libfastllm_tools.so'))
    parser.add_argument('--baseline-manifest', default='', help='S1 证据或匹配基线（可空）')
    parser.add_argument('--rounds', type=int, default=3)
    parser.add_argument('--sizes', type=int, nargs='+', default=[16384, 32768])
    parser.add_argument('--matrix', default='write-core', choices=['write-core'])
    parser.add_argument('--resume-from', default='', help='从该阶段开始（仅同库同源码才跳过已 passed 项）')
    parser.add_argument('--final-250k', action='store_true',
                        help='仅当前置汇总全部通过时可用（本 runner 只做守卫，不实现 250K）')
    parser.add_argument('--python', default=DEFAULT_PYTHON)
    parser.add_argument('--port', type=int, default=8081)
    parser.add_argument('--gpu-group', default='1', help='1 -> GPU5-9')
    parser.add_argument('--hash-mode', default='pool4')
    parser.add_argument('--cpu-sample', action='store_true')
    parser.add_argument('--dry-run', action='store_true', help='只校验接线与前置，不启动服务、不跑 GPU')
    args = parser.parse_args()

    args.run_dir = require_project_path(args.run_dir, 'run-dir')
    args.repo = require_project_path(args.repo, 'repo')
    args.library = require_project_path(args.library, 'library')
    if args.final_250k:
        raise SystemExit('[runner] --final-250k 需要前置汇总全部通过；本 runner 只做守卫，拒绝直接执行')

    if not args.library.exists():
        raise SystemExit('[runner] 库文件不存在：%s' % args.library)
    if not ACCEPTANCE.exists() or not AUDIT.exists():
        raise SystemExit('[runner] 缺少采集或审计脚本：%s / %s' % (ACCEPTANCE, AUDIT))

    phases_dir = args.run_dir / 'phases'
    fresh = not (args.run_dir / 'summary.json').exists()
    if fresh:
        if args.run_dir.exists() and any(args.run_dir.iterdir()):
            raise SystemExit('[runner] run-dir 必须为空目录（不覆盖旧报告）：%s' % args.run_dir)
    elif not args.resume_from:
        raise SystemExit('[runner] run-dir 已有结果；续跑请显式给 --resume-from')
    for sub in ('collect', 'logs', 'tmp', 'phases'):
        (args.run_dir / sub).mkdir(parents=True, exist_ok=True)
    os.environ['TMPDIR'] = str(args.run_dir / 'tmp')

    library_sha = sha256_file(args.library)
    source_sha = source_fingerprint(args.repo)
    config = {
        'run_dir': str(args.run_dir), 'repo': str(args.repo), 'library': str(args.library),
        'library_sha256': library_sha, 'source_sha256': source_sha,
        'baseline_manifest': args.baseline_manifest, 'rounds': args.rounds,
        'sizes': args.sizes, 'matrix': args.matrix, 'port': args.port,
        'gpu_group': args.gpu_group, 'hash_mode': args.hash_mode,
        'started_at': now(), 'dry_run': args.dry_run,
    }
    (args.run_dir / 'config.json').write_text(
        json.dumps(config, ensure_ascii=False, indent=2), encoding='utf-8')

    records = load_records(phases_dir)
    previous = {name: record for name, record in records.items()}

    ok, report = preflight(args.repo, args.port)
    (args.run_dir / 'logs' / 'preflight.json').write_text(
        json.dumps(report, ensure_ascii=False, indent=2), encoding='utf-8')
    records['preflight'] = {
        'name': 'preflight', 'status': 'passed' if ok else 'blocked',
        'checked_at': report['checked_at'], 'library_sha256': library_sha,
        'source_sha256': source_sha, 'problems': report['problems'],
    }
    if not ok and not args.dry_run:
        write_record(phases_dir, 'preflight', records['preflight'])
        write_state(phases_dir, records)
        print('[runner] 前置检查未通过，未启动任何阶段：%s' % '；'.join(report['problems']))
        return 3

    started_from = False
    results = []
    for name, description, command, extra_env in build_phases(args):
        if args.resume_from and not started_from:
            if name == args.resume_from:
                started_from = True
            else:
                prior = previous.get(name)
                if prior and prior.get('status') == 'passed' \
                        and prior.get('library_sha256') == library_sha \
                        and prior.get('source_sha256') == source_sha:
                    results.append({'name': name, 'status': 'skipped-same-fingerprint'})
                    print('[runner] 跳过 %s（同库同源码已 passed）' % name)
                    continue
                print('[runner] 指纹不同或未 passed，重跑 %s' % name)
        phase_started_at = now()
        if not wait_for_gpu_idle(args.run_dir):
            record = {
                'name': name, 'description': description, 'status': 'blocked',
                'started_at': phase_started_at, 'finished_at': now(),
                'library_sha256': library_sha, 'source_sha256': source_sha,
                'command': command,
                'env_overrides': {key: str(value) for key, value in extra_env.items()},
                'log': str(args.run_dir / 'logs' / ('%s.log' % name)),
                'reason': '等待 GPU5-9 显存回落超时或查询失败（不启动该阶段）；'
                          '详见 %s' % (args.run_dir / 'logs' / 'gpu-wait.log'),
            }
            write_record(phases_dir, name, record)
            records[name] = record
            write_state(phases_dir, records)
            print('[runner] %s 阻塞：等待 GPU 显存回落超时/查询失败，未启动该阶段' % name)
            results.append({'name': name, 'status': 'blocked'})
            break
        log_path = args.run_dir / 'logs' / ('%s.log' % name)
        record = {
            'name': name, 'description': description, 'status': 'running',
            'started_at': now(), 'library_sha256': library_sha,
            'source_sha256': source_sha, 'command': command,
            'env_overrides': {key: str(value) for key, value in extra_env.items()},
            'log': str(log_path),
        }
        write_record(phases_dir, name, record)
        records[name] = record
        write_state(phases_dir, records)
        print('[runner] >>> %s：%s' % (name, description))
        print('[runner]     %s' % ' '.join(command))
        if args.dry_run:
            record.update({'status': 'dry-run', 'finished_at': now(), 'exit_code': None})
            write_record(phases_dir, name, record)
            records[name] = record
            write_state(phases_dir, records)
            results.append({'name': name, 'status': 'dry-run'})
            continue
        env = dict(os.environ)
        env.update({key: str(value) for key, value in extra_env.items()})
        with open(log_path, 'ab') as stream:
            stream.write(('\n=== %s start %s ===\n' % (name, now())).encode())
            stream.flush()
            code = subprocess.call(command, cwd=str(PROJECT_ROOT / '测试'), env=env,
                                   stdout=stream, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
            stream.write(('\n=== %s exit=%d %s ===\n' % (name, code, now())).encode())
        record.update({'status': 'passed' if code == 0 else 'failed',
                       'finished_at': now(), 'exit_code': code})
        if code != 0:
            record['reason'] = '子进程退出码 %d；详见 %s' % (code, log_path)
        write_record(phases_dir, name, record)
        write_state(phases_dir, records)
        results.append({'name': name, 'status': record['status'], 'exit_code': code})
        if code != 0:
            break

    final_state = {name: record.get('status') for name, record in sorted(records.items())}
    summary = {
        'generated_at': now(), 'dry_run': args.dry_run,
        'library_sha256': library_sha, 'source_sha256': source_sha,
        'config': str(args.run_dir / 'config.json'), 'phases': results,
        'state': final_state,
        'passed': all(item.get('status') in ('passed', 'dry-run', 'skipped-same-fingerprint')
                      for item in results) and bool(results),
        'note': '本 runner 只做编排；采样口径与通过判据以 测试/ssd_write_acceptance.py '
                '与 测试/ssd_audit_cache_v4.py 的输出为准。',
    }
    (args.run_dir / 'summary.json').write_text(
        json.dumps(summary, ensure_ascii=False, indent=2), encoding='utf-8')
    print('[runner] 汇总：%s' % json.dumps(final_state, ensure_ascii=False))
    print('[runner] summary.json -> %s' % (args.run_dir / 'summary.json'))
    return 0 if summary['passed'] else 1


if __name__ == '__main__':
    sys.exit(main())
