## 用户纠正后的最终仓库目标（2026-10-06）

最终统一仓库与后续开发基准是 `/mnt/nvme/LLM/0925/fastllm` 的 master。`/mnt/nvme/LLM/0925/fastllm-tp4-pp2-unified-20261006` 是待合入来源仓库，不是最终唯一开发仓库。此前独立分支内已合并，并不表示进入总 master。来源交接点e2930717已完成代码、证据和文档提交；本次纠正提交需一并接收。

目标仓库正由用户指定的统一AI处理其它分支，因此本会话不并发改动其master。先让该AI从来源分支 `feat/qwen38-tp4-pp2-unified-master` 完成正常合并并核验；成功后后续开发切到 `/mnt/nvme/LLM/0925/fastllm`，来源独立目录和旧目录保留备份。不能把“待合入”说成“已经合入”，也不能继续以独立目录为永久开发基准。

# 当前开发基准：Qwen3.8-Flash-Next-NVFP4 TP4×PP2

2026-10-06版本统一交接。待合入来源仓库 `/mnt/nvme/LLM/0925/fastllm-tp4-pp2-unified-20261006`，分支 `feat/qwen38-tp4-pp2-unified-master`。Git合并完成，可继续开发；原fastllm由其他AI处理统一master，本分支尚不能冒称master。旧分支停止开发，只留备份。

当前核心代码提交99a3ca79；实际库 `build-unified-sm75/tools/ftllm/libfastllm_tools.so`，SHA256 `0d8a1abfd304a720a272a2c6b0f68f8d2a99210fd691fcbc4c1e1d3457b023c0`。当前库构建及2项CPU检查通过，GPU完整输出尚需补验。不要套用旧27B库、fastllm5、build-sm75/fastllm-defense路径。

前一库f229d65b（源码774b4f9d、运行HEAD40f89d67）默认与图加速各两轮，共8次完整512输出，原生token/文本/usage/finish完全匹配历史基线。默认长prefill首轮255.89/热轮349.92tok/s、长decode21.59/21.76；graph长prefill254.88/347.99、长decode42.23/45.10。当前2000/100目标未达到。

99a3ca79之后只更新证据/文档，不改变库；需用git log核实后续是否有源码变动。首次工作是按冻结ch128/MTP1/8K/prefixfalse/greedy补当前库两配置完整输出，然后profile首轮慢与target/draft/collective等成本。详见AGENT_HANDOFF.md、TASK_STATUS.md和evidence/tp4-pp2-unification-20261006/CONTINUE-PROMPT.md。

历史27B与部署加载任务文档归档在documents-before-final-handoff/；Flash-Next旧调研和测速索引已复制到historical-research/并有SHA。历史成绩不等于当前合并版。真实GGUF+PP2、PP2 paged servingCache、SSD-disabled stub仍是单独待办，不能用NVFP4输出证据声称通过。
