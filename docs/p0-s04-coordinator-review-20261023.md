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


## 后续修订与已验证状态（本轮实时续接）
用户追加：每次实机请求必须图片＋文本；真正并发预填充修复后期纳入，当前继续主线。并发速度使用总实际预填tokens除以共同预填墙钟窗口，并检查native batch、逐请求时间线和GPU轨迹；1600 tokens/s是用户提供的单并发参考，未在本轮测得。

R4 package：独占CUDA ON SM75构建成功，SO SHA 0a6eb0bc5c8104622797dab40969788f6c1b48fb9564d7d9ff1e401aa886fef8；CPU off/on各33项0失败、CUDA初始化0。BUILD-RECEIPT SHA3beb87af9e84bf4d2bb0987daf4aa666eb5237dffa6ebe3f24a21f22c4d35d85，CPU-ACCEPTANCE SHAe4c2fc54badf015bf9664d65b02a14ef99a6b638bffa7cd33c0a4ff23e8471e6。位置 logs/p0-s04-lane-a-repair-r4-20261023T003904Z。仅构建/CPU通过，不是整包runtime通过。
R5/R6 source随后变化，R4 SO不代表最新源码。R6 HANDOFF SHA8939c13be371e8501d6c739ec618c9d37e18fb109cd3aeff1c8b391b8ec5f697（logs/p0-s04-lane-a-integrate-r6-010513Z），source与tools整合仍未完成，不再针对零碎修复提前构建。
B/C最后多次任务capacity errored，原D-as-A是唯一实际native写者。用户要求加速后，A接管merged-package中的工具修复；主审只核真实结果，不继续重复启动失败代理。

主审需保留的纠正：
- R2b一次expected CPU SHA误用聊天缩写扩写，随后已以实际manifest的完整SHA校正；旧错误review文件保留，不能作为源码漂移。
- R4初始文本扫描把Observer类型声明误当off路径分配，人工读代码纠正；模板ScopeExit无heap，factory在off时先返回空。
- cleanup先声明、lease/jobs/join后声明，逆序析构本来就是join->jobs->lease->cleanup；主审先前说反，已明确撤回。
- 旧图文selected text比较失败因read_text转换CRLF；读取bytes后strict decode时，图文payload文本与prompt.txt所记范围完全一致。

下一步以root日志中的 ONE-BATCH-COMPLETION.r7.md为集中执行清单：完成native逐事件余额采样、strict oracle真实正负例、runner/collector精确身份和SHA、SQLite设备域/时间锚、raw normalization与bounded transport、图文请求门禁，整包冻结后再统一新构建和CPU验收。最终21张后续主线仍未执行；F3条件卡按真实诊断可跳过，不以本页关闭最终目标。
