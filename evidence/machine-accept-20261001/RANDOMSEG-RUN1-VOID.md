# 随机分段验收 第一轮（random-seg-r1，2026-10-01 23:01–23:2x）：**按用户指令停止，作废**

## 为什么停
用户指令"立刻马上修复重跑"。停止原因是我脚本的等待口径与源码语义不匹配：
脚本等"v4-durable 行数 ≥ commit-submitted 数"，而去重命中的检查点按设计不打印 durable 行
（`src/utils/disk_prefix_cache.cpp:2539-2541`、判据 `:2623`；日志语义见
`src/models/qwen3_5_persistent.inc:1518-1522`），条件永不可满足 ⇒ 每阶段空转满 180 秒。
**这是脚本 bug，不是产品缺陷。**

## 已产出且保留的现场（未删除）
`build-rewrite/ssd-throughput-v4/random-seg-20261001/random-seg-r1/`
- lane A 16 条（a-01..a-16.json）、lane C 3 条（c-01..c-03.json）、lane B 3 条（b-01..b-03.json）
- manifest.json、server.log、cache/、audit 未做（停止时未走到）

## 已知实机结果（供参考）
- lane C 三条并发随机长度：10344 / 48553 / 62381 token，均返回 200。
- lane B 随机分段累积（真实命中证据）：b-01 实际 7496（命中 0）→ b-02 累积 12236（**命中 6144**）
  → b-03 累积 16053（**命中 10240**）⇒ 多轮累积的前缀复用确实生效。
- 跳过写入 7 次，全部 `reason=v4_record_payload_bounds`（v4 单条记录载荷硬上限 16 MiB，
  `include/utils/disk_prefix_format_v4.h:30`；超限即拒写 `src/utils/disk_prefix_format_v4.cpp:714`）。
