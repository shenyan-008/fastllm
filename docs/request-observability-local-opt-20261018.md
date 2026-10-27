> **2026-10-20 11:43 +08 master基准已完成：** [最新完整交接](master-baseline-handoff-20261020.md) · [新窗口提示](master-baseline-next-window-prompt-20261020.md)。新目录CPU/SM75/-j36构建与产物检查通过（66项含1跳过），未部署、未发GPU请求；master仍5aeae878，已回修复分支。旧正文保留历史；用户现只授权文档交接，禁止自动续建、启停、回退或清缓存。

> **2026-10-20 接续更新：本页旧“当前/最新/自动部署”正文仅作历史。** 当前事实与未解决的启动OOM见[最新完整交接](request-observability-handoff-20261020.md)，接手使用[新窗口提示](request-observability-next-window-prompt-20261020.md)。当前代理已被用户结束，仅更新文档；不构成构建、重启、回退、清缓存或GPU授权。推理每秒状态CPU/构建通过，实际启动未成功，master未改。
> **2026-10-21 用户最新构建规则：后续新启动的构建默认统一使用 30 线程（`-j30` / `--parallel 30`），不再要求占满 CPU，以免影响其他项目和服务；已经启动的构建继续运行，不要求中断或改参。** CUDA 构建继续显式指定 SM75（`-DCMAKE_CUDA_ARCHITECTURES=75`）。本页保留的旧并发数、实际命令、峰值、收据和失败仅代表历史事实；旧并发要求由本规则覆盖，禁止回写历史证据。

# B21 局部优化与后续重写依据（2026-10-18）

> 2026-10-19 接续提示：本文正文保留对应时点历史；最新B21真实物理直读结果为124928token、18273.477tokens/s、6836.575ms，20K未达，全局性能无退化未证明。当前现场与执行边界见[request-observability-current-state-20261019.md](request-observability-current-state-20261019.md)，接续使用[request-observability-next-window-prompt-20261019.md](request-observability-next-window-prompt-20261019.md)。历史“当前/未部署/后续自动部署”不构成当前现场或新授权。

> 当前部署：a8e397b6/68557a2f，服务276244、监控276247；KV池818688。新版实测108544token：14878.902tokens/s、7295.162ms，复制3556769792B，status=ok；20K未达成。后续成功构建直接部署监控。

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

生成器从baseline commit和当前源码抽取真实host路径，输出新的build子目录；通过行动日志运行。CMake显式SM75，后台make -j30；输入只能使用记录的测试manifest。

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


## 2026-10-18 21:24 +08 新版实际请求验收

代码5fb9a761 / 库ac560cb1，用户实际请求c825c882de89483da5af2ffa76f6120d：L3→L1有效复用106496token，status=ok，输出696token。原生restore_tokens_s=13030.583、总恢复8172.773ms，read3869.889、import4300.850ms。20K门槛不变：同规模总恢复须≤5324.800ms，仍需减少2847.973ms。

与上一版同106496token的实际记录相比：速度11410.068→13030.583tokens/s（+14.203%），总恢复9333.511→8172.773ms（-1160.738ms）；read3744.738→3869.889（+125.151ms），import5586.885→4300.850（-1286.035ms）。这是一条对一条实测记录对照，不是受控重复全模型A/B。

装配2013.772→631.510ms，state99.530→542.368ms（+442.838ms，原因未定位；state计时在索引构建前结束）；完整host导入至H2D计时3619.223→2592.004ms，不能只报内圈下降。发布1867.603→1677.939ms，lease273.470→24.296ms；callback513.531、adopt478.354、commit316.800ms。commit包含在publish/import中，不重复加总。

新增native计数已实机确认：assemble_bytes=13958643712（13GiB），compare_bytes=0，assemble_segment_visits=425984；复制量未消除。read/校验、索引准备、真实Record/adopt及复制冗余仍需按完整路径归因，不能宣布优化到极致或硬件到顶。

