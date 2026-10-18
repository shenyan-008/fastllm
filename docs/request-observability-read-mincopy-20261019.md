# B21 记录载荷直读候选与验收边界

运行时提交005f059a：仅以preadv把完整物理记录的头、payload、对齐尾读到独立缓冲，避免整条physical字符串再assign复制payload；完整读取和短尾拒绝、记录/对象校验、16worker、格式和发布事务不变。尚未构建生产库、未部署。

基线c21ff7c4（生产代码10f167b2/lib491f6193）。代码候选已完成94项真实record函数控制（独立byte oracle、padding/short/EINTR/partial/EIO/FD关闭）。修正旧测试对空日志要求0<0的无效断言后，13项真实store控制的base/candidate均通过。非空日志仍要求严格缩小，未改写盘/压缩生产逻辑。剩余74个CPU子进程联合完成，含2个store进程和72个ReadSession进程；7root full/manifest、缺键/错身份/取消/损坏、多窗口内容顺序校验通过。

4组交错中位数：冷完整ReadSession265.2829295→248.554907ms，CPU2446.192→2155.433ms，peak721396→720660KiB；热211.844335→178.816623ms，CPU2713.0785→2366.9885ms，peak721428→719796KiB。冷物理375554048B，热0；取回对象顺序、state指纹与每段SHA一致，不外推生产tokens/s。两种manifest时间/CPU/peak下降，但大manifest结束驻留65948→65988KiB（+40KiB），没有全维度非退化结论。

用户选择“先定位40KiB，暂不部署”。当前停止生产构建/部署，仅定位该残差；不重复完整性能矩阵。不把40KiB自行称噪声或已接受代价。

失败如实保留：首次对象目标未继承SQLite include导致构建失败，修正target依赖后后台SM75/-j36成功；两次functions内存状态失效均在执行命令前失败；初次联合在基线store断言0<0停止，ReadSession-only调度脚本路径拼接错误又在首个子进程执行前停止。后续具体修正测试后完成联合；旧失败文件不覆盖，不把初轮记作通过，不丢候选。

原始证据logs/b21-read-mincopy-20261019T0040/COMPLETION-RESULT.json、001-record-source-controls.stdout.log、所有逐进程stdout/stderr、冻结输入manifest与SHA（测试/b21-read-mincopy-20261019-r1）。准备阶段曾有一次直接源码读取未经过行动记录包装，已停止该未记录方式，此后使用落盘audit.py；该事实不能补记成先记录。

本轮最新现场核对UTC22:48：旧481968/486412不可见、8080无LISTEN；没有服务启停动作，退出原因未知，不能沿用旧ready或通知可实测。当前安装库仍491f6193。19728回退tag/99bd5a4b双备份保持；19470前读优化tag为checkpoint/b21-19470-before-read-20261019。
