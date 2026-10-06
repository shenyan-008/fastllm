# 默认归约重启一致性修复

用户目标：「SSD不应该影响缓存,不应该让用户干等」。SSD全程后台并行保存，GPU/RAM是热缓存，GPU/RAM缺失后后台读取，请求不等盘。

## 证据和最小改动

唯一最终16K run `final16k-20261006-r1`使用历史16009-token/128-output语料。产品 `d255fcb4` 的off/on冷/热输出一致；restart输出在零基index9分叉。日志证明off/on启用custom FP16 small，restart因启动测速选择NCCL。两种归约的FP16求和顺序不同；相同前缀的计算路径随启动时序改变。

`59479c73`：Qwen3.5自动归约默认固定使用既有NCCL，Python `util._configure_qwen35_auto_fast_paths`和native构造入口一致，保留明确的on/off调试覆盖。没有更改SSD/RAM机制。`TARGET_MATH_VERSION`升为v2，并把有效NCCL/custom归约纳入数学身份，旧文件留存但不会错误复用旧的混合算序状态。

只构建一次：SM75，make-j36，Built target，error:0；既有auto-paths与persistent-startup测试一批通过。随后只用一个新8192压缩run验证产品默认（测试侧不设custom/NCCL覆盖），保留原27门，不放宽输出或logits门限。

跑前判定：T0能提前验证默认选择、显式覆盖和启动合同；无法验证真实GPU状态与生成结果。原8192已复现不一致及修复后的27/27，因此用同一压缩组做默认行为验证，不需再跑16K或147456/256000长上下文。

## 最终16K额度和窗口口径

历史3.940秒窗口的新Y已在 `d255fcb4` 唯一最终run中测量：全五卡100ms采样Y=0.106秒；CUDA trace请求初始无kernel约0.396秒，初始无kernel/拷贝活动约0.103秒。口径分别报告，不声称所有GPU间隙绝对为零。

该16K run因为restart输出不同all_pass=false，不能改为通过。`59479c73`是新产品库，不能拿旧版本性能/输出结果伪造新版本16K全通过。用户明确“长跑只允许最终验收且只允许一次”，额度已经用掉；新版本若要再次真实16K验收，必须先取得用户对该数量限制的明确变更。当前不重跑。

当前新代码对应历史场景X=Y（未重新测16K），没有待授权的产品修改或压缩验证。

## 实机结果：环境阻塞，未形成无损结论

8192新run在off模型加载时cudaGetDevice返回999，未发出任何请求，on/restart未启动。跑前GPU5–9均0MiB/15946MiB空闲，MemAvailable61664235520字节。不能将此轮算作输出验收。

不加载fastllm的独立libcudart检查中，visible0–4（物理GPU5–9）的cudaSetDevice/cudaGetDevice均999；直接libcuda cuInit也999，证明CUDA环境本身不能初始化。内核记录2026-10-06 19:34:34，物理PCI04/05/06/07/08（GPU0–4）Xid79 fallen off the bus。nvidia-smi对GPU0–4报Unknown Error；GPU5–9仍显示空闲。未据此推断掉总线的原因；未执行任何reset/驱动重载/主机重启。

当前主库SHA256857342f4e79ff4f53e02ae13a2a508da42650c5de36950fc3ad4a9a5b54de983；persistent_prefix源/build副本SHA25636ffefde60641daa36fde79f52724666a480240e13a1149bdc7d3e28580d47f7。当前默认三层代码已修改，最新实机无损结果未完成，不能交付。恢复CUDA后使用新压缩目录继续验收；如需额外16K最终验收，先明确变更仅一次的数量约束。

## 2026-10-06 20:05 续接核验与最终补验授权

用户再次强调必须严格执行：“默认是SSD一律后台并行落盘，热请求显存放热的、内存放显存放不下的，最后内存还放不下再从SSD中读取；SSD从头到尾都要放，显存内存只是相对当前SSD的临时的快速的热缓存。”验收目标保持：“SSD不应该影响缓存,不应该让用户干等”。

现有产品提交已核对，未增加无关改动：`ff063faa`移除请求同步SSD读取，`src/models/qwen3_5_persistent.inc:2881`在GPU/RAM可用时直接复用，缺失时只入后台预取队列；`:1659`起Capture沿用并行writer，不以RAM容量耗尽为启动写盘条件。`src/models/qwen3_5_spill.inc:67`后台GPU到RAM搬运，`:375`从RAM回填并使用现有页引用保护。`d255fcb4`保护GPU热前缀及线性状态。`59479c73`修复重启归约算序，`tools/fastllm_pytools/util.py:690`自动固定既有NCCL，`persistent_prefix.py:813`把有效归约纳入数学身份；`4eb2f9dc`确保验收脚本不手工覆盖产品默认。

本轮无产品代码修改、无重新构建或模型加载；检查主库及Python源/build副本SHA与上文相同。构建日志含`[100%] Built target fastllm_tools`，`error:`计数0，CMakeCache架构75。两个既有T0结果保留，不重复运行。

20:05:54的独立检查（不加载fastllm/模型）仍为`cuInit=999`；visible0–4（物理GPU5–9）cudaSetDevice/cudaGetDevice全部999。NVML仍报GPU0–4 Unknown Error；GPU5–9全部0MiB、15946MiB空闲。日志`CUDA-HEALTH-CONTINUATION-20261006.log.txt`。未执行GPUreset、驱动重载、PCIe修改或重启，也未占用其他项目GPU。CUDA恢复是当前实机验收前置阻塞，重复加载不能形成有效进度。

归档会话已完成：旧16K原始结果、历史语料、Nsight时间线压缩副本和r6失败结果均保留。`SSD-ARCHIVE-CHECK-20261006.log.txt`逐一核对30个归档文件与原始文件SHA，gzip按解压原始字节核对，全部相同。未删除原始时间线或缓存。TP5计划及两个bak的SHA保持与保护清单一致，冻结worktree仍88434443，未改动。

窗口回答：本轮未涉及GPU请求测量，X=Y；旧产品d255fcb4实际采样X=3.940秒→Y=0.106199741秒，CUDA无kernel间隙0.395657046秒、无kernel/拷贝活动间隙0.103037278秒。此结果的restart输出门失败，不能作为新版全部验收通过证明。

用户已回复“允许恢复后补验一次”，明确变更最终16K次数限制。恢复CUDA后在新目录集中执行新版8192矩阵及独立磁盘审计；全部无损门通过后执行一次新版真实历史16K补验，同时采全五卡利用率和CUDA时间线。不再询问已授权的代码/构建/压缩或16K动作。环境恢复若涉及中断其他项目的破坏性操作，仍需用户明确决定；当前恢复方式问题待答。
