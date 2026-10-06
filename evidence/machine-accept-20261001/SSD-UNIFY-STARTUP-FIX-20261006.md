# 统一版本 SSD 启动兼容修复

1. 用户目标：「SSD不应该影响缓存,不应该让用户干等」。默认前缀缓存为主，SSD 后台持久化为辅。

2. 已修复：master 提交 `08a061db`。`tools/fastllm_pytools/persistent_prefix.py:76` 显式登记十项专家缓存策略、Qwen4 mtp_min_p 及关闭态 KVMem；`:921` 在身份构造前拒绝开启稀疏 KVMem 与普通 SSD 前缀状态的组合。依据原 `llm.py::set_kvmem` 文档：稀疏模式改变注意力并关闭前缀缓存。未改变未知字段拒绝、身份计算或原两处 C++ 合并门控。

回归 `test/api/test_persistent_cache_capability.py:210` 使用真实 CLI parser、真实 execution_record 和 configure/export 路径，检查新增参数、默认 never、未知字段拒绝、非默认运行参数不改变 semantic identity；模型内容/native 构造使用替代物，无 GPU。旧错误秒级复现，修复后通过。构建同步源 Python 与 build 副本，SM75/make -j36 fastllm_tools，Built target 与 error:0 通过。修改仅 Python/测试，C++ 库 SHA 未变：`4f15c91902e973353e7f03687491f563f4d2d3db66c86a30b792f66b16c3c47e`；构建副本 persistent_prefix.py SHA：`c57070fae3f254f0f0276baf95572bdb04400800813fad9ac8f1f8c5208cdac9`。

唯一新 T1 run `unify-matrix-20261006-r2`，8192-token 页池，真实默认策略 never，固定 NCCL 保持数学路径可比。三组正常建模并完成请求，旧 12 参数启动报错消失。27 门中 23 通过、4 失败，整轮 all_pass=false。

3. 实测（请求耗时与 GPU 空闲分别报告）：

| 场景 | SSD off 耗时 | SSD on 耗时 | 全卡严格 0% busy 最长连续采样跨度 off/on |
|---|---:|---:|---:|
| 4.8K 冷请求 | 3.417 s | 3.404 s | 0.000 / 0.000 s |
| 热请求 | 0.248 s | 0.269 s | 0.000 / 0.000 s |
| RAM 再访 | 1.927 s | 0.279 s | 0.000 / 0.000 s |

重启首请求 0.348 s，cached_input_tokens=4736/4842；重启热请求 0.210 s。100ms nvidia-smi 采样仅证明本轮观测下无连续全卡零忙跨度，不能宣称真实 CUDA 时间线绝对无空隙，也不能替代历史 16K 3.940 s 的对应 Y；该 Y 未测。

真实 spill 计数：on_record_page=55808，spill_success_pages=20096，LRU 丢弃=3712，池字节峰值536870912，restore_hit_pages=1408。重启 worker 后台 prefetch 实际 warmed=2，首请求从 RAM 回填4736个物理页副本。请求前没有人工等待预热。后台写入 drain complete，durable=14 reused=1 failed=0，admitted=terminal=15，credit_balance=0、degraded=0。独立磁盘审计通过，12 live roots、158 block edges、无不可读引用。

4. 未通过/未验项目：

- 512_output_ids_equal=false：off/on 长输出不一致，从首 token 就开始不同。
- 512_repeat_ids_equal=false：on 自身重复的长输出也不同。
- restart_ids_equal=false：重启首请求与最初 off 冷请求输出不同。
- off_on_logits=false：首步 logits 最大绝对差2.2109375（门限0.02）；on 自身 logits 重复最大差0。

额外定位事实：off 最初 cold-A 输出[100669,1710]（收到。），on 初始 cold-A/hot-A/ram-A 相同；on 在完整测试后的 restart-seed 为真正冷请求（cached=0），已输出[100669]（收到）；重启 first/hot 也是[100669]。因此差异在重启前就已出现，不能仅凭失败门将它归因于磁盘装配。现有日志没有确定根因，不声称内存页/线性/DFlash 哪一块已定案。多模态首中尾和32-token双请求并发 IDs 对照通过。

未运行修复后的16K性能组；未改变两处合并自加门控；未修改冻结的 SSD 分支；没有 push、删除或改写历史。

5. 下一步：停止新的实机盲目重试，先基于归档日志与合并前后源码缩小输出/状态一致性问题，再设计有因果区分力的 T0/压缩探针。启动兼容修复已完成；SSD整体无损成品仍未完成。

证据：本目录 BUILD-UNIFY-STARTUP-FIX-20261006.log.txt、T0-UNIFY-PARSER-20261006-{before,after}.log.txt、T0-UNIFY-DEFAULT-POLICY-20261006-fix.log.txt、SSD-UNIFY-FIX-ACCEPT-20261006-r2.log.txt、SSD-UNIFY-FIX-AUDIT-20261006-r2.log.txt。原始 manifest/result/logits/GPU采样和worker日志在 SSD-UNIFY-FIX-RAW-20261006-r2/，没有复制模型或SSD payload。