恢复宽包围采样13:24:13.122712Z→13:24:24.003072Z：进程read_bytes增量0B、NVMe读取扇区增量0，约4.11GB逻辑读取来自系统页缓存；不可当冷SSD实测吞吐。之后seq27/28的后台读取不并入本次恢复。

原始证据logs/b21-local-deploy-20261018T131442Z/user-request-1-result.json及user-request-1-events.jsonl；原raw/server与2秒监控持续保留。服务245447、监控246359在本次验收仍运行；未重启、未代发推理。后续成功构建按持续授权部署监控；重写继续放最后。


## 2026-10-18 21:40 +08 全局head映射修复与剩余空间

开始前源码/实测记录已提交，基线3584833d，新增本地回退标签checkpoint/b21-13k-local-opt-20261018T1331Z。修复代码a8e397b6，仅运行时src/models/qwen3_5_persistent.inc一处快速路径条件：全局head范围必须完全相等，且目标尚未填充，才能整块拷贝；否则走原有按范围交集/重复head比较路径。缓冲所有权、H2D、同步、摘要、存储格式与发布事务不变。

发现并离线复现的正确性问题：旧identityLayout只比较head数量和range长度，真实四个TP分片的绝对范围分别不同，等长分片都会覆盖同一目标。git blame定位该条件源自c4b801aa/3a6a9371，并非5fb9a761新增；此前A/B都含该错误，仅比较两版一致会漏检。独立逐全局head参考实现证明旧版输出与预期不同，候选与参考逐字节一致。旧版status=ok/吞吐数字只证明运行完成，不能证明恢复的head内容正确。没有对历史线上对象的语义完整性作保证，也未删除/清理/重写任何SSD缓存。

一次联合CPU T0：23项正确性控制全部通过，包含真实元数据配不同分片字节、FP8/FP16、同head重复内容相同/冲突、空ranges默认、等长不相交目标、缺覆盖、偏移/dtype/范围错误和取消。四组交错性能配对（106496token形状）完整host装配中位数974.8965→535.5680ms（-45.0641%），实际memcpy13958643712→3489660928B（13→3.25GiB）。修复的是映射语义，性能对照的旧版不能作为正确性参考；T0不能外推生产端到端tokens/s。

输入测试/b21-local-opt-20261018-r1/representative-block.json，45620B，SHA256 ca7e975dfc31d4453767d8a6d431078df594f920f400b2fe9fcf9aecadcf772e；只用真实元数据和确定性合成字节，无GPU/推理请求/线上SSD载荷读写。复现test/api/ssd_import_head_mapping_t0.cpp；证据logs/b21-next-local-20261018T1331Z/JOINT-HEAD-MAPPING-RESULT.json、HEAD-MAPPING-PLAN.json及逐进程原始日志。

计时归因纠正：state_ms在tState=importMark()处结束，发生在sourceSegments构建之前。上一节和user-request-1-result.json所写“新增索引准备计入state”不成立，+442.838ms尚未归因；保留旧数值，不能拿它证明索引变慢。已在首次发现时向用户报告。完整导入/总恢复是直接墙钟，不受该归因纠正影响；后续独立拆分线性状态读取/还原后再判断。

剩余局部候选：读/校验3.870s、线性状态state542ms、Record callback514ms、adopt478ms。此轮不混改这些路径，不重复线程翻倍或8+8流水。后台SM75/-j36生产构建中；旧库已cp验SHA后mv保inode，原服务仍运行旧库。构建成功后按持续授权部署一次、监控并通知用户实测；20K尚未达成。


## 2026-10-18 21:51 +08 修复版部署完成

