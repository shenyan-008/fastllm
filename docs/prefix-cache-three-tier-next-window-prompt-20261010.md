> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# 可直接粘贴的新窗口提示词

你接手 `ssh sy@192.168.3.10` 上的唯一源码 `/mnt/nvme/LLM/0925/fastllm`，继续完成 Qwen3.5 L1 GPU / L2 主机 / L3 SSD 合同的可运行成品。用户已授权子代理、实时 SSH 排查、任务范围修复与验证；不需重新申请这类授权。

先读 `AGENTS.md`、`AGENT_HANDOFF.md`、`LIMITS.md`、`SSD_CACHE_REWRITE_PLAN.md`、`docs/prefix-cache-three-tier-contract.md`、`docs/prefix-cache-three-tier-handoff-20261009.md`、`docs/prefix-cache-three-tier-implementation-plan-20261009.md`、`EXPERIENCE.md`、`/mnt/nvme/LLM/0925/EXPERIENCE.md`，尤其必须完整读取当前入口 `docs/prefix-cache-three-tier-handoff-20261010.md`。10/7、10/9 文档是历史，不代表本轮三层合同已验收。

产品冻结 `69160d4d3af54d1a3e50aa590a61dbf821caf55e`；本轮测试夹具修复 `f6dfcd42a677d3e9eb2032cf4276d85eb91a2bec`，没有改变产品源码。同步/文档 HEAD、文件 SHA 和 index/evidence 保护证明在 `/mnt/nvme/LLM/0925/handoff-three-tier-20261010-f6dfcd42/sync-result.json` 与 `source-sync-verification.json`。远端旧 index 有 MM，不得把旧 staged 内容提交或覆盖工作区；使用 manifest 逐文件核对。

冻结合同保持：真实回收才 L1→L2；producer event、迁移 lease、D2H/host 接管完成前 page id 不可复用；L2 命中 H2D+Record+GPU trie/ledger 接管成功才删 host，失败保留 L2；禁止 SSD 启动/后台预热 L2，SSD 命中临时 buffer 直接 L1且不调用 Qwen35StoreHostKV；无副作用最长候选比较（短 L2 不遮蔽长 L3）；统一 page identity/tier/lease/event/迁移/durable 一本账；保留 linear/DFlash/MTP/多模态/身份/v4；SSD 只保存连续页对齐输入前缀；真实 quota、FIFO ERASE、Compact 可达回收和失败回滚都正确。

指定构建 `/mnt/nvme/LLM/0925/build-three-tier-534490f2-unit`，CMakeCache 已实查 SM75、USE_CUDA=ON、UNIT_TEST=ON。六目标 `make -j36 fastllm_tools prefix_cache_page_ledger_test paged_cache_deferred_recycle_test disk_prefix_store_test disk_prefix_coordinator_contract_test disk_prefix_hostlimit_test` 最终真实退出码0，日志 `/mnt/nvme/LLM/0925/make-69160d4d-j36-final2.log`（原始日志 make-69160d4d-j36.log 也保留）。库 `/mnt/nvme/LLM/0925/build-three-tier-534490f2-unit/tools/ftllm/libfastllm_tools.so` SHA256 `76745dbc89b82ab37178efb023ebe55716dc42b0fcb7886c4f533ce097774f11`。

正式最终 T0 全绿：`/mnt/nvme/LLM/0925/t0-69160d4d/final2/t0-summary.txt`。ledger、deferred_recycle、store、coordinator、hostlimit 五项真实退出码均0；各日志是同目录的 `prefix_cache_page_ledger.log`、`paged_cache_deferred_recycle.log`、`disk_prefix_store.log`、`disk_prefix_coordinator_contract.log`、`disk_prefix_hostlimit.log`。TMPDIR/TMP/TEMP 均为该目录/tmp。首次store5项失败和中间FIFO7项失败以及fix1/fix2诊断均保留；最终修复是墓碑留真实4KiB、B=16KiB、测试用例内禁后台Compact固定调度，没放松产品quota。RouteB实际物理126976→0，重试链读回通过。

**T1 尚未启动，没有 T1 新驱动、退出码或GPU验收结果。** 从压缩 T1 入口准备继续，不能重复做长 GPU 调试。交接时无遗留 make/ftllm，GPU0–9=0MiB/0%/无计算PID；新窗口必须重查。

GPU0–4与5–9并行，两组独立run/cache/tmp/CUDA-cache/端口/日志；建议 `/mnt/nvme/LLM/0925/t1-f6dfcd42/{gpu0-4,gpu5-9}`、端口18140/18141（实查空闲）。每次启动前显存/利用率/计算PID全空，严格门禁失败就等待，不碰他人PID。1–2分钟压缩配置，pin2–16MiB、interval256、host预算缩小并保证单个增量/linear快照有完成窗口。**GPU_PIN_LIMIT_MB仅夹导出pin，不夹实际page pool，不能用它冒充L1回收验证。** 根据SetMaxTokens/显式token-limit真实路径压小页池，先核查API与容量前提；`--kv_cache_limit`也须证实是否控制paged pool。

模型 `/mnt/nvme/Qwen/Qwen3.8-27B-FP8`（本项目Qwen3.5实现），草稿 `/mnt/nvme/z-lab/Qwen3.8-27B-DFlash2`，Python `/home/sy/miniconda3/envs/fastllm5/bin/python`。新库PYTHONPATH应指向指定构建/tools，实际用/proc/PID/maps+SHA验证加载。`/mnt/nvme/LLM/0925/测试/ssd_write_acceptance.py`可复用模型命令/请求/库校验；random_seg旧入口默认256K、门禁/收尾硬编码5–9，不得原样两组并跑。T1不得带测试专用DISABLE_BACKGROUND_COMPACT。

取得真实L1回收、L2提升后host移除、SSD直入L1且L2不增长、更长L3胜出、producer/page-id安全、失败回滚、输入-only、输出正确和关闭排空证据；仅tier字符串/HTTP成功不算验收。失败回T0/T1修复，产品改变先重编并重跑T0。禁止147456/256K调试长跑、不push、不reset、不删除或恢复evidence、不重启旧服务、不改权重；停止仅自有测试PID并核对GPU/端口清零。

每次汇报必须写：验证对象与提前复现判定；修改/冻结commit；已验证与未验证；构建日志/make真退出码/库SHA；是否SSH、是否启动测试、是否重启旧服务；每项T0/T1真实退出码和日志路径。继续执行直到目标成品完成，不把T0通过或方案准备称作三层成品验收完成。
