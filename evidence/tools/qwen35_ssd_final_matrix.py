#!/usr/bin/env python3
"""One bounded matrix: primary cache on, SSD off/on/restart; real token IDs.

Runs one model at a time to avoid exhausting host RAM. Every phase has fresh
logs/scratch; only the SSD store is reused by the intentional restart.
"""
import argparse
import ctypes
import ctypes.util
import csv
import datetime
import importlib.util
import json
import os
import re
from pathlib import Path
import signal
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from threading import Lock

REPO = Path(__file__).resolve().parents[2]
PY = '/home/sy/miniconda3/envs/fastllm5/bin/python'
MODEL = '/mnt/nvme/Qwen/Qwen3.8-27B-FP8'
DRAFT = '/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2'


def resource_check():
    raw = subprocess.check_output(['nvidia-smi','-i','5,6,7,8,9',
        '--query-gpu=index,memory.used,memory.free','--format=csv,noheader,nounits'],text=True)
    rows = [[int(v.strip()) for v in line.split(',')] for line in raw.splitlines()]
    available = int(next(line.split()[1] for line in Path('/proc/meminfo').read_text().splitlines()
                         if line.startswith('MemAvailable:'))) * 1024
    if len(rows) != 5 or any(used > 256 or free < 15000 for _,used,free in rows):
        raise RuntimeError('selected GPUs are occupied; no worker launched: '+raw.strip())
    if available < 12 * (1 << 30):
        raise RuntimeError('insufficient available host RAM: %d' % available)
    return {'gpus':rows,'mem_available_bytes':available}


def idle_windows(path, requests):
    """Longest observed span with all four target GPUs at exactly 0% busy.

    The sampler reads all devices every 100 ms. This is a sampled lower bound,
    never a replacement for request latency or an unsampled CUDA timeline.
    """
    samples, group = [], []
    for row in csv.reader(path.open()):
        if len(row) != 4: continue
        stamp, device, busy, _ = [v.strip() for v in row]
        group.append((datetime.datetime.strptime(stamp,'%Y/%m/%d %H:%M:%S.%f').timestamp(),
                      int(device),int(busy)))
        if len(group) == 4:
            if {q[1] for q in group} != {5,6,7,8}: raise RuntimeError('incomplete GPU sample')
            samples.append((sum(q[0] for q in group)/4, all(q[2] == 0 for q in group)))
            group = []
    result = {}
    for role, data in requests.items():
        result[role] = {}
        for request in data['requests']:
            selected = [(t,zero) for t,zero in samples
                        if request['start_epoch'] <= t <= request['end_epoch']]
            begin, previous, longest = None, None, 0.0
            for stamp, zero in selected:
                if not zero or (previous is not None and stamp-previous > 0.3): begin = None
                if zero:
                    if begin is None: begin = stamp
                    longest = max(longest,stamp-begin)
                previous = stamp
            result[role][request['name']] = {'max_zero_busy_seconds':longest,
                                            'sample_count':len(selected)}
    return result


def write(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2))


