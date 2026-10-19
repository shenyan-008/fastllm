# SSD prefix-cache source defaults (2026-10-19)

Current source defaults:

| CLI/environment setting | Source default |
| --- | --- |
| --prefix_cache_disk_gb | 256 GiB |
| --prefix_cache_l2 | off |
| --prefix_cache_l2_gb | 4 GiB |
| --prefix_cache_storage_version | 4 (v4 only) |
| --prefix_cache_checkpoint_interval | 256 tokens |
| --prefix_cache_checkpoint_jobs | 8 full-snapshot budget slots |
| --prefix_cache_restore_policy | auto |
| FASTLLM_PREFIX_CACHE_DIRECT_IO | disabled; Linux page cache allowed |
| FASTLLM_MULTIMODAL_PREFIX_CACHE | supported paths enabled unless explicitly disabled |

An explicit CLI quota, including the previous deployment's 128 GiB, still
overrides the source default. Model paths, context limits, total KV token budget,
GPU placement and SSD directory remain deployment inputs.

The previous source commit 415c5f7a incorrectly treated the explicit 128 GiB
deployment quota as the desired product default. This correction restores the
original 256 GiB quota in the parser, Python fallback and native fallback.
Checkpoint interval 256 and jobs value 8 remain as requested. Existing branches,
release artifacts, SSD data and historical evidence are preserved.

In this implementation, auto and always both use ordered local-first,
request-scoped SSD restoration. They do not have separate latency-cost selection
paths. never disables SSD reads but leaves background writes enabled.

checkpoint_jobs does not configure SSD read threads or request concurrency.
Although the former help called it a queue limit, its current native use adds
full-snapshot headroom to the per-request export reservation estimate. The
counter increments at enqueue and decrements after processing, but no count
comparison enforces a queue ceiling. This correction documents the actual
behavior and does not add a new admission or throttling policy.

CPU tests verify source defaults, explicit overrides, emitted storage settings,
L2-off/4-GiB defaults and v4-only rejection. No model hashing, real cache writes,
GPU execution, production rebuild or service restart is part of this check.
Raw evidence: /mnt/nvme/LLM/0925/logs/cache-defaults-correction-20261019T144508254339Z/.

The frozen d63023ef release has not been modified. A new build is required to
use the current source profile without explicitly passing its changed defaults.
Normal serving allows Linux page cache; O_DIRECT remains explicit development
test mode only. Supported multimodal prefix-cache paths stay enabled by default.

Audit limitation: two action records from this correction have multiline JSON formatting caused by newline unescaping. Original bytes are preserved; subsequent serialization is corrected. See ACTION-RECORD-FORMAT-ISSUE.json in the correction evidence directory.


User-approved follow-up startup settings:
- P-State idle timeout, confirmation and polling default to 5 seconds; GPU
  utilization threshold defaults to 5 percent. P-State remains explicitly enabled.
- SSD roots must be explicitly chosen by --prefix_cache_dir or
  FASTLLM_PREFIX_CACHE_DIR. There is no automatic HOME/XDG SSD directory.
  With neither setting present, SSD persistence is disabled and no SSD root is
  created; the ordinary in-memory prefix cache follows its existing policy.
- Model paths, context limits and GPU placement remain deployment inputs.
- Source, tests and documentation are updated together; the old frozen release
  is unchanged until a separately authorized new build/deployment.

Implementation clarification: checkpoint_interval currently participates in the export reservation estimate; value 256 does not enforce capture every 256 tokens. Actual snapshots follow prefill/page boundaries. No capture cadence or queue enforcement change is included in this startup-defaults update.

The user has now authorized a new isolated build after the CPU verification, followed by a direct deployment command for the user. This does not authorize assistant service startup or inference requests.
