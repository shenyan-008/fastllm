#!/usr/bin/env python3
"""Observe native tokens without changing model, request or sampling code."""
import json
import ctypes
import functools
import os
import runpy
import threading
import time
from ftllm import llm

_path = os.environ['AUDIT_TOKENS']
_streams = {}
_lock = threading.Lock()
_launch = llm.model.launch_stream_response
_fetch = llm.fastllm_lib.fetch_response_tokens_batch_llm_model
_profiling = os.environ.get('AUDIT_PROFILE') == '1'
_cudart = None
if _profiling:
    _cudart = ctypes.CDLL('/usr/local/cuda-13.4/lib64/libcudart.so')
    _cudart.cudaProfilerStart.restype = ctypes.c_int
    _cudart.cudaProfilerStop.restype = ctypes.c_int

@functools.wraps(_launch)
def launch(self, *args, **kwargs):
    if _profiling:
        status = _cudart.cudaProfilerStart()
        if status != 0:
            raise RuntimeError('cudaProfilerStart returned %d' % status)
    begin = time.monotonic()
    handle = _launch(self, *args, **kwargs)
    with _lock:
        _streams[(self.model, handle)] = {'model': self.model, 'handle': handle,
            'launch_monotonic': begin, 'batches': []}
    return handle

def fetch(model, handle, buffer, capacity):
    count = _fetch(model, handle, buffer, capacity)
    if count != 0:
        now = time.monotonic()
        with _lock:
            row = _streams.get((model, handle))
            if row is not None:
                if count > 0:
                    row['batches'].append({'monotonic': now,
                        'ids': [int(buffer[i]) for i in range(count)]})
                else:
                    row['terminal_monotonic'] = now
                    row['terminal_code'] = count
                    with open(_path, 'a') as out:
                        out.write(json.dumps(row) + '\n')
                    del _streams[(model, handle)]
                    if _profiling:
                        status = _cudart.cudaProfilerStop()
                        if status != 0:
                            raise RuntimeError('cudaProfilerStop returned %d' % status)
    return count

llm.model.launch_stream_response = launch
llm.fastllm_lib.fetch_response_tokens_batch_llm_model = fetch
runpy.run_module('ftllm.cli', run_name='__main__')
