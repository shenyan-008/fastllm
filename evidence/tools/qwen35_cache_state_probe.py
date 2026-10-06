#!/usr/bin/env python3
"""Bounded T1: locate the first state transition that changes native logits.

Uses one model/process, the existing real corpus and native logits API. It
does not wait for persistence/preheat, alter cache policy, or weaken gates.
"""
import argparse
import ctypes
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import time

REPO = Path(__file__).resolve().parents[2]
PY = '/home/sy/miniconda3/envs/fastllm5/bin/python'


def worker(rd, direct_first=False, output_tokens=32, cold_control=False,
           greedy_control=False, disable_speculative=False):
    from ftllm import llm, util
    import numpy as np
    corpus = json.loads((REPO/'evidence/machine-accept-20261001/SSD-UNIFY-FIX-RAW-20261006-r2/corpus.json').read_text())
    model_argv = [
        '/mnt/nvme/Qwen/Qwen3.8-27B-FP8', '--tp','0,1,2,3','--gpu_mem_ratio','0.96',
        '--kv_cache_dtype','fp8_e4m3','--prefix_cache','true','--tokens','8192',
        '--max_batch','8','--low_gpu_mem',
        '--prefix_cache_dir',str(rd/'cache'),'--prefix_cache_storage_version','4',
        '--prefix_cache_disk_gb','4']
    if disable_speculative:
        model_argv += ['--speculative_algorithm', 'off']
    else:
        model_argv += ['--speculative_algorithm','dflash','--speculative_draft_model_path',
                       '/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2']
    args = util.make_normal_parser('cache state locator').parse_args(model_argv)
    model = util.make_normal_llm_model(args)
    model.set_verbose(True)
    result = {'requests':[],'logits':{},'pool_tokens':model.get_kv_cache_token_limit(),
              'speculative_algorithm':args.speculative_algorithm,'mtp':args.mtp}

    def save(): (rd/'result.json').write_text(json.dumps(result,ensure_ascii=False,indent=2))

    def infer(name,messages,maximum=8,minimum=0):
        cap=(ctypes.c_int*64)(); tokens=[]; stats=None; start=time.time()
        handle=model.launch_stream_response(messages,max_length=maximum,min_length=minimum,
            do_sample=False,temperature=1.,top_k=1,repeat_penalty=1.,enable_thinking=False)
        while True:
            count=llm.fastllm_lib.fetch_response_tokens_batch_llm_model(model.model,handle,cap,64)
            if count < -1: raise RuntimeError('native response failure')
            if count == -1: break
            if count == 0: time.sleep(.001); continue
            tokens += [int(cap[i]) for i in range(count)]
            stats=model.get_response_statistics(handle) or stats
        row={'name':name,'seconds':time.time()-start,'token_ids':tokens,'statistics':stats}
        result['requests'].append(row);print('STATE-REQUEST '+json.dumps(row),flush=True);save()
        return tokens

    def logits(name,messages):
        prompt=model._render_qwen35_text_prompt(messages,True,False)
        ids=model.hf_tokenizer.encode(prompt,add_special_tokens=False)
        stop_len,stop_ids=model.stop_token_ctypes(None)
        vocab=len(model.hf_tokenizer.get_vocab()); buffer=(ctypes.c_float*(vocab*4))()
        handle=llm.fastllm_lib.launch_response_llm_model(model.model,len(ids),
            (ctypes.c_int*len(ids))(*ids),1,0,False,1.,1,1.,1.,True,stop_len,stop_ids)
        token=llm.fastllm_lib.fetch_response_logits_llm_model(model.model,handle,buffer)
        if token < 0: raise RuntimeError('no native logits')
        vector=np.frombuffer(ctypes.string_at(buffer,vocab*4),dtype=np.float32).copy()
        result['logits'][name]={'token':int(token),'statistics':model.get_response_statistics(handle)}
        (rd/(name+'.f32')).write_bytes(vector.tobytes())
        while token != -1: token=llm.fastllm_lib.fetch_response_logits_llm_model(model.model,handle,buffer)
        print('STATE-LOGITS '+name+' '+json.dumps(result['logits'][name]),flush=True);save()
        return vector

    try:
        quality=[{'role':'user','content':corpus['quality']}]
        if cold_control:
            # Existing runtime switch: enforce cached=0 in the recorded rows.
            # No storage read/write wait is inserted between requests.
            os.environ['FASTLLM_PREFIX_CACHE']='0'
            cold_a=logits('quality-cold-control-before',quality)
            first_cold=infer('quality-cold-control',quality,output_tokens,output_tokens)
            second_cold=infer('quality-cold-control-repeat',quality,output_tokens,output_tokens)
            cold_b=logits('quality-cold-control-after',quality)
            result['cold_control']={'repeat_equal':first_cold==second_cold,
                'logits_max_abs':float(np.max(np.abs(cold_a-cold_b))),
                'all_cached_zero':all(q['statistics']['cached_input_tokens']==0
                    for q in result['requests']) and all(q['statistics']['cached_input_tokens']==0
                    for q in result['logits'].values())}
            print('STATE-COLD-CONTROL '+json.dumps(result['cold_control']),flush=True);save()
            os.environ['FASTLLM_PREFIX_CACHE']='true'
        infer('seed-A',corpus['A'])
        if direct_first:
            # Reproduce the failed matrix's order with no intervening logits
            # or persistence waits. Then intervene with the native logits API
            # inside the same process and keep all generation options equal.
            infer('hot-A',corpus['A'])
            infer('evict-with-B',corpus['B'])
            infer('restore-A',corpus['A'])
            first=infer('quality-direct',quality,output_tokens,output_tokens)
            second=infer('quality-direct-repeat',quality,output_tokens,output_tokens)
            if disable_speculative:
                result['comparisons'] = {'direct_repeat_equal':first == second}
                result['drain_ok'] = model.wait_persistent_prefix_cache(30)
                result['completed'] = True
                print('STATE-COMPARISONS '+json.dumps(result['comparisons']),flush=True)
                return
            if greedy_control:
                os.environ['FASTLLM_TP_NATIVE_GREEDY']='0'
                reference=infer('quality-fp32',quality,output_tokens,output_tokens)
                reference_repeat=infer('quality-fp32-repeat',quality,output_tokens,output_tokens)
                os.environ['FASTLLM_TP_NATIVE_GREEDY']='1'
                restored_native=infer('quality-native-restored',quality,output_tokens,output_tokens)
                restored_native_repeat=infer('quality-native-restored-repeat',quality,output_tokens,output_tokens)
                result['greedy_control']={'fp32_repeat_equal':reference==reference_repeat,
                    'native_restored_repeat_equal':restored_native==restored_native_repeat,
                    'fp32_native_equal':reference==restored_native,
                    'original_fp32_equal':first==reference}
                print('STATE-GREEDY-CONTROL '+json.dumps(result['greedy_control']),flush=True);save()
            a=logits('A-intervention',corpus['A'])
            q=logits('quality-intervention',quality)
            third=infer('quality-after-native',quality,output_tokens,output_tokens)
            fourth=infer('quality-after-native-repeat',quality,output_tokens,output_tokens)
            q_after=logits('quality-final',quality)
            result['comparisons']={'direct_repeat_equal':first==second,
                'after_native_repeat_equal':third==fourth,'direct_native_equal':first==third,
                'quality_logits_repeat_max_abs':float(np.max(np.abs(q-q_after)))}
            result['drain_ok']=model.wait_persistent_prefix_cache(30)
            result['completed']=True
            print('STATE-COMPARISONS '+json.dumps(result['comparisons']),flush=True)
            return
        before=logits('A-before',corpus['A'])
        hot=logits('A-hot',corpus['A'])
        quality_before=logits('quality-before',quality)
        initial_output=infer('quality-before-output',quality,32,32)
        infer('evict-with-B',corpus['B'])
        infer('restore-A',corpus['A'])
        after=logits('A-after-RAM',corpus['A'])
        repeat=logits('A-after-repeat',corpus['A'])
        quality_after=logits('quality-after',quality)
        restored_output=infer('quality-after-output',quality,32,32)
        again_output=infer('quality-repeat-output',quality,32,32)
        def compare(x,y): return {'max_abs':float(np.max(np.abs(x-y))),
                                 'argmax_equal':bool(np.argmax(x)==np.argmax(y))}
        result['comparisons']={'A_hot':compare(before,hot),'A_RAM':compare(before,after),
            'A_RAM_repeat':compare(after,repeat),'quality_RAM':compare(quality_before,quality_after),
            'quality_output_equal':initial_output==restored_output==again_output}
        result['drain_ok']=model.wait_persistent_prefix_cache(30)
        result['completed']=True
        print('STATE-COMPARISONS '+json.dumps(result['comparisons']),flush=True)
    finally:
        save();model.close_persistent_prefix_admission();model.release_memory()


