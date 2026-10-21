> **2026-10-21 最新交接：用户仍报告空转，实机修复未闭环。** [唯一当前完整交接](inference-stall-handoff-20261021.md) · [完整新窗口提示词](inference-stall-next-window-prompt-20261021.md)。旧“已完成/已部署/唯一入口”均为历史。新AI先只读重核，不据旧授权自动运行变更。

# Debug证据修复实际部署与监控（2026-10-20）

记录时间：2026-10-20T15:51:00.731969+00:00。

## 用户授权与执行

用户最新连续明确命令“现在立刻马上部署并且监控”，覆盖此前仅由用户启动部署的边界，仅授权本次一次部署与监控。先只读查重：8080无监听、无FastLLM服务/显示进程、GPU0–9均无计算进程且显存0，所以没有停止任何旧进程。按已审查DEPLOY-ZH.sh只启动一次，后台不占会话，不代发用户推理请求。

## 已核实运行现场

- 启动日志23:48:55出现Uvicorn ready；8080 LISTEN。
- launcher284801 / server284807 / colorizer284806。
- 新构建：build/debug-evidence-repair-20261020-r1/production。
- 原生5a4b2d04 / Pythonb8e46241。
- 实际映射新库inode131741574、112907112bytes；SHA256 d28cc597620a4f72a93e9b4822a16dedba663b5e4d383cc93741d90998094e7d。
- 实际PYTHONPATH与LD_LIBRARY_PATH指向新包，100个Python文件SHA匹配；--mode user --user-language zh；后端观测debug、缓存日志debug、DIRECT_IO0。
- 原部署TP0–3/draft4/GPU0–4/FP8/L2 16GiB/SSD20261020/PState参数保持。
- 日志目录：logs/user-deploy-debugrepair-20261020T154610621587450Z-284801/。server.log/raw.log完整底层英文debug，user.log中文投影。
- 启动核验未见Traceback/CUDA error/OOM。没有助手发起的推理请求，不能称断连实机验收已完成。

## 监控

监控独立后台运行，每5秒、2小时，仅采样不修改服务。资源包括各GPU利用率/显存/计算PID，服务RSS/峰值/匿名页/文件页/swap/IO，主机MemAvailable/Swap/PSI/cgroup OOM，端口；增量关联raw请求阶段/终态，标记终态后心跳与15秒无进度并资源空闲的待查告警。告警不是自动死锁诊断，不自动启停/回退/清缓存。

运行目录：logs/debug-evidence-deploy-20261020T154610584958Z/monitor/，PID与状态以RUNNING-RECEIPT.json/LATEST.json为准。首轮monitor曾误把pstate controller当请求产生空闲告警，原始保留，监控器正在收紧实际请求筛选，服务不受影响。最终修正收据另附，不以误告警诊断服务。

## 验收与保护边界

此次完成实际启动/映射/配置核验；断连后终态、心跳停止、真实GPU推理与性能仍待用户请求。客户端/代理超时来源和插件源码归责未闭环。生产SSD只由本次正常服务按配置打开，无手工清理/重建/恢复；master保持5aeae878，57项历史evidence删除保持未暂存。

原始部署与核验：本次运行目录LAUNCH.json、launcher.log、verification/DEPLOYED-ARTIFACT-VERIFICATION.json；脚本内launch.jsonl和全局actions.jsonl逐项fsync。

## 监控与部署阶段收尾（2026-10-20T15:51:55.482449+00:00）

独立监控已修正控制器事件误分类并连续三轮成功，仅监控进程替换，服务/显示进程未动；原误告警和撤回记录保留。现监控PID289253，每5秒，截止2026-10-20T17:49:14Z（本地10月21日01:49:14）。当前记录真实用户请求0；启动核验通过，推理与断连收尾实机验收仍待用户发起。

最新PID284807/284806、8080与实际库SHA再次核对通过；master仍5aeae878。最终收据 logs/debug-evidence-deploy-20261020T154610584958Z/DEPLOYMENT-RESULT.json。user日志路径 logs/user-deploy-debugrepair-20261020T154610621587450Z-284801/user.log；完整debug为同目录raw.log/server.log。


## 2026-10-21 用户换AI完整交接：空转未闭环

唯一当前入口 docs/inference-stall-handoff-20261021.md；完整提示词 docs/inference-stall-next-window-prompt-20261021.md。用户最新仍报告空转，原故障/性能回退没有完整实机闭环。代码修复/CPU/build/ready不等原卡死根治。
09:27:28(+08)快照：139495/139496/140878 alive，8080归139495、实际新库d1a88100…40fb489a；六请求API ok/native_closed，用户仍报告客户端空转，需同public ID/时间对齐，不能否认用户或混用旧71839。
本轮仅只读/全部相关文档/中文本地交接提交，不再代码/构建/启停/推理。下一AI先重核，再由用户指定动作。master5aeae878未改，57历史删除不暂存；完整证据/原失败/权限/监控到期无通知/master未同条件GPU A/B均在当前入口与handoff-current快照。


## 最终交接时点更正：监控已经到期，未自动续开

2026-10-21 01:41:50.203427 UTC / 09:41:50.203427(+08)只读最终核对：API139495与中文user139496仍存活，140878进程已不存在。monitor-r2/STOPPED.json实际记录01:39:15.684070Z“Requested monitoring duration completed; API left running”；最后样本360在01:39:10.734487Z，success=true/backlog0，六个已结束请求relevant=false。本次没有续开监控，也未重启服务或发请求。此条覆盖前面09:27“监控尚在运行”的历史时点；不能再声称当前有后台5秒资源监控。服务debug/raw与请求内15秒诊断配置仍保留，但不把这等同新的实测保证。新AI若要续开只读监控，先向用户准确说明当前已到期，不能据旧30分钟授权自动续开。原始FINAL-TIME-CHECK.json保存在ledgerphase/handoff-current，旧快照未改。
