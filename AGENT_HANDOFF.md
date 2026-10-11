# 当前接手入口（2026-10-11 r3）

当前唯一有效的三层缓存接手文档是
[docs/prefix-cache-three-tier-handoff-20261011-r3.md](docs/prefix-cache-three-tier-handoff-20261011-r3.md)，
新窗口提示词是
[docs/prefix-cache-three-tier-next-window-prompt-20261011.md](docs/prefix-cache-three-tier-next-window-prompt-20261011.md)。
本轮已经把当前工作区的产品修复、T1 夹具和接手文档合并到 `master`；旧 index 中的历史暂存内容和
evidence 删除标记没有整批提交。当前库核心三层 T1/T0 已有证据，但正式 T2 失败且真正 vLLM 式多并发仍未验证，
因此不能把项目写成最终完成。

本轮三层缓存产品源码冻结 `69160d4d`，回归夹具修复冻结 `f6dfcd42`；六目标构建退出码 0，五项 T0 完整通过，T1 尚未启动。当前证据、失败历史、同步指纹和剩余执行步骤以 [2026-10-10 接手状态](docs/prefix-cache-three-tier-handoff-20261010.md) 为准；[新窗口提示词](docs/prefix-cache-three-tier-next-window-prompt-20261010.md) 可直接使用。下文 2026-10-07/09 记录为历史，不能当作三层合同的新库验收。

# fastllm/master 最终交接（2026-10-07）

唯一源码基准：`/mnt/nvme/LLM/0925/fastllm` 的 `master`。最终归档 HEAD `a05cb75b13a30eccedd2d798c2482f220107fb8a`；产品源码 HEAD `87e8516264abdb001df9110af3e467da67962d63`；产品修复提交 `87e85162`；父提交 `0b0a80bf`。全部本地分支 tip 均已合入 master，SSD、官方 GGUF、纯 TP、排空关闭、Flash-Next TP/PP/MTP/graph、草稿卡预留及批预填提交均在历史中。

当前库：`build-fastllm/tools/ftllm/libfastllm_tools.so`，SHA256 `7cc73ab5dc246f7bc0b6a32afa14522219cb3fd93a5aa48f7cb0bb074d081bf5`。严格 SM75、`-j36`、`UNIT_TEST=OFF` 构建通过，Built target、error=0。

必要验收全部完成：SSD 8192 压缩矩阵 33/33 通过；16K 最终矩阵通过，历史3.940秒 GPU 零利用窗口对应 CUDA 无 kernel gap 0.374055秒、含传输 gap 0.137072秒；TP4×PP2 默认和双 stage graph 各4个完整512输出均通过，当前库 SHA 前后一致，resource_errors 为空，cleanup 无残留。证据见 [MASTER-FINAL-ACCEPTANCE-20261007-r1.md](evidence/tp4-pp2-unification-20261006/MASTER-FINAL-ACCEPTANCE-20261007-r1.md)。

额外 UNIT_TEST 22项中18通过、4项失败已如实记录；显式批预填实验开关的多模态崩溃已修复，但重启首请求复用门禁仍未通过，默认开关保持关闭。256K由用户验收，本轮未运行。

用户目标：「SSD不应该影响缓存,不应该让用户干等」。本轮按“合并到 master、构建、验收完成后等待下一步”执行；没有删除任何分支、工作区、证据或保护资产。

# 2026-10-09 本地接手后的产品合同补充

本补充以当前用户实时指令为准；旧的 2026-10-07 验收记录不代表下面的三层合同已经实现。
完整方案见 `docs/prefix-cache-three-tier-implementation-plan-20261009.md`，合同见
`docs/prefix-cache-three-tier-contract.md`，交接见 `docs/prefix-cache-three-tier-handoff-20261009.md`。

- L1 GPU 和 L2 主机内存是互斥的运行时扩容：L1 有压力先把旧页迁移到 L2，L1+L2 都满才淘汰 L2 旧页。
- L2 被淘汰的页必须已有 SSD durable 副本；再次需要时 SSD 直接恢复到 L1，不经过 L2。
- SSD 只保存完整、连续、页对齐的输入前缀，不保存生成 token；临时 SSD I/O buffer 不属于 L2。
- 正常路径优先提升 D2H、哈希、打包、对象写入和提交的后台吞吐，目标是持久化延迟接近实时；容量错误是过载/故障/无安全回收页的兜底。
- SSD 配额满时按最早提交顺序 FIFO 淘汰安全可回收的存活检查点：追加 v4 `ERASE` 撤销可见性，之后由 Compact 按可达对象回收物理字节。不使用 TTL，也不永久保留最长检查点。
- 读写在途、引用保护和唯一可恢复副本必须跳过；`roots.live=0` 不能冒充物理空间已经释放。
- 本轮只落盘文档，未修改产品源码、未构建、未连接服务器；后续仍须先在本地完成全部源码变更，再统一同步服务器。
