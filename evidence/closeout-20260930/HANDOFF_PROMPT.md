# 新窗口接手提示词

你接手 /mnt/nvme/LLM/0925 的 FastLLM SSD持久前缀缓存写核心收尾。

先读：项目根 AGENT_HANDOFF.md、EXPERIENCE.md ERR尾部、此目录 CURRENT_STATE.md、IMPLEMENTATION_PLAN.md、PERFORMANCE_CORRECTION.md、ACCEPTANCE_CHECKLIST.md、项目AGENTS.md和主方案。主方案不得覆盖/提交。

当前HEAD e054c953，分支 feat/ssd-write-core-v4；当前库SHA 77a4b2987e756309320c3bfc9c06a8d22a4346a0e1a352318b73db097136edc9。四个实现文件仍未提交；改前快照在 docs-backup-20260930。不要reset或checkout覆盖本轮改动。

已通过：SM75最终构建、closeout、disk_prefix_store_test、HostLimit。已失败：cache测试packedReadReuse历史基线断言。未完成：当前库短写重放、最终ctest、独立审计新发布语义、P3集成、当前库真实性能、A/B、P4/P5/P6。

继续顺序：
1. 只读核对状态和文档。
2. 当前库新目录重放短写/系统调用故障，重点METADATA、COMMIT、SHORT_NO_ROLLBACK、同进程下一笔、第二实例、新进程、重开。
3. 核对独立审计对descriptor-before-COMMIT和root清单引用完整性的覆盖。
4. 重编format/storage/coordinator等目标并运行最终ctest。
5. 查P3模型层TryAdmit、budget、prep/actor排空、coordinator Complete、Wait/shutdown drain和实际库映射。
6. 当前库重新测2048/4096真实持久化完成时间与增量字节。
7. 取得2486388a基线后做相邻交错A/B；缺基线就保持门禁未通过。
8. P4冻结、P5矩阵、P6交付。D1、D2、同root actor、imageStore、多模态等待用户决定。

所有非只读动作遵守当条消息批准规则；临时文件在项目内；长任务setsid nohup；结果先核对mtime、Built target、make_exit、error:和实际加载库。不要执行计划外407ms优化。
