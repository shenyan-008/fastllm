> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# Qwen3.5 三层前缀缓存接手状态（2026-10-11 r3）

这是当前唯一有效的接手入口。旧的 10 月 9 日、10 月 10 日文件保留作历史；本文件对当前源码、产物和验收边界作事实冻结。

## 目标和当前结论

目标仍是可运行、可验收的 Qwen3.5 三层前缀缓存：L1 GPU paged KV、L2 主机溢出页、L3 SSD v4 durable 输入前缀；L2 只能来自真实 L1 回收，L3 命中直接进入 L1，三层候选选择最长合法前缀，并有一本页账本、失败回滚和关闭排空证据。

当前结论必须写成：**当前库的核心 L1/L2/L3 压缩 T1 与 T0 证据已通过；正式 T2 完整 GPU smoke 曾失败且按限制不得重跑；真正 vLLM 式多并发尚未验证；最终成品验收未完成。**

## 源码和产物

- 唯一源码：`/mnt/nvme/LLM/0925/fastllm`，分支目标为 `master`。
- 服务器原始 HEAD：`0fe7268d6d8d4fb0edb74d62a77e76e418766fe1`。
- 修复基线对象：`93406d16773219108035473657a25292d6f94517`；产品与交接首次合并提交：`3d9aa2feb036edffbaceea2c58a7fc8b079d9605`；当前 `master` 还包含随后两个文档校正提交，接手时以 `git log -1` 读取实际 HEAD。
- 当前验收库：`/mnt/nvme/LLM/0925/build-three-tier-534490f2-unit/tools/ftllm/libfastllm_tools.so`。
- 当前库 SHA256：`be7317deaa7e46524bf9634c397751367d868e29787c38ad4d8415fefaa20672`。
- 构建日志：`/mnt/nvme/LLM/0925/make-ledger-rollback-diag-r2-j36.log`；真实 `make` 退出码 0，`error:` 计数 0。
- 最新 T0：`/mnt/nvme/LLM/0925/t0-ledger-rollback-diag-r2-20261011/`，五项真实退出码均 0。
- 当前工作区文件 SHA256：`src/fastllm.cpp=69cbd5a821af8dab3176d7ea35f5a2cb672a3ba0ffa5eef09838dd69a174a5c1`、`src/models/qwen3_5_persistent.inc=dae527aebcf0abfc42c6fecefdc975038a70cc4112d581f861e1ed347cd418be`、`test/basic/test_paged_cache_deferred_recycle.cpp=80b12ca87e54d41c8750c25116a9963bb061ac19ee96d1f8a1619067b821bc2f`。
- T1 驱动 SHA256：`test/ssd/run_three_tier_t1_gpu0_4.py=74c8ac4230c79de150943ca806cd43e0cebf1d08134fd7dfa12df06d4732d5a8`、`test/ssd/run_three_tier_t1_gpu5_9.py=86dfdb9ce72e6b77a8dd5b9b1ea6219eb095247499c09bcd6754f7ca0d8aad09`。

本轮没有把旧 index 或 evidence 删除标记整批提交。合并前的 index 已备份到 `/mnt/nvme/LLM/0925/index-backup-before-master-merge-20261011`，校验记录在同名 `.sha256`；旧 evidence 目录不作恢复、删除或覆盖。

## 当前库已取得的三层证据

- `run78`：L1 回收、D2H、CommitL2；另有 L3 直接导入 L1 和 clean drain。
- `run77`：CommitL1Batch stale lease 回滚；逐页账本 132096 行均有 `tier=2/state=0/durable=2/runtime_ref=0/lease=0`，随后 `host_removed=1024`，L2 池 64 MiB 降至 32 MiB。
- `run79`：16 次 D2H 失败、16 次 quarantine/ref=1，明确 `capacity_unavailable`，HTTP400，clean drain。
- `run80`：L1=0、L2=1024、L3=2048 时选择最长 L3，直接恢复 2048 页到 L1，L2 减少，输出正确，clean drain。
- 输入-only 审计、v4 审计和状态描述审计已完成；以上证据均绑定库 SHA `be7317…`。

证据总表：`/mnt/nvme/LLM/0925/three-tier-final-be7317-20261011/manifest.json`。

## 并发事实（必须照此交接）

之前把“3 个 HTTP 请求同时发出”说成“3 路真正推理并发”是不成立的，已撤回该说法。

- 正式 T2 驱动的 lane A 是 16 条串行请求；lane C 才是 3 个 Python 线程同时发请求；lane B 是同一上下文的串行累积。
- 旧库 T2 日志中 3 个 C 请求客户端重叠，服务端出现 `alive=1,pending=2` 和 `alive=2,pending=1`，只能证明多个请求在调度器中存活/等待，不能证明三个请求的 GPU prefill/decode 持续交错。
- 当前库压缩并发探针目录：`/mnt/nvme/LLM/0925/concurrency-be7317-20261011/`。三请求发送间隔约 1.6 ms，均 HTTP200、约 9.04 s 返回；服务端 `lane=8`，但日志仍按请求逐段打印 prefill，探针没有逐 token/逐请求流式时间线，也没有连续 GPU 利用率采样。
- 因此：**当前库真正 vLLM 式 continuous batching / 多路同时生成仍未验证，不能写成已完成。** 下一位必须增加请求级 first-token/每 token 时间线、scheduler 每轮 batch/active sequence 计数、GPU kernel/利用率采样，并证明一个请求未结束时其他请求仍持续推进。

## 正式 T2 失败边界

正式 T2 目录：`/mnt/nvme/LLM/0925/t2-a7b-20261011/t2-a7b`；使用旧库 `a7b60c…`，不是当前库。16 条 A、3 条 C、13 条 B 达到约 256026 token，但关闭时 `queued=56`、`working=4`、`store_inflight_bytes=672021564`，最终 `FAIL_DRAIN_TIMEOUT`，driver 退出码 143。项目限制规定 T2 只能一次，禁止用当前库重跑或用旧 T2 结果冒充当前库通过。

## 下一位 AI 的第一步

1. 读取本文件、`AGENT_HANDOFF.md`、`LIMITS.md`、`EXPERIENCE.md`、合同和 r2 交接；核对 `master`、工作区、当前库 SHA、T0/T1 目录。
2. 检查 GPU0–9 显存、利用率、compute PID 和端口；不碰他人进程，不重启旧服务。
3. 先做短、独立、非正式的当前库并发诊断，补齐 scheduler batch/active sequence 和逐 token 时间线；不能再用 HTTP200、相同完成时间或 `alive/pending` 单行替代证据。
4. 若产品改变，必须用 `-j30`、SM75 重编并重新跑五项 T0；不要重跑正式 T2，不要跑 147456/256K 调试长跑。
5. 并发证据和三层证据都闭合后，才可重新评估最终成品状态；任何未取得字段都写“未验证”。
