# 数据保护清单（DATA_PROTECTION.md）
# 项目根：/mnt/nvme/LLM/0925　　建档：2026-10-02（用户批准"从未建立 ⇒ 创建空模板并登记"）
# 格式：类型|路径|批准依据|说明　　类型 = ABSOLUTE（绝对保护，永不删改） / FROZEN（冻结，经批准可动）
# 示例（不得作为真实记录）：FROZEN|some/path|用户批准|说明文字

ABSOLUTE|/mnt/nvme/Qwen/|项目既有铁律（2026-09 起）|模型权重目录：永不删除、修改、移动、覆盖
ABSOLUTE|/mnt/nvme/z-lab/|项目既有铁律（2026-09 起）|草稿模型权重目录：永不删除、修改、移动、覆盖
ABSOLUTE|fastllm-ssd-rewrite/.git/|用户 2026-10-02"批准git版本控制禁止合并到master"|Git 元数据：禁止重写历史、禁止合并/推送到 master、禁止 push
FROZEN|fastllm-ssd-rewrite/evidence/|用户 2026-10-02 批准创建清单并登记|证据目录：只增不删；任何删除/移动须单独批准
FROZEN|测试/|用户 2026-10-02 批准创建清单并登记|验收与审计脚本：删除/移动须单独批准
FROZEN|fastllm-ssd-rewrite/test/|用户 2026-10-02 批准创建清单并登记|CPU 单测：删除/移动须单独批准
FROZEN|fastllm/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/|用户 2026-10-02"成功后如果是一次性的可以清理"|真机运行目录（含一次性缓存）：仅当该轮验收通过、且已列出影响清单并报告后，方可清理缓存；日志/json/manifest 证据保留
FROZEN|fastllm/fastllm-ssd-rewrite/build-rewrite/ssd-throughput-v4/random-seg-20261002f/random-seg-r9/cache/|用户 2026-10-02"成功后如果是一次性的可以清理"|r9 一次性缓存（约 39 GB）：验收通过后可清理；清理前须列清单并报告
