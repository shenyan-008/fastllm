> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# Qwen3.5 三层前缀缓存新窗口交接（2026-10-10 r2）

## 当前冻结与同步边界

- 唯一服务器源码：`/mnt/nvme/LLM/0925/fastllm`。
- 服务器原始 HEAD：`0fe7268d6d8d4fb0edb74d62a77e76e418766fe1`。
- 本地修复 checkpoint：`93406d16773219108035473657a25292d6f94517`，未 push；服务器不执行 reset/index 整批提交。
- 产品冻结：`69160d4d3af54d1a3e50aa590a61dbf821caf55e`；原回归夹具冻结：`f6dfcd42a677d3e9eb2032cf4276d85eb91a2bec`。
- 本轮新增产品修复：保护 deferred recycle replacement reserve；把 v4 durable checkpoint 注册/完成状态接入 `pagedPageLedger`；把 v4 FIFO reclaim/erase predicate 接入同一账本；补充 replacement-reserve T0 断言。
- 本轮同步文件 SHA：
  - `src/fastllm.cpp` = `def7081c123cdc9fdb11f3bbc3045cd3462e42f928ac69978990d1b977ede9ae`
  - `src/models/qwen3_5_persistent.inc` = `4cd84dd0a4e1683506a48f7d7e43b7adcb2f81a03ab48fed0da4d553102bf15d`
  - `test/basic/test_paged_cache_deferred_recycle.cpp` = `639f7cc76c2a86e54a66aa77a4b1f27769b43f55ec55ad71f1228888d9d86182`
  - `test/ssd/run_three_tier_t1_gpu0_4.py` = `7bbb85611a875440da89452f9f484486eb09c69ff0837b468793de6c5bea753`

## 构建与 T0

- 构建目录：`/mnt/nvme/LLM/0925/build-three-tier-534490f2-unit`。
- 构建命令：六目标 `make -j36 ...`，SM75/CUDA/UNIT_TEST 保持原 CMakeCache。
- 新构建日志：`/mnt/nvme/LLM/0925/make-93406d16-j36.log`，真实 `MAKE_EXIT_CODE=0`，`error:` 计数为 0。
- 新库：`/mnt/nvme/LLM/0925/build-three-tier-534490f2-unit/tools/ftllm/libfastllm_tools.so`。
- 新库 SHA256：`0d0e78105c3fd0f621fdd0dfd5131c584d880a617878186a57f037c1ca8ecaea`。
- 新 T0 目录：`/mnt/nvme/LLM/0925/t0-93406d16/`；ledger、deferred recycle、store、coordinator、hostlimit 五项真实退出码均为 0。
- 既有 `/mnt/nvme/LLM/0925/t0-69160d4d/final2/` 仍保留，不覆盖。

## 已运行的 T1 证据边界

GPU0–4 首轮和新库第二轮都严格在启动前检查了显存、利用率、compute PID、端口，且只启动/停止自有服务；两轮结束后 GPU0–4、端口18140、ftllm 均清零。

1. 旧库/旧修复前 driver：`/mnt/nvme/LLM/0925/t1-f6dfcd42/gpu0-4/run`，A/B HTTP 200，C 约 308.76 秒后 HTTP500，`spill_success_pages=0`。
2. 新库 `0d0e7810...` run2：`/mnt/nvme/LLM/0925/t1-f6dfcd42/gpu0-4/run2`，A/B HTTP 200，C 180 秒超时，driver 真实退出码 1；maps 已证明加载新库；`spill_success_pages=0`、`pool_bytes=0`、`restore_hit_pages=0`，phase-l3 未由主 driver 自动进入。
3. 新库 run2 的 phase-l3 由独立临时 helper 在同一 cache 上单独补跑：首次 long 写入 HTTP200、2048 v4 durable，服务被 helper SIGTERM（服务退出 -15，drain durable=8、无失败）；随后 `phase-l3-hit` 重启同 cache 真实出现 `candidates l1=0 l2=0 max=2048`、L3 lookup HIT、read `188859421` bytes、import total `241.4ms`、`loaded=2048/restore-ready`，但 scheduler 没有采用恢复态（`restore not adopted: loaded_tokens=2048 cached_tokens=0 reason=scheduler_did_not_confirm`），HTTP 180.10 秒 timeout，helper rc=1，drain durable=0。该证据只证明 L3 lookup/read/import 路径，不能称 direct-L1 端到端验收；日志 SHA 分别为 `phase-l3=3af63c964c32998ad910bffe19e6f5200281835db0da87ef753fc4ab3f5ff1b`、`phase-l3-hit=8fdbb083bea1f92a924a9a99d89116e431dc4c15b1fe2479939f6901c8fe257`。不能把它和主 driver 的失败混成通过。

两轮失败共同说明：首请求的持久化 Export 仍在持有页面 lease 时，后续请求会在小页池上等待/超时；spill stats 没有出现真实 recycle。当前不能称 GPU 三层合同验收完成，也不能把 drain 的 `durable=8` 当作 L1/L2 验收。

## 下一窗口必须按顺序做

1. 先读取本文件、`docs/prefix-cache-three-tier-handoff-20261010.md`、合同/计划/限制/EXPERIENCE，并核对服务器四个同步文件 SHA、新库 SHA、T0 目录和 GPU/端口全空。
2. 保留旧 run/run2 证据；新建独立 `run3`、cache、TMPDIR、CUDA cache、端口和日志，禁止覆盖。
3. 修正 T1 driver 的时序：每个请求后等待本请求所有 Export/D2H/host lease 归还（从 `ssd-watermark` 的 `queued/working/host_credits/pinned_gpu_bytes/store_inflight` 与 `spill stats` 取证），再发送下一个请求；不能靠把 HTTP timeout 拉长掩盖在途 lease。仍只用 1–2 分钟压缩配置。
4. 在小页池上取得真实 `onRecyclePage`、ticket serial/page index/generation、producer event wait、D2H 完成、`CommitL2`、host allocation 和 L2 pool bytes；失败注入必须看到 quarantine/ref=1/capacity_unavailable。
5. 取得 L2 promotion 成功后的 GPU ledger=L1、host removal/L2 bytes 减少，以及跨 manager 失败时 `CommitL1Batch=false` 后所有 GPU ids/trie/L2 owners 回滚。
6. 用同一个 cache 预置短 L2 与更长 L3，重启 `always`；证明选择最长 L3、目的地直接 L1、L2 不增长，并证明输入-only/输出正确/关闭排空。
7. 每次报告都列产品修复 commit、工作区额外改动、构建日志/真实退出码/库 SHA、SSH/服务状态、每项 T0/T1 真实退出码和日志路径。任何一项未取得都写“未验证”，不得用 tier 字符串或 HTTP 200 代替所有权证据。

禁止 push、reset、整批提交旧 index、删除/恢复 evidence、改权重、重启旧服务、运行 147456/256K 调试长跑。产品改变后必须重新构建并重新跑五项 T0；T2 完整 GPU smoke 仍未开始。