当前代码a8e397b6ed69d548bba00b7beaef5195ff5f0a89，部署库SHA256 68557a2ff26cc5fb56cabb7ee5505e1a61161932dccb85108b8a6e73393ec1ab，inode131758452；服务276244、监控276247（2秒采样，3600秒），8080 LISTEN、/v1/models HTTP200、KV池818688。ready收据logs/b21-head-range-deploy-20261018T1345Z/ready-loaded-service.json，启动参数与上一版逐项相同；原始raw/server无ANSI。已通知用户可实测，代理未发推理请求。新版性能未知，不能沿用旧版13030.583tokens/s作为修复版实测。

构建后台SM75/-j36成功，Built target fastllm_tools，error_lines=0；本轮只重编一个运行时翻译单元，实际编译器峰值1，不把-j36写成36个编译器同时运行。构建前旧库cp验SHA再mv保inode；备份与运行时证据在logs/b21-next-local-20261018T1331Z，回退标签checkpoint/b21-13k-local-opt-20261018T1331Z指向历史基线3584833d（含已知映射错误，仅作用户指定历史回退，不自动回退）。

部署工具曾失败：复制的supervisor保留旧相对RUN目录，创建旧launch-console.log时FileExistsError，在Popen前退出；因此原服务停止后未立即起来，首次PID检查失败。已立即汇报并保留失败脚本/日志，按已授权的同次部署修正为Path(__file__).resolve().parent，完成首次native启动和监控。原服务停止1次，新native实际启动1次；未循环重启、未回退、未修改或删除SSD缓存。详见prelaunch-failure-and-correction.json及supervisor.log，不能把监督器prelaunch记录误算为模型实际启动。

下一步只观察用户实际请求，核对正确范围映射后的assemble_bytes应随恢复规模约为旧路径的四分之一，以及总恢复/read/import/发布与物理I/O条件；字节预期以实际元数据为准。后续局部空间仍有读/校验、线性状态、Record/adopt；本轮未改这些路径，重写仍放最后，20K门槛不变。


## 2026-10-18 21:56–21:58 +08 映射修复版实际请求

代码a8e397b6，库68557a2f，用户请求23328f5f39fe4b32b7e714486deb4fee：输入109504token，L3→L1有效复用108544token，miss960token；请求status=ok，输出6901token，tool_call在request_finished之前。原生恢复速度14878.902tokens/s，总恢复7295.162ms（read3952.559、import3340.598ms）。20K仍未达成；本规模需≤5427.200ms，还需减少1867.962ms。

新增计数已由实机确认：assemble_bytes3556769792B，32768B/恢复token，对比旧错误路径131072B/token减少75%；compare_bytes0，segment_visits434176。assemble631.510→174.115ms、完整host至H2D2592.004→1662.205ms，H2D725.273ms。索引仍有遍历但复制已降到实际所需的四分之一，不能再把assemble当最大热点。

上一条恢复106496token，本次108544token，非严格A/B：速度13030.583→14878.902（+14.184%），总恢复8172.773→7295.162ms（-877.611ms），read+82.670ms、import-960.252ms。state542.368→130.019ms（-412.349ms）原因未定，不能把整个收益归于快速路径修复；旧版独立参考已证实存在映射错误，不能将旧输出当正确性标准。

恢复宽包围样本13:56:54.935092Z→13:57:03.584939Z：进程read_bytes221184B，NVMe432扇区=221184B，逻辑rchar4188095507B，verified_payload3697585835B。载荷主要来自系统页缓存；这次不是冷SSD速度验收，不据此宣布物理SSD到顶。

当前重点：read3952.559ms（总恢复约54.2%）；publish1646.986ms（callback514.165/adopt490.989/commit301.413/identities215.651/lease23.502）。publish包含在import中，commit又包含在publish中，不重复加总。assemble174.115ms与state130.019ms已相对较小，后续先评估读取/校验和Record/adopt的重复工作，不重复已否决的线程翻倍或8+8流水，不开始整体重写。

