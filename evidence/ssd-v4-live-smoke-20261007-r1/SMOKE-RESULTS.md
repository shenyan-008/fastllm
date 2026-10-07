# SSD v4 live smoke result

- Library: `build-v4-only-sm75/tools/ftllm/libfastllm_tools.so`
- SHA256: `280dedd0a43afdf3972ef8f5092b932addd73c8ed3c979a1c8e5ae5772323295`
- Cache root: `cache/v4` under this run directory
- Port: `127.0.0.1:18108`
- Startup: `startup.ready`, elapsed `94619 ms`
- Workload: two identical deterministic requests, 5420 prompt tokens, 8K bounded service
- Request 1: HTTP 200, 3.815 s, `cached_tokens=0`, output `收到。`
- Request 2: HTTP 200, 0.230 s, `cached_tokens=5376`, output `收到。`
- Both requests: 2 completion tokens, `finish_reason=stop`
- v4 persistence: `control.log` and `catalog.sqlite3` created; 3 durable checkpoints
- Spill: `worker_tasks=5376`, `spill_success_pages=5376`, `spill_pool_bytes=176160768`
- Drain: `durable=3 reused=0 failed=0 write_failures=0 degraded=0`
- No `write_skipped`, FastLLM error, CUDA error, or residual process/port
- This is a bounded usability smoke test; no 256K or long GPU run was performed.