def worker(args):
    from ftllm import llm, util
    rd = args.run_dir
    corpus = json.loads((rd.parent / 'corpus.json').read_text())
    argv = [MODEL, '--tp', args.target_tp, '--gpu_mem_ratio', '0.96',
        '--kv_cache_dtype', 'fp8_e4m3', '--prefix_cache', 'true', '--tokens', str(args.pool_tokens),
        '--speculative_algorithm', 'dflash', '--speculative_draft_model_path', DRAFT,
        '--image_embedding_cache', '2g', '--max_batch', '8', '--low_gpu_mem']
    if args.worker != 'off':
        argv += ['--prefix_cache_dir', str(rd.parent / 'cache'),
            '--prefix_cache_storage_version', '4', '--prefix_cache_disk_gb', '4']
    model_args = util.make_normal_parser('SSD bounded acceptance worker').parse_args(argv)
    model = util.make_normal_llm_model(model_args)
    model.set_verbose(True)
    result = {'role': args.worker, 'requests': [], 'pool_tokens': model.get_kv_cache_token_limit()}
    write(rd / 'ready.json', {'pid': os.getpid(), 'pool_tokens': result['pool_tokens']})
    result_lock = Lock()

    def infer(name, messages, maximum=8, minimum=0, image=None):
        start_monotonic_ns = time.monotonic_ns()
        start = time.time()
        first_token = None
        cap = (ctypes.c_int * 64)()
        handle = model.launch_stream_response(messages, max_length=maximum, min_length=minimum,
            do_sample=False, temperature=1.0, top_k=1, repeat_penalty=1.0,
            enable_thinking=False, images=[image] if image is not None else None)
        tokens, stats = [], None
        while True:
            count = llm.fastllm_lib.fetch_response_tokens_batch_llm_model(model.model, handle, cap, 64)
            if count < 0:
                if count < -1: raise RuntimeError('native response failure %d' % count)
                break
            if count == 0:
                time.sleep(0.001)
                continue
            if first_token is None: first_token = time.time()
            tokens += [int(cap[i]) for i in range(count)]
            stats = model.get_response_statistics(handle) or stats
        end_monotonic_ns = time.monotonic_ns()
        row = {'name': name, 'start_epoch': start, 'end_epoch': time.time(),
               'start_monotonic_ns': start_monotonic_ns,
               'end_monotonic_ns': end_monotonic_ns,
               'seconds': time.time()-start, 'token_ids': tokens, 'statistics': stats,
               'text': model.hf_tokenizer.decode(tokens),
               'first_token_epoch':first_token, 'ttft_seconds':first_token-start if first_token else None}
        with result_lock:
            result['requests'].append(row)
            write(rd / 'result.json', result)
        print('MATRIX-RESULT ' + json.dumps({k:v for k,v in row.items() if k != 'token_ids'},
                                         ensure_ascii=False), flush=True)
        return row

    try:
        maximum = corpus.get('historical_max_tokens', 8) if args.baseline_16k else 8
        if args.worker == 'restart':
            # No artificial wait: the product must warm before serving.
            profiler = None
            if args.baseline_16k:
                profiler = ctypes.CDLL(ctypes.util.find_library('cudart'))
                profiler.cudaProfilerStart.restype = ctypes.c_int
                profiler.cudaProfilerStop.restype = ctypes.c_int
                if profiler.cudaProfilerStart() != 0:
                    raise RuntimeError('CUDA timeline capture did not start')
                result['cuda_timeline'] = {'start_epoch':time.time(),
                    'start_monotonic_ns':time.monotonic_ns()}
            try:
                infer('restart-first', corpus['A'], maximum)
            finally:
                if profiler:
                    result['cuda_timeline']['stop_epoch'] = time.time()
                    result['cuda_timeline']['stop_monotonic_ns'] = time.monotonic_ns()
                    if profiler.cudaProfilerStop() != 0:
                        raise RuntimeError('CUDA timeline capture did not stop')
            infer('restart-hot', corpus['A'], maximum)
        else:
            infer('cold-A', corpus['A'], maximum)
            infer('hot-A', corpus['A'], maximum)
            infer('cold-B', corpus['B'], maximum)
            infer('ram-A', corpus['A'], maximum)
            if args.baseline_16k:
                # Exact historical 16K prompt, bounded pool, no debug long run.
                # This group also exercises the product's default collective.
                result['drain_ok'] = model.wait_persistent_prefix_cache(30)
                if not result['drain_ok']: raise RuntimeError('persistent writer did not drain')
                result['success'] = True
                return 0
            # A genuinely long deterministic output checks generated token IDs.
            quality = [{'role':'user','content': corpus['quality']}]
            infer('quality-cold', quality, 512, 512)
            infer('quality-repeat', quality, 512, 512)
            # Check real logits using the existing native API, not re-encoding
            # the response text into a possibly different token sequence.
            prompt = model._render_qwen35_text_prompt(corpus['A'], True, False)
            ids = model.hf_tokenizer.encode(prompt, add_special_tokens=False)
            stop_len, stop_ids = model.stop_token_ctypes(None)
            vocab = len(model.hf_tokenizer.get_vocab())
            buffer = (ctypes.c_float * (vocab * 4))()
            for tag in ('logits-cold', 'logits-repeat'):
                handle = llm.fastllm_lib.launch_response_llm_model(model.model, len(ids),
                    (ctypes.c_int * len(ids))(*ids), 1, 0, False, 1, 1, 1, 1, True, stop_len, stop_ids)
                token = llm.fastllm_lib.fetch_response_logits_llm_model(model.model, handle, buffer)
                if token < 0: raise RuntimeError('no first-token logits')
                (rd / (tag + '.f32')).write_bytes(ctypes.string_at(buffer, vocab * 4))
                result[tag] = {'token': int(token), 'statistics': model.get_response_statistics(handle)}
                while token != -1:
                    token = llm.fastllm_lib.fetch_response_logits_llm_model(model.model, handle, buffer)
            # Reuse the existing three image-placement scenarios, compressed
            # to one small image and the same bounded text corpus.
            from PIL import Image
            image = Image.open(REPO.parent/'测试/1.png').convert('RGB').resize((112,112))
            for scene, messages in corpus['media'].items():
                infer(scene+'-cold',messages,image=image)
                infer(scene+'-hot',messages,image=image)
            with ThreadPoolExecutor(max_workers=2) as pool:
                futures = [pool.submit(infer,'concurrent-'+str(i),messages,32,32)
                           for i,messages in enumerate(corpus['concurrent'])]
                for future in futures: future.result()
            if args.worker == 'on':
                # Put the short replay's complete draft-aware checkpoint last
                # in restart hints, without adding a new test or a new store.
                infer('restart-seed', corpus['A'])
                # The previous requests overflowed RAM. Exercise the same
                # prefix's on-demand disk import, then reclaim its GPU pages
                # with B and verify SSD-origin RAM promotion on the next A.
                if args.durability_pressure:
                    infer('disk-turnover-B', corpus['B'])
                    infer('disk-revisit-A', corpus['A'])
                    infer('disk-hot-A', corpus['A'])
        result['drain_ok'] = model.wait_persistent_prefix_cache(30)
        if not result['drain_ok']: raise RuntimeError('persistent writer did not drain')
        result['success'] = True
    except Exception as exc:
        result['success'] = False
        result['error'] = repr(exc)
        raise
    finally:
        write(rd / 'result.json', result)
        model.close_persistent_prefix_admission()
        model.release_memory()
    return 0


