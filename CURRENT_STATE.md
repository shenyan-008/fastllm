> **2026-10-25 当前PAUSED转向：** 唯一当前交接为[项目根 AGENT_HANDOFF.md](../AGENT_HANDOFF.md)，同级NEXT_WINDOW_PROMPT要求先只读接手。最新批准仅文档，不启动实验、测试、构建、GPU、HTTP或服务操作；旧heartbeat、旧gate/批准不解除暂停。本文件下方原文完整保留，旧“当前/唯一/可继续”只按原日期解释，B21旧指标不等于当前S04验收。全部错误/原因/成果/最小纠正从该入口醒目链接；技术方案仍是原S04唯一v2，不新建第二方案。

---

# 当前状态：新窗口已追加观测实现，指定 build 与 user 模式待验收（2026-10-16）

- 源码：`/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015`
- 分支：`fix/pstate-accesslog-silent-20261015`
- 基点：`eff034157332565b4a9e845159bd784b908a7b9f`
- HEAD：`4ce755fe`
- 当前工作区：干净；未修改 `fastllm/master`，未推送。

## 已完成

- P-State 自轮询成功本机 `/metrics` access-log 静默修复。
- `[fastllm-event]` 原型、请求进度、终端着色器和 Python 模块增量打包修复。
- 四个功能提交和一个观测合同文档提交已经落盘。
- 新 build：`/mnt/nvme/LLM/0925/build/request-observability-20261016`。
- SM75、`make -j36 fastllm_tools` 通过，`error_count=0`。
- 单测、CPU HTTP 回归和一次短实机 smoke 已通过；旧部署逐项哈希保持不变。

## 当前不能宣称完成的部分

现有 progress 原型仍存在观测口径问题：Python 把通用 `cached_input_tokens` 标成了 L1，
C++/Python/旧 Decode/DFlash 输出没有统一 request id 和全局序号，L1/L2/L3 段统计和 SSD
恢复耗时尚未形成可靠的一本账。因此当前事件只算诊断原型，不能作为用户级缓存事实。

## 唯一有效的当前合同和交接

- 最终合同：[`docs/request-observability-final-contract-20261016.md`](docs/request-observability-final-contract-20261016.md)

- 观测合同：[`docs/request-observability-contract-20261016.md`](docs/request-observability-contract-20261016.md)
- 当前交接：[`docs/request-observability-handoff-20261016.md`](docs/request-observability-handoff-20261016.md)
- 新窗口提示词：[`docs/request-observability-next-window-prompt-20261016.md`](docs/request-observability-next-window-prompt-20261016.md)
- 三层缓存存储合同：[`docs/prefix-cache-three-tier-contract.md`](docs/prefix-cache-three-tier-contract.md)

## 下一步

先在指定 build 验证已追加的 `off/user/debug`、公开 request id、统一序号和缓存账本，修正 fallback/event 缺口，
再验证 SSD lookup/read/restore/promote 计时、用户 progress 和 256 色展示，并做
T0/T1/一次最小实机验收。旧 build `/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014`
和旧 SSD 缓存不得覆盖。