原始证据logs/b21-head-range-deploy-20261018T1345Z/user-request-1-result.json、user-request-1-events.jsonl、raw.log及2秒采样。代理未发推理，未构建/启停/重启服务。服务276244、监控276247持续运行，代码未变。此处只证明原生恢复计量与CPU参考所覆盖的映射转换，不声称历史SSD缓存语义或完整模型输出已逐条验真。


## 2026-10-18 22:21 +08 JSON交接实验：未通过收益门槛、未部署

开始前代码与实测已提交，基线e2c5329f；本地回退标签checkpoint/b21-14k9-20261018T1402Z。当前实验提交7d9ae33c，标签experiment/b21-json-handoff-20261018T1421Z：保留已校验块JSON，在同一次Load内按原块顺序组装kv，ReadSession复用结果；根描述符仍解析、chain_tip/block_count仍比对，旧fallback保留，摘要/字节/线程/发布事务不变。新增cache_read_json_profile及cache_read_session_profile为native原始计量，未改user投影。

一次实际联合CPU验收共54个进程：7个真实root各full/manifest的14项配对、5项错误/取消/损坏配对，共19项正确性控制全部通过；另冷/热各4组交错配对，返回完整state指纹、bundle顺序和每个载荷摘要一致。冷缓存415.996181→396.816924ms（-4.6104%），热362.0524885→338.942527ms（-6.3830%）。冷样本物理读取375554048B、热样本0B。未同时满足本轮预设的冷热均至少5%收益，因此不采用部署，不调参、不补跑，不把门槛改为“有一点收益就算通过”。该5%仅本轮离线实验筛选标准，不替代用户20000tokens/s目标。

候选确实复用28块JSON（reused_blocks28/parsed_blocks0），session build约0.5ms；但较多既有行验证/元数据收尾工作仍在store段，主循环从约2ms增至126–137ms。工作移到store不等于工作消失，完整会话才是正确计时边界。本轮不足以归因生产read中约1.88s差额，更不能外推端到端达标。根5单次full控制190.860→216.380ms，属于非配对性能控制的波动，不隐瞒、不拿它独立定性生产回归。

准备阶段工具错误均保留并即时报告：批量读行越界；源码匹配空格检查失败；日志命令提取误选；既有actions.jsonl非标准行导致解析失败。均未写入源码，随后停止该脚本链，改直接补丁。首次联合调度因守卫漏认真实客户端断连而拒绝，0测试执行；依据原raw的Abort disconnected request与空闲GPU样本修正守卫后才执行上述唯一测量联合验收。没有反复性能重试或模型推理。

输入测试/b21-json-handoff-20261018-r1/manifest.json，SHA256 396e7f14dbaeb4648c3ab298f41e4bd706a9e1d237cf53dfa01419810fcedd9d。源为历史SSD/t0-read-amp-20261017T1145Z的独立inode副本；所有实际读取/输入hash、冷/热控制、stdout/stderr、错误均先记后做。探针构建后台SM75/-j36成功。证据logs/b21-publish-hash-20261018T1402Z/JOINT-SESSION-MEASURED-RESULT.json与EXPERIMENT-CLOSEOUT.json；SESSION-T0-BUILD.json为构建收据。

本轮未构建生产库、未部署、未启停、未回退源码、未发任何模型请求。线上仍a8e397b6/68557a2f，服务276244、监控276247（到期另核对），最新用户验收仍108544token/14878.902tokens/s、7295.162ms。当前源码HEAD包含未达本轮收益门槛的实验，绝不能把它当已部署/已验收通过版本。用户要求失败即停、回退须明确指令，因此实验仅提交封存；是否回退源码后继续发布Record/adopt方向需用户决定，不擅自reset/clean或丢弃改动。


## 2026-10-18 22:25 +08 用户要求本轮直接实测

