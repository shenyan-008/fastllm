# Full DFlash + toolcall + 5GPU v4 SSD 8K live test

- Branch: `codex/v4-only-ssd-8k-live`
- Library: `build-v4-only-8k-sm75/tools/ftllm/libfastllm_tools.so`
- SHA256: `23fa8fced0dea6b005b3deb92fe3542af46b6ed7a8537d99bfe4ac09802fbc31`
- CUDA: SM75, `-j36`; target `fastllm_tools`
- Runtime: CUDA devices `0,1,2,3,4`; TP `0,1,2,3`; DFlash draft GPU4; NUMA 27 threads; tool-call compatibility; multimodal prefix cache; warmup; `max_batch=8`
- Context: `262144`; test prompt: `8037` content tokens / API `8049` tokens
- Prefix SSD: v4, fresh cache root, 256 GiB quota
- Cold request: HTTP 200, 5.17 s, `cached_tokens=0`, output `收到。`
- Hot request: HTTP 200, 0.33 s, `cached_tokens=7936`, `missed_tokens=113`, output `收到。`
- Output equality: `True`
- Logs show DFlash long-prefill seeding and prefix-cache restore on GPU4-backed draft path.
- Error lines: `0`
- The earlier 14218-token overshoot was excluded; only the 8037-token prompt is counted here.
