继续Qwen3.8-Flash-Next-NVFP4预填充/完整输出优化。先读本仓库AGENT_HANDOFF.md顶部、CURRENT_STATE.md顶部、TASK_STATUS.md顶部和本目录IN-FASTLLM-MERGE.json；以下为已纠正的当前工作区。

仓库：/mnt/nvme/LLM/0925/fastllm
分支：feat/qwen38-tp4-pp2-unified-master-in-fastllm
实际合并提交：e6591380c6fb3427afbf1f53836b9a52c45b6c2e
从master@44bf7e60新建分支并合入来源c461d435已经完成，不是独立clone。master引用保持不动。部署提速da5c8955、384崩溃修复8eb81f11、PP2图提速以及GGUF修复均已成为祖先。旧独立unified目录与tp5目录仅备份，不继续在那里开发，不删除。

来源版本曾完成8个短17/长6835各512的默认/graph完整输出回归、native/text/usage/finish全相等；后来GGUF补丁只构建+2CPU通过。本fastllm合并提交尚未重新编译/验收，不能混淆旧库。先查他人CPU/GPU工作，空闲后在本分支使用独立build-unified-sm75，CMake显式SM75、fastllm6 OpenSSL/SQLite、36线程，禁止碰其它正在使用的build-fastllm。实际产物tools/ftllm/libfastllm_tools.so的SHA/maps与源码记录核验。

随后执行默认和双stagegraph各2轮，短17/长6835每次完整512输出；tools/tp5/audit_tp4.py根据本脚本所在仓库取ROOT与build-unified-sm75/tools。out必须唯一，--chunk 128 --mtp 1 --rounds 2，graph追加--graph --stage0-graph。必读report.status/requests/完整native IDs/usage/finish/resources/cleanup，不凭脚本exit0判PASS，不用max_tokens=1替代decode。

目标prefill2000+/持续decode100+。优先物理0,1,2,3 +5,6,7,8，两个PEX各TP4组合PP2，NVFP4原模型/float16/KVfp8/greedy/MTP1/ch128/8K/prefixfalse。逐项优化并保存完整输出和质量。资源查询完整且显存/利用率0/无外来PID，UNKNOWN拒跑，18107空闲，无并行编译测速；只停本轮核验自有PID。模型/mnt/nvme/Qwen/与草稿/mnt/nvme/z-lab/只读，不reset/reboot/push/删除历史。

用户允许子代理、联网、成熟业界方案。本目录RESEARCH-CURRENT.md与historical-research/记录Stage0graph已完成、groupNCCL/HC/MoE/GDN/PLE/串行PP/SM75 sparse候选，Triton3.2依赖仍未准备，GGUF+PP2/paged双stage/SSDdisabled兼容待验。早期Xid79根因仍UNDETERMINED，恢复pass不能证明软件完全无关。资料中的旧开发路径/等待统一AI合入的语句均被本提示覆盖。

下一步直接在这个分支构建和验证，然后继续优化并更新版本/交接，不回27B部署任务，不重复未达成的承诺。总统一AI后续把此分支合回master时需要保留各分支成果及整合根任务索引。
