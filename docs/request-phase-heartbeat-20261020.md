# 请求全阶段每秒状态修复（2026-10-20）

代码检查点：`0c97b019`，分支 `fix/request-phase-heartbeat-20261020`。唯一源码仍为 `/mnt/nvme/LLM/0925/fastllm`，master 保持 `5aeae878`，未自动合并或部署。

## 已实现的范围

新增 debug/raw 事实事件 `category=progress event=phase_status`，user 仅复制其字段。Python 准备阶段由独立线程每秒观测，不依赖 asyncio 回调；native 由独立线程观测已注册公开请求。覆盖消息/媒体准备、SSD lookup/read/import、Vision 编码后 executor 恢复、文本 embedding、特征合并、位置准备、实际 forward、草稿状态追加、预填充/解码及 scheduler 等待。

`phase_elapsed_ms` 为当前阶段经过时间，`idle_ms` 为距上次明确阶段/完成计数更新的时间，不是GPU空闲检测，也不是完成百分比。只有实际已完成的计数才记录 `completed_tokens/total_tokens`；不可用时为 `unknown`。原 tokens/s 计量公式未修改。

Python 定时器在 native 注册前关闭；native 不持有模型/context指针，临时 ResponseContext 析构不结束真实句柄。注销携带 public ID，防迟到清理删除复用句柄。输出在状态锁外完成，取消/Finish 不等 stdout；已在写的快照可在取消后完成，但保留原身份、generation及观测时间，不伪称严格零尾事件。off 不启动观察线程，未注册的 warmup 不输出心跳。输出管道本身阻塞时不能承诺终端仍准时显示。

## 本次一次联合 CPU 验收

证据根：`/mnt/nvme/LLM/0925/logs/phase-progress-fix-20261020T013307419007Z`，所有操作先写 `logs/actions.jsonl`。探针在全新构建子目录经后台 CMake、SM75、`make -j36` 编译，off/user/debug 三模式全部通过，包括真实一秒无回调、并发、计数、未注册静默、复用句柄和 stdout 饱和清理时限。

Python 联合收集85项：实际执行83项（两个 native context 测试因源码树没有动态库而未执行）；原首轮4个上下文错误子用例报错，堆栈为成功收尾访问未赋值的 `usage`。修正为仅成功分支执行成功收尾后，受影响的错误处理/usage10项一次复验通过；其余已通过项未重复运行。原失败记录完整保留，不改写为首轮全过。3项生命周期/多模态边界静态控制通过。原始 raw保留、加载透传、无ANSI、工具事件顺序、user字段来源和原值、既有推理API等检查属于本次范围。

## 当前限制与交付边界

此前用户请求在 `vision_encode_end` 后停住，CPU线程忙转、GPU利用率为0。图片缓存HIT和冷MISS均出现过，不能认定L2或图片缓存是根因。当前无 native 堆栈证据（perf被系统权限拒绝），本次补充可见边界，未修复或证明解决该卡死。不得自动改锁/调度/模型计算或声称没有其他问题。

本次未更改缓存默认值、L2、SSD目录、模型、GPU映射、预填充/解码算法；未发起GPU请求、未启停服务。用户实机请求仍只由用户发起。生产构建路径为 `/mnt/nvme/LLM/0925/build/request-phase-heartbeat-20261020T015356058857Z`，构建在后台进行；构建完成和产物验证另记实际收据，不以CPU验收替代实机验收。


## 2026-10-20 本批新构建与产物验收完成（未部署）

记录时间：2026-10-20T02:04:46.123579+00:00。代码检查点 `0c97b019`；修复分支 `fix/request-phase-heartbeat-20261020`，master 仍为 `5aeae878`。全新构建 `/mnt/nvme/LLM/0925/build/request-phase-heartbeat-20261020T015356058857Z` 已成功，后台 `make -j36 fastllm_tools`，`CMAKE_CUDA_ARCHITECTURES=75`，error行0、峰值69个编译器进程，实际库仅SM75。新库SHA256 `127aea60868925635b34affa31fe0f19ffda092371e103a886adf0b02902b512`；165项打包文件与源码逐项相同、动态依赖无缺失、按public ID注销ABI符号和直接部署命令语法检查通过。日志仅在logs，所有编译产物/临时文件均在build的新子目录。

CPU验收最终范围详见 `logs/phase-progress-fix-20261020T013307419007Z/CPU-FINAL-RESULT.json`，产物收据为 `ARTIFACT-ACCEPTANCE.json`。首轮Python失败及受影响10项复验均保留，两个native context测试未执行；不写成首轮全部通过或全部功能验收。当前未部署、未启停现有服务、未发GPU推理请求，卡死根因和用户实机表现未验收。用户自行部署的完整直接命令保存在 `logs/phase-progress-fix-20261020T013307419007Z/DEPLOY-COMMAND.txt`，使用本批新构建、L2 off、系统页缓存和用户指定的SSD/20261019；未代执行。
