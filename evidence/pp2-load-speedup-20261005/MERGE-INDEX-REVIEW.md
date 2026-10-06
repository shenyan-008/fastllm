# Qwen4 权重合并索引只读审查

审查对象是当前工作树的 `include/utils/weight_merge_index.h`、`src/model.cpp` 接线，以及已有的 `test/basic/test_weight_merge_index.cpp`。本次没有启动服务、没有重编、没有接触外部 GPU 进程。

## 结论

当前索引接线未发现明确的合并语义、共享输入顺序或锁使用错误。Qwen4 实际轮次 `merge-index16-20261005-a1` 已完整通过蛇、短算术和长输入验收；这只能证明本轮实际加载和输出，没有替代对所有模型类型的静态审查。

## 生命周期和范围

- [src/models/qwen4_exp.cpp](/mnt/nvme/LLM/0925/fastllm-tp5-pp2/src/models/qwen4_exp.cpp:3239) 将 `model_struct` 固定为 `qwen4_exp`；因此 [src/model.cpp](/mnt/nvme/LLM/0925/fastllm-tp5-pp2/src/model.cpp:4984) 的索引开关只覆盖目标模型，其他模型仍走原来的全规则扫描。
- Qwen4 的规则在 `InitParams` 中建立（`qwen4_exp.cpp:3550-3604`）。`OnWeightsCreated`（`qwen4_exp.cpp:1759-1765`）只准备 TP 状态，没有修改 `weightMergeRules`。索引在该回调之后、启动加载线程之前建立（`model.cpp:4980-4986`）。
- 索引键是 `std::string_view`，借用 `WeightMergeRule::allInputs` 的 `std::set<std::string>` 节点。加载期间没有对规则容器或 `allInputs` 做插入、清空、移动或改写；规则对象和其字符串所有者一直存活到加载循环结束。头文件明确记录了这一前提，并删除了从临时规则容器构造索引的右值重载。
- Qwen4 的 `OnWeightLoaded` 只读遍历规则（`qwen4_exp.cpp:3778-3779`）。当前接线没有在索引建立后改变规则所有者。

## 合并语义对照

- 每个 `allInputs` 名称映射到原 `weightMergeRules` vector 的规则编号；构建循环按规则编号递增，重复共享输入保持原 vector 顺序。
- [src/model.cpp](/mnt/nvme/LLM/0925/fastllm-tp5-pp2/src/model.cpp:5486) 先按当前权重名查索引，再对返回规则执行原来的 `allInputs.find(weightName)` guard、`needMerge` 设置、完成集检查、dtype/shape检查和原 `rule.rules` 合并代码。
- 将当前合并块去除计时器和索引选择代码后，与 HEAD 的合并块做空白归一化对照，结果完全一致；原锁/解锁调用数也保持一致（旧块 `locker.lock=5/unlock=6`，新块 `timedLoaderLock=5/unlock=6`）。
- 离线契约测试覆盖空名、未知名、严格前缀、共享输入和规则重建；共享输入返回顺序为 `[0,1,2,4]`，全扫描与索引结果差异为0。测试说明和数字见 [merge-index/README.md](/mnt/nvme/LLM/0925/fastllm-tp5-pp2/evidence/pp2-load-speedup-20261005/merge-index/README.md)。

## 实测证据

`merge-index16-20261005-a1/report.json` 为 `PASS`：

- ready `137059 ms`，load `124434 ms`；
- 蛇输出与 `snake/fix-verify` 逐 UTF-8 字节一致，usage `17/529/512`，`finish_reason=length`；
- 短算术输出 `391`；
- 长输入输出与 `arena64-20261005-r1` reference 逐 UTF-8 字节一致，输入 `8000` token，输出 usage `8000/8012/12`，中文标记正确；
- 主机预算峰值 `1481068544 B`，Swap `0`，无外部 GPU PID、无采样错误、无 CUDA/加载错误；
- 服务 maps 指向本项目目标库，启动前后库 SHA 均为 `fe1ec511...`；清理记录仅向本轮已核验 PID 发出 SIGTERM，剩余 PID 为0。

## 仍需保持的约束

索引键不是拥有型字符串；以后若在索引存活期间修改、替换或清空 `weightMergeRules` 或其中的 `allInputs`，必须先销毁/清空索引再修改并重建。当前源码生命周期满足该约束。当前 GPU0/1 已有外部 Comfy/Ray 计算进程（只读观察到），后续实测必须继续等待门禁，不能据此停止外部进程。
