# 任务状态：新窗口实现已追加，指定 build/user 模式待验收（2026-10-16）

## 最终合同

- [`docs/request-observability-final-contract-20261016.md`](docs/request-observability-final-contract-20261016.md)：raw timeline 不可过滤，加载阶段原样，user 只做投影，debug 保存原始底层数据。

## 已完成

- [x] 保留 P-State 两文件静默修复；成功本机 `/metrics` 轮询不污染 access-log。
- [x] 原生 request/cache/progress 事件原型、Python 请求 progress、终端着色器已提交。
- [x] CMake 增量构建显式打包 `request_progress.py` 和 `terminal_colorizer.py`。
- [x] 新增用户观测与三层缓存日志合同：`docs/request-observability-contract-20261016.md`。
- [x] SM75、`make -j36 fastllm_tools` 通过，构建错误为 0。
- [x] 单测、CPU HTTP 回归、短实机 smoke 通过；旧部署哈希未变。
- [x] 用户模式/ debug 模式/ 默认 off 的文档边界已写入合同和交接文档。

## 未完成，禁止提前宣称完成

- [x] 新窗口已追加 `FASTLLM_OBSERVABILITY_MODE=off|user|debug` 代码门；[ ] 指定 build 和运行行为尚未验收。
- [x] 新窗口已追加公开 request id 与原生 handle 映射；[ ] 尚未在指定 build/runtime 证实。
- [x] 新窗口已追加序号/用户过滤；[ ] stdout/stderr 和旧日志混入仍需现场审计。
- [x] 新窗口已追加缓存段 API；[ ] fallback 分支完整性和真实层级仍需 T0/T1 验证。
- [ ] 真实测量 SSD lookup/read/restore/promote 的耗时、MiB/s 和 tokens/s；未知字段不打印 0。
- [ ] 将 Python 的通用 `cached_input_tokens` 从 `l1_reused_tokens` 中纠正出来。
- [ ] 通过可靠性门后才启用用户级 L1/L2/L3/SSD 命中展示和 256 色细分。
- [ ] T0 覆盖 L1-only/L2-only/L3-only/L1+L2 分段/MISS/慢 SSD/恢复失败；再做压缩 T1 和一次最小实机验收。

## 保护边界

不得修改 `fastllm/master`，不得 reset/clean，不能覆盖
`/mnt/nvme/LLM/0925/build/fastllm-master-pstate-20261014`，构建只进
`/mnt/nvme/LLM/0925/build`，日志只进 `/mnt/nvme/LLM/0925/logs`，实机输入只来自
`/mnt/nvme/LLM/0925/测试`，SSD 只使用 `/mnt/nvme/LLM/0925/SSD`。
