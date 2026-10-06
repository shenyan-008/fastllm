# fastllm/master 最终合并与验收（2026-10-07）

当前仓库分支 `master`，最终归档 HEAD `a05cb75b13a30eccedd2d798c2482f220107fb8a`；产品源码/修复提交 `87e8516264abdb001df9110af3e467da67962d63`，父提交 `0b0a80bf`。全部本地分支 tip 均为 master 祖先；没有未解决 Git index 冲突或产品源码冲突标记。

## 构建

- `cmake -DUNIT_TEST=OFF -DCMAKE_CUDA_ARCHITECTURES=75 ..`
- `make -j36 fastllm_tools`
- `[100%] Built target fastllm_tools`，`error:` 0，最终库 SHA256 `7cc73ab5dc246f7bc0b6a32afa14522219cb3fd93a5aa48f7cb0bb074d081bf5`。

## 必要运行验收

- SSD 8192-token 压缩矩阵：`master-postmerge-ssd-t1-20261007-r3`，33 个门禁全部通过。覆盖 SSD off/on/restart、后台落盘、RAM spill/restore、SSD 读回、重启 prefetch、多模态首/中/尾、并发、512 输出和 logits。
- SSD 16K 最终矩阵：`master-postmerge-ssd-final16k-20261007-r1`，全部门禁通过；16000 token 命中，重启首请求命中。历史 GPU 严格零利用窗口 3.940 秒；当前 CUDA 时间线最大无 kernel gap 0.374055 秒，含传输最大 gap 0.137072 秒；100ms 采样重启首请求最长零 busy 0.107750 秒。采样只覆盖 GPU 5–8，CUDA 时间线是主要窗口证据。
- TP4×PP2 默认：`gpu-master-default-20261007-r1`，4 个完整512输出通过，原生 token/text/usage/finish 与历史基线一致。
- TP4×PP2 双 stage graph：`gpu-master-graph-20261007-r1`，4 个完整512输出通过，原生 token/text/usage/finish 与历史基线一致；resource_errors 为空，清理无残留。

## 已知未通过项

额外 UNIT_TEST 批次 22 项中 18 通过、4 未通过：`disk_prefix_cache` 的既有 packedReadReuse 断言、`qwen4_stage1_commit` 的测试 CUDA 可见设备配置错误、`qwen35_mtp_tp_wide` TP hidden mismatch、`qwen35_dflash_batch_snapshots` 超时。它们已保留原始日志，未修改测试门禁。

显式实验开关 `FASTLLM_QWEN35_BATCH_PREFILL=1` 的压缩矩阵已验证多模态崩溃修复，但重启首请求未满足 chunked snapshot 首次复用门禁；该开关默认关闭，不能宣称实验路径全通过。

## 分支/工作区

全部本地分支已合入 master；`fastllm-ab-ref`、冻结 `fastllm-ssd-rewrite`、TP4 来源工作区均无 tracked dirty。`fastllm-tp5-pp2` 仍有 `EXPERIENCE.md` 未提交修改和 2679 个未跟踪文件；其代码 tip 已是 master 祖先。工作区删除未执行，保护资产和所有证据保留，等待用户下一步指令。

用户目标：「SSD不应该影响缓存,不应该让用户干等」。本次目标是统一合并、构建和验收，已完成；256K 未运行，按用户安排由用户验收。
