# 同步发布身份视图（候选未部署）

基线 f948e5b7（线上代码 a90ac85a），隔离目录 fastllm-b21-adoption-view-20261019。旧的身份模板、extraKey 借用两个实验均保留在各自分支，本候选不包含它们。

只消除直接 SSD→L1 发布中 adoptions 对 const identities 的重复深拷贝。新增小型 L1AdoptionView，在同步 CommitL1BatchView 内使用；原 L1Adoption 的布局与既有入口不变，两入口共用原提交算法。expected 完整性/重复身份/重复owner/lease 校验、16分片准备、单锁原子发布、异常回滚、record 的 owning 身份和事件不变。视图不保留到 ledger。

实机前判定：该改动能以实际发布函数和实际 ledger 的无 GPU T0 提前复现，必须先一次联合验证。组合原 owned API 语义、view 全套语义、null view 原子拒绝、源身份释放/修改后 ledger owning 身份及事件存活、纯文本和多模态发布/回滚；短/中/122880token 规模交错配对检查完整发布 wall/CPU/peakRSS。测试元数据字段近似生产 CanonicalKey 平均1241.2B；不是整机速度或全局零退化证明。

证据/计划：logs/b21-adoption-view-20261019T0016；输入：测试/b21-adoption-view-20261019-r1/manifest.json。当前未测，不能宣称收益。成功后按用户持续授权后台 SM75/-j36 构建、部署一次、监控并通知实际请求；失败立即报告，不自动回退或循环重试。

## 联合 T0 已通过，准备生产构建

代码10f167b2。一次37个CPU子进程，原owned ledger语义、candidate owned语义、candidate view全套语义与null/owning lifetime检查均通过；两侧实际发布函数各20项纯文本/多模态控制通过。四种形状各4组交错配对，没有所测完整wall/CPU/peakRSS增加。

短文本完整发布0.965→0.786ms；中16页15.583→12.272ms。960页×128manager、122880token纯文本完整发布805.189→556.782ms（-248.407ms），CPU2212.999→1965.686ms，peakRSS1144356→964934KiB（-179422KiB）；adopt214.723→30.394ms，commit330.881→343.841ms（+12.960ms，已含在整体收益中，不隐藏）。多模态完整876.350→603.178ms，CPU2459.278→2203.539ms、peakRSS1244974→1044812KiB。

这些是实际发布函数+ledger的CPU适配器结果，不能直接叠加到线上19728.365tokens/s或宣称20K达成，prefill/decode/GPU/并发写盘尚无本轮全模型证据。原始JOINT-RESULT.json和所有stdout/stderr、预先输入hash在本run。

构建前git submodule status因external两个测试gitlink没有.gitmodules映射退出128，已停止该检查并报告；实际CMake fastllm_tools、PY_API=OFF不使用这些外部测试或pybind子模块，未运行update/init或下载。改为核对CMake实际依赖再进行独立source tree构建。
