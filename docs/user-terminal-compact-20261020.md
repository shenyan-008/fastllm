# User 终端精简修正（2026-10-20）

当前阶段：投影精简、中英文切换、68 项联合 CPU/CLI/真实 raw 回放和独立脚本打包已完成；未切换运行实例。原生库、采集、服务与运行 build 未修改。

用户实际反馈：每秒状态过长，GPU/RAM/window/sample-age 为诊断，不应进入 user。此前把资源诊断与容量全部拼接到每秒主行，属于显示范围收敛不足；先前“user 可以带资源”的讨论不能覆盖用户此次明确要求。

修正范围：
- user 每秒主行仅阶段、真实速度、完成/输出 token。
- GPU 列表、GPU max、显存、进程/主机 RAM、资源状态/样本年龄、原生测量窗口/年龄全部退出 user 白名单，debug/raw 保留。
- 容量与进度分行；首次、阶段切换、容量状态变化、结束时复制同一原始事件中的容量字段，不在 user 重算或查询缓存。
- 加载原文、缓存结果、真实预填充汇总、TTFT、工具、完成、警告和错误保持；每秒状态及同秒多条事件保持。
- 仅修改 Python 投影和测试，不重编原生库、不修改运行 build；独立显示脚本打包在 build/user-view-compact-20261020-r1。
- 验收一次联合投影/颜色/raw 合同与用户本次 a9a8cf8a 真实 raw 回放；不发模型/GPU 请求，不启停服务。

运行现场只读核对：服务 35673/8080，colorizer 仍为 inference-status-repair-20261020-r1 中的旧脚本；本次不热改运行文件。


## 用户追加：user 中英文切换

记录时间：2026-10-20T11:24:45.755062+00:00。用户明确要求只对 user 增加 en/zh 切换。新增 --user-language en|zh，默认 en；只翻译 ready 后 user 固定标签（终端与 user.log），输入/输出/模板/ID/数值/原始错误消息不翻译，加载与 debug/raw 不变。该明确要求覆盖此前“所有运行时终端英文”中 user 固定标签的限制，其余原始英文要求保持。

精简显示首轮 62 项中 61 通过，1 项发现同一视图配额更改未触发容量更新；已补容量配置变化触发。用户此时追加语言功能，语言与精简修正一起完成后统一验收，原始首轮结果 JOINT-RESULT.json 与真实 raw 回放保留。

## 最终收据

记录时间：2026-10-20T11:28:10.448938+00:00。代码检查点 23928787：精简用户终端并支持中英文切换。

- user 每秒主行仅阶段、原生速度和完成/输出 token。容量独立成行，在首次、阶段/状态/配额变化时显示。
- GPU 列表/利用率/显存、进程/主机 RAM、测量窗口、资源/原生样本年龄只保留在 debug/raw。
- --user-language en|zh，默认 en。仅 ready 后 user 终端及 user.log 固定标签翻译；原始数值/时间/ID/错误详情/用户与模型内容、debug/raw、加载阶段不变。
- 68 项联合 CPU/实际 CLI/颜色/日志/投影检查通过，0 failure、0 error、0 skip。先前 62 项中一项配额刷新遗漏已修正，首轮 JOINT-RESULT.json 原样保留。
- 用户 a9a8cf8a 实际 raw 回放：68 原始状态事件 → 68 简短 user 主行、5 独立容量行，资源诊断完全退出 user，原始 raw 字节流无损。
- 新独立显示脚本：build/user-view-compact-20261020-r1/terminal_colorizer.py。
- 脚本 SHA256：a291bf0b6f71879c75c960f11ae4553512c6d3fcd6bd50f30873b3a683bf084b。
- 原生库继续使用 build/inference-status-repair-20261020-r1，SHA256 4d7a66bbe8d9a07d30d8caf2393086dc87dd5442899d46be561059ac3dd75102，未重编。
- 运行 build 的旧显示脚本逐字保持 a7fa5549 版本，没有热改。当前运行实例不会自动变成新显示。
- 中文完整部署命令：logs/user-view-compact-20261020-r1/DEPLOY-ZH.txt。
- 英文完整部署命令：logs/user-view-compact-20261020-r1/DEPLOY-EN.txt。
- 两份命令均 bash -n 通过，未执行。服务35673未启停，GPU/模型请求0。
- 验收证据：logs/user-view-compact-20261020-r1/JOINT-LANGUAGE-RESULT.json、REPLAY-LANGUAGE-RESULT.json、ARTIFACT-RECEIPT.json。

显示示意（来自同一已记录速度与 token 字段）：

    [a9a8cf8a] [timestamp] 原生解码 | 68.570 tokens/s | 475 输出 tokens

只改变显示投影；真实 GPU 计算/缓存失效根因/B21/长上下文目标不因本次显示修正关闭。


## 用户真实请求计量核查补充

> **2026-10-20 用户实测准确性核查：** [9b4b9dca计量核查](request-metric-accuracy-9b4b9dca-20261020.md)。主要token/30项速率复算一致，但SSD恢复耗时标签、收尾伪“容量不可用”、最近块速度口径和容量快照刷新存在已确认缺口，未修复；不能宣称全部显示准确。仅日志/源码核查，无新请求或产品改动。

本补充保留先前68项CPU/回放通过的有限范围，不把它扩大为真实收尾生命周期或所有计量标签准确验收。产品代码未修改。
