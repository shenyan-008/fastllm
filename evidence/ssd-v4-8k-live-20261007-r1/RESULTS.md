# Pure v4 SSD 8K live test

- Branch: `codex/v4-only-ssd-8k-live` (HEAD `d0114ffabb1c67f3f4648345fa9ca84506b096a7`)
- Library: `/mnt/nvme/LLM/0925/fastllm/build-v4-only-8k-sm75/tools/ftllm/libfastllm_tools.so`
- Library SHA256: `23fa8fced0dea6b005b3deb92fe3542af46b6ed7a8537d99bfe4ac09802fbc31`
- Build: CUDA ON, SM75, `-j36`, `fastllm_tools`, `error:` count `0`
- Service context: `262144` tokens; test prompt: `8198` content tokens / API usage `8210`
- Prefix storage: v4 (`fastllm-prefix-v4 manifest-tree-1`), quota 256 GiB
- Cold: HTTP 200, 4.96 s, `cached_tokens=0`, output `收到。`
- Hot: HTTP 200, 0.25 s, `cached_tokens=8192`, `missed_tokens=18`, output `收到。`
- Output equality: `True`
- Spill: `spill_success_pages=8192`, `worker_tasks=8192`, `spill_pool_bytes=268435456`
- Cache files: `control.log` 588582912 bytes; `catalog.sqlite3` 69632 bytes
- No further inference requests were sent after the hot request.
