# 热页保留和状态复制的集中修复

用户目标：「SSD不应该影响缓存,不应该让用户干等」。SSD全程后台并行保存；GPU、RAM是热缓存，先GPU、再RAM、本地缺失才后台读SSD，请求不等盘。

## 产品修改

提交 `d255fcb4`，两个产品文件，共50行新增/67行删除：

- `src/fastllm.cpp::GetUnusedPageIndex`复用现有trie、pageTimestamp、pageRefCount，选最旧未pin叶子；`Query(pick=true)`命中后更新时间。回收内部节点时只移除该页映射，保留有独立引用的子节点。对应既有SGLang径向树叶子LRU与vLLM引用保护，未加另一套索引/页池。
- `src/models/qwen3_5.cpp::Qwen35SnapshotCopyTensor`区分普通KV页和线性状态页槽。线性页槽的`cudaData`本来就是连续state视图（`Qwen35AttachLinearSlot`），应走现有tensor复制；不能把conv/recurrent维度解释成token序列。

继承 `ff063faa`：SSD默认auto后台恢复，所有旧策略名均只排现有prefetch任务；writer全程并行，不依赖RAM不足。没有关闭缓存、强制never或新增人工预热。

## 本批验证

构建一次：`cmake -DCMAKE_CUDA_ARCHITECTURES=75 ..`，`make -j36 fastllm_tools`，日志 `[100%] Built target fastllm_tools`、error:0。库SHA256 `96d580d4150e7f72f7a8b77046b896bb5425aa39bb15fd9c83f158ae94ca48fa`。

扩展既有 `paged_spill_ownership_probe.cpp`：热页释放顺序与使用顺序不同、冷叶子应先淘汰；未pin祖先被回收时，pin子节点仍保留映射并可在祖先回填后查询。T0实测两项PASS，未加载模型或占GPU。该探针编译使用单个c++调用，主库构建仍为-j36；后续编译一律通过-j36构建入口。

T0能覆盖实际页池LRU/引用保护，不能覆盖CUDA tensor和模型输出；因此真实状态无损仍需已有8192压缩T1。该页池和corpus已在r2/r5/r4后台批次复现差异，无需147456/256000调试长跑或打满资源。

唯一新run：`build-fastllm/ssd-throughput-v4/unify-matrix-20261006-r5-hot-tiers`，按原矩阵统一验证off/on/restart、输出、logits、spill/RAM/prefetch、多模态及并发；保留原门限，失败即停止后续模型加载。新GPU窗口尚未测，历史场景 `X = Y`（X=3.940秒，新Y未知）；压缩采样不能代替最终16K。

产品尚未完成无损验收。需要目标内工作继续，无待批准事项；不push、重写历史、删除资产或修改冻结worktree。

## 唯一压缩矩阵：全通过

27/27门全过，all_pass=true。512-token off/on及自身重复一致，off/on与重复logits最大差0.0，重启输出一致。cold off/on 3.396/3.384秒，hot 0.248/0.257秒，RAM再访1.929/0.293秒，restart-first/hot 0.396/0.255秒，重启首命中4736/4842。

on_record_page=55808，spill_success_pages=20096，restore_hit_pages=1408，RAM池峰值536870912字节；SSD drain durable=12 reused=3 failed=0，重启后台prefetch warmed=2。独立审计12 roots、158 blocks，无不可读引用。

4.8K cold off/on严格全卡0%busy最长采样跨度0.106/0.000秒；hot、RAM、restart-first均0.000秒。这是100ms采样下限，不能代替16K。真正历史16K的X=3.940秒对应Y仍待最终唯一run。冻结worktree和TP5资产保留，GPU5–9本组退出后均0MiB。