用户最新原话“我要实测，不达标再决定”：候选代码7d9ae33c、源码d0ed5c0f已19项正确性通过，按用户指令直接构建并部署一次，开启监控、ready后通知实际请求。旧的“冷/热均至少5%才部署”仅代理离线筛选，本轮不再阻止实测；原离线结果保留，不改写为通过。最终20K目标不变；实测后由用户决定是否保留或回退。

生产后台构建SM75/-j36进行中，旧库68557a2f已cp验SHA再mv保inode，旧服务276244仍运行；本轮run为logs/b21-json-trial-20261018T1425Z。服务参数沿用、输入仍由用户实际请求，不重跑已完成离线探针、不修改缓存或格式。构建/部署失败即时报告，不自动循环重试。


## 2026-10-18 22:31 +08 JSON复用候选已部署、等待实测

用户“我要实测，不达标再决定”已执行：代码7d9ae33c（构建源码HEAD d0ed5c0f，后续仅文档74d2cb47），生产库SHA256 0e901bd8cf73c4eb806645bde7bba3dd4c14232004810acb738726af24a784ad，inode131758577。后台SM75/-j36构建成功、Built target fastllm_tools、error_lines0；增量编译器峰值2，如实记录，不写成36个同时编译。旧库68557a2f已cp验SHA后mv保inode。

服务348849、监控348852（每2秒，3600秒），8080已ready、/v1/models HTTP200、KV池818688；实际映射新inode、raw/server无ANSI，新增cache_read_json_profile/cache_read_session_profile格式已在新库确认。原配置argv逐项一致，原服务停止1次/新native启动1次，监督器无失败，未代发推理，未重跑离线测试，未回退或清理缓存。已通知用户现在可以实测。

日志与完整命令logs/b21-json-trial-20261018T1425Z/；ready-loaded-service.json为就绪收据，PRODUCTION-BUILD-RESULT.json为构建收据，USER-AUTHORIZATION.json保留最新指令。离线cold4.61%/hot6.38%数据与未过代理5%筛选的事实保持，但不再阻止用户本轮实测。20K性能尚未证明，候选无已知实际请求结果；上一版14878.902tokens/s不移植给候选。实测不达标时先报告，由用户决定是否保留或回退，不自动启停。已验证回退标签checkpoint/b21-14k9-20261018T1402Z仍保留。


## 2026-10-18 22:34 +08 JSON复用候选实际恢复18871.140tokens/s

用户实际请求c873e2e73e5749958054ea0cdc6c2ac8，输入121265token，L3→L1有效复用120832token、miss433token，status=ok、输出409token。代码7d9ae33c/库0e901bd8。native restore_tokens_s=18871.140，总恢复6403.005ms，read2610.388、import3790.389ms。20K仍未达成：本规模需≤6041.600ms，还需减少361.405ms；不自动回退，实测结果交用户决定。

472块JSON全部复用、parsed_blocks0。新native session计时store2607.664/build1.941/total2609.605ms，确认元数据交接实际生效。host至H2D1822.819ms，其中state134.310、ReadMany429.602、assemble187.136、H2D802.378ms；assemble_bytes3959422976B（每token32768B），compare_bytes0。publish1929.547ms，其中identities243.834、lease27.337、callback628.370、adopt568.859、commit341.213ms；publish包含在import中、commit包含在publish中，不重复加总。

与上一版主参考108544token/14878.902tokens/s/7295.162ms相比，本次多恢复12288token（+11.32%），速度+26.8315%，总时间少892.157ms。read3952.559→2610.388（-1342.171ms），import3340.598→3790.389（+449.791ms）。checkpoint/token量/冷热不同，属于真实记录对照，不能宣称严格同输入A/B或全部收益均由一个改动造成。

物理I/O宽包围UTC14:33:52.711152至14:34:01.431025：进程read_bytes394874880B，NVMe771240扇区=394874880B；rchar4690593381B、verified_payload4102453595B。是物理SSD与系统页缓存混合供数，载荷仍主要页缓存，不是全冷SSD验收。上一版物理读取216KiB，不偷换为相同冷热条件。后续a1568a298a534869b0d89e16cd80f147为L1命中，单独处理，不把其manifest后台读取算入本次SSD恢复。

