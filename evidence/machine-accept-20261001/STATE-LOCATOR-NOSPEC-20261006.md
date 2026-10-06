# 8192 T1 因果对照：关闭 speculative

用户目标：「SSD不应该影响缓存,不应该让用户干等」。SSD 始终后台保存；GPU、RAM 是热缓存；缺失时后台读盘，请求不等 SSD。

## 跑前判定

T0 store 探针不执行真实 CUDA KV、TP 线性状态、DFlash 草稿状态和 speculative commit，不能验证当前重复生成差异。r2/r5 已在 8192-token 页池、A/B 各 4842-token 的短序列上复现，因此用相同 corpus 和配置做 T1 可以提前复现；不需要 147456/256000 长跑或打满资源。

唯一干预为通过已有 `--speculative_algorithm off` 关闭 DFlash/MTP。保留前缀缓存、SSD 默认策略、L2 默认开启顺序、GPU 5–9、8192 页池。请求严格为 cold A、hot A、B、A 回填、quality 两次（各 512 token）。不额外 cold 预热、不插入 logits 请求、不在请求间等落盘/预热。排空仅发生在最后一条请求之后。

基准 HEAD：`4312d21e`。产品库保持交接 SHA256 `4f15c91902e973353e7f03687491f563f4d2d3db66c86a30b792f66b16c3c47e`。当前只扩展 `evidence/tools/qwen35_cache_state_probe.py`，没有产品修复。

新 run：`build-fastllm/ssd-throughput-v4/state-locator-20261006-r6-nospec`，只运行一次。命令：

```bash
/home/sy/miniconda3/envs/fastllm5/bin/python -B evidence/tools/qwen35_cache_state_probe.py --run-dir build-fastllm/ssd-throughput-v4/state-locator-20261006-r6-nospec --direct-first --output-tokens 512 --disable-speculative
```

如果重复一致，优先追查 DFlash/MTP 保存、恢复、commit；如果仍不同，则继续查全注意力页/线性状态/请求状态。关闭 speculative 只用于定位，不是产品修复或交付配置。

GPU 空闲窗口本轮不测，`X = Y`。历史 X=3.940 秒的对应新 Y 尚未测；本轮不能回答性能改善量。尚未验收无损成品、重启和真实 16K。所有目标相关行动已有授权；无待批准事项。

## 实测结果

`direct_repeat_equal=true`，两条 quality 均为 512 token；`pool_tokens=8192`，speculative 算法为空、mtp=0，未做 cold control。cold/hot/B/RAM A 分别为 2.903/0.601/2.833/0.610 秒；两次 quality 为 12.812/12.813 秒。

真实路径计数：`on_record_page=16384`，`spill_success_pages=8192`，`restore_hit_pages=768`，RAM 池峰值268435456字节，队列丢弃0；`spill restore: tokens=4096 copies=768 background=0`。SSD排空 `durable=4 failed=0 degraded=0`。

此轮支持优先审查 DFlash 路径，但关闭 speculative 也切换了调度器，命中长度由4736变为4096；不能据此宣称设备遗漏就是唯一根因。产品仍需在 DFlash 开启的统一矩阵中验证。原始结果/manifest/worker日志已归档至 `STATE-LOCATOR-RAW-20261006-r6-nospec/`。