def main(rd, direct_first=False, output_tokens=32, linear_replay_off=False,
         cold_control=False, greedy_control=False, disable_speculative=False):
    spec=importlib.util.spec_from_file_location('matrix',REPO/'evidence/tools/qwen35_ssd_final_matrix.py')
    matrix=importlib.util.module_from_spec(spec);spec.loader.exec_module(matrix)
    resources=matrix.resource_check();rd.mkdir(parents=True,exist_ok=False)
    (rd/'preflight.json').write_text(json.dumps(resources))
    env=os.environ.copy()
    for key in tuple(env):
        if key.startswith('FASTLLM_PREFIX_CACHE_'):env.pop(key,None)
    env.update({'CUDA_VISIBLE_DEVICES':'5,6,7,8,9','CUDA_DEVICE_ORDER':'PCI_BUS_ID',
        'PYTHONPATH':str(REPO/'build-fastllm/tools'),'PYTHONUNBUFFERED':'1','PYTHONDONTWRITEBYTECODE':'1',
        'FASTLLM_ACTIVATE_NUMA':'ON','FASTLLM_NUMA_THREADS':'27','FASTLLM_DFLASH_DRAFT_DEVICE':'4',
        'FASTLLM_CUDA_DFLASH_TP_BACKBONE':'force','FASTLLM_MULTIMODAL_PREFIX_CACHE':'1',
        'FASTLLM_CUDA_SERVING_WARMUP':'1','FASTLLM_CUDA_CUSTOM_ALLREDUCE':'off',
        'FASTLLM_PREFIX_CACHE_SPILL_STATS':'1','HF_HUB_OFFLINE':'1','TRANSFORMERS_OFFLINE':'1'})
    if linear_replay_off:env['FASTLLM_DFLASH_BATCH_PREFIX_SNAPSHOTS']='0'
    manifest={'head':subprocess.check_output(['git','rev-parse','HEAD'],cwd=REPO,text=True).strip(),
        'direct_first':direct_first,'output_tokens':output_tokens,
        'linear_replay_off':linear_replay_off,'cold_control':cold_control,'greedy_control':greedy_control,
        'disable_speculative':disable_speculative,
        'tier':'T1','pool_tokens':8192,
        'library_sha256':hashlib.sha256((REPO/'build-fastllm/tools/ftllm/libfastllm_tools.so').read_bytes()).hexdigest(),
        'probe_sha256':hashlib.sha256(Path(__file__).read_bytes()).hexdigest()}
    (rd/'manifest.json').write_text(json.dumps(manifest,indent=2))
    for key,name in [('TMPDIR','tmp'),('CUDA_CACHE_PATH','cuda-cache'),('XDG_CACHE_HOME','xdg-cache'),('TRITON_CACHE_DIR','triton-cache')]:
        (rd/name).mkdir();env[key]=str(rd/name)
    with (rd/'worker.log.txt').open('x') as log:
        command=[PY,'-B',str(Path(__file__).resolve()),'--worker','--run-dir',str(rd),
                 '--output-tokens',str(output_tokens)]
        if direct_first:command.append('--direct-first')
        if cold_control:command.append('--cold-control')
        if greedy_control:command.append('--greedy-control')
        if disable_speculative:command.append('--disable-speculative')
        proc=subprocess.Popen(command,
            env=env,cwd=REPO,stdout=log,stderr=subprocess.STDOUT)
    print('state probe pid=%d'%proc.pid,flush=True)
    try: return proc.wait(timeout=240)
    except subprocess.TimeoutExpired:
        proc.terminate();proc.wait(timeout=30);raise


if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--run-dir',type=Path,required=True)
    parser.add_argument('--worker',action='store_true')
    parser.add_argument('--direct-first',action='store_true')
    parser.add_argument('--output-tokens',type=int,choices=(32,512),default=32)
    parser.add_argument('--linear-replay-off',action='store_true')
    parser.add_argument('--cold-control',action='store_true')
    parser.add_argument('--greedy-control',action='store_true')
    parser.add_argument('--disable-speculative',action='store_true')
    args=parser.parse_args()
    if args.disable_speculative and (not args.direct_first or args.cold_control or args.greedy_control):
        parser.error('--disable-speculative requires --direct-first without additional controls')
    rd=args.run_dir.resolve()
    if args.worker:
        worker(rd,args.direct_first,args.output_tokens,args.cold_control,
               args.greedy_control,args.disable_speculative)
    else:
        sys.exit(main(rd,args.direct_first,args.output_tokens,args.linear_replay_off,
                      args.cold_control,args.greedy_control,args.disable_speculative))