经验：28块离线样本冷4.61%/热6.38%不能替代472块实际请求；此前代理5%筛选不应阻止用户指定实测，更不能取代用户20K目标。离线正确性/小样本性能/整机实测必须分开报告。原未过离线筛选数据保留，不改写；本次实际改善也不外推为全场景保证。

原始证据logs/b21-json-trial-20261018T1425Z/user-request-1-result.json、user-request-1-events.jsonl、raw.log与2秒监控。服务348849/监控348852持续运行，未重新构建、启停或回退，未代发任何推理请求；已立即向用户报告速度与361.405ms差距。


## 2026-10-18 23:10 +08 复用块验证、元数据存活与三版CPU证据

已验证回退点926dac6a/tag checkpoint/b21-18871-before-audit-20261018T144931Z保持。阶段代码a4893674先消除同一immutable Json重复ParseBlockRow/内容摘要，消费后move掉预取Refs，只保留KV；最终代码a90ac85a进一步令manifest在store临时对象释放后才组装KV，复用同链已成功的验证结论；完整恢复仍复用预解析JSON。每个块仍在producer做链键/内容摘要校验，record与payload SHA256、H2D/同步/线程数/格式/发布事务不变。

第一轮联合111进程证明CPU收益但旧约10MiB元数据内存增量未去掉，保留证据未部署。针对已测未解决的存活问题修改源码后，最终修订做一次完整联合111进程验证，未调参重复相同源码；包含20组会话控制（7root full/manifest、错误身份/key、取消、损坏和4线程/窗口12跨3窗口），7项块形状/链/内容摘要负控制，以及冷热各4组三版交错与两种metadata规模各4组三版交错。

最终相对当前18.8K代码：cold399.408034→269.4265725ms，hot340.6151085→214.473321ms；manifest小256.9419675→197.6397225ms、大334.389252→251.627923ms。loadCPU分别2646.3705→2500.424、2857.7835→2726.252、271.6335→211.1665、353.4155→268.5955ms。full整体maxRSS720970→720842KiB、721068→720982KiB；manifest整体maxRSS59508→53510KiB、75794→65896KiB。所测time/CPU/peakRSS/residentRSS均未比用户留档18.8K版本更差。

对更早preJSON e2c5329f不能称绝对零成本：大manifest整体maxRSS65318→65896KiB（+578KiB），after-loadRSS65938→66022KiB（+84KiB），原+10MiB量级已明显降低但残差保留；full load阶段peak较preJSON仍约+2MiB，而整体peak下降约6MiB。最终报告resource_cost_observed=true是对preJSON的严格差值，不等于比当前线上更差，不改写该事实，也不再以自设5%筛选阻止有证据的实测。全GPU/并发/写盘/输出正确性和20K仍需独立证据，不宣称全局无退化。

测试计数证明正常28块由legacy/current各56次ParseBlockRow降为candidate28次（每块一次），同样缺字段/错误链/错误内容均fail closed；state指纹/顺序和每个载荷SHA逐项一致。输入测试/b21-metadata-validation-20261018-r1/manifest-with-pipeline.json；原始证据logs/b21-metadata-validation-20261018T1453Z/及manifest-lifetime/，最终JOINT-RESULT.json与CPU-DELIVERY.json。探针后台SM75/-j36，测试无GPU/模型请求、无线上cache操作。

准备清单曾因多余括号SyntaxError在执行前失败，已报告，未开始测试或改现场；原始stdout/stderr保留。源码自审/三版CPU范围通过后按用户持续授权构建最新版本、部署一次并监控通知实测；不得因CPU比例直接报生产tokens/s。


## 2026-10-18 23:17 +08 元数据验证/存活候选已部署

