#!/usr/bin/env python3
"""One bounded matrix: primary cache on, SSD off/on/restart; real token IDs.

Runs one model at a time to avoid exhausting host RAM. Every phase has fresh
logs/scratch; only the SSD store is reused by the intentional restart.
"""
import argparse
import ctypes
import importlib.util
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

REPO = Path(__file__).resolve().parents[2]
PY = '/home/sy/miniconda3/envs/fastllm5/bin/python'
MODEL = '/mnt/nvme/Qwen/Qwen3.8-27B-FP8'
DRAFT = '/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2'


def write(path, data):
    path.write_text(json.dumps(data, ensure_ascii=False, indent=2))


def worker(args):
    from ftllm import llm, util
    rd = args.run_dir
    corpus = json.loads((rd.parent / 'corpus.json').read_text())
    argv = [MODEL, '--tp', '0,1,2,3', '--gpu_mem_ratio', '0.96',
        '--kv_cache_dtype', 'fp8_e4m3', '--prefix_cache', 'true', '--tokens', '8192',
        '--speculative_algorithm', 'dflash', '--speculative_draft_model_path', DRAFT,
        '--image_embedding_cache', '2g', '--max_batch', '8', '--low_gpu_mem']
    if args.worker != 'off':
        argv += ['--prefix_cache_dir', str(rd.parent / 'cache'),
            '--prefix_cache_storage_version', '4', '--prefix_cache_disk_gb', '4',
            '--prefix_cache_restore_policy', 'never']
    model_args = util.make_normal_parser('SSD bounded acceptance worker').parse_args(argv)
    model = util.make_normal_llm_model(model_args)
    model.set_verbose(True)
    result = {'role': args.worker, 'requests': [], 'pool_tokens': model.get_kv_cache_token_limit()}
    write(rd / 'ready.json', {'pid': os.getpid(), 'pool_tokens': result['pool_tokens']})
    cap = (ctypes.c_int * 64)()

    def infer(name, messages, maximum=8, minimum=0, image=None):
        start = time.time()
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
            tokens += [int(cap[i]) for i in range(count)]
            stats = model.get_response_statistics(handle) or stats
        row = {'name': name, 'start_epoch': start, 'end_epoch': time.time(),
               'seconds': time.time()-start, 'token_ids': tokens, 'statistics': stats,
               'text': model.hf_tokenizer.decode(tokens)}
        result['requests'].append(row)
        print('MATRIX-RESULT ' + json.dumps({k:v for k,v in row.items() if k != 'token_ids'},
                                         ensure_ascii=False), flush=True)
        write(rd / 'result.json', result)
        return row

    try:
        if args.worker == 'restart':
            gate = os.environ.get('SSD_RESTART_PREFETCH_GATE')
            if gate:
                deadline = time.monotonic() + 240
                while not Path(gate).exists():
                    if time.monotonic() > deadline:
                        raise RuntimeError('startup prefetch gate timeout')
                    time.sleep(0.2)
            # The wait above is outside request handling: it verifies the
            # restart warmup contract without making a user request wait.
            infer('restart-first', corpus['A'])
            infer('restart-hot', corpus['A'])
        else:
            infer('cold-A', corpus['A'])
            infer('hot-A', corpus['A'])
            infer('cold-B', corpus['B'])
            infer('ram-A', corpus['A'])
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
            if args.worker == 'on':
                # Put the short replay's complete draft-aware checkpoint last
                # in restart hints, without adding a new test or a new store.
                infer('restart-seed', corpus['A'])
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
    spec = importlib.util.spec_from_file_location('acceptance', REPO/'evidence/tools/ssd_write_acceptance.py')
    base = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(base)
    from transformers import AutoTokenizer
    tokenizer = AutoTokenizer.from_pretrained(MODEL, local_files_only=True)
    raw = (REPO.parent/'测试/prompt.txt').read_bytes()
    try: source = raw.decode('utf-8')
    except UnicodeDecodeError: source = raw.decode('gbk')
    a,_ = base.request_body(tokenizer,source,1006,5120,variant=0)
    b,_ = base.request_body(tokenizer,source,1006,5120,variant=1)
    quality = a['messages'][0]['content'] + '\n请连续输出至少600行编号说明。不要省略，不要提前结束。'
    quality_ids = tokenizer.apply_chat_template([{'role':'user','content':quality}],
        tokenize=True,add_generation_prompt=True,enable_thinking=False)
    quality_count = len(quality_ids['input_ids']) if hasattr(quality_ids,'keys') else len(quality_ids)
    if quality_count + 512 > 8192 * 4 // 5:
        raise RuntimeError('quality request exceeds compressed budget')
    write(rd/'corpus.json', {'A': a['messages'], 'B': b['messages'], 'quality': quality})
    lib = REPO/'build-rewrite/tools/ftllm/libfastllm_tools.so'
    write(rd/'manifest.json', {'library_sha256': base.sha256_file(lib),
        'head': base._git_output(REPO,'rev-parse','HEAD'), 'tier':'T1',
        'tokens':8192, 'T0_applicable':False,
        'reason':'real KV transport, restart and outputs require CUDA',
        'roles':['off','on','restart'], 'prefix_cache':True,
        'ssd_read_on_request':False})
    verdict = {'all_pass': False, 'roles': {}, 'failures': []}
    sampler = None
    try:
        with (rd/'gpu-samples.log.txt').open('x') as log:
            sampler = subprocess.Popen(['nvidia-smi','-i','5,6,7,8',
                '--query-gpu=timestamp,index,utilization.gpu,memory.used',
                '--format=csv,noheader,nounits','-lms','100'],stdout=log,stderr=subprocess.STDOUT)
        for role in ('off','on','restart'):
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
                # Keep all three roles on the same collective implementation;
                # startup auto-tests can otherwise choose different paths and
                # make a false output-difference gate.
                'FASTLLM_CUDA_CUSTOM_ALLREDUCE':'off',
                'FASTLLM_PREFIX_CACHE_SPILL_STATS':'1',
                'HF_HUB_OFFLINE':'1','TRANSFORMERS_OFFLINE':'1'})
            for key, directory in [('TMPDIR','tmp'),('CUDA_CACHE_PATH','cuda-cache'),
                ('XDG_CACHE_HOME','xdg-cache'),('TRITON_CACHE_DIR','triton-cache')]:
                (phase/directory).mkdir()
                env[key] = str(phase/directory)
            with (phase/'worker.log.txt').open('x') as log:
                proc = subprocess.Popen([PY,'-B',str(Path(__file__).resolve()),'--worker',role,
                    '--run-dir',str(phase)],env=env,cwd=REPO,stdout=log,stderr=subprocess.STDOUT)
            print('phase=%s pid=%d' % (role,proc.pid),flush=True)
            if role == 'restart':
                gate = phase / 'prefetch-ready'
                env['SSD_RESTART_PREFETCH_GATE'] = str(gate)
                deadline = time.monotonic() + 300
                while True:
                    text = (phase/'worker.log.txt').read_text(errors='replace')
                    if 'startup prefetch dispatched: warmed=2' in text:
                        gate.touch()
                        break
                    if time.monotonic() > deadline:
                        proc.send_signal(signal.SIGTERM)
                        proc.wait(timeout=30)
                        raise RuntimeError('startup prefetch did not warm two hints')
                    time.sleep(0.5)
            try:
                proc.wait(timeout=360)
            except subprocess.TimeoutExpired:
                proc.send_signal(signal.SIGTERM)
                proc.wait(timeout=30)
                raise RuntimeError('phase timeout '+role)
            if proc.returncode != 0:
                raise RuntimeError('phase %s exited %s' % (role,proc.returncode))
            verdict['roles'][role] = json.loads((phase/'result.json').read_text())
        off,on,restart = (verdict['roles'][k] for k in ('off','on','restart'))
        rows = lambda role: {r['name']:r for r in role['requests']}
        o,n,r = rows(off),rows(on),rows(restart)
        gates = {
            'all_workers_succeeded':all(x.get('success') and x.get('drain_ok') for x in (off,on,restart)),
            'cold_token_ids_equal':o['cold-A']['token_ids'] == n['cold-A']['token_ids'],
            '512_output_ids_equal':o['quality-cold']['token_ids'] == n['quality-cold']['token_ids']
                and len(n['quality-cold']['token_ids']) == 512,
            '512_repeat_ids_equal':n['quality-cold']['token_ids'] == n['quality-repeat']['token_ids'],
            'primary_hot_reused':n['hot-A']['statistics']['cached_input_tokens'] > 0,
            'ram_reused':n['ram-A']['statistics']['cached_input_tokens'] > 0,
            'restart_reused':r['restart-first']['statistics']['cached_input_tokens'] > 0,
            'restart_ids_equal':r['restart-first']['token_ids'] == o['cold-A']['token_ids'],
            'pool_compressed':all(x['pool_tokens'] == 8192 for x in (off,on,restart))}
        logs = {role:(rd/role/'worker.log.txt').read_text(errors='replace') for role in ('off','on','restart')}
        gates['zero_write_failures'] = all('write_skipped:' not in log and 'drain timeout:' not in log
            and 'prefetch hint skipped:' not in log for log in logs.values())
        gates['background_prefetch_used'] = 'prefetch: result=ready' in logs['restart']
        import numpy as np
        for label, left, right in [('on_repeat_logits',rd/'on/logits-cold.f32',rd/'on/logits-repeat.f32'),
                                  ('off_on_logits',rd/'off/logits-cold.f32',rd/'on/logits-cold.f32')]:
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
    parsed = parser.parse_args()
    raise SystemExit(worker(parsed) if parsed.worker else main(parsed))
