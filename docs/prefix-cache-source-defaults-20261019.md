# SSD prefix-cache source defaults (2026-10-19)

The source defaults now match the existing explicit B21 deployment profile:

| CLI option | Source default |
| --- | ---: |
| --prefix_cache_disk_gb | 128 GiB |
| --prefix_cache_l2_gb | 4 GiB |
| --prefix_cache_storage_version | 4 |
| --prefix_cache_checkpoint_interval | 256 tokens |
| --prefix_cache_checkpoint_jobs | 8 queued full snapshots |

The quota, interval and queued-snapshot limit are aligned in the CLI parser,
Python fallback handling and native fallback handling. L2 capacity and v4 format
already had the requested defaults and retain their existing behavior. Explicit
CLI values still override the defaults; native positive checkpoint environment
overrides remain supported. L2 activation remains an explicit --prefix_cache_l2 on.

Model path, draft model, GPU placement, context limit (--max_context_length),
total KV token budget (--tokens) and SSD directory (--prefix_cache_dir) remain
deployment inputs. This change does not hard-code a machine-specific context
size or SSD folder. The documented user folder remains
/mnt/nvme/LLM/0925/SSD/20261019 when explicitly selected.

Normal serving still defaults to Linux page-cache reads. O_DIRECT is enabled
only by explicit FASTLLM_PREFIX_CACHE_DIRECT_IO=1 for development testing.
No other serving, observation, model arithmetic, storage format or identity
policy changes are included.

CPU verification compares the profile with all five flags omitted against the
previous explicit 128/4/4/256/8 profile and checks explicit overrides and v4-only
rejection. This is configuration verification, not a new GPU or performance
acceptance. Raw actions and results are stored under
/mnt/nvme/LLM/0925/logs/source-cache-defaults-20261019T143045263478Z/.

The earlier d63023ef release is preserved unchanged. These source changes do
not update its installed Python package or native library automatically; use a
new build of the new master commit before omitting the five flags. No service
restart or inference request is authorized by this documentation.


CPU joint verification completed successfully: test_persistent_cache_capability
and all 9 test_ssd_v4_only cases passed, including omitted-versus-explicit
configuration exports, non-default CLI overrides, context/KV-budget/path
controls and obsolete-format rejection. No native production rebuild, GPU
execution or service restart was performed for this source-defaults change.