当前代码a90ac85a（含a4893674），源码构建HEAD5b52b106；库SHA256 99bd5a4bc78234243dc0defad0ad3b5c0dfa16386cca5c515440a3ab935e7fe6，inode131758730。生产后台SM75/-j36构建成功，Built target fastllm_tools、error0；本轮增量编译器峰值1，如实记录，不为制造36编译器做无意义全量重编。旧库0e901bd8已cp验SHA后mv保inode，回退点checkpoint/b21-18871-before-audit-20261018T144931Z保持。

服务420430、监控420433（每2秒，3600秒），ready/8080、/v1/models HTTP200、KV池818688、实际映射新库、raw/server无ANSI。旧server348849停止1次，新native启动1次，监督器无失败，无自动回退；服务argv与原版逐项相同。代理没有推理请求，只有model-list readiness读取。已立即通知用户现在可实际请求。

完整run logs/b21-metadata-deploy-20261018T1511Z/，ready-loaded-service.json、PRODUCTION-BUILD-RESULT.json、deployment-command.json保留对应原始收据；最终CPU证据logs/b21-metadata-validation-20261018T1453Z/manifest-lifetime/JOINT-RESULT.json。CPU联合范围通过、相对当前18.8K所测全部time/CPU/RSS不更差，不等于全GPU/预填充/解码/并发/写盘无退化证明；preJSON约0.6MiBmanifestpeak残差及full阶段peak差值已记入前节，不删改。新版端到端尚无用户实测，不能把旧18871.140或CPU百分比当新版速度。


## 2026-10-18 23:20 +08 元数据验证候选实际19728.365tokens/s

用户请求01f7ba77c84e4bc99d3ad758933fb162，代码a90ac85a/库99bd5a4b；输入124235token，L3→L1有效复用122880token、miss1355token，status=ok，输出388token。原生恢复速度19728.365tokens/s，总恢复6228.595ms（read2335.043、import3891.498ms）。没有达到20K；本规模必须≤6144.000ms，仍差84.595ms，不能四舍五入或按接近目标算通过。

上一条120832token/18871.140tokens/s/6403.005ms，本条多恢复2048token（+1.6949%），速率+4.5425%，总时间少174.410ms。read2610.388→2335.043（-275.345ms），import3790.389→3891.498（+101.109ms），其中publish1929.547→2027.633（+98.086ms）。保留增加段，不把读取下降称全局无退化；token/checkpoint/冷热不同，非严格生产A/B，不能把全部4.54%归因为代码。

480块JSON全部复用，parsed_blocks0；session store2332.005/build2.192/total2334.198ms。host至H2D1819.230ms：state91.485/ReadMany447.656/assemble193.389/H2D824.000ms；assemble_bytes4026531840B（32768B/token），compare_bytes0，segment_visits491520。publish2027.633ms：identities259.187、lease28.761、callback677.395、adopt564.725、commit361.659（prepare130.737/alloc191.186）ms。publish⊂import、commit⊂publish，不能重复加总。

物理读盘宽包围UTC15:20:04.634106→15:20:13.371695：进程read_bytes98304B，NVMe192扇区=98304B，rchar4762457624B、verified_payload4169931555B；载荷几乎全部系统页缓存。上一条候选物理394874880B，所以不能当相同冷/热，更不能说冷SSD已达19728。跨事件单调时间约6226.669ms与total6228.595ms计时边界略有差别，tokens/total算19728.365707与native值在显示精度内一致，未混入L1速度或输出速度。

原始证据logs/b21-metadata-deploy-20261018T1511Z/user-request-1-result.json、user-request-1-events.jsonl、raw.log与2秒监控。服务420430/监控420433保持，未发额外推理、未构建/重启/回退。CPU111进程非退化范围与preJSON残差仍按上一节，不把这次status=ok当完整模型语义/预填充/解码/并发/写盘全局保证。
