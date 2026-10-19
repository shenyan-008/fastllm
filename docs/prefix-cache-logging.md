# 前缀缓存日志

正常部署默认使用 `info`，无需额外参数：

```bash
ftllm server /path/to/model --prefix_cache_log_level info
```

`--prefix-cache-log-level` 是同一参数的别名。也可以设置环境变量
`FASTLLM_PREFIX_CACHE_LOG_LEVEL=info`；命令行参数优先。

## 与请求观测模式分开

`FASTLLM_PREFIX_CACHE_LOG_LEVEL` 只控制缓存内部日志；它不决定用户请求观测是否开启。
请求观测使用独立模式：

```text
FASTLLM_OBSERVABILITY_MODE=off    # 默认，保持既有 FastLLM 终端输出
FASTLLM_OBSERVABILITY_MODE=user   # 部署时显示统一请求/缓存/速度事件
FASTLLM_OBSERVABILITY_MODE=debug  # 详细诊断写入 debug 日志
```

默认模式不产生新的 `[fastllm-event]` progress/cache 用户事件，也不自动启动终端着色器。
`user` 模式只显示经过可靠性合同确认的缓存来源、有效复用 token、SSD 读取/恢复速度、预填充、
首 token、输出、完成和错误。`debug` 模式才显示 DFlash 接受率、scheduler 状态、页池和逐阶段
SSD tracing。无论模式如何，`server.log` 都保持纯文本、无 ANSI。

在 L1/L2/L3 来源和恢复耗时完成可靠性验收之前，不能把通用的
`cached_input_tokens` 标成 L1 命中，也不能把未知耗时打印成 `0`。

| 级别 | 输出 |
| --- | --- |
| `info`（默认） | 简洁的缓存配置、启动预取完成、实际复用结果和未命中提示 |
| `debug` | 上述状态，以及快照、排队、提交、读写耗时和内部统计 |
| `off` | 关闭普通缓存日志；警告和错误仍然显示 |

`enqueue`、`snapshot recorded`、`commit-submitted`、`v4-durable`、
`export-profile`、`store-profile`、`v4-journal`、`v4-store-cum`、
`ssd-watermark`、`read-profile` 和 `import-profile` 只在 `debug` 下显示。
正常部署不会为每个检查点输出明细，也不会在缓存线程空闲时重复输出统计。
需要空闲 spill 统计时，另外设置 `FASTLLM_PREFIX_CACHE_SPILL_STATS=1`，
同时选择 `debug`。已有的捕获、自检和加载 tracing 开关也只在 `debug` 下输出。

`info` 的命中提示在 GPU 真正采纳缓存之后输出；后台预取完成仅表示缓存准备完毕，
不表示请求已经复用了缓存。检查点提交和持久化明细仅用于调试，不作为每次请求的普通日志。

这个参数只控制日志，不改变检查点间隔、缓存身份、读写顺序、配额、超时或校验行为。
日志级别在启动时确定，需要重新启动进程才能更改。
此参数不控制 Uvicorn、请求日志或模型 warmup 的其他输出；结构化启动进度继续由
`--startup-progress off|ndjson` 独立控制。
