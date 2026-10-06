# SSD 分支统一合并交接（2026-10-06）

本分支属于 `/mnt/nvme/LLM/0925/fastllm` 同一 Git 仓库的 worktree。统一合并由用户指定的 AI 执行；本轮只整理资产，不修改 master、不 push。

## 分支与版本

- 主工作树：`/mnt/nvme/LLM/0925/fastllm`，主分支 `master`。
- SSD 工作树：`/mnt/nvme/LLM/0925/fastllm-ssd-rewrite`。
- 合并源：`feat/ssd-write-core-v4`，使用交接提交完成后的分支最新 HEAD。
- 最后产品代码提交：`c25c9d8c`；前一实现提交 `592cdc0b`。
- 整理时 master：`ec832fe9d433918d43e3c937edfb0ace2af46750`。
- 共同基点：`9cc7d06953dbe8ba9a2438e3cceb3c5897253d47`。
- 整理前双方独有提交：master 168、SSD 332。双方已分叉，不能直接快进。
- 后续 master 正在合并其他分支，以上值仅是快照；执行前重新核验。

## 目标与已实现内容

用户要求：消掉 GPU 空闲窗口，让开启缓存对用户纯收益、无感。默认前缀缓存为主，SSD 持久化为辅；SSD 全程后台并行落盘，显存不足搬 RAM，本地没有才后台读 SSD/预热，重启快速复用。

保留 v4 SSD 存储/兼容与内容身份、后台写入、模型所属 RAM spill、源页引用保护、原子 Query+pin、后台只取 free 页、SSD 预热及重启 hints；恢复必须对应完整 KV/线性注意力/DFlash 状态与媒体身份。不得整文件选择 ours/theirs 丢掉另一分支的 TP/MTP/运行时修改。

`592cdc0b` 移出热缓存写入继承的同步 SSD 父清单读取，复用后台 worker；修复成功去重被保字节分支覆写成失败；增加真实失败排空门禁。

`c25c9d8c` 修正真实 Python startup exporter 的默认策略为 never，保留显式 auto/always；等价在途写按既有 coordinator 语义复用 owner，不误报丢点，owner 失败仍可审计。仅禁同步恢复不算三级缓存完成，必须保留后台读和预热。

## 构建、T0 与未完成验收

最新产品库 SHA256：`72cb939b22f6e90ad8a88a9ebe986030ca3dc94bcbaeb3d1a939d72ac530992a`，对应 c25c9d8c 产品代码。本交接只修改脚本/证据/文档，不重新构建产品。

构建使用 SM75 和 make -j36 fastllm_tools，Built target 通过，error: 数量 0。日志 BUILD-SSD-DEFAULT-20261006-r2.log.txt。T0 页保护、重复提交/重开可读/失败排空、真实 Python 默认 never 与显式策略均通过。

最近实机 run ssd-final-matrix-20261006-r1 使用 592cdc0b，真实默认仍是 auto，因此整体 FAIL：热请求关闭 SSD 0.283 s、开启 1.448 s；全卡 0% busy 连续采样跨度 0.000 -> 0.801 s；多模态重复写误报 dedup_joined 导致 drain failed，重启阶段没启动。512 输出、多模态首中尾、双请求并发实际 IDs 对照一致；独立落盘审计 12 roots/158 blocks 通过。相关原始文件已归档到 SSD-UNIFY-RAW-20261006-r1，未复制 SSD 缓存或模型。

以上遗漏已修复并通过构建/T0，修复后的完整实机复验未执行；没有证据可宣称 SSD 体验已无损或成品已完成。历史 16K GPU 空闲基线 3.940 s 的修复后 Y 未测。

验收 runner qwen35_ssd_final_matrix.py 的新 --baseline-16k/--pool-tokens 入口只做语法检查，没有执行。16K 模式仍需要复核门禁：RAM 搬回计数门目前共用，可能要求并未触发回收的 16K 组证明 spill；默认 8192 池不适合 16K 模式。先审核，不盲跑、不放宽真实验收要求。未覆盖和失败必须如实报告。

## 合并注意事项

对整理时 master 与 c25c9d8c 的 12 个共同修改文件，逐文件三方文本预检出现四处冲突文件：

- include/models/qwen3_5.h
- src/models/basellm.cpp
- src/models/qwen3_5.cpp
- tools/src/pytools.cpp

其余共同修改包括 CMakeLists.txt、CUDA helpers、fastllm.h/cpp、basellm.h、Python llm/util；即使文本自动合并也要复核接口和生命周期。预检记录 SSD-MERGE-PREFLIGHT-20261006.log.txt。这不是最终合并结果，后续 master 更新会改变冲突。

整理时 master 自身还有未提交 src/models/qwen3_5.cpp（DFlash head 选择修改）、计划文档和未跟踪 fastllm-ssd-rewrite/ 目录；归属其他工作，不由本分支提交或覆盖。统一 AI 应先保护并协调这些工作，再在集成分支合并所有来源，不 force/reset/整文件覆盖。

合并整个 feat/ssd-write-core-v4 历史，不仅 cherry-pick 最新两笔：它们依赖前面 SSD v4、RAM、预热和 ABI。保留用户此前要求纳入 Git 的证据。分支原相对共同基点共 1714 个文件，1661 是 evidence，核心源码/构建/测试/第三方约 49 个；不是单独两行默认值修改。

## 合并后验证与纪律

用户最新指令授权统一合并到本地 master，覆盖原来的不 merge master 限制；没有 push 指令，不 push。免重复批准的目标相关授权继续有效，但破坏性操作仍需单独批准。

统一版本必须构建 -DCMAKE_CUDA_ARCHITECTURES=75、make -j36 fastllm_tools，验证 Built target/error:0，重新记录库 SHA。先 T0 后 8192-token 压缩 T1，统一验证热缓存无回退、搬回、后台 SSD、重启复用、输出/logits、多模态/并发和 durable。禁止调试用 147456/256000 长跑或打满 GPU/内存；同一 run 目录不得跑两次；日志 *.log.txt；轮询 ps -eo pid,etimes,comm；L2_HOST_KV 完全 unset 才关。其他分支可能正在构建/跑机，避免资源冲突。

每次汇报：引用目标 -> 文件/行号/提交 -> 实测 GPU 空闲 X/Y -> 未做未验/失败 -> 下一步与需拍板事项。版本统一完成和 SSD 无损验收完成分别报告。
