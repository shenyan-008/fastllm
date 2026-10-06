#!/usr/bin/env python3
"""Deploy the current-branch 27B model with the user's fixed configuration."""
import argparse
import os
import shlex
import sys
import run as gate


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--physical-gpus', choices=['0,1,2,3,4', '5,6,7,8,9'])
    args = parser.parse_args()
    groups = ([list(map(int, args.physical_gpus.split(',')))] if args.physical_gpus
              else [list(range(5)), list(range(5, 10))])
    selected = None
    for group in groups:
        snapshot = gate.gpu(group)
        if (not snapshot['compute'] and
                all(g['mem'] == 0 and g['util'] == 0 for g in snapshot['gpus'])):
            selected = group
            break
    if selected is None or gate.portbusy() or gate.memavail() < gate.MIN_AVAIL:
        print('资源门禁未通过；等待空闲五卡组、8080端口和8GiB可用主机内存。', file=sys.stderr)
        return 3
    env = os.environ.copy()
    env.update({'CUDA_VISIBLE_DEVICES': ','.join(map(str, selected)),
                'CUDA_DEVICE_ORDER': 'PCI_BUS_ID', 'PYTHONUNBUFFERED': '1',
                'FT_TOOLCALL_FORWARD_UNKNOWN_TOOLS': '1', 'FT_TOOLCALL_COMPAT_MODE': '1',
                'FASTLLM_ACTIVATE_NUMA': 'ON', 'FASTLLM_NUMA_THREADS': '27',
                'FASTLLM_DFLASH_DRAFT_DEVICE': '4', 'FASTLLM_CUDA_DFLASH_TP_BACKBONE': 'force',
                'FASTLLM_MULTIMODAL_PREFIX_CACHE': '1', 'FASTLLM_CUDA_SERVING_WARMUP': '1'})
    env['PYTHONPATH'] = str(gate.ROOT / 'build-sm75/fastllm-defense/tools') + os.pathsep + '/home/sy/miniconda3/envs/fastllm5/lib/python3.10/site-packages'
    cmd = [str(gate.PY), '-B', '-m', 'ftllm.cli', 'server', str(gate.MODEL),
           '--tp', '0,1,2,3', '--gpu_mem_ratio', '0.96', '--kv_cache_dtype', 'fp8_e4m3',
           '--prefix_cache', 'true', '--speculative_algorithm', 'dflash',
           '--speculative_draft_model_path', str(gate.DRAFT), '--image_embedding_cache', '2g',
           '--max_batch', '8', '--model_name', 'Qwen3.8-27B-FP8', '--low_gpu_mem',
           '--host', '0.0.0.0', '--port', '8080']
    snapshot = gate.gpu(selected)
    if snapshot['compute'] or any(g['mem'] or g['util'] for g in snapshot['gpus']):
        print('启动前复查发现所选组被占用，未启动。', file=sys.stderr)
        return 3
    print('physical_gpus=' + env['CUDA_VISIBLE_DEVICES'] + ' lib_sha256=' + gate.digest(gate.LIB), flush=True)
    print(shlex.join(cmd), flush=True)
    os.chdir(gate.ROOT)
    os.execvpe(cmd[0], cmd, env)


if __name__ == '__main__':
    sys.exit(main())
