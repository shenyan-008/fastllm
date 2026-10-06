## 用户纠正后的最终仓库目标（2026-10-06）

最终统一仓库与后续开发基准是 `/mnt/nvme/LLM/0925/fastllm` 的 master。`/mnt/nvme/LLM/0925/fastllm-tp4-pp2-unified-20261006` 是待合入来源仓库，不是最终唯一开发仓库。此前独立分支内已合并，并不表示进入总 master。来源交接点e2930717已完成代码、证据和文档提交；本次纠正提交需一并接收。

目标仓库正由用户指定的统一AI处理其它分支，因此本会话不并发改动其master。先让该AI从来源分支 `feat/qwen38-tp4-pp2-unified-master` 完成正常合并并核验；成功后后续开发切到 `/mnt/nvme/LLM/0925/fastllm`，来源独立目录和旧目录保留备份。不能把“待合入”说成“已经合入”，也不能继续以独立目录为永久开发基准。

# 当前调研与优化进度（2026-10-06）

本文件描述新统一分支的当前认识。historical-research/RESEARCH.md为旧1c730158时的完整外部调研快照，含来源URL、访问状态与源码行号；其中旧工作区指令/“Stage0图未实现”已过时，不作当前开发指令。provenance.json保存原始SHA，不改历史内容。

## 已实现与实测

PP2 candidate graph边界、可选CUDA event timing、Stage0 persistent CUDA graph已实现并合入f03f5833。旧基线完整tokens和graph tokens匹配。新仓库上一库f229d65b两配置各两轮8请求也完全匹配；graph长输出42.23–45.10，默认21.59–21.76tok/s。最新99a3ca79 GGUF修复库只有构建与CPU验证，还未做GPU同口径回归。

历史旧HEAD不同配置：ch128/MTP1默认prefill339–347、longdecode19.3–20.0；Stage0 graph ch128/MTP1 prefill346–350、longdecode45.1–45.7；ch2048/MTP1 prefill836–881；Triton3.2 GDN ch2048/MTP1 prefill912–952、longdecode18.4–18.5；Stage0 graph ch2048/MTP3 prefill840–858、longdecode56.8–57.4、shortdecode66.8–67.2。详historical-research/all-measured-runs.json。不同配置不能拼成同时实现的最好值；MTP3短输出第369token开始不同，不能宣称全部位一致。

## 确認的候选瓶颈与未闭合证据

- PP两个stage串行，没有prefill微批流水重叠；单请求decode有前后token依赖，不能把prefill重叠收益直接套decode。
- PP grouped NCCL绕过custom allreduce；既有custom全局单例无法直接服务两个TP4组，push只支持TP2。需按组拥有状态/注册/释放及正确舍入，先量通信与rank就绪。
- TP4 MoE640宽因Marlin128对齐分为256/128/128/128，重rank轮换；TP5较均匀但attention头分配不同，不能只凭理论改拓扑。
- HC全复制计算、BF16 draft通用专家fallback是候选；先量实际时间，不能把权重大小当瓶颈百分比。
- SM75 sparse attention仍有每query gatherKV；直接索引Triton入口当前arch<80被挡。离线SM75 group6/head256/topk2048编译block32用40960B shared可容纳，block64用73728B超限；还没有opt-in接入或GPU算子/整模实测。
- Triton3.8 GDN在SM75缺MMA路径；旧隔离3.2测过。新仓库保留triton32_server.py但tools/tp5/deps/triton32缺失，不要直接--triton。需要在本新仓库准备独立版本、预编译并核验实际dispatch，遵循fastllm-triton-ops技能。旧3.2依赖在历史工作区，约685MiB，仅作只读迁移来源，不从那里继续开发。
- 旧event profiling中longprefill约20.15s，target约15.59、draft约3.53；短258轮target约20.86s、draft约0.90。是host/stream范围计时，非纯算子compute；PP_TIMING含rank累计/嵌套区间，不能直接算exclusive百分比。两次Nsight没有有效完整kernel breakdown。
- PLE约47.68GiB表，本机约62GiBRAM，不能照搬业界全量pinned而忽略峰值。异步预取/去重/页合并/CPU或GPU解码需bounded与输出同验。

## 合并后的兼容与因果边界

上一库长prefill首轮约255、第二轮约350；可能存在读缓存/初始化/时钟/其他路径影响，尚无闭合因果。代码审计未发现PP2新增allreduce/barrier；不能称部署优化已排除，也不能将首轮现象直接归咎graph。

master的paged servingCache预留只枚举Stage0，Stage1空层可提前return，PP2并未完整启用该能力。先查实际日志/dispatch，不能拿paged额外工作猜测本轮慢。GGUF+PP2提前FreeSpace/restore问题已在99a3ca79修复，纯GGUF/streaming norm CPU fixture通过；真实PP2未验且延后加载提高CPU峰值。SSD-disabled CloseAdmission stub需独立修。

## 下一步顺序

先补当前99a3ca79库NVFP4默认/双graph完整回归；然后为首轮/热轮建立相同输入资源对照与闭合target/draft计时。接着在新分支单变量测试chunk与SM75算子/组通信/HC融合，保存每次commit、librarySHA/maps、完整512tokens与质量。用户目标2000+/100+保持，不以其它硬件、高并发总吞吐或max_tokens=1替代。

用户说明业界及格线为相同配置且不提供源码；不能用找到的V100/H200等公开样本替代这条用户要求。公开vLLM/1Cat/SGLang记录仅参考成熟机制，硬件/PP/MTP/输入不同必须注明。
