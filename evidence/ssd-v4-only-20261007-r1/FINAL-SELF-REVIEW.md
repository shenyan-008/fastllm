# v4-only SSD source self-review

## Scope

- Branch: `codex/v4-only-ssd`
- Base: `master@d0114ffabb1c67f3f4648345fa9ca84506b096a7`
- Old cache directories were not deleted or modified.
- The old v3 reader, v3 storage flags, v3 storage-config capability bits, and
  v3-only CPU test targets were removed from this branch.
- `DiskPrefixCache` now hard-requires v4 at construction; product callers no
  longer expose a v3 writer or migration path. The remaining internal legacy
  helper code in the shared translation unit is unreachable behind this v4
  guard and is not linked as a separate compatibility reader.
- v4 remains the only persistent-prefix storage format. The model state ABI is
  unchanged.

## Defaults

- `prefix_cache_storage_version=4`
- `prefix_cache_disk_gb=256`
- `prefix_cache_restore_policy=auto`
- `prefix_cache_checkpoint_interval=1024`
- `prefix_cache_checkpoint_jobs=2`
- `prefix_cache_host_limit_mb=0` (native automatic host budget)
- Qwen3.5/Qwen3.8 targets automatically enable v4 prefix caching unless the
  user explicitly passes `--prefix_cache false`.
- The default cache root is the XDG cache root under `fastllm/prefix-v4`, with
  `FASTLLM_PREFIX_CACHE_DIR` taking precedence.

## Build

- Build directory: `build-v4-only-sm75`
- CUDA: ON, SM75, `make -j36 fastllm_tools`
- `Built target fastllm_tools`
- `error:` count: 0
- Library SHA256:
  `280dedd0a43afdf3972ef8f5092b932addd73c8ed3c979a1c8e5ae5772323295`

## Validation

- `test/api/test_ssd_v4_only.py`: 6/6 passed.
- `test/api/test_persistent_cache_capability.py`: passed.
- `disk_prefix_store`: passed.
- `disk_prefix_hostlimit`: passed.
- `disk_prefix_format`: passed.
- Native probe loaded `build-v4-only-sm75/tools/ftllm/libfastllm_tools.so`,
  reported version `4`, capabilities `28`, accepted writer format 4, and
  rejected writer format 3 and `legacy_roots`.
- No 256K or other long GPU run was executed.
