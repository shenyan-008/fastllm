# 采集证据台账（自动生成，随批次追加）

生成时间：2026-09-29 13:47:00
运行根目录：`/mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4`（raw 缓存目录体积大，**留在磁盘上不删**；仅元数据/日志入 git）

| tag | 轮次 | 归档文件数 | raw 缓存目录 |
|---|---|---|---|
| ab-inline-r1 | 1 | 8 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-inline-r1 |
| ab-inline-r2 | 1 | 8 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-inline-r2 |
| ab-inline-r3 | 1 | 8 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-inline-r3 |
| ab-pool1-r1 | 1 | 8 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-pool1-r1 |
| ab-pool1-r2 | 1 | 8 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-pool1-r2 |
| ab-pool1-r3 | 1 | 8 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-pool1-r3 |
| ab-pool4-r1 | 1 | 8 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-pool4-r1 |
| ab-pool4-r2 | 1 | 8 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-pool4-r2 |
| ab-pool4-r3 | 1 | 8 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-pool4-r3 |
| diag-actor-inner | 3 | 17 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-actor-inner |
| diag-actor-split | 3 | 17 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-actor-split |
| diag-hashpool | 3 | 17 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-hashpool |
| diag-locate-1088 | 3 | 17 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-locate-1088 |
| diag-store-split | 3 | 17 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-store-split |
| diag-v4-cum | 3 | 17 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-v4-cum |
| full-16k32k | 1 | 3 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/full-16k32k |
| m-interval4096 | 1 | 7 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/m-interval4096 |
| m-longgen | 1 | 3 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/m-longgen |
| pack-serial4 | 2 | 9 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/pack-serial4 |
| pack2-parallel | 1 | 8 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/pack2-parallel |
| pack2-serial | 1 | 8 | /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/pack2-serial |

## 关键原始路径

- `ab-inline-r1`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-inline-r1（summary 条目 2）
- `ab-inline-r2`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-inline-r2（summary 条目 2）
- `ab-inline-r3`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-inline-r3（summary 条目 2）
- `ab-pool1-r1`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-pool1-r1（summary 条目 2）
- `ab-pool1-r2`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-pool1-r2（summary 条目 2）
- `ab-pool1-r3`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-pool1-r3（summary 条目 2）
- `ab-pool4-r1`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-pool4-r1（summary 条目 2）
- `ab-pool4-r2`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-pool4-r2（summary 条目 2）
- `ab-pool4-r3`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/ab-pool4-r3（summary 条目 2）
- `diag-actor-inner`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-actor-inner（summary 条目 6）
- `diag-actor-split`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-actor-split（summary 条目 6）
- `diag-hashpool`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-hashpool（summary 条目 6）
- `diag-locate-1088`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-locate-1088（summary 条目 6）
- `diag-store-split`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-store-split（summary 条目 6）
- `diag-v4-cum`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/diag-v4-cum（summary 条目 6）
- `full-16k32k`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/full-16k32k（summary 条目 None）
- `m-interval4096`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/m-interval4096（summary 条目 2）
- `m-longgen`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/m-longgen（summary 条目 None）
- `pack-serial4`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/pack-serial4（summary 条目 None）
- `pack2-parallel`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/pack2-parallel（summary 条目 2）
- `pack2-serial`: /mnt/nvme/LLM/0925/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/pack2-serial（summary 条目 2）
