# 活跃请求停滞诊断：实施与验收（2026-10-21）

记录时间：2026-10-20T23:40:41.863675+00:00。

## 用户授权与固定边界

用户明确“立刻马上开始修复，然后在构建文件夹先的新文件夹下重新构建并且实测”。本轮在feat/inference-per-second-status-20261020继续，master5aeae878不动。当前生产8080、PID8958/8959、新版库d28cc597及生产SSD20261020全部保护。允许本次GPU5–9独立短验收，不据历史授权代发生产长请求或替换生产服务。

构建根build/debug-evidence-stall-20261021-r1，证据logs/debug-evidence-stall-20261021-r1，测试18081，专用SSD/debug-evidence-stall-20261021-r1。两请求最多8192输入tokens、16输出tokens、90秒/请求，启动上限240秒；不重跑长定位。

## 要修复的明确缺口

旧版已修断连后假处理中，但活跃请求真正长等待时只见每秒无进度/资源，不能保证知道操作与等待对象。旧版心跳provider查询或reporter锁可能自身堵住，故在相同线程增加更多print无用。不能用“完整保存现有输出”宣称完整采集所有必要事实。

## 一次完整实施

- 原生独立try-lock诊断registry与真实operation/resource/tid/start/end，真实关键锁/任务等待点RAII标记；读端不借用ResponseContext、不拿模型/cache/status锁。
- 原生entry backtrace按同代次/operation/resource/tid首次有界采集并保留原采样时间和栈范围；明确它不是卡住当下的完整原生栈。
- Python独立watchdog不依赖reporter/provider锁，记录无进展、清理请求等待、Python线程栈、/proc线程等待信息、模块映射和权限/采集失败；写日志专用目录并fsync，诊断条数/字节有界。
- default off不启用请求诊断，不添加startup/空闲请求采集，不改user数值/语言/缓存匹配规则，不加GPU同步。

## 提前复现判定与联合验收

CPU可以提前复现：真实mutex等待、provider阻塞、finish等待、sink不可用、进度恢复、代次复用和观察者注销。完整native+Python实现后一次联合gate，失败留痕后只定向修正受影响项。先CPU，再fresh SM75/-j36 build，再一次GPU5–9 T1联合normal image完成与另一image客户端取消，验证真实栈/等待证据与终态后无心跳，不制造真实GPU死锁。

已有测试素材prompt.txt严格UTF8解码失败，实际GB18030，原失败保留；用strict GB18030前8物理行并记录全文件/实际输入SHA，不使用替换字符。模型/图片tokenizer仅CPU输入核对，正式请求来源仍测试目录。

当前状态：native/Python/运行协议三代理并行实现准备；无本轮GPU服务/请求启动，尚未联合验收或生产构建。不可宣称卡顿根因已修或实机通过。


## 2026-10-21 活跃请求停滞诊断：CPU阶段完成

已完整接入独立native try-lock诊断registry、真实operation/resource/tid/start/end、64KiB ABI及独立Python watchdog。普通status/reporting/logger阻塞仍可直接fsync诊断sidecar；实际等待线程优先于128线程上限，记录当前Python栈、/proc线程等待与maps原始证据。默认off/user不启用诊断，debug仅活跃请求启用。

联合CPU/T0：140项，0失败、0错误、1跳过（源码树无原生库的NativeContextLengthTest）；新native真实mutex和18项独立watchdog均通过。原始证据logs/debug-evidence-stall-20261021-r1/joint-r1/RESULT.json。尚未构建或GPU验收，不能宣称卡顿根因已修。

限制：native入口栈8帧/最多16类，可能由早期标签耗尽，明确标记label_budget_exhausted；入口栈不是当前native用户态栈。TP/L2部分后台线程未关联request operation，依赖有界进程线程证据。系统UTC同步未核验，时钟来自实际OS，不承诺外部绝对时间100%准确。

下一步新build/debug-evidence-stall-20261021-r1/production，SM75/-j36并启用离线行号符号；冻结commit后不得动源，构建后一次GPU5–9隔离T1（18081，最多两请求）。生产8958/8959、8080与原build/cache不动，master保持5aeae878；57项历史删除不暂存。
