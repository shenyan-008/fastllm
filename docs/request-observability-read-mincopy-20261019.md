# B21 记录载荷直读候选与验收边界

运行时提交005f059a：仅以preadv把完整物理记录的头、payload、对齐尾读到独立缓冲，避免整条physical字符串再assign复制payload；完整读取和短尾拒绝、记录/对象校验、16worker、格式和发布事务不变。尚未构建生产库、未部署。

基线c21ff7c4（生产代码10f167b2/lib491f6193）。代码候选已完成94项真实record函数控制（独立byte oracle、padding/short/EINTR/partial/EIO/FD关闭）。修正旧测试对空日志要求0<0的无效断言后，13项真实store控制的base/candidate均通过。非空日志仍要求严格缩小，未改写盘/压缩生产逻辑。剩余74个CPU子进程联合完成，含2个store进程和72个ReadSession进程；7root full/manifest、缺键/错身份/取消/损坏、多窗口内容顺序校验通过。

4组交错中位数：冷完整ReadSession265.2829295→248.554907ms，CPU2446.192→2155.433ms，peak721396→720660KiB；热211.844335→178.816623ms，CPU2713.0785→2366.9885ms，peak721428→719796KiB。冷物理375554048B，热0；取回对象顺序、state指纹与每段SHA一致，不外推生产tokens/s。两种manifest时间/CPU/peak下降，但大manifest结束驻留65948→65988KiB（+40KiB），没有全维度非退化结论。

用户选择“先定位40KiB，暂不部署”。当前停止生产构建/部署，仅定位该残差；不重复完整性能矩阵。不把40KiB自行称噪声或已接受代价。

失败如实保留：首次对象目标未继承SQLite include导致构建失败，修正target依赖后后台SM75/-j36成功；两次functions内存状态失效均在执行命令前失败；初次联合在基线store断言0<0停止，ReadSession-only调度脚本路径拼接错误又在首个子进程执行前停止。后续具体修正测试后完成联合；旧失败文件不覆盖，不把初轮记作通过，不丢候选。

原始证据logs/b21-read-mincopy-20261019T0040/COMPLETION-RESULT.json、001-record-source-controls.stdout.log、所有逐进程stdout/stderr、冻结输入manifest与SHA（测试/b21-read-mincopy-20261019-r1）。准备阶段曾有一次直接源码读取未经过行动记录包装，已停止该未记录方式，此后使用落盘audit.py；该事实不能补记成先记录。

本轮最新现场核对UTC22:48：旧481968/486412不可见、8080无LISTEN；没有服务启停动作，退出原因未知，不能沿用旧ready或通知可实测。当前安装库仍491f6193。19728回退tag/99bd5a4b双备份保持；19470前读优化tag为checkpoint/b21-19470-before-read-20261019。


## 2026-10-19 驻留内存残差定位

用户选择先定位大 manifest 结束驻留内存中位数 +40 KiB，暂不部署。针对同一大 manifest 做两轮交错 A/B，在 P（进程初始）、B（Load前）、L（Load后）、C（关闭cache后）四个暂停点读取 /proc/<pid>/smaps、smaps_rollup、status、maps、task syscall；只冻结自有CPU诊断子进程，无服务信号。输入与输出state/manifest guard一致。

原始四组结束RSS +40 KiB来自不同启动布局：Load前RSS本身已有差异。精确快照显示候选在L点总RSS相对基线 −56/−20 KiB，PSS −25/−61 KiB；C点总RSS −8/−24 KiB。两轮均见[heap]约−25.45 MiB、anonymous_other约+25.46 MiB相互抵消，属于分配器/匿名映射布局变化；候选没有可归因的稳定RSS增长。候选二进制仅比基线text增加592 B，不能解释40 KiB。该残差已定位为测量布局噪声，未发现本改动的内存牺牲。

证据：logs/b21-read-mincopy-20261019T0040/rss-diagnostic/RESULT.json及各stage smaps/status/maps/task文件。该诊断没有新增性能矩阵、生产构建或服务动作；用户此前选择“先定位40 KiB，暂不部署”仍有效。运行时收益/正确性结果见本run COMPLETION-RESULT.json：记录94控制、ReadSession 74子进程通过，冷/热load分别节省16.728/33.028ms，候选CPU和peakRSS下降；这仍不是整机20K证明。


### 定位结论范围更正

上一节“测量布局噪声/未发现内存牺牲”表述过强，应以原始数值为准：两次快照仅未复现总RSS+40KiB，不能据此排除代价。Load后候选Anonymous仍较base增加4/16KiB；减去Load前差异，Load自身Anonymous增量增加8/20KiB。文件RSS、探针镜像和allocator布局的差异会掩盖/放大总RSS，不能把总RSS下降等同私有分配零增加。继续检查已保存映射及必要的allocator元数据，不删除原快照、不重跑性能矩阵；不生产构建/部署。
