> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。

# 请求观测与 B21 优化合入本地 master（2026-10-19）

记录时间：2026-10-19T09:58:14.460543+08:00。用户授权：先把全部相关代码本地提交留作回退，再合并到 fastllm/master。本次仅执行本地 Git 版本控制。

## 合并范围与恢复点

- 共享仓库：/mnt/nvme/LLM/0925/fastllm/.git；目标为本地 refs/heads/master，不是远端引用。
- master 合并工作树：/mnt/nvme/LLM/0925/fastllm-master-b21-20261019。
- 合入源：fix/b21-physical-direct-io-20261019，9207bc9c48b5db8df7ee1ccc46034f12ddb010d4；代码、CPU 探针、配置、文档和证据路径清单此前均已提交，工作区干净。
- 主线合并前：eff034157332565b4a9e845159bd784b908a7b9f；它是合入源的祖先。使用 --no-ff 保留合并边界和原提交历史，不重写历史。
- checkpoint/b21-all-before-master-20261019 → 9207bc9c48b5db8df7ee1ccc46034f12ddb010d4，保存全部当前已接受改动。
- checkpoint/master-before-b21-20261019 → eff034157332565b4a9e845159bd784b908a7b9f，保存主线合并前状态。
- checkpoint/b21-experiment-archive-20261019 → a5767d58c1a570af78e9d340712a55a23cae8234，保留旧树未采用实验和文档。bf26362d、5b550ca6、262f0a78 均不属于合入源的祖先；不把这些实验合入主线。
- checkpoint/master-b21-merged-20261019 指向完成后的主线合并提交；具体 SHA 和父提交以 git log 及完成收据为准。标签不执行回退。

原 /mnt/nvme/LLM/0925/fastllm 目录仍为 feat/prefix-cache-l1g-20261014，存在其他工作未提交改动；没有切换、暂存、提交或清理该工作树。其 staged/unstaged 原始补丁、状态和未跟踪文件哈希已在本轮日志中保存，用于合并后比对。这里“全部”指本次请求观测/B21 当前候选的代码、测试、配置和相关文档；旧实验和其他分支工作分别保留，不混入产品代码。

## 产品行为和实测口径

- 发布身份借用 10f167b2、减少完整载荷复制 005f059a、显式物理直读 d380bf35 与默认策略 9207bc9c 全部保留。
- 源码默认允许系统页缓存，只有 FASTLLM_PREFIX_CACHE_DIRECT_IO 精确为 1 才开启 O_DIRECT；日常部署入口无参数明确设 0，开发测试显式 --direct-io 才设 1。
- 运行时代码与合入源一致；本次额外变更仅为主线合并说明及交接入口。
- 已构建来源仍为 /mnt/nvme/LLM/0925/fastllm-b21-adoption-view-20261019；既有库 SHA256 为 85b6b417788eab85c62f84cc1fbd54834a3fdac74ad36e92d27792e614dc61b1。Git 合并不会使当前服务自动更新或切换模式。
- 最近用户物理直读：124928 token，6836.575 ms，18273.477 tokens/s；20K 尚未达标，全局无退化尚未证明。历史页缓存 19.7K/22.69K 不计物理 SSD 验收；没有新增实测数字。

## 一次联合核验与证据

本次可提前验证：目标是 Git 合并完整性与默认配置，使用 Git 文件树、父提交、差异、工作树指纹及纯函数/语法核验即可；不需要构建、GPU 或模型请求。合并无冲突，补充文档前的暂存树 b41fea3c7d5a489dc56b0c40caf5c6313002240e 与合入源完整树完全相同。其后仅添加本文并更新 AGENT_HANDOFF.md、TASK_STATUS.md 与当前现场文档中的主线入口。

原始行动日志和全部输出：/mnt/nvme/LLM/0925/logs/b21-master-merge-20261019T095206587669/。联合核验见 PRECOMMIT-VERIFICATION.json；最终提交、父提交、恢复标签、工作区状态和原目录保留校验见 MERGE-COMPLETE.json。未推送、未构建、未部署、未启停服务，未发送推理或性能请求。

本轮留痕缺口：三个前置动作记录了 python3 - 命令、时间、目录、退出码和输出，但没有保存其 stdin 脚本正文。已修正记录器保存 stdin_utf8，后续使用完整 -c 参数；原记录不重写、不补造。详情为本轮 AUDIT-STDIN-LIMITATION.json。历史其他已披露缺口仍见[行动台账](request-observability-actions-ledger-20261019.md)。

首次联合核验因临时检查脚本隔离函数时漏传 hashlib 而停止，未归因于产品；失败结果保留在 PRECOMMIT-VERIFICATION-FAILED.json。补齐检查脚本依赖后完整联合核验通过，产品代码未作修改；完整通过结果为 PRECOMMIT-VERIFICATION.json。
