# S04 协调主审阶段记录（2026-10-23）
状态：修复中；尚未通过源码/CPU/构建门禁，最终性能目标未完成。

## 当前授权与工作方式
用户已在本会话允许使用 GPU0–4、5–9，并要求连续推进既有方案。GPU 授权不是缺项；实际测试仍须满足代码、产物身份、请求预算和正确性门禁。生产发布不由测试通过自动推定。
A 为唯一 native 源码写者和构建者；B/C 仅在各自日志 RUN 写 oracle 与 runner；主 AI负责协调和独立复核。可并行工作合并成批，源码冻结后只新建 build 子目录，SM75=75、parallel 30。最终目标保持四张 target 卡每完整秒和实际尾段 kernel union busy >=95%，并通过输出、缓存、生命周期正确性。

## 本阶段已证实
- 23 个指定入口、门禁、工具、输入文件的实际 SHA 全部匹配。收据：/mnt/nvme/LLM/0925/logs/p0-s04-main-review-20261023T165036Z-root/resume-20261022T172259Z/pinned-verification.json。
- 主审对实际 B strict oracle / C collector / C plan generator 的 CPU 反例证实四个漏判：HTTP500内容被接受、A05空generation被接受、maps路径/inode子串错误被接受、垃圾SHA使计划runnable=true。原始 stdout/stderr/退出码：/mnt/nvme/LLM/0925/logs/p0-s04-main-review-20261023T165036Z-root/resume-20261022T172259Z/independent-review/；逐case：/mnt/nvme/LLM/0925/logs/p0-s04-main-review-20261023T165036Z-root/resume-20261022T172259Z/independent-review-result.json。
- B 严格摘要要求还与 A 的 FNV1a64 字段合同不一致，需要原生字段适配与真实正负例共同验证。不能用旧fixture通过替代修改后的严格oracle验收。
- 原 D 子代理接任 A 后做了 reader/publish identity 及部分 observer 异常隔离修改；候选交接：logs/p0-s04-lane-a-repair-20261023T172600Z/HANDOFF_INDEX.json，SHA f082c77322036b18a4a5902e88587c82fb6388b810b4eb8b76e2365894968875。这些源码未构建，非通过结论。
- 主审已拒绝该冻结候选。content-mismatch真helper负例尚缺；观测异常事实输出、内容事件构造隔离、off分配、reader时间与copy generation关联仍需处理。详细集中工单：/mnt/nvme/LLM/0925/logs/p0-s04-main-review-20261023T165036Z-root/resume-20261022T172259Z/SOURCE-REVIEW-SUPPLEMENT.v3.md。

## 保留失败与证据范围
多次子代理以 Selected model is at capacity 结束，不能计为实施。当前只接受文件实际存在且SHA可核验的工作。
A修复全局actions存在少量阶段记录，但其RUN缺逐修改before snapshot/diff、完整原始命令stdout/stderr；历史证据不得补造。主审当下从旧冻结快照计算的diff仅证明当前差异，不证明历史执行过程。
主审独立g++语法探针漏加 third_party/json11 include 而失败；它是检查配置失败，不能声称源码语法错误。原退出码与stderr已保留于 /mnt/nvme/LLM/0925/logs/p0-s04-main-review-20261023T165036Z-root/resume-20261022T172259Z/source-review-r2/。
前面的ROOT-SOURCE-REVIEW状态为REJECT_STATIC；当前用户授权与artifact gate是不同字段，旧runtime_authorized=false仅表达当时未放行包，不撤销用户GPU授权。

## 下一步
A在新revision中统一修复与补齐来源证据，提交真实source freeze。B/C修复请求见 /mnt/nvme/LLM/0925/logs/p0-s04-main-review-20261023T165036Z-root/resume-20261022T172259Z/B-REPAIR-BATCH.v3.md 和 C-REPAIR-BATCH.v3.md。
主审核完本批源码/工具后，A才做全新目录构建与实际Data/helper CPU；之后按绑定的新计划实施有界实机验证，并继续后续子方案。最终100K只能在短测试与正确性资格齐备后进行一次。

本阶段Git检查点仅提交此主审记录，不将未验收源码、原有其他修改或57项历史删除一起提交。
