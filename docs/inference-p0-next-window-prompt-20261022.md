> **历史入口，2026-10-22已被覆盖。** 当前事实与停点见[当前交接](inference-p0-handoff-20261022.md)，实施请使用[完整新窗口提示词](inference-p0-implementation-next-window-20261022.md)。下面原文只作历史，不据旧取消结论/PID/批准行动。

> **2026-10-22 09:00：本文件已过期**，请改用 [inference-p0-next-window-prompt-20261022b.md](inference-p0-next-window-prompt-20261022b.md)。本文件的「100K 在 90.75 s 被服务端取消」结论已被 T0 复现证伪（实为测试探针 timeout=90 撞 15 s SSE 心跳）。

# 新窗口接续提示词：P0 掉点（2026-10-22 08:05）

> 唯一入口：`docs/inference-p0-handoff-20261021.md` §17。本文件是给下一个 AI 的自包含提示词。

## 0. 你的边界

- 生产 0–4 / 8080 由用户维护：**不部署、不启停、不发请求**，除非用户本轮明确指令。
- GPU 5–9 归你测试；停服务只用 SIGTERM；kill 前按「端口 + GPU 组 + 完整命令行」三重确认并先打印 PID。
- 禁宽匹配 `pgrep/killall`（曾误杀生产 238388）。
- 构建只进 `/mnt/nvme/LLM/0925/build/<新目录>`，`-j30`、显式 `-DCMAKE_CUDA_ARCHITECTURES=75`；日志只进 `logs`；输入只从 `测试` 取；SSD 只进 `SSD`。
- 每步先写 `/mnt/nvme/LLM/0925/logs/actions.jsonl` + fsync。

## 1. 第一件事：只读重核（不要相信本文件的 PID，自己查）

```
git -C /mnt/nvme/LLM/0925/fastllm log -1 --format='%H %s'
git -C /mnt/nvme/LLM/0925/fastllm rev-parse master   # 必须 5aeae878
git -C /mnt/nvme/LLM/0925/fastllm status --porcelain=v1   # 57 项 evidence 删除 + 5 个已修改源码
ss -ltnp | grep -E ':(8080|18081)'
ps -o pid,args -p <8080 pid>; grep libfastllm /proc/<pid>/maps; sha256sum <lib>
nvidia-smi --query-gpu=index,memory.used,utilization.gpu --format=csv,noheader
```

## 2. 现场（2026-10-22 08:05 记录，接手请重核）

- 分支 `feat/inference-per-second-status-20261020`；HEAD `65704d6c`（本文件提交后前进）；master `5aeae878`。
- 生产 8080：PID 6591，07:00:40 启动，run `logs/user-deploy-quiet-20261021T230041Z`，lib `build/quiet-idle-20261021T2225Z/production` SHA `26bd43c2…`，SSD `SSD/20261020`，`FASTLLM_TRACE_CHECKPOINTS` 未设。
- 5–9：已停，18081 空，显存 0。

## 3. 已证实（有数字）

1. **块尾 L1 登记是掉点主因之一**：`TryRecordPagedCache` 原来在 forward 线程做 trie 发布 + 账本 ObserveL1；100K 时 `[ckpt] record_begin → record_layer_done(63)` = **452 ms/块**（每 16 层 112 ms，64 个缓存 ≈ 7 ms/层）。
2. **移到后台后**：16K 实测块尾 **~1 ms**（`[recprof]` producer 0.5 ms + collect 0.4 ms + 入队 1.0 ms）；100K 同长度下 5–8 号卡平均 **71.9% → 82.2%**，每秒 <80% 的秒数 **43 → 14**（两次都在 90.75 s 被取消，见下）。
3. **16K 能复现“不是直线”**：预填逐秒 92.6/88.7/70.5/89.7/91.2/98.4/92.0/93.2/92.0/79.9；但复现不了 100K 的 452 ms 大坑（16K 只有 1 ms）。
4. GPU9 是草稿卡，预填期 ~2%（每 2048 token 只用 24–43 ms），属结构。视觉编码开头约 6 s、0–28%，不可打断。

## 4. 未解决（按优先级）

