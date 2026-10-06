# fastllm/master 最终交接（2026-10-07）

唯一源码基准：`/mnt/nvme/LLM/0925/fastllm` 的 `master`。最终归档 HEAD `a05cb75b13a30eccedd2d798c2482f220107fb8a`；产品源码 HEAD `87e8516264abdb001df9110af3e467da67962d63`；产品修复提交 `87e85162`；父提交 `0b0a80bf`。全部本地分支 tip 均已合入 master，SSD、官方 GGUF、纯 TP、排空关闭、Flash-Next TP/PP/MTP/graph、草稿卡预留及批预填提交均在历史中。

当前库：`build-fastllm/tools/ftllm/libfastllm_tools.so`，SHA256 `7cc73ab5dc246f7bc0b6a32afa14522219cb3fd93a5aa48f7cb0bb074d081bf5`。严格 SM75、`-j36`、`UNIT_TEST=OFF` 构建通过，Built target、error=0。

必要验收全部完成：SSD 8192 压缩矩阵 33/33 通过；16K 最终矩阵通过，历史3.940秒 GPU 零利用窗口对应 CUDA 无 kernel gap 0.374055秒、含传输 gap 0.137072秒；TP4×PP2 默认和双 stage graph 各4个完整512输出均通过，当前库 SHA 前后一致，resource_errors 为空，cleanup 无残留。证据见 [MASTER-FINAL-ACCEPTANCE-20261007-r1.md](evidence/tp4-pp2-unification-20261006/MASTER-FINAL-ACCEPTANCE-20261007-r1.md)。

额外 UNIT_TEST 22项中18通过、4项失败已如实记录；显式批预填实验开关的多模态崩溃已修复，但重启首请求复用门禁仍未通过，默认开关保持关闭。256K由用户验收，本轮未运行。

用户目标：「SSD不应该影响缓存,不应该让用户干等」。本轮按“合并到 master、构建、验收完成后等待下一步”执行；没有删除任何分支、工作区、证据或保护资产。
