# 任务状态：请求观测可靠性重构待执行（2026-10-16）

## 已完成

- [x] 保留 P-State 两文件静默修复；成功本机 `/metrics` 轮询不污染 access-log。
- [x] 原生 request/cache/progress 事件原型、Python 请求 progress、终端着色器已提交。
- [x] CMake 增量构建显式打包 `request_progress.py` 和 `terminal_colorizer.py`。
- [x] 新增用户观测与三层缓存日志合同：`docs/request-observability-contract-20261016.md`。
- [x] SM75、`make -j36 fastllm_tools` 通过，构建错误为 0。
- [x] 单测、CPU HTTP 回归、短实机 smoke 通过；旧部署哈希未变。
- [x] 用户模式/ debug 模式/ 默认 off 的文档边界已写入合同和交接文档。

## 未完成，禁止提前宣称完成

- [ ] 实现 `FASTLLM_OBSERVABILITY_MODE=off|user|debug`，默认不改变 FastLLM 终端。
- [ ] 建立公开 request id 与原生 handle 的稳定映射。
- [ ] 建立统一事件序号和单写入通道，消除 C++/Python/旧 Decode/DFlash 混流。
- [ ] 把缓存恢复改为按段记录 `source_tier/promoted_to/effective_reused_tokens`，禁止 L1/L2/L3 重复计数。
- [ ] 真实测量 SSD lookup/read/restore/promote 的耗时、MiB/s 和 tokens/s；未知字段不打印 0。
- [ ] 将 Python 的通用 `cached_input_tokens` 从 `l1_reused_tokens` 中纠正出来。
- [ ] 只在可靠性门通过后启用用户级 L1/L2/L3/SSD 命中展示和 256 色细分。
- [ ] T0 覆盖 L1-only/L2-only/L3-only/L1+L2 分段/MISS/慢 SSD/恢复失败；再做压缩 T1 和一次最小实机验收。

## 保护边界

不得修改 `fastllm/master`，不得 reset/clean，不能覆盖
`/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014`，构建只进
`/mnt/nvme/LLM/0925/build`，日志只进 `/mnt/nvme/LLM/0925/logs`，实机输入只来自
`/mnt/nvme/LLM/0925/测试`，SSD 只使用 `/mnt/nvme/LLM/0925/SSD`。
