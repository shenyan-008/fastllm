# B21 局部优化与后续重写依据（2026-10-18）

> 当前部署：5fb9a761/ac560cb1，服务245447，监控246359；等待用户实际请求。后续构建成功直接部署监控，授权见LIMITS.md。

用户指令：重写放最后；先优化现有实现，实时留痕，总结可复用的经验和失败。最终门槛仍为20000 tokens/s。本阶段不是“优化到极致”或端到端达标声明。

## 交付与验证

代码提交5fb9a7610652373d2fc2154a8039ed617d459758，基线88afa594。运行时只改两处：

- qwen3_5_persistent.inc：每组segment按layer/side预索引，ranges解析一次；保留原顺序、覆盖/冲突校验和复制路径。native cache_h2d_profile增加assemble_bytes、compare_bytes、assemble_segment_visits，未改user投影。
- qwen3_5_spill.inc：缓存单次发布内manager列表，Plan借用稳定identities元素，按manager查询并锁一次采集generation/producer event；adoptions仍按原顺序进入单个原子ledger提交，异常仍走原回滚。

不改存储格式、摘要、CUDA复制/同步、缓冲复用策略或服务参数；未重启服务、未发送模型请求。

一次联合T0，每项四组交错配对：

| 范围 | 基线中位数 | 候选中位数 | 降幅 |
| --- | ---: | ---: | ---: |
| 完整host装配，含新增索引准备 | 2695.2235 ms | 952.0405 ms | 64.6768% |
| 发布真实函数体+fake manager/trie | 999.375 ms | 809.506 ms | 18.9988% |

15个装配控制覆盖真实布局、非同构范围、复制冲突、缺覆盖、偏移/dtype/边界、取消；两版发布控制覆盖成功、重叠页、L2、陈旧租约、callback false/exception、缺事件、重复owner和回滚。控制全部通过。

T0实际memcpy字节13958643712→13958643712不变，segment检查13631488→425984，页锁106496→128。本轮去掉的是重复遍历/元数据操作，并未消除复制。新增native字节字段尚未由本候选实机请求验证。

限制：载荷为真实SHA验证元数据上的确定性合成字节；没有GPU，不能证明CUDA/FP16→FP8转换、真实Record callback、全模型输出或端到端达到20K。不得把T0耗时直接换算为生产tokens/s。

## 原始证据与重放

原始目录：/mnt/nvme/LLM/0925/logs/b21-local-opt-20261018T124307Z/，包括JOINT-T0-RESULT.json、DELIVERY.json、REWRITE-LESSONS.json、每个子进程stdout/stderr、命令/退出码和补丁。所有动作实时追加logs/actions.jsonl。

测试输入：测试/b21-local-opt-20261018-r1/representative-block.json，45620B，SHA256 ca7e975dfc31d4453767d8a6d431078df594f920f400b2fe9fcf9aecadcf772e。来源为已隔离SSD/b21-controlled-ab-20261018-r1/v4/control.log的offset 912855040，对象提取后验SHA；未读取线上缓存载荷。manifest SHA256 de43b544ee0872200488edf664acde54e8acfe065e1457cb9f27d7b0c53cca92，实际完整执行顺序见run_joint_t0.py。

可重放代码已提交：
- test/api/ssd_import_assembly_local_t0.cpp
- test/api/ssd_direct_publication_local_t0.cpp
- test/api/prepare_qwen35_import_local_t0.py

生成器从baseline commit和当前源码抽取真实host路径，输出新的build子目录；通过行动日志运行。CMake显式SM75，后台make -j36；输入只能使用记录的测试manifest。

## 构建与运行现场

生产候选库构建退出0，日志含[100%] Built target fastllm_tools，error:行数0，SM75/-j36。

候选库路径build/request-observability-20261016/tools/ftllm/libfastllm_tools.so，SHA256 ac560cb1d935ae71a9c23b6954aface1d44f63bceab3c93197f5249f7b9ef56e。

未部署候选。构建前cp备份并mv保inode；服务202987仍映射logs本阶段的libfastllm_tools.before-local-opt.inode.so，旧SHA256 67b72e4e0cc36276ba04b1f3525c3cdbb7b93cc6157430aec0b21f4440357e67，inode131758262。监控203872，8080监听；此为DELIVERY.json快照，下次重查进程和监控到期。部署/重启仍按用户每次逐字指令执行一次。

旧版最近真实请求106496token：总9333.511ms，11410.068tokens/s，read3744.738、import5586.885ms；payload主要系统页缓存供数。新候选没有实机数据，20K未达成。

## 经验与后续边界

1. commit仅占旧总耗时约7.7%，把它砍半最多贡献约3.8%的总时间；按端到端预算选热点，不把局部百分比当全程收益。
2. L3来源不等于物理SSD读取；历史0B/4.01GB读盘的请求不是严格A/B。受控357.5MB检查点冷/热各四配对证明冷热条件，仍不能代表全模型。
3. 计时必须包括移到循环外的工作，本次比较完整host路径墙钟，而不是只看变小的assemble内圈。
4. 按manager批处理和私有分片准备可以保留跨池原子提交，无需弱化摘要或拆碎事务。
5. 缓冲寿命/GPU事件是正确性边界。旧交接称scratch已回退，源码仍含6a4be845；本轮未动缓冲策略，历史掉卡因果未证实，不能直接叠加异步复用。
6. 不重复已否决的线程翻倍重叠、8+8流水无实用收益、CanonicalKey单独并行2.2%、scratch无确认收益。失败/取消/未完成控制保留，不能补算PASS。
7. 本轮源提取脚本和文档模板曾在工具层生成失败，未执行编译/写入；修正后继续。原始工具失败及下一次实际命令保留，没有重复失败的性能实验。

下一步先取得本候选完整实机分段和实际复制字节，再决定剩余局部优化：Record/Describe/lease成本、同步H2D调用开销及复制冗余都要先证实。只有局部证据表明预算无法满足，才讨论更改布局、传输所有权或流水架构；没有硬件上限结论，不启动整体重写。详细经验已追加EXPERIENCE.md；结构化开放项见REWRITE-LESSONS.json。


## 2026-10-18 本轮部署就绪与持续授权

2026-10-18 最新部署更新：代码5fb9a761已部署，库SHA256 ac560cb1d935ae71a9c23b6954aface1d44f63bceab3c93197f5249f7b9ef56e；服务245447，监控246359，8080 ready、/v1/models HTTP200、KV池818688；日志logs/b21-local-deploy-20261018T131442Z/，ready-loaded-service.json为原始收据。等待用户实际请求，未代发推理；端到端20K尚未验证。

用户最新持续授权已追加LIMITS.md：每轮优化验收/构建成功后直接部署一次、开监控并通知实测，不再重复询问；失败报告、不循环重启或擅自回退。该最新指令覆盖旧“每轮再次询问”的限制解释。下文“候选未部署”为部署前时点历史，不代表当前现场。
