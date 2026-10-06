#!/usr/bin/env python3
import argparse
import importlib.util
import threading
import csv
import hashlib
import json
import os
import re
import signal
import socket
import subprocess
import time
import shutil
from pathlib import Path
from urllib import request

ROOT = Path(__file__).resolve().parents[2]
MODEL = Path('/mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4')
PYTHON = '/home/sy/miniconda3/envs/fastllm6/bin/python'
TOOLS = ROOT / 'build-unified-sm75/tools'
LIB = TOOLS / 'ftllm/libfastllm_tools.so'
PHYSICAL = [0, 1, 2, 3, 5, 6, 7, 8]
PORT = 18107
OUT = Path(__file__).resolve().parent
_spec = importlib.util.spec_from_file_location('previous_audit', OUT / 'audit_helpers.py')
previous = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(previous)

def save(path, value):
    Path(path).write_text(json.dumps(value, ensure_ascii=False, indent=2) + '\n')

def gpu_state():
    def rows(query):
        out = subprocess.check_output(['nvidia-smi', '--query-' + query,
                                       '--format=csv,noheader,nounits'], text=True,
                                      timeout=15)
        return list(csv.reader(out.splitlines(), skipinitialspace=True))
    cards = [{'index': int(r[0]), 'uuid': r[1].strip(),
              'memory_mib': int(r[2]), 'util_percent': int(r[3])}
             for r in rows('gpu=index,uuid,memory.used,utilization.gpu')]
    apps = [{'pid': int(r[0]), 'uuid': r[1].strip(), 'memory_mib': int(r[2])}
            for r in rows('compute-apps=pid,gpu_uuid,used_memory')]
    if sorted(x['index'] for x in cards) != list(range(10)):
        raise RuntimeError('incomplete GPU query')
    return {'gpus': cards, 'apps': apps}

def gate(out):
    state = gpu_state()
    save(out / 'preflight.json', state)
    busy = [x for x in state['gpus'] if x['index'] in PHYSICAL and
            (x['memory_mib'] != 0 or x['util_percent'] != 0)]
    if state['apps'] or busy:
        raise RuntimeError('GPU admission refused: ' + json.dumps(state, ensure_ascii=False))
    # Use the required process listing; cmdline is read only for identity,
    # retaining the existing check for an unrelated Python ftllm service.
    for line in subprocess.check_output(['ps', '-eo', 'pid,etimes,comm'], text=True).splitlines()[1:]:
        fields = line.split()
        if not fields:
            continue
        try:
            command = Path('/proc', fields[0], 'cmdline').read_bytes().replace(b'\0', b' ').decode(errors='replace')
        except OSError:
            continue
        if ('ftllm.cli server' in command or 'ftllm.server' in command) and 'audit_tp4.py' not in command:
            raise RuntimeError('another ftllm service is present')
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', PORT))
    return state

def sha(path):
    h = hashlib.sha256()
    with Path(path).open('rb') as f:
        for chunk in iter(lambda: f.read(1 << 20), b''):
            h.update(chunk)
    return h.hexdigest()

def count_prompt(tokenizer, text):
    rendered = tokenizer.apply_chat_template(
        [{'role': 'user', 'content': text}], tokenize=False,
        add_generation_prompt=True, enable_thinking=False)
    return len(tokenizer.encode(rendered, add_special_tokens=False))

def make_cases():
    os.environ['USE_TORCH'] = '0'
    from transformers import AutoTokenizer
    tok = AutoTokenizer.from_pretrained(str(MODEL), local_files_only=True)
    short = '写一个贪吃蛇'
    old = json.loads((ROOT / 'evidence/pp2-load-speedup-20261005/final-stable288-20261005-r1/long-request.json').read_text())
    source = old['messages'][0]['content']
    tail = '\n请写一个完整的贪吃蛇游戏，使用HTML、CSS和JavaScript。不要只返回校验码。'
    raw_ids = tok.encode(source, add_special_tokens=False)
    cut = 6800
    long_text = tok.decode(raw_ids[:cut]) + tail
    long_tokens = count_prompt(tok, long_text)
    assert 6600 <= long_tokens <= 7200, long_tokens
    return {
        'short_decode': {
            'body': {'model': 'qwen38-8k-pp2', 'stream': True, 'temperature': 0,
                     'top_p': 1, 'top_k': 1, 'repeat_penalty': 1, 'max_tokens': 512,
                     'chat_template_kwargs': {'enable_thinking': False},
                     'messages': [{'role': 'user', 'content': short}]},
            'expected_prompt_tokens': count_prompt(tok, short),
        },
        'long_decode': {
            'body': {'model': 'qwen38-8k-pp2', 'stream': True, 'temperature': 0,
                     'top_p': 1, 'top_k': 1, 'repeat_penalty': 1, 'max_tokens': 512,
                     'chat_template_kwargs': {'enable_thinking': False},
                     'messages': [{'role': 'user', 'content': long_text}]},
            'expected_prompt_tokens': long_tokens,
        },
    }