def main(args):
    rd = args.run_dir.resolve()
    rd.mkdir(parents=True, exist_ok=False)
    write(rd/'preflight.json',resource_check())
    spec = importlib.util.spec_from_file_location('acceptance', REPO/'evidence/tools/ssd_write_acceptance.py')
    base = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(base)
    from transformers import AutoTokenizer
    tokenizer = AutoTokenizer.from_pretrained(MODEL, local_files_only=True)
    raw = (REPO.parent/'测试/prompt.txt').read_bytes()
    try: source = raw.decode('utf-8')
    except UnicodeDecodeError: source = raw.decode('gbk')
    if args.baseline_16k:
        # The 3.940 s baseline used t1-verify-b1b/request-body.json (16009
        # tokens), not the later ledger-l2async corpus (16012 tokens).
        historical = REPO/'build-fastllm/ssd-throughput-v4/historical16k-b1b-20261005'
        a = json.loads((historical/'body-turn1.json').read_text())
        b = json.loads((historical/'body-turn2.json').read_text())
        for messages in (a['messages'],b['messages']):
            ids = tokenizer.apply_chat_template(messages,tokenize=True,
                add_generation_prompt=True,enable_thinking=False)
            count = len(ids['input_ids']) if hasattr(ids,'keys') else len(ids)
            if count+64 > args.pool_tokens*4//5: raise RuntimeError('16K group exceeds bounded pool')
    else:
        a,_ = base.request_body(tokenizer,source,1006,5120,variant=0)
        b,_ = base.request_body(tokenizer,source,1006,5120,variant=1)
    quality = a['messages'][0]['content'] + '\n请连续输出至少600行编号说明。不要省略，不要提前结束。'
    quality_ids = tokenizer.apply_chat_template([{'role':'user','content':quality}],
        tokenize=True,add_generation_prompt=True,enable_thinking=False)
    quality_count = len(quality_ids['input_ids']) if hasattr(quality_ids,'keys') else len(quality_ids)
    if quality_count + 512 > args.pool_tokens * 4 // 5:
        raise RuntimeError('quality request exceeds compressed budget')
    content = a['messages'][0]['content']
    thirds = [content[:len(content)//3],content[len(content)//3:2*len(content)//3],
              content[2*len(content)//3:]]
    media = {}
    for index, label in enumerate(('image-first','image-middle','image-last')):
        messages = []
        for turn, part in enumerate(thirds):
            body = [{'type':'text','text':part}]
            if turn == index: body.insert(0,{'type':'image'})
            messages.append({'role':'user','content':body})
            if turn < 2: messages.append({'role':'assistant','content':'继续。'})
        media[label] = messages
    concurrent = [[{'role':'user','content':str(i)+content[:1800]+'\n请用编号逐条说明。'}]
                  for i in range(2)]
    corpus = {'A': a['messages'], 'B': b['messages'], 'quality': quality,
              'media':media,'concurrent':concurrent}
    if args.baseline_16k:
        corpus['historical_max_tokens'] = a['max_tokens']
    write(rd/'corpus.json', corpus)
    lib = REPO/'build-rewrite/tools/ftllm/libfastllm_tools.so'
    write(rd/'manifest.json', {'library_sha256': base.sha256_file(lib),
        'head': base._git_output(REPO,'rev-parse','HEAD'), 'tier':'final16k' if args.baseline_16k else 'T1',
        'tokens':args.pool_tokens, 'target_tp':args.target_tp,
        'batch_prefill':args.batch_prefill, 'T0_applicable':False,
        'reason':'real KV transport, restart and outputs require CUDA',
        'roles':['off','on','restart'], 'prefix_cache':True,
        'ssd_read_on_request':False,'collective_control':'product default',
        'gpu_sample_ms':100,
        'historical_body_sha256':base.sha256_file(historical/'body-turn1.json') if args.baseline_16k else None})
    verdict = {'all_pass': False, 'roles': {}, 'failures': []}
    sampler = None
    try:
        with (rd/'gpu-samples.log.txt').open('x') as log:
            sampler = subprocess.Popen(['nvidia-smi','-i','5,6,7,8',
                '--query-gpu=timestamp,index,utilization.gpu,memory.used',
                '--format=csv,noheader,nounits','-lms','100'],stdout=log,stderr=subprocess.STDOUT)
        for role in ('off','on','restart'):
            resource_check()
            phase = rd/role
            phase.mkdir()
            env = os.environ.copy()
            # Explicitly omit the host switch for the SSD-off control.
            for key in tuple(env):
                if key.startswith('FASTLLM_PREFIX_CACHE_') or key.startswith('SSD_'):
                    env.pop(key,None)
            env.update({'CUDA_VISIBLE_DEVICES':'5,6,7,8,9','CUDA_DEVICE_ORDER':'PCI_BUS_ID',
                'PYTHONPATH':str(REPO/'build-rewrite/tools'),
                'PYTHONUNBUFFERED':'1','PYTHONDONTWRITEBYTECODE':'1',
                'FASTLLM_ACTIVATE_NUMA':'ON','FASTLLM_NUMA_THREADS':'27',
                'FASTLLM_DFLASH_DRAFT_DEVICE':'4','FASTLLM_CUDA_DFLASH_TP_BACKBONE':'force',
                'FASTLLM_MULTIMODAL_PREFIX_CACHE':'1','FASTLLM_CUDA_SERVING_WARMUP':'1',
                'FASTLLM_PREFIX_CACHE_SPILL_STATS':'1',
                'HF_HUB_OFFLINE':'1','TRANSFORMERS_OFFLINE':'1'})
            if args.batch_prefill:
                env['FASTLLM_QWEN35_BATCH_PREFILL'] = '1'
            # Exercise the product default; no test-side NCCL override.
            env.pop('FASTLLM_CUDA_CUSTOM_ALLREDUCE',None)
            if args.durability_pressure and role != 'off':
                # One recurrent snapshot fits, several do not. Temporary
                # pressure must defer existing writers without request waits.
                env['FASTLLM_PREFIX_CACHE_HOST_LIMIT_MB'] = '128'
                env['FASTLLM_PREFIX_CACHE_GPU_PIN_LIMIT_MB'] = '2'
            for key, directory in [('TMPDIR','tmp'),('CUDA_CACHE_PATH','cuda-cache'),
                ('XDG_CACHE_HOME','xdg-cache'),('TRITON_CACHE_DIR','triton-cache')]:
                (phase/directory).mkdir()
                env[key] = str(phase/directory)
            with (phase/'worker.log.txt').open('x') as log:
                command = [PY,'-B',str(Path(__file__).resolve()),'--worker',role,
                    '--run-dir',str(phase),'--pool-tokens',str(args.pool_tokens),
                    '--target-tp',args.target_tp]
                if args.batch_prefill: command.append('--batch-prefill')
                if args.baseline_16k: command.append('--baseline-16k')
                if args.durability_pressure: command.append('--durability-pressure')
                if args.baseline_16k and role == 'restart':
                    # Capture only the first real post-restart request in this
                    # same final run. CPU perf sampling is unnecessary.
                    command = ['/usr/local/cuda-13.4/bin/nsys', 'profile',
                        '--trace=cuda', '--sample=none', '--cpuctxsw=none',
                        '--capture-range=cudaProfilerApi', '--capture-range-end=stop',
                        '--force-overwrite=false', '--output='+str(phase/'cuda-timeline')] + command
                proc = subprocess.Popen(command,env=env,cwd=REPO,stdout=log,stderr=subprocess.STDOUT)
            print('phase=%s pid=%d' % (role,proc.pid),flush=True)
            try:
                proc.wait(timeout=360)
            except subprocess.TimeoutExpired:
                proc.send_signal(signal.SIGTERM)
                proc.wait(timeout=30)
                raise RuntimeError('phase timeout '+role)
            if proc.returncode != 0:
                raise RuntimeError('phase %s exited %s' % (role,proc.returncode))
            verdict['roles'][role] = json.loads((phase/'result.json').read_text())
            if role == 'on' and not args.baseline_16k:
                # These are the same lossless gates used below. Stop before
                # restart once this candidate cannot pass; never spend another
                # model load trying to rescue a failed lossless result.
                earlier = {q['name']:q for q in verdict['roles']['off']['requests']}
                current = {q['name']:q for q in verdict['roles']['on']['requests']}
                import numpy as np
                x = np.fromfile(rd/'off/logits-cold.f32',dtype=np.float32)
                y = np.fromfile(rd/'on/logits-cold.f32',dtype=np.float32)
                delta = float(np.max(np.abs(x-y)))
                early_gates = {
                    '512_output_ids_equal': earlier['quality-cold']['token_ids'] == current['quality-cold']['token_ids'] and len(current['quality-cold']['token_ids']) == 512,
                    '512_repeat_ids_equal': current['quality-cold']['token_ids'] == current['quality-repeat']['token_ids'],
                    'off_on_logits': bool(np.argmax(x) == np.argmax(y) and delta <= 0.02)}
                verdict['off_on_logits_max_abs'] = delta
                if not all(early_gates.values()):
                    verdict['failed_observed_gates'] = {k:v for k,v in early_gates.items() if not v}
                    raise RuntimeError('lossless gates failed before restart: '+repr(verdict['failed_observed_gates']))
        off,on,restart = (verdict['roles'][k] for k in ('off','on','restart'))
        rows = lambda role: {r['name']:r for r in role['requests']}
        o,n,r = rows(off),rows(on),rows(restart)
        gates = {
            'all_workers_succeeded':all(x.get('success') and x.get('drain_ok') for x in (off,on,restart)),
            'cold_token_ids_equal':o['cold-A']['token_ids'] == n['cold-A']['token_ids'],
            'primary_hot_reused':n['hot-A']['statistics']['cached_input_tokens'] > 0,
            'ram_reused':n['ram-A']['statistics']['cached_input_tokens'] > 0,
            'restart_reused':r['restart-first']['statistics']['cached_input_tokens'] > 0,
            'restart_ids_equal':r['restart-first']['token_ids'] == o['cold-A']['token_ids'],
            'pool_compressed':all(x['pool_tokens'] == args.pool_tokens for x in (off,on,restart))}
        if not args.baseline_16k:
            gates['512_output_ids_equal'] = o['quality-cold']['token_ids'] == n['quality-cold']['token_ids'] and len(n['quality-cold']['token_ids']) == 512
            gates['512_repeat_ids_equal'] = n['quality-cold']['token_ids'] == n['quality-repeat']['token_ids']
        logs = {role:(rd/role/'worker.log.txt').read_text(errors='replace') for role in ('off','on','restart')}
        failure_markers = ('write_skipped:','capture skipped:','drain timeout:','drain failed:',
            'write_failed_retained:',
            'prefetch hint skipped:','preserved-not-published:','previous commit failed:',
            'pending commit failed','checkpoint withheld','PRESERVE-FAILED','PRESERVE-FLUSH-FAILED',
            'RESCUE-FLUSH-FAILED','spill failed:')
        gates['zero_write_failures'] = all(not any(mark in log for mark in failure_markers)
                                         for log in logs.values())
        gates['default_background_policy'] = all(
            'read=background' in logs[role] for role in ('on', 'restart'))
        gates['background_prefetch_used'] = 'prefetch: result=ready' in logs['restart']
        verdict['spill_counters'] = {key:max([int(v) for v in re.findall(r'\b'+key+r'=(\d+)',logs['on'])] or [0])
            for key in ('on_record_page','spill_success_pages','lru_evicted_pages','spill_pool_bytes','restore_hit_pages')}
        # The 8192 compressed group proves GPU->RAM spill transport. The
        # historical 16K performance group measures the SSD/GPU idle window
        # and must not require a spill event that the configuration may not
        # need to trigger.
        if not args.baseline_16k:
            gates['ram_spill_transport'] = 'spill restore:' in logs['on'] and all(
                verdict['spill_counters'][key] > 0 for key in ('on_record_page','spill_success_pages','restore_hit_pages'))
        if not args.baseline_16k:
            for scene in media:
                gates[scene+'_ids_equal'] = o[scene+'-cold']['token_ids'] == n[scene+'-cold']['token_ids'] == n[scene+'-hot']['token_ids']
                gates[scene+'_hot_reused'] = n[scene+'-hot']['statistics']['cached_input_tokens'] > 0
            gates['concurrent_ids_equal'] = all(o['concurrent-'+str(i)]['token_ids'] == n['concurrent-'+str(i)]['token_ids']
                                            and len(n['concurrent-'+str(i)]['token_ids']) == 32 for i in range(2))
            if args.durability_pressure:
                gates['ram_overflow_observed'] = verdict['spill_counters']['lru_evicted_pages'] > 0
                gates['same_process_disk_read'] = bool(re.search(
                    r'prefetch: result=ready tokens=4736 startup=0', logs['on']))
                gates['ssd_origin_ram_promoted'] = any(int(value) > 0 for value in
                    re.findall(r'ssd_copies=(\d+)', logs['on']))
                gates['disk_revisit_ids_equal'] = all(n[name]['token_ids'] == o['cold-A']['token_ids']
                    for name in ('disk-revisit-A', 'disk-hot-A'))
                gates['disk_revisit_reused'] = n['disk-revisit-A']['statistics']['cached_input_tokens'] >= 4736
                gates['disk_hot_reused'] = n['disk-hot-A']['statistics']['cached_input_tokens'] >= 4736
        verdict['gpu_idle'] = idle_windows(rd/'gpu-samples.log.txt',verdict['roles'])
        idle = verdict['gpu_idle']
        gates['cold_idle_not_added'] = idle['on']['cold-A']['sample_count'] > 0 and idle['on']['cold-A']['max_zero_busy_seconds'] <= max(0.25,idle['off']['cold-A']['max_zero_busy_seconds']+0.15)
        gates['cold_latency_not_regressed'] = n['cold-A']['seconds'] <= o['cold-A']['seconds']*1.1+0.2
        gates['hot_latency_not_regressed'] = n['hot-A']['seconds'] <= o['hot-A']['seconds']*1.1+0.1
        gates['hot_idle_not_added'] = idle['on']['hot-A']['max_zero_busy_seconds'] <= max(0.25,idle['off']['hot-A']['max_zero_busy_seconds']+0.15)
        gates['restart_idle_bounded'] = idle['restart']['restart-first']['max_zero_busy_seconds'] <= 0.25
        import numpy as np
        for label, left, right in ([] if args.baseline_16k else
                [('on_repeat_logits',rd/'on/logits-cold.f32',rd/'on/logits-repeat.f32'),
                 ('off_on_logits',rd/'off/logits-cold.f32',rd/'on/logits-cold.f32')]):
            x,y = np.fromfile(left,dtype=np.float32),np.fromfile(right,dtype=np.float32)
            delta = float(np.max(np.abs(x-y)))
            gates[label] = bool(np.argmax(x) == np.argmax(y) and delta <= 0.02)
            verdict[label+'_max_abs'] = delta
        verdict['gates'] = gates
        verdict['response_seconds'] = {role:{q['name']:q['seconds'] for q in data['requests']}
            for role,data in verdict['roles'].items()}
        verdict['all_pass'] = all(gates.values())
    except Exception as exc:
        verdict['failures'].append(repr(exc))
        print('matrix failure: '+repr(exc),flush=True)
    finally:
        if sampler:
            sampler.terminate()
            sampler.wait(timeout=10)
        write(rd/'verdict.json',verdict)
        print('all_pass=%s gates=%s failures=%s' %
            (verdict['all_pass'],verdict.get('gates'),verdict['failures']),flush=True)
    return 0 if verdict['all_pass'] else 1


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--run-dir',type=Path,required=True)
    parser.add_argument('--worker',choices=['off','on','restart'])
    parser.add_argument('--pool-tokens',type=int,default=8192)
    parser.add_argument('--baseline-16k',action='store_true')
    parser.add_argument('--durability-pressure',action='store_true')
    parser.add_argument('--target-tp',default='0,1,2,3')
    parser.add_argument('--batch-prefill',action='store_true')
    parsed = parser.parse_args()
    raise SystemExit(worker(parsed) if parsed.worker else main(parsed))
