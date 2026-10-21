# 客户端中断后仍计算/排队：修复记录（2026-10-21）

## 现象
客户端断开后 API 侧 1ms 内 finalize，但 native forward 不退出、不发 `native_closed`；随后请求全部排队。生产现场（PID 36371，旧包 d28cc597）曾出现单线程 100% CPU 持续 1000s、GPU 0%。

## 根因
1. abort 只在调度循环顶部处理，且在 `dictLocker` 内对整段前缀做 `TryRecordPagedCache`（长上下文时长时间持锁）。
2. 多模态走 `ForwardMultimodalContext` 的 2048 块循环，块内不检查 `isAbort`，80K 预填要整段跑完才看 abort。
3. 结果：API 线程卡在 `model.dictLocker_or_output_queue` / `model.dictCV`，新请求全部排队。

## 修复（提交 7fa8550d）
- `src/models/basellm.cpp`：abort 分支不再调用 `TryRecordPagedCache`（锁内发布整段前缀）。
- `src/models/qwen3_5.cpp`：GPU token handoff 调度路径同样处理。
- `src/models/qwen3_5.cpp`：多模态 2048 块循环顶部检查 `context->isAbort`。
- `src/models/qwen3_5.cpp`：部分预填退出（`releaseDFlashHidden/eraseDraftCache/return chunkRet`），跳过 MTP/DFlash 收尾。
- `src/models/basellm.cpp`：caller 对 `ret.size() != handles.size()` 保护，避免越界。

## 实测（GPU 5-9，18081，lib 25e26a4d）
| 场景 | 修复前 | v1 | v2 | v3 |
|---|---|---|---|---|
| 20s 断开后紧跟 4K 请求 | >75s 超时 | 45.7s | 崩溃 | **7.6s** |
| abort 处理延迟 | 整个预填 | 同 | 崩溃 | **0.7s** |
| 未中断 80K 请求 | — | — | — | **56.2s / ok** |

## 中断时效边界
- 多模态预填：在 2048 token 块边界检查 abort，实测 0.7s；最坏约一个块的 target+draft+checkpoint（1.0–1.3s）。
- 冷视觉编码（约 3s）期间不可打断；大 SSD 恢复期间不可打断；单块内部不可打断。
- 未验证：decode 阶段中断、并发双中断、连续多次中断、SSD 命中时中断。

## 回退
```bash
cd /mnt/nvme/LLM/0925/fastllm
git revert --no-edit 7fa8550d
# 或仅回退两个源文件
git checkout 7fa8550d^ -- src/models/basellm.cpp src/models/qwen3_5.cpp
```
构建回退点：修复前 `build/snapshot-device-copy-repair-20261021T070749289981Z/production`（84af5260，lib de5a6182）；修复后 `build/fix-abort-v3-20261021T2048Z/production`（lib 25e26a4d）。
