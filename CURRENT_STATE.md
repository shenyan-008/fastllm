# 当前状态：请求观测原型已构建，可靠性重构待执行（2026-10-16）

- 源码：`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015`
- 分支：`fix/pstate-accesslog-silent-20261015`
- 基点：`eff034157332565b4a9e845159bd784b908a7b9f`
- HEAD：`4308753214eb8f756c85140c2d905764692c74dd`
- 当前工作区：干净；未修改 `fastllm/master`，未推送。

## 已完成

- P-State 自轮询成功本机 `/metrics` access-log 静默修复。
- `[fastllm-event]` 原型、请求进度、终端着色器和 Python 模块增量打包修复。
- 四个功能提交和一个观测合同文档提交已经落盘。
- 新 build：`/mnt/nvme/LLM/0925/build/fastllm-master-pstate-color-progress-20261015`。
- SM75、`make -j36 fastllm_tools` 通过，`error_count=0`。
- 单测、CPU HTTP 回归和一次短实机 smoke 已通过；旧部署逐项哈希保持不变。

## 当前不能宣称完成的部分

现有 progress 原型仍存在观测口径问题：Python 把通用 `cached_input_tokens` 标成了 L1，
C++/Python/旧 Decode/DFlash 输出没有统一 request id 和全局序号，L1/L2/L3 段统计和 SSD
恢复耗时尚未形成可靠的一本账。因此当前事件只算诊断原型，不能作为用户级缓存事实。

## 唯一有效的当前合同和交接

- 观测合同：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)
- 当前交接：[`docs/request-observability-handoff-20261016.md`](docs/request-observability-handoff-20261016.md)
- 新窗口提示词：[`docs/request-observability-next-window-prompt-20261016.md`](docs/request-observability-next-window-prompt-20261016.md)
- 三层缓存存储合同：[`docs/prefix-cache-three-tier-contract.md`](docs/prefix-cache-three-tier-contract.md)

## 下一步

先实现 `off/user/debug` 观测模式门，再建立公开 request id、统一序号、按来源段统计的缓存账本，
补齐 SSD lookup/read/restore/promote 计时，统一用户 progress，最后才更新 256 色展示并做
T0/T1/一次最小实机验收。旧 build `/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014`
和旧 SSD 缓存不得覆盖。