def descendants(pid):
    result = {pid}
    while True:
        rows = {}
        for p in Path('/proc').iterdir():
            if p.name.isdigit():
                try:
                    rows[int(p.name)] = int(p.joinpath('stat').read_text().split(') ', 1)[1].split()[1])
                except (OSError, ValueError, IndexError):
                    pass
        extra = {p for p, parent in rows.items() if parent in result} - result
        if not extra:
            return sorted(result)
        result |= extra

def request_json(body, timeout=1200):
    raw = json.dumps(body, ensure_ascii=False).encode()
    req = request.Request('http://127.0.0.1:%d/v1/chat/completions' % PORT,
                          data=raw, headers={'Content-Type': 'application/json'})
    start = time.monotonic()
    with request.urlopen(req, timeout=timeout) as resp:
        data = resp.read()
    return time.monotonic() - start, json.loads(data)

def request_stream(body, timeout=1200):
    raw = json.dumps(body, ensure_ascii=False).encode()
    req = request.Request('http://127.0.0.1:%d/v1/chat/completions' % PORT,
                          data=raw, headers={'Content-Type': 'application/json'})
    start = time.monotonic(); first = None; events = []; text = []
    with request.urlopen(req, timeout=timeout) as resp:
        for line in resp:
            if not line.startswith(b'data: '):
                continue
            payload = line[6:].strip()
            if payload == b'[DONE]':
                continue
            try:
                event = json.loads(payload)
            except json.JSONDecodeError:
                continue
            events.append(event)
            for choice in event.get('choices', []):
                delta = choice.get('delta') or {}
                piece = delta.get('content') or ''
                if piece:
                    if first is None:
                        first = time.monotonic()
                    text.append(piece)
    end = time.monotonic()
    final = next((e for e in reversed(events) if e.get('usage')), {})
    return {'wall_seconds': end - start,
            'ttft_seconds': None if first is None else first - start,
            'events': events, 'text': ''.join(text), 'usage': final.get('usage')}

