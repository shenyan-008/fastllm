# 新窗口入口（2026-10-17）

最新接续先读[唯一方案第 18 节](request-observability-contract-20261016.md)：用户拒绝结构化调试行，要求人类友好的核心显示；该 formatter 未实现。`965e48ea` 仅未接入原生计量头文件草稿，源码定位断言失败后停止，未构建/测试/启停服务。此前投影机制通过不能写成可读性通过；本批只读看到用户 PID330941/330942，旧 PID 只作历史。

唯一方案：[`request-observability-contract-20261016.md`](request-observability-contract-20261016.md)。最新实际 user 服务状态在第 17 节，构建在第 16 节；其余文件只保留指针和当前状态。

```text
接手 /mnt/nvme/LLM/0925 的 FastLLM 请求观测任务。
源码：/mnt/nvme/LLM/0925/fastllm-pstate-accesslog-silent-20261015
分支：fix/pstate-accesslog-silent-20261015

先读父级/源码 AGENTS.md、唯一方案全文、AGENT_HANDOFF.md、TASK_STATUS.md、handoff、本入口及流式定位的 logs/actions.jsonl。每次行动先实时留痕；核对 git status --short --branch、git diff --check、git log -5 --oneline，不覆盖现有改动。

最新用户要求：user 是 debug/raw 精简显示的子集，现有颜色不能动。实现/关联测试2357cfbd，旧断言修正b782b26e；最新文档以当前HEAD为准。
本批已经构建并真实短测：27项host/T0全通过，原命令debug服务两个真实请求均HTTP200、各输出32token；同源user投影通过。详细输入哈希、build日志、实际加载maps/inode、raw切片与终端证据见唯一方案第16节。

build仍为 /mnt/nvme/LLM/0925/build/request-observability-20261016
新库SHA256：3194cae73d2cf9a9d9578111f71870b344a86ca36e7ed2eb9a89254505f33f44
最新按用户明确授权停止旧debug并切换到实际user服务，PID319645、colorizer319646保留运行；8080、GPU0–4、原SSD/r8日志、818688-token容量不变。接手必须重新检查，不自动启停，不将快照当成永久状态。

第17节补齐实际native user环境GPU服务：两个真实请求HTTP200，各输出32；实际终端捕获与同源raw投影逐字一致，完整日志与原颜色验证通过。没有修native速度，也没有完成所有缓存/性能合同。不要写成全任务完成。后续范围按新用户指令收敛；没有新源码不重复构建或验收。
多模态追加图片P0既有实现22611e85与验收有效，不重复无变化的图片矩阵。SSE写出测速、reasoning/answer分账取消，不问A/B、不猜数。

完整部署直接命令以第17节最新user模式为准：第13节原命令只改FASTLLM_OBSERVABILITY_MODE=user与colorizer --mode user，不换用户SSD/r8日志/GPU/端口/容量、不改包装脚本。旧严格性能门禁+0.734%仍失败，不原样重试、不放宽。不要运行旧p0_supervisor.py的main。
禁止改fastllm/master或受保护旧build、push/reset/clean、覆盖历史日志/SSD、长跑定位或增加模型计算/同步/SSD读取来换命中。
源码自审后才构建，沿用固定build与Cache，显式SM75、make -j36；实机前先host/T0提前复现，输入只读测试目录并实时记录来源。阶段结束中文本地checkpoint，失败即报即停，不重试同一失败路径。
```
