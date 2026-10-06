# 第二轮：同层 peer 准备复用

目标：严格低于当前 ready 68703ms，同时固定四请求 content/usage/finish 与 baseline-r1 一致。

1. 路径证据：device-repack-lock-r2/server.log:214-215 为 split_calls305、split_cpu_source305、split_cuda_source0、split_peer1501133us。Qwen3_5Model::PrepareStreamingTpLayer 内 splitLinear 使用固定 const devices，各层独立；CPU无bias情况下才复用，GPU源/bias/default调用保留。
2. 约束证据：原完整 cudaDeviceCanAccessPeer + cudaDeviceEnablePeerAccess 循环保留；只在每设备切换、所有有向pair及root恢复都成功时置本层bool；unsupported/error/special设备保持false逐次重试。只沿本层局部生命周期，无cudaDeviceReset/DisablePeerAccess，不使用全局缓存。原SplitMultiCudaWeight七参数C接口保留，新入口WithPeerReuse只接流式Qwen35。原conv/vector D2D发生前仍先完成第一张量完整peer准备。
3. 内存证据：只新增栈bool和两个默认关闭atomic计数器，不增加host载荷/GPU分配、不改输入/权重/规模参数。27B本轮基线host预算peak3937574912B，硬limit4294967296B；RSS9752924KiB，Swap0。与旧Qwen4预算1481068544B为不同模型，不混用。
4. 回退证据：prechange保存三个改前源码和libfastllm_tools.so，逐SHA与当前HEAD/source、最佳库044f21b6...一致。慢/不可用候选恢复这三文件，SM75/j36重新编译；库需核对并与最佳快照一致或在重编字节不同情况下使用已验证最佳库。未动git历史。

实测前读取字段：ready_ms；split_calls/cpu/cuda/bytes/segments及split_peer；stream_peer_ready_layers/reuse_calls（64目标层，预计240次复用，lm_head默认入口）；host budget/RSS/Swap/GPU峰值；完整自动归约6项选择；snake/short/long/long_repeat字节+usage+finish；DFlash正接受与prefix6144；CUDA/外部抢卡；实际maps/SHA和本轮自有进程清理。

运行：/home/sy/miniconda3/envs/fastllm5/bin/python3 -B tools/qwen38_27b_load/run.py layer-peer-reuse-r1 --physical-gpus 5,6,7,8,9 --reference <repo>/evidence/qwen38-27b-load-speedup-20261005/baseline-r1
只有门禁允许后由该脚本启动。速度历史由runner只追加；本轮判断另写decision.json。预期只有减少重复driver调用，不能将线程累计时间当墙钟收益。
