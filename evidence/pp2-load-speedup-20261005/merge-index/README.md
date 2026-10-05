# 权重合并规则索引：离线红/绿与真实名称对照

本目录验证 `include/utils/weight_merge_index.h` 的行为与纯 CPU 性能。测试期间该头文件尚未
由引擎包含，本目录结果不能代表模型已经提速。只新增该头、
`test/basic/test_weight_merge_index.cpp` 和本目录证据；没有修改正在构建/加载的引擎源码。

## 行为契约与结果

索引返回完整名称对应的规则编号列表；列表按原 `weightMergeRules` vector 顺序排列，
完全未知或只有前缀近似的名称返回空。keys 是 `string_view`，直接借用原
`allInputs` set 节点的字符串，不复制名称载荷，不解析专家或层编号。

规则和字符串必须在索引使用期间保持存活和不变。动态修改应先 clear/destroy 索引、再改变
规则、然后 rebuild；禁止调用保存了已销毁 owner 字符串的旧索引。builder 删除 rvalue
重载，阻止从临时规则容器构造借用索引。

TDD 先以空 builder 实现编译测试，`red-build.log` 显示编译成功；`red-test.log` 的
`FAIL: Full-scan/index mismatch.` 和 `red-result.json` 的退出码 1 是预期红测试证据。
补齐 builder 后 `green-test.log` 显示以下行为通过：多规则共享输入顺序、空 rules/空字符串、
unknown、严格前缀拒绝、key 的地址与原 set 字符串一致、修改后 rebuild 清掉旧键。
原空实现保留在 `red-header.h`。
`temporary-owner-negative.log/json` 还记录了从临时 vector 构造借用索引被 C++ 编译器以
deleted overload 拒绝的负面契约，防止临时 owner 导致悬垂 key。

## 真实模型来源

模型只读：`/mnt/nvme/Qwen/Qwen3.8-Flash-Next-NVFP4`。`corpus.json` 记录真实
config/index 的 SHA256 及名称清单 SHA256。原索引共有 296475 名称，抽取其中以
`.weight` 结尾的 75047 个原始权重名称并排序，全部记录在 `checkpoint-weight-names.txt`。
这不是原索引的全部名称，量化尺度等非 `.weight` 名称没有混入这个性能样本。

按 `src/models/qwen4_exp.cpp:65`、`:3544-3604` 的实际命名规则重建 48 个主层加 MTP
层的规则，每层 shared expert + 512 routed expert，共 `49×513=25137` 条规则、
50274 个独立输入 key。主层前缀严格为 `model.language_model.`，MTP 前缀严格为
`mtp.layers.0.mlp.`。真实模型 MTP 专家使用 packed tensor，原索引里独立的 MTP routed
`gate_proj.weight` 为 0 个；不能把按代码生成的 MTP 规则输入误称为原文件的独立张量。

## 实测（纯 CPU）

`checkpoint-bench.log` 对全部 75047 名称执行原先 `allInputs.find(name)` 逐规则完整扫描，
再查询索引并逐一比较规则编号列表。结果：

| 指标 | 实测 |
|---|---:|
| 旧完整扫描 | 25820663 us |
| 索引构建 | 9579 us |
| 索引查询 + 列表比较 | 10595 us |
| 名称差异 | **0** |
| 匹配列表 checksum | 606415250 |
| 索引构建前 RSS | 20776 KiB |
| 索引构建后 RSS | 25972 KiB |
| 索引 RSS 增量 | **5196 KiB** |

为把编译器内存和 probe 分开，另用 `--memory` 只重建同规模索引、不重复旧全扫描。
`memory-only.log`：构建 12198 us、RSS 20816 → 26012 KiB，增量仍为 5196 KiB；
benchmark 自身读取的 `VmHWM=26012 KiB`，不含 g++。旧 `checkpoint-bench.json` 中
`child_peak_rss_kib=133144` 统计包含编译器，明确不能当索引测试进程峰值。

## 重放与接线前提

在本目录运行：

```bash
make -j36 all
./test_weight_merge_index
./test_weight_merge_index --bench checkpoint-weight-names.txt 48 512
./test_weight_merge_index --memory checkpoint-weight-names.txt 48 512
```

只使用系统 g++、纯 C++17，不链接 CUDA、不安装依赖、不改 CMake cache。
未来引擎可用 `const auto index = BuildWeightMergeIndex(model->weightMergeRules)` 并在名称查询时
只遍历 `FindWeightMergeRules(index, weightName)` 返回的规则编号；对匹配规则本身的原逻辑和
顺序必须完整保留。先核对 owner 生命周期，再由 root 接入并跑新的真实部署速度与输出
验收；离线 25.821 秒扫描耗时不能直接当成端到端可节省的时间。