def run(args):
    global ROOT, TOOLS, LIB
    if args.source_root:
        ROOT = Path(args.source_root).resolve()
    if args.package:
        TOOLS = Path(args.package).resolve()
        LIB = TOOLS / 'ftllm/libfastllm_tools.so'
    out = Path(args.out).resolve(); out.mkdir(parents=True, exist_ok=False)
    for file in ('audit_tp4.py', 'token_observer.py', 'audit_helpers.py'):
        shutil.copyfile(OUT / file, out / file)
    commit = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()
    status = subprocess.check_output(['git', 'status', '--short'], cwd=ROOT, text=True)
    plan_path = Path(args.plan_from) if args.plan_from else ROOT / 'evidence/tp4-pp2-unification-20261006/fixed-plan.json'
    cases = json.loads(plan_path.read_text())['cases']
    save(out / 'manifest.json', {'commit': commit, 'git_status': status,
        'library': str(LIB), 'library_sha256': sha(LIB), 'physical_gpus': PHYSICAL,
        'logical_pp_devices': 'cuda:0,1,2,3;cuda:4,5,6,7', 'chunk': args.chunk,
        'mtp': args.mtp, 'triton': args.triton, 'graph': args.graph,
        'stage0_graph': args.stage0_graph, 'source_root': str(ROOT), 'cases': {
            k: {'expected_prompt_tokens': v['expected_prompt_tokens'],
                'body': v['body']} for k, v in cases.items()}})
    if args.wait_gpus:
        wait_notice = 0
        with (out / 'admission-history.jsonl').open('w') as history:
            while True:
                try:
                    state = gate(out)
                    history.write(json.dumps({'monotonic': time.monotonic(), 'state': state, 'ready': True}) + '\n')
                    history.flush()
                    break
                except Exception as exc:
                    history.write(json.dumps({'monotonic': time.monotonic(), 'ready': False, 'error': str(exc)}) + '\n')
                    history.flush()
                    if time.monotonic() > wait_notice:
                        print(json.dumps({'admission': 'WAIT', 'reason': str(exc)}, ensure_ascii=False), flush=True)
                        wait_notice = time.monotonic() + 30
                    time.sleep(2)
    else:
        gate(out)
    uuid_csv = ','.join(c['uuid'] for c in gpu_state()['gpus'] if c['index'] in PHYSICAL)
    env = {k: v for k, v in os.environ.items() if not k.startswith(('FASTLLM_', 'NCCL_'))}
    env.update({'CUDA_VISIBLE_DEVICES': uuid_csv, 'CUDA_DEVICE_ORDER': 'PCI_BUS_ID',
        'PYTHONPATH': str(TOOLS), 'PYTHONUNBUFFERED': '1', 'PYTHONDONTWRITEBYTECODE': '1',
        'USE_TORCH': '0', 'HF_HUB_OFFLINE': '1', 'TRANSFORMERS_OFFLINE': '1',
        'HF_HOME': str(out / 'hf'), 'TMPDIR': str(out / 'tmp'),
        'FASTLLM_PP': '1', 'FASTLLM_QWEN4_PP_DEVICES': 'cuda:0,1,2,3;cuda:4,5,6,7',
        'FASTLLM_QWEN4_ENABLE_MTP': str(args.mtp), 'FASTLLM_QWEN4_MTP_TRACE': '1' if args.trace else '0',
        'FASTLLM_QWEN4_PP_TIMING': '1' if args.timing else '0',
        'FASTLLM_QWEN4_INFER_TIMING': '1' if args.infer_timing else '0',
        'FASTLLM_CUDA_TRITON': '1' if args.triton else '0',
        'FASTLLM_CUDA_GRAPH': '1' if args.graph else '0',
        'AUDIT_TOKENS': str(out / 'native-tokens.jsonl'),
        'NCCL_SHM_DISABLE': '1', 'NCCL_P2P_DISABLE': '0', 'NCCL_P2P_LEVEL': 'PHB'})
    if args.triton:
        env.update({
            'FASTLLM_CUDA_TRITON_PYTHON': PYTHON,
            'FASTLLM_CUDA_TRITON_SERVER_SCRIPT': str(OUT / 'triton32_server.py'),
            'FASTLLM_CUDA_TRITON_SERVER_LOG': str(out / 'triton-server.log'),
            'FASTLLM_CUDA_TRITON_CACHE_DIR': str(OUT / 'triton32-cubins'),
            'FASTLLM_CUDA_TRITON_SERVER_PORT': '18108',
            'TRITON_CACHE_DIR': str(OUT / 'triton32-compiler-cache'),
            'FASTLLM_CUDA_TRITON_LINEAR_FP8': '0',
            'FASTLLM_CUDA_TRITON_MERGE_MOE': '0',
            'FASTLLM_CUDA_TRITON_QWEN4_SPARSE_ATTENTION': '0',
        })
        for suffix in ('VARLEN_PREFILL', 'COMBINED_BA', 'COMBINED_CONV_INPUT',
                       'COMBINED_Z', 'FUSED_OUTPUT_GATE', 'KKT', 'MAPPED_KKT',
                       'POSTCONV', 'RAGGED_POSTCONV', 'RECOMPUTE'):
            env['FASTLLM_CUDA_TRITON_CHUNK_GDN_' + suffix] = '0'
    env['CUDA_CACHE_PATH'] = str(OUT / 'cuda-cache')
    if args.stage0_graph:
        env['FASTLLM_QWEN4_PP_STAGE0_GRAPH'] = '1'
        env['FASTLLM_QWEN4_GRAPH_REPORT'] = '1'
    if args.profile:
        env['AUDIT_PROFILE'] = '1'
    (out / 'tmp').mkdir()
    command = [PYTHON, '-B', str(OUT / 'token_observer.py'), 'server', str(MODEL), '--tp',
        '0,1,2,3,4,5,6,7', '--atype', 'float16', '--low_gpu_mem', '--gpu_mem_ratio',
        '0.9', '--kv_cache_dtype', 'fp8_e4m3', '--max_batch', '1',
        '--chunked_prefill_size', str(args.chunk), '--mtp', str(args.mtp), '--ngram_device', 'disk',
        '--max_context_length', '8192', '--tokens', '8192', '--prefix_cache', 'false',
        '--temperature', '0', '--top_p', '1', '--top_k', '1', '--repeat_penalty', '1',
        '--enable_thinking', 'false', '--startup-progress', 'ndjson',
        '--model_name', 'qwen38-8k-pp2', '--host', '127.0.0.1', '--port', str(PORT)]
    if args.profile:
        command = ['/usr/local/cuda-13.4/bin/nsys', 'profile', '--trace=cuda-sw',
            '--sample=none', '--cpuctxsw=none', '--capture-range=cudaProfilerApi',
            '--capture-range-end=repeat:2:sync', '--kill=none', '--output', str(out / 'nsight')] + command
    save(out / 'command.json', {'command': command, 'environment': {k: env[k] for k in env if
         k.startswith(('CUDA_', 'FASTLLM_', 'NCCL_', 'PYTHONPATH'))}})
    save(out / 'gate-immediately-before-start.json', gate(out))
    (out / 'server.log.txt').touch(); log = (out / 'server.log.txt').open('w')
    process = subprocess.Popen(command, cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT,
                               start_new_session=True)
    save(out / 'process.json', {'pid': process.pid, 'pgid': os.getpgid(process.pid)})
    registry = {process.pid: previous.proc(process.pid)['start']}
    start_identity = registry[process.pid]
    stop_monitor = threading.Event()
    invalid = []
    def monitor():
        with (out / 'resources.jsonl').open('w') as f:
            while not stop_monitor.is_set():
                try:
                    sample = previous.gpu_state()
                    own = previous.owned(process.pid, start_identity, registry)
                    foreign = sorted({p['pid'] for p in sample['apps']} - set(own))
                    if foreign:
                        invalid.append('foreign GPU process ' + str(foreign))
                    sample['foreign_pids'] = foreign
                    sample['monotonic'] = time.monotonic()
                    sample['processes'] = []
                    for pid in own:
                        try:
                            procstatus = Path('/proc/%d/status' % pid).read_text()
                            vals = {k: int(v) for k,v in re.findall(r'^(VmRSS|VmSwap):\s+(\d+)', procstatus, re.M)}
                            if vals.get('VmRSS',0) > 25165824:
                                invalid.append('RSS >24GiB')
                            sample['processes'].append({'pid':pid, **vals, 'io':Path('/proc/%d/io' % pid).read_text()})
                        except OSError:
                            pass
                    sample['diskstats'] = [x for x in Path('/proc/diskstats').read_text().splitlines() if 'nvme' in x]
                    f.write(json.dumps(sample) + '\n'); f.flush()
                    if invalid:
                        for pid in own:
                            try:
                                os.kill(pid, signal.SIGTERM)
                            except ProcessLookupError:
                                pass
                except Exception as e:
                    invalid.append('monitor failed ' + str(e))
                    for pid in previous.owned(process.pid, start_identity, registry):
                        try:
                            os.kill(pid, signal.SIGTERM)
                        except ProcessLookupError:
                            pass
                stop_monitor.wait(2)
    mon = threading.Thread(target=monitor, daemon=True); mon.start()
    report = {'status':'RUNNING', 'requests':[], 'errors':[]}
    save(out / 'report.json', report)
    try:
        deadline = time.monotonic() + 1800
        progress = 0

        while time.monotonic() < deadline:
            if process.poll() is not None:
                raise RuntimeError('server exited %s' % process.returncode)
            if invalid:
                raise RuntimeError(invalid[-1])
            text = (out / 'server.log.txt').read_text(errors='replace')
            if time.monotonic() > progress:
                print(json.dumps({'startup':'loading','pid':process.pid,'tail':text[-300:]},ensure_ascii=False),flush=True)
                progress = time.monotonic()+30
            ready = re.search(r'FTLLM_PROGRESS (\{[^\n]*"type":\s*"startup.ready"[^\n]*\})', text)
            if ready:
                report['startup'] = json.loads(ready.group(1))
                save(out / 'startup.json', report['startup'])
                print(json.dumps({'startup':'ready','details':report['startup']},ensure_ascii=False),flush=True)
                break
            time.sleep(2)
        else:
            raise RuntimeError('startup timeout')
        maps = []
        service_pid = process.pid
        for pid in previous.owned(process.pid, start_identity, registry):
            try:
                rows = [x for x in Path('/proc/%d/maps' % pid).read_text().splitlines()
                        if 'libfastllm_tools.so' in x]
                if rows:
                    service_pid = pid; maps += rows
            except OSError:
                pass
        save(out / 'library-maps.json', maps)
        if not any(str(LIB) in x for x in maps):
            raise RuntimeError('wrong library maps: ' + str(maps))
        for round_id in range(1, args.rounds + 1):
            for case_name in ('short_decode', 'long_decode'):
                if invalid:
                    raise RuntimeError(invalid[-1])
                case = cases[case_name]
                tag = '%s-r%d' % (case_name, round_id)
                save(out / (tag + '-request.json'), case['body'])
                marker = (out / 'server.log.txt').stat().st_size
                native_before = len((out / 'native-tokens.jsonl').read_text().splitlines()) if (out / 'native-tokens.jsonl').exists() else 0
                result = request_stream(case['body'])
                save(out / (tag + '-response.json'), result)
                time.sleep(.2)
                with (out / 'server.log.txt').open('rb') as f:
                    f.seek(marker); request_log = f.read().decode(errors='replace')
                (out / (tag + '-server.log.txt')).write_text(request_log)
                native_rows = [json.loads(x) for x in (out / 'native-tokens.jsonl').read_text().splitlines()][native_before:]
                if len(native_rows) != 1:
                    raise RuntimeError('Incomplete native response: streams=%d usage=%s service_exit=%s; server_log_tail=%s' %
                        (len(native_rows), result.get('usage'), process.poll(), request_log[-1800:]))
                native = native_rows[0]
                batches = native['batches']; total = sum(len(x['ids']) for x in batches)
                span = batches[-1]['monotonic'] - batches[0]['monotonic']
                result['native_output_tokens'] = total
                result['native_ttft_seconds'] = batches[0]['monotonic'] - native['launch_monotonic']
                result['native_decode_seconds'] = span
                result['native_decode_tokens_per_second'] = (total-len(batches[0]['ids'])) / span if span > 0 else None
                result['prefill'] = previous.extract_prefill(request_log)
                assert result['usage']['prompt_tokens'] == case['expected_prompt_tokens'], result['usage']
                assert result['usage']['completion_tokens'] == 512 and total == 512, (result['usage'], total)
                assert len(result['prefill']) == 1, result['prefill']
                result['case'] = case_name; result['round'] = round_id
                result['text_sha256'] = hashlib.sha256(result['text'].encode()).hexdigest()
                result['finish_reason'] = next((c['finish_reason'] for e in reversed(result['events']) for c in e.get('choices',[]) if c.get('finish_reason')), None)
                save(out / (tag + '-response.json'), result)
                row = {k:v for k,v in result.items() if k not in ('events','text')}
                report['requests'].append(row); save(out / 'report.json',report)
                print(json.dumps({k:row[k] for k in ('case','round','wall_seconds','ttft_seconds','native_decode_tokens_per_second','prefill','text_sha256','usage')},ensure_ascii=False),flush=True)
        rows = report['requests']
        log.flush()
        logtext = (out / 'server.log.txt').read_text(errors='replace')
        save(out / 'summary.json', {'decode': rows,
            'prefill_log_lines': re.findall(r'\[Prompt\][^\n]*', logtext),
            'decode_log_lines': re.findall(r'\[Decode\][^\n]*', logtext),
            'mtp_lines': re.findall(r'\[Qwen4 MTP\][^\n]*', logtext),
            'pp_timing_lines': re.findall(r'\[PP2 TIMING\][^\n]*', logtext),
            'library_sha256_after': sha(LIB)})
    except Exception as e:
        report['status'] = 'FAIL'; report['errors'].append(str(e))
        print(json.dumps({'error':str(e)},ensure_ascii=False),flush=True)
    else:
        report['status'] = 'PASS'
    finally:
        stop_monitor.set(); mon.join(timeout=20)
        log.close()
        try:
            if args.profile and 'service_pid' in locals() and service_pid != process.pid:
                os.kill(service_pid, signal.SIGTERM)
                try:
                    process.wait(timeout=45)
                except subprocess.TimeoutExpired:
                    pass
            previous.stop_owned(process, start_identity, registry, out)
        except Exception as e:
            report['status']='FAIL_CLEANUP'; report['errors'].append(str(e))
        report['resource_errors']=invalid
        if invalid and report['status'] != 'FAIL_CLEANUP':
            report['status'] = 'INVALID_RESOURCE'
        report['library_sha256_after']=sha(LIB)
        save(out / 'report.json', report)
        time.sleep(2)
        try:
            after = gpu_state()
            after['query_status'] = 'COMPLETE'
        except Exception as exc:
            after = {'query_status': 'UNKNOWN', 'error': str(exc)}
        save(out / 'resources-after.json', after)

if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', required=True); ap.add_argument('--chunk', type=int, default=128)
    ap.add_argument('--rounds',type=int,default=2); ap.add_argument('--mtp',type=int,default=1)
    ap.add_argument('--trace',action='store_true'); ap.add_argument('--graph',action='store_true')
    ap.add_argument('--profile',action='store_true')
    ap.add_argument('--package')
    ap.add_argument('--infer-timing',action='store_true')
    ap.add_argument('--wait-gpus',action='store_true')
    ap.add_argument('--stage0-graph',action='store_true')
    ap.add_argument('--source-root')
    ap.add_argument('--plan-from')
    ap.add_argument('--triton', action='store_true'); ap.add_argument('--timing', action='store_true')
    run(ap.parse_args())
