# 合并输出节点稳定性：独立 TDD 证据

本目录只验证新 helper，不包含引擎，不修改 `src/model.cpp`、Qwen4 模型文件或计时头。

## Helper 契约

`include/utils/weight_load_group_nodes.h` 提供三个模板函数：

- `PrepareMergeOutputNodes(weights, rules, index, groupNames)`：用 exact input-name index
  找到当前 group 的 rule 编号，只 `emplace` 这些 rule 的 output；已存在节点及 payload 不覆盖，
  不使用 `operator[]`。
- `ReleaseMergedInputs(weights, inputs, pending)`：通过 `find` 找输入节点，立即调用
  `FreeSpace()` 释放 payload，并把名字加入 pending 集合；节点 metadata 暂留。
- `EraseConsumedWeightNodes(weights, pending)`：在所有 group worker join 后擦除 pending 节点。

这样 worker 阶段只读已存在的 map 节点，输出节点在启动 worker 前建立；pending 不需要新的
互斥锁，只能在现有 loader 锁下登记，join 后再统一 erase。调用方必须在同一个锁保护下
执行输入释放和 pending 登记，并在下一组 callback 前 drain。

## TDD 结果

`red-header.h` 是空 helper 初始版本。`red-build.log` 编译成功；`red-contract.log` 退出码
1，明确报 `Current-group merged output was not prepared.`。

在空 helper 版本，`legacy-structure.log` 也以退出码 1 报告：旧 worker 直接插入输出节点
会改变 map size/bucket 结构。这是结构契约红证据，模拟并发读写期间不允许容器结构变化。

补齐 helper 后，`green-contract.log`：

```text
contract=PASS map_structure=STABLE payload_release=IMMEDIATE erased_after_join=PASS mtp=PASS
```

测试覆盖：当前 group 与其他 group 隔离、重复预声明不覆盖 payload、worker 期间 bucket 数和
reader 节点地址稳定、输入 payload 立即释放但 metadata 仍在、join 后统一擦除，以及 MTP
gateup/down 两个已预声明节点只释放 payload 不改变结构。
`ordered-green-contract.log/json` 另外验证两个独立规则依原顺序输出 `oaob`，内容仍为
`A/B`；这覆盖 Qwen4 实际每个 input 只属于一个合并规则的组织方式。若未来引擎使用共享输入
的多个实际合并规则，输入释放需要引用计数，不能直接沿用当前逐规则释放 helper；本轮接入
只限定 Qwen4 streaming group，不改其他模型。

## TSan 限制

`make -j36 tsan` 成功编译 `legacy_tsan`；运行结果是退出码 66、
`FATAL: ThreadSanitizer: unexpected memory mapping ...`。这是当前运行环境的 TSan 运行时
限制，已原样保存于 `legacy-tsan.log` 和 `red-results.json`，不能宣称拿到 TSan race 报告。
因此本目录只把结构契约红测试作为明确证据。

## 重放

```bash
make -j36 all
./test_weight_load_group_nodes
./test_weight_load_group_nodes --legacy-structure   # 预期退出 1，证明旧结构写入契约失败
```

引擎接入后必须保持：Qwen4 streaming group 在 `OnWeightLoadGroupStarted` 前预声明当前
group output；worker 只用 `find/at` 读取；`OnWeightLoaded` 持原 loader lock 调用
`ReleaseMergedInputs`；worker join 后、`OnWeightLoadGroupFinished` 前调用 drain。其他模型
保持原扫描和原 erase 路径。

## 最新接入位点只读复核

2026-10-05 root 最新工作区：

- `src/model.cpp:4988-4990` 的冻结条件是 Qwen4 完整名索引 + streaming serial callback。
  `:5712-5716` 在 serial group callback/worker 启动前准备当前组 output，`:5733-5736`
  在 join 后、结束 callback 前 drain。parallel 路径 `:5742-5751` 也先准备 output，
  `:5764-5767` 在 join 后 drain。
- `model.cpp:5634-5643` 在原 `locker` 持锁期间、输出 `OnWeightLoaded` 后立即释放输入
  payload 和登记 pending；`:5644-5647` 的原 erase 只留给非冻结路径。
- `qwen4_exp.cpp:1796-1801` 在 MTP packed group 预声明每专家 gateup/down 两个节点；
  `:1938-1939` 和 `:1962` 的 Consume/FreeSpace 用 `at`，没有原来的插入型 `[]`。
- 普通输入节点早已由 `model.cpp:4874-4958` 的准备阶段建立；rule output 全部经 exact
  input 索引和当前组名称集合预建，不遗漏命中的 shared expert/routed expert gateup。
  Qwen4 回调只会使用活 payload 或 disk metadata；join 后 drain 放在 callback 前保持
  原缺失输入节点的行为。未新增 GPU buffer。

以上是源码核验，不替代接入后真实预算/RSS/速度和三请求功能验收。