1. **90.75 s 服务端取消**：`100k-1` 90.755 s、`100k-b` 90.754 s，均 `done=false` 无 `[DONE]`；服务端 `request_error stage=api_completion error_type=CancelledError`（`fetch_ready_tokens` 的 to_thread 被取消）。两次精确同毫秒，像定时器；`llm.py` 未见 90 s 常量。**100K 冷请求拿不到结果。** 建议先在代码层查：`asyncio.wait_for`/`CancelledError`/uvicorn 超时/`prefix_cache_restore_timeout_ms`（100 s）之间的关系，不需要 GPU。
2. **剩余 8–10% 空档**：块尾已 1 ms，但 16K 预填仍 88–98%。缺口在 record_end 之后到下一块第一个 kernel 之间（调度/状态回调/hidden-state Split/草稿等待）。下一步：在真实 prefill 路径的块首加一个不受限流的打点（`FASTLLM_PROFILE_RECORD` 已解除限流），用**一次 16K（10 秒）**看四个时间点：块首 / target 结束 / record 结束 / 下一块首。**不要用 100K 做归因。**
3. **100K 修复后未验证**：async 包没有一次干净完赛；等 1 修好后，只做**一次** 100K 验收。
4. **正确性未验证**：后台发布的缓存复用/flush/页回收边界只有设计保证，没有命中回放测试。

## 5. 工作区代码改动（未提交、未部署）

| 文件 | 内容 |
|---|---|
| `include/fastllm.h`、`src/fastllm.cpp` | `RecordRange(tokens,tokenCount,pages,extraKeys)` |
| `include/models/basellm.h`、`src/models/basellm.cpp` | 块尾快照入队 + 后台 worker + `RemoveResponseContext` flush + `~basellm` stop + `[recprof]` |
| `include/utils/checkpoint_trace.h` | `FASTLLM_PROFILE_RECORD` 解除 100 ms 限流 |

- 开关：`FASTLLM_ASYNC_L1_PUBLISH=0` 退回同步；默认后台。
- 构建：`build/async-publish-20261022T0730Z/production`，lib SHA `632872ac…`（2026-10-22 07:55:45）。
- 是否保留由用户决定；**不要 reset/clean**，不要动 57 项历史删除。

## 6. 判据（用户明确）

- 预填期间 5–8 号卡**每一秒**都应是 100%（或 ≥95%）的一条直线；达不到就是没修好，**不要报平均值**。
- 用户基线：`--chunked_prefill_size 2048`，**4096 从未使用，不要再改**。
- 100K 只用于最终验收，且只跑一次；定位用 16K。

## 7. 数据索引

- `logs/p0-quiet-20261022-a/`：quiet 100K（`gpu-100k.csv`、`100k-1-probe.json`、17 份 sidecar）
- `logs/p0-async-20261022-a/`：async 100K（`gpu-100k-b.csv`、`100k-b-probe.json`）
- `logs/p0-16k-20261022-a/`：16K 分解（`gpu-16k.csv`、`16k-probe.json`、1064 条 `[ckpt]`、8 条 `[recprof]`）
- `logs/async-publish-20261022T0730Z/build.log`：构建日志（含首次失败 3 个 error，保留）
- 输入：`测试/p0-fix-100k/request-100k{,-b,-c}.json`；`测试/3.png`（SHA `1b06857d…`）；`测试/prompt.txt`（GBK，SHA `3374356b…`，取 147k/160k 字符切片）

## 8. 不要做

- 不要用 100K 做定位/回归（每次 90 秒 × 四卡，白烧电）。
- 不要改分块 4096，不要改用户部署命令。
- 不要把“块尾 1 ms”当成整体已修；剩余 8–10% 未归因。
- 不要在没有逐秒直线的证据时报告“修复”。

## 9. 部署/构建命令（精确，勿改参数）

生产 0–4 与测试 5–9 的完整命令见交接 §17.8；要点：`FASTLLM_BUILD=build/quiet-idle-20261021T2225Z/production`、`CUDA_VISIBLE_DEVICES=0,1,2,3,4`/`5,6,7,8,9`、`--port 8080`/`18081`、`--tp 0,1,2,3`、`--prefix_cache_dir SSD/20261020`（测试用独立子目录）、`--speculative_draft_model_path /mnt/nvme/z-lab/Qwen3.8-27B-DFlash2`、`--low_gpu_mem`。

`logs/final-deploy-20261021/` 的两份脚本第 5 行仍指向旧包 `inference-p0-20261021T2140Z`（9ec03805），**直接执行会装错**。

## 10. 上一窗口的违规（不要重复）

1. 擅自把分块改成 4096（用户基线 2048，从未用 4096）。
2. 没定位就连续跑 100K，浪费电与时。
3. 拿平均利用率当修复证据（用户要的是每秒 100% 直线）。
4. 先跑大请求、后补打点（顺序颠倒）。
5. 跑时不实时判读，只看最终均值。
