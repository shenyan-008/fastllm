# 前缀缓存日志

正常部署默认使用 `info`，无需额外参数：

```bash
ftllm server /path/to/model --prefix_cache_log_level info
```

`--prefix-cache-log-level` 是同一参数的别名。也可以设置环境变量
`FASTLLM_PREFIX_CACHE_LOG_LEVEL=info`；命令行参数优先。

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
